import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_invitation.dart' as cards;
import 'package:geo_groups/group_invitation_repository.dart';
import 'package:geo_groups/group_repository.dart';
import 'package:geo_groups/invitations_screen.dart';
import 'package:geo_groups/join_group_confirmation_screen.dart';

void main() {
  late List<GeoGroup> groupsBefore;
  late List<cards.GroupInvitation> invitationsBefore;
  late String? accountBefore;
  late String? Function() sessionBefore;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    groupsBefore = List<GeoGroup>.of(GroupsStore.instance.groups);
    invitationsBefore = List<cards.GroupInvitation>.of(
      GroupsStore.instance.invitations,
    );
    accountBefore = loadedAccountUserId;
    sessionBefore = readSessionUserId;
    readSessionUserId = () => 'fixture-user';
  });

  tearDown(() {
    readSessionUserId = sessionBefore;
    loadedAccountUserId = accountBefore;
    GroupsStore.instance.replaceGroups(groupsBefore);
    GroupsStore.instance.invitations
      ..clear()
      ..addAll(invitationsBefore);
  });

  testWidgets('cancel on the confirmation screen does not accept the invitation', (
    tester,
  ) async {
    final invitations = _FakeInvitations(
      saved: [_row('saved-cancel', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-cancel',
        membershipResult: MembershipResult.joined,
      ),
    );
    await _open(tester, invitations: invitations);

    await _openJoinConfirmation(tester);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();

    expect(invitations.acceptedIds, isEmpty);
    expect(invitations.identityCalls, isEmpty);
    expect(find.byType(JoinGroupConfirmationScreen), findsNothing);
    expect(find.text('Прогулка'), findsOneWidget);
    expect(find.text('Вы вступили в группу'), findsNothing);
  });

  testWidgets('an active member does not open the confirmation screen', (
    tester,
  ) async {
    const userId = 'fixture-user';
    GroupsStore.instance.replaceGroups([
      _group('group-active', userId),
    ]);
    final invitations = _FakeInvitations(
      saved: [
        SavedGroupInvitation(
          savedInvitationId: 'saved-active',
          invitationId: 'link-active',
          groupId: 'group-active',
          groupName: 'Уже своя',
          startsAt: DateTime.utc(2026, 11, 20, 9),
          organizerDisplayName: 'Ника',
          isPending: true,
        ),
      ],
      result: const AcceptResult(
        groupId: 'group-active',
        membershipResult: MembershipResult.joined,
      ),
    );
    await _open(tester, invitations: invitations);

    await tester.tap(find.text('Вступить в группу'));
    await tester.pumpAndSettle();

    expect(find.byType(JoinGroupConfirmationScreen), findsNothing);
    expect(invitations.acceptedIds, isEmpty);
    expect(find.text('Вы уже участвуете в этой группе'), findsOneWidget);
  });

  testWidgets('join uses the saved invitation id and refreshes the list', (
    tester,
  ) async {
    final invitations = _FakeInvitations(
      saved: [_row('saved-1', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-1',
        membershipResult: MembershipResult.joined,
      ),
    );
    var counterRefreshes = 0;
    await _open(
      tester,
      invitations: invitations,
      onChanged: () async {
        counterRefreshes++;
      },
    );

    await _joinThroughConfirmation(tester);

    expect(invitations.acceptedIds, ['saved-1']);
    expect(invitations.tokenAccepts, 0);
    expect(find.text('Прогулка'), findsNothing);
    expect(find.text('Вы вступили в группу'), findsOneWidget);
    expect(counterRefreshes, 1);
    expect(invitations.listReads, 2);
  });

  testWidgets(
    'successful join writes membership identity from the confirmation',
    (tester) async {
      final invitations = _FakeInvitations(
        saved: [_row('saved-identity', 'Прогулка')],
        result: const AcceptResult(
          groupId: 'group-identity',
          membershipResult: MembershipResult.joined,
        ),
      );
      await _open(tester, invitations: invitations);

      await _openJoinConfirmation(tester);
      await tester.enterText(find.byType(TextField), 'В походе');
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Аватар blue_face'));
      await tester.pump();
      await _submitJoinConfirmation(tester);

      expect(invitations.acceptedIds, ['saved-identity']);
      expect(invitations.identityCalls, [
        (
          groupId: 'group-identity',
          displayName: 'В походе',
          avatarId: 'blue_face',
        ),
      ]);
    },
  );

  testWidgets('an existing membership shows a neutral message and refreshes', (
    tester,
  ) async {
    final invitations = _FakeInvitations(
      saved: [_row('saved-2', 'Поездка')],
      result: const AcceptResult(
        groupId: 'group-2',
        membershipResult: MembershipResult.alreadyMember,
      ),
    );
    var counterRefreshes = 0;
    await _open(
      tester,
      invitations: invitations,
      onChanged: () async {
        counterRefreshes++;
      },
    );

    await _joinThroughConfirmation(tester);

    expect(invitations.acceptedIds, ['saved-2']);
    expect(invitations.identityCalls, isEmpty);
    expect(find.text('Вы уже участвуете в этой группе'), findsOneWidget);
    expect(counterRefreshes, 1);
    expect(find.byType(JoinGroupConfirmationScreen), findsOneWidget);
    expect(find.text('Поездка'), findsOneWidget);
  });

  testWidgets('a PostgrestException stays in a snackbar and keeps the row', (
    tester,
  ) async {
    final invitations = _FakeInvitations(
      saved: [_row('saved-3', 'Встреча')],
      error: const PostgrestException(message: 'Приглашение недоступно'),
    );
    var counterRefreshes = 0;
    await _open(
      tester,
      invitations: invitations,
      onChanged: () async {
        counterRefreshes++;
      },
    );

    await _joinThroughConfirmation(tester);

    expect(find.text('Приглашение недоступно'), findsOneWidget);
    expect(find.text('Встреча'), findsOneWidget);
    expect(find.text('Вступить в группу'), findsOneWidget);
    expect(counterRefreshes, 0);
    expect(invitations.listReads, 1);
  });

  testWidgets('the join button shows progress and ignores another tap', (
    tester,
  ) async {
    final gate = Completer<void>();
    final invitations = _FakeInvitations(
      saved: [_row('saved-4', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-4',
        membershipResult: MembershipResult.joined,
      ),
      gate: gate,
    );
    await _open(tester, invitations: invitations);

    await _openJoinConfirmation(tester);
    await _submitJoinConfirmation(tester, settle: false);

    final button = tester.widget<FilledButton>(
      find.ancestor(
        of: find.byType(CircularProgressIndicator),
        matching: find.byType(FilledButton),
      ),
    );
    expect(button.onPressed, isNull);
    await tester.tap(
      find.descendant(
        of: find.byType(JoinGroupConfirmationScreen),
        matching: find.byType(FilledButton),
      ).last,
    );
    await tester.pump();
    expect(invitations.acceptedIds, ['saved-4']);

    gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('successful join reloads the groups of the current session', (
    tester,
  ) async {
    const userId = 'user-a';
    readSessionUserId = () => userId;
    final gate = Completer<void>();
    final loader = AccountGroupLoader(
      readUserId: () => userId,
      loadGroups: () async {
        await gate.future;
        return [_group('group-1', userId)];
      },
    );
    final invitations = _FakeInvitations(
      saved: [_row('saved-1', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-1',
        membershipResult: MembershipResult.joined,
      ),
    );
    await _open(
      tester,
      invitations: invitations,
      reloadGroups: loader.loadCurrent,
    );

    await _openJoinConfirmation(tester);
    await _submitJoinConfirmation(tester, settle: false);
    expect(invitations.acceptedIds, ['saved-1']);

    gate.complete();
    await tester.pumpAndSettle();

    expect(GroupsStore.instance.myGroups.map((group) => group.id), ['group-1']);
    expect(loadedAccountUserId, userId);
    expect(find.text('Вы вступили в группу'), findsOneWidget);
    expect(find.text('Прогулка'), findsNothing);
  });

  testWidgets('a failed list reload after joining offers the same reload', (
    tester,
  ) async {
    const userId = 'user-a';
    readSessionUserId = () => userId;
    var fail = true;
    final loader = AccountGroupLoader(
      readUserId: () => userId,
      loadGroups: () async {
        if (fail) {
          throw StateError('load failed');
        }
        return [_group('group-1', userId)];
      },
    );
    final invitations = _FakeInvitations(
      saved: [_row('saved-5', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-1',
        membershipResult: MembershipResult.joined,
      ),
    );
    await _open(
      tester,
      invitations: invitations,
      reloadGroups: loader.loadCurrent,
    );

    await _joinThroughConfirmation(tester);

    expect(invitations.acceptedIds, ['saved-5']);
    expect(find.text('Не удалось вступить в группу'), findsNothing);
    expect(
      find.text('Вступление сохранено, но список групп не обновился.'),
      findsOneWidget,
    );
    expect(find.text('Прогулка'), findsNothing);
    expect(GroupsStore.instance.myGroups, isEmpty);

    fail = false;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();

    expect(invitations.acceptedIds, ['saved-5']);
    expect(GroupsStore.instance.myGroups.map((group) => group.id), ['group-1']);
    expect(find.text('Список групп обновлён.'), findsOneWidget);
  });

  testWidgets('a session change during reload does not publish the old list', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final firstGate = Completer<void>();
    final secondGate = Completer<void>();
    var calls = 0;
    final loader = AccountGroupLoader(
      readUserId: () => userId,
      loadGroups: () async {
        calls += 1;
        if (calls == 1) {
          await firstGate.future;
          return [_group('stale', 'user-a')];
        }
        await secondGate.future;
        return [_group('fresh', userId)];
      },
    );
    final invitations = _FakeInvitations(
      saved: [_row('saved-6', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-6',
        membershipResult: MembershipResult.joined,
      ),
    );
    await _open(
      tester,
      invitations: invitations,
      reloadGroups: loader.loadCurrent,
    );

    await _openJoinConfirmation(tester);
    await _submitJoinConfirmation(tester, settle: false);
    userId = 'user-b';
    sessionEpoch.value++;
    firstGate.complete();
    await tester.pump();

    expect(invitations.acceptedIds, ['saved-6']);
    expect(GroupsStore.instance.groups.map((group) => group.id), isNot(contains('stale')));
    expect(
      find.text('Вступление сохранено, но список групп не обновился.'),
      findsNothing,
    );

    secondGate.complete();
    await tester.pumpAndSettle();

    expect(GroupsStore.instance.myGroups.map((group) => group.id), ['fresh']);
    expect(loadedAccountUserId, 'user-b');
    expect(find.text('Вы вступили в группу'), findsNothing);
    expect(
      find.text('Вступление сохранено, но список групп не обновился.'),
      findsNothing,
    );
    expect(find.text('Список групп обновлён.'), findsNothing);
    expect(find.text('Не удалось вступить в группу'), findsNothing);
  });

  testWidgets('a newer load for the same user is the one that counts', (
    tester,
  ) async {
    const userId = 'user-a';
    readSessionUserId = () => userId;
    final firstGate = Completer<void>();
    final secondGate = Completer<void>();
    var calls = 0;
    final loader = AccountGroupLoader(
      readUserId: () => userId,
      loadGroups: () async {
        calls += 1;
        if (calls == 1) {
          await firstGate.future;
          return [_group('stale', userId)];
        }
        await secondGate.future;
        return [_group('fresh', userId)];
      },
    );
    final invitations = _FakeInvitations(
      saved: [_row('saved-8', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-8',
        membershipResult: MembershipResult.joined,
      ),
    );
    await _open(
      tester,
      invitations: invitations,
      reloadGroups: loader.loadCurrent,
    );

    await _openJoinConfirmation(tester);
    await _submitJoinConfirmation(tester, settle: false);
    final newer = loader.loadCurrent();
    firstGate.complete();
    await tester.pump();
    expect(GroupsStore.instance.groups.map((group) => group.id), isNot(contains('stale')));

    secondGate.complete();
    await newer;
    await tester.pumpAndSettle();

    expect(GroupsStore.instance.myGroups.map((group) => group.id), ['fresh']);
    expect(find.text('Вы вступили в группу'), findsOneWidget);
    expect(
      find.text('Вступление сохранено, но список групп не обновился.'),
      findsNothing,
    );
  });

  testWidgets('a failed invitation refresh is not shown as a failed join', (
    tester,
  ) async {
    const userId = 'user-a';
    readSessionUserId = () => userId;
    final loader = AccountGroupLoader(
      readUserId: () => userId,
      loadGroups: () async => [_group('group-1', userId)],
    );
    final invitations = _FakeInvitations(
      saved: [_row('saved-9', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-1',
        membershipResult: MembershipResult.joined,
      ),
      listError: const PostgrestException(
        message: 'Список приглашений недоступен',
      ),
    );
    await _open(
      tester,
      invitations: invitations,
      reloadGroups: loader.loadCurrent,
    );

    await _joinThroughConfirmation(tester);

    expect(invitations.acceptedIds, ['saved-9']);
    expect(GroupsStore.instance.myGroups.map((group) => group.id), ['group-1']);
    expect(find.text('Вы вступили в группу'), findsOneWidget);
    expect(find.text('Список приглашений недоступен'), findsNothing);
    expect(find.text('Не удалось вступить в группу'), findsNothing);
  });

  testWidgets('a failed unseen counter refresh is not shown as a failed join', (
    tester,
  ) async {
    const userId = 'user-a';
    readSessionUserId = () => userId;
    final loader = AccountGroupLoader(
      readUserId: () => userId,
      loadGroups: () async => [_group('group-1', userId)],
    );
    final invitations = _FakeInvitations(
      saved: [_row('saved-10', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-1',
        membershipResult: MembershipResult.joined,
      ),
    );
    await _open(
      tester,
      invitations: invitations,
      reloadGroups: loader.loadCurrent,
      onChanged: () async {
        throw StateError('Счётчик недоступен');
      },
    );

    await _joinThroughConfirmation(tester);

    expect(invitations.acceptedIds, ['saved-10']);
    expect(find.text('Вы вступили в группу'), findsOneWidget);
    expect(find.text('Счётчик недоступен'), findsNothing);
    expect(find.text('Не удалось вступить в группу'), findsNothing);
  });

  testWidgets('a join result that arrives after the session changes stays hidden', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final gate = Completer<void>();
    final invitations = _FakeInvitations(
      saved: [_row('saved-a', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-a',
        membershipResult: MembershipResult.joined,
      ),
      gate: gate,
      savedForSession: () => readSessionUserId() == 'user-a'
          ? [_row('saved-a', 'Прогулка')]
          : [_row('saved-b', 'Список Б')],
    );
    await _open(tester, invitations: invitations);

    await _openJoinConfirmation(tester);
    await _submitJoinConfirmation(tester, settle: false);
    userId = 'user-b';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    final reads = invitations.listReads;
    gate.complete();
    await tester.pumpAndSettle();

    expect(invitations.listReads, reads);
    expect(invitations.acceptedIds, ['saved-a']);
    expect(find.text('Вы вступили в группу'), findsNothing);
    expect(find.text('Вы уже участвуете в этой группе'), findsNothing);
    expect(
      find.text('Вступление сохранено, но список групп не обновился.'),
      findsNothing,
    );
    expect(find.text('Прогулка'), findsNothing);
    expect(find.text('Список Б'), findsOneWidget);
  });

  testWidgets('a join error that arrives after the session changes stays hidden', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final gate = Completer<void>();
    final invitations = _FakeInvitations(
      saved: [_row('saved-a', 'Прогулка')],
      error: const PostgrestException(message: 'Приглашение недоступно'),
      gate: gate,
      savedForSession: () => readSessionUserId() == 'user-a'
          ? [_row('saved-a', 'Прогулка')]
          : [_row('saved-b', 'Список Б')],
    );
    await _open(tester, invitations: invitations);

    await _openJoinConfirmation(tester);
    await _submitJoinConfirmation(tester, settle: false);
    userId = 'user-b';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    final reads = invitations.listReads;
    gate.complete();
    await tester.pumpAndSettle();

    expect(invitations.listReads, reads);
    expect(invitations.acceptedIds, ['saved-a']);
    expect(find.text('Приглашение недоступно'), findsNothing);
    expect(find.text('Вы вступили в группу'), findsNothing);
    expect(find.text('Прогулка'), findsNothing);
    expect(find.text('Список Б'), findsOneWidget);
  });

  testWidgets('an invitation list that arrives for the previous session is dropped', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final gate = Completer<void>();
    final invitations = _FakeInvitations(
      saved: const [],
      listGate: gate,
      listsBySession: {
        'user-a': [_row('saved-a', 'Прогулка')],
        'user-b': [_row('saved-b', 'Список Б')],
      },
    );
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(home: InvitationsScreen(invitations: invitations)),
    );
    await tester.pump();
    userId = 'user-b';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    final reads = invitations.listReads;
    gate.complete();
    await tester.pump();

    expect(invitations.listReads, reads);
    expect(find.text('Прогулка'), findsNothing);
    expect(find.text('Список Б'), findsOneWidget);
  });

  testWidgets('retry after a session change does not show the previous update', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    var fail = true;
    final loader = AccountGroupLoader(
      readUserId: () => userId,
      loadGroups: () async {
        if (fail) {
          throw StateError('load failed');
        }
        return [_group('group-b', userId)];
      },
    );
    final invitations = _FakeInvitations(
      saved: [_row('saved-a', 'Прогулка')],
      result: const AcceptResult(
        groupId: 'group-a',
        membershipResult: MembershipResult.joined,
      ),
      savedForSession: () => readSessionUserId() == 'user-a'
          ? [_row('saved-a', 'Прогулка')]
          : [_row('saved-b', 'Список Б')],
    );
    await _open(
      tester,
      invitations: invitations,
      reloadGroups: loader.loadCurrent,
    );

    await _joinThroughConfirmation(tester);
    expect(
      find.text('Вступление сохранено, но список групп не обновился.'),
      findsOneWidget,
    );

    userId = 'user-b';
    fail = false;
    sessionEpoch.value++;
    await tester.pumpAndSettle();

    expect(find.text('Список групп обновлён.'), findsNothing);
    expect(
      find.text('Вступление сохранено, но список групп не обновился.'),
      findsNothing,
    );
    expect(find.text('Вы вступили в группу'), findsNothing);
    expect(find.text('Прогулка'), findsNothing);
    expect(find.text('Список Б'), findsOneWidget);
  });

  testWidgets('a late list for the previous user does not reset the current one', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final listGate = Completer<void>();
    final acceptGate = Completer<void>();
    final invitations = _FakeInvitations(
      saved: const [],
      listGate: listGate,
      gate: acceptGate,
      result: const AcceptResult(
        groupId: 'group-b',
        membershipResult: MembershipResult.joined,
      ),
      listsBySession: {
        'user-a': [_row('saved-a', 'Прогулка')],
        'user-b': [_row('saved-b', 'Список Б')],
      },
    );
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(home: InvitationsScreen(invitations: invitations)),
    );
    await tester.pump();

    userId = 'user-b';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    expect(find.text('Список Б'), findsOneWidget);
    final reads = invitations.listReads;

    await _openJoinConfirmation(tester);
    await _submitJoinConfirmation(tester, settle: false);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    listGate.complete();
    await tester.pump();

    expect(invitations.listReads, reads);
    expect(invitations.acceptedIds, ['saved-b']);
    expect(find.text('Прогулка'), findsNothing);
    expect(find.text('Список Б'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Вы вступили в группу'), findsNothing);

    acceptGate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('an idle session change drops the previous invitations and message', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final invitations = _FakeInvitations(
      saved: const [],
      listsBySession: {
        'user-a': [_row('saved-a', 'Прогулка')],
        'user-b': [_row('saved-b', 'Список Б')],
      },
    );
    await _open(tester, invitations: invitations);
    expect(find.text('Прогулка'), findsOneWidget);
    ScaffoldMessenger.of(
      tester.element(find.text('Прогулка')),
    ).showSnackBar(const SnackBar(content: Text('Сообщение А')));
    await tester.pump();
    expect(find.text('Сообщение А'), findsOneWidget);
    final reads = invitations.listReads;

    userId = 'user-b';
    sessionEpoch.value++;
    await tester.pumpAndSettle();

    expect(find.text('Приглашения'), findsOneWidget);
    expect(invitations.listReads, reads + 1);
    expect(find.text('Прогулка'), findsNothing);
    expect(find.text('Сообщение А'), findsNothing);
    expect(find.text('Список Б'), findsOneWidget);
  });

  testWidgets('no session does not load invitations or keep the previous list', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final invitations = _FakeInvitations(
      saved: [_row('saved-a', 'Прогулка')],
      listsBySession: {
        'user-a': [_row('saved-a', 'Прогулка')],
      },
    );
    await _open(tester, invitations: invitations);
    expect(find.text('Прогулка'), findsOneWidget);
    final reads = invitations.listReads;

    userId = '';
    readSessionUserId = () => null;
    sessionEpoch.value++;
    await tester.pumpAndSettle();

    expect(invitations.listReads, reads);
    expect(find.text('Прогулка'), findsNothing);
    expect(find.text('Вступить в группу'), findsNothing);
    expect(find.text('Нет новых приглашений'), findsOneWidget);
  });

  testWidgets('a stale list from the first visit does not replace the return visit', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final lists = <String?, List<SavedGroupInvitation>>{
      'user-a': [_row('old-a', 'Старый список')],
      'user-b': [_row('saved-b', 'Список Б')],
    };
    final gate = Completer<void>();
    final invitations = _FakeInvitations(
      saved: const [],
      listGate: gate,
      listsBySession: lists,
    );
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(home: InvitationsScreen(invitations: invitations)),
    );
    await tester.pump();

    lists['user-a'] = [_row('new-a', 'Новый список')];
    userId = 'user-b';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    userId = 'user-a';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    expect(find.text('Новый список'), findsOneWidget);
    final reads = invitations.listReads;

    gate.complete();
    await tester.pumpAndSettle();

    expect(invitations.listReads, reads);
    expect(find.text('Старый список'), findsNothing);
    expect(find.text('Новый список'), findsOneWidget);
  });

  testWidgets('the first visit join does not report success on the return visit', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final lists = <String?, List<SavedGroupInvitation>>{
      'user-a': [_row('saved-a', 'Старый список')],
      'user-b': [_row('saved-b', 'Список Б')],
    };
    final gate = Completer<void>();
    final invitations = _FakeInvitations(
      saved: const [],
      gate: gate,
      result: const AcceptResult(
        groupId: 'group-a',
        membershipResult: MembershipResult.joined,
      ),
      listsBySession: lists,
    );
    await _open(tester, invitations: invitations);
    await _openJoinConfirmation(tester);
    await _submitJoinConfirmation(tester, settle: false);

    lists['user-a'] = [_row('new-a', 'Новый список')];
    userId = 'user-b';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    userId = 'user-a';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    expect(find.text('Новый список'), findsOneWidget);
    final reads = invitations.listReads;

    gate.complete();
    await tester.pumpAndSettle();

    expect(invitations.listReads, reads);
    expect(invitations.acceptedIds, ['saved-a']);
    expect(find.text('Вы вступили в группу'), findsNothing);
    expect(find.text('Старый список'), findsNothing);
    expect(find.text('Новый список'), findsOneWidget);
  });

  testWidgets('the first visit join error does not change the return visit', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final lists = <String?, List<SavedGroupInvitation>>{
      'user-a': [_row('saved-a', 'Старый список')],
      'user-b': [_row('saved-b', 'Список Б')],
    };
    final gate = Completer<void>();
    final invitations = _FakeInvitations(
      saved: const [],
      gate: gate,
      error: const PostgrestException(message: 'Приглашение недоступно'),
      listsBySession: lists,
    );
    await _open(tester, invitations: invitations);
    await _openJoinConfirmation(tester);
    await _submitJoinConfirmation(tester, settle: false);

    lists['user-a'] = [_row('new-a', 'Новый список')];
    userId = 'user-b';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    userId = 'user-a';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    final reads = invitations.listReads;

    gate.complete();
    await tester.pumpAndSettle();

    expect(invitations.listReads, reads);
    expect(find.text('Приглашение недоступно'), findsNothing);
    expect(find.text('Старый список'), findsNothing);
    expect(find.text('Новый список'), findsOneWidget);
  });

  testWidgets('the first visit reload does not report success on the return visit', (
    tester,
  ) async {
    var userId = 'user-a';
    readSessionUserId = () => userId;
    final lists = <String?, List<SavedGroupInvitation>>{
      'user-a': [_row('saved-a', 'Старый список')],
      'user-b': [_row('saved-b', 'Список Б')],
    };
    final retryGate = Completer<void>();
    var loads = 0;
    final loader = AccountGroupLoader(
      readUserId: () => userId,
      loadGroups: () async {
        loads += 1;
        if (loads == 1) {
          throw StateError('load failed');
        }
        await retryGate.future;
        return [_group('fresh', userId)];
      },
    );
    final invitations = _FakeInvitations(
      saved: const [],
      result: const AcceptResult(
        groupId: 'group-a',
        membershipResult: MembershipResult.joined,
      ),
      listsBySession: lists,
    );
    await _open(
      tester,
      invitations: invitations,
      reloadGroups: loader.loadCurrent,
    );
    await _joinThroughConfirmation(tester);
    expect(
      find.text('Вступление сохранено, но список групп не обновился.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Повторить'));
    await tester.pump();
    lists['user-a'] = [_row('new-a', 'Новый список')];
    userId = 'user-b';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    userId = 'user-a';
    sessionEpoch.value++;
    await tester.pumpAndSettle();
    final reads = invitations.listReads;

    retryGate.complete();
    await tester.pumpAndSettle();

    expect(invitations.listReads, reads);
    expect(find.text('Список групп обновлён.'), findsNothing);
    expect(
      find.text('Вступление сохранено, но список групп не обновился.'),
      findsNothing,
    );
    expect(find.text('Новый список'), findsOneWidget);
  });
}

Future<void> _open(
  WidgetTester tester, {
  required _FakeInvitations invitations,
  Future<void> Function()? onChanged,
  Future<bool> Function()? reloadGroups,
}) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: InvitationsScreen(
        invitations: invitations,
        onInvitationsChanged: onChanged,
        reloadGroups: reloadGroups,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openJoinConfirmation(WidgetTester tester) async {
  await tester.tap(find.text('Вступить в группу').first);
  await tester.pumpAndSettle();
  expect(find.byType(JoinGroupConfirmationScreen), findsOneWidget);
}

Future<void> _submitJoinConfirmation(
  WidgetTester tester, {
  bool settle = true,
}) async {
  await tester.tap(
    find.descendant(
      of: find.byType(JoinGroupConfirmationScreen),
      matching: find.text('Вступить в группу'),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Future<void> _joinThroughConfirmation(WidgetTester tester) async {
  await _openJoinConfirmation(tester);
  await _submitJoinConfirmation(tester);
}

SavedGroupInvitation _row(String id, String name) {
  return SavedGroupInvitation(
    savedInvitationId: id,
    invitationId: 'link-$id',
    groupId: 'group-$id',
    groupName: name,
    startsAt: DateTime.utc(2026, 11, 20, 9),
    organizerDisplayName: 'Ника',
    isPending: true,
  );
}

class _FakeInvitations implements GroupInvitationRepository {
  _FakeInvitations({
    required this.saved,
    this.result,
    this.error,
    this.listError,
    this.gate,
    this.listGate,
    this.savedForSession,
    this.listsBySession,
  });

  List<SavedGroupInvitation> saved;
  final AcceptResult? result;
  final PostgrestException? error;
  final PostgrestException? listError;
  final Completer<void>? gate;
  final Completer<void>? listGate;
  final List<SavedGroupInvitation> Function()? savedForSession;
  final Map<String?, List<SavedGroupInvitation>>? listsBySession;
  final acceptedIds = <String>[];
  final identityCalls =
      <({String groupId, String displayName, String avatarId})>[];
  var tokenAccepts = 0;
  var listReads = 0;

  @override
  Future<AcceptResult?> acceptSaved(String savedInvitationId) async {
    acceptedIds.add(savedInvitationId);
    final gate = this.gate;
    if (gate != null) {
      await gate.future;
    }
    final error = this.error;
    if (error != null) {
      throw error;
    }
    saved = [
      for (final item in saved)
        if (item.savedInvitationId != savedInvitationId) item,
    ];
    return result;
  }

  @override
  Future<List<SavedGroupInvitation>> listSaved() async {
    listReads++;
    final captured = readSessionUserId();
    final lists = listsBySession;
    final snapshot = lists == null
        ? null
        : List<SavedGroupInvitation>.of(lists[captured] ?? const []);
    final listGate = this.listGate;
    if (listGate != null && listReads == 1) {
      await listGate.future;
    }
    final listError = this.listError;
    if (listError != null && listReads > 1) {
      throw listError;
    }
    if (snapshot != null) {
      return snapshot;
    }
    final savedForSession = this.savedForSession;
    if (savedForSession != null) {
      return savedForSession();
    }
    return saved;
  }

  @override
  Future<AcceptResult?> accept(String token) async {
    tokenAccepts++;
    return null;
  }

  @override
  Future<int> countUnseen() async => saved.length;

  @override
  Future<GroupInvitation?> createOrGet(String groupId) async => null;

  @override
  Future<int> markSeen() async => 0;

  @override
  Future<ResolvedInvitation?> resolve(String token) async => null;

  @override
  Future<bool> revoke(String groupId) async => false;

  @override
  Future<SavedGroupInvitation?> save(String token) async => null;

  @override
  Future<void> setMembershipIdentity({
    required String groupId,
    required String displayName,
    required String avatarId,
  }) async {
    identityCalls.add((
      groupId: groupId,
      displayName: displayName,
      avatarId: avatarId,
    ));
  }
}

GeoGroup _group(String id, String userId) {
  final start = DateTime.utc(2026, 11, 20, 9);
  return GeoGroup(
    id: id,
    name: id,
    createdAt: start,
    startsAt: start,
    endsAt: start.add(const Duration(hours: 2)),
    createdByUserId: 'owner',
    members: [
      GroupMember(id: userId, name: 'Участник', status: MembershipStatus.active),
    ],
  );
}
