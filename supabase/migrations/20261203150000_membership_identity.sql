-- Имя и аватар активного участника в своей строке memberships.
-- accept_group_invitation и accept_saved_group_invitation не меняются.
-- Новых колонок нет: используются display_name и avatar_id.

create function public.set_membership_identity(
  p_group_id uuid,
  p_display_name text,
  p_avatar_id text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_display_name text := btrim(coalesce(p_display_name, ''));
  v_avatar_id text := btrim(coalesce(p_avatar_id, ''));
  v_updated integer;
begin
  if auth.uid() is null then
    raise exception 'Требуется авторизация';
  end if;

  if v_display_name = '' or char_length(v_display_name) > 40 then
    raise exception 'Имя участника должно содержать от 1 до 40 символов';
  end if;

  if v_avatar_id = '' or char_length(v_avatar_id) > 40 then
    raise exception 'Идентификатор аватара должен содержать от 1 до 40 символов';
  end if;

  update public.memberships
  set
    display_name = v_display_name,
    avatar_id = v_avatar_id,
    updated_at = now()
  where group_id = p_group_id
    and user_id = auth.uid()
    and status = 'active';

  get diagnostics v_updated = row_count;
  if v_updated = 0 then
    raise exception 'Активное членство в группе не найдено';
  end if;
end;
$$;

do $migration$
declare
  v_owner name;
  v_grantee oid;
  v_grantees text[];
  v_anon_execute boolean;
begin
  select pg_get_userbyid(relation.relowner)
    into v_owner
  from pg_class as relation
  where relation.oid = 'public.memberships'::regclass;

  if v_owner is null then
    drop function public.set_membership_identity(uuid, text, text);
    raise exception 'public.memberships не найдена';
  end if;

  execute format(
    'alter function public.set_membership_identity(uuid, text, text) owner to %I',
    v_owner
  );

  revoke all privileges on function public.set_membership_identity(uuid, text, text)
    from public;

  for v_grantee in
    select distinct acl.grantee
    from pg_proc as proc
    cross join lateral aclexplode(proc.proacl) as acl
    where proc.oid = 'public.set_membership_identity(uuid, text, text)'::regprocedure
  loop
    if v_grantee = 0 then
      execute 'revoke all privileges on function public.set_membership_identity(uuid, text, text) from public';
    else
      execute format(
        'revoke all privileges on function public.set_membership_identity(uuid, text, text) from %I',
        pg_get_userbyid(v_grantee)
      );
    end if;
  end loop;

  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke all privileges on function public.set_membership_identity(uuid, text, text)
      from anon;
  end if;

  grant execute on function public.set_membership_identity(uuid, text, text)
    to authenticated;

  select coalesce(array_agg(privilege_label order by privilege_label), '{}'::text[])
    into v_grantees
  from (
    select case
      when acl.grantee = 0 then 'PUBLIC'
      else pg_get_userbyid(acl.grantee)
    end
      || case
        when acl.is_grantable then ' WITH GRANT OPTION'
        else ''
      end as privilege_label
    from pg_proc as proc
    cross join lateral aclexplode(
      coalesce(proc.proacl, acldefault('f', proc.proowner))
    ) as acl
    where proc.oid = 'public.set_membership_identity(uuid, text, text)'::regprocedure
      and acl.privilege_type = 'EXECUTE'
  ) as grants;

  if v_grantees is distinct from array['authenticated']::text[] then
    drop function public.set_membership_identity(uuid, text, text);
    raise exception
      'явные права EXECUTE у set_membership_identity не сошлись (%)',
      v_grantees;
  end if;

  if not exists (select 1 from pg_roles where rolname = 'anon') then
    drop function public.set_membership_identity(uuid, text, text);
    raise exception
      'роль anon не найдена; фактическое право EXECUTE проверить нельзя';
  end if;

  v_anon_execute := has_function_privilege(
    'anon'::name,
    'public.set_membership_identity(uuid, text, text)'::regprocedure,
    'EXECUTE'
  );

  if v_anon_execute then
    drop function public.set_membership_identity(uuid, text, text);
    raise exception
      'роль anon фактически может выполнять set_membership_identity';
  end if;
end
$migration$;
