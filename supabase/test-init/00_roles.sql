do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin noinherit;
  end if;
end $$;

-- Проверка, что тестовые роли не суперпользователи и без BYPASSRLS.
select rolname, rolsuper, rolbypassrls
from pg_roles
where rolname in ('authenticated', 'anon');
-- Ожидаемо: rolsuper = false, rolbypassrls = false
