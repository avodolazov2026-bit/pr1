-- Изменение названия, начала и срока существующей группы.
-- Состав, приглашения, ended_at и координаты не меняются.
-- Прямого update на public.groups у ролей приложения по-прежнему нет.

create or replace function public.update_group_details(
  p_group_id uuid,
  p_name text,
  p_starts_at timestamptz,
  p_ends_at timestamptz
)
returns table (
  id uuid,
  name text,
  starts_at timestamptz,
  ends_at timestamptz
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
  v_status public.membership_status;
  v_role public.group_role;
  v_name text;
  v_moment timestamptz;
begin
  if v_user_id is null then
    raise exception 'Требуется авторизация';
  end if;

  select g.id, g.starts_at, g.ends_at, g.ended_at
    into v_group_id, v_starts_at, v_ends_at, v_ended_at
  from public.groups g
  where g.id = p_group_id
  for update;

  if v_group_id is null then
    raise exception 'Группа не найдена';
  end if;

  -- Тот же порядок, что у завершения: groups, затем все memberships по user_id.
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
    raise exception 'Изменить группу может только организатор';
  end if;

  v_moment := clock_timestamp();

  if v_ended_at is not null
     or (v_ends_at is not null and v_ends_at <= v_moment) then
    raise exception 'Завершённую группу нельзя изменить.';
  end if;

  v_name := btrim(coalesce(p_name, ''));
  if char_length(v_name) not between 1 and 120 then
    raise exception 'Название группы должно содержать от 1 до 120 символов';
  end if;

  if p_starts_at is null then
    raise exception 'Начало группы должно быть в будущем';
  end if;

  if v_starts_at <= v_moment then
    if p_starts_at is distinct from v_starts_at then
      raise exception 'Время начала активной группы нельзя изменить.';
    end if;
  elsif p_starts_at is distinct from v_starts_at and p_starts_at <= v_moment then
    raise exception 'Начало группы должно быть в будущем';
  end if;

  if v_ends_at is null then
    if p_ends_at is not null and p_ends_at <= v_moment then
      raise exception 'Нельзя выбрать дату и время в прошлом';
    end if;
  else
    if p_ends_at is null then
      raise exception 'Нельзя сделать срочную группу бессрочной.';
    end if;
    if p_ends_at > v_ends_at then
      raise exception
        'Нельзя продлить срок группы: это потребует нового согласия участников.';
    end if;
    if p_ends_at is distinct from v_ends_at and p_ends_at <= v_moment then
      raise exception 'Нельзя выбрать дату и время в прошлом';
    end if;
  end if;

  if p_ends_at is not null and p_ends_at <= p_starts_at then
    raise exception 'Окончание должно быть позже начала';
  end if;

  return query
  update public.groups as g
  set name = v_name,
      starts_at = p_starts_at,
      ends_at = p_ends_at
  where g.id = p_group_id
  returning g.id, g.name, g.starts_at, g.ends_at;
end;
$$;

revoke all privileges on function public.update_group_details(
  uuid, text, timestamptz, timestamptz
) from public, anon, authenticated;

grant execute on function public.update_group_details(
  uuid, text, timestamptz, timestamptz
) to authenticated;
