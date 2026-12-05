import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_groups/geo_group.dart';

void main() {
  final previousFetch = fetchGroupReload;
  final previousReadSession = readSessionUserId;
  final previousEpoch = sessionEpoch.value;

  setUp(() {
    readSessionUserId = () => 'user-a';
    sessionEpoch.value = 0;
    GroupsStore.instance.clear();
    fetchGroupReload = previousFetch;
  });

  tearDown(() {
    fetchGroupReload = previousFetch;
    readSessionUserId = previousReadSession;
    sessionEpoch.value = previousEpoch;
    GroupsStore.instance.clear();
  });

  test('A → B → A discards the original reload response', () async {
    final group = _group(id: 'g1', name: 'Старое');
    GroupsStore.instance.addGroup(group);
    final gate = Completer<GroupReloadRows>();
    fetchGroupReload = (_) => gate.future;

    final pending = GroupsStore.instance.reloadGroup('g1');

    readSessionUserId = () => 'user-b';
    sessionEpoch.value++;
    GroupsStore.instance.clear();
    GroupsStore.instance.addGroup(_group(id: 'g1', name: 'Сессия B'));

    readSessionUserId = () => 'user-a';
    sessionEpoch.value++;
    GroupsStore.instance.clear();
    final restored = _group(id: 'g1', name: 'Сессия A снова');
    GroupsStore.instance.addGroup(restored);

    gate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Устарело')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await pending;

    expect(restored.name, 'Сессия A снова');
    expect(GroupsStore.instance.debugReloadTicketCount, 0);
  });

  test('sessionEpoch change alone discards reload for the same user and group', () async {
    final group = _group(id: 'g1', name: 'Старт');
    GroupsStore.instance.addGroup(group);
    final gate = Completer<GroupReloadRows>();
    fetchGroupReload = (_) => gate.future;

    final pending = GroupsStore.instance.reloadGroup('g1');
    sessionEpoch.value++;
    gate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Устарело')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await pending;

    expect(group.name, 'Старт');
    expect(identical(GroupsStore.instance.groupById('g1'), group), isTrue);
    expect(GroupsStore.instance.debugReloadTicketCount, 0);
  });

  test('load generation change alone discards reload for the same user and group', () async {
    final group = _group(id: 'g1', name: 'Старт');
    GroupsStore.instance.addGroup(group);
    final gate = Completer<GroupReloadRows>();
    fetchGroupReload = (_) => gate.future;

    final pending = GroupsStore.instance.reloadGroup('g1');
    GroupsStore.instance.beginLoad();
    gate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Устарело')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await pending;

    expect(group.name, 'Старт');
    expect(identical(GroupsStore.instance.groupById('g1'), group), isTrue);
    expect(GroupsStore.instance.debugReloadTicketCount, 0);
  });

  test('overlapping reloads keep only the newer result', () async {
    final group = _group(id: 'g1', name: 'Старт');
    GroupsStore.instance.addGroup(group);
    final firstGate = Completer<GroupReloadRows>();
    final secondGate = Completer<GroupReloadRows>();
    var calls = 0;
    fetchGroupReload = (_) {
      calls++;
      return calls == 1 ? firstGate.future : secondGate.future;
    };

    final first = GroupsStore.instance.reloadGroup('g1');
    final second = GroupsStore.instance.reloadGroup('g1');
    expect(GroupsStore.instance.debugReloadTicketCount, 1);

    secondGate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Второй')],
        membershipRows: [_memberRow('user-a', name: 'А')],
      ),
    );
    await second;
    expect(group.name, 'Второй');

    firstGate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Первый')],
        membershipRows: [_memberRow('user-a', name: 'Старый')],
      ),
    );
    await first;
    expect(group.name, 'Второй');
    expect(GroupsStore.instance.debugReloadTicketCount, 0);
  });

  test('older completion while newer waits keeps the newer ticket', () async {
    final group = _group(id: 'g1', name: 'Старт');
    GroupsStore.instance.addGroup(group);
    final firstGate = Completer<GroupReloadRows>();
    final secondGate = Completer<GroupReloadRows>();
    var calls = 0;
    fetchGroupReload = (_) {
      calls++;
      return calls == 1 ? firstGate.future : secondGate.future;
    };

    final first = GroupsStore.instance.reloadGroup('g1');
    final second = GroupsStore.instance.reloadGroup('g1');
    expect(GroupsStore.instance.debugReloadTicketCount, 1);

    firstGate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Первый')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await first;
    expect(group.name, 'Старт');
    expect(GroupsStore.instance.debugReloadTicketCount, 1);

    secondGate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Второй')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await second;
    expect(group.name, 'Второй');
    expect(GroupsStore.instance.debugReloadTicketCount, 0);
  });

  test('older reload is discarded even when the newer request fails', () async {
    final group = _group(id: 'g1', name: 'Старт');
    GroupsStore.instance.addGroup(group);
    final firstGate = Completer<GroupReloadRows>();
    final secondGate = Completer<GroupReloadRows>();
    var calls = 0;
    fetchGroupReload = (_) {
      calls++;
      return calls == 1 ? firstGate.future : secondGate.future;
    };

    final first = GroupsStore.instance.reloadGroup('g1');
    final second = GroupsStore.instance.reloadGroup('g1');

    secondGate.completeError(StateError('newer failed'));
    await expectLater(second, throwsA(isA<StateError>()));
    expect(GroupsStore.instance.debugReloadTicketCount, 0);

    firstGate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Первый')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await first;
    expect(group.name, 'Старт');
    expect(GroupsStore.instance.debugReloadTicketCount, 0);
  });

  test('stale reload error is swallowed after a newer request starts', () async {
    final group = _group(id: 'g1', name: 'Старт');
    GroupsStore.instance.addGroup(group);
    final firstGate = Completer<GroupReloadRows>();
    final secondGate = Completer<GroupReloadRows>();
    var calls = 0;
    fetchGroupReload = (_) {
      calls++;
      return calls == 1 ? firstGate.future : secondGate.future;
    };

    final first = GroupsStore.instance.reloadGroup('g1');
    final second = GroupsStore.instance.reloadGroup('g1');

    firstGate.completeError(StateError('older failed'));
    await expectLater(first, completes);

    secondGate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Второй')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await second;
    expect(group.name, 'Второй');
  });

  test('stale reload does not notify listeners', () async {
    final group = _group(id: 'g1', name: 'Старт');
    GroupsStore.instance.addGroup(group);
    var notifications = 0;
    void onStore() => notifications++;
    GroupsStore.instance.addListener(onStore);
    addTearDown(() => GroupsStore.instance.removeListener(onStore));

    final gate = Completer<GroupReloadRows>();
    fetchGroupReload = (_) => gate.future;
    final pending = GroupsStore.instance.reloadGroup('g1');
    final notifiedAfterStart = notifications;

    sessionEpoch.value++;
    gate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Устарело')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await pending;

    expect(notifications, notifiedAfterStart);
    expect(group.name, 'Старт');
  });

  test('replaced group instance does not receive a stale reload', () async {
    final original = _group(id: 'g1', name: 'Оригинал');
    GroupsStore.instance.addGroup(original);
    final gate = Completer<GroupReloadRows>();
    fetchGroupReload = (_) => gate.future;

    final pending = GroupsStore.instance.reloadGroup('g1');
    final replacement = _group(id: 'g1', name: 'Замена');
    GroupsStore.instance.replaceGroups([replacement]);
    expect(GroupsStore.instance.debugReloadTicketCount, 0);

    gate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Устарело')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await pending;
    expect(original.name, 'Оригинал');
    expect(replacement.name, 'Замена');
  });

  test('after replace clears tickets a fresh reload can apply', () async {
    final original = _group(id: 'g1', name: 'Оригинал');
    GroupsStore.instance.addGroup(original);
    final staleGate = Completer<GroupReloadRows>();
    fetchGroupReload = (_) => staleGate.future;

    final stale = GroupsStore.instance.reloadGroup('g1');
    final replacement = _group(id: 'g1', name: 'Замена');
    GroupsStore.instance.replaceGroups([replacement]);
    expect(GroupsStore.instance.debugReloadTicketCount, 0);

    staleGate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Устарело')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await stale;
    expect(replacement.name, 'Замена');

    fetchGroupReload = (_) async => (
      groupRows: [_groupRow(id: 'g1', name: 'После замены')],
      membershipRows: [_memberRow('user-a')],
    );
    await GroupsStore.instance.reloadGroup('g1');
    expect(replacement.name, 'После замены');
    expect(GroupsStore.instance.debugReloadTicketCount, 0);
  });

  test('removed group makes a stale in-flight reload a no-op', () async {
    final group = _group(id: 'g1', name: 'Будет удалена');
    GroupsStore.instance.addGroup(group);
    final gate = Completer<GroupReloadRows>();
    fetchGroupReload = (_) => gate.future;

    final pending = GroupsStore.instance.reloadGroup('g1');
    GroupsStore.instance.clear();

    gate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Устарело')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await expectLater(pending, completes);
    expect(GroupsStore.instance.groupById('g1'), isNull);
  });

  test('missing group at start throws without fetching', () async {
    var fetched = false;
    fetchGroupReload = (_) async {
      fetched = true;
      return (
        groupRows: const <Map<String, dynamic>>[],
        membershipRows: const <Map<String, dynamic>>[],
      );
    };

    await expectLater(
      GroupsStore.instance.reloadGroup('missing'),
      throwsA(
        isA<GroupRequestException>().having(
          (error) => error.message,
          'message',
          'Группа не найдена',
        ),
      ),
    );
    expect(fetched, isFalse);
  });

  test('empty group rows of a current request throw and release ticket', () async {
    final group = _group(id: 'g1', name: 'Старт');
    GroupsStore.instance.addGroup(group);
    fetchGroupReload = (_) async => (
      groupRows: const <Map<String, dynamic>>[],
      membershipRows: const <Map<String, dynamic>>[],
    );

    await expectLater(
      GroupsStore.instance.reloadGroup('g1'),
      throwsA(
        isA<GroupRequestException>().having(
          (error) => error.message,
          'message',
          'Группа не найдена',
        ),
      ),
    );
    expect(group.name, 'Старт');
    expect(GroupsStore.instance.debugReloadTicketCount, 0);
  });

  test('overlapping requests leave no leftover tickets after settle', () async {
    final group = _group(id: 'g1', name: 'Старт');
    GroupsStore.instance.addGroup(group);
    final firstGate = Completer<GroupReloadRows>();
    final secondGate = Completer<GroupReloadRows>();
    var calls = 0;
    fetchGroupReload = (_) {
      calls++;
      return calls == 1 ? firstGate.future : secondGate.future;
    };

    final first = GroupsStore.instance.reloadGroup('g1');
    final second = GroupsStore.instance.reloadGroup('g1');
    expect(GroupsStore.instance.debugReloadTicketCount, 1);

    firstGate.completeError(StateError('old'));
    secondGate.complete(
      (
        groupRows: [_groupRow(id: 'g1', name: 'Ок')],
        membershipRows: [_memberRow('user-a')],
      ),
    );
    await Future.wait<void>([first, second]);
    expect(GroupsStore.instance.debugReloadTicketCount, 0);
    expect(group.name, 'Ок');
  });
}

GeoGroup _group({required String id, required String name}) {
  final now = DateTime.utc(2026, 6, 1, 12);
  return GeoGroup(
    id: id,
    name: name,
    createdAt: now.subtract(const Duration(days: 1)),
    startsAt: now.subtract(const Duration(hours: 1)),
    endsAt: now.add(const Duration(hours: 2)),
    members: [GroupMember(id: 'user-a', name: 'Вы', role: MemberRole.organizer)],
  );
}

Map<String, dynamic> _groupRow({required String id, required String name}) {
  final now = DateTime.utc(2026, 6, 1, 12);
  return {
    'id': id,
    'name': name,
    'creator_id': 'user-a',
    'created_at': now.toIso8601String(),
    'starts_at': now.subtract(const Duration(hours: 1)).toIso8601String(),
    'ends_at': now.add(const Duration(hours: 2)).toIso8601String(),
    'ended_at': null,
    'ended_by_user_id': null,
  };
}

Map<String, dynamic> _memberRow(String userId, {String name = 'Вы'}) {
  return {
    'group_id': 'g1',
    'user_id': userId,
    'role': 'organizer',
    'status': 'active',
    'display_name': name,
    'avatar_id': 'teal_person',
  };
}
