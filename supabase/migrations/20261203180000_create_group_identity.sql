-- Имя и аватар организатора при создании группы.
-- Старая сигнатура create_group(text, timestamptz, timestamptz) снимается:
-- у новой версии те же три аргумента плюс p_display_name и p_avatar_id.
-- accept_* и set_membership_identity не меняются.

drop function if exists public.create_group(text, timestamptz, timestamptz);

create function public.create_group(
  p_name text,
  p_starts_at timestamptz default now(),
  p_ends_at timestamptz default null,
  p_display_name text default null,
  p_avatar_id text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_group_id uuid;
  v_display_name text := nullif(btrim(coalesce(p_display_name, '')), '');
  v_avatar_id text := nullif(btrim(coalesce(p_avatar_id, '')), '');
begin
  if v_user_id is null then
    raise exception 'Требуется авторизация';
  end if;
  if coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) then
    raise exception 'Создание группы доступно после подтверждения номера телефона';
  end if;
  if char_length(btrim(coalesce(p_name, ''))) not between 1 and 120 then
    raise exception 'Название группы должно содержать от 1 до 120 символов';
  end if;
  if p_starts_at is null
     or (p_ends_at is not null and p_ends_at <= p_starts_at) then
    raise exception 'Время окончания должно быть позже времени начала';
  end if;

  if v_display_name is null then
    select nullif(btrim(coalesce(profile.display_name, '')), '')
      into v_display_name
    from public.profiles as profile
    where profile.id = v_user_id;
  end if;
  v_display_name := coalesce(v_display_name, 'Участник');

  insert into public.groups (name, creator_id, starts_at, ends_at)
  values (btrim(p_name), v_user_id, p_starts_at, p_ends_at)
  returning id into v_group_id;

  insert into public.memberships (
    group_id,
    user_id,
    role,
    status,
    display_name,
    avatar_id
  )
  values (
    v_group_id,
    v_user_id,
    'organizer',
    'active',
    v_display_name,
    v_avatar_id
  );

  insert into public.group_invite_links (group_id, created_by_user_id)
  values (v_group_id, v_user_id);

  return v_group_id;
end;
$$;

do $grants$
declare
  v_anon_execute boolean;
begin
  revoke all privileges on function public.create_group(
    text, timestamptz, timestamptz, text, text
  ) from public;

  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke all privileges on function public.create_group(
      text, timestamptz, timestamptz, text, text
    ) from anon;
  end if;

  revoke all privileges on function public.create_group(
    text, timestamptz, timestamptz, text, text
  ) from authenticated;

  grant execute on function public.create_group(
    text, timestamptz, timestamptz, text, text
  ) to authenticated;

  if not exists (select 1 from pg_roles where rolname = 'anon') then
    raise exception
      'роль anon не найдена; фактическое право EXECUTE проверить нельзя';
  end if;

  v_anon_execute := has_function_privilege(
    'anon'::name,
    'public.create_group(text, timestamptz, timestamptz, text, text)'::regprocedure,
    'EXECUTE'
  );

  if v_anon_execute then
    raise exception 'роль anon фактически может выполнять create_group';
  end if;
end
$grants$;
