-- Code après 14 jours sans connexion (20261125120000) : comme les autres fonctions à droits élevés, le calcul passe
-- dans « private » (non exposé par l'API) ; « public » garde des relais sans privilège, aux mêmes noms : rien ne
-- change pour le site.
create or replace function private.login_needs_code()
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((
      select coalesce(a.last_active_at, u.created_at) < now() - interval '14 days'
      from auth.users u left join private.user_activity a on a.user_id = u.id
      where u.id = auth.uid()), false)
    and not exists (
      select 1 from jsonb_array_elements(coalesce(auth.jwt() -> 'amr', '[]'::jsonb)) e
      where e ->> 'method' <> 'password'
        and to_timestamp((e ->> 'timestamp')::bigint) > now() - interval '1 hour');
$$;

create or replace function private.touch_activity()
returns boolean language plpgsql volatile security definer set search_path = '' as $$
begin
  if auth.uid() is null or private.login_needs_code() then return false; end if;
  insert into private.user_activity (user_id, last_active_at) values (auth.uid(), now())
  on conflict (user_id) do update set last_active_at = excluded.last_active_at
    where private.user_activity.last_active_at < now() - interval '5 minutes';
  return true;
end $$;

revoke all on function private.login_needs_code() from public;
revoke all on function private.touch_activity() from public;
grant execute on function private.login_needs_code() to authenticated;
grant execute on function private.touch_activity() to authenticated;

create or replace function public.login_needs_code()
returns boolean language sql stable security invoker set search_path = '' as $$ select private.login_needs_code() $$;
create or replace function public.touch_activity()
returns boolean language sql volatile security invoker set search_path = '' as $$ select private.touch_activity() $$;
-- Droits inchangés (accordés en 20261125120000) : personnes connectées seulement
