-- Проверка чтения состава через RLS.
-- Это не миграция. На удалённый проект не запускать.
--
-- Куда: одноразовая локальная база, где уже применена миграция
-- 20261202160000_membership_roster_reads.sql. В конце этот файл снова
-- запускает её внутри своей транзакции на заведомо несовместимых объектах
-- и проверяет, что она останавливается. ROLLBACK снимает эти изменения.

\set ON_ERROR_STOP on

begin;

do $marker$
begin
  if to_regclass('geo_groups_test.disposable_database') is null then
    raise exception 'нет маркера одноразовой тестовой базы';
  end if;
  if not exists (
    select 1
    from geo_groups_test.disposable_database as d
    where d.marker = 'geo_groups_rpc_disposable'
  ) then
    raise exception 'маркер одноразовой тестовой базы не совпал';
  end if;
end
$marker$;

create function pg_temp.switch_jwt(
  p_uid uuid,
  p_anonymous boolean,
  p_role text
)
returns void
language plpgsql
as $$
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object(
      'sub', p_uid,
      'role', p_role,
      'is_anonymous', p_anonymous
    )::text,
    true
  );
  perform set_config('request.jwt.claim.sub', coalesce(p_uid::text, ''), true);
  perform set_config('request.jwt.claim.role', p_role, true);
end;
$$;

create function pg_temp.visible_member_ids(p_group_id uuid)
returns uuid[]
language sql
stable
as $$
  select coalesce(array_agg(membership.user_id order by membership.user_id), '{}'::uuid[])
  from public.memberships as membership
  where membership.group_id = p_group_id;
$$;

create function pg_temp.assert_ids(
  p_label text,
  p_actual uuid[],
  p_expected uuid[]
)
returns void
language plpgsql
as $$
declare
  v_expected uuid[];
begin
  select coalesce(array_agg(member_id order by member_id), '{}'::uuid[])
    into v_expected
  from unnest(coalesce(p_expected, '{}'::uuid[])) as member_id;

  if p_actual is distinct from v_expected then
    raise exception '%: ожидали %, получили %', p_label, v_expected, p_actual;
  end if;
end;
$$;

create temp table roster_fixture (
  organizer uuid,
  peer uuid,
  anonymous_user uuid,
  left_user uuid,
  removed_user uuid,
  invited_user uuid,
  stranger uuid,
  before_group uuid,
  during_group uuid,
  expired_group uuid,
  manual_group uuid
);

create function pg_temp.assert_roster_behavior()
returns void
language plpgsql
as $$
declare
  v_organizer uuid;
  v_peer uuid;
  v_anonymous uuid;
  v_left uuid;
  v_removed uuid;
  v_invited uuid;
  v_stranger uuid;
  v_before uuid;
  v_during uuid;
  v_expired uuid;
  v_manual uuid;
  v_active uuid[];
  v_count int;
begin
  select
    organizer,
    peer,
    anonymous_user,
    left_user,
    removed_user,
    invited_user,
    stranger,
    before_group,
    during_group,
    expired_group,
    manual_group
    into
      v_organizer,
      v_peer,
      v_anonymous,
      v_left,
      v_removed,
      v_invited,
      v_stranger,
      v_before,
      v_during,
      v_expired,
      v_manual
  from roster_fixture;

  v_active := array[v_organizer, v_peer, v_anonymous];

  perform pg_temp.switch_jwt(v_peer, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_ids(
    'peer before',
    pg_temp.visible_member_ids(v_before),
    v_active
  );
  perform pg_temp.assert_ids(
    'peer during',
    pg_temp.visible_member_ids(v_during),
    v_active
  );
  perform pg_temp.assert_ids(
    'peer expired',
    pg_temp.visible_member_ids(v_expired),
    v_active
  );
  perform pg_temp.assert_ids(
    'peer manual',
    pg_temp.visible_member_ids(v_manual),
    v_active
  );
  if public.is_own_active_member(v_before) is distinct from true
     or public.is_own_active_member(gen_random_uuid()) is distinct from false then
    raise exception 'проверка собственного членства для участника неверна';
  end if;
  select count(*) into v_count from public.locations where group_id = v_before;
  if v_count <> 0 then
    raise exception 'до начала видна геопозиция: %', v_count;
  end if;
  select count(*) into v_count from public.locations where group_id = v_during;
  if v_count <> 1 then
    raise exception 'во время группы геопозиция не читается: %', v_count;
  end if;
  select count(*) into v_count from public.locations where group_id = v_expired;
  if v_count <> 0 then
    raise exception 'после истечения срока видна геопозиция: %', v_count;
  end if;
  select count(*) into v_count from public.locations where group_id = v_manual;
  if v_count <> 0 then
    raise exception 'после ручного завершения видна геопозиция: %', v_count;
  end if;

  execute 'reset role';
  perform pg_temp.switch_jwt(v_anonymous, true, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_ids(
    'anonymous before',
    pg_temp.visible_member_ids(v_before),
    v_active
  );
  perform pg_temp.assert_ids(
    'anonymous during',
    pg_temp.visible_member_ids(v_during),
    v_active
  );
  perform pg_temp.assert_ids(
    'anonymous expired',
    pg_temp.visible_member_ids(v_expired),
    v_active
  );
  perform pg_temp.assert_ids(
    'anonymous manual',
    pg_temp.visible_member_ids(v_manual),
    v_active
  );

  execute 'reset role';
  perform pg_temp.switch_jwt(v_organizer, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_ids(
    'organizer before',
    pg_temp.visible_member_ids(v_before),
    v_active
  );
  perform pg_temp.assert_ids(
    'organizer during',
    pg_temp.visible_member_ids(v_during),
    v_active
  );
  perform pg_temp.assert_ids(
    'organizer expired',
    pg_temp.visible_member_ids(v_expired),
    v_active
  );
  perform pg_temp.assert_ids(
    'organizer manual',
    pg_temp.visible_member_ids(v_manual),
    v_active
  );

  execute 'reset role';
  perform pg_temp.switch_jwt(v_left, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_ids(
    'left during',
    pg_temp.visible_member_ids(v_during),
    array[v_left]
  );
  if public.is_own_active_member(v_during) is distinct from false then
    raise exception 'вышедший остался активным членом';
  end if;

  execute 'reset role';
  perform pg_temp.switch_jwt(v_removed, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_ids(
    'removed during',
    pg_temp.visible_member_ids(v_during),
    array[v_removed]
  );

  execute 'reset role';
  perform pg_temp.switch_jwt(v_invited, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_ids(
    'invited before',
    pg_temp.visible_member_ids(v_before),
    array[v_invited]
  );

  execute 'reset role';
  perform pg_temp.switch_jwt(v_stranger, false, 'authenticated');
  execute 'set local role authenticated';
  select count(*)
    into v_count
  from public.memberships
  where group_id in (v_before, v_during, v_expired, v_manual);
  if v_count <> 0 then
    raise exception 'посторонний видит состав: %', v_count;
  end if;
  execute 'reset role';
end;
$$;

do $test$
declare
  v_organizer uuid := gen_random_uuid();
  v_peer uuid := gen_random_uuid();
  v_anonymous uuid := gen_random_uuid();
  v_left uuid := gen_random_uuid();
  v_removed uuid := gen_random_uuid();
  v_invited uuid := gen_random_uuid();
  v_stranger uuid := gen_random_uuid();
  v_before uuid := gen_random_uuid();
  v_during uuid := gen_random_uuid();
  v_expired uuid := gen_random_uuid();
  v_manual uuid := gen_random_uuid();
  v_count int;
  v_using text;
  v_location_using text;
  v_arguments text;
  v_owner name;
  v_table_owner name;
  v_config text[];
  v_definer boolean;
  v_retset boolean;
  v_argname text;
  v_owner_super boolean;
  v_owner_bypass boolean;
  v_force_rls boolean;
  v_owner_can_select boolean;
  v_login text := session_user;
begin
  select
    pg_get_userbyid(relation.relowner),
    owner_role.rolsuper,
    owner_role.rolbypassrls,
    relation.relforcerowsecurity,
    has_table_privilege(relation.relowner, relation.oid, 'SELECT')
    into v_table_owner, v_owner_super, v_owner_bypass, v_force_rls, v_owner_can_select
  from pg_class as relation
  join pg_roles as owner_role on owner_role.oid = relation.relowner
  where relation.oid = 'public.memberships'::regclass;

  if not (v_owner_super or v_owner_bypass or not v_force_rls) then
    raise exception
      'владелец memberships не обходит RLS: force=%, super=%, bypass=%',
      v_force_rls, v_owner_super, v_owner_bypass;
  end if;
  if not (v_owner_super or v_owner_can_select) then
    raise exception 'владелец memberships не имеет SELECT';
  end if;

  select
    pg_get_function_arguments(proc.oid),
    pg_get_userbyid(proc.proowner),
    proc.proconfig,
    proc.prosecdef,
    proc.proretset,
    proc.proargnames[1]
    into v_arguments, v_owner, v_config, v_definer, v_retset, v_argname
  from pg_proc as proc
  join pg_namespace as namespace on namespace.oid = proc.pronamespace
  where namespace.nspname = 'public'
    and proc.proname = 'is_own_active_member'
    and proc.pronargs = 1
    and proc.proargtypes[0] = 'uuid'::regtype
    and proc.prorettype = 'boolean'::regtype;

  if v_arguments is distinct from 'p_group_id uuid'
     or v_owner is distinct from v_table_owner
     or v_definer is distinct from true
     or v_retset
     or v_argname is distinct from 'p_group_id'
     or coalesce(array_length(v_config, 1), 0) <> 1
     or v_config[1] not in ('search_path=', 'search_path=""') then
    raise exception
      'функция is_own_active_member не совпала с ожиданием: args=%, owner=%, config=%',
      v_arguments, v_owner, v_config;
  end if;

  if exists (
    select 1
    from pg_proc as proc
    join pg_namespace as namespace on namespace.oid = proc.pronamespace
    cross join lateral aclexplode(
      coalesce(proc.proacl, acldefault('f', proc.proowner))
    ) as acl
    where namespace.nspname = 'public'
      and proc.proname = 'is_own_active_member'
      and proc.pronargs = 1
      and proc.proargtypes[0] = 'uuid'::regtype
      and acl.privilege_type = 'EXECUTE'
      and (
        acl.grantee = 0
        or pg_get_userbyid(acl.grantee) is distinct from 'authenticated'
        or acl.is_grantable
      )
  ) then
    raise exception 'явный EXECUTE выдан не только authenticated без GRANT OPTION';
  end if;

  if has_function_privilege(
    'anon',
    'public.is_own_active_member(uuid)',
    'EXECUTE'
  ) then
    raise exception 'anon фактически может выполнять is_own_active_member';
  end if;

  if not exists (
    select 1
    from pg_proc as proc
    join pg_namespace as namespace on namespace.oid = proc.pronamespace
    cross join lateral aclexplode(
      coalesce(proc.proacl, acldefault('f', proc.proowner))
    ) as acl
    where namespace.nspname = 'public'
      and proc.proname = 'is_own_active_member'
      and proc.pronargs = 1
      and proc.proargtypes[0] = 'uuid'::regtype
      and acl.privilege_type = 'EXECUTE'
      and pg_get_userbyid(acl.grantee) = 'authenticated'
  ) then
    raise exception 'EXECUTE не выдан authenticated';
  end if;

  if (
    select policy.polcmd
    from pg_policy as policy
    where policy.polrelid = 'public.memberships'::regclass
      and policy.polname = 'memberships: allowed reads'
  ) is distinct from 'r' then
    raise exception 'политика memberships: allowed reads не является SELECT';
  end if;

  select count(*)
    into v_count
  from pg_policy
  where polrelid = 'public.memberships'::regclass
    and polcmd = 'r';
  if v_count <> 1 then
    raise exception 'политик SELECT у memberships: %', v_count;
  end if;

  select pg_get_expr(policy.polqual, policy.polrelid)
    into v_using
  from pg_policy as policy
  where policy.polrelid = 'public.memberships'::regclass
    and policy.polname = 'memberships: allowed reads'
    and policy.polcmd = 'r'
    and policy.polroles = array[(select oid from pg_roles where rolname = 'authenticated')];
  if v_using is null
     or position('is_own_active_member' in v_using) = 0
     or position('is_active_member' in v_using) > 0
     or position('auth.uid()' in v_using) = 0 then
    raise exception 'политика чтения memberships: %', v_using;
  end if;

  if exists (
    select 1
    from pg_attribute as attribute
    where attribute.attrelid = 'public.memberships'::regclass
      and attribute.attnum > 0
      and not attribute.attisdropped
      and attribute.attacl is not null
  ) then
    raise exception 'у memberships появились поколоночные права';
  end if;

  select pg_get_expr(policy.polqual, policy.polrelid)
    into v_location_using
  from pg_policy as policy
  join pg_class as relation on relation.oid = policy.polrelid
  join pg_namespace as namespace on namespace.oid = relation.relnamespace
  where namespace.nspname = 'public'
    and relation.relname = 'locations'
    and policy.polcmd = 'r';
  if v_location_using is null
     or position('is_active_member' in v_location_using) = 0
     or position('is_own_active_member' in v_location_using) > 0 then
    raise exception 'политика locations изменилась: %', v_location_using;
  end if;

  insert into auth.users (
    instance_id, id, aud, role, email,
    raw_app_meta_data, raw_user_meta_data,
    created_at, updated_at,
    confirmation_token, email_change, email_change_token_new, recovery_token,
    is_anonymous
  )
  select
    '00000000-0000-0000-0000-000000000000',
    user_id,
    'authenticated',
    'authenticated',
    user_id::text || '@roster-test.invalid',
    case
      when anonymous then '{"provider":"anonymous","providers":["anonymous"]}'::jsonb
      else '{"provider":"email","providers":["email"]}'::jsonb
    end,
    '{}'::jsonb,
    now(),
    now(),
    '', '', '', '',
    anonymous
  from (
    values
      (v_organizer, false),
      (v_peer, false),
      (v_anonymous, true),
      (v_left, false),
      (v_removed, false),
      (v_invited, false),
      (v_stranger, false)
  ) as users(user_id, anonymous);

  insert into public.groups (id, name, creator_id, starts_at, ends_at)
  values
    (
      v_before,
      'roster before',
      v_organizer,
      now() + interval '1 day',
      now() + interval '2 days'
    ),
    (
      v_during,
      'roster during',
      v_organizer,
      now() - interval '1 day',
      now() + interval '1 day'
    ),
    (
      v_expired,
      'roster expired',
      v_organizer,
      now() - interval '2 days',
      now() - interval '1 hour'
    ),
    (
      v_manual,
      'roster manual',
      v_organizer,
      now() - interval '1 day',
      now() + interval '1 day'
    );

  update public.groups
  set ended_at = clock_timestamp(),
      ended_by_user_id = v_organizer
  where id = v_manual;

  insert into public.memberships (group_id, user_id, role, status, display_name)
  select group_id, v_organizer, 'organizer', 'active', 'Организатор'
  from (values (v_before), (v_during), (v_expired), (v_manual)) as groups(group_id);

  insert into public.memberships (group_id, user_id, role, status, display_name)
  select group_id, member_id, 'participant', member_status::public.membership_status, member_name
  from (values (v_before), (v_during), (v_expired), (v_manual)) as groups(group_id)
  cross join (
    values
      (v_peer, 'active', 'Участник'),
      (v_anonymous, 'active', 'Аноним'),
      (v_invited, 'invited', 'Приглашённый')
  ) as members(member_id, member_status, member_name);

  insert into public.memberships (
    group_id, user_id, role, status, display_name, left_at
  )
  select group_id, v_left, 'participant', 'left', 'Вышедший', clock_timestamp()
  from (values (v_before), (v_during), (v_expired), (v_manual)) as groups(group_id);

  insert into public.memberships (group_id, user_id, role, status, display_name)
  select group_id, v_removed, 'participant', 'removed', 'Удалённый'
  from (values (v_before), (v_during), (v_expired), (v_manual)) as groups(group_id);

  insert into public.locations (group_id, user_id, latitude, longitude, updated_at)
  values
    (v_before, v_organizer, 1, 2, clock_timestamp()),
    (v_during, v_organizer, 1, 2, clock_timestamp()),
    (v_expired, v_organizer, 1, 2, clock_timestamp()),
    (v_manual, v_organizer, 1, 2, clock_timestamp());

  select count(*) into v_count
  from public.locations
  where group_id = v_before and user_id = v_organizer;
  if v_count <> 1 then
    raise exception 'точка группы до начала не вставлена: %', v_count;
  end if;
  select count(*) into v_count
  from public.locations
  where group_id = v_during and user_id = v_organizer;
  if v_count <> 1 then
    raise exception 'точка идущей группы не вставлена: %', v_count;
  end if;
  select count(*) into v_count
  from public.locations
  where group_id = v_expired and user_id = v_organizer;
  if v_count <> 1 then
    raise exception 'точка истёкшей группы не вставлена: %', v_count;
  end if;
  select count(*) into v_count
  from public.locations
  where group_id = v_manual and user_id = v_organizer;
  if v_count <> 1 then
    raise exception 'точка завершённой группы не вставлена: %', v_count;
  end if;

  insert into roster_fixture (
    organizer,
    peer,
    anonymous_user,
    left_user,
    removed_user,
    invited_user,
    stranger,
    before_group,
    during_group,
    expired_group,
    manual_group
  )
  values (
    v_organizer,
    v_peer,
    v_anonymous,
    v_left,
    v_removed,
    v_invited,
    v_stranger,
    v_before,
    v_during,
    v_expired,
    v_manual
  );

  perform pg_temp.assert_roster_behavior();

  perform pg_temp.switch_jwt(v_stranger, false, 'anon');
  execute 'set local role anon';
  if current_user is distinct from 'anon' then
    raise exception 'перед чтением роль не anon: %', current_user;
  end if;
  begin
    perform 1 from public.memberships;
    raise exception 'роль anon прочитала memberships';
  exception
    when insufficient_privilege then
      null;
  end;
  execute 'reset role';

  if current_user is distinct from v_login then
    raise exception 'роль не восстановлена: %', current_user;
  end if;
end;
$test$;

create temp table roster_migration_result (
  scenario text primary key,
  failed boolean not null,
  message text
);

create temp table roster_policy_snapshot (
  scenario text primary key,
  policy_id oid,
  policy_name name,
  command "char",
  permissive boolean,
  roles oid[],
  using_expression text,
  check_expression text
);

create function pg_temp.snapshot_roster_policy(p_scenario text)
returns void
language plpgsql
as $$
begin
  delete from roster_policy_snapshot where scenario = p_scenario;
  insert into roster_policy_snapshot (
    scenario,
    policy_id,
    policy_name,
    command,
    permissive,
    roles,
    using_expression,
    check_expression
  )
  select
    p_scenario,
    policy.oid,
    policy.polname,
    policy.polcmd,
    policy.polpermissive,
    policy.polroles,
    pg_get_expr(policy.polqual, policy.polrelid),
    pg_get_expr(policy.polwithcheck, policy.polrelid)
  from pg_policy as policy
  where policy.polrelid = 'public.memberships'::regclass
    and policy.polname = 'memberships: allowed reads';
end;
$$;

create function pg_temp.assert_roster_policy_unchanged(p_scenario text)
returns void
language plpgsql
as $$
declare
  v_saved roster_policy_snapshot%rowtype;
  v_policy_id oid;
  v_name name;
  v_command "char";
  v_permissive boolean;
  v_roles oid[];
  v_using text;
  v_check text;
begin
  select *
    into v_saved
  from roster_policy_snapshot
  where scenario = p_scenario;
  if not found then
    raise exception '%: снимок политики не сохранён', p_scenario;
  end if;

  select
    policy.oid,
    policy.polname,
    policy.polcmd,
    policy.polpermissive,
    policy.polroles,
    pg_get_expr(policy.polqual, policy.polrelid),
    pg_get_expr(policy.polwithcheck, policy.polrelid)
    into v_policy_id, v_name, v_command, v_permissive, v_roles, v_using, v_check
  from pg_policy as policy
  where policy.polrelid = 'public.memberships'::regclass
    and policy.polname = 'memberships: allowed reads';

  if not found
     or v_policy_id is distinct from v_saved.policy_id
     or v_name is distinct from v_saved.policy_name
     or v_command is distinct from v_saved.command
     or v_permissive is distinct from v_saved.permissive
     or v_roles is distinct from v_saved.roles
     or v_using is distinct from v_saved.using_expression
     or v_check is distinct from v_saved.check_expression then
    raise exception '%: определение или идентификатор политики изменились', p_scenario;
  end if;
end;
$$;

-- Подготовка каждого отказа идёт при ON_ERROR_STOP on.
-- Он выключается только на сам запуск миграции. Сразу после \ir признак
-- ERROR и текст LAST_ERROR_MESSAGE копируются в переменные psql, до любого
-- следующего SQL: успешный запрос ставит ERROR в false и прежний текст
-- ошибки не затирает.
\set ON_ERROR_STOP on
savepoint guard_policy_all;
drop policy "memberships: allowed reads" on public.memberships;
create policy "memberships: allowed reads"
on public.memberships
for all
to authenticated
using (true)
with check (true);
select pg_temp.snapshot_roster_policy('policy_all');
\set ON_ERROR_STOP off
\set ON_ERROR_ROLLBACK on
\ir ../migrations/20261202160000_membership_roster_reads.sql
\set roster_failed :ERROR
\set roster_message :LAST_ERROR_MESSAGE
\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
insert into roster_migration_result (scenario, failed, message)
values ('policy_all', :'roster_failed' = 'true', :'roster_message');
do $guard_policy_all$
declare
  v_failed boolean;
  v_message text;
begin
  select failed, message
    into v_failed, v_message
  from roster_migration_result
  where scenario = 'policy_all';
  if v_failed is distinct from true then
    raise exception 'policy_all: миграция выполнилась успешно';
  end if;
  if v_message is null
     or position('команду ALL' in v_message) = 0
     or position('политика не удалена' in v_message) = 0 then
    raise exception using
      message = format('policy_all: ожидалась защита команды политики, получено: %s', v_message);
  end if;
  perform pg_temp.assert_roster_policy_unchanged('policy_all');
end
$guard_policy_all$;
rollback to savepoint guard_policy_all;

\set ON_ERROR_STOP on
savepoint guard_policy_insert;
drop policy "memberships: allowed reads" on public.memberships;
create policy "memberships: allowed reads"
on public.memberships
for insert
to authenticated
with check (true);
select pg_temp.snapshot_roster_policy('policy_insert');
\set ON_ERROR_STOP off
\set ON_ERROR_ROLLBACK on
\ir ../migrations/20261202160000_membership_roster_reads.sql
\set roster_failed :ERROR
\set roster_message :LAST_ERROR_MESSAGE
\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
insert into roster_migration_result (scenario, failed, message)
values ('policy_insert', :'roster_failed' = 'true', :'roster_message');
do $guard_policy_insert$
declare
  v_failed boolean;
  v_message text;
begin
  select failed, message
    into v_failed, v_message
  from roster_migration_result
  where scenario = 'policy_insert';
  if v_failed is distinct from true then
    raise exception 'policy_insert: миграция выполнилась успешно';
  end if;
  if v_message is null
     or position('команду INSERT' in v_message) = 0
     or position('политика не удалена' in v_message) = 0 then
    raise exception using
      message = format('policy_insert: ожидалась защита команды политики, получено: %s', v_message);
  end if;
  perform pg_temp.assert_roster_policy_unchanged('policy_insert');
end
$guard_policy_insert$;
rollback to savepoint guard_policy_insert;

-- Имя аргумента нельзя сменить через CREATE OR REPLACE. Зависимая политика
-- снимается, функция создаётся заново с other_id. Тело обязано называть
-- other_id, поэтому исходник тоже отличается; миграция сообщает имя, потому
-- что эта проверка идёт раньше сравнения тела. Политику она создавать не должна.
\set ON_ERROR_STOP on
savepoint guard_argument_name;
drop policy "memberships: allowed reads" on public.memberships;
drop function public.is_own_active_member(uuid);
create function public.is_own_active_member(other_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$select exists (
  select 1
  from public.memberships as membership
  where membership.group_id = other_id
    and membership.user_id = auth.uid()
    and membership.status = 'active'
)$$;
do $grant_argument_name$
declare
  v_owner name;
  v_grantee oid;
begin
  select pg_get_userbyid(relation.relowner)
    into v_owner
  from pg_class as relation
  where relation.oid = 'public.memberships'::regclass;
  execute format(
    'alter function public.is_own_active_member(uuid) owner to %I',
    v_owner
  );
  revoke all privileges on function public.is_own_active_member(uuid) from public;
  for v_grantee in
    select distinct acl.grantee
    from pg_proc as proc
    cross join lateral aclexplode(proc.proacl) as acl
    where proc.oid = 'public.is_own_active_member(uuid)'::regprocedure
  loop
    if v_grantee = 0 then
      execute 'revoke all privileges on function public.is_own_active_member(uuid) from public';
    else
      execute format(
        'revoke all privileges on function public.is_own_active_member(uuid) from %I',
        pg_get_userbyid(v_grantee)
      );
    end if;
  end loop;
  grant execute on function public.is_own_active_member(uuid) to authenticated;
end
$grant_argument_name$;
\set ON_ERROR_STOP off
\set ON_ERROR_ROLLBACK on
\ir ../migrations/20261202160000_membership_roster_reads.sql
\set roster_failed :ERROR
\set roster_message :LAST_ERROR_MESSAGE
\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
insert into roster_migration_result (scenario, failed, message)
values ('argument_name', :'roster_failed' = 'true', :'roster_message');
do $guard_argument_name$
declare
  v_failed boolean;
  v_message text;
begin
  select failed, message
    into v_failed, v_message
  from roster_migration_result
  where scenario = 'argument_name';
  if v_failed is distinct from true then
    raise exception 'argument_name: миграция выполнилась успешно';
  end if;
  if v_message is null
     or position('имя входного аргумента не p_group_id' in v_message) = 0 then
    raise exception using
      message = format('argument_name: ожидалась проверка имени аргумента, получено: %s', v_message);
  end if;
  if (
    select proc.proargnames[1]
    from pg_proc as proc
    where proc.oid = 'public.is_own_active_member(uuid)'::regprocedure
  ) is distinct from 'other_id' then
    raise exception 'argument_name: функция была заменена';
  end if;
  if exists (
    select 1
    from pg_policy as policy
    where policy.polrelid = 'public.memberships'::regclass
      and policy.polname = 'memberships: allowed reads'
  ) then
    raise exception 'argument_name: политика создана заново';
  end if;
end
$guard_argument_name$;
rollback to savepoint guard_argument_name;

-- Возврат набора сохраняет тело, имя аргумента, тип boolean и права.
-- Сменить RETURNS SETOF у существующей функции через CREATE OR REPLACE нельзя,
-- поэтому функция создаётся заново. Зависимую политику перед этим приходится
-- снять; миграция не должна создать её снова.
\set ON_ERROR_STOP on
savepoint guard_set_return;
drop policy "memberships: allowed reads" on public.memberships;
drop function public.is_own_active_member(uuid);
create function public.is_own_active_member(p_group_id uuid)
returns setof boolean
language sql
stable
security definer
set search_path = ''
as $$select exists (
  select 1
  from public.memberships as membership
  where membership.group_id = p_group_id
    and membership.user_id = auth.uid()
    and membership.status = 'active'
)$$;
do $grant_set_return$
declare
  v_owner name;
  v_grantee oid;
begin
  select pg_get_userbyid(relation.relowner)
    into v_owner
  from pg_class as relation
  where relation.oid = 'public.memberships'::regclass;
  execute format(
    'alter function public.is_own_active_member(uuid) owner to %I',
    v_owner
  );
  revoke all privileges on function public.is_own_active_member(uuid) from public;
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
  grant execute on function public.is_own_active_member(uuid) to authenticated;
end
$grant_set_return$;
\set ON_ERROR_STOP off
\set ON_ERROR_ROLLBACK on
\ir ../migrations/20261202160000_membership_roster_reads.sql
\set roster_failed :ERROR
\set roster_message :LAST_ERROR_MESSAGE
\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
insert into roster_migration_result (scenario, failed, message)
values ('set_return', :'roster_failed' = 'true', :'roster_message');
do $guard_set_return$
declare
  v_failed boolean;
  v_message text;
begin
  select failed, message
    into v_failed, v_message
  from roster_migration_result
  where scenario = 'set_return';
  if v_failed is distinct from true then
    raise exception 'set_return: миграция выполнилась успешно';
  end if;
  if v_message is null
     or position('функция возвращает набор' in v_message) = 0 then
    raise exception using
      message = format('set_return: ожидалась проверка набора, получено: %s', v_message);
  end if;
  if (
    select proc.proretset
    from pg_proc as proc
    where proc.oid = 'public.is_own_active_member(uuid)'::regprocedure
  ) is distinct from true then
    raise exception 'set_return: функция была заменена';
  end if;
  if exists (
    select 1
    from pg_policy
    where polrelid = 'public.memberships'::regclass
      and polname = 'memberships: allowed reads'
  ) then
    raise exception 'set_return: политика была создана заново';
  end if;
end
$guard_set_return$;
rollback to savepoint guard_set_return;

-- Тип text нельзя объявить с прежним логическим телом. Сохраняются имя
-- аргумента, отсутствие набора, владелец, SECURITY DEFINER, search_path и
-- явный EXECUTE. Политику снова приходится снять из-за удаления функции.
\set ON_ERROR_STOP on
savepoint guard_return_type;
drop policy "memberships: allowed reads" on public.memberships;
drop function public.is_own_active_member(uuid);
create function public.is_own_active_member(p_group_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when exists (
      select 1
      from public.memberships as membership
      where membership.group_id = p_group_id
        and membership.user_id = auth.uid()
        and membership.status = 'active'
    ) then 'да'
    else 'нет'
  end
$$;
do $grant_return_type$
declare
  v_owner name;
  v_grantee oid;
begin
  select pg_get_userbyid(relation.relowner)
    into v_owner
  from pg_class as relation
  where relation.oid = 'public.memberships'::regclass;
  execute format(
    'alter function public.is_own_active_member(uuid) owner to %I',
    v_owner
  );
  revoke all privileges on function public.is_own_active_member(uuid) from public;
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
  grant execute on function public.is_own_active_member(uuid) to authenticated;
end
$grant_return_type$;
\set ON_ERROR_STOP off
\set ON_ERROR_ROLLBACK on
\ir ../migrations/20261202160000_membership_roster_reads.sql
\set roster_failed :ERROR
\set roster_message :LAST_ERROR_MESSAGE
\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
insert into roster_migration_result (scenario, failed, message)
values ('return_type', :'roster_failed' = 'true', :'roster_message');
do $guard_return_type$
declare
  v_failed boolean;
  v_message text;
begin
  select failed, message
    into v_failed, v_message
  from roster_migration_result
  where scenario = 'return_type';
  if v_failed is distinct from true then
    raise exception 'return_type: миграция выполнилась успешно';
  end if;
  if v_message is null
     or position('тип результата не boolean' in v_message) = 0 then
    raise exception using
      message = format('return_type: ожидалась проверка типа результата, получено: %s', v_message);
  end if;
  if (
    select proc.prorettype = 'text'::regtype and proc.proretset = false
    from pg_proc as proc
    where proc.oid = 'public.is_own_active_member(uuid)'::regprocedure
  ) is distinct from true then
    raise exception 'return_type: функция была заменена';
  end if;
  if exists (
    select 1
    from pg_policy
    where polrelid = 'public.memberships'::regclass
      and polname = 'memberships: allowed reads'
  ) then
    raise exception 'return_type: политика была создана заново';
  end if;
end
$guard_return_type$;
rollback to savepoint guard_return_type;

\set ON_ERROR_STOP on
savepoint guard_grant_option;
select pg_temp.snapshot_roster_policy('grant_option');
grant execute on function public.is_own_active_member(uuid)
  to authenticated with grant option;
\set ON_ERROR_STOP off
\set ON_ERROR_ROLLBACK on
\ir ../migrations/20261202160000_membership_roster_reads.sql
\set roster_failed :ERROR
\set roster_message :LAST_ERROR_MESSAGE
\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
insert into roster_migration_result (scenario, failed, message)
values ('grant_option', :'roster_failed' = 'true', :'roster_message');
do $guard_grant_option$
declare
  v_failed boolean;
  v_message text;
begin
  select failed, message
    into v_failed, v_message
  from roster_migration_result
  where scenario = 'grant_option';
  if v_failed is distinct from true then
    raise exception 'grant_option: миграция выполнилась успешно';
  end if;
  if v_message is null
     or position('выдан с GRANT OPTION' in v_message) = 0 then
    raise exception using
      message = format('grant_option: ожидалась проверка GRANT OPTION, получено: %s', v_message);
  end if;
  if not exists (
    select 1
    from pg_proc as proc
    cross join lateral aclexplode(proc.proacl) as acl
    where proc.oid = 'public.is_own_active_member(uuid)'::regprocedure
      and acl.privilege_type = 'EXECUTE'
      and pg_get_userbyid(acl.grantee) = 'authenticated'
      and acl.is_grantable
  ) then
    raise exception 'grant_option: право было снято';
  end if;
  perform pg_temp.assert_roster_policy_unchanged('grant_option');
end
$guard_grant_option$;
rollback to savepoint guard_grant_option;

-- STRICT — единственное отличие. CREATE OR REPLACE сохраняет владельца и права.
\set ON_ERROR_STOP on
savepoint guard_strict;
select pg_temp.snapshot_roster_policy('strict');
create or replace function public.is_own_active_member(p_group_id uuid)
returns boolean
language sql
stable
strict
security definer
set search_path = ''
as $fn$select exists (
  select 1
  from public.memberships as membership
  where membership.group_id = p_group_id
    and membership.user_id = auth.uid()
    and membership.status = 'active'
)$fn$;
\set ON_ERROR_STOP off
\set ON_ERROR_ROLLBACK on
\ir ../migrations/20261202160000_membership_roster_reads.sql
\set roster_failed :ERROR
\set roster_message :LAST_ERROR_MESSAGE
\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
insert into roster_migration_result (scenario, failed, message)
values ('strict', :'roster_failed' = 'true', :'roster_message');
do $guard_strict$
declare
  v_failed boolean;
  v_message text;
begin
  select failed, message
    into v_failed, v_message
  from roster_migration_result
  where scenario = 'strict';
  if v_failed is distinct from true then
    raise exception 'strict: миграция выполнилась успешно';
  end if;
  if v_message is null
     or position('функция объявлена STRICT' in v_message) = 0 then
    raise exception using
      message = format('strict: ожидалась проверка STRICT, получено: %s', v_message);
  end if;
  if (
    select proc.proisstrict
    from pg_proc as proc
    where proc.oid = 'public.is_own_active_member(uuid)'::regprocedure
  ) is distinct from true then
    raise exception 'strict: признак STRICT снят';
  end if;
  perform pg_temp.assert_roster_policy_unchanged('strict');
end
$guard_strict$;
rollback to savepoint guard_strict;


-- Значение по умолчанию — единственное отличие.
\set ON_ERROR_STOP on
savepoint guard_default;
select pg_temp.snapshot_roster_policy('default_argument');
create or replace function public.is_own_active_member(p_group_id uuid default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $fn$select exists (
  select 1
  from public.memberships as membership
  where membership.group_id = p_group_id
    and membership.user_id = auth.uid()
    and membership.status = 'active'
)$fn$;
\set ON_ERROR_STOP off
\set ON_ERROR_ROLLBACK on
\ir ../migrations/20261202160000_membership_roster_reads.sql
\set roster_failed :ERROR
\set roster_message :LAST_ERROR_MESSAGE
\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
insert into roster_migration_result (scenario, failed, message)
values ('default_argument', :'roster_failed' = 'true', :'roster_message');
do $guard_default$
declare
  v_failed boolean;
  v_message text;
begin
  select failed, message
    into v_failed, v_message
  from roster_migration_result
  where scenario = 'default_argument';
  if v_failed is distinct from true then
    raise exception 'default_argument: миграция выполнилась успешно';
  end if;
  if v_message is null
     or position('у аргумента есть значение по умолчанию' in v_message) = 0 then
    raise exception using
      message = format('default_argument: ожидалась проверка значения по умолчанию, получено: %s', v_message);
  end if;
  if (
    select proc.pronargdefaults
    from pg_proc as proc
    where proc.oid = 'public.is_own_active_member(uuid)'::regprocedure
  ) is distinct from 1 then
    raise exception 'default_argument: значение по умолчанию снято';
  end if;
  perform pg_temp.assert_roster_policy_unchanged('default_argument');
end
$guard_default$;
rollback to savepoint guard_default;

\set ON_ERROR_STOP on

\set ON_ERROR_STOP on
\ir ../migrations/20261202160000_membership_roster_reads.sql
\set roster_failed :ERROR
\set roster_message :LAST_ERROR_MESSAGE
insert into roster_migration_result (scenario, failed, message)
values ('compatible_rerun', :'roster_failed' = 'true', :'roster_message');
do $guard_compatible_rerun$
declare
  v_failed boolean;
  v_message text;
begin
  select failed, message
    into v_failed, v_message
  from roster_migration_result
  where scenario = 'compatible_rerun';
  if v_failed then
    raise exception using
      message = format('повторный запуск на совместимых объектах завершился ошибкой: %s', v_message);
  end if;
end
$guard_compatible_rerun$;

select pg_temp.assert_roster_behavior();

\set ON_ERROR_STOP on
rollback;
