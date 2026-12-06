import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_groups/geo_coordinate.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_card.dart';
import 'package:geo_groups/group_screen.dart';
import 'package:geo_groups/group_status_style.dart';
import 'package:geo_groups/member_distance.dart';
import 'package:geo_groups/theme/app_theme.dart';

void main() {
  setUp(() {
    readSessionUserId = () => 'fixture-user';
  });

  testWidgets('a group card shows the start, the end and the status', (
    tester,
  ) async {
    final now = DateTime.now();
    final groups = _statusGroups(now);
    expect(
      groups.map((group) => group.scheduleStatus).toSet(),
      GroupScheduleStatus.values.toSet(),
    );
    for (final group in groups) {
      await tester.pumpWidget(_cardApp(group));

      expect(
        find.text('Начало ${formatGroupSchedulePoint(group.startsAt)}'),
        findsOneWidget,
      );
      final endsAt = group.endsAt;
      expect(
        find.text(
          'Окончание ${formatGroupSchedulePoint(endsAt!)}',
        ),
        findsOneWidget,
      );
      expect(find.text(group.statusBadge), findsOneWidget);
      _expectBadgeUsesScheduleStyle(tester, group);
    }
  });

  testWidgets('an open group shows the schedule block', (tester) async {
    final now = DateTime.now();
    for (final group in _statusGroups(now)) {
      await tester.pumpWidget(_screenApp(group));

      expect(find.text('Расписание'), findsOneWidget);
      expect(find.text('Начало'), findsOneWidget);
      expect(find.text('Окончание'), findsOneWidget);
      expect(find.text('Статус'), findsOneWidget);
      expect(
        find.text(formatGroupSchedulePoint(group.startsAt)),
        findsOneWidget,
      );
      expect(
        find.text(formatGroupSchedulePoint(group.endsAt!)),
        findsOneWidget,
      );
      expect(find.text(group.statusBadge), findsOneWidget);
      _expectBadgeUsesScheduleStyle(tester, group);
    }
  });

  testWidgets('a group without an end stays open-ended', (tester) async {
    final now = DateTime.now();
    final group = _group(
      name: 'Без окончания',
      startsAt: now.subtract(const Duration(hours: 1)),
    );

    await tester.pumpWidget(_cardApp(group));
    expect(
      find.text('Начало ${formatGroupSchedulePoint(group.startsAt)}'),
      findsOneWidget,
    );
    expect(find.textContaining('Окончание'), findsNothing);
    expect(find.text(group.statusBadge), findsOneWidget);

    await tester.pumpWidget(_screenApp(group));
    expect(find.text(formatGroupSchedulePoint(group.startsAt)), findsOneWidget);
    expect(find.text(groupScheduleOpenEnded), findsOneWidget);
    expect(find.text(group.statusBadge), findsOneWidget);
    expect(group.scheduleStatus, GroupScheduleStatus.active);
  });

  testWidgets('a long group name does not overflow the status badge', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime(2026, 12, 6, 12);
    final group = _group(
      name:
          'Очень длинное название группы для проверки переполнения ряда '
          'с бейджем статуса на узком экране',
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
    );

    await tester.pumpWidget(_cardApp(group));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    final nameParagraph = tester.renderObject<RenderParagraph>(
      find.text(group.name),
    );
    expect(nameParagraph.maxLines, 1);
    expect(nameParagraph.didExceedMaxLines, isTrue);

    expect(find.byType(GroupStatusBadge), findsOneWidget);
    expect(find.text(group.statusBadge), findsOneWidget);
    final badgeRect = tester.getRect(find.byType(GroupStatusBadge));
    expect(badgeRect.right, lessThanOrEqualTo(320));
  });

  testWidgets('the members section shows the current user role', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final now = DateTime.now();
      final organizer = _group(
        name: 'Группа организатора',
        startsAt: now.subtract(const Duration(hours: 1)),
        endsAt: now.add(const Duration(hours: 2)),
        role: MemberRole.organizer,
      );
      await tester.pumpWidget(_screenApp(organizer));
      final youTile = find.ancestor(
        of: find.text('Вы'),
        matching: find.byType(ListTile),
      );
      expect(find.text('Участники'), findsOneWidget);
      expect(find.text('Вы'), findsOneWidget);
      expect(find.byIcon(Icons.star), findsOneWidget);
      final organizerLabel = tester.getSemantics(youTile).label;
      expect(organizerLabel, contains('Вы'));
      expect(organizerLabel, contains('Организатор'));
      expect(tester.widget<ListTile>(youTile).trailing, isNull);

      final participant = _group(
        name: 'Группа участника',
        startsAt: now.subtract(const Duration(hours: 1)),
        endsAt: now.add(const Duration(hours: 2)),
      );
      await tester.pumpWidget(_screenApp(participant));
      final participantTile = find.ancestor(
        of: find.text('Вы'),
        matching: find.byType(ListTile),
      );
      expect(find.text('Вы'), findsOneWidget);
      expect(find.byIcon(Icons.star), findsNothing);
      expect(tester.getSemantics(participantTile).label, isNot(contains('Организатор')));
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'organizer star and peer distance show together without self-distance',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final now = DateTime.now();
        final distance = formatDistanceMeters(
          geodesicDistanceMeters(55.75, 37.62, 55.753, 37.62)!,
        )!;
        final group = GeoGroup(
          id: 'star-distance',
          name: 'Группа участника',
          createdAt: now.subtract(const Duration(days: 1)),
          startsAt: now.subtract(const Duration(hours: 1)),
          endsAt: now.add(const Duration(hours: 2)),
          createdByUserId: 'maria',
          members: [
            GroupMember(
              id: sessionUserId!,
              name: 'Вы',
              status: MembershipStatus.active,
            ),
            GroupMember(
              id: 'maria',
              name: 'Мария',
              role: MemberRole.organizer,
              status: MembershipStatus.active,
            ),
          ],
          memberLocations: [
            GroupMemberLocation(
              memberId: sessionUserId!,
              coordinate: GeoCoordinate(latitude: 55.75, longitude: 37.62),
              updatedAt: now,
            ),
            GroupMemberLocation(
              memberId: 'maria',
              coordinate: GeoCoordinate(latitude: 55.753, longitude: 37.62),
              updatedAt: now,
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: GroupScreen(group: group, now: now),
          ),
        );

        final youTile = find.ancestor(
          of: find.text('Вы'),
          matching: find.byType(ListTile),
        );
        final organizerTile = find.ancestor(
          of: find.text('Мария'),
          matching: find.byType(ListTile),
        );

        expect(
          find.descendant(of: organizerTile, matching: find.byIcon(Icons.star)),
          findsOneWidget,
        );
        final organizerLabel = tester.getSemantics(organizerTile).label;
        expect(organizerLabel, contains('Мария'));
        expect(organizerLabel, contains('Организатор'));
        expect(
          tester.getSemantics(youTile).label,
          isNot(contains('Организатор')),
        );
        expect(
          find.descendant(of: organizerTile, matching: find.text(distance)),
          findsOneWidget,
        );
        expect(tester.widget<ListTile>(organizerTile).trailing, isA<Text>());
        expect(
          find.descendant(of: youTile, matching: find.byIcon(Icons.star)),
          findsNothing,
        );
        expect(
          find.descendant(of: youTile, matching: find.text(distance)),
          findsNothing,
        );
        expect(tester.widget<ListTile>(youTile).trailing, isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
}

void _expectBadgeUsesScheduleStyle(WidgetTester tester, GeoGroup group) {
  final scheme = Theme.of(
    tester.element(find.byType(GroupStatusBadge)),
  ).colorScheme;
  final style = GroupStatusStyle.of(scheme, group);
  final badge = tester.widget<DecoratedBox>(
    find.descendant(
      of: find.byType(GroupStatusBadge),
      matching: find.byType(DecoratedBox),
    ),
  );
  final decoration = badge.decoration as BoxDecoration;
  expect(decoration.color, style.badgeBackground);
  expect(
    tester.widget<Text>(find.text(group.statusBadge)).style?.color,
    style.badgeForeground,
  );
}

Widget _cardApp(GeoGroup group) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(body: GroupCard(group: group, onTap: () {})),
  );
}

Widget _screenApp(GeoGroup group) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: GroupScreen(group: group),
  );
}

List<GeoGroup> _statusGroups(DateTime now) {
  return [
    _group(
      name: 'Запланированная',
      startsAt: now.add(const Duration(days: 1)),
      endsAt: now.add(const Duration(days: 2)),
    ),
    _group(
      name: 'Активная',
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
    ),
    _group(
      name: 'Завершённая',
      startsAt: now.subtract(const Duration(hours: 3)),
      endsAt: now.add(const Duration(hours: 2)),
      endedByOrganizer: true,
      endedAt: now.subtract(const Duration(minutes: 5)),
    ),
    _group(
      name: 'Отменённая',
      startsAt: now.add(const Duration(days: 1)),
      endsAt: now.add(const Duration(days: 2)),
      endedByOrganizer: true,
      endedAt: now.subtract(const Duration(minutes: 5)),
    ),
    _group(
      name: 'Истекшая',
      startsAt: now.subtract(const Duration(hours: 5)),
      endsAt: now.subtract(const Duration(hours: 1)),
    ),
  ];
}

GeoGroup _group({
  required String name,
  required DateTime startsAt,
  DateTime? endsAt,
  bool endedByOrganizer = false,
  DateTime? endedAt,
  MemberRole role = MemberRole.participant,
}) {
  final group = GeoGroup(
    id: name,
    name: name,
    createdAt: startsAt,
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
  group.endedByOrganizer = endedByOrganizer;
  group.endedAt = endedAt;
  return group;
}
