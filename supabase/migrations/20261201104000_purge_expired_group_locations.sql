-- Удаляет сохранённые точки групп, у которых ends_at уже прошёл.
-- ended_at, членства и досрочное завершение не меняются.
-- Повторный вызов безопасен: новая точка, записанная после прошлого запуска,
-- удаляется следующим, потому что отбор идёт по текущему сроку группы, а не по метке запуска.
--
-- pg_cron здесь не настраивается. В проекте нет config.toml и нет включения
-- расширения; CREATE EXTENSION pg_cron без shared_preload_libraries ломает миграцию.
--
-- REVOKE ниже снимает execute только у public, anon и authenticated.
-- Он не отзывает доступ владельца функции, суперпользователя и других
-- привилегированных ролей, которым право выдано отдельно.

create or replace function public.purge_expired_group_locations()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_moment pg_catalog.timestamptz := pg_catalog.clock_timestamp();
  v_group_id pg_catalog.uuid;
  v_ends_at pg_catalog.timestamptz;
begin
  -- Один момент на весь вызов. Блокируются только группы, которые на этот
  -- момент уже истекли и у которых есть точка. Порядок как у записи точки:
  -- groups, затем memberships, затем locations.
  for v_group_id in
    select g.id
    from public.groups g
    where g.ends_at is not null
      and g.ends_at <= v_moment
      and exists (
        select 1
        from public.locations l
        where l.group_id = g.id
      )
    order by g.id
    for update of g
  loop
    perform 1
    from public.memberships m
    where m.group_id = v_group_id
    order by m.user_id
    for update;

    select g.ends_at
      into v_ends_at
    from public.groups g
    where g.id = v_group_id;

    if v_ends_at is not null and v_ends_at <= v_moment then
      delete from public.locations l
      where l.group_id = v_group_id;
    end if;
  end loop;
end;
$$;

revoke all privileges on function public.purge_expired_group_locations()
  from public, anon, authenticated;
