-- Выход, завершение и запись одной актуальной точки.
-- Прямой INSERT/UPDATE/DELETE public.locations для клиентских ролей закрыт.
-- Выпускать вместе с клиентом, который пишет через upsert_group_location.
--
-- groups_ended_after_start снят: отмена хранит фактический ended_at раньше starts_at.
-- Ограничение «оба поля пусты или оба заполнены» не добавляется.
-- ended_by_user_id ссылается на auth.users on delete set null: удаление пользователя
-- обнуляет автора и оставляет ended_at. Парная проверка отвергла бы это удаление.
-- Существующие строки этой миграцией не исправляются.
--
-- Порядок блокировок всех трёх функций: groups → memberships → locations.
-- Время ветки завершения берётся после этих блокировок.
-- Допуск записи точки проверяется после блокировки существующей строки locations
-- и непосредственно перед INSERT/UPDATE. COMMIT может завершиться уже после ends_at:
-- проверка не обещает, что фиксация транзакции успеет до границы окна.

alter table public.groups
  drop constraint groups_ended_after_start;

drop policy if exists "locations: member inserts own location"
  on public.locations;
drop policy if exists "locations: member updates own location"
  on public.locations;
drop policy if exists "locations: member deletes own location"
  on public.locations;

revoke all privileges on table public.locations from public, anon, authenticated;
grant select on table public.locations to authenticated;

create or replace function public.upsert_group_location(
  p_group_id uuid,
  p_latitude double precision,
  p_longitude double precision
)
returns void
language plpgsql
security definer
set search_path = public
as $$
#variable_conflict use_column
declare
  v_user_id uuid := auth.uid();
  v_group_id uuid;
  v_starts_at timestamptz;
  v_ends_at timestamptz;
  v_ended_at timestamptz;
  v_active_member boolean;
  v_moment timestamptz;
begin
  if v_user_id is null then
    raise exception 'Требуется авторизация';
  end if;
  -- В PostgreSQL NaN равен NaN, поэтому x <> x его не отклоняет.
  if p_latitude is null
     or p_longitude is null
     or p_latitude = 'NaN'::double precision
     or p_longitude = 'NaN'::double precision
     or p_latitude = 'Infinity'::double precision
     or p_latitude = '-Infinity'::double precision
     or p_longitude = 'Infinity'::double precision
     or p_longitude = '-Infinity'::double precision
     or p_latitude < -90
     or p_latitude > 90
     or p_longitude < -180
     or p_longitude > 180 then
    raise exception 'Координаты вне допустимого диапазона';
  end if;

  select g.id, g.starts_at, g.ends_at, g.ended_at
    into v_group_id, v_starts_at, v_ends_at, v_ended_at
  from public.groups g
  where g.id = p_group_id
  for update;

  if v_group_id is null then
    raise exception 'Группа не найдена';
  end if;

  select true
    into v_active_member
  from public.memberships m
  where m.group_id = p_group_id
    and m.user_id = v_user_id
    and m.status = 'active'
  for update;

  if v_active_member is not true then
    raise exception 'Участник не найден или неактивен';
  end if;

  -- Существующая точка блокируется до проверки окна.
  -- Пока эта блокировка ждётся, часы могут перейти ends_at.
  -- Новой строки ещё нет: другой вызов того же участника сначала ждёт
  -- memberships, уже заблокированные выше, и не вставляет точку раньше.
  perform 1
  from public.locations l
  where l.group_id = p_group_id
    and l.user_id = v_user_id
  for update;

  v_moment := clock_timestamp();

  if v_ended_at is not null
     or v_starts_at > v_moment
     or (v_ends_at is not null and v_ends_at <= v_moment) then
    raise exception 'Группа закрыта для записи координат';
  end if;

  insert into public.locations as l (group_id, user_id, latitude, longitude)
  values (p_group_id, v_user_id, p_latitude, p_longitude)
  on conflict (group_id, user_id) do update
    set latitude = excluded.latitude,
        longitude = excluded.longitude;
end;
$$;

create or replace function public.leave_group(p_group_id uuid)
returns table (
  outcome text,
  membership_status public.membership_status,
  left_at timestamptz,
  ended_at timestamptz,
  ended_by_user_id uuid
)
language plpgsql
security definer
set search_path = public
as $$
#variable_conflict use_column
declare
  v_user_id uuid := auth.uid();
  v_group_id uuid;
  v_ended_at timestamptz;
  v_ended_by uuid;
  v_status public.membership_status;
  v_role public.group_role;
  v_left_at timestamptz;
  v_moment timestamptz;
begin
  if v_user_id is null then
    raise exception 'Требуется авторизация';
  end if;

  select g.id, g.ended_at, g.ended_by_user_id
    into v_group_id, v_ended_at, v_ended_by
  from public.groups g
  where g.id = p_group_id
  for update;

  if v_group_id is null then
    raise exception 'Группа не найдена';
  end if;

  select m.status, m.role, m.left_at
    into v_status, v_role, v_left_at
  from public.memberships m
  where m.group_id = p_group_id
    and m.user_id = v_user_id
  for update;

  if v_role is null then
    raise exception 'Участник не найден';
  end if;
  if v_role = 'organizer' then
    raise exception 'Организатор выходит завершением группы';
  end if;
  if v_status = 'left' then
    delete from public.locations l
    where l.group_id = p_group_id
      and l.user_id = v_user_id;

    return query
    select
      'already_left'::text,
      v_status,
      v_left_at,
      v_ended_at,
      v_ended_by;
    return;
  end if;
  if v_status <> 'active' then
    raise exception 'Членство нельзя завершить';
  end if;

  v_moment := clock_timestamp();

  delete from public.locations l
  where l.group_id = p_group_id
    and l.user_id = v_user_id;

  update public.memberships m
  set status = 'left',
      left_at = v_moment
  where m.group_id = p_group_id
    and m.user_id = v_user_id
  returning m.status, m.left_at
  into v_status, v_left_at;

  return query
  select
    'left'::text,
    v_status,
    v_left_at,
    v_ended_at,
    v_ended_by;
end;
$$;

create or replace function public.end_group(p_group_id uuid)
returns table (
  outcome text,
  membership_status public.membership_status,
  left_at timestamptz,
  ended_at timestamptz,
  ended_by_user_id uuid
)
language plpgsql
security definer
set search_path = public
as $$
#variable_conflict use_column
declare
  v_user_id uuid := auth.uid();
  v_group_id uuid;
  v_starts_at timestamptz;
  v_ends_at timestamptz;
  v_ended_at timestamptz;
  v_ended_by uuid;
  v_status public.membership_status;
  v_role public.group_role;
  v_moment timestamptz;
  v_outcome text;
begin
  if v_user_id is null then
    raise exception 'Требуется авторизация';
  end if;

  select g.id, g.starts_at, g.ends_at, g.ended_at, g.ended_by_user_id
    into v_group_id, v_starts_at, v_ends_at, v_ended_at, v_ended_by
  from public.groups g
  where g.id = p_group_id
  for update;

  if v_group_id is null then
    raise exception 'Группа не найдена';
  end if;

  -- Все членства блокируются одним оператором по user_id.
  -- Отдельная блокировка строки организатора раньше этого порядка
  -- расходилась бы с блокировками остальных строк.
  perform 1
  from public.memberships m
  where m.group_id = p_group_id
  order by m.user_id
  for update;

  select m.status, m.role
    into v_status, v_role
  from public.memberships m
  where m.group_id = p_group_id
    and m.user_id = v_user_id;

  if v_role is distinct from 'organizer' or v_status is distinct from 'active' then
    raise exception 'Завершить группу может только организатор';
  end if;

  v_moment := clock_timestamp();

  if v_ended_at is not null then
    v_outcome := case
      when v_ended_at < v_starts_at then 'already_cancelled'
      else 'already_ended'
    end;
  elsif v_ends_at is not null and v_ends_at <= v_moment then
    v_outcome := 'expired';
  elsif v_moment < v_starts_at then
    update public.groups g
    set ended_at = v_moment,
        ended_by_user_id = v_user_id
    where g.id = p_group_id
    returning g.ended_at, g.ended_by_user_id
    into v_ended_at, v_ended_by;
    v_outcome := 'cancelled';
  else
    update public.groups g
    set ended_at = v_moment,
        ended_by_user_id = v_user_id
    where g.id = p_group_id
    returning g.ended_at, g.ended_by_user_id
    into v_ended_at, v_ended_by;
    v_outcome := 'ended';
  end if;

  delete from public.locations l
  where l.group_id = p_group_id;

  return query
  select
    v_outcome,
    v_status,
    null::timestamptz,
    v_ended_at,
    v_ended_by;
end;
$$;

revoke all privileges on function public.upsert_group_location(uuid, double precision, double precision)
  from public, anon, authenticated;
revoke all privileges on function public.leave_group(uuid)
  from public, anon, authenticated;
revoke all privileges on function public.end_group(uuid)
  from public, anon, authenticated;

grant execute on function public.upsert_group_location(uuid, double precision, double precision)
  to authenticated;
grant execute on function public.leave_group(uuid) to authenticated;
grant execute on function public.end_group(uuid) to authenticated;
