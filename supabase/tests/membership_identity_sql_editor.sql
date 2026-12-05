-- Версия для SQL Editor / supabase db query --remote.
-- Данные тестовые. Всё в одной транзакции с ROLLBACK.
-- Перед запуском должна быть применена 20261203150000_membership_identity.sql.
--
-- Участники группы 08e91dcb-3bf2-4c9c-b159-b3a72852af26:
--   organizer  c4ad9020-0cae-44f8-bcfe-8696e5eab237
--   participant 85781c3f-4c81-49b2-82da-8a52adb294d0  ← JWT / auth.uid()

begin;

do $checks$
declare
  v_group uuid := '08e91dcb-3bf2-4c9c-b159-b3a72852af26';
  v_self uuid := '85781c3f-4c81-49b2-82da-8a52adb294d0';
  v_other uuid := 'c4ad9020-0cae-44f8-bcfe-8696e5eab237';
  v_self_name text;
  v_self_avatar text;
  v_other_name text;
  v_other_avatar text;
  v_new_name text := 'ТестИмя';
  v_new_avatar text := 'blue_face';
  v_long text := repeat('я', 41);
begin
  -- 1) anon без EXECUTE
  if has_function_privilege(
    'anon',
    'public.set_membership_identity(uuid, text, text)',
    'EXECUTE'
  ) then
    raise exception '1 FAIL: anon имеет EXECUTE';
  end if;
  raise notice '1 OK: anon без EXECUTE';

  -- Сохранить исходные значения
  select display_name, avatar_id
    into v_self_name, v_self_avatar
  from public.memberships
  where group_id = v_group and user_id = v_self;

  select display_name, avatar_id
    into v_other_name, v_other_avatar
  from public.memberships
  where group_id = v_group and user_id = v_other;

  if v_self_name is null or v_other_name is null then
    raise exception 'подготовка: нет двух активных участников в группе %', v_group;
  end if;

  perform set_config(
    'request.jwt.claims',
    json_build_object(
      'sub', v_self,
      'role', 'authenticated',
      'is_anonymous', false
    )::text,
    true
  );
  perform set_config('request.jwt.claim.sub', v_self::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';

  if auth.uid() is distinct from v_self then
    raise exception 'подготовка: auth.uid()=% ожидался %', auth.uid(), v_self;
  end if;

  -- 2) пустое имя и пробелы
  begin
    perform public.set_membership_identity(v_group, '', 'teal_person');
    raise exception '2 FAIL: пустое имя принято';
  exception
    when others then
      if position('от 1 до 40' in sqlerrm) = 0 then
        raise exception using
          message = format('2 FAIL: пустое имя, получено: %s', sqlerrm);
      end if;
  end;
  begin
    perform public.set_membership_identity(v_group, '   ', 'teal_person');
    raise exception '2 FAIL: имя из пробелов принято';
  exception
    when others then
      if position('от 1 до 40' in sqlerrm) = 0 then
        raise exception using
          message = format('2 FAIL: пробелы, получено: %s', sqlerrm);
      end if;
  end;
  raise notice '2 OK: пустое имя и пробелы отвергнуты';

  -- 3) имя длиннее 40
  begin
    perform public.set_membership_identity(v_group, v_long, 'teal_person');
    raise exception '3 FAIL: длинное имя принято';
  exception
    when others then
      if position('от 1 до 40' in sqlerrm) = 0 then
        raise exception using
          message = format('3 FAIL: длинное имя, получено: %s', sqlerrm);
      end if;
  end;
  raise notice '3 OK: имя длиннее 40 отвергнуто';

  -- 4) нет активного членства
  begin
    perform public.set_membership_identity(
      gen_random_uuid(),
      'Чужой',
      'teal_person'
    );
    raise exception '4 FAIL: обновление без членства прошло';
  exception
    when others then
      if position('Активное членство' in sqlerrm) = 0 then
        raise exception using
          message = format('4 FAIL: нет членства, получено: %s', sqlerrm);
      end if;
  end;
  raise notice '4 OK: без активного членства — исключение';

  -- 5) обновление только своей строки
  perform public.set_membership_identity(v_group, v_new_name, v_new_avatar);

  if (
    select display_name
    from public.memberships
    where group_id = v_group and user_id = v_self
  ) is distinct from v_new_name
     or (
    select avatar_id
    from public.memberships
    where group_id = v_group and user_id = v_self
  ) is distinct from v_new_avatar then
    raise exception '5 FAIL: своя строка не обновилась';
  end if;

  if (
    select display_name
    from public.memberships
    where group_id = v_group and user_id = v_other
  ) is distinct from v_other_name
     or (
    select avatar_id
    from public.memberships
    where group_id = v_group and user_id = v_other
  ) is distinct from v_other_avatar then
    raise exception '5 FAIL: чужая строка изменилась';
  end if;
  raise notice '5 OK: обновлена только строка auth.uid()';

  execute 'reset role';
end
$checks$;

rollback;
