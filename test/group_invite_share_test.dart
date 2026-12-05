import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:geo_groups/created_groups_screen.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_card.dart';
import 'package:geo_groups/group_invitation.dart' as store_invites;
import 'package:geo_groups/group_invitation_repository.dart';
import 'package:geo_groups/invite_source_sheet.dart';
import 'package:geo_groups/qr_invite_screen.dart';

void main() {
  late List<GeoGroup> groupsBefore;
  late List<store_invites.GroupInvitation> invitationsBefore;

  setUp(() {
    readSessionUserId = () => 'fixture-user';
    groupsBefore = List<GeoGroup>.of(GroupsStore.instance.groups);
    invitationsBefore = List<store_invites.GroupInvitation>.of(
      GroupsStore.instance.invitations,
    );
  });

  tearDown(() {
    readSessionUserId = () => 'fixture-user';
    GroupsStore.instance.groups
      ..clear()
      ..addAll(groupsBefore);
    GroupsStore.instance.invitations
      ..clear()
      ..addAll(invitationsBefore);
  });

  testWidgets('planned group opens QR via create_or_get without save warning', (
    tester,
  ) async {
    final now = DateTime.now();
    const token =
        'abababababababababababababababababababababababababababababababab';
    final group = _plannedGroup(now: now);
    final invites = _RecordingInvites(token: token);
    final storeInvitesBefore = List<store_invites.GroupInvitation>.of(
      GroupsStore.instance.invitations,
    );

    await _openInviteSheet(tester, group: group, invitations: invites);
    await tester.tap(find.text('QR-код группы'));
    await tester.pumpAndSettle();

    expect(
      find.text('Сначала сохраните группу, чтобы создать QR-код приглашения.'),
      findsNothing,
    );
    expect(find.text('Не удалось получить приглашение. Проверьте связь'), findsNothing);
    expect(invites.createOrGetCalls, 1);
    expect(find.byType(QrInviteScreen), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    final screen = tester.widget<QrInviteScreen>(find.byType(QrInviteScreen));
    expect(screen.inviteLink, groupInviteUrl(token));
    expect(screen.inviteLink!.contains(token), isTrue);
    expect(screen.inviteLink, startsWith('https://qunora.pro/invite/'));
    expect(screen.inviteLink!.split('/invite/').last, isNotEmpty);
    expect(GroupsStore.instance.invitations, storeInvitesBefore);
  });

  testWidgets('reopening invite reuses the same create_or_get token', (
    tester,
  ) async {
    final now = DateTime.now();
    const token =
        'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';
    final group = _plannedGroup(now: now, id: 'invite-reuse');
    final invites = _RecordingInvites(token: token);

    await _openInviteSheet(tester, group: group, invitations: invites);
    await tester.tap(find.text('QR-код группы'));
    await tester.pumpAndSettle();
    final first = tester.widget<QrInviteScreen>(find.byType(QrInviteScreen));
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Пригласить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('QR-код группы'));
    await tester.pumpAndSettle();
    final second = tester.widget<QrInviteScreen>(find.byType(QrInviteScreen));

    expect(invites.createOrGetCalls, 2);
    expect(first.inviteLink, second.inviteLink);
    expect(first.inviteLink, groupInviteUrl(token));
  });

  testWidgets('RPC failure shows connection error with retry', (tester) async {
    final now = DateTime.now();
    const token =
        'efefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefef';
    final group = _plannedGroup(now: now, id: 'invite-retry');
    final invites = _RecordingInvites(
      token: token,
      failTimes: 1,
      error: const PostgrestException(message: 'network'),
    );

    await _openInviteSheet(tester, group: group, invitations: invites);
    await tester.tap(find.text('QR-код группы'));
    await tester.pumpAndSettle();

    expect(
      find.text('Не удалось получить приглашение. Проверьте связь'),
      findsOneWidget,
    );
    expect(find.text('Повторить'), findsOneWidget);
    expect(
      find.text('Сначала сохраните группу, чтобы создать QR-код приглашения.'),
      findsNothing,
    );
    expect(find.byType(QrInviteScreen), findsNothing);
    expect(invites.createOrGetCalls, 1);

    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();

    expect(invites.createOrGetCalls, 2);
    expect(find.byType(QrInviteScreen), findsOneWidget);
    expect(
      tester.widget<QrInviteScreen>(find.byType(QrInviteScreen)).inviteLink,
      groupInviteUrl(token),
    );
  });

  testWidgets('null group asks to save before creating a QR', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => showGroupInviteOptions(context: context),
              child: const Text('Пригласить'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Пригласить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('QR-код группы'));
    await tester.pumpAndSettle();

    expect(
      find.text('Сначала сохраните группу, чтобы создать QR-код приглашения.'),
      findsOneWidget,
    );
    expect(find.byType(QrInviteScreen), findsNothing);
  });

  testWidgets('a participant sees invite on an active card', (tester) async {
    final now = DateTime.now();
    await _showCreatedGroups(tester, [
      _memberGroup(
        id: 'invite-share-active',
        name: 'Общий поход',
        startsAt: now.subtract(const Duration(hours: 1)),
        endsAt: now.add(const Duration(hours: 2)),
        role: MemberRole.participant,
      ),
    ]);
    expect(_inviteOn('Общий поход'), findsOneWidget);
  });

  testWidgets('a finished group does not show invite for a participant', (
    tester,
  ) async {
    final now = DateTime.now();
    await _showCreatedGroups(tester, [
      _memberGroup(
        id: 'invite-share-finished',
        name: 'Завершённый поход',
        startsAt: now.subtract(const Duration(days: 2)),
        endsAt: now.subtract(const Duration(hours: 1)),
        role: MemberRole.participant,
      ),
    ]);
    expect(_inviteOn('Завершённый поход'), findsNothing);
  });
}

GeoGroup _plannedGroup({
  required DateTime now,
  String id = 'invite-planned',
}) {
  return GeoGroup(
    id: id,
    name: 'Запланированный поход',
    createdAt: now,
    startsAt: now.add(const Duration(hours: 2)),
    endsAt: now.add(const Duration(hours: 4)),
    createdByUserId: sessionUserId!,
    members: [
      GroupMember(
        id: sessionUserId!,
        name: 'Вы',
        role: MemberRole.organizer,
        status: MembershipStatus.active,
      ),
    ],
  );
}

GeoGroup _memberGroup({
  required String id,
  required String name,
  required DateTime startsAt,
  required DateTime? endsAt,
  required MemberRole role,
}) {
  return GeoGroup(
    id: id,
    name: name,
    createdAt: DateTime.now(),
    startsAt: startsAt,
    endsAt: endsAt,
    createdByUserId: sessionUserId!,
    members: [
      GroupMember(
        id: sessionUserId!,
        name: 'Вы',
        role: role,
        status: MembershipStatus.active,
      ),
    ],
  );
}

Future<void> _openInviteSheet(
  WidgetTester tester, {
  required GeoGroup group,
  required GroupInvitationRepository invitations,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: FilledButton(
            onPressed: () => showGroupInviteOptions(
              context: context,
              group: group,
              invitations: invitations,
            ),
            child: const Text('Пригласить'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Пригласить'));
  await tester.pumpAndSettle();
}

Future<void> _showCreatedGroups(
  WidgetTester tester,
  List<GeoGroup> groups,
) async {
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  for (final group in groups) {
    GroupsStore.instance.addGroup(group);
  }
  await tester.pumpWidget(const MaterialApp(home: CreatedGroupsScreen()));
  await tester.pumpAndSettle();
}

Finder _inviteOn(String groupName) {
  return find.descendant(
    of: find.widgetWithText(GroupCard, groupName),
    matching: find.text('Пригласить в группу'),
  );
}

class _RecordingInvites implements GroupInvitationRepository {
  _RecordingInvites({
    required this.token,
    this.failTimes = 0,
    this.error,
  });

  final String token;
  final int failTimes;
  final Object? error;
  var createOrGetCalls = 0;
  var _failuresLeft = 0;

  @override
  Future<GroupInvitation?> createOrGet(String groupId) async {
    if (createOrGetCalls == 0) {
      _failuresLeft = failTimes;
    }
    createOrGetCalls++;
    if (_failuresLeft > 0) {
      _failuresLeft--;
      final failure = error;
      if (failure != null) {
        throw failure;
      }
      throw const PostgrestException(message: 'network');
    }
    return GroupInvitation(
      invitationId: 'link-$groupId',
      inviteToken: token,
      groupId: groupId,
      isActive: true,
    );
  }

  @override
  Future<bool> revoke(String groupId) async => false;

  @override
  Future<ResolvedInvitation?> resolve(String token) async => null;

  @override
  Future<SavedGroupInvitation?> save(String token) async => null;

  @override
  Future<List<SavedGroupInvitation>> listSaved() async => const [];

  @override
  Future<int> countUnseen() async => 0;

  @override
  Future<int> markSeen() async => 0;

  @override
  Future<AcceptResult?> accept(String token) async => null;

  @override
  Future<AcceptResult?> acceptSaved(String savedInvitationId) async => null;

  @override
  Future<void> setMembershipIdentity({
    required String groupId,
    required String displayName,
    required String avatarId,
  }) async {}
}
