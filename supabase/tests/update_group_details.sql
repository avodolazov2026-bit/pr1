-- Проверка public.update_group_details.
-- Это не миграция. На удалённый проект не запускать.
--
-- Куда: одноразовая локальная база, где уже применены миграции проекта,
-- включая 20261201140000. Сама миграция этим файлом не применяется.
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
  v_organizer uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
  v_stranger uuid := gen_random_uuid();
  v_active uuid := gen_random_uuid();
  v_upcoming uuid := gen_random_uuid();
  v_open uuid := gen_random_uuid();
  v_expired uuid := gen_random_uuid();
  v_ended uuid := gen_random_uuid();
  v_name text;
  v_starts timestamptz;
  v_ends timestamptz;
  v_ended_at timestamptz;
  v_status public.membership_status;
  v_count int;
  v_active_end timestamptz := now() + interval '2 days';
  v_upcoming_start timestamptz := now() + interval '2 days';
  v_upcoming_end timestamptz := now() + interval '3 days';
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
    user_id::text || '@update-group.invalid',
    '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb,
    now(),
    now(),
    '', '', '', '',
    false
  from (values (v_organizer), (v_member), (v_stranger)) as users(user_id);

  insert into public.groups (
    id, name, creator_id, starts_at, ends_at, ended_at, ended_by_user_id
  )
  values
    (
      v_active, 'active', v_organizer,
      now() - interval '1 day', v_active_end, null, null
    ),
    (
      v_upcoming, 'upcoming', v_organizer,
      v_upcoming_start, v_upcoming_end, null, null
    ),
    (
      v_open, 'open', v_organizer,
      now() - interval '1 hour', null, null, null
    ),
    (
      v_expired, 'expired', v_organizer,
      now() - interval '2 days', now() - interval '1 hour', null, null
    ),
    (
      v_ended, 'ended', v_organizer,
      now() - interval '1 day', now() + interval '1 day', now(), v_organizer
    );

  insert into public.memberships (group_id, user_id, role, status, display_name)
  select group_id, v_organizer, 'organizer', 'active', 'Организатор'
  from (values (v_active), (v_upcoming), (v_open), (v_expired), (v_ended)) as groups(group_id);

  insert into public.memberships (group_id, user_id, role, status, display_name)
  values (v_active, v_member, 'participant', 'active', 'Участник');

  insert into public.locations (group_id, user_id, latitude, longitude)
  values (v_active, v_member, 55, 37);

  perform pg_temp.switch_jwt(v_member, 'authenticated');
  execute 'set local role authenticated';
  begin
    perform public.update_group_details(
      v_active, 'чужое', now() - interval '1 day', v_active_end
    );
    raise exception 'участник изменил группу';
  exception
    when others then
      if sqlerrm like '%изменил группу%' then
        raise;
      end if;
      if sqlerrm not like '%только организатор%' then
        raise exception 'участник: %', sqlerrm;
      end if;
  end;

  perform pg_temp.switch_jwt(v_stranger, 'authenticated');
  begin
    perform public.update_group_details(
      v_active, 'чужое', now() - interval '1 day', v_active_end
    );
    raise exception 'посторонний изменил группу';
  exception
    when others then
      if sqlerrm like '%изменил группу%' then
        raise;
      end if;
      if sqlerrm not like '%только организатор%' then
        raise exception 'посторонний: %', sqlerrm;
      end if;
  end;

  begin
    update public.groups set name = 'напрямую' where id = v_active;
    raise exception 'authenticated обновил groups напрямую';
  exception
    when insufficient_privilege then
      null;
  end;

  perform pg_temp.switch_jwt(v_organizer, 'authenticated');

  select id, name, starts_at, ends_at
    into v_active, v_name, v_starts, v_ends
  from public.update_group_details(
    v_active,
    '  Новое имя  ',
    now() - interval '1 day',
    v_active_end - interval '2 hours'
  );
  if v_name is distinct from 'Новое имя'
     or v_ends is distinct from v_active_end - interval '2 hours' then
    raise exception 'организатор не сохранил имя и более ранний срок: % %', v_name, v_ends;
  end if;

  select ended_at into v_ended_at from public.groups where id = v_active;
  select status into v_status
  from public.memberships
  where group_id = v_active and user_id = v_member;
  select count(*) into v_count
  from public.locations
  where group_id = v_active and user_id = v_member;
  if v_ended_at is not null or v_status is distinct from 'active' or v_count <> 1 then
    raise exception 'сохранение срока изменило завершение, членство или точку';
  end if;

  begin
    perform public.update_group_details(
      v_active, 'Новое имя', v_starts, v_active_end + interval '1 day'
    );
    raise exception 'срок продлён';
  exception
    when others then
      if sqlerrm like '%срок продлён%' then
        raise;
      end if;
      if sqlerrm not like '%Нельзя продлить срок%' then
        raise exception 'продление: %', sqlerrm;
      end if;
  end;

  begin
    perform public.update_group_details(v_active, 'Новое имя', v_starts, null);
    raise exception 'группа стала бессрочной';
  exception
    when others then
      if sqlerrm like '%стала бессрочной%' then
        raise;
      end if;
      if sqlerrm not like '%бессрочной%' then
        raise exception 'снятие срока: %', sqlerrm;
      end if;
  end;

  begin
    perform public.update_group_details(
      v_active, 'Новое имя', now() + interval '1 day', v_ends
    );
    raise exception 'начало активной группы изменено';
  exception
    when others then
      if sqlerrm like '%изменено%' then
        raise;
      end if;
      if sqlerrm not like '%активной группы%' then
        raise exception 'начало: %', sqlerrm;
      end if;
  end;

  select id, starts_at, ends_at
    into v_upcoming, v_starts, v_ends
  from public.update_group_details(
    v_upcoming,
    'upcoming',
    v_upcoming_start + interval '1 hour',
    v_upcoming_end
  );
  if v_starts is distinct from v_upcoming_start + interval '1 hour'
     or v_ends is distinct from v_upcoming_end then
    raise exception 'до начала нельзя перенести старт без продления срока';
  end if;

  select ends_at into v_ends
  from public.update_group_details(
    v_open, 'open', now() - interval '1 hour', now() + interval '4 hours'
  );
  if v_ends is distinct from now() + interval '4 hours' then
    raise exception 'бессрочной группе не назначили срок';
  end if;

  begin
    perform public.update_group_details(
      v_expired, 'expired', now() - interval '2 days', now() - interval '1 hour'
    );
    raise exception 'истёкшая группа изменена';
  exception
    when others then
      if sqlerrm like '%изменена%' then
        raise;
      end if;
      if sqlerrm not like '%нельзя изменить%' then
        raise exception 'истечение: %', sqlerrm;
      end if;
  end;

  begin
    perform public.update_group_details(
      v_ended, 'ended', now() - interval '1 day', now() + interval '1 day'
    );
    raise exception 'завершённая группа изменена';
  exception
    when others then
      if sqlerrm like '%изменена%' then
        raise;
      end if;
      if sqlerrm not like '%нельзя изменить%' then
        raise exception 'ручное завершение: %', sqlerrm;
      end if;
  end;

  if (select name from public.groups where id = v_expired) is distinct from 'expired'
     or (select name from public.groups where id = v_ended) is distinct from 'ended' then
    raise exception 'отклонённое сохранение изменило название';
  end if;
end
$test$;

rollback;
