-- =============================================================================
-- Carte de fidélité personnalisable (5 décembre 2026)
--
--  1. Trois façons de régler la carte (loyalty_card.mode) : « par défaut » (tampons et récompense, le reste est
--     réglé pour le restaurateur), « simple » (couleurs, paliers, points…) ou « avancée » : couleur libre (texte
--     blanc ou foncé choisi pour rester lisible), forme des tampons (icône, coche, étoile, cœur, point ; ronds ou
--     carrés), présentation (tampons ou barre), offre d'anniversaire, expiration des tampons, e-mails rédigés.
--  2. Date d'anniversaire du client (jour et mois seulement, facultative, visible par lui seul) : cadeau
--     d'anniversaire valable N jours, offert par les restaurants qui le proposent aux clients déjà venus.
--  3. Expiration des tampons / points : N jours après le premier tampon de la carte en cours (« date fixe ») ou
--     après la dernière visite (« sans visite »). Relance quelques jours avant, puis remise à zéro. Jamais
--     rétroactif : le délai ne part pas avant la date où la règle a été choisie (ni avant la remise en service).
--  4. Relances : bienvenue (après la première visite), expiration, anniversaire, en plus de « plus que N »,
--     récompense et « vous nous manquez ». Chaque texte est soit le texte par défaut, soit celui du restaurateur
--     (étiquettes {prenom}, {restaurant}…) ; la base rend l'objet et le texte (e-mail et notification).
--  5. Lien « Laisser un avis Google » de la fiche (merchants.links.google_review) : après un avis FlashMiam, le
--     client peut publier le même avis sur Google lui-même (Google n'autorise pas la publication à sa place).
-- =============================================================================
begin;

-- -----------------------------------------------------------------------------
-- 1. Réglages de la carte
-- -----------------------------------------------------------------------------
-- Luminance relative d'une couleur « #rrggbb » (WCAG 2)
create or replace function private.hex_luminance(p text)
returns double precision language plpgsql immutable set search_path = '' as $$
declare
  w double precision[] := array[0.2126, 0.7152, 0.0722];
  ch double precision;
  l double precision := 0;
begin
  for i in 1..3 loop
    ch := ('x' || substr(p, 2 * i, 2))::bit(8)::integer / 255.0;
    ch := case when ch <= 0.04045 then ch / 12.92 else ((ch + 0.055) / 1.055) ^ 2.4 end;
    l := l + w[i] * ch;
  end loop;
  return l;
end;
$$;

-- Texte posé sur une couleur libre : blanc ou encre (#16213a), le plus lisible des deux ; null si aucun ne l'est assez
create or replace function private.loyalty_fg(p_bg text)
returns text language plpgsql immutable set search_path = '' as $$
declare
  l double precision;
  white double precision;
  ink double precision;
begin
  if p_bg is null or p_bg !~ '^#[0-9a-fA-F]{6}$' then return null; end if;
  l := private.hex_luminance(p_bg);
  white := 1.05 / (l + 0.05);
  ink := (l + 0.05) / (private.hex_luminance('#16213a') + 0.05);
  if greatest(white, ink) < 4.5 then return null; end if;
  return case when white >= ink then '#ffffff' else '#16213a' end;
end;
$$;
grant execute on function private.loyalty_fg(text) to anon, authenticated, service_role;

-- Texte d'une relance écrit par le restaurateur : objet d'une ligne, texte court, ni lien ni balise,
-- étiquettes connues seulement ({date} : relances d'expiration et d'anniversaire)
create or replace function private.loyalty_text_ok(t jsonb, p_kind text)
returns boolean language plpgsql immutable set search_path = '' as $$
declare
  s text;
  b text;
begin
  if jsonb_typeof(t) is distinct from 'object' or exists (select 1 from jsonb_object_keys(t) k where k not in ('subject', 'body')) then return false; end if;
  if jsonb_typeof(t -> 'subject') is distinct from 'string' or jsonb_typeof(t -> 'body') is distinct from 'string' then return false; end if;
  s := t ->> 'subject';
  b := t ->> 'body';
  if char_length(btrim(s)) not between 3 and 80 or char_length(btrim(b)) not between 10 and 600 then return false; end if;
  if s ~ '[\r\n]' or (s || b) ~ '[\x01-\x08\x0b\x0c\x0e-\x1f\x7f<>]' then return false; end if;
  if (s || ' ' || b) ~* '(https?:|www\.|://)' then return false; end if;
  if regexp_replace(s || b, '\{(prenom|restaurant|carte|solde|reste|recompense|date)\}', '', 'g') ~ '[{}]' then return false; end if;
  if p_kind not in ('expiry', 'birthday') and (s || b) like '%{date}%' then return false; end if;
  return true;
end;
$$;

/**
 * Carte valide ? (clés connues seulement, textes bornés, paliers croissants, relances cohérentes)
 * { mode: default|simple|custom, name, unit: visit|point, per_visit, per_euro, rewards: [{at, label}], welcome,
 *   daily_limit, reward_days, color (ou « custom » + bg « #rrggbb »), icon, stamp, shape, layout, terms,
 *   birthday: { label, days } | null, expiry: { type: fixed|idle, days, warn } | null,
 *   mail: { welcome, near: [N…], delay, reward, back_days, expiry, note, texts: { kind: { subject, body } } } }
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
  k text;
  v jsonb;
begin
  if c is null or jsonb_typeof(c) <> 'object' then return false; end if;
  if exists (select 1 from jsonb_object_keys(c) x where x not in
      ('mode', 'name', 'unit', 'per_visit', 'per_euro', 'rewards', 'welcome', 'daily_limit', 'reward_days', 'color', 'bg', 'icon',
       'stamp', 'shape', 'layout', 'terms', 'birthday', 'expiry', 'mail')) then
    return false;
  end if;
  if c ? 'mode' and (jsonb_typeof(c -> 'mode') <> 'string' or c ->> 'mode' not in ('default', 'simple', 'custom')) then return false; end if;
  if jsonb_typeof(c -> 'name') is distinct from 'string' or char_length(btrim(c ->> 'name')) not between 2 and 40 then return false; end if;
  unit := c ->> 'unit';
  if jsonb_typeof(c -> 'unit') is distinct from 'string' or unit not in ('visit', 'point') then return false; end if;

  -- Paliers : 1 à 4, strictement croissants ; le dernier est l'objectif de la carte (puis elle repart de zéro)
  if jsonb_typeof(c -> 'rewards') is distinct from 'array' or jsonb_array_length(c -> 'rewards') not between 1 and 4 then return false; end if;
  for r in select x from jsonb_array_elements(c -> 'rewards') x loop
    if jsonb_typeof(r) <> 'object' or exists (select 1 from jsonb_object_keys(r) x where x not in ('at', 'label')) then return false; end if;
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

  -- Apparence : couleur de la liste ou couleur libre (lisible), icône, tampons
  if c ? 'color' and (jsonb_typeof(c -> 'color') <> 'string'
      or c ->> 'color' not in ('ink', 'orange', 'tomato', 'berry', 'plum', 'ocean', 'forest', 'espresso', 'gold', 'custom')) then return false; end if;
  if c ->> 'color' = 'custom' then
    if jsonb_typeof(c -> 'bg') is distinct from 'string' or private.loyalty_fg(c ->> 'bg') is null then return false; end if;
  elsif c ? 'bg' then
    return false;
  end if;
  if c ? 'icon' and (jsonb_typeof(c -> 'icon') <> 'string'
      or c ->> 'icon' not in ('⭐', '☕', '🍔', '🍕', '🌮', '🥙', '🍜', '🍣', '🧁', '🍩', '🥐', '🍦', '🍟', '🥗', '🔥', '🎁')) then return false; end if;
  if c ? 'stamp' and (jsonb_typeof(c -> 'stamp') <> 'string' or c ->> 'stamp' not in ('icon', 'check', 'star', 'heart', 'dot')) then return false; end if;
  if c ? 'shape' and (jsonb_typeof(c -> 'shape') <> 'string' or c ->> 'shape' not in ('round', 'square')) then return false; end if;
  if c ? 'layout' and (jsonb_typeof(c -> 'layout') <> 'string' or c ->> 'layout' not in ('stamps', 'bar')) then return false; end if;
  if c ? 'terms' and (jsonb_typeof(c -> 'terms') <> 'string' or char_length(c ->> 'terms') > 200) then return false; end if;

  -- Offre d'anniversaire : cadeau valable 7, 14 ou 30 jours
  if c ? 'birthday' and jsonb_typeof(c -> 'birthday') <> 'null' then
    v := c -> 'birthday';
    if jsonb_typeof(v) <> 'object' or exists (select 1 from jsonb_object_keys(v) x where x not in ('label', 'days')) then return false; end if;
    if jsonb_typeof(v -> 'label') is distinct from 'string' or char_length(btrim(v ->> 'label')) not between 3 and 60 then return false; end if;
    if not private.json_int(v -> 'days', 7, 30) or (v ->> 'days')::integer not in (7, 14, 30) then return false; end if;
  end if;

  -- Expiration des tampons : délai (30 jours à 2 ans) après le premier tampon ou la dernière visite ; relance 3 à 14 jours avant
  if c ? 'expiry' and jsonb_typeof(c -> 'expiry') <> 'null' then
    v := c -> 'expiry';
    if jsonb_typeof(v) <> 'object' or exists (select 1 from jsonb_object_keys(v) x where x not in ('type', 'days', 'warn')) then return false; end if;
    if jsonb_typeof(v -> 'type') is distinct from 'string' or v ->> 'type' not in ('fixed', 'idle') then return false; end if;
    if not private.json_int(v -> 'days', 30, 730) then return false; end if;
    if not private.json_int(v -> 'warn', 3, 14) or (v ->> 'warn')::integer not in (3, 7, 14) then return false; end if;
  end if;

  -- Relances par e-mail
  if c ? 'mail' then
    mail := c -> 'mail';
    if jsonb_typeof(mail) <> 'object' or exists (select 1 from jsonb_object_keys(mail) x where x not in
        ('welcome', 'near', 'delay', 'reward', 'back_days', 'expiry', 'note', 'texts')) then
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
    if mail ? 'welcome' and jsonb_typeof(mail -> 'welcome') <> 'boolean' then return false; end if;
    if mail ? 'reward' and jsonb_typeof(mail -> 'reward') <> 'boolean' then return false; end if;
    if mail ? 'expiry' and jsonb_typeof(mail -> 'expiry') <> 'boolean' then return false; end if;
    if mail ? 'back_days' and jsonb_typeof(mail -> 'back_days') <> 'null' and not private.json_int(mail -> 'back_days', 14, 180) then return false; end if;
    if mail ? 'note' and (jsonb_typeof(mail -> 'note') <> 'string' or char_length(mail ->> 'note') > 280) then return false; end if;
    if mail ? 'texts' then
      if jsonb_typeof(mail -> 'texts') <> 'object' then return false; end if;
      for k, v in select x.key, x.value from jsonb_each(mail -> 'texts') x loop
        if k not in ('welcome', 'near', 'reward', 'back', 'expiry', 'birthday') or not private.loyalty_text_ok(v, k) then return false; end if;
      end loop;
    end if;
  end if;
  return true;
exception when others then
  return false;
end;
$$;
grant execute on function public.is_valid_loyalty_card(jsonb) to anon, authenticated, service_role;

-- Date d'effet de la règle d'expiration (choisie, changée, ou carte remise en service) : le délai ne part pas avant
alter table public.merchants add column loyalty_expiry_from timestamptz;
comment on column public.merchants.loyalty_expiry_from is 'Expiration des tampons : date où la règle a pris effet (jamais rétroactive). Tenu par la base.';

create or replace function private.merchants_loyalty_card()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  new.loyalty_active := private.loyalty_should_run(new.id, new.loyalty_card, new.loyalty_paused);
  if new.loyalty_card is not null and (tg_op = 'INSERT' or old.loyalty_card is null) then
    new.loyalty_since := now();
  elsif tg_op = 'UPDATE' and new.loyalty_card is not null and (old.loyalty_card ->> 'unit') is distinct from (new.loyalty_card ->> 'unit') then
    new.loyalty_since := now();
  end if;
  -- Expiration : délai compté à partir d'aujourd'hui quand la règle change ou que la carte reprend du service
  if jsonb_typeof(new.loyalty_card -> 'expiry') = 'object' then
    if tg_op = 'INSERT' or new.loyalty_expiry_from is null
       or (old.loyalty_card -> 'expiry' ->> 'type') is distinct from (new.loyalty_card -> 'expiry' ->> 'type')
       or (old.loyalty_card -> 'expiry' ->> 'days') is distinct from (new.loyalty_card -> 'expiry' ->> 'days')
       or (new.loyalty_active and not old.loyalty_active) then
      new.loyalty_expiry_from := now();
    end if;
  else
    new.loyalty_expiry_from := null;
  end if;
  return new;
end;
$$;
revoke all on function private.merchants_loyalty_card() from public;

-- -----------------------------------------------------------------------------
-- 2. Anniversaire du client, suivi des cartes, nouvelles relances
-- -----------------------------------------------------------------------------
alter table public.profiles
  add column birth_month smallint check (birth_month between 1 and 12),
  add column birth_day smallint check (birth_day between 1 and 31),
  add constraint profiles_birthday_check check (
    (birth_month is null) = (birth_day is null)
    and (birth_day is null or birth_day <= case when birth_month = 2 then 29 when birth_month in (4, 6, 9, 11) then 30 else 31 end));
comment on column public.profiles.birth_month is 'Mois d''anniversaire (facultatif, pour les cadeaux d''anniversaire des cartes de fidélité). Visible par le client seul.';
comment on column public.profiles.birth_day is 'Jour d''anniversaire (facultatif). Jamais l''année ; jamais montré aux restaurateurs.';
grant update (birth_month, birth_day) on public.profiles to authenticated;
create index profiles_birthday_idx on public.profiles (birth_month, birth_day) where birth_month is not null;

alter table public.loyalty_members
  add column cycle_started_at  timestamptz,   -- premier gain de la carte en cours (expiration « date fixe »)
  add column expiry_warned_for timestamptz,   -- date d'expiration déjà annoncée (une relance par date)
  add column expired_at        timestamptz,   -- dernière remise à zéro pour expiration
  add column expired_points    integer check (expired_points >= 0),
  add column birthday_at       timestamptz;   -- dernier cadeau d'anniversaire
update public.loyalty_members set cycle_started_at = coalesce(last_at, joined_at) where balance > 0;

alter table public.loyalty_rewards add column birthday boolean not null default false;
comment on column public.loyalty_rewards.birthday is 'Cadeau d''anniversaire (pas un palier de la carte).';

alter table public.loyalty_mails drop constraint loyalty_mails_kind_check;
alter table public.loyalty_mails add constraint loyalty_mails_kind_check
  check (kind in ('welcome', 'near', 'reward', 'back', 'expiry', 'birthday'));
alter table public.loyalty_mails add column due_at timestamptz;   -- date annoncée : remise à zéro, fin du cadeau
alter table public.loyalty_rewards drop constraint if exists loyalty_rewards_reward_check;
alter table public.loyalty_rewards add constraint loyalty_rewards_reward_check check (char_length(reward) between 1 and 60);

-- Date d'expiration des tampons d'un client (null : pas de règle, ou rien à perdre)
create or replace function private.loyalty_expiry(p_card jsonb, p_from timestamptz, mem public.loyalty_members)
returns timestamptz language plpgsql immutable set search_path = '' as $$
begin
  if jsonb_typeof(p_card -> 'expiry') is distinct from 'object' or coalesce(mem.balance, 0) <= 0 then return null; end if;
  return greatest(
           case when p_card -> 'expiry' ->> 'type' = 'idle' then coalesce(mem.last_visit_at, mem.last_at, mem.joined_at)
                else coalesce(mem.cycle_started_at, mem.last_at, mem.joined_at) end,
           p_from)
         + make_interval(days => (p_card -> 'expiry' ->> 'days')::integer);
end;
$$;

-- Solde affiché : 0 si les tampons ont expiré (même avant le passage de la tâche planifiée)
create or replace function private.loyalty_balance(p_card jsonb, p_from timestamptz, mem public.loyalty_members)
returns integer language plpgsql stable set search_path = '' as $$
begin
  if mem.user_id is null or p_card is null then return 0; end if;
  if private.loyalty_expiry(p_card, p_from, mem) <= now() then return 0; end if;
  return least(mem.balance, (p_card -> 'rewards' -> -1 ->> 'at')::integer - 1);
end;
$$;
revoke all on function private.loyalty_expiry(jsonb, timestamptz, public.loyalty_members),
                   private.loyalty_balance(jsonb, timestamptz, public.loyalty_members) from public;

-- Carte publique d'un restaurant (règles, apparence) : ce que la fiche affiche à tous
create or replace function private.loyalty_public(c jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object('mode', coalesce(c ->> 'mode', 'simple'),
    'name', c ->> 'name', 'unit', c ->> 'unit', 'per_visit', coalesce((c ->> 'per_visit')::int, case when c ->> 'unit' = 'visit' then 1 else 0 end),
    'per_euro', coalesce((c ->> 'per_euro')::int, 0), 'rewards', c -> 'rewards', 'goal', (c -> 'rewards' -> -1 ->> 'at')::int,
    'welcome', coalesce((c ->> 'welcome')::int, 0), 'daily_limit', coalesce((c ->> 'daily_limit')::boolean, false),
    'reward_days', nullif(c ->> 'reward_days', '')::int, 'color', coalesce(c ->> 'color', 'ink'), 'icon', coalesce(c ->> 'icon', '⭐'),
    'bg', case when c ->> 'color' = 'custom' then c ->> 'bg' end,
    'fg', case when c ->> 'color' = 'custom' then private.loyalty_fg(c ->> 'bg') end,
    'stamp', coalesce(c ->> 'stamp', 'icon'), 'shape', coalesce(c ->> 'shape', 'round'), 'layout', coalesce(c ->> 'layout', 'stamps'),
    'birthday', case when jsonb_typeof(c -> 'birthday') = 'object' then c -> 'birthday' end,
    'expiry', case when jsonb_typeof(c -> 'expiry') = 'object' then c -> 'expiry' end,
    'terms', coalesce(c ->> 'terms', ''))
$$;

-- -----------------------------------------------------------------------------
-- 3. Textes des relances : par défaut, ou écrits par le restaurateur
-- -----------------------------------------------------------------------------
create or replace function private.loyalty_mail_defaults()
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object(
    'welcome', jsonb_build_object('subject', 'Bienvenue dans la carte fidélité de {restaurant}',
      'body', E'Bonjour {prenom},\nMerci pour votre visite ! Votre carte « {carte} » est ouverte : vous avez {solde}. Prochaine récompense dans {reste} : {recompense}.'),
    'near', jsonb_build_object('subject', 'Plus que {reste} chez {restaurant}',
      'body', E'Bonjour {prenom},\nEncore {reste} et c''est : {recompense}. Montrez votre QR code de visite à votre prochain passage.'),
    'reward', jsonb_build_object('subject', 'Récompense gagnée chez {restaurant}',
      'body', E'Bonjour {prenom},\nBravo ! {recompense} vous attend. Montrez votre QR code de visite en caisse pour en profiter.'),
    'back', jsonb_build_object('subject', '{restaurant} pense à vous',
      'body', E'Bonjour {prenom},\nCela fait un moment ! Votre carte « {carte} » vous attend. Prochaine récompense dans {reste} : {recompense}.'),
    'expiry', jsonb_build_object('subject', '{restaurant} : votre carte sera remise à zéro le {date}',
      'body', E'Bonjour {prenom},\nVous avez {solde} sur votre carte « {carte} ». Elle sera remise à zéro le {date} : passez avant pour en profiter. Prochaine récompense dans {reste} : {recompense}.'),
    'birthday', jsonb_build_object('subject', 'Joyeux anniversaire de la part de {restaurant}',
      'body', E'Bonjour {prenom},\nJoyeux anniversaire ! {restaurant} vous offre : {recompense}. C''est valable jusqu''au {date} : montrez votre QR code de visite en caisse.'))
$$;
create or replace function public.loyalty_mail_defaults()
returns jsonb language sql immutable security invoker set search_path = '' as $$ select private.loyalty_mail_defaults() $$;
grant execute on function private.loyalty_mail_defaults() to anon, authenticated, service_role;
grant execute on function public.loyalty_mail_defaults() to anon, authenticated, service_role;

-- « 3 tampons », « 1 point », « 0 point »
create or replace function private.loyalty_count(p_unit text, p_n integer)
returns text language sql immutable set search_path = '' as $$
  select coalesce(p_n, 0) || ' ' || case when p_unit = 'visit' then 'tampon' else 'point' end || case when coalesce(p_n, 0) > 1 then 's' else '' end
$$;
-- « 12 mars »
create or replace function private.fr_day(p_at timestamptz)
returns text language sql immutable set search_path = '' as $$
  select extract(day from p_at at time zone 'Europe/Paris')::int || case when extract(day from p_at at time zone 'Europe/Paris') = 1 then 'er' else '' end || ' '
      || (array['janvier', 'février', 'mars', 'avril', 'mai', 'juin', 'juillet', 'août', 'septembre', 'octobre', 'novembre', 'décembre'])
           [extract(month from p_at at time zone 'Europe/Paris')::int]
$$;

-- Étiquettes remplacées (valeurs sans accolades) ; prénom absent : « Bonjour , » → « Bonjour, », « Merci, ! » → « Merci ! » ;
-- espaces et lignes vides retirés au début et à la fin (comme LC.render dans index.html)
create or replace function private.loyalty_render(p_text text, v jsonb)
returns text language sql immutable set search_path = '' as $$
  select btrim(regexp_replace(regexp_replace(regexp_replace(regexp_replace(
           replace(replace(replace(replace(replace(replace(replace(coalesce(p_text, ''),
             '{prenom}',     translate(coalesce(v ->> 'prenom', ''), '{}', '()')),
             '{restaurant}', translate(coalesce(v ->> 'restaurant', ''), '{}', '()')),
             '{carte}',      translate(coalesce(v ->> 'carte', ''), '{}', '()')),
             '{solde}',      translate(coalesce(v ->> 'solde', ''), '{}', '()')),
             '{reste}',      translate(coalesce(v ->> 'reste', ''), '{}', '()')),
             '{recompense}', translate(coalesce(v ->> 'recompense', ''), '{}', '()')),
             '{date}',       translate(coalesce(v ->> 'date', ''), '{}', '()')),
           '[ \t]{2,}', ' ', 'g'),
           ' ([,.])', '\1', 'g'),
           ',[ \t]*([!?])', ' \1', 'g'),
           '(^|\n)[ \t]+', '\1', 'g'), E' \t\r\n')
$$;
revoke all on function private.loyalty_render(text, jsonb), private.loyalty_count(text, integer), private.fr_day(timestamptz) from public;

-- -----------------------------------------------------------------------------
-- 4. Gain de tampons / points : expiration, carte en cours, bienvenue
-- -----------------------------------------------------------------------------
create or replace function private.loyalty_credit(p_merchant uuid, p_user uuid, p_points integer, p_visit boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  m public.merchants;
  c jsonb;
  mem public.loyalty_members;
  goal integer;
  start_bal integer;
  old integer;
  bal integer;
  delta integer;
  welcome integer := 0;
  limited boolean := false;
  first_visit boolean := false;
  wrapped boolean := false;
  lost integer := 0;
  r record;
  earned jsonb := '[]'::jsonb;
  n_earned integer := 0;
  v_days integer;
  nxt jsonb;
  old_remaining integer;
  remaining integer;
  v_near integer;
  v_cycle timestamptz;
begin
  select * into m from public.merchants where id = p_merchant;
  if not found or not m.loyalty_active then return null; end if;
  c := m.loyalty_card;
  goal := (c -> 'rewards' -> -1 ->> 'at')::integer;
  v_days := nullif(c ->> 'reward_days', '')::integer;

  insert into public.loyalty_members (merchant_id, user_id) values (p_merchant, p_user) on conflict do nothing;
  select * into mem from public.loyalty_members where merchant_id = p_merchant and user_id = p_user for update;

  -- Tampons expirés : remis à zéro avant d'en ajouter
  if private.loyalty_expiry(c, m.loyalty_expiry_from, mem) <= now() then
    lost := least(mem.balance, goal - 1);
    update public.loyalty_members set balance = 0, cycle_started_at = null, expired_at = now(), expired_points = lost
     where merchant_id = p_merchant and user_id = p_user
    returning * into mem;
  end if;

  delta := greatest(0, coalesce(p_points, 0));
  if p_visit then
    if coalesce((c ->> 'daily_limit')::boolean, false) and mem.last_visit_at is not null
       and (mem.last_visit_at at time zone 'Europe/Paris')::date = (now() at time zone 'Europe/Paris')::date then
      limited := true;
      delta := 0;
    elsif mem.visits = 0 then
      first_visit := true;
      welcome := coalesce((c ->> 'welcome')::integer, 0);
      delta := delta + welcome;
    end if;
  end if;

  start_bal := least(mem.balance, goal - 1);
  old := start_bal;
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
    wrapped := true;
  end loop;
  if bal >= goal then bal := bal % goal; end if;

  -- Carte en cours : commencée au premier tampon (ou quand la carte remplie repart de zéro)
  v_cycle := case when bal = 0 then null
                  when wrapped or start_bal = 0 or mem.cycle_started_at is null then now()
                  else mem.cycle_started_at end;

  update public.loyalty_members set
    balance = bal,
    visits = visits + (p_visit and not limited)::int,
    points_total = points_total + delta,
    rewards_earned = rewards_earned + n_earned,
    cycle_started_at = v_cycle,
    last_at = case when delta > 0 then now() else last_at end,
    last_visit_at = case when p_visit then now() else last_visit_at end
  where merchant_id = p_merchant and user_id = p_user
  returning * into mem;

  nxt := private.loyalty_next(c, bal);
  remaining := (nxt ->> 'at')::integer - bal;

  -- Relances : celles en attente ne servent plus (le client est revenu) ; puis une seule nouvelle :
  -- récompense gagnée, sinon bienvenue (première visite), sinon « plus que N »
  if delta > 0 then
    update public.loyalty_mails set status = 'skipped', note = 'Client revenu entre-temps'
     where merchant_id = p_merchant and user_id = p_user and status = 'pending' and kind in ('near', 'back');
  end if;
  if n_earned > 0 then
    if coalesce((c -> 'mail' ->> 'reward')::boolean, false) then
      insert into public.loyalty_mails (merchant_id, user_id, kind, remaining, reward)
      values (p_merchant, p_user, 'reward', remaining, earned ->> (jsonb_array_length(earned) - 1));
    end if;
  elsif first_visit and coalesce((c -> 'mail' ->> 'welcome')::boolean, false) then
    -- Dix minutes plus tard : le montant de l'addition (cartes à points) est alors compté
    insert into public.loyalty_mails (merchant_id, user_id, kind, remaining, reward, send_after)
    values (p_merchant, p_user, 'welcome', remaining, nxt ->> 'label', now() + interval '10 minutes');
  elsif delta > 0 and jsonb_typeof(c -> 'mail' -> 'near') = 'array'
        and not exists (select 1 from public.loyalty_mails x where x.merchant_id = p_merchant and x.user_id = p_user
                          and x.kind = 'welcome' and x.status = 'pending') then
    -- (pas de « plus que N » juste après la bienvenue : celle-ci le dit déjà)
    select min(x::integer) into v_near from jsonb_array_elements_text(c -> 'mail' -> 'near') x
     where x::integer >= remaining and x::integer < old_remaining;
    if v_near is not null then
      insert into public.loyalty_mails (merchant_id, user_id, kind, remaining, reward, send_after)
      values (p_merchant, p_user, 'near', remaining, nxt ->> 'label',
              now() + make_interval(days => coalesce((c -> 'mail' ->> 'delay')::integer, 0)));
    end if;
  end if;

  return jsonb_build_object(
    'name', c ->> 'name', 'unit', c ->> 'unit', 'icon', c ->> 'icon', 'color', c ->> 'color',
    'balance', bal, 'goal', goal, 'gained', delta, 'welcome', welcome, 'limited', limited,
    'expired', lost, 'expires_at', private.loyalty_expiry(c, m.loyalty_expiry_from, mem),
    'next', nxt || jsonb_build_object('remaining', remaining),
    'earned', earned,
    'needs_amount', coalesce((c ->> 'per_euro')::integer, 0) > 0,
    'available', (select coalesce(jsonb_agg(jsonb_build_object('id', rw.id, 'label', rw.reward, 'expires_at', rw.expires_at,
                                                               'birthday', rw.birthday) order by rw.earned_at), '[]'::jsonb)
                    from public.loyalty_rewards rw
                   where rw.merchant_id = p_merchant and rw.user_id = p_user and rw.used_at is null
                     and (rw.expires_at is null or rw.expires_at > now())));
end;
$$;
revoke all on function private.loyalty_credit(uuid, uuid, integer, boolean) from public;

-- -----------------------------------------------------------------------------
-- 5. Ce que voit le client
-- -----------------------------------------------------------------------------
create or replace function private.my_loyalty(p_merchant_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := (select auth.uid());
  m public.merchants;
  mem public.loyalty_members;
  bal integer := 0;
  nxt jsonb;
  avail jsonb;
  bday boolean;
begin
  if me is null then return null; end if;
  select * into m from public.merchants where id = p_merchant_id;
  if not found or m.loyalty_card is null then return null; end if;
  select * into mem from public.loyalty_members where merchant_id = p_merchant_id and user_id = me;
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'label', r.reward, 'level', r.level, 'earned_at', r.earned_at,
                                               'expires_at', r.expires_at, 'birthday', r.birthday)
                  order by r.earned_at), '[]'::jsonb) into avail
    from public.loyalty_rewards r
   where r.merchant_id = p_merchant_id and r.user_id = me and r.used_at is null and (r.expires_at is null or r.expires_at > now());
  if not m.loyalty_active and jsonb_array_length(avail) = 0 then return null; end if;
  bal := private.loyalty_balance(m.loyalty_card, m.loyalty_expiry_from, mem);
  nxt := private.loyalty_next(m.loyalty_card, bal);
  select p.birth_month is not null into bday from public.profiles p where p.id = me;
  return private.loyalty_public(m.loyalty_card) || jsonb_build_object(
    'active', m.loyalty_active, 'member', mem.user_id is not null,
    'balance', bal, 'next', nxt || jsonb_build_object('remaining', (nxt ->> 'at')::int - bal),
    'visits', coalesce(mem.visits, 0), 'rewards_earned', coalesce(mem.rewards_earned, 0),
    'joined_at', mem.joined_at, 'last_at', mem.last_visit_at, 'mails', coalesce(mem.mails, true),
    'expires_at', case when bal > 0 then private.loyalty_expiry(m.loyalty_card, m.loyalty_expiry_from, mem) end,
    'birthday_set', coalesce(bday, false),
    'available', avail,
    'history', (select coalesce(jsonb_agg(h order by h ->> 'at' desc), '[]'::jsonb) from (
        (select jsonb_build_object('kind', 'visit', 'at', v.visited_at, 'points', v.loyalty_points, 'amount_cents', v.amount_cents) h
           from public.visits v
          where v.merchant_id = p_merchant_id and v.user_id = me
          order by v.visited_at desc limit 12)
        union all
        (select jsonb_build_object('kind', case when r.birthday then 'gift' else 'reward' end, 'at', r.earned_at, 'label', r.reward)
           from public.loyalty_rewards r where r.merchant_id = p_merchant_id and r.user_id = me order by r.earned_at desc limit 6)
        union all
        (select jsonb_build_object('kind', 'used', 'at', r.used_at, 'label', r.reward)
           from public.loyalty_rewards r where r.merchant_id = p_merchant_id and r.user_id = me and r.used_at is not null order by r.used_at desc limit 6)
        union all
        (select jsonb_build_object('kind', 'expired', 'at', mem.expired_at, 'points', mem.expired_points)
          where mem.expired_at is not null and coalesce(mem.expired_points, 0) > 0)
      ) q));
end;
$$;
revoke all on function private.my_loyalty(uuid) from public;
grant execute on function private.my_loyalty(uuid) to authenticated;

create or replace function private.my_loyalty_cards()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(card order by (card ->> 'available_count')::int > 0 desc, card ->> 'last_at' desc nulls last), '[]'::jsonb)
  from (
    select private.loyalty_public(m.loyalty_card) || jsonb_build_object(
      'merchant_id', m.id, 'merchant_name', m.name, 'category', m.category, 'active', m.loyalty_active,
      'balance', b.bal,
      'next', private.loyalty_next(m.loyalty_card, b.bal),
      'expires_at', case when b.bal > 0 then private.loyalty_expiry(m.loyalty_card, m.loyalty_expiry_from, mem) end,
      'visits', mem.visits, 'last_at', mem.last_visit_at, 'mails', mem.mails,
      'available_count', (select count(*) from public.loyalty_rewards r where r.merchant_id = m.id and r.user_id = mem.user_id
                            and r.used_at is null and (r.expires_at is null or r.expires_at > now()))) as card
      from public.loyalty_members mem join public.merchants m on m.id = mem.merchant_id
      cross join lateral (select private.loyalty_balance(m.loyalty_card, m.loyalty_expiry_from, mem) as bal) b
     where mem.user_id = (select auth.uid()) and m.loyalty_card is not null and m.status = 'published'
  ) q
  where (card ->> 'active')::boolean or (card ->> 'available_count')::int > 0
$$;
revoke all on function private.my_loyalty_cards() from public;
grant execute on function private.my_loyalty_cards() to authenticated;

-- Le client enregistre (ou efface) son anniversaire : jour et mois
create or replace function private.set_my_birthday(p_month integer, p_day integer)
returns boolean language plpgsql volatile security definer set search_path = '' as $$
declare
  me uuid := (select auth.uid());
begin
  if me is null then raise exception 'Connexion requise' using errcode = '42501'; end if;
  if (p_month is null) <> (p_day is null) or (p_month is not null and (p_month not between 1 and 12 or p_day < 1
      or p_day > case when p_month = 2 then 29 when p_month in (4, 6, 9, 11) then 30 else 31 end)) then
    raise exception 'Date d''anniversaire invalide.' using errcode = '22023';
  end if;
  update public.profiles set birth_month = p_month, birth_day = p_day where id = me;
  return p_month is not null;
end;
$$;
revoke all on function private.set_my_birthday(integer, integer) from public;
grant execute on function private.set_my_birthday(integer, integer) to authenticated;
create or replace function public.set_my_birthday(p_month integer, p_day integer)
returns boolean language sql volatile security invoker set search_path = '' as $$ select private.set_my_birthday(p_month, p_day) $$;
revoke all on function public.set_my_birthday(integer, integer) from public, anon;
grant execute on function public.set_my_birthday(integer, integer) to authenticated;

-- -----------------------------------------------------------------------------
-- 6. Ce que voit le restaurateur : des totaux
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
    'near',           (select count(*) from public.loyalty_members mem
                        cross join lateral (select private.loyalty_balance(m.loyalty_card, m.loyalty_expiry_from, mem) as bal) b
                        where mem.merchant_id = m.id and goal is not null
                          and ((private.loyalty_next(m.loyalty_card, b.bal) ->> 'at')::int - b.bal) <= near_max),
    'near_max',       near_max,
    'expiring_14',    (select count(*) from public.loyalty_members mem where mem.merchant_id = m.id and mem.balance > 0
                          and private.loyalty_expiry(m.loyalty_card, m.loyalty_expiry_from, mem) between now() and now() + interval '14 days'),
    'expired_30',     (select count(*) from public.loyalty_members where merchant_id = m.id and expired_at > now() - interval '30 days'),
    'birthdays_365',  (select count(*) from public.loyalty_rewards where merchant_id = m.id and birthday and earned_at > now() - interval '365 days'),
    'rewards_earned', (select count(*) from public.loyalty_rewards where merchant_id = m.id and not birthday),
    'rewards_used',   (select count(*) from public.loyalty_rewards where merchant_id = m.id and used_at is not null),
    'rewards_open',   (select count(*) from public.loyalty_rewards where merchant_id = m.id and used_at is null and (expires_at is null or expires_at > now())),
    'mails_sent_30',  (select count(*) from public.loyalty_mails where merchant_id = m.id and status = 'sent' and sent_at > now() - interval '30 days'),
    'mails_pending',  (select count(*) from public.loyalty_mails where merchant_id = m.id and status in ('pending', 'sending')));
end;
$$;
revoke all on function private.my_loyalty_stats() from public;
grant execute on function private.my_loyalty_stats() to authenticated;

-- -----------------------------------------------------------------------------
-- 7. Tâche planifiée (fonction « loyalty-mail », toutes les 15 minutes) : expirations, anniversaires, relances
-- -----------------------------------------------------------------------------
create or replace function private.queue_loyalty_back()
returns integer language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  insert into public.loyalty_mails (merchant_id, user_id, kind, remaining, reward)
  select mem.merchant_id, mem.user_id, 'back', (nx.n ->> 'at')::int - b.bal, nx.n ->> 'label'
    from public.loyalty_members mem join public.merchants m on m.id = mem.merchant_id
    cross join lateral (select private.loyalty_balance(m.loyalty_card, m.loyalty_expiry_from, mem) as bal) b
    cross join lateral (select private.loyalty_next(m.loyalty_card, b.bal) as n) nx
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

-- Dernier anniversaire (aujourd'hui compris) d'un jour / mois ; 29 février fêté le 28 les années non bissextiles
create or replace function private.last_birthday(p_month integer, p_day integer, p_today date)
returns date language plpgsql immutable set search_path = '' as $$
declare
  d date;
begin
  for y in reverse extract(year from p_today)::int .. extract(year from p_today)::int - 1 loop
    d := make_date(y, p_month, least(p_day, extract(day from (make_date(y, p_month, 1) + interval '1 month - 1 day'))::int));
    if d <= p_today then return d; end if;
  end loop;
  return d;
end;
$$;

-- p_any_time : sans la plage 9 h – 20 h (scénarios de test)
create or replace function private.loyalty_upkeep(p_any_time boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  n_reset integer := 0;
  n_warn integer := 0;
  n_gift integer := 0;
  n_back integer := 0;
  v_today date := (now() at time zone 'Europe/Paris')::date;
  day_time boolean := p_any_time or (now() at time zone 'Europe/Paris')::time between '09:00' and '20:00';
begin
  -- Tampons expirés : remis à zéro (cartes en service)
  with x as (
    select mem.merchant_id, mem.user_id, least(mem.balance, (m.loyalty_card -> 'rewards' -> -1 ->> 'at')::int - 1) as lost
      from public.loyalty_members mem join public.merchants m on m.id = mem.merchant_id
     where m.loyalty_active and mem.balance > 0 and jsonb_typeof(m.loyalty_card -> 'expiry') = 'object'
       and private.loyalty_expiry(m.loyalty_card, m.loyalty_expiry_from, mem) <= now()
     limit 1000
  )
  update public.loyalty_members mem set balance = 0, cycle_started_at = null, expired_at = now(), expired_points = x.lost
    from x where mem.merchant_id = x.merchant_id and mem.user_id = x.user_id;
  get diagnostics n_reset = row_count;

  -- Relances et cadeaux : en journée seulement (9 h – 20 h, heure de Paris)
  if day_time then
    -- Bientôt expirés : une relance par date d'expiration
    with x as (
      select mem.merchant_id, mem.user_id, e.exp
        from public.loyalty_members mem join public.merchants m on m.id = mem.merchant_id
        cross join lateral (select private.loyalty_expiry(m.loyalty_card, m.loyalty_expiry_from, mem) as exp) e
       where m.loyalty_active and m.status = 'published' and mem.balance > 0 and jsonb_typeof(m.loyalty_card -> 'expiry') = 'object'
         and coalesce((m.loyalty_card -> 'mail' ->> 'expiry')::boolean, true)
         and e.exp > now() and e.exp <= now() + make_interval(days => (m.loyalty_card -> 'expiry' ->> 'warn')::int)
         and mem.expiry_warned_for is distinct from e.exp
       limit 500
    ), w as (
      update public.loyalty_members mem set expiry_warned_for = x.exp
        from x where mem.merchant_id = x.merchant_id and mem.user_id = x.user_id
      returning mem.merchant_id, mem.user_id, x.exp
    )
    insert into public.loyalty_mails (merchant_id, user_id, kind, due_at)
    select merchant_id, user_id, 'expiry', exp from w;
    get diagnostics n_warn = row_count;

    -- Anniversaires : cadeau valable N jours, pour les clients déjà venus, un par an au plus (rattrapage sur 2 jours)
    with x as (
      select mem.merchant_id, mem.user_id, btrim(m.loyalty_card -> 'birthday' ->> 'label') as label,
             (m.loyalty_card -> 'birthday' ->> 'days')::int as days
        from public.profiles p
        join public.loyalty_members mem on mem.user_id = p.id
        join public.merchants m on m.id = mem.merchant_id
       where p.birth_month is not null
         and private.last_birthday(p.birth_month, p.birth_day, v_today) between v_today - 2 and v_today
         and m.loyalty_active and m.status = 'published' and jsonb_typeof(m.loyalty_card -> 'birthday') = 'object'
         and mem.visits >= 1
         and (mem.birthday_at is null or mem.birthday_at < now() - interval '300 days')
       limit 500
    ), upd as (
      update public.loyalty_members mem set birthday_at = now()
        from x where mem.merchant_id = x.merchant_id and mem.user_id = x.user_id
      returning mem.merchant_id
    ), ins as (
      insert into public.loyalty_rewards (merchant_id, user_id, reward, expires_at, birthday)
      select merchant_id, user_id, label, now() + make_interval(days => days), true from x
      returning merchant_id, user_id, reward, expires_at
    )
    insert into public.loyalty_mails (merchant_id, user_id, kind, reward, due_at)
    select merchant_id, user_id, 'birthday', reward, expires_at from ins;
    get diagnostics n_gift = row_count;

    n_back := private.queue_loyalty_back();
  end if;
  return jsonb_build_object('reset', n_reset, 'expiry', n_warn, 'birthday', n_gift, 'back', n_back);
end;
$$;
revoke all on function private.loyalty_upkeep(boolean), private.last_birthday(integer, integer, date) from public;

/**
 * Relances arrivées à échéance : vérifiées une à une (encore utiles ?), texte rendu (par défaut ou celui du
 * restaurateur), notification dans l'appli pour chacune, puis renvoyées pour l'e-mail si le client l'accepte.
 * p_notify_only : pas de service d'e-mail configuré. Fait aussi le ménage et la tâche du jour (loyalty_upkeep).
 */
create or replace function private.claim_loyalty_mails(p_limit integer default 50, p_notify_only boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  r record;
  why text;
  out jsonb := '[]'::jsonb;
  bal integer;
  nxt jsonb;
  remaining integer;
  exp timestamptz;
  tpl jsonb;
  vars jsonb;
  subject text;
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
  perform private.loyalty_upkeep();

  for r in
    select lm.*, m.name as merchant_name, m.loyalty_active, m.loyalty_card as card, m.loyalty_expiry_from, m.status as m_status,
           mem as mem_row, mem.last_at as m_last_at, mem.last_visit_at as m_last_visit, mem.mails as m_mails,
           mem.expired_at as m_expired_at,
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
    bal := private.loyalty_balance(r.card, r.loyalty_expiry_from, r.mem_row);
    exp := private.loyalty_expiry(r.card, r.loyalty_expiry_from, r.mem_row);
    why := case
      when not r.loyalty_active or r.m_status <> 'published' then 'Carte arrêtée'
      when (r.mem_row).user_id is null then 'Client sans carte'
      when r.kind = 'near' and r.m_last_at > r.created_at then 'Client revenu entre-temps'
      when r.kind in ('near', 'welcome') and r.m_expired_at > r.created_at then 'Tampons expirés'
      when r.kind = 'back' and r.m_last_visit > r.created_at then 'Client revenu entre-temps'
      when r.kind = 'expiry' and (exp is null or exp is distinct from r.due_at or exp <= now()) then 'Date d''expiration changée'
      when r.kind = 'reward' and not exists (select 1 from public.loyalty_rewards rw where rw.merchant_id = r.merchant_id and rw.user_id = r.user_id
                                               and not rw.birthday and rw.used_at is null and (rw.expires_at is null or rw.expires_at > now())) then 'Récompense déjà utilisée'
      when r.kind = 'birthday' and not exists (select 1 from public.loyalty_rewards rw where rw.merchant_id = r.merchant_id and rw.user_id = r.user_id
                                                 and rw.birthday and rw.used_at is null and rw.expires_at > now()) then 'Cadeau déjà utilisé'
    end;
    if why is not null then
      update public.loyalty_mails set status = 'skipped', note = why where id = r.id;
      continue;
    end if;

    -- Texte : celui du restaurateur ou celui par défaut, étiquettes remplacées par les valeurs du moment
    nxt := private.loyalty_next(r.card, bal);
    remaining := (nxt ->> 'at')::integer - bal;
    tpl := coalesce(r.card -> 'mail' -> 'texts' -> r.kind, private.loyalty_mail_defaults() -> r.kind);
    vars := jsonb_build_object(
      'prenom', coalesce(btrim(r.first_name), ''), 'restaurant', r.merchant_name, 'carte', r.card ->> 'name',
      'solde', private.loyalty_count(r.card ->> 'unit', bal),
      'reste', private.loyalty_count(r.card ->> 'unit', remaining),
      'recompense', case when r.kind in ('reward', 'birthday') then r.reward else nxt ->> 'label' end,
      'date', case when r.due_at is not null then private.fr_day(r.due_at) else '' end);
    subject := left(private.loyalty_render(tpl ->> 'subject', vars), 120);
    body := private.loyalty_render(tpl ->> 'body', vars);

    -- Notification dans l'appli (une seule fois, même si l'e-mail est réessayé)
    if r.attempts = 0 then
      insert into public.notifications (user_id, merchant_id, kind, title, body, tab)
      values (r.user_id, r.merchant_id, 'loyalty', subject,
              case when char_length(regexp_replace(body, '\s+', ' ', 'g')) > 200
                   then left(regexp_replace(body, '\s+', ' ', 'g'), 199) || '…' else regexp_replace(body, '\s+', ' ', 'g') end,
              'loyalty');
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
      'card', private.loyalty_public(r.card), 'balance', bal, 'remaining', remaining, 'reward', r.reward,
      'next', nxt ->> 'label', 'due_at', r.due_at,
      'subject', subject, 'body', body,
      'note', coalesce(r.card -> 'mail' ->> 'note', ''), 'unsubscribe', r.email_token);
  end loop;
  return out;
end;
$$;
revoke all on function private.claim_loyalty_mails(integer, boolean) from public;
grant execute on function private.claim_loyalty_mails(integer, boolean) to service_role;

-- -----------------------------------------------------------------------------
-- 8. Carte du Wallet : solde affiché (expiration), date d'expiration, cadeau d'anniversaire
-- -----------------------------------------------------------------------------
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
  bal := private.loyalty_balance(m.loyalty_card, m.loyalty_expiry_from, mem);
  nxt := private.loyalty_next(m.loyalty_card, bal);
  return jsonb_build_object(
    'serial', w.serial, 'code', w.code, 'auth_token', w.auth_token, 'apple', w.apple, 'google', w.google,
    'changed_at', floor(extract(epoch from w.changed_at) * 1000)::bigint,
    'merchant', jsonb_build_object('id', m.id, 'name', m.name, 'address', m.address, 'lat', m.lat, 'lng', m.lng,
                                   'published', m.status = 'published'),
    'card', private.loyalty_public(m.loyalty_card) || jsonb_build_object('active', m.loyalty_active, 'paused', m.loyalty_paused),
    'balance', bal, 'visits', mem.visits, 'rewards_earned', mem.rewards_earned,
    'expires_at', case when bal > 0 then private.loyalty_expiry(m.loyalty_card, m.loyalty_expiry_from, mem) end,
    'next', nxt || jsonb_build_object('remaining', (nxt ->> 'at')::int - bal),
    'available', (select coalesce(jsonb_agg(jsonb_build_object('label', rw.reward, 'expires_at', rw.expires_at, 'birthday', rw.birthday)
                                            order by rw.earned_at), '[]'::jsonb)
                    from public.loyalty_rewards rw
                   where rw.merchant_id = w.merchant_id and rw.user_id = w.user_id and rw.used_at is null
                     and (rw.expires_at is null or rw.expires_at > now())));
end;
$$;

-- Remise à zéro pour expiration ou nouvelle date : la carte du Wallet est mise à jour (solde, date affichée)
drop trigger if exists wallet_on_member on public.loyalty_members;
create trigger wallet_on_member after update of balance, visits, rewards_earned, cycle_started_at, last_visit_at on public.loyalty_members
  for each row when (old.balance is distinct from new.balance or old.visits is distinct from new.visits
                     or old.rewards_earned is distinct from new.rewards_earned or old.cycle_started_at is distinct from new.cycle_started_at
                     or old.last_visit_at is distinct from new.last_visit_at)
  execute function private.wallet_on_member();

-- -----------------------------------------------------------------------------
-- 9. Lien « Laisser un avis Google » (adresse donnée par Google Business Profile : « Demander des avis »)
-- -----------------------------------------------------------------------------
create or replace function private.valid_links(p jsonb)
returns boolean language sql immutable set search_path = '' as $$
  select jsonb_typeof(p) = 'object'
     and not exists (select 1 from jsonb_object_keys(p) k where k not in ('instagram', 'website', 'order', 'google_review'))
     and not exists (select 1 from jsonb_each(p) e(k, v)
                     where jsonb_typeof(v) <> 'string' or char_length(v #>> '{}') > 300
                        or (v #>> '{}') !~ '^https://[A-Za-z0-9.-]+\.[A-Za-z]{2,}(/[^\s<>"'']*)?$'
                        or (k = 'google_review' and (v #>> '{}') !~
                              '^https://(g\.page|search\.google\.com|maps\.app\.goo\.gl|g\.co|goo\.gl|(www\.|maps\.)?google\.[a-z]{2,3}(\.[a-z]{2})?)/[^\s<>"'']+$'))
$$;

commit;
