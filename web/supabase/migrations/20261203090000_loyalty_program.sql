-- =============================================================================
-- Carte de fidélité, version 2 (3 décembre 2026) : une option payante, réglée librement par le restaurateur.
--
--  1. Option payante « Carte de fidélité » : abonnement mensuel à part (table merchant_addons), payé sur Whop avec
--     son propre tarif (billing_plans, formule « fidelite ») ; démonstration gratuite tant que Whop n'est pas ouvert.
--     La carte ne fonctionne (tampons, récompenses, relances) que si l'option ET l'abonnement principal sont actifs.
--  2. Réglages de la carte (merchants.loyalty_card, contrôlés par is_valid_loyalty_card) : nom, couleur, icône,
--     tampons (1 par visite validée) ou points (par visite et / ou par euro dépensé, montant saisi en caisse),
--     1 à 4 paliers de récompense, bonus de bienvenue, 1 tampon par jour au plus, durée de validité des récompenses,
--     conditions, et relances par e-mail : « il ne manque plus que N … », récompense gagnée, « vous nous manquez ».
--  3. Compteur de chaque client (loyalty_members) tenu par la base à chaque visite validée ; récompenses datées,
--     avec date limite éventuelle (loyalty_rewards) ; historique lisible par le client.
--  4. Relances : file d'envoi (loyalty_mails), vidée par la fonction serveur « loyalty-mail » (tâche planifiée) ;
--     chaque relance est aussi une notification dans l'appli. Le client peut refuser ces e-mails (pour un restaurant
--     ou pour tous, lien de désinscription dans chaque e-mail).
-- Les cartes de la version 1 (loyalty_goal / loyalty_reward) sont reprises, avec les tampons déjà gagnés.
-- =============================================================================
begin;

-- Les relais publics appelés par le serveur (fonction « loyalty-mail ») passent par le schéma « private »
grant usage on schema private to service_role;

-- -----------------------------------------------------------------------------
-- 1. Option payante : tarif Whop à part et abonnement de l'option
-- -----------------------------------------------------------------------------
alter table public.billing_plans drop constraint billing_plans_tier_check;
alter table public.billing_plans add constraint billing_plans_tier_check check (tier in ('essentiel', 'premium', 'fidelite'));
-- Prix provisoire (45 € HT par mois) : à ajuster ici, sur Whop et dans les CGV, une fois décidé
insert into public.billing_plans (key, tier, period, price_cents) values ('fidelite_month', 'fidelite', 'month', 4500)
  on conflict (key) do nothing;
alter table public.billing_payments drop constraint billing_payments_plan_check;
alter table public.billing_payments add constraint billing_payments_plan_check
  check (plan in ('essentiel', 'premium', 'sur_devis', 'fidelite'));

create table public.merchant_addons (
  merchant_id          uuid not null references public.merchants (id) on delete cascade,
  addon                text not null check (addon in ('loyalty')),
  mode                 text not null default 'demo' check (mode in ('demo', 'whop', 'manual')),
  status               text not null default 'active' check (status in ('active', 'past_due', 'canceled')),
  period               text not null default 'month' check (period in ('month', 'year')),
  whop_membership_id   text unique check (whop_membership_id ~ '^mem_[A-Za-z0-9]{4,60}$'),
  current_period_end   timestamptz,
  cancel_at_period_end boolean not null default false,
  manage_url           text check (char_length(manage_url) <= 500 and manage_url ~ '^https://[^\s"<>]+$'),
  started_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  primary key (merchant_id, addon)
);
comment on table public.merchant_addons is 'Options payantes du restaurateur (carte de fidélité). Whop : écrit par le serveur ; démonstration : par le restaurateur tant que le paiement Whop est fermé.';
alter table public.merchant_addons enable row level security;
revoke all on public.merchant_addons from anon, authenticated;
grant all on public.merchant_addons to service_role;
grant select, delete on public.merchant_addons to authenticated;
grant insert (merchant_id, addon) on public.merchant_addons to authenticated;
create policy "options : le restaurateur voit les siennes" on public.merchant_addons for select to authenticated
  using (private.is_merchant_owner(merchant_id));
-- Démonstration : activée par le restaurateur, seulement tant que le paiement Whop est fermé, avec un abonnement en cours
create policy "options : démonstration" on public.merchant_addons for insert to authenticated
  with check (private.is_merchant_owner(merchant_id) and mode = 'demo' and status = 'active'
    and not exists (select 1 from public.billing_settings b where b.whop_live)
    and exists (select 1 from public.merchant_subscriptions s where s.merchant_id = merchant_addons.merchant_id and s.status <> 'canceled'));
create policy "options : arrêt de la démonstration" on public.merchant_addons for delete to authenticated
  using (private.is_merchant_owner(merchant_id) and mode = 'demo');

-- -----------------------------------------------------------------------------
-- 2. Réglages de la carte
-- -----------------------------------------------------------------------------
create or replace function private.json_int(v jsonb, lo integer, hi integer)
returns boolean language sql immutable set search_path = '' as $$
  select jsonb_typeof(v) = 'number' and (v #>> '{}')::numeric = trunc((v #>> '{}')::numeric)
     and (v #>> '{}')::numeric between lo and hi
$$;

/**
 * Carte valide ? (clés connues seulement, textes bornés, paliers croissants, relances cohérentes)
 * { name, unit: visit|point, per_visit, per_euro, rewards: [{at, label}], welcome, daily_limit, reward_days,
 *   color, icon, terms, mail: { near: [N…], delay, reward, back_days, note } }
 */
create or replace function public.is_valid_loyalty_card(c jsonb)
returns boolean language plpgsql immutable set search_path = '' as $$
declare
  unit text;
  r jsonb;
  prev integer := 0;
  goal integer;
  n integer;
  mail jsonb;
begin
  if c is null or jsonb_typeof(c) <> 'object' then return false; end if;
  if exists (select 1 from jsonb_object_keys(c) k where k not in
      ('name', 'unit', 'per_visit', 'per_euro', 'rewards', 'welcome', 'daily_limit', 'reward_days', 'color', 'icon', 'terms', 'mail')) then
    return false;
  end if;
  if jsonb_typeof(c -> 'name') is distinct from 'string' or char_length(btrim(c ->> 'name')) not between 2 and 40 then return false; end if;
  unit := c ->> 'unit';
  if jsonb_typeof(c -> 'unit') is distinct from 'string' or unit not in ('visit', 'point') then return false; end if;

  -- Paliers : 1 à 4, strictement croissants ; le dernier est l'objectif de la carte (puis elle repart de zéro)
  if jsonb_typeof(c -> 'rewards') is distinct from 'array' or jsonb_array_length(c -> 'rewards') not between 1 and 4 then return false; end if;
  for r in select x from jsonb_array_elements(c -> 'rewards') x loop
    if jsonb_typeof(r) <> 'object' or exists (select 1 from jsonb_object_keys(r) k where k not in ('at', 'label')) then return false; end if;
    if not private.json_int(r -> 'at', prev + 1, case unit when 'visit' then 50 else 10000 end) then return false; end if;
    if jsonb_typeof(r -> 'label') is distinct from 'string' or char_length(btrim(r ->> 'label')) not between 3 and 60 then return false; end if;
    prev := (r ->> 'at')::integer;
  end loop;
  goal := prev;
  if goal < 2 then return false; end if;

  -- Gain : un tampon par visite, ou des points par visite et / ou par euro
  if unit = 'visit' then
    if c ? 'per_visit' and not private.json_int(c -> 'per_visit', 1, 1) then return false; end if;
    if c ? 'per_euro' and not private.json_int(c -> 'per_euro', 0, 0) then return false; end if;
  else
    if c ? 'per_visit' and not private.json_int(c -> 'per_visit', 0, 1000) then return false; end if;
    if c ? 'per_euro' and not private.json_int(c -> 'per_euro', 0, 100) then return false; end if;
    if coalesce((c ->> 'per_visit')::integer, 0) + coalesce((c ->> 'per_euro')::integer, 0) < 1 then return false; end if;
  end if;
  if c ? 'welcome' and not private.json_int(c -> 'welcome', 0, goal - 1) then return false; end if;
  if c ? 'daily_limit' and jsonb_typeof(c -> 'daily_limit') <> 'boolean' then return false; end if;
  if c ? 'reward_days' and jsonb_typeof(c -> 'reward_days') <> 'null' and not private.json_int(c -> 'reward_days', 7, 365) then return false; end if;
  if c ? 'color' and (jsonb_typeof(c -> 'color') <> 'string'
      or c ->> 'color' not in ('ink', 'orange', 'tomato', 'berry', 'plum', 'ocean', 'forest', 'espresso', 'gold')) then return false; end if;
  if c ? 'icon' and (jsonb_typeof(c -> 'icon') <> 'string'
      or c ->> 'icon' not in ('⭐', '☕', '🍔', '🍕', '🌮', '🥙', '🍜', '🍣', '🧁', '🍩', '🥐', '🍦', '🍟', '🥗', '🔥', '🎁')) then return false; end if;
  if c ? 'terms' and (jsonb_typeof(c -> 'terms') <> 'string' or char_length(c ->> 'terms') > 200) then return false; end if;

  -- Relances par e-mail
  if c ? 'mail' then
    mail := c -> 'mail';
    if jsonb_typeof(mail) <> 'object' or exists (select 1 from jsonb_object_keys(mail) k where k not in ('near', 'delay', 'reward', 'back_days', 'note')) then
      return false;
    end if;
    if mail ? 'near' then
      if jsonb_typeof(mail -> 'near') <> 'array' or jsonb_array_length(mail -> 'near') > 3 then return false; end if;
      for r in select x from jsonb_array_elements(mail -> 'near') x loop
        if not private.json_int(r, 1, goal - 1) then return false; end if;
      end loop;
      select count(distinct x) into n from jsonb_array_elements(mail -> 'near') x;
      if n <> jsonb_array_length(mail -> 'near') then return false; end if;
    end if;
    if mail ? 'delay' and not (private.json_int(mail -> 'delay', 0, 7) and (mail ->> 'delay')::integer in (0, 1, 3, 7)) then return false; end if;
    if mail ? 'reward' and jsonb_typeof(mail -> 'reward') <> 'boolean' then return false; end if;
    if mail ? 'back_days' and jsonb_typeof(mail -> 'back_days') <> 'null' and not private.json_int(mail -> 'back_days', 14, 180) then return false; end if;
    if mail ? 'note' and (jsonb_typeof(mail -> 'note') <> 'string' or char_length(mail ->> 'note') > 280) then return false; end if;
  end if;
  return true;
exception when others then
  return false;
end;
$$;
grant execute on function public.is_valid_loyalty_card(jsonb) to anon, authenticated, service_role;

alter table public.merchants
  add column loyalty_card   jsonb check (loyalty_card is null or public.is_valid_loyalty_card(loyalty_card)),
  add column loyalty_paused boolean not null default false,
  add column loyalty_active boolean not null default false;
comment on column public.merchants.loyalty_card is 'Réglages de la carte de fidélité (voir is_valid_loyalty_card). Modifiable par le restaurateur.';
comment on column public.merchants.loyalty_paused is 'Carte mise en pause par le restaurateur (option conservée).';
comment on column public.merchants.loyalty_active is 'Carte en service : réglée, pas en pause, option et abonnement actifs. Tenu par la base uniquement.';
grant update (loyalty_card, loyalty_paused) on public.merchants to authenticated;

-- -----------------------------------------------------------------------------
-- 3. Clients de la carte et récompenses
-- -----------------------------------------------------------------------------
create table public.loyalty_members (
  merchant_id    uuid not null references public.merchants (id) on delete cascade,
  user_id        uuid not null references auth.users (id) on delete cascade,
  balance        integer not null default 0 check (balance >= 0),          -- tampons ou points du cycle en cours
  visits         integer not null default 0 check (visits >= 0),           -- visites qui ont donné un tampon / des points
  points_total   integer not null default 0 check (points_total >= 0),
  rewards_earned integer not null default 0 check (rewards_earned >= 0),
  mails          boolean not null default true,                            -- relances de ce restaurant acceptées
  joined_at      timestamptz not null default now(),
  last_at        timestamptz,                                              -- dernier gain
  last_visit_at  timestamptz,                                              -- dernière visite validée
  primary key (merchant_id, user_id)
);
create index loyalty_members_user_idx on public.loyalty_members (user_id);
create index loyalty_members_visit_idx on public.loyalty_members (merchant_id, last_visit_at);
comment on table public.loyalty_members is 'Carte de fidélité de chaque client chez chaque restaurant (solde tenu par la base). Le client voit les siennes ; le restaurateur, des totaux.';
alter table public.loyalty_members enable row level security;
revoke all on public.loyalty_members from anon, authenticated;
grant all on public.loyalty_members to service_role;
grant select on public.loyalty_members to authenticated;
create policy "fidélité : le client voit ses cartes" on public.loyalty_members for select to authenticated
  using (user_id = (select auth.uid()));

alter table public.loyalty_rewards
  add column expires_at timestamptz,
  add column level smallint check (level between 1 and 4);
alter table public.loyalty_rewards drop constraint loyalty_rewards_reward_check;
alter table public.loyalty_rewards add constraint loyalty_rewards_reward_check check (char_length(reward) between 1 and 60);
create index loyalty_rewards_open_idx on public.loyalty_rewards (merchant_id, user_id) where used_at is null;

-- Historique : points donnés à chaque visite, montant saisi en caisse (cartes à points)
alter table public.visits
  add column loyalty_points integer check (loyalty_points between 0 and 1000000),
  add column amount_cents integer check (amount_cents between 1 and 100000);
alter table public.visit_passes add column purchase_cents integer check (purchase_cents between 1 and 100000);

-- Reprise des cartes de la version 1 (règle, tampons déjà gagnés, option offerte en démonstration)
update public.merchants set loyalty_card = jsonb_build_object(
    'name', 'Carte de fidélité', 'unit', 'visit', 'color', 'ink', 'icon', '⭐',
    'rewards', jsonb_build_array(jsonb_build_object('at', loyalty_goal, 'label', btrim(loyalty_reward))),
    'mail', jsonb_build_object('near', '[]'::jsonb, 'delay', 0, 'reward', true))
  where loyalty_goal is not null and loyalty_reward is not null;
insert into public.loyalty_members (merchant_id, user_id, balance, visits, points_total, joined_at, last_at, last_visit_at)
select v.merchant_id, v.user_id,
       least(private.loyalty_stamps(v.merchant_id, v.user_id), max(m.loyalty_goal) - 1),
       count(*)::int, count(*)::int, min(v.visited_at), max(v.visited_at), max(v.visited_at)
  from public.visits v join public.merchants m on m.id = v.merchant_id
 where m.loyalty_since is not null and m.loyalty_goal is not null and v.visited_at >= m.loyalty_since
 group by v.merchant_id, v.user_id
on conflict do nothing;
update public.loyalty_members mem set rewards_earned = (select count(*) from public.loyalty_rewards r where r.merchant_id = mem.merchant_id and r.user_id = mem.user_id);
insert into public.merchant_addons (merchant_id, addon, mode, status)
select id, 'loyalty', 'demo', 'active' from public.merchants where loyalty_card is not null
on conflict do nothing;

drop trigger if exists merchants_loyalty_since on public.merchants;
drop function if exists private.merchants_loyalty_since();
alter table public.merchants drop constraint if exists merchants_loyalty_check;
alter table public.merchants drop column loyalty_goal, drop column loyalty_reward;
drop function if exists private.loyalty_stamps(uuid, uuid);

-- -----------------------------------------------------------------------------
-- 4. Carte en service : tenu par la base (réglages, pause, option, abonnement)
-- -----------------------------------------------------------------------------
create or replace function private.loyalty_should_run(p_merchant_id uuid, p_card jsonb, p_paused boolean)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_card is not null and not p_paused
     and exists (select 1 from public.merchant_addons a where a.merchant_id = p_merchant_id and a.addon = 'loyalty' and a.status in ('active', 'past_due'))
     and exists (select 1 from public.merchant_subscriptions s where s.merchant_id = p_merchant_id and s.status <> 'canceled')
$$;
revoke all on function private.loyalty_should_run(uuid, jsonb, boolean) from public;

-- Réglages modifiés : carte en service ou non ; unité changée → compteurs à zéro ; objectif baissé → soldes ramenés sous l'objectif
create or replace function private.merchants_loyalty_card()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  new.loyalty_active := private.loyalty_should_run(new.id, new.loyalty_card, new.loyalty_paused);
  if new.loyalty_card is not null and (tg_op = 'INSERT' or old.loyalty_card is null) then
    new.loyalty_since := now();
  elsif tg_op = 'UPDATE' and new.loyalty_card is not null and (old.loyalty_card ->> 'unit') is distinct from (new.loyalty_card ->> 'unit') then
    new.loyalty_since := now();
  end if;
  return new;
end;
$$;
revoke all on function private.merchants_loyalty_card() from public;
create trigger merchants_loyalty_card before insert or update of loyalty_card, loyalty_paused, loyalty_active on public.merchants
  for each row execute function private.merchants_loyalty_card();

create or replace function private.merchants_loyalty_card_after()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  goal integer := (new.loyalty_card -> 'rewards' -> -1 ->> 'at')::integer;
begin
  if new.loyalty_card is null then return null; end if;
  if (old.loyalty_card ->> 'unit') is distinct from (new.loyalty_card ->> 'unit') and old.loyalty_card is not null then
    update public.loyalty_members set balance = 0 where merchant_id = new.id and balance <> 0;
  elsif goal is not null then
    update public.loyalty_members set balance = goal - 1 where merchant_id = new.id and balance >= goal;
  end if;
  return null;
end;
$$;
revoke all on function private.merchants_loyalty_card_after() from public;
create trigger merchants_loyalty_card_after after update of loyalty_card on public.merchants
  for each row execute function private.merchants_loyalty_card_after();

-- Option ou abonnement changé : la carte est remise en service ou arrêtée
create or replace function private.sync_loyalty_active()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := case when tg_op = 'DELETE' then old.merchant_id else new.merchant_id end;
begin
  update public.merchants m set loyalty_active = private.loyalty_should_run(m.id, m.loyalty_card, m.loyalty_paused)
   where m.id = v_id and m.loyalty_active is distinct from private.loyalty_should_run(m.id, m.loyalty_card, m.loyalty_paused);
  return null;
end;
$$;
revoke all on function private.sync_loyalty_active() from public;
create trigger merchant_addons_sync after insert or update or delete on public.merchant_addons
  for each row execute function private.sync_loyalty_active();
create trigger merchant_subscriptions_loyalty after insert or update of status on public.merchant_subscriptions
  for each row execute function private.sync_loyalty_active();
update public.merchants m set loyalty_active = private.loyalty_should_run(m.id, m.loyalty_card, m.loyalty_paused) where m.loyalty_card is not null;

-- -----------------------------------------------------------------------------
-- 5. Relances : préférences du client, file d'envoi
-- -----------------------------------------------------------------------------
alter table public.profiles
  add column loyalty_emails boolean not null default true,
  add column email_token uuid not null default gen_random_uuid();
create unique index profiles_email_token_idx on public.profiles (email_token);
comment on column public.profiles.loyalty_emails is 'Relances des cartes de fidélité acceptées par e-mail (lien de désinscription dans chaque e-mail).';
comment on column public.profiles.email_token is 'Jeton tiré au hasard du lien « Ne plus recevoir ces e-mails ».';
grant update (loyalty_emails) on public.profiles to authenticated;

alter table public.notifications drop constraint notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check check (kind in ('promo', 'story', 'review', 'reply', 'loyalty'));

create table public.loyalty_mails (
  id          uuid primary key default gen_random_uuid(),
  merchant_id uuid not null references public.merchants (id) on delete cascade,
  user_id     uuid not null references auth.users (id) on delete cascade,
  kind        text not null check (kind in ('near', 'reward', 'back')),
  remaining   integer check (remaining >= 0),
  reward      text check (char_length(reward) <= 60),
  status      text not null default 'pending' check (status in ('pending', 'sending', 'sent', 'skipped', 'failed')),
  send_after  timestamptz not null default now(),
  attempts    smallint not null default 0,
  created_at  timestamptz not null default now(),
  claimed_at  timestamptz,
  sent_at     timestamptz,
  note        text check (char_length(note) <= 200)
);
create index loyalty_mails_due_idx on public.loyalty_mails (send_after) where status = 'pending';
create index loyalty_mails_member_idx on public.loyalty_mails (merchant_id, user_id, created_at desc);
create index loyalty_mails_user_idx on public.loyalty_mails (user_id);
comment on table public.loyalty_mails is 'Relances de fidélité à envoyer (e-mail + notification). Réservé au serveur ; effacées après 180 jours.';
alter table public.loyalty_mails enable row level security;
revoke all on public.loyalty_mails from anon, authenticated;
grant all on public.loyalty_mails to service_role;
create policy "loyalty_mails : aucun accès direct" on public.loyalty_mails
  as restrictive for all to anon, authenticated using (false) with check (false);

-- Prochain palier d'une carte au-delà d'un solde : { at, label, level }
create or replace function private.loyalty_next(p_card jsonb, p_balance integer)
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object('at', (x ->> 'at')::int, 'label', x ->> 'label', 'level', i)
    from jsonb_array_elements(p_card -> 'rewards') with ordinality t(x, i)
   where (x ->> 'at')::int > p_balance order by i limit 1
$$;

-- -----------------------------------------------------------------------------
-- 6. Gain de tampons / points (appelé par la validation du QR code et par la saisie du montant en caisse)
-- -----------------------------------------------------------------------------
create or replace function private.loyalty_credit(p_merchant uuid, p_user uuid, p_points integer, p_visit boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  m public.merchants;
  c jsonb;
  mem public.loyalty_members;
  goal integer;
  old integer;
  bal integer;
  delta integer;
  welcome integer := 0;
  limited boolean := false;
  r record;
  earned jsonb := '[]'::jsonb;
  n_earned integer := 0;
  v_days integer;
  nxt jsonb;
  old_remaining integer;
  remaining integer;
  v_near integer;
begin
  select * into m from public.merchants where id = p_merchant;
  if not found or not m.loyalty_active then return null; end if;
  c := m.loyalty_card;
  goal := (c -> 'rewards' -> -1 ->> 'at')::integer;
  v_days := nullif(c ->> 'reward_days', '')::integer;

  insert into public.loyalty_members (merchant_id, user_id) values (p_merchant, p_user) on conflict do nothing;
  select * into mem from public.loyalty_members where merchant_id = p_merchant and user_id = p_user for update;

  delta := greatest(0, coalesce(p_points, 0));
  if p_visit then
    if coalesce((c ->> 'daily_limit')::boolean, false) and mem.last_visit_at is not null
       and (mem.last_visit_at at time zone 'Europe/Paris')::date = (now() at time zone 'Europe/Paris')::date then
      limited := true;
      delta := 0;
    elsif mem.visits = 0 then
      welcome := coalesce((c ->> 'welcome')::integer, 0);
      delta := delta + welcome;
    end if;
  end if;

  old := least(mem.balance, goal - 1);
  old_remaining := (private.loyalty_next(c, old) ->> 'at')::integer - old;
  bal := old + delta;
  -- Paliers franchis ; au dernier, la carte repart de zéro (10 récompenses au plus d'un coup)
  loop
    for r in select (x ->> 'at')::integer as at, btrim(x ->> 'label') as label, i::smallint as lvl
               from jsonb_array_elements(c -> 'rewards') with ordinality t(x, i) order by i loop
      if r.at > old and r.at <= bal and n_earned < 10 then
        insert into public.loyalty_rewards (merchant_id, user_id, reward, level, expires_at)
        values (p_merchant, p_user, r.label, r.lvl, case when v_days is null then null else now() + make_interval(days => v_days) end);
        earned := earned || to_jsonb(r.label);
        n_earned := n_earned + 1;
      end if;
    end loop;
    exit when bal < goal or n_earned >= 10;
    bal := bal - goal;
    old := 0;
  end loop;
  if bal >= goal then bal := bal % goal; end if;

  update public.loyalty_members set
    balance = bal,
    visits = visits + (p_visit and not limited)::int,
    points_total = points_total + delta,
    rewards_earned = rewards_earned + n_earned,
    last_at = case when delta > 0 then now() else last_at end,
    last_visit_at = case when p_visit then now() else last_visit_at end
  where merchant_id = p_merchant and user_id = p_user;

  nxt := private.loyalty_next(c, bal);
  remaining := (nxt ->> 'at')::integer - bal;

  -- Relances : celles en attente ne servent plus (le client est revenu) ; puis récompense gagnée ou « plus que N »
  if delta > 0 then
    update public.loyalty_mails set status = 'skipped', note = 'Client revenu entre-temps'
     where merchant_id = p_merchant and user_id = p_user and status = 'pending' and kind in ('near', 'back');
    if n_earned > 0 then
      if coalesce((c -> 'mail' ->> 'reward')::boolean, false) then
        insert into public.loyalty_mails (merchant_id, user_id, kind, remaining, reward)
        values (p_merchant, p_user, 'reward', remaining, earned ->> (jsonb_array_length(earned) - 1));
      end if;
    elsif jsonb_typeof(c -> 'mail' -> 'near') = 'array' then
      select min(x::integer) into v_near from jsonb_array_elements_text(c -> 'mail' -> 'near') x
       where x::integer >= remaining and x::integer < old_remaining;
      if v_near is not null then
        insert into public.loyalty_mails (merchant_id, user_id, kind, remaining, reward, send_after)
        values (p_merchant, p_user, 'near', remaining, nxt ->> 'label',
                now() + make_interval(days => coalesce((c -> 'mail' ->> 'delay')::integer, 0)));
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'name', c ->> 'name', 'unit', c ->> 'unit', 'icon', c ->> 'icon', 'color', c ->> 'color',
    'balance', bal, 'goal', goal, 'gained', delta, 'welcome', welcome, 'limited', limited,
    'next', nxt || jsonb_build_object('remaining', remaining),
    'earned', earned,
    'needs_amount', coalesce((c ->> 'per_euro')::integer, 0) > 0,
    'available', (select coalesce(jsonb_agg(jsonb_build_object('id', rw.id, 'label', rw.reward, 'expires_at', rw.expires_at) order by rw.earned_at), '[]'::jsonb)
                    from public.loyalty_rewards rw
                   where rw.merchant_id = p_merchant and rw.user_id = p_user and rw.used_at is null
                     and (rw.expires_at is null or rw.expires_at > now())));
end;
$$;
revoke all on function private.loyalty_credit(uuid, uuid, integer, boolean) from public;

-- -----------------------------------------------------------------------------
-- 7. Validation d'un QR code (reprise de la version du 26 novembre ; fidélité : nouvelle carte)
-- -----------------------------------------------------------------------------
create or replace function private.redeem_visit_pass(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  me uuid := (select auth.uid());
  v_token text := private.normalize_visit_token(p_token);
  v_merchant uuid;
  p public.visit_passes;
  v_title text;
  v_recent timestamptz;
  v_count integer;
  v_promo_today boolean := false;
  m public.merchants;
  v_visit uuid;
  v_loyal jsonb;
  v_points integer;
  v_avail jsonb;
begin
  if me is null or not exists (select 1 from public.merchants mm where mm.user_id = me)
     and not exists (select 1 from public.merchant_staff s where s.user_id = me) then
    raise exception 'Scanner réservé aux restaurateurs' using errcode = '42501';
  end if;
  if v_token !~ '^[0-9A-HJKMNP-TV-Z]{10}$' then
    return jsonb_build_object('status', 'unknown');
  end if;

  select * into p from public.visit_passes vp where vp.token = v_token for update;
  if not found then
    return jsonb_build_object('status', 'unknown');
  end if;
  if not private.is_merchant_scanner(p.merchant_id) then
    return jsonb_build_object('status', 'other_restaurant');
  end if;
  v_merchant := p.merchant_id;
  if p.used_at is not null then
    return jsonb_build_object('status', 'used', 'used_at', p.used_at);
  end if;
  if p.expires_at <= now() then
    return jsonb_build_object('status', 'expired');
  end if;

  if p.promo_id is not null then
    select pr.title into v_title from public.promotions pr where pr.id = p.promo_id;
  end if;

  select max(v.visited_at) into v_recent from public.visits v
   where v.merchant_id = v_merchant and v.user_id = p.user_id and v.promo_id is not distinct from p.promo_id
     and v.visited_at > now() - interval '20 minutes';
  update public.visit_passes vp set used_at = now() where vp.token = v_token;
  if v_recent is not null then
    return jsonb_build_object('status', 'duplicate', 'minutes_ago', floor(extract(epoch from now() - v_recent) / 60)::int,
                              'promo_title', v_title);
  end if;

  if p.promo_id is not null then
    v_promo_today := exists (
      select 1 from public.visits v
       where v.merchant_id = v_merchant and v.user_id = p.user_id and v.promo_id = p.promo_id
         and (v.visited_at at time zone 'Europe/Paris')::date = (now() at time zone 'Europe/Paris')::date);
  end if;

  insert into public.visits (merchant_id, user_id, promo_id, promo_title)
  values (v_merchant, p.user_id, p.promo_id, v_title) returning id into v_visit;
  select count(*)::int into v_count from public.visits v where v.merchant_id = v_merchant and v.user_id = p.user_id;

  -- Carte de fidélité : tampon (ou points par visite) ; paliers et relances
  select * into m from public.merchants where id = v_merchant;
  if m.loyalty_active then
    v_points := case when m.loyalty_card ->> 'unit' = 'visit' then 1 else coalesce((m.loyalty_card ->> 'per_visit')::integer, 0) end;
    v_loyal := private.loyalty_credit(v_merchant, p.user_id, v_points, true);
    if v_loyal is not null and (v_loyal ->> 'gained')::integer > 0 then
      update public.visits set loyalty_points = (v_loyal ->> 'gained')::integer where id = v_visit;
    end if;
  elsif m.loyalty_card is not null then
    -- Carte en pause ou arrêtée : rien n'est crédité, mais les récompenses déjà gagnées restent à remettre
    select coalesce(jsonb_agg(jsonb_build_object('id', rw.id, 'label', rw.reward, 'expires_at', rw.expires_at) order by rw.earned_at), '[]'::jsonb)
      into v_avail
      from public.loyalty_rewards rw
     where rw.merchant_id = v_merchant and rw.user_id = p.user_id and rw.used_at is null
       and (rw.expires_at is null or rw.expires_at > now());
    if jsonb_array_length(v_avail) > 0 then
      v_loyal := jsonb_build_object('name', m.loyalty_card ->> 'name', 'unit', m.loyalty_card ->> 'unit', 'icon', m.loyalty_card ->> 'icon',
        'color', m.loyalty_card ->> 'color', 'paused', true, 'gained', 0, 'earned', '[]'::jsonb, 'needs_amount', false, 'available', v_avail);
    end if;
  end if;

  return jsonb_build_object('status', 'ok', 'visit_number', v_count, 'promo_title', v_title,
                            'promo_used_today', v_promo_today, 'loyalty', v_loyal);
end $$;

-- Carte à points : montant de l'addition saisi en caisse après le scan (une fois par QR code, dans les 30 minutes)
create or replace function private.loyalty_add_purchase(p_token text, p_amount_cents integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_token text := private.normalize_visit_token(p_token);
  p public.visit_passes;
  m public.merchants;
  v_points integer;
  v_loyal jsonb;
begin
  if p_amount_cents is null or p_amount_cents not between 1 and 100000 then
    raise exception 'Montant invalide (de 0,01 € à 1 000 €).' using errcode = '22023';
  end if;
  select * into p from public.visit_passes vp where vp.token = v_token for update;
  if not found or not private.is_merchant_scanner(p.merchant_id) or p.used_at is null or p.used_at < now() - interval '30 minutes' then
    raise exception 'Scannez de nouveau le QR code du client.' using errcode = '42501';
  end if;
  if p.purchase_cents is not null then
    raise exception 'Le montant de ce passage est déjà enregistré.' using errcode = '23505';
  end if;
  select * into m from public.merchants where id = p.merchant_id;
  if not m.loyalty_active or m.loyalty_card ->> 'unit' <> 'point' or coalesce((m.loyalty_card ->> 'per_euro')::integer, 0) = 0 then
    raise exception 'Votre carte de fidélité ne compte pas de points par euro.' using errcode = '22023';
  end if;
  update public.visit_passes set purchase_cents = p_amount_cents where token = v_token;
  v_points := floor(p_amount_cents * (m.loyalty_card ->> 'per_euro')::integer / 100.0)::integer;
  v_loyal := private.loyalty_credit(p.merchant_id, p.user_id, v_points, false);
  update public.visits v set amount_cents = p_amount_cents, loyalty_points = coalesce(v.loyalty_points, 0) + v_points
   where v.id = (select id from public.visits x where x.merchant_id = p.merchant_id and x.user_id = p.user_id
                   and x.visited_at >= p.used_at - interval '1 minute' order by x.visited_at desc limit 1);
  return v_loyal;
end;
$$;
revoke all on function private.loyalty_add_purchase(text, integer) from public;
grant execute on function private.loyalty_add_purchase(text, integer) to authenticated;
create or replace function public.loyalty_add_purchase(p_token text, p_amount_cents integer)
returns jsonb language sql volatile security invoker set search_path = '' as $$ select private.loyalty_add_purchase(p_token, p_amount_cents) $$;
revoke all on function public.loyalty_add_purchase(text, integer) from public, anon;
grant execute on function public.loyalty_add_purchase(text, integer) to authenticated;

-- Récompense remise en caisse : celle choisie (ou la plus ancienne), à partir du QR code qui vient d'être scanné
drop function if exists public.use_loyalty_reward(text);
drop function if exists private.use_loyalty_reward(text);
create or replace function private.use_loyalty_reward(p_token text, p_reward_id uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_token text := private.normalize_visit_token(p_token);
  p public.visit_passes;
  v_id uuid;
  v_label text;
begin
  select * into p from public.visit_passes vp where vp.token = v_token;
  if not found or not private.is_merchant_scanner(p.merchant_id) or p.used_at is null or p.used_at < now() - interval '30 minutes' then
    raise exception 'Récompense introuvable : scannez de nouveau le QR code du client.' using errcode = '42501';
  end if;
  select r.id, r.reward into v_id, v_label from public.loyalty_rewards r
   where r.merchant_id = p.merchant_id and r.user_id = p.user_id and r.used_at is null
     and (r.expires_at is null or r.expires_at > now()) and (p_reward_id is null or r.id = p_reward_id)
   order by r.earned_at limit 1 for update;
  if v_id is null then return jsonb_build_object('status', 'none'); end if;
  update public.loyalty_rewards set used_at = now() where id = v_id;
  return jsonb_build_object('status', 'ok', 'label', v_label, 'remaining',
    (select count(*) from public.loyalty_rewards r where r.merchant_id = p.merchant_id and r.user_id = p.user_id and r.used_at is null
        and (r.expires_at is null or r.expires_at > now())));
end;
$$;
revoke all on function private.use_loyalty_reward(text, uuid) from public;
grant execute on function private.use_loyalty_reward(text, uuid) to authenticated;
create or replace function public.use_loyalty_reward(p_token text, p_reward_id uuid default null)
returns jsonb language sql volatile security invoker set search_path = '' as $$ select private.use_loyalty_reward(p_token, p_reward_id) $$;
revoke all on function public.use_loyalty_reward(text, uuid) from public, anon;
grant execute on function public.use_loyalty_reward(text, uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 8. Ce que voit le client
-- -----------------------------------------------------------------------------
-- Carte publique d'un restaurant (règles, apparence) : ce que la fiche affiche à tous
create or replace function private.loyalty_public(c jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object('name', c ->> 'name', 'unit', c ->> 'unit', 'per_visit', coalesce((c ->> 'per_visit')::int, case when c ->> 'unit' = 'visit' then 1 else 0 end),
    'per_euro', coalesce((c ->> 'per_euro')::int, 0), 'rewards', c -> 'rewards', 'goal', (c -> 'rewards' -> -1 ->> 'at')::int,
    'welcome', coalesce((c ->> 'welcome')::int, 0), 'daily_limit', coalesce((c ->> 'daily_limit')::boolean, false),
    'reward_days', nullif(c ->> 'reward_days', '')::int, 'color', coalesce(c ->> 'color', 'ink'), 'icon', coalesce(c ->> 'icon', '⭐'),
    'terms', coalesce(c ->> 'terms', ''))
$$;

-- Ma carte chez ce restaurant : solde, prochain palier, récompenses à demander, historique récent
create or replace function private.my_loyalty(p_merchant_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := (select auth.uid());
  m public.merchants;
  mem public.loyalty_members;
  bal integer := 0;
  nxt jsonb;
  avail jsonb;
begin
  if me is null then return null; end if;
  select * into m from public.merchants where id = p_merchant_id;
  if not found or m.loyalty_card is null then return null; end if;
  select * into mem from public.loyalty_members where merchant_id = p_merchant_id and user_id = me;
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'label', r.reward, 'level', r.level, 'earned_at', r.earned_at, 'expires_at', r.expires_at)
                  order by r.earned_at), '[]'::jsonb) into avail
    from public.loyalty_rewards r
   where r.merchant_id = p_merchant_id and r.user_id = me and r.used_at is null and (r.expires_at is null or r.expires_at > now());
  if not m.loyalty_active and jsonb_array_length(avail) = 0 then return null; end if;
  if mem.user_id is not null then bal := least(mem.balance, (m.loyalty_card -> 'rewards' -> -1 ->> 'at')::int - 1); end if;
  nxt := private.loyalty_next(m.loyalty_card, bal);
  return private.loyalty_public(m.loyalty_card) || jsonb_build_object(
    'active', m.loyalty_active, 'member', mem.user_id is not null,
    'balance', bal, 'next', nxt || jsonb_build_object('remaining', (nxt ->> 'at')::int - bal),
    'visits', coalesce(mem.visits, 0), 'rewards_earned', coalesce(mem.rewards_earned, 0),
    'joined_at', mem.joined_at, 'last_at', mem.last_visit_at, 'mails', coalesce(mem.mails, true),
    'available', avail,
    'history', (select coalesce(jsonb_agg(h order by h ->> 'at' desc), '[]'::jsonb) from (
        (select jsonb_build_object('kind', 'visit', 'at', v.visited_at, 'points', v.loyalty_points, 'amount_cents', v.amount_cents) h
           from public.visits v
          where v.merchant_id = p_merchant_id and v.user_id = me
          order by v.visited_at desc limit 12)
        union all
        (select jsonb_build_object('kind', 'reward', 'at', r.earned_at, 'label', r.reward)
           from public.loyalty_rewards r where r.merchant_id = p_merchant_id and r.user_id = me order by r.earned_at desc limit 6)
        union all
        (select jsonb_build_object('kind', 'used', 'at', r.used_at, 'label', r.reward)
           from public.loyalty_rewards r where r.merchant_id = p_merchant_id and r.user_id = me and r.used_at is not null order by r.used_at desc limit 6)
      ) q));
end;
$$;
revoke all on function private.my_loyalty(uuid) from public;
grant execute on function private.my_loyalty(uuid) to authenticated;
create or replace function public.my_loyalty(p_merchant_id uuid)
returns jsonb language sql stable security invoker set search_path = '' as $$ select private.my_loyalty(p_merchant_id) $$;
revoke all on function public.my_loyalty(uuid) from public, anon;
grant execute on function public.my_loyalty(uuid) to authenticated;

-- Toutes mes cartes (onglet « Mes cartes de fidélité » du profil)
create or replace function private.my_loyalty_cards()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(card order by (card ->> 'available_count')::int > 0 desc, card ->> 'last_at' desc nulls last), '[]'::jsonb)
  from (
    select private.loyalty_public(m.loyalty_card) || jsonb_build_object(
      'merchant_id', m.id, 'merchant_name', m.name, 'category', m.category, 'active', m.loyalty_active,
      'balance', least(mem.balance, (m.loyalty_card -> 'rewards' -> -1 ->> 'at')::int - 1),
      'next', private.loyalty_next(m.loyalty_card, least(mem.balance, (m.loyalty_card -> 'rewards' -> -1 ->> 'at')::int - 1)),
      'visits', mem.visits, 'last_at', mem.last_visit_at, 'mails', mem.mails,
      'available_count', (select count(*) from public.loyalty_rewards r where r.merchant_id = m.id and r.user_id = mem.user_id
                            and r.used_at is null and (r.expires_at is null or r.expires_at > now()))) as card
      from public.loyalty_members mem join public.merchants m on m.id = mem.merchant_id
     where mem.user_id = (select auth.uid()) and m.loyalty_card is not null and m.status = 'published'
  ) q
  where (card ->> 'active')::boolean or (card ->> 'available_count')::int > 0
$$;
revoke all on function private.my_loyalty_cards() from public;
grant execute on function private.my_loyalty_cards() to authenticated;
create or replace function public.my_loyalty_cards()
returns jsonb language sql stable security invoker set search_path = '' as $$ select private.my_loyalty_cards() $$;
revoke all on function public.my_loyalty_cards() from public, anon;
grant execute on function public.my_loyalty_cards() to authenticated;

-- Relances d'un restaurant acceptées ou non (le client, sur sa carte)
create or replace function private.set_loyalty_mails(p_merchant_id uuid, p_on boolean)
returns boolean language sql volatile security definer set search_path = '' as $$
  update public.loyalty_members set mails = coalesce(p_on, true)
   where merchant_id = p_merchant_id and user_id = (select auth.uid()) returning mails
$$;
revoke all on function private.set_loyalty_mails(uuid, boolean) from public;
grant execute on function private.set_loyalty_mails(uuid, boolean) to authenticated;
create or replace function public.set_loyalty_mails(p_merchant_id uuid, p_on boolean)
returns boolean language sql volatile security invoker set search_path = '' as $$ select private.set_loyalty_mails(p_merchant_id, p_on) $$;
revoke all on function public.set_loyalty_mails(uuid, boolean) from public, anon;
grant execute on function public.set_loyalty_mails(uuid, boolean) to authenticated;

-- Lien « Ne plus recevoir ces e-mails » (sans connexion : le jeton du lien suffit, il ne permet rien d'autre)
create or replace function private.loyalty_unsubscribe(p_token uuid)
returns boolean language sql volatile security definer set search_path = '' as $$
  with u as (update public.profiles set loyalty_emails = false where email_token = p_token returning 1)
  select exists (select 1 from u)
$$;
revoke all on function private.loyalty_unsubscribe(uuid) from public;
grant execute on function private.loyalty_unsubscribe(uuid) to anon, authenticated, service_role;
create or replace function public.loyalty_unsubscribe(p_token uuid)
returns boolean language sql volatile security invoker set search_path = '' as $$ select private.loyalty_unsubscribe(p_token) $$;
revoke all on function public.loyalty_unsubscribe(uuid) from public;
grant execute on function public.loyalty_unsubscribe(uuid) to anon, authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 9. Ce que voit le restaurateur : des totaux (jamais la liste de ses clients)
-- -----------------------------------------------------------------------------
create or replace function private.my_loyalty_stats()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  m public.merchants;
  goal integer;
  near_max integer;
begin
  select * into m from public.merchants where user_id = (select auth.uid());
  if not found then raise exception 'Réservé aux restaurateurs' using errcode = '42501'; end if;
  goal := (m.loyalty_card -> 'rewards' -> -1 ->> 'at')::integer;
  near_max := coalesce((select max(x::int) from jsonb_array_elements_text(m.loyalty_card -> 'mail' -> 'near') x),
                       case when m.loyalty_card ->> 'unit' = 'visit' then 2 else greatest(1, goal / 5) end);
  return jsonb_build_object(
    'members',        (select count(*) from public.loyalty_members where merchant_id = m.id),
    'active_30',      (select count(*) from public.loyalty_members where merchant_id = m.id and last_visit_at > now() - interval '30 days'),
    'new_30',         (select count(*) from public.loyalty_members where merchant_id = m.id and joined_at > now() - interval '30 days'),
    'returning',      (select count(*) from public.loyalty_members where merchant_id = m.id and visits >= 2),
    'near',           (select count(*) from public.loyalty_members mem where mem.merchant_id = m.id and goal is not null
                         and ((private.loyalty_next(m.loyalty_card, least(mem.balance, goal - 1)) ->> 'at')::int - least(mem.balance, goal - 1)) <= near_max),
    'near_max',       near_max,
    'rewards_earned', (select count(*) from public.loyalty_rewards where merchant_id = m.id),
    'rewards_used',   (select count(*) from public.loyalty_rewards where merchant_id = m.id and used_at is not null),
    'rewards_open',   (select count(*) from public.loyalty_rewards where merchant_id = m.id and used_at is null and (expires_at is null or expires_at > now())),
    'mails_sent_30',  (select count(*) from public.loyalty_mails where merchant_id = m.id and status = 'sent' and sent_at > now() - interval '30 days'),
    'mails_pending',  (select count(*) from public.loyalty_mails where merchant_id = m.id and status in ('pending', 'sending')));
end;
$$;
revoke all on function private.my_loyalty_stats() from public;
grant execute on function private.my_loyalty_stats() to authenticated;
create or replace function public.my_loyalty_stats()
returns jsonb language sql stable security invoker set search_path = '' as $$ select private.my_loyalty_stats() $$;
revoke all on function public.my_loyalty_stats() from public, anon;
grant execute on function public.my_loyalty_stats() to authenticated;

-- -----------------------------------------------------------------------------
-- 10. Envoi des relances (fonction serveur « loyalty-mail », tâche planifiée) : serveur uniquement
-- -----------------------------------------------------------------------------
-- « Vous nous manquez » : clients sans visite depuis le nombre de jours choisi (une relance par absence)
create or replace function private.queue_loyalty_back()
returns integer language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  insert into public.loyalty_mails (merchant_id, user_id, kind, remaining, reward)
  select mem.merchant_id, mem.user_id, 'back',
         (private.loyalty_next(m.loyalty_card, least(mem.balance, (m.loyalty_card -> 'rewards' -> -1 ->> 'at')::int - 1)) ->> 'at')::int
           - least(mem.balance, (m.loyalty_card -> 'rewards' -> -1 ->> 'at')::int - 1),
         private.loyalty_next(m.loyalty_card, least(mem.balance, (m.loyalty_card -> 'rewards' -> -1 ->> 'at')::int - 1)) ->> 'label'
    from public.loyalty_members mem join public.merchants m on m.id = mem.merchant_id
   where m.loyalty_active and jsonb_typeof(m.loyalty_card -> 'mail' -> 'back_days') = 'number'
     and mem.last_visit_at < now() - make_interval(days => (m.loyalty_card -> 'mail' ->> 'back_days')::int)
     and mem.last_visit_at > now() - interval '365 days'
     and not exists (select 1 from public.loyalty_mails x where x.merchant_id = mem.merchant_id and x.user_id = mem.user_id
                       and x.kind = 'back' and x.created_at > mem.last_visit_at)
   limit 500;
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke all on function private.queue_loyalty_back() from public;

/**
 * Relances arrivées à échéance : vérifiées une à une (encore utiles ?), notification dans l'appli pour chacune,
 * puis renvoyées pour l'e-mail si le client l'accepte. p_notify_only : pas de service d'e-mail configuré.
 * Fait aussi le ménage (relances de plus de 180 jours, cartes sans activité depuis 2 ans).
 */
create or replace function private.claim_loyalty_mails(p_limit integer default 50, p_notify_only boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  r record;
  why text;
  out jsonb := '[]'::jsonb;
  unit_word text;
  title text;
  body text;
begin
  delete from public.loyalty_mails where created_at < now() - interval '180 days';
  -- Récompenses utilisées ou expirées : gardées 13 mois (comme les visites) ; celles à utiliser restent
  delete from public.loyalty_rewards
   where (used_at is not null and used_at < now() - interval '13 months')
      or (used_at is null and expires_at < now() - interval '13 months');
  delete from public.loyalty_members mem where coalesce(mem.last_at, mem.joined_at) < now() - interval '2 years'
     and not exists (select 1 from public.loyalty_rewards lr where lr.merchant_id = mem.merchant_id and lr.user_id = mem.user_id and lr.used_at is null);
  update public.loyalty_mails set status = 'skipped', note = 'Trop ancienne' where status = 'pending' and send_after < now() - interval '7 days';
  update public.loyalty_mails set status = 'pending', send_after = now() where status = 'sending' and claimed_at < now() - interval '1 hour';
  perform private.queue_loyalty_back();

  for r in
    select lm.*, m.name as merchant_name, m.loyalty_active, m.loyalty_card as card, m.status as m_status,
           mem.last_at as m_last_at, mem.last_visit_at as m_last_visit, mem.mails as m_mails, mem.balance as m_balance,
           p.first_name, p.loyalty_emails, p.email_token, u.email
      from public.loyalty_mails lm
      join public.merchants m on m.id = lm.merchant_id
      join public.profiles p on p.id = lm.user_id
      join auth.users u on u.id = lm.user_id
      left join public.loyalty_members mem on mem.merchant_id = lm.merchant_id and mem.user_id = lm.user_id
     where lm.status = 'pending' and lm.send_after <= now()
     order by lm.send_after
     limit greatest(1, least(coalesce(p_limit, 50), 200))
     for update of lm skip locked
  loop
    why := case
      when not r.loyalty_active or r.m_status <> 'published' then 'Carte arrêtée'
      when r.m_last_at is null then 'Client sans carte'
      when r.kind = 'near' and r.m_last_at > r.created_at then 'Client revenu entre-temps'
      when r.kind = 'back' and r.m_last_visit > r.created_at then 'Client revenu entre-temps'
      when r.kind = 'reward' and not exists (select 1 from public.loyalty_rewards rw where rw.merchant_id = r.merchant_id and rw.user_id = r.user_id
                                               and rw.used_at is null and (rw.expires_at is null or rw.expires_at > now())) then 'Récompense déjà utilisée'
    end;
    if why is not null then
      update public.loyalty_mails set status = 'skipped', note = why where id = r.id;
      continue;
    end if;

    -- Notification dans l'appli (une seule fois, même si l'e-mail est réessayé)
    if r.attempts = 0 then
      unit_word := case when r.card ->> 'unit' = 'visit'
                        then case when r.remaining > 1 then 'visites' else 'visite' end
                        else case when r.remaining > 1 then 'points' else 'point' end end;
      title := case r.kind
        when 'reward' then '🎉 Récompense gagnée chez ' || r.merchant_name
        when 'near' then '🎟️ Plus que ' || r.remaining || ' ' || unit_word || ' chez ' || r.merchant_name
        else '👋 ' || r.merchant_name || ' pense à vous' end;
      body := case r.kind
        when 'reward' then r.reward || ' vous attend : montrez votre QR code de visite en caisse.'
        when 'near' then 'Encore ' || r.remaining || ' ' || unit_word || ' et c''est : ' || r.reward || '.'
        else 'Votre carte de fidélité vous attend' || case when r.reward is not null then ' (prochaine récompense : ' || r.reward || ')' else '' end || '.' end;
      insert into public.notifications (user_id, merchant_id, kind, title, body)
      values (r.user_id, r.merchant_id, 'loyalty', left(title, 120), left(body, 200));
    end if;

    if p_notify_only or not r.loyalty_emails or not coalesce(r.m_mails, true) or r.email is null then
      update public.loyalty_mails set status = 'sent', sent_at = now(),
             note = case when p_notify_only then 'Notification seule (envoi d''e-mails non configuré)' else 'Notification seule (e-mails refusés)' end
       where id = r.id;
      continue;
    end if;
    update public.loyalty_mails set status = 'sending', attempts = attempts + 1, claimed_at = now() where id = r.id;
    out := out || jsonb_build_object(
      'id', r.id, 'kind', r.kind, 'email', r.email, 'first_name', r.first_name,
      'merchant_id', r.merchant_id, 'merchant_name', r.merchant_name,
      'card', private.loyalty_public(r.card), 'balance', r.m_balance, 'remaining', r.remaining, 'reward', r.reward,
      'note', coalesce(r.card -> 'mail' ->> 'note', ''), 'unsubscribe', r.email_token);
  end loop;
  return out;
end;
$$;
revoke all on function private.claim_loyalty_mails(integer, boolean) from public;
grant execute on function private.claim_loyalty_mails(integer, boolean) to service_role;
create or replace function public.claim_loyalty_mails(p_limit integer default 50, p_notify_only boolean default false)
returns jsonb language sql volatile security invoker set search_path = '' as $$ select private.claim_loyalty_mails(p_limit, p_notify_only) $$;
revoke all on function public.claim_loyalty_mails(integer, boolean) from public, anon, authenticated;
grant execute on function public.claim_loyalty_mails(integer, boolean) to service_role;

create or replace function private.finish_loyalty_mail(p_id uuid, p_ok boolean, p_error text default null)
returns void language sql volatile security definer set search_path = '' as $$
  update public.loyalty_mails set
    status = case when p_ok then 'sent' when attempts >= 3 then 'failed' else 'pending' end,
    sent_at = case when p_ok then now() end,
    send_after = case when p_ok then send_after else now() + interval '30 minutes' end,
    note = case when p_ok then null else left(p_error, 200) end
  where id = p_id and status = 'sending'
$$;
revoke all on function private.finish_loyalty_mail(uuid, boolean, text) from public;
grant execute on function private.finish_loyalty_mail(uuid, boolean, text) to service_role;
create or replace function public.finish_loyalty_mail(p_id uuid, p_ok boolean, p_error text default null)
returns void language sql volatile security invoker set search_path = '' as $$ select private.finish_loyalty_mail(p_id, p_ok, p_error) $$;
revoke all on function public.finish_loyalty_mail(uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.finish_loyalty_mail(uuid, boolean, text) to service_role;

commit;
