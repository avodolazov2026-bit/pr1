-- Проверка public.create_or_get_group_invitation для любого активного участника.
-- Это не миграция. На удалённый проект не запускать.
--
-- Куда: одноразовая локальная база, где уже применена миграция
-- 20261205160000_invite_from_any_active_member.sql. В конце ROLLBACK.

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

create function pg_temp.switch_jwt(
  p_uid uuid,
  p_anonymous boolean,
  p_role text
)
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

do $test$
declare
  v_organizer uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
  v_anonymous uuid := gen_random_uuid();
  v_stranger uuid := gen_random_uuid();
  v_inactive uuid := gen_random_uuid();
  v_group uuid := gen_random_uuid();
  v_ended uuid := gen_random_uuid();
  v_org_token text;
  v_member_token text;
  v_anon_token text;
  v_login name := current_user;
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
    user_id::text || '@invite-any-member.invalid',
    '{"provider":"email","providers":["email"]}'::jsonb,
    '{}'::jsonb,
    now(),
    now(),
    '', '', '', '',
    is_anon
  from (values
    (v_organizer, false),
    (v_member, false),
    (v_anonymous, true),
    (v_stranger, false),
    (v_inactive, false)
  ) as users(user_id, is_anon);

  insert into public.groups (
    id, name, creator_id, starts_at, ends_at, ended_at, ended_by_user_id
  )
  values
    (
      v_group, 'invite active', v_organizer,
      now() - interval '1 hour', now() + interval '1 day', null, null
    ),
    (
      v_ended, 'invite ended', v_organizer,
      now() - interval '2 days', now() + interval '1 day', now(), v_organizer
    );

  insert into public.memberships (group_id, user_id, role, status, display_name)
  values
    (v_group, v_organizer, 'organizer', 'active', 'Организатор'),
    (v_group, v_member, 'participant', 'active', 'Участник'),
    (v_group, v_anonymous, 'participant', 'active', 'Аноним'),
    (v_ended, v_organizer, 'organizer', 'active', 'Организатор'),
    (v_ended, v_member, 'participant', 'active', 'Участник'),
    (v_ended, v_anonymous, 'participant', 'active', 'Аноним');

  insert into public.memberships (
    group_id, user_id, role, status, display_name, left_at
  )
  values (
    v_group, v_inactive, 'participant', 'left', 'Бывший', now()
  );

  perform pg_temp.switch_jwt(v_organizer, false, 'authenticated');
  execute 'set local role authenticated';

  select invite_token
    into v_org_token
  from public.create_or_get_group_invitation(v_group);
  if v_org_token is null or length(v_org_token) <> 64 then
    raise exception 'организатор не получил токен';
  end if;

  perform pg_temp.switch_jwt(v_member, false, 'authenticated');

  select invite_token
    into v_member_token
  from public.create_or_get_group_invitation(v_group);
  if v_member_token is distinct from v_org_token then
    raise exception 'участник получил другой токен';
  end if;

  perform pg_temp.switch_jwt(v_anonymous, true, 'authenticated');

  select invite_token
    into v_anon_token
  from public.create_or_get_group_invitation(v_group);
  if v_anon_token is distinct from v_org_token then
    raise exception 'анонимный участник получил другой токен';
  end if;

  execute 'reset role';
  perform pg_temp.switch_jwt(null, false, 'anon');
  execute 'set local role anon';
  begin
    perform public.create_or_get_group_invitation(v_group);
    raise exception 'пользователь без сессии получил приглашение';
  exception
    when insufficient_privilege then
      null;
    when others then
      if sqlerrm like '%без сессии получил%' then
        raise;
      end if;
      if sqlerrm not like '%Требуется авторизация%'
         and sqlerrm not like '%permission denied%' then
        raise exception 'без сессии: %', sqlerrm;
      end if;
  end;

  execute 'reset role';
  perform pg_temp.switch_jwt(v_stranger, false, 'authenticated');
  execute 'set local role authenticated';
  begin
    perform public.create_or_get_group_invitation(v_group);
    raise exception 'посторонний получил приглашение';
  exception
    when others then
      if sqlerrm like '%посторонний получил%' then
        raise;
      end if;
      if sqlerrm not like '%Недостаточно прав%' then
        raise exception 'посторонний: %', sqlerrm;
      end if;
  end;

  perform pg_temp.switch_jwt(v_inactive, false, 'authenticated');
  begin
    perform public.create_or_get_group_invitation(v_group);
    raise exception 'неактивный участник получил приглашение';
  exception
    when others then
      if sqlerrm like '%неактивный участник получил%' then
        raise;
      end if;
      if sqlerrm not like '%Недостаточно прав%' then
        raise exception 'неактивный: %', sqlerrm;
      end if;
  end;

  perform pg_temp.switch_jwt(v_member, false, 'authenticated');
  begin
    perform public.create_or_get_group_invitation(v_ended);
    raise exception 'участник завершённой группы получил приглашение';
  exception
    when others then
      if sqlerrm like '%завершённой группы получил%' then
        raise;
      end if;
      if sqlerrm not like '%недоступна для приглашений%' then
        raise exception 'завершённая: %', sqlerrm;
      end if;
  end;

  execute 'reset role';
  if current_user is distinct from v_login then
    raise exception 'роль не восстановлена: %', current_user;
  end if;
end;
$test$;

\set ON_ERROR_STOP on
rollback;
