-- Чтение активного состава своей группы не зависит от срока и ручного завершения.
-- Геопозиции, их функции и политики не меняются.
--
-- Отдельной приватной схемы в проекте нет: проверки политик лежат в public.
-- Функция принимает только group_id и читает auth.uid() сама, поэтому вызов
-- через API не принимает чужой UID. В явном ACL остаётся один EXECUTE для
-- authenticated и без GRANT OPTION. Владелец функции и суперпользователь
-- имеют особые полномочия и могут не числиться среди получателей гранта,
-- поэтому это не список всех, кто способен выполнить функцию. Фактическое
-- право anon проверяется отдельно, вместе с наследованием и PUBLIC.
--
-- Владелец функции — владелец public.memberships. На проверенной удалённой
-- базе это postgres. SECURITY DEFINER читает таблицу от его имени.
-- row_security здесь не задаётся: значение off не обходит RLS, а при
-- применимой политике завершает запрос ошибкой и не действует для ролей,
-- которые и так обходят политики.
-- Обход есть только если владелец — superuser, имеет BYPASSRLS либо является
-- владельцем таблицы при выключенной FORCE ROW LEVEL SECURITY. Кроме
-- superuser нужно фактическое право SELECT. Иначе миграция останавливается
-- до создания функции и до замены политики.
-- search_path пустой, имена в теле функции квалифицированы.
--
-- CREATE OR REPLACE не используется. Уже существующая функция
-- is_own_active_member(uuid) повторно используется только если совпадают
-- свойства, от которых зависит результат и доступ: имя аргумента p_group_id,
-- один входной uuid без OUT/INOUT и без значения по умолчанию, результат
-- boolean, не SETOF, не STRICT, не LEAKPROOF, LANGUAGE sql, STABLE,
-- SECURITY DEFINER, пустой search_path, тело, владелец и явный EXECUTE только
-- у authenticated без GRANT OPTION. cost, rows и parallel не сравниваются:
-- на булев результат этого SQL-тела они не влияют. Другое значимое свойство
-- оставляет прежнюю функцию без изменений. Другие сигнатуры имени не
-- рассматриваются.
--
-- Политика memberships: allowed reads удаляется только если её команда —
-- SELECT. Команда ALL или любая другая не удаляется, миграция останавливается.

do $migration$
declare
  v_owner_oid oid;
  v_owner name;
  v_super boolean;
  v_bypass boolean;
  v_force boolean;
  v_can_select boolean;
  v_function oid;
  v_created boolean := false;
  v_body constant text := $body$select exists (
  select 1
  from public.memberships as membership
  where membership.group_id = p_group_id
    and membership.user_id = auth.uid()
    and membership.status = 'active'
)$body$;
  v_grantee oid;
  v_grantees text[];
  v_anon_execute boolean;
  v_policy_command "char";
  v_definer boolean;
  v_volatile "char";
  v_function_owner oid;
  v_language oid;
  v_returns_set boolean;
  v_return_type oid;
  v_strict boolean;
  v_leakproof boolean;
  v_defaults integer;
  v_argument_modes "char"[];
  v_argument_name text;
  v_source text;
  v_config text[];
begin
  if not exists (
    select 1
    from pg_class
    where oid = 'public.memberships'::regclass
      and relkind = 'r'
      and relrowsecurity
  ) then
    raise exception 'RLS на public.memberships выключена';
  end if;

  if exists (
    select 1
    from pg_policy
    where polrelid = 'public.memberships'::regclass
      and polcmd in ('r', '*')
      and polname is distinct from 'memberships: allowed reads'
  ) then
    raise exception 'у public.memberships есть другая политика чтения';
  end if;

  select
    relation.relowner,
    owner_role.rolname,
    owner_role.rolsuper,
    owner_role.rolbypassrls,
    relation.relforcerowsecurity,
    has_table_privilege(relation.relowner, relation.oid, 'SELECT')
    into v_owner_oid, v_owner, v_super, v_bypass, v_force, v_can_select
  from pg_class as relation
  join pg_roles as owner_role on owner_role.oid = relation.relowner
  where relation.oid = 'public.memberships'::regclass;

  if v_owner is null then
    raise exception 'public.memberships не найдена';
  end if;

  if not (v_super or v_bypass or not v_force) then
    raise exception
      'владелец public.memberships (%) не читает таблицу мимо её RLS: FORCE ROW LEVEL SECURITY включена, а роль не является superuser и не имеет BYPASSRLS',
      v_owner;
  end if;

  if not (v_super or v_can_select) then
    raise exception
      'владелец public.memberships (%) не имеет права SELECT на эту таблицу',
      v_owner;
  end if;

  select proc.oid
    into v_function
  from pg_proc as proc
  join pg_namespace as namespace on namespace.oid = proc.pronamespace
  where namespace.nspname = 'public'
    and proc.proname = 'is_own_active_member'
    and proc.pronargs = 1
    and proc.proargtypes[0] = 'uuid'::regtype;

  if v_function is null then
    execute format(
      $sql$
        create function public.is_own_active_member(p_group_id uuid)
        returns boolean
        language sql
        stable
        security definer
        set search_path = ''
        as %L
      $sql$,
      v_body
    );
    v_created := true;

    execute format(
      'alter function public.is_own_active_member(uuid) owner to %I',
      v_owner
    );

    revoke all privileges on function public.is_own_active_member(uuid)
      from public;
    for v_grantee in
      select distinct acl.grantee
      from pg_proc as proc
      cross join lateral aclexplode(proc.proacl) as acl
      where proc.oid = 'public.is_own_active_member(uuid)'::regprocedure
        and acl.grantee <> 0
    loop
      execute format(
        'revoke all privileges on function public.is_own_active_member(uuid) from %I',
        pg_get_userbyid(v_grantee)
      );
    end loop;
    grant execute on function public.is_own_active_member(uuid)
      to authenticated;
  end if;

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
    where proc.oid = 'public.is_own_active_member(uuid)'::regprocedure
      and acl.privilege_type = 'EXECUTE'
  ) as grants;

  if not exists (select 1 from pg_roles where rolname = 'anon') then
    if v_created then
      drop function public.is_own_active_member(uuid);
    end if;
    raise exception
      'роль anon не найдена; фактическое право EXECUTE проверить нельзя, функция не изменена';
  end if;

  v_anon_execute := has_function_privilege(
    'anon'::name,
    'public.is_own_active_member(uuid)'::regprocedure,
    'EXECUTE'
  );

  select
    proc.prosecdef,
    proc.provolatile,
    proc.proowner,
    proc.prolang,
    proc.proretset,
    proc.prorettype,
    proc.proisstrict,
    proc.proleakproof,
    proc.pronargdefaults,
    proc.proargmodes,
    proc.proargnames[1],
    btrim(proc.prosrc),
    proc.proconfig
    into
      v_definer,
      v_volatile,
      v_function_owner,
      v_language,
      v_returns_set,
      v_return_type,
      v_strict,
      v_leakproof,
      v_defaults,
      v_argument_modes,
      v_argument_name,
      v_source,
      v_config
  from pg_proc as proc
  where proc.oid = 'public.is_own_active_member(uuid)'::regprocedure;

  -- Несовпадение существующей функции не меняет её. Проверки идут по одной,
  -- чтобы отказ называл конкретное свойство, а не соседнее отличие.
  if not v_created and v_argument_name is distinct from 'p_group_id' then
    raise exception
      'public.is_own_active_member(uuid) уже существует и не изменена: имя входного аргумента не p_group_id';
  end if;

  if not v_created and v_returns_set then
    raise exception
      'public.is_own_active_member(uuid) уже существует и не изменена: функция возвращает набор';
  end if;

  if not v_created and v_return_type is distinct from 'boolean'::regtype then
    raise exception
      'public.is_own_active_member(uuid) уже существует и не изменена: тип результата не boolean';
  end if;

  if not v_created and v_strict then
    raise exception
      'public.is_own_active_member(uuid) уже существует и не изменена: функция объявлена STRICT';
  end if;

  if not v_created and v_leakproof then
    raise exception
      'public.is_own_active_member(uuid) уже существует и не изменена: функция объявлена LEAKPROOF';
  end if;

  if not v_created and v_defaults is distinct from 0 then
    raise exception
      'public.is_own_active_member(uuid) уже существует и не изменена: у аргумента есть значение по умолчанию';
  end if;

  if not v_created and (
    v_definer is distinct from true
    or v_volatile is distinct from 's'
    or v_function_owner is distinct from v_owner_oid
    or v_language is distinct from (select oid from pg_language where lanname = 'sql')
    or v_argument_modes is not null
    or v_source is distinct from btrim(v_body)
    or coalesce(array_length(v_config, 1), 0) is distinct from 1
    or v_config[1] not in ('search_path=', 'search_path=""')
  ) then
    raise exception
      'public.is_own_active_member(uuid) уже существует и не изменена: определение функции не совпадает с миграцией';
  end if;

  if v_grantees is distinct from array['authenticated']::text[] then
    if v_created then
      drop function public.is_own_active_member(uuid);
      raise exception
        'новая public.is_own_active_member(uuid) удалена: явные права EXECUTE не сошлись (%)',
        v_grantees;
    end if;
    if v_grantees = array['authenticated WITH GRANT OPTION']::text[] then
      raise exception
        'public.is_own_active_member(uuid) уже существует и не изменена: явный EXECUTE для authenticated выдан с GRANT OPTION';
    end if;
    raise exception
      'public.is_own_active_member(uuid) уже существует и не изменена: явные права EXECUTE отличаются (%)',
      v_grantees;
  end if;

  if v_anon_execute then
    if v_created then
      drop function public.is_own_active_member(uuid);
      raise exception
        'новая public.is_own_active_member(uuid) удалена: роль anon фактически может выполнять функцию';
    end if;
    raise exception
      'public.is_own_active_member(uuid) уже существует и не изменена: роль anon фактически может выполнять функцию';
  end if;

  if v_created and (
    v_definer is distinct from true
    or v_volatile is distinct from 's'
    or v_function_owner is distinct from v_owner_oid
    or v_returns_set
    or v_return_type is distinct from 'boolean'::regtype
    or v_strict
    or v_leakproof
    or v_defaults is distinct from 0
    or v_argument_name is distinct from 'p_group_id'
    or v_argument_modes is not null
    or v_source is distinct from btrim(v_body)
    or coalesce(array_length(v_config, 1), 0) is distinct from 1
    or v_config[1] not in ('search_path=', 'search_path=""')
  ) then
    drop function public.is_own_active_member(uuid);
    raise exception
      'новая public.is_own_active_member(uuid) удалена: определение не совпало с миграцией';
  end if;

  select policy.polcmd
    into v_policy_command
  from pg_policy as policy
  where policy.polrelid = 'public.memberships'::regclass
    and policy.polname = 'memberships: allowed reads';

  if found and v_policy_command is distinct from 'r' then
    raise exception
      'политика memberships: allowed reads имеет команду %, а не SELECT; политика не удалена',
      case v_policy_command
        when '*' then 'ALL'
        when 'a' then 'INSERT'
        when 'w' then 'UPDATE'
        when 'd' then 'DELETE'
        else v_policy_command::text
      end;
  end if;

  drop policy if exists "memberships: allowed reads" on public.memberships;

  create policy "memberships: allowed reads"
  on public.memberships
  for select
  to authenticated
  using (
    user_id = auth.uid()
    or (
      status = 'active'
      and public.is_own_active_member(group_id)
    )
  );
end
$migration$;
