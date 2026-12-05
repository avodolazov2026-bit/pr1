import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_screen.dart';

void main() {
  setUp(() {
    readSessionUserId = () => 'fixture-user';
  });

  GeoGroup participantGroup({
    required String id,
    required DateTime startsAt,
    DateTime? endsAt,
  }) {
    return GeoGroup(
      id: id,
      name: 'Группа $id',
      createdAt: startsAt.subtract(const Duration(days: 1)),
      startsAt: startsAt,
      endsAt: endsAt,
      createdByUserId: 'organizer',
      members: [
        GroupMember(
          id: 'organizer',
          name: 'Организатор',
          role: MemberRole.organizer,
          status: MembershipStatus.active,
        ),
        GroupMember(
          id: 'fixture-user',
          name: 'Вы',
          role: MemberRole.participant,
          status: MembershipStatus.active,
        ),
      ],
    );
  }

  testWidgets('upcoming participant sees invite and opens the sheet', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 5, 16, 0);
    final group = participantGroup(
      id: 'invite-upcoming',
      startsAt: now.add(const Duration(days: 1)),
      endsAt: now.add(const Duration(days: 2)),
    );
    GroupsStore.instance.addGroup(group);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, clock: () => now),
      ),
    );

    expect(find.text('Пригласить в группу'), findsOneWidget);
    expect(find.byType(SafeArea), findsWidgets);

    await tester.tap(find.text('Пригласить в группу'));
    await tester.pumpAndSettle();

    expect(find.text('QR-код группы'), findsOneWidget);
    expect(find.text('Поделиться ссылкой'), findsOneWidget);
  });

  testWidgets('active participant sees invite', (tester) async {
    final now = DateTime(2026, 12, 5, 16, 0);
    final group = participantGroup(
      id: 'invite-active',
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
    );
    GroupsStore.instance.addGroup(group);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, clock: () => now),
      ),
    );

    expect(find.text('Пригласить в группу'), findsOneWidget);
  });

  testWidgets('finished participant does not see invite', (tester) async {
    final now = DateTime(2026, 12, 5, 16, 0);
    final group = participantGroup(
      id: 'invite-finished',
      startsAt: now.subtract(const Duration(hours: 3)),
      endsAt: now.subtract(const Duration(hours: 1)),
    );
    GroupsStore.instance.addGroup(group);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, clock: () => now),
      ),
    );

    expect(find.text('Пригласить в группу'), findsNothing);
  });

  testWidgets('upcoming participant has a non-empty bottom bar', (tester) async {
    final now = DateTime(2026, 12, 5, 16, 0);
    final group = participantGroup(
      id: 'invite-upcoming-bar',
      startsAt: now.add(const Duration(hours: 2)),
      endsAt: now.add(const Duration(hours: 4)),
    );
    GroupsStore.instance.addGroup(group);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, clock: () => now),
      ),
    );

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.bottomNavigationBar, isNotNull);
    expect(find.text('Пригласить в группу'), findsOneWidget);
    expect(find.text('Открыть карту'), findsNothing);
  });
}
