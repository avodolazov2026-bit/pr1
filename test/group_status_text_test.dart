import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_screen.dart';
import 'package:geo_groups/group_status_text.dart';

void main() {
  setUp(() {
    readSessionUserId = () => 'fixture-user';
  });

  GeoGroup buildGroup({
    required String id,
    required DateTime startsAt,
    DateTime? endsAt,
    DateTime? endedAt,
    bool endedByOrganizer = false,
  }) {
    final group = GeoGroup(
      id: id,
      name: 'Группа $id',
      createdAt: startsAt.subtract(const Duration(days: 1)),
      startsAt: startsAt,
      endsAt: endsAt,
      createdByUserId: 'fixture-user',
      members: [
        GroupMember(
          id: 'fixture-user',
          name: 'Вы',
          role: MemberRole.organizer,
          status: MembershipStatus.active,
        ),
      ],
    );
    if (endedByOrganizer) {
      group.endedByOrganizer = true;
      group.endedAt = endedAt ?? startsAt;
    } else if (endedAt != null) {
      group.endedAt = endedAt;
    }
    return group;
  }

  final now = DateTime(2026, 12, 5, 16, 0);

  test('upcoming in two hours', () {
    final group = buildGroup(
      id: 'in-2h',
      startsAt: now.add(const Duration(hours: 2)),
    );
    expect(groupStatusLine(group, now), 'Начнётся через 2 ч');
    expect(groupStatusShort(group, now), 'через 2 ч');
  });

  test('upcoming in forty minutes', () {
    final group = buildGroup(
      id: 'in-40m',
      startsAt: now.add(const Duration(minutes: 40)),
    );
    expect(groupStatusLine(group, now), 'Начнётся через 40 мин');
    expect(groupStatusShort(group, now), 'через 40 мин');
  });

  test('active with more than fifteen minutes left shows end clock', () {
    final at = DateTime(2026, 12, 5, 17, 10);
    final endsAt = DateTime(2026, 12, 5, 18, 30);
    final group = buildGroup(
      id: 'active-1h20',
      startsAt: at.subtract(const Duration(hours: 1)),
      endsAt: endsAt,
    );
    expect(endsAt.difference(at), const Duration(hours: 1, minutes: 20));
    expect(groupStatusLine(group, at), 'Активна · до 18:30');
    expect(groupStatusShort(group, at), 'до 18:30');
  });

  test('active in last fifteen minutes shows ending countdown', () {
    final group = buildGroup(
      id: 'ending-6m',
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(minutes: 6)),
    );
    expect(groupStatusLine(group, now), 'Заканчивается через 6 мин');
    expect(groupStatusShort(group, now), '6 мин');
  });

  test('active without endsAt', () {
    final group = buildGroup(
      id: 'open-ended',
      startsAt: now.subtract(const Duration(hours: 1)),
    );
    expect(groupStatusLine(group, now), 'Активна · без срока окончания');
    expect(groupStatusShort(group, now), 'без срока окончания');
  });

  test('finished yesterday', () {
    final endedAt = DateTime(2026, 12, 4, 19, 0);
    final group = buildGroup(
      id: 'ended-yesterday',
      startsAt: endedAt.subtract(const Duration(hours: 2)),
      endsAt: endedAt,
    );
    expect(groupStatusLine(group, now), 'Завершена вчера в 19:00');
    expect(groupStatusShort(group, now), 'вчера');
  });

  test('duration declensions', () {
    expect(
      groupStatusLine(
        buildGroup(id: 'd1m', startsAt: now.add(const Duration(minutes: 1))),
        now,
      ),
      'Начнётся через 1 мин',
    );
    expect(
      groupStatusLine(
        buildGroup(id: 'd3m', startsAt: now.add(const Duration(minutes: 3))),
        now,
      ),
      'Начнётся через 3 мин',
    );
    expect(
      groupStatusLine(
        buildGroup(id: 'd1h', startsAt: now.add(const Duration(hours: 1))),
        now,
      ),
      'Начнётся через 1 ч',
    );
    expect(
      groupStatusLine(
        buildGroup(id: 'd2h', startsAt: now.add(const Duration(hours: 2))),
        now,
      ),
      'Начнётся через 2 ч',
    );
    expect(
      groupStatusLine(
        buildGroup(id: 'd1d', startsAt: now.add(const Duration(days: 1))),
        now,
      ),
      'Начнётся через 1 день',
    );
    expect(
      groupStatusLine(
        buildGroup(id: 'd5d', startsAt: now.add(const Duration(days: 5))),
        now,
      ),
      'Начнётся через 5 дней',
    );
  });

  testWidgets('GroupScreen status line ticks down after one minute', (
    tester,
  ) async {
    var clock = DateTime(2026, 12, 5, 16, 0);
    final group = buildGroup(
      id: 'screen-tick',
      startsAt: clock.add(const Duration(minutes: 40)),
      endsAt: clock.add(const Duration(hours: 3)),
    );
    GroupsStore.instance.addGroup(group);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          clock: () => clock,
        ),
      ),
    );
    expect(find.text('Начнётся через 40 мин'), findsOneWidget);

    clock = clock.add(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    expect(find.text('Начнётся через 39 мин'), findsOneWidget);
  });

  testWidgets('ending-soon status ticks each minute under one hour', (
    tester,
  ) async {
    var clock = DateTime(2026, 12, 5, 16, 0);
    final group = buildGroup(
      id: 'ending-tick',
      startsAt: clock.subtract(const Duration(hours: 1)),
      endsAt: clock.add(const Duration(minutes: 5)),
    );
    GroupsStore.instance.addGroup(group);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          clock: () => clock,
        ),
      ),
    );
    expect(find.text('Заканчивается через 5 мин'), findsOneWidget);

    clock = clock.add(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    expect(find.text('Заканчивается через 4 мин'), findsOneWidget);
  });
}
