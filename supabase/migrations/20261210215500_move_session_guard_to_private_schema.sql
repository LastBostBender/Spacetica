create or replace function private.enforce_single_active_session()
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  jwt_claims jsonb;
  jwt_session_id uuid;
  jwt_user_id uuid;
begin
  jwt_claims := nullif(current_setting('request.jwt.claims', true), '')::jsonb;

  -- Public and service-role requests do not represent a player session.
  if coalesce(jwt_claims ->> 'role', '') <> 'authenticated' then
    return;
  end if;

  begin
    jwt_session_id := nullif(jwt_claims ->> 'session_id', '')::uuid;
    jwt_user_id := nullif(jwt_claims ->> 'sub', '')::uuid;
  exception
    when invalid_text_representation then
      raise sqlstate 'PT401'
        using message = 'SPACETICA_SESSION_REPLACED',
              detail = 'The authenticated session is no longer valid.',
              hint = 'Sign in again to continue.';
  end;

  if jwt_session_id is null or jwt_user_id is null then
    raise sqlstate 'PT401'
      using message = 'SPACETICA_SESSION_REPLACED',
            detail = 'The authenticated session is no longer valid.',
            hint = 'Sign in again to continue.';
  end if;

  if not exists (
    select 1
    from auth.sessions as active_session
    where active_session.id = jwt_session_id
      and active_session.user_id = jwt_user_id
      and (
        active_session.not_after is null
        or active_session.not_after > pg_catalog.now()
      )
  ) then
    raise sqlstate 'PT401'
      using message = 'SPACETICA_SESSION_REPLACED',
            detail = 'This session was revoked or replaced by a newer sign-in.',
            hint = 'Sign in again to continue.';
  end if;
end;
$function$;

revoke all on function private.enforce_single_active_session() from public;
grant usage on schema private to authenticator, anon, authenticated, service_role;
grant execute on function private.enforce_single_active_session()
  to authenticator, anon, authenticated, service_role;

alter role authenticator
  set pgrst.db_pre_request = 'private.enforce_single_active_session';

drop function public.enforce_single_active_session();

notify pgrst, 'reload config';
