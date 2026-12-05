import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_groups/created_groups_screen.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_card.dart';
import 'package:geo_groups/group_invitation.dart';

void main() {
  late List<GeoGroup> groupsBefore;
  late List<GroupInvitation> invitationsBefore;

  setUp(() {
    readSessionUserId = () => 'fixture-user';
    groupsBefore = List<GeoGroup>.of(GroupsStore.instance.groups);
    invitationsBefore = List<GroupInvitation>.of(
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

  testWidgets('a participant can invite with the same payload as the organizer', (
    tester,
  ) async {
    final now = DateTime.now();
    const token = 'shared-invite-token';
    final participantGroup = _memberGroup(
      id: 'invite-share-active',
      name: 'Общий поход',
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      role: MemberRole.participant,
      token: token,
    );
    final organizerGroup = _memberGroup(
      id: 'invite-share-organizer-ref',
      name: 'Общий поход',
      startsAt: participantGroup.startsAt,
      endsAt: participantGroup.endsAt,
      role: MemberRole.organizer,
      token: token,
    );
    final invitationsBeforeAction = List<GroupInvitation>.of(
      GroupsStore.instance.invitations,
    );

    await _showCreatedGroups(tester, [participantGroup]);
    expect(_inviteOn('Общий поход'), findsOneWidget);

    await tester.tap(_inviteOn('Общий поход'));
    await tester.pumpAndSettle();

    expect(find.text('Пригласить участников'), findsOneWidget);
    expect(find.text('QR-код группы'), findsOneWidget);
    expect(find.text('Поделиться ссылкой'), findsOneWidget);
    expect(
      tester
          .widget<ListTile>(find.widgetWithText(ListTile, 'QR-код группы'))
          .onTap,
      isNotNull,
    );
    expect(
      tester
          .widget<ListTile>(find.widgetWithText(ListTile, 'Поделиться ссылкой'))
          .onTap,
      isNotNull,
    );

    expect(
      buildGroupInvitePayload(participantGroup),
      buildGroupInvitePayload(organizerGroup),
    );
    expect(
      buildGroupInvitePayload(participantGroup),
      'https://qunora.pro/invite/$token',
    );

    final shareCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/share'),
      (call) async {
        shareCalls.add(call);
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/share'),
        null,
      );
    });

    await tester.tap(find.text('Поделиться ссылкой'));
    await tester.pumpAndSettle();

    expect(shareCalls, hasLength(1));
    expect(shareCalls.single.method, 'share');
    final args = shareCalls.single.arguments;
    expect(args, isA<Map>());
    final encoded = args.toString();
    expect(encoded, contains('Общий поход'));
    expect(encoded, contains(token));

    expect(
      GroupsStore.instance.invitations,
      invitationsBeforeAction,
    );
  });

  testWidgets('a finished group does not show invite for a participant', (
    tester,
  ) async {
    final now = DateTime.now();
    final invitationsBeforeAction = List<GroupInvitation>.of(
      GroupsStore.instance.invitations,
    );
    await _showCreatedGroups(tester, [
      _memberGroup(
        id: 'invite-share-finished',
        name: 'Завершённый поход',
        startsAt: now.subtract(const Duration(days: 2)),
        endsAt: now.subtract(const Duration(hours: 1)),
        role: MemberRole.participant,
      ),
    ]);

    expect(find.text('Завершённый поход'), findsOneWidget);
    expect(_inviteOn('Завершённый поход'), findsNothing);
    expect(
      GroupsStore.instance.invitations,
      invitationsBeforeAction,
    );
  });
}

GeoGroup _memberGroup({
  required String id,
  required String name,
  required DateTime startsAt,
  required DateTime? endsAt,
  required MemberRole role,
  String token = 'saved-token',
}) {
  return GeoGroup(
    id: id,
    name: name,
    createdAt: DateTime.now(),
    startsAt: startsAt,
    endsAt: endsAt,
    createdByUserId: sessionUserId!,
    qrInviteToken: token,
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
