-- Пригласительную ссылку может получить любой активный участник группы,
-- в том числе анонимный. Создание групп по-прежнему только для неанонимных.

create or replace function public.create_or_get_group_invitation(p_group_id uuid)
returns table (
  invitation_id uuid,
  invite_token text,
  group_id uuid,
  is_active boolean,
  expires_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
#variable_conflict use_column
declare
  v_user_id uuid := auth.uid();
  v_id uuid;
  v_token text;
  v_expires_at timestamptz;
  v_revoked_at timestamptz;
begin
  if v_user_id is null then
    raise exception 'Требуется авторизация';
  end if;
  if p_group_id is null or not exists (
    select 1
    from public.memberships m
    where m.group_id = p_group_id
      and m.user_id = v_user_id
      and m.status = 'active'
  ) then
    raise exception 'Недостаточно прав';
  end if;
  if not exists (
    select 1
    from public.groups g
    where g.id = p_group_id
      and g.ended_at is null
      and (g.ends_at is null or g.ends_at > now())
  ) then
    raise exception 'Группа недоступна для приглашений';
  end if;

  -- Одна активная ссылка даже при двух одновременных вызовах.
  perform pg_advisory_xact_lock(hashtext('group-invite:' || p_group_id::text));

  perform 1
  from public.groups g
  where g.id = p_group_id
    and g.ended_at is null
    and (g.ends_at is null or g.ends_at > now())
  for update;

  if not found then
    raise exception 'Группа недоступна для приглашений';
  end if;

  select l.id, l.token, l.expires_at, l.revoked_at
    into v_id, v_token, v_expires_at, v_revoked_at
  from public.group_invite_links l
  where l.group_id = p_group_id
  for update;

  if found
     and v_revoked_at is null
     and (v_expires_at is null or v_expires_at > now()) then
    return query
    select v_id, v_token, p_group_id, true, v_expires_at;
    return;
  end if;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');

  if found then
    update public.group_invite_links
    set token = v_token,
        revoked_at = null,
        expires_at = null,
        created_by_user_id = v_user_id,
        created_at = now()
    where group_id = p_group_id
    returning id into v_id;
  else
    insert into public.group_invite_links (group_id, token, created_by_user_id)
    values (p_group_id, v_token, v_user_id)
    returning id into v_id;
  end if;

  return query
  select v_id, v_token, p_group_id, true, null::timestamptz;
end;
$$;

revoke all privileges on function public.create_or_get_group_invitation(uuid)
  from public, anon, authenticated;
grant execute on function public.create_or_get_group_invitation(uuid) to authenticated;
