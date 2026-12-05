import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_invitation.dart';
import 'package:geo_groups/group_repository.dart';

void main() {
  late List<GeoGroup> groupsBefore;
  late List<GroupInvitation> invitationsBefore;
  late String? accountBefore;
  late String? Function() sessionBefore;

  setUp(() {
    groupsBefore = List<GeoGroup>.of(GroupsStore.instance.groups);
    invitationsBefore = List<GroupInvitation>.of(
      GroupsStore.instance.invitations,
    );
    accountBefore = loadedAccountUserId;
    sessionBefore = readSessionUserId;
  });

  tearDown(() {
    readSessionUserId = sessionBefore;
    loadedAccountUserId = accountBefore;
    GroupsStore.instance.replaceGroups(groupsBefore);
    GroupsStore.instance.invitations
      ..clear()
      ..addAll(invitationsBefore);
  });

  test('store starts without seeded groups or invitations', () {
    expect(GroupsStore.instance.groups, isEmpty);
    expect(GroupsStore.instance.invitations, isEmpty);
    expect(loadedAccountUserId, isNull);
  });

  test(
    'uid change without signedOut clears the previous list immediately',
    () async {
      var user = 'account-a';
      final gate = Completer<void>();
      final loader = _loader(
        readUserId: () => user,
        loadGroups: () async {
          if (user == 'account-b') {
            await gate.future;
            return [_group('group-b')];
          }
          return [_group('group-a')];
        },
      );

      await loader.loadCurrent();
      expect(GroupsStore.instance.groups.single.id, 'group-a');

      user = 'account-b';
      final next = loader.loadCurrent();
      expect(GroupsStore.instance.groups, isEmpty);
      expect(loadedAccountUserId, isNull);

      gate.complete();
      await next;
      expect(GroupsStore.instance.groups.single.id, 'group-b');
      expect(loadedAccountUserId, 'account-b');
    },
  );

  test(
    'failed load of the next account does not restore the previous list',
    () async {
      var user = 'account-a';
      final loader = _loader(
        readUserId: () => user,
        loadGroups: () async {
          if (user == 'account-b') {
            throw StateError('load failed');
          }
          return [_group('group-a')];
        },
      );

      await loader.loadCurrent();
      user = 'account-b';

      await expectLater(loader.loadCurrent(), throwsStateError);
      expect(GroupsStore.instance.groups, isEmpty);
      expect(loadedAccountUserId, isNull);
    },
  );

  test(
    'a late initial response is dropped after the session uid changes',
    () async {
      var user = 'account-a';
      final firstGate = Completer<void>();
      final secondGate = Completer<void>();
      var calls = 0;
      final loader = _loader(
        readUserId: () => user,
        loadGroups: () async {
          calls += 1;
          if (calls == 1) {
            await firstGate.future;
            return [_group('stale')];
          }
          await secondGate.future;
          return [_group('fresh')];
        },
      );

      final initial = loader.loadCurrent();
      user = 'account-b';
      final next = loader.loadCurrent();
      expect(GroupsStore.instance.groups, isEmpty);

      firstGate.complete();
      await initial;
      expect(GroupsStore.instance.groups, isEmpty);
      expect(loadedAccountUserId, isNull);

      secondGate.complete();
      await next;
      expect(GroupsStore.instance.groups.single.id, 'fresh');
      expect(loadedAccountUserId, 'account-b');
    },
  );

  test('token refresh of the same uid keeps the current list', () async {
    var failRefresh = false;
    final gate = Completer<void>();
    final loader = _loader(
      readUserId: () => 'account-a',
      loadGroups: () async {
        if (!failRefresh) {
          return [_group('group-a')];
        }
        await gate.future;
        throw StateError('refresh failed');
      },
    );

    await loader.loadCurrent();
    failRefresh = true;
    final refresh = loader.loadCurrent();
    expect(GroupsStore.instance.groups.single.id, 'group-a');
    expect(loadedAccountUserId, 'account-a');

    gate.complete();
    await expectLater(refresh, throwsStateError);
    expect(GroupsStore.instance.groups.single.id, 'group-a');
    expect(loadedAccountUserId, 'account-a');
  });

  test('sign-out drops data and a late response', () async {
    final gate = Completer<void>();
    final loader = _loader(
      readUserId: () => 'account-a',
      loadGroups: () async {
        await gate.future;
        return [_group('late')];
      },
    );

    final pending = loader.loadCurrent();
    loader.signOut();
    gate.complete();
    await pending;

    expect(GroupsStore.instance.groups, isEmpty);
    expect(loadedAccountUserId, isNull);
  });

  test('a real session uid is the only current user', () {
    const uid = 'real-session-uid';
    readSessionUserId = () => uid;

    expect(sessionUserId, uid);
    expect(groupActorUserId, uid);
    expect(GroupMember(id: uid, name: 'Участник').isCurrentUser, isTrue);
    expect(
      GroupMember(id: 'someone-else', name: 'Другой').isCurrentUser,
      isFalse,
    );
  });

  test('an anonymous session uid is the current user', () {
    const uid = 'anon-session-uid';
    readSessionUserId = () => uid;

    expect(groupActorUserId, uid);
    expect(GroupMember(id: uid, name: 'Вы').isCurrentUser, isTrue);
    expect(GroupMember(id: 'Вы', name: 'Вы').isCurrentUser, isFalse);
  });

  test('no session does not invent a user or publish groups', () async {
    readSessionUserId = () => null;
    loadedAccountUserId = 'previous';
    GroupsStore.instance.addGroup(_group('previous-group'));
    var loads = 0;
    final loader = _loader(
      readUserId: () => null,
      loadGroups: () async {
        loads += 1;
        return [_group('should-not-publish')];
      },
    );

    await loader.loadCurrent();

    expect(loads, 0);
    expect(sessionUserId, isNull);
    expect(groupActorUserId, isEmpty);
    expect(GroupMember(id: 'previous', name: 'Прошлый').isCurrentUser, isFalse);
    expect(GroupsStore.instance.groups, isEmpty);
    expect(loadedAccountUserId, isNull);
  });

  test(
    'a failed request follows a session change and publishes the new account',
    () async {
      var user = 'account-a';
      final gate = Completer<void>();
      final loader = _loader(
        readUserId: () => user,
        loadGroups: () async {
          if (user == 'account-a') {
            await gate.future;
            throw StateError('old account failed');
          }
          return [_group('group-b')];
        },
      );

      final first = loader.loadCurrent();
      user = 'account-b';
      gate.complete();
      await first;

      expect(GroupsStore.instance.groups.single.id, 'group-b');
      expect(loadedAccountUserId, 'account-b');
    },
  );

  test(
    'a failed request does not publish after the session disappears',
    () async {
      String? user = 'account-a';
      final gate = Completer<void>();
      final loader = _loader(
        readUserId: () => user,
        loadGroups: () async {
          await gate.future;
          throw StateError('request failed');
        },
      );

      final first = loader.loadCurrent();
      user = null;
      gate.complete();
      await first;

      expect(GroupsStore.instance.groups, isEmpty);
      expect(loadedAccountUserId, isNull);
    },
  );

  test(
    'a newer load for the same user reports success and drops the stale list',
    () async {
      final firstGate = Completer<void>();
      final secondGate = Completer<void>();
      var calls = 0;
      final loader = _loader(
        readUserId: () => 'account-a',
        loadGroups: () async {
          calls += 1;
          if (calls == 1) {
            await firstGate.future;
            return [_group('stale')];
          }
          await secondGate.future;
          return [_group('fresh')];
        },
      );

      final first = loader.loadCurrent();
      final second = loader.loadCurrent();
      firstGate.complete();
      secondGate.complete();

      expect(await first, isTrue);
      expect(await second, isTrue);
      expect(GroupsStore.instance.groups.single.id, 'fresh');
      expect(loadedAccountUserId, 'account-a');
    },
  );

  test(
    'the older call does not report success after the user changes',
    () async {
      var user = 'account-a';
      final gate = Completer<void>();
      final loader = _loader(
        readUserId: () => user,
        loadGroups: () async {
          if (user == 'account-a') {
            await gate.future;
            return [_group('stale')];
          }
          return [_group('fresh')];
        },
      );

      final first = loader.loadCurrent();
      user = 'account-b';
      gate.complete();

      expect(await first, isFalse);
      expect(GroupsStore.instance.groups.single.id, 'fresh');
      expect(loadedAccountUserId, 'account-b');
    },
  );

  test(
    'returning to the same user does not publish the first stale load',
    () async {
      var user = 'account-a';
      final firstGate = Completer<void>();
      final returnGate = Completer<void>();
      var calls = 0;
      final loader = _loader(
        readUserId: () => user,
        loadGroups: () async {
          calls += 1;
          if (calls == 1) {
            await firstGate.future;
            return [_group('stale-a')];
          }
          if (calls == 2) {
            return [_group('group-b')];
          }
          await returnGate.future;
          return [_group('fresh-a')];
        },
      );

      final first = loader.loadCurrent();
      user = 'account-b';
      await loader.loadCurrent();
      expect(GroupsStore.instance.groups.single.id, 'group-b');

      user = 'account-a';
      final returned = loader.loadCurrent();
      returnGate.complete();
      expect(await returned, isTrue);
      expect(GroupsStore.instance.groups.single.id, 'fresh-a');
      final callsAfterReturn = calls;

      firstGate.complete();
      await first;

      expect(calls, callsAfterReturn);
      expect(GroupsStore.instance.groups.single.id, 'fresh-a');
    },
  );

  test('a failed member load keeps the list already on screen', () async {
    var fail = false;
    final loader = _loader(
      readUserId: () => 'account-a',
      loadGroups: () async {
        if (fail) {
          throw StateError('members unavailable');
        }
        return [_group('group-a')];
      },
    );

    await loader.loadCurrent();
    fail = true;

    await expectLater(loader.loadCurrent(), throwsStateError);
    expect(GroupsStore.instance.groups.single.id, 'group-a');
    expect(GroupsStore.instance.groups.single.members, hasLength(1));
  });

  test('a late member list does not replace the next session', () async {
    var user = 'account-a';
    final gate = Completer<void>();
    final loader = _loader(
      readUserId: () => user,
      loadGroups: () async {
        final started = user;
        if (started == 'account-a') {
          await gate.future;
          return [
            _group(
              'group-a',
              members: [
                GroupMember(
                  id: 'account-a',
                  name: 'Ника',
                  role: MemberRole.organizer,
                ),
                GroupMember(id: 'guest', name: 'Гость'),
              ],
            ),
          ];
        }
        return [_group('group-b')];
      },
    );

    final first = loader.loadCurrent();
    user = 'account-b';
    await loader.loadCurrent();
    gate.complete();
    await first;

    expect(GroupsStore.instance.groups.single.id, 'group-b');
    expect(
      GroupsStore.instance.groups.single.members.map((member) => member.id),
      ['owner'],
    );
  });
}

AccountGroupLoader _loader({
  required String? Function() readUserId,
  required Future<List<GeoGroup>> Function() loadGroups,
}) {
  return AccountGroupLoader(readUserId: readUserId, loadGroups: loadGroups);
}

GeoGroup _group(String id, {List<GroupMember>? members}) {
  final start = DateTime.utc(2026, 11, 20, 9);
  return GeoGroup(
    id: id,
    name: id,
    createdAt: start,
    startsAt: start,
    endsAt: start.add(const Duration(hours: 2)),
    createdByUserId: 'owner',
    members:
        members ??
        [
          GroupMember(
            id: 'owner',
            name: 'Владелец',
            role: MemberRole.organizer,
          ),
        ],
  );
}
