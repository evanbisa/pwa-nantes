-- =============================================================================
-- 1. Notifications personnalisées des restaurateurs (« messages ») : le restaurateur écrit un message (icône, titre,
--    texte), choisit qui le reçoit (abonnés, clients de sa carte de fidélité, ou les deux), la page ouverte au toucher,
--    et l'heure d'envoi. La base crée les notifications (dans l'appli) ; la fonction send-push les transmet aux
--    téléphones (alerte comme une application). Garde-fous : 1 par jour, 3 par semaine, pas de lien, fiche en ligne.
-- 2. Carte de fidélité dans le Wallet du téléphone (Apple Wallet, Google Wallet) : la base garde les cartes ajoutées,
--    les appareils à prévenir et la file des mises à jour ; la fonction serveur « wallet » fabrique et signe les cartes.
--    Le QR code de la carte du Wallet (fixe, propre au client et au restaurant) se scanne en caisse comme le QR code
--    de visite : la base en fait un passage de visite à usage unique.
-- =============================================================================
begin;

-- -----------------------------------------------------------------------------
-- 1. Messages des restaurateurs
-- -----------------------------------------------------------------------------
alter table public.profiles add column notify_messages boolean not null default true;
comment on column public.profiles.notify_messages is 'Recevoir les messages (notifications personnalisées) des restaurants suivis ou dont le client a la carte.';
grant update (notify_messages) on public.profiles to authenticated;

alter table public.notifications drop constraint notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check
  check (kind in ('promo', 'story', 'review', 'reply', 'loyalty', 'message'));
-- Page de la fiche ouverte au toucher (choisie par le restaurateur pour ses messages)
alter table public.notifications add column tab text check (tab is null or tab in ('menu', 'offers', 'loyalty', 'reviews', 'story'));

create table public.merchant_messages (
  id          uuid primary key default gen_random_uuid(),
  merchant_id uuid not null references public.merchants (id) on delete cascade,
  emoji       text,
  title       text check (title is null or char_length(title) between 1 and 40),
  body        text not null check (char_length(body) between 1 and 140),
  audience    text not null check (audience in ('followers', 'loyalty', 'all')),
  target      text not null default 'fiche' check (target in ('fiche', 'menu', 'offers', 'loyalty')),
  send_at     timestamptz not null,
  status      text not null default 'scheduled' check (status in ('scheduled', 'sent', 'canceled')),
  recipients  integer check (recipients >= 0),
  note        text check (note is null or char_length(note) <= 120),
  created_at  timestamptz not null default now(),
  sent_at     timestamptz
);
create index merchant_messages_merchant_idx on public.merchant_messages (merchant_id, send_at desc);
create index merchant_messages_due_idx on public.merchant_messages (send_at) where status = 'scheduled';
comment on table public.merchant_messages is 'Notifications personnalisées des restaurateurs (programmées ou envoyées). Écrites par la base uniquement (send_merchant_message). Gardées 13 mois.';
alter table public.merchant_messages enable row level security;
revoke all on public.merchant_messages from anon, authenticated;
grant all on public.merchant_messages to service_role;
grant select on public.merchant_messages to authenticated;
create policy "messages : le restaurateur voit les siens" on public.merchant_messages for select to authenticated
  using (private.is_merchant_owner(merchant_id));

-- Icônes proposées (une liste fermée : pas de texte libre en tête de la notification)
create or replace function private.message_emojis() returns text[]
language sql immutable set search_path = '' as $$
  select array['🍔', '🍕', '🌮', '🥙', '🍜', '🍣', '🥗', '🍟', '🥐', '☕', '🍰', '🍦', '🎉', '🔥', '⭐', '🎁', '📣', '⏰', '☀️', '❤️']
$$;

-- Destinataires : abonnés et/ou clients de la carte (relances acceptées chez ce restaurant), clients qui acceptent les messages
create or replace function private.message_recipients(p_merchant uuid, p_audience text)
returns table (user_id uuid) language sql stable security definer set search_path = '' as $$
  select x.user_id from (
    select f.user_id from public.follows f where f.merchant_id = p_merchant and p_audience in ('followers', 'all')
    union
    select mem.user_id from public.loyalty_members mem where mem.merchant_id = p_merchant and mem.mails and p_audience in ('loyalty', 'all')
  ) x
  join public.profiles p on p.id = x.user_id
  where p.notify_messages and p.role = 'student'
$$;
revoke all on function private.message_recipients(uuid, text) from public, anon, authenticated;

-- Création des notifications d'un message (au moment prévu) ; renvoie le nombre de destinataires
create or replace function private.deliver_merchant_message(p_id uuid)
returns integer language plpgsql volatile security definer set search_path = '' as $$
declare
  msg public.merchant_messages;
  m public.merchants;
  v_tab text;
  v_n integer;
begin
  select * into msg from public.merchant_messages where id = p_id and status = 'scheduled' for update skip locked;
  if not found then return null; end if;
  select * into m from public.merchants where id = msg.merchant_id;
  if m.status <> 'published' then
    update public.merchant_messages set status = 'canceled', note = 'Fiche hors ligne au moment de l''envoi' where id = msg.id;
    return 0;
  end if;
  v_tab := case msg.target when 'fiche' then null when 'loyalty' then case when m.loyalty_active then 'loyalty' end else msg.target end;
  insert into public.notifications (user_id, merchant_id, kind, title, body, ref_id, tab)
  select r.user_id, m.id, 'message', left(coalesce(msg.emoji || ' ', '') || m.name, 120),
         left(coalesce(msg.title || E'\n', '') || msg.body, 200), msg.id, v_tab
    from private.message_recipients(m.id, msg.audience) r;
  get diagnostics v_n = row_count;
  update public.merchant_messages set status = 'sent', sent_at = now(), recipients = v_n where id = msg.id;
  perform private.purge_notifications();
  return v_n;
end;
$$;
revoke all on function private.deliver_merchant_message(uuid) from public, anon, authenticated;

-- Le restaurateur envoie (ou programme) un message
create or replace function private.send_merchant_message(p_title text, p_body text, p_emoji text, p_audience text,
                                                         p_target text, p_send_at timestamptz default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  me uuid := (select auth.uid());
  m public.merchants;
  v_title text := nullif(btrim(regexp_replace(coalesce(p_title, ''), '\s+', ' ', 'g')), '');
  v_body text := btrim(regexp_replace(coalesce(p_body, ''), '\s+', ' ', 'g'));
  v_emoji text := nullif(btrim(coalesce(p_emoji, '')), '');
  v_at timestamptz := date_trunc('minute', coalesce(p_send_at, now()));
  v_id uuid;
  v_n integer;
begin
  select * into m from public.merchants where user_id = me for update;
  if me is null or not found then
    raise exception 'Réservé aux restaurateurs' using errcode = '42501';
  end if;
  if m.status <> 'published' then
    raise exception 'Votre fiche doit être en ligne pour envoyer une notification.' using errcode = 'P0001';
  end if;
  if v_body = '' or char_length(v_body) > 140 then
    raise exception 'Écrivez un message de 140 caractères au plus.' using errcode = '22023';
  end if;
  if char_length(v_title) > 40 then
    raise exception 'Titre trop long (40 caractères au plus).' using errcode = '22023';
  end if;
  if (coalesce(v_title, '') || ' ' || v_body) ~* '(https?:|www\.|://)' then
    raise exception 'Les liens ne sont pas autorisés : la notification ouvre votre fiche.' using errcode = '22023';
  end if;
  if v_emoji is not null and not (v_emoji = any (private.message_emojis())) then
    raise exception 'Icône inconnue.' using errcode = '22023';
  end if;
  if p_audience is null or p_audience not in ('followers', 'loyalty', 'all') then
    raise exception 'Destinataires inconnus.' using errcode = '22023';
  end if;
  if p_target is null or p_target not in ('fiche', 'menu', 'offers', 'loyalty') then
    raise exception 'Page à ouvrir inconnue.' using errcode = '22023';
  end if;
  if p_audience = 'loyalty' and m.loyalty_card is null then
    raise exception 'Vous n''avez pas encore de carte de fidélité.' using errcode = 'P0001';
  end if;
  if p_target = 'loyalty' and not m.loyalty_active then
    raise exception 'Votre carte de fidélité n''est pas en service : choisissez une autre page.' using errcode = 'P0001';
  end if;
  if v_at < date_trunc('minute', now()) - interval '1 minute' or v_at > now() + interval '14 days' then
    raise exception 'Choisissez un envoi dans les 14 prochains jours.' using errcode = '22023';
  end if;
  if v_at < now() then v_at := now(); end if;
  -- Garde-fous anti-matraquage (jour et semaine du lundi au dimanche, heure de Paris)
  if exists (select 1 from public.merchant_messages x where x.merchant_id = m.id and x.status <> 'canceled'
               and (x.send_at at time zone 'Europe/Paris')::date = (v_at at time zone 'Europe/Paris')::date) then
    raise exception 'Une notification par jour au plus : choisissez un autre jour.' using errcode = 'P0001';
  end if;
  if (select count(*) from public.merchant_messages x where x.merchant_id = m.id and x.status <> 'canceled'
        and date_trunc('week', x.send_at at time zone 'Europe/Paris') = date_trunc('week', v_at at time zone 'Europe/Paris')) >= 3 then
    raise exception 'Trois notifications par semaine au plus (du lundi au dimanche).' using errcode = 'P0001';
  end if;

  insert into public.merchant_messages (merchant_id, emoji, title, body, audience, target, send_at)
  values (m.id, v_emoji, v_title, v_body, p_audience, p_target, v_at) returning id into v_id;
  if v_at <= now() + interval '1 minute' then
    v_n := private.deliver_merchant_message(v_id);
  end if;
  return jsonb_build_object('id', v_id, 'status', case when v_n is null then 'scheduled' else 'sent' end,
                            'send_at', v_at, 'recipients', v_n);
end;
$$;
revoke all on function private.send_merchant_message(text, text, text, text, text, timestamptz) from public;
grant execute on function private.send_merchant_message(text, text, text, text, text, timestamptz) to authenticated;
create or replace function public.send_merchant_message(p_title text, p_body text, p_emoji text, p_audience text,
                                                        p_target text, p_send_at timestamptz default null)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select private.send_merchant_message(p_title, p_body, p_emoji, p_audience, p_target, p_send_at)
$$;
revoke all on function public.send_merchant_message(text, text, text, text, text, timestamptz) from public, anon;
grant execute on function public.send_merchant_message(text, text, text, text, text, timestamptz) to authenticated;

-- Annuler un message programmé (pas encore parti)
create or replace function private.cancel_merchant_message(p_id uuid)
returns boolean language plpgsql volatile security definer set search_path = '' as $$
begin
  update public.merchant_messages set status = 'canceled', note = 'Annulée par le restaurateur'
   where id = p_id and status = 'scheduled' and private.is_merchant_owner(merchant_id);
  return found;
end;
$$;
revoke all on function private.cancel_merchant_message(uuid) from public;
grant execute on function private.cancel_merchant_message(uuid) to authenticated;
create or replace function public.cancel_merchant_message(p_id uuid)
returns boolean language sql volatile security invoker set search_path = '' as $$ select private.cancel_merchant_message(p_id) $$;
revoke all on function public.cancel_merchant_message(uuid) from public, anon;
grant execute on function public.cancel_merchant_message(uuid) to authenticated;

-- Combien de clients recevraient un message (totaux seulement) et ce qui reste cette semaine
create or replace function private.message_audience()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  m public.merchants;
  v_week timestamp := date_trunc('week', now() at time zone 'Europe/Paris');
begin
  select * into m from public.merchants where user_id = (select auth.uid());
  if not found then raise exception 'Réservé aux restaurateurs' using errcode = '42501'; end if;
  return jsonb_build_object(
    'followers', (select count(*) from private.message_recipients(m.id, 'followers')),
    'loyalty',   (select count(*) from private.message_recipients(m.id, 'loyalty')),
    'all',       (select count(*) from private.message_recipients(m.id, 'all')),
    'published', m.status = 'published',
    'loyalty_card', m.loyalty_card is not null,
    'loyalty_active', m.loyalty_active,
    'week_used', (select count(*) from public.merchant_messages x where x.merchant_id = m.id and x.status <> 'canceled'
                    and date_trunc('week', x.send_at at time zone 'Europe/Paris') = v_week),
    'today_used', exists (select 1 from public.merchant_messages x where x.merchant_id = m.id and x.status <> 'canceled'
                    and (x.send_at at time zone 'Europe/Paris')::date = (now() at time zone 'Europe/Paris')::date),
    'emojis', to_jsonb(private.message_emojis()));
end;
$$;
revoke all on function private.message_audience() from public;
grant execute on function private.message_audience() to authenticated;
create or replace function public.message_audience()
returns jsonb language sql stable security invoker set search_path = '' as $$ select private.message_audience() $$;
revoke all on function public.message_audience() from public, anon;
grant execute on function public.message_audience() to authenticated;

-- Messages programmés arrivés à l'heure (tâche planifiée, toutes les 5 minutes) ; ménage des anciens messages
create or replace function private.release_merchant_messages()
returns integer language plpgsql volatile security definer set search_path = '' as $$
declare
  r record;
  v_total integer := 0;
begin
  delete from public.merchant_messages where created_at < now() - interval '13 months';
  -- Plus de 3 heures de retard (tâche arrêtée) : un message « ce midi » ne doit pas partir le soir
  update public.merchant_messages set status = 'canceled', note = 'Pas envoyée à temps'
   where status = 'scheduled' and send_at < now() - interval '3 hours';
  for r in select id from public.merchant_messages where status = 'scheduled' and send_at <= now() order by send_at limit 100 loop
    v_total := v_total + coalesce(private.deliver_merchant_message(r.id), 0);
  end loop;
  return v_total;
end;
$$;
revoke all on function private.release_merchant_messages() from public, anon, authenticated;
grant execute on function private.release_merchant_messages() to service_role;
create or replace function public.release_merchant_messages()
returns integer language sql volatile security invoker set search_path = '' as $$ select private.release_merchant_messages() $$;
revoke all on function public.release_merchant_messages() from public, anon, authenticated;
grant execute on function public.release_merchant_messages() to service_role;

-- -----------------------------------------------------------------------------
-- 2. Carte de fidélité dans le Wallet
-- -----------------------------------------------------------------------------
-- Ouverture par l'équipe, une fois les comptes Apple / Google et les secrets en place (lisible par tous)
create table public.wallet_settings (
  id         integer primary key default 1 check (id = 1),
  apple_on   boolean not null default false,
  google_on  boolean not null default false,
  updated_at timestamptz not null default now()
);
insert into public.wallet_settings default values;
comment on table public.wallet_settings is 'Wallet ouvert ou non (Apple, Google). Lisible par tous ; modifié par l''équipe (serveur).';
alter table public.wallet_settings enable row level security;
revoke all on public.wallet_settings from anon, authenticated;
grant all on public.wallet_settings to service_role;
grant select on public.wallet_settings to anon, authenticated;
create policy "wallet : réglages lisibles par tous" on public.wallet_settings for select to anon, authenticated using (true);

-- Une carte par client et par restaurant : numéro de série, QR code (fixe) et jeton du service de mise à jour d'Apple
create table public.wallet_passes (
  serial          text primary key check (serial ~ '^[0-9a-f]{32}$'),
  merchant_id     uuid not null,
  user_id         uuid not null,
  code            text not null unique check (code ~ '^[0-9A-HJKMNP-TV-Z]{20}$'),
  auth_token      text not null check (auth_token ~ '^[0-9a-f]{40}$'),
  link_token      text unique check (link_token is null or link_token ~ '^[0-9a-f]{32}$'),
  link_expires_at timestamptz,
  link_uses       smallint not null default 0,
  links_since     timestamptz,                          -- plafond des liens demandés (20 par heure)
  links_count     smallint not null default 0,
  apple           boolean not null default false,       -- carte Apple téléchargée au moins une fois
  google          boolean not null default false,       -- lien Google créé (la carte est mise à jour chez Google)
  changed_at      timestamptz not null default now(),   -- dernière modification visible (repère des mises à jour)
  created_at      timestamptz not null default now(),
  unique (merchant_id, user_id),
  foreign key (merchant_id, user_id) references public.loyalty_members (merchant_id, user_id) on delete cascade
);
comment on table public.wallet_passes is 'Cartes de fidélité ajoutées au Wallet (Apple, Google). Serveur uniquement : le site n''y a pas accès.';
create table public.wallet_devices (
  device_id  text primary key check (device_id ~ '^[A-Za-z0-9._-]{1,128}$'),
  push_token text not null check (push_token ~ '^[0-9A-Fa-f]{32,200}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
comment on table public.wallet_devices is 'Appareils Apple qui ont une carte FlashMiam dans Wallet (jeton d''alerte d''Apple). Serveur uniquement.';
create table public.wallet_registrations (
  device_id  text not null references public.wallet_devices (device_id) on delete cascade,
  serial     text not null references public.wallet_passes (serial) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (device_id, serial)
);
create index wallet_registrations_serial_idx on public.wallet_registrations (serial);
create table public.wallet_updates (
  serial    text primary key references public.wallet_passes (serial) on delete cascade,
  queued_at timestamptz not null default now()
);
comment on table public.wallet_updates is 'Cartes du Wallet à mettre à jour (alerte Apple, mise à jour Google). Serveur uniquement.';
do $$ begin
  execute 'alter table public.wallet_passes enable row level security';
  execute 'alter table public.wallet_devices enable row level security';
  execute 'alter table public.wallet_registrations enable row level security';
  execute 'alter table public.wallet_updates enable row level security';
end $$;   -- aucune politique : serveur (service_role) uniquement
revoke all on public.wallet_passes, public.wallet_devices, public.wallet_registrations, public.wallet_updates from anon, authenticated;
grant all on public.wallet_passes, public.wallet_devices, public.wallet_registrations, public.wallet_updates to service_role;

-- Jetons tirés au hasard (octets aléatoires des UUID v4)
create or replace function private.random_hex(p_len integer) returns text
language sql volatile set search_path = '' as $$
  select left(replace(gen_random_uuid()::text || gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), p_len)
$$;
-- QR code de la carte : 20 caractères de l'alphabet de Crockford (100 bits tirés au hasard)
create or replace function private.new_wallet_code() returns text
language plpgsql volatile set search_path = '' as $$
declare
  alphabet constant text := '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  b bytea := substring(uuid_send(gen_random_uuid()) from 1 for 6) || substring(uuid_send(gen_random_uuid()) from 11 for 6)
          || substring(uuid_send(gen_random_uuid()) from 1 for 6);   -- 18 octets entièrement aléatoires
  bits integer := 0;
  acc integer := 0;
  i integer := 0;
  out text := '';
begin
  while char_length(out) < 20 loop
    if bits < 5 then acc := ((acc & 31) << 8) | get_byte(b, i); i := i + 1; bits := bits + 8; end if;
    out := out || substr(alphabet, ((acc >> (bits - 5)) & 31) + 1, 1);
    bits := bits - 5;
  end loop;
  return out;
end;
$$;
revoke all on function private.random_hex(integer), private.new_wallet_code() from public, anon, authenticated;

-- Une modification visible sur la carte (solde, récompenses, réglages du restaurant) : repère mis à jour, mise en file
create or replace function private.wallet_touch(p_merchant uuid, p_user uuid default null)
returns void language sql volatile security definer set search_path = '' as $$
  with t as (
    update public.wallet_passes w set changed_at = now()
     where w.merchant_id = p_merchant and (p_user is null or w.user_id = p_user) and (w.apple or w.google)
    returning w.serial
  )
  insert into public.wallet_updates (serial) select serial from t
  on conflict (serial) do update set queued_at = excluded.queued_at
$$;
revoke all on function private.wallet_touch(uuid, uuid) from public, anon, authenticated;

create or replace function private.wallet_on_member() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform private.wallet_touch(new.merchant_id, new.user_id);
  return null;
end;
$$;
create trigger wallet_on_member after update of balance, visits, rewards_earned on public.loyalty_members
  for each row when (old.balance is distinct from new.balance or old.visits is distinct from new.visits
                     or old.rewards_earned is distinct from new.rewards_earned)
  execute function private.wallet_on_member();
create or replace function private.wallet_on_reward() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform private.wallet_touch(new.merchant_id, new.user_id);
  return null;
end;
$$;
create trigger wallet_on_reward after insert or update of used_at on public.loyalty_rewards
  for each row execute function private.wallet_on_reward();
create or replace function private.wallet_on_merchant() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform private.wallet_touch(new.id);
  return null;
end;
$$;
create trigger wallet_on_merchant after update of name, address, lat, lng, loyalty_card, loyalty_active, loyalty_paused on public.merchants
  for each row when (old.name is distinct from new.name or old.address is distinct from new.address or old.lat is distinct from new.lat
                     or old.lng is distinct from new.lng or old.loyalty_card is distinct from new.loyalty_card
                     or old.loyalty_active is distinct from new.loyalty_active or old.loyalty_paused is distinct from new.loyalty_paused)
  execute function private.wallet_on_merchant();
revoke all on function private.wallet_on_member(), private.wallet_on_reward(), private.wallet_on_merchant() from public, anon, authenticated;

-- Le client demande sa carte pour le Wallet : carte et membre créés au besoin (les points de bienvenue restent pour
-- la première visite), lien de téléchargement Apple valable 10 minutes
create or replace function private.wallet_request(p_merchant_id uuid, p_kind text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  me uuid := (select auth.uid());
  m public.merchants;
  s public.wallet_settings;
  w public.wallet_passes;
begin
  if me is null or not exists (select 1 from public.profiles p where p.id = me and p.role = 'student') then
    raise exception 'Réservé aux comptes clients' using errcode = '42501';
  end if;
  if p_kind is null or p_kind not in ('apple', 'google') then
    raise exception 'Wallet inconnu.' using errcode = '22023';
  end if;
  select * into s from public.wallet_settings where id = 1;
  if not (case p_kind when 'apple' then s.apple_on else s.google_on end) then
    raise exception 'Bientôt disponible : l''ajout au Wallet n''est pas encore ouvert.' using errcode = 'P0001';
  end if;
  select * into m from public.merchants where id = p_merchant_id;
  if not found or m.status <> 'published' or not m.loyalty_active then
    raise exception 'Cette carte de fidélité n''est pas en service.' using errcode = 'P0001';
  end if;
  insert into public.loyalty_members (merchant_id, user_id) values (m.id, me) on conflict do nothing;
  insert into public.wallet_passes (serial, merchant_id, user_id, code, auth_token)
  values (private.random_hex(32), m.id, me, private.new_wallet_code(), private.random_hex(40))
  on conflict (merchant_id, user_id) do nothing;
  if p_kind = 'apple' then
    -- Plafond : 20 liens par heure et par client
    update public.wallet_passes set link_token = private.random_hex(32), link_expires_at = now() + interval '10 minutes', link_uses = 0,
           links_since = case when links_since is null or links_since < now() - interval '1 hour' then now() else links_since end,
           links_count = case when links_since is null or links_since < now() - interval '1 hour' then 1 else links_count + 1 end
     where merchant_id = m.id and user_id = me
       and (links_since is null or links_since < now() - interval '1 hour' or links_count < 20)
    returning * into w;
    if not found then raise exception 'Trop de demandes : réessayez dans une heure.' using errcode = 'P0001'; end if;
  else
    update public.wallet_passes set google = true, changed_at = now() where merchant_id = m.id and user_id = me returning * into w;
  end if;
  return jsonb_build_object('serial', w.serial, 'link', w.link_token);
end;
$$;
revoke all on function private.wallet_request(uuid, text) from public;
grant execute on function private.wallet_request(uuid, text) to authenticated;
create or replace function public.wallet_request(p_merchant_id uuid, p_kind text)
returns jsonb language sql volatile security invoker set search_path = '' as $$ select private.wallet_request(p_merchant_id, p_kind) $$;
revoke all on function public.wallet_request(uuid, text) from public, anon;
grant execute on function public.wallet_request(uuid, text) to authenticated;

-- Tout ce qu'affiche la carte (fonction serveur « wallet » uniquement)
create or replace function private.wallet_pass_data(p_serial text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  w public.wallet_passes;
  m public.merchants;
  mem public.loyalty_members;
  bal integer;
  nxt jsonb;
begin
  select * into w from public.wallet_passes where serial = p_serial;
  if not found then return null; end if;
  select * into m from public.merchants where id = w.merchant_id;
  select * into mem from public.loyalty_members where merchant_id = w.merchant_id and user_id = w.user_id;
  if m.loyalty_card is null then return null; end if;
  bal := least(mem.balance, (m.loyalty_card -> 'rewards' -> -1 ->> 'at')::int - 1);
  nxt := private.loyalty_next(m.loyalty_card, bal);
  return jsonb_build_object(
    'serial', w.serial, 'code', w.code, 'auth_token', w.auth_token, 'apple', w.apple, 'google', w.google,
    'changed_at', floor(extract(epoch from w.changed_at) * 1000)::bigint,
    'merchant', jsonb_build_object('id', m.id, 'name', m.name, 'address', m.address, 'lat', m.lat, 'lng', m.lng,
                                   'published', m.status = 'published'),
    'card', private.loyalty_public(m.loyalty_card) || jsonb_build_object('active', m.loyalty_active, 'paused', m.loyalty_paused),
    'balance', bal, 'visits', mem.visits, 'rewards_earned', mem.rewards_earned,
    'next', nxt || jsonb_build_object('remaining', (nxt ->> 'at')::int - bal),
    'available', (select coalesce(jsonb_agg(jsonb_build_object('label', rw.reward, 'expires_at', rw.expires_at) order by rw.earned_at), '[]'::jsonb)
                    from public.loyalty_rewards rw
                   where rw.merchant_id = w.merchant_id and rw.user_id = w.user_id and rw.used_at is null
                     and (rw.expires_at is null or rw.expires_at > now())));
end;
$$;
-- Lien de téléchargement Apple (10 minutes, 20 ouvertures au plus) → numéro de série
create or replace function private.wallet_pass_by_link(p_token text)
returns text language sql volatile security definer set search_path = '' as $$
  update public.wallet_passes set apple = true, link_uses = link_uses + 1
   where link_token = p_token and link_expires_at > now() and link_uses < 20
  returning serial
$$;
-- Service de mise à jour d'Apple : inscription d'un appareil (« created » ou « exists »), désinscription, cartes changées
create or replace function private.wallet_register(p_device text, p_push text, p_serial text)
returns text language plpgsql volatile security definer set search_path = '' as $$
declare
  v_new boolean;
begin
  insert into public.wallet_devices (device_id, push_token) values (p_device, p_push)
  on conflict (device_id) do update set push_token = excluded.push_token, updated_at = now();
  insert into public.wallet_registrations (device_id, serial) values (p_device, p_serial) on conflict do nothing;
  get diagnostics v_new = row_count;
  -- Plafond : 50 cartes par appareil
  delete from public.wallet_registrations r where r.device_id = p_device and r.serial in (
    select x.serial from public.wallet_registrations x where x.device_id = p_device order by x.created_at desc offset 50);
  return case when v_new then 'created' else 'exists' end;
end;
$$;
create or replace function private.wallet_unregister(p_device text, p_serial text)
returns void language sql volatile security definer set search_path = '' as $$
  delete from public.wallet_registrations where device_id = p_device and serial = p_serial;
  delete from public.wallet_devices d where d.device_id = p_device
     and not exists (select 1 from public.wallet_registrations r where r.device_id = d.device_id);
$$;
create or replace function private.wallet_serials(p_device text, p_since bigint default null)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('serials', coalesce(jsonb_agg(w.serial order by w.serial), '[]'::jsonb),
                            'last', coalesce(max(floor(extract(epoch from w.changed_at) * 1000)::bigint), p_since, 0)::text)
    from public.wallet_registrations r join public.wallet_passes w on w.serial = r.serial
   where r.device_id = p_device and (p_since is null or floor(extract(epoch from w.changed_at) * 1000)::bigint > p_since)
$$;
-- File des mises à jour : réservée (et vidée) par la fonction « wallet » ; appareils Apple et carte Google à prévenir
create or replace function private.claim_wallet_updates(p_limit integer default 200)
returns jsonb language sql volatile security definer set search_path = '' as $$
  with c as (
    delete from public.wallet_updates u
     where u.serial in (select x.serial from public.wallet_updates x order by x.queued_at
                         limit greatest(1, least(coalesce(p_limit, 200), 500)) for update skip locked)
    returning u.serial
  )
  select coalesce(jsonb_agg(jsonb_build_object('serial', w.serial, 'google', w.google,
           'tokens', (select coalesce(jsonb_agg(distinct d.push_token), '[]'::jsonb)
                        from public.wallet_registrations r join public.wallet_devices d on d.device_id = r.device_id
                       where r.serial = w.serial))), '[]'::jsonb)
    from c join public.wallet_passes w on w.serial = c.serial
$$;
-- Jeton refusé par Apple (appareil réinitialisé, carte supprimée) : appareil oublié
create or replace function private.wallet_forget_token(p_push text)
returns void language sql volatile security definer set search_path = '' as $$
  delete from public.wallet_devices where push_token = p_push
$$;
-- Échec passager (Apple ou Google indisponible) : la carte est remise dans la file, pour le prochain passage
create or replace function private.requeue_wallet_updates(p_serials text[])
returns void language sql volatile security definer set search_path = '' as $$
  insert into public.wallet_updates (serial)
  select w.serial from public.wallet_passes w where w.serial = any (p_serials[1:500])
  on conflict (serial) do nothing
$$;
revoke all on function private.wallet_pass_data(text), private.wallet_pass_by_link(text), private.wallet_register(text, text, text),
  private.wallet_unregister(text, text), private.wallet_serials(text, bigint), private.claim_wallet_updates(integer),
  private.wallet_forget_token(text), private.requeue_wallet_updates(text[]) from public, anon, authenticated;
grant execute on function private.wallet_pass_data(text), private.wallet_pass_by_link(text), private.wallet_register(text, text, text),
  private.wallet_unregister(text, text), private.wallet_serials(text, bigint), private.claim_wallet_updates(integer),
  private.wallet_forget_token(text), private.requeue_wallet_updates(text[]) to service_role;
create or replace function public.wallet_pass_data(p_serial text)
returns jsonb language sql stable security invoker set search_path = '' as $$ select private.wallet_pass_data(p_serial) $$;
create or replace function public.wallet_pass_by_link(p_token text)
returns text language sql volatile security invoker set search_path = '' as $$ select private.wallet_pass_by_link(p_token) $$;
create or replace function public.wallet_register(p_device text, p_push text, p_serial text)
returns text language sql volatile security invoker set search_path = '' as $$ select private.wallet_register(p_device, p_push, p_serial) $$;
create or replace function public.wallet_unregister(p_device text, p_serial text)
returns void language sql volatile security invoker set search_path = '' as $$ select private.wallet_unregister(p_device, p_serial) $$;
create or replace function public.wallet_serials(p_device text, p_since bigint default null)
returns jsonb language sql stable security invoker set search_path = '' as $$ select private.wallet_serials(p_device, p_since) $$;
create or replace function public.claim_wallet_updates(p_limit integer default 200)
returns jsonb language sql volatile security invoker set search_path = '' as $$ select private.claim_wallet_updates(p_limit) $$;
create or replace function public.wallet_forget_token(p_push text)
returns void language sql volatile security invoker set search_path = '' as $$ select private.wallet_forget_token(p_push) $$;
create or replace function public.requeue_wallet_updates(p_serials text[])
returns void language sql volatile security invoker set search_path = '' as $$ select private.requeue_wallet_updates(p_serials) $$;
revoke all on function public.wallet_pass_data(text), public.wallet_pass_by_link(text), public.wallet_register(text, text, text),
  public.wallet_unregister(text, text), public.wallet_serials(text, bigint), public.claim_wallet_updates(integer),
  public.wallet_forget_token(text), public.requeue_wallet_updates(text[]) from public, anon, authenticated;
grant execute on function public.wallet_pass_data(text), public.wallet_pass_by_link(text), public.wallet_register(text, text, text),
  public.wallet_unregister(text, text), public.wallet_serials(text, bigint), public.claim_wallet_updates(integer),
  public.wallet_forget_token(text), public.requeue_wallet_updates(text[]) to service_role;

-- QR code de la carte du Wallet scanné en caisse : un passage de visite à usage unique est créé pour ce client,
-- puis validé comme un QR code de visite (mêmes règles : 20 minutes entre deux visites, un tampon par jour…)
create or replace function private.redeem_wallet_code(p_code text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  me uuid := (select auth.uid());
  v_code text := private.normalize_visit_token(p_code);
  w public.wallet_passes;
  v_token text;
begin
  if me is null or not exists (select 1 from public.merchants mm where mm.user_id = me)
     and not exists (select 1 from public.merchant_staff s where s.user_id = me) then
    raise exception 'Scanner réservé aux restaurateurs' using errcode = '42501';
  end if;
  if v_code !~ '^[0-9A-HJKMNP-TV-Z]{20}$' then return jsonb_build_object('status', 'unknown'); end if;
  select * into w from public.wallet_passes where code = v_code;
  if not found then return jsonb_build_object('status', 'unknown'); end if;
  if not private.is_merchant_scanner(w.merchant_id) then return jsonb_build_object('status', 'other_restaurant'); end if;
  if not exists (select 1 from public.merchants m where m.id = w.merchant_id and m.status = 'published') then
    return jsonb_build_object('status', 'unknown');
  end if;
  loop
    v_token := private.new_visit_token();
    begin
      insert into public.visit_passes (token, user_id, merchant_id, promo_id, expires_at)
      values (v_token, w.user_id, w.merchant_id, null, now() + interval '75 seconds');
      exit;
    exception when unique_violation then
    end;
  end loop;
  return private.redeem_visit_pass(v_token) || jsonb_build_object('token', v_token, 'wallet', true);
end;
$$;
revoke all on function private.redeem_wallet_code(text) from public;
grant execute on function private.redeem_wallet_code(text) to authenticated;
create or replace function public.redeem_wallet_code(p_code text)
returns jsonb language sql volatile security invoker set search_path = '' as $$ select private.redeem_wallet_code(p_code) $$;
revoke all on function public.redeem_wallet_code(text) from public, anon;
grant execute on function public.redeem_wallet_code(text) to authenticated;

commit;
