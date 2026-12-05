-- Заглушка только для чистой Docker-базы geo_groups_rpc_test.
-- На базу Supabase CLI и на удалённый проект не применять: там auth.uid() уже есть.
create schema if not exists auth;

create or replace function auth.uid() returns uuid
language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid;
$$;
