-- Проверка public.purge_expired_group_locations.
-- Это не миграция. На удалённый проект не запускать.
--
-- Куда: одноразовая локальная база, где уже применены миграции проекта,
-- включая 20261201104000. Сама миграция этим файлом не применяется.
-- Весь скрипт — одна транзакция, в конце ROLLBACK.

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

do $test$
declare
  v_organizer uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
  v_expired uuid := gen_random_uuid();
  v_active uuid := gen_random_uuid();
  v_expired_ended timestamptz;
  v_active_ended timestamptz;
  v_count int;
begin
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
    user_id::text || '@purge-test.invalid',
    '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb,
    now(),
    now(),
    '', '', '', '',
    false
  from (values (v_organizer), (v_member)) as users(user_id);

  insert into public.groups (
    id, name, creator_id, starts_at, ends_at, ended_at
  )
  values
    (
      v_expired,
      'purge expired',
      v_organizer,
      now() - interval '2 days',
      now() - interval '1 hour',
      null
    ),
    (
      v_active,
      'purge active',
      v_organizer,
      now() - interval '1 day',
      now() + interval '1 day',
      null
    );

  insert into public.memberships (group_id, user_id, role, status, display_name)
  values
    (v_expired, v_member, 'participant', 'active', 'Участник'),
    (v_active, v_member, 'participant', 'active', 'Участник');

  insert into public.locations (group_id, user_id, latitude, longitude)
  values
    (v_expired, v_member, 55, 37),
    (v_active, v_member, 56, 38);

  perform public.purge_expired_group_locations();

  select count(*) into v_count
  from public.locations
  where group_id = v_expired;
  if v_count <> 0 then
    raise exception 'точка истёкшей группы осталась: %', v_count;
  end if;

  select count(*) into v_count
  from public.locations
  where group_id = v_active and user_id = v_member;
  if v_count <> 1 then
    raise exception 'точка активной группы не сохранилась: %', v_count;
  end if;

  insert into public.locations (group_id, user_id, latitude, longitude)
  values (v_expired, v_member, 55.1, 37.1);

  perform public.purge_expired_group_locations();

  select count(*) into v_count
  from public.locations
  where group_id = v_expired;
  if v_count <> 0 then
    raise exception 'запоздалая точка истёкшей группы осталась: %', v_count;
  end if;

  select count(*) into v_count
  from public.locations
  where group_id = v_active and user_id = v_member;
  if v_count <> 1 then
    raise exception 'повторная очистка затронула активную группу: %', v_count;
  end if;

  select ended_at into v_expired_ended
  from public.groups
  where id = v_expired;
  select ended_at into v_active_ended
  from public.groups
  where id = v_active;
  if v_expired_ended is not null or v_active_ended is not null then
    raise exception 'очистка изменила ended_at';
  end if;
end
$test$;

rollback;
