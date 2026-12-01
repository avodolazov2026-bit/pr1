-- Исполняемые проверки public.upsert_group_location, leave_group и end_group.
-- Это не миграция. На удалённый проект не запускать.
--
-- Куда: одноразовая локальная база, где уже есть роли anon/authenticated,
-- схема auth и миграции проекта, включая 20261126141700.
-- Сама миграция этим файлом не применяется.
--
-- Изоляция и очистка: весь скрипт — одна транзакция, в конце ROLLBACK.
-- Пользователи, группы, членства и точки создаются здесь и не фиксируются.
-- Идентификаторы новые, от данных проекта не зависят.
-- Временные функции pg_temp исчезают вместе с откатом транзакции.
--
-- Роль и JWT проверяются самим скриптом:
--   SET LOCAL ROLE на верхнем уровне, затем auth.uid() и current_user;
--   внутри DO — set_config для JWT и SET LOCAL ROLE, затем повторная проверка.
-- Запуск: powershell -File scripts/run-group-location-rpc.ps1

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

create function pg_temp.switch_jwt(p_uid uuid, p_anonymous boolean, p_role text)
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

create function pg_temp.assert_identity(p_role text, p_uid uuid)
returns void
language plpgsql
as $$
begin
  if current_user is distinct from p_role then
    raise exception 'роль % не действует, current_user=%', p_role, current_user;
  end if;
  if exists (
    select 1
    from pg_roles
    where rolname = current_user
      and (rolsuper or rolbypassrls)
  ) then
    raise exception 'роль % сохраняет superuser или bypassrls', current_user;
  end if;
  if p_uid is not null and auth.uid() is distinct from p_uid then
    raise exception 'auth.uid()=% не равен JWT sub=%', auth.uid(), p_uid;
  end if;
end;
$$;

-- Верхний уровень: SET LOCAL ROLE и JWT вне функции и вне DO.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-000000000000","role":"authenticated","is_anonymous":false}',
  true
);
select set_config(
  'request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000000',
  true
);
select set_config('request.jwt.claim.role', 'authenticated', true);
set local role authenticated;

do $probe_role$
begin
  perform pg_temp.assert_identity(
    'authenticated',
    '00000000-0000-0000-0000-000000000000'::uuid
  );
end;
$probe_role$;

reset role;
set local role anon;

do $probe_anon$
begin
  if current_user is distinct from 'anon' then
    raise exception 'роль anon не установилась: %', current_user;
  end if;
  if exists (
    select 1
    from pg_roles
    where rolname = current_user
      and (rolsuper or rolbypassrls)
  ) then
    raise exception 'роль anon сохраняет superuser или bypassrls';
  end if;
end;
$probe_anon$;

reset role;

do $probe_reset$
begin
  if current_user is distinct from session_user then
    raise exception
      'RESET ROLE не вернул сессионного пользователя: current=%, session=%',
      current_user,
      session_user;
  end if;
end;
$probe_reset$;

do $test$
declare
  v_organizer uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
  v_anonymous uuid := gen_random_uuid();
  v_stranger uuid := gen_random_uuid();
  v_author uuid := gen_random_uuid();
  v_active uuid := gen_random_uuid();
  v_leave uuid := gen_random_uuid();
  v_planned uuid := gen_random_uuid();
  v_expired uuid := gen_random_uuid();
  v_author_group uuid := gen_random_uuid();
  v_outcome text;
  v_status public.membership_status;
  v_left_at timestamptz;
  v_left_at_repeat timestamptz;
  v_ended_at timestamptz;
  v_ended_at_repeat timestamptz;
  v_ended_at_after timestamptz;
  v_ended_by uuid;
  v_author_group_found uuid;
  v_old_updated timestamptz;
  v_count int;
  v_sqlstate text;
  v_login text := session_user;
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
    user_id::text || '@rpc-test.invalid',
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
      (v_member, false),
      (v_anonymous, true),
      (v_stranger, false),
      (v_author, false)
  ) as users(user_id, anonymous);

  insert into public.groups (
    id, name, creator_id, starts_at, ends_at
  )
  values
    (v_active, 'rpc active', v_organizer, now() - interval '1 day', now() + interval '1 day'),
    (v_leave, 'rpc leave', v_organizer, now() - interval '1 day', now() + interval '1 day'),
    (v_planned, 'rpc planned', v_organizer, now() + interval '2 days', now() + interval '3 days'),
    (v_expired, 'rpc expired', v_organizer, now() - interval '2 days', now() - interval '1 hour'),
    (v_author_group, 'rpc author', v_organizer, now() - interval '1 day', now() + interval '1 day');

  insert into public.memberships (group_id, user_id, role, status, display_name)
  select group_id, v_organizer, 'organizer', 'active', 'Организатор'
  from (values (v_active), (v_leave), (v_planned), (v_expired)) as groups(group_id);

  insert into public.memberships (group_id, user_id, role, status, display_name)
  values
    (v_active, v_member, 'participant', 'active', 'Участник'),
    (v_leave, v_member, 'participant', 'active', 'Участник'),
    (v_planned, v_member, 'participant', 'active', 'Участник'),
    (v_expired, v_member, 'participant', 'active', 'Участник'),
    (v_active, v_anonymous, 'participant', 'active', 'Аноним'),
    (v_author_group, v_author, 'organizer', 'active', 'Автор завершения');

  -- Старая метка задаётся только INSERT: BEFORE UPDATE-триггер на этот оператор
  -- не срабатывает. Обычный UPDATE владельца вызвал бы set_locations_updated_at
  -- и заменил бы метку на now(). Триггеры таблиц не отключаются.
  insert into public.locations (group_id, user_id, latitude, longitude, updated_at)
  values (v_active, v_member, 1, 2, timestamptz '2000-01-01');
  select updated_at
    into v_old_updated
  from public.locations
  where group_id = v_active and user_id = v_member;
  if v_old_updated is distinct from timestamptz '2000-01-01' then
    raise exception 'старая метка не сохранилась при INSERT: %', v_old_updated;
  end if;

  -- Роль anon и анонимный пользователь Supabase — разные случаи.
  -- anon не входит в grant execute.
  perform pg_temp.switch_jwt(null, true, 'anon');
  execute 'set local role anon';
  perform pg_temp.assert_identity('anon', null);
  foreach v_sqlstate in array array['upsert', 'leave', 'end'] loop
    begin
      if v_sqlstate = 'upsert' then
        perform public.upsert_group_location(v_active, 55, 37);
      elsif v_sqlstate = 'leave' then
        perform public.leave_group(v_active);
      else
        perform public.end_group(v_active);
      end if;
      raise exception 'anon смог вызвать %', v_sqlstate;
    exception
      when insufficient_privilege then
        if sqlstate is distinct from '42501' then
          raise exception 'anon: ожидался SQLSTATE 42501, получен %', sqlstate;
        end if;
    end;
  end loop;

  perform pg_temp.switch_jwt(v_member, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_identity('authenticated', v_member);

  foreach v_sqlstate in array array['nan', '+inf', '-inf', 'lat', 'lon'] loop
    begin
      perform public.upsert_group_location(
        v_active,
        case v_sqlstate
          when 'nan' then 'NaN'::double precision
          when '+inf' then 'Infinity'::double precision
          when '-inf' then '-Infinity'::double precision
          when 'lat' then 91::double precision
          else 55::double precision
        end,
        case v_sqlstate
          when 'lon' then 181::double precision
          when 'nan' then 'NaN'::double precision
          else 37::double precision
        end
      );
      raise exception 'координата % была принята', v_sqlstate;
    exception
      when raise_exception then
        if sqlerrm not like '%диапазона%' then
          raise;
        end if;
    end;
  end loop;

  begin
    insert into public.locations (group_id, user_id, latitude, longitude)
    values (v_active, v_member, 55, 37);
    raise exception 'authenticated смог записать locations напрямую';
  exception
    when insufficient_privilege then
      if sqlstate is distinct from '42501' then
        raise exception 'INSERT locations: ожидался SQLSTATE 42501, получен %', sqlstate;
      end if;
  end;

  begin
    update public.locations
    set latitude = 0
    where group_id = v_active and user_id = v_member;
    raise exception 'authenticated смог обновить locations напрямую';
  exception
    when insufficient_privilege then
      if sqlstate is distinct from '42501' then
        raise exception 'UPDATE locations: ожидался SQLSTATE 42501, получен %', sqlstate;
      end if;
  end;

  begin
    delete from public.locations
    where group_id = v_active and user_id = v_member;
    raise exception 'authenticated смог удалить locations напрямую';
  exception
    when insufficient_privilege then
      if sqlstate is distinct from '42501' then
        raise exception 'DELETE locations: ожидался SQLSTATE 42501, получен %', sqlstate;
      end if;
  end;

  -- Строка уже есть, поэтому этот единственный RPC идёт через ON CONFLICT UPDATE.
  -- Метка сравнивается с сохранённым значением до вызова, а не с now() другого оператора:
  -- now() внутри транзакции не меняется.
  perform public.upsert_group_location(v_active, 55.76, 37.63);

  execute 'reset role';
  select count(*) into v_count
  from public.locations
  where group_id = v_active and user_id = v_member;
  if v_count <> 1 then
    raise exception 'повторная запись не сохранила одну точку: %', v_count;
  end if;
  if (select latitude from public.locations where group_id = v_active and user_id = v_member) <> 55.76
     or (select longitude from public.locations where group_id = v_active and user_id = v_member) <> 37.63 then
    raise exception 'повторная запись не обновила координаты';
  end if;
  if (select updated_at from public.locations where group_id = v_active and user_id = v_member)
     is not distinct from v_old_updated then
    raise exception 'повторная запись не обновила locations.updated_at';
  end if;
  execute 'set local role authenticated';

  begin
    perform public.upsert_group_location(v_planned, 55, 37);
    raise exception 'запланированная группа приняла точку';
  exception
    when others then
      if sqlerrm like '%приняла точку%' then
        raise;
      end if;
      if sqlstate is distinct from 'P0001' or sqlerrm not ilike '%закрыт%' then
        raise exception 'Неверный SQLSTATE: % (ожидался P0001). Текст: %', sqlstate, sqlerrm;
      end if;
  end;

  begin
    perform public.upsert_group_location(v_expired, 55, 37);
    raise exception 'истёкшая группа приняла точку';
  exception
    when others then
      if sqlerrm like '%приняла точку%' then
        raise;
      end if;
      if sqlstate is distinct from 'P0001' or sqlerrm not ilike '%закрыт%' then
        raise exception 'Неверный SQLSTATE: % (ожидался P0001). Текст: %', sqlstate, sqlerrm;
      end if;
  end;

  perform pg_temp.switch_jwt(v_stranger, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_identity('authenticated', v_stranger);
  begin
    perform public.leave_group(v_active);
    raise exception 'посторонний смог выйти';
  exception
    when raise_exception then
      if sqlerrm not like '%не найден%' then
        raise;
      end if;
  end;
  begin
    perform public.end_group(v_active);
    raise exception 'посторонний смог завершить группу';
  exception
    when raise_exception then
      if sqlerrm not like '%организатор%' then
        raise;
      end if;
  end;

  perform pg_temp.switch_jwt(v_organizer, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_identity('authenticated', v_organizer);
  begin
    perform public.leave_group(v_active);
    raise exception 'организатор смог выйти';
  exception
    when raise_exception then
      if sqlerrm not like '%Организатор%' then
        raise;
      end if;
  end;

  -- Анонимный пользователь Supabase имеет auth.uid() и JWT is_anonymous.
  -- Это не роль anon, проверенная выше.
  perform pg_temp.switch_jwt(v_anonymous, true, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_identity('authenticated', v_anonymous);
  select outcome, membership_status, left_at
    into v_outcome, v_status, v_left_at
  from public.leave_group(v_active);
  if v_outcome is distinct from 'left' or v_status is distinct from 'left' or v_left_at is null then
    raise exception 'анонимный участник не вышел: %', v_outcome;
  end if;
  select outcome, left_at
    into v_outcome, v_left_at_repeat
  from public.leave_group(v_active);
  if v_outcome is distinct from 'already_left' or v_left_at_repeat is distinct from v_left_at then
    raise exception 'повтор выхода анонима изменил left_at';
  end if;

  perform pg_temp.switch_jwt(v_member, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_identity('authenticated', v_member);
  -- Первая запись: строки locations для этой группы ещё нет, срабатывает INSERT.
  perform public.upsert_group_location(v_leave, 10, 20);
  execute 'reset role';
  select count(*) into v_count
  from public.locations
  where group_id = v_leave and user_id = v_member;
  if v_count <> 1 then
    raise exception 'первая запись не создала одну точку: %', v_count;
  end if;
  if (select latitude from public.locations where group_id = v_leave and user_id = v_member) <> 10
     or (select longitude from public.locations where group_id = v_leave and user_id = v_member) <> 20 then
    raise exception 'первая запись не сохранила координаты';
  end if;
  execute 'set local role authenticated';
  select outcome, membership_status, left_at
    into v_outcome, v_status, v_left_at
  from public.leave_group(v_leave);
  if v_outcome is distinct from 'left' then
    raise exception 'выход активного участника: %', v_outcome;
  end if;
  select outcome, left_at
    into v_outcome, v_left_at_repeat
  from public.leave_group(v_leave);
  if v_outcome is distinct from 'already_left' or v_left_at_repeat is distinct from v_left_at then
    raise exception 'повтор leave_group изменил left_at';
  end if;
  begin
    perform public.upsert_group_location(v_leave, 11, 21);
    raise exception 'вышедший участник записал точку';
  exception
    when others then
      if sqlerrm like '%записал точку%' then
        raise;
      end if;
      if sqlstate is distinct from 'P0001' or sqlerrm not ilike '%неактив%' then
        raise exception 'Неверный SQLSTATE: % (ожидался P0001). Текст: %', sqlstate, sqlerrm;
      end if;
  end;

  perform pg_temp.switch_jwt(v_organizer, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_identity('authenticated', v_organizer);

  select outcome, ended_at, ended_by_user_id
    into v_outcome, v_ended_at, v_ended_by
  from public.end_group(v_planned);
  if v_outcome is distinct from 'cancelled'
     or v_ended_at is null
     or v_ended_at >= (select starts_at from public.groups where id = v_planned)
     or v_ended_by is distinct from v_organizer then
    raise exception 'отмена не сохранила ранний ended_at: %', v_outcome;
  end if;
  select outcome, ended_at
    into v_outcome, v_ended_at_repeat
  from public.end_group(v_planned);
  if v_outcome is distinct from 'already_cancelled'
     or v_ended_at_repeat is distinct from v_ended_at then
    raise exception 'повтор отмены изменил ended_at';
  end if;

  perform public.upsert_group_location(v_active, 56, 38);
  select outcome, ended_at, ended_by_user_id
    into v_outcome, v_ended_at, v_ended_by
  from public.end_group(v_active);
  if v_outcome is distinct from 'ended'
     or v_ended_by is distinct from v_organizer then
    raise exception 'завершение активной группы: %', v_outcome;
  end if;
  select outcome, ended_at
    into v_outcome, v_ended_at_repeat
  from public.end_group(v_active);
  if v_outcome is distinct from 'already_ended'
     or v_ended_at_repeat is distinct from v_ended_at then
    raise exception 'повтор завершения изменил ended_at';
  end if;

  select outcome, ended_at, ended_by_user_id
    into v_outcome, v_ended_at, v_ended_by
  from public.end_group(v_expired);
  if v_outcome is distinct from 'expired'
     or v_ended_at is not null
     or v_ended_by is not null then
    raise exception 'истечение записало ended_at: %', v_outcome;
  end if;

  -- Автор завершения не создатель группы: creator_id остаётся у организатора
  -- других групп и ссылается на auth.users on delete restrict.
  -- ended_by_user_id ссылается on delete set null.
  perform pg_temp.switch_jwt(v_author, false, 'authenticated');
  execute 'set local role authenticated';
  perform pg_temp.assert_identity('authenticated', v_author);
  select outcome, ended_at, ended_by_user_id
    into v_outcome, v_ended_at, v_ended_by
  from public.end_group(v_author_group);
  if v_outcome is distinct from 'ended'
     or v_ended_at is null
     or v_ended_by is distinct from v_author then
    raise exception 'завершение для проверки автора: %', v_outcome;
  end if;
  if (select creator_id from public.groups where id = v_author_group) is distinct from v_organizer then
    raise exception 'автор завершения совпал с создателем';
  end if;

  execute 'reset role';
  delete from auth.users where id = v_author;
  select id, ended_at, ended_by_user_id
    into v_author_group_found, v_ended_at_after, v_ended_by
  from public.groups
  where id = v_author_group;
  if v_author_group_found is null
     or v_ended_by is not null
     or v_ended_at_after is distinct from v_ended_at then
    raise exception 'удаление автора не сохранило исходный ended_at';
  end if;

  if current_user is distinct from v_login then
    raise exception 'reset role не вернул % , сейчас %', v_login, current_user;
  end if;
  select count(*) into v_count from public.locations
  where group_id in (v_active, v_leave, v_planned, v_expired);
  if v_count <> 0 then
    raise exception 'после операций остались точки: %', v_count;
  end if;
end;
$test$;

rollback;
