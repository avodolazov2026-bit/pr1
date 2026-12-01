-- Запуск public.purge_expired_group_locations раз в минуту.
-- Идёт после 20261201104000: функция к этому моменту уже должна существовать.
--
-- Только база postgres и роль postgres. Задание pg_cron выполняется от current_user,
-- поэтому другая роль здесь не проходит проверку и не получает право на очистку.
-- Права ролей приложения эта миграция не выдаёт и не расширяет.
--
-- После create extension ожидаются объекты и права, которые платформа даёт вместе
-- с pg_cron, а не этой миграцией: схема cron, cron.job.jobname,
-- cron.schedule(text, text, text), cron.unschedule(bigint), usage на схему cron,
-- execute этих двух функций и select из cron.job. Вызов очистки должен уже быть
-- у postgres как у владельца функции. Если чего-то нет, миграция останавливается.
--
-- Повторное применение снимает только задания с тем же именем у текущей роли.
-- Задания других ролей не удаляются.

do $role$
begin
  if current_database() is distinct from 'postgres' then
    raise exception
      'Расписание очистки применяется только в базе postgres, сейчас %',
      current_database();
  end if;
  if current_user is distinct from 'postgres' then
    raise exception
      'Расписание очистки применяется только от роли postgres, сейчас %',
      current_user;
  end if;
  if to_regprocedure('public.purge_expired_group_locations()') is null then
    raise exception
      'Нет public.purge_expired_group_locations(). Сначала нужна миграция 20261201104000.';
  end if;
end
$role$;

create extension if not exists pg_cron with schema pg_catalog;

do $privileges$
begin
  if not has_function_privilege(
    'postgres',
    'public.purge_expired_group_locations()',
    'execute'
  ) then
    raise exception
      'У роли postgres нет права вызывать public.purge_expired_group_locations().';
  end if;
  if to_regnamespace('cron') is null then
    raise exception 'После включения pg_cron схема cron не появилась.';
  end if;
  if not has_schema_privilege('postgres', 'cron', 'usage') then
    raise exception 'У роли postgres нет usage на схему cron.';
  end if;
  if to_regprocedure('cron.schedule(text, text, text)') is null then
    raise exception 'Нет функции cron.schedule(text, text, text).';
  end if;
  if to_regprocedure('cron.unschedule(bigint)') is null then
    raise exception 'Нет функции cron.unschedule(bigint).';
  end if;
  if not has_function_privilege(
    'postgres',
    'cron.schedule(text, text, text)',
    'execute'
  ) then
    raise exception 'У роли postgres нет права вызывать cron.schedule(text, text, text).';
  end if;
  if not has_function_privilege(
    'postgres',
    'cron.unschedule(bigint)',
    'execute'
  ) then
    raise exception 'У роли postgres нет права вызывать cron.unschedule(bigint).';
  end if;
  if not exists (
    select 1
    from pg_catalog.pg_attribute as attribute
    join pg_catalog.pg_class as relation
      on relation.oid = attribute.attrelid
    join pg_catalog.pg_namespace as schema
      on schema.oid = relation.relnamespace
    where schema.nspname = 'cron'
      and relation.relname = 'job'
      and attribute.attname = 'jobname'
      and attribute.attnum > 0
      and not attribute.attisdropped
  ) then
    raise exception 'В cron.job нет столбца jobname.';
  end if;
  if not has_table_privilege('postgres', 'cron.job', 'select') then
    raise exception 'У роли postgres нет выборки из cron.job.';
  end if;
end
$privileges$;

do $unschedule$
declare
  existing bigint;
begin
  for existing in
    select job.jobid
    from cron.job as job
    where job.jobname = 'purge_expired_group_locations'
      and job.username = current_user
  loop
    perform cron.unschedule(existing);
  end loop;
end
$unschedule$;

select cron.schedule(
  'purge_expired_group_locations',
  '* * * * *',
  'select public.purge_expired_group_locations()'
);
