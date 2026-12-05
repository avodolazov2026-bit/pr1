-- Проверка public.set_membership_identity.
-- Это не миграция. На удалённый проект не запускать.
--
-- Куда: одноразовая локальная база, где уже применена миграция
-- 20261203150000_membership_identity.sql. В конце ROLLBACK.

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

create function pg_temp.switch_jwt(p_uid uuid, p_role text)
returns void
language plpgsql
as $$
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object(
      'sub', p_uid,
      'role', p_role,
      'is_anonymous', false
    )::text,
    true
  );
  perform set_config('request.jwt.claim.sub', coalesce(p_uid::text, ''), true);
  perform set_config('request.jwt.claim.role', p_role, true);
end;
$$;

do $test$
declare
  v_owner uuid := gen_random_uuid();
  v_peer uuid := gen_random_uuid();
  v_group uuid := gen_random_uuid();
  v_login name := current_user;
  v_name text;
  v_avatar text;
begin
  if has_function_privilege(
    'anon',
    'public.set_membership_identity(uuid, text, text)',
    'EXECUTE'
  ) then
    raise exception 'anon не должен иметь EXECUTE у set_membership_identity';
  end if;

  insert into auth.users (
    instance_id, id, aud, role, email, raw_app_meta_data, raw_user_meta_data,
    created_at, updated_at,
    confirmation_token, email_change, email_change_token_new, recovery_token,
    is_anonymous
  )
  select
    '00000000-0000-0000-0000-000000000000',
    user_id,
    'authenticated',
    'authenticated',
    user_id::text || '@membership-identity.invalid',
    '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb,
    now(),
    now(),
    '', '', '', '',
    false
  from (values (v_owner), (v_peer)) as users(user_id);

  insert into public.groups (
    id, name, creator_id, created_at, starts_at, ends_at
  )
  values (
    v_group,
    'Идентичность',
    v_owner,
    clock_timestamp(),
    clock_timestamp() - interval '1 hour',
    clock_timestamp() + interval '1 day'
  );

  insert into public.memberships (
    group_id, user_id, role, status, display_name, avatar_id
  )
  values
    (v_group, v_owner, 'organizer', 'active', 'Организатор', 'teal_person'),
    (v_group, v_peer, 'participant', 'active', 'Участник', 'amber_star');

  perform pg_temp.switch_jwt(v_peer, 'authenticated');
  execute 'set local role authenticated';

  begin
    perform public.set_membership_identity(v_group, '   ', 'teal_person');
    raise exception 'пустое имя принято';
  exception
    when others then
      if position('от 1 до 40' in sqlerrm) = 0 then
        raise exception using
          message = format('ожидался отказ по имени, получено: %s', sqlerrm);
      end if;
  end;

  begin
    perform public.set_membership_identity(
      gen_random_uuid(),
      'Новое имя',
      'blue_face'
    );
    raise exception 'обновление без членства прошло';
  exception
    when others then
      if position('Активное членство' in sqlerrm) = 0 then
        raise exception using
          message = format('ожидалось отсутствие членства, получено: %s', sqlerrm);
      end if;
  end;

  perform public.set_membership_identity(v_group, '  В походе  ', 'blue_face');

  select display_name, avatar_id
    into v_name, v_avatar
  from public.memberships
  where group_id = v_group
    and user_id = v_peer;
  if v_name is distinct from 'В походе' or v_avatar is distinct from 'blue_face' then
    raise exception 'своя строка не обновилась: % / %', v_name, v_avatar;
  end if;

  select display_name, avatar_id
    into v_name, v_avatar
  from public.memberships
  where group_id = v_group
    and user_id = v_owner;
  if v_name is distinct from 'Организатор' or v_avatar is distinct from 'teal_person' then
    raise exception 'чужая строка изменилась: % / %', v_name, v_avatar;
  end if;

  execute 'reset role';
  perform pg_temp.switch_jwt(null, 'anon');
  execute 'set local role anon';
  if current_user is distinct from 'anon' then
    raise exception 'перед вызовом роль не anon: %', current_user;
  end if;
  begin
    perform public.set_membership_identity(v_group, 'Аноним', 'teal_person');
    raise exception 'anon выполнил set_membership_identity';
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

\set ON_ERROR_STOP on
rollback;
