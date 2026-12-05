import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:geo_groups/edit_group_screen.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_repository.dart';
import 'package:geo_groups/group_screen.dart';

void main() {
  late String? Function() sessionBefore;

  setUp(() {
    sessionBefore = readSessionUserId;
    readSessionUserId = () => 'organizer';
  });

  tearDown(() {
    readSessionUserId = sessionBefore;
  });

  test('repository returns the row confirmed by the server', () async {
    final repository = SupabaseGroupRepository(
      updateGroupDetailsCall:
          ({
            required String groupId,
            required String name,
            required DateTime startsAt,
            DateTime? endsAt,
          }) async {
            return [
              {
                'id': groupId,
                'name': 'Подтверждено',
                'starts_at': '2026-12-02T10:00:00.000Z',
                'ends_at': '2026-12-02T12:00:00.000Z',
              },
            ];
          },
    );

    final saved = await repository.updateGroupDetails(
      groupId: 'group-1',
      name: 'Черновик',
      startsAt: DateTime.utc(2026, 12, 2, 9),
      endsAt: DateTime.utc(2026, 12, 2, 11),
    );

    expect(saved.name, 'Подтверждено');
    expect(saved.startsAt, DateTime.parse('2026-12-02T10:00:00.000Z'));
    expect(saved.endsAt, DateTime.parse('2026-12-02T12:00:00.000Z'));
  });

  test('repository reports the server refusal without a confirmed row', () {
    final repository = SupabaseGroupRepository(
      updateGroupDetailsCall:
          ({
            required String groupId,
            required String name,
            required DateTime startsAt,
            DateTime? endsAt,
          }) async {
            throw const PostgrestException(
              message: 'Завершённую группу нельзя изменить.',
              code: 'P0001',
            );
          },
    );

    expect(
      () => repository.updateGroupDetails(
        groupId: 'group-1',
        name: 'Черновик',
        startsAt: DateTime.utc(2026, 12, 2, 9),
      ),
      throwsA(
        isA<GroupRequestException>().having(
          (error) => error.message,
          'message',
          'Завершённую группу нельзя изменить.',
        ),
      ),
    );
  });

  testWidgets('a confirmed edit updates the group and shows success', (
    tester,
  ) async {
    final group = _group();
    final groups = _FakeGroups(
      onUpdate: (groupId, name, startsAt, endsAt) async {
        return GroupDetailsUpdate(
          name: 'Подтверждено',
          startsAt: startsAt,
          endsAt: endsAt,
        );
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, groups: groups),
      ),
    );
    await tester.tap(find.byTooltip('Редактировать'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Черновик');
    await tester.tap(find.text('Сохранить изменения'));
    await tester.pumpAndSettle();

    expect(groups.calls, 1);
    expect(group.name, 'Подтверждено');
    expect(group.members.last.status, MembershipStatus.invited);
    expect(find.text('Изменения сохранены'), findsOneWidget);
    expect(find.text('Редактировать группу'), findsNothing);
  });

  testWidgets('a server refusal keeps the form and the previous details', (
    tester,
  ) async {
    final group = _group();
    final groups = _FakeGroups(
      onUpdate: (groupId, name, startsAt, endsAt) async {
        throw const GroupRequestException('Завершённую группу нельзя изменить.');
      },
    );

    await tester.pumpWidget(
      MaterialApp(home: EditGroupScreen(group: group, groups: groups)),
    );
    final endsAt = group.endsAt;
    await tester.enterText(find.byType(TextField), 'Черновик');
    await tester.tap(find.text('Сохранить изменения'));
    await tester.pumpAndSettle();

    expect(group.name, 'Прогулка');
    expect(group.endsAt, endsAt);
    expect(find.text('Завершённую группу нельзя изменить.'), findsOneWidget);
    expect(find.text('Редактировать группу'), findsOneWidget);
    expect(find.text('Изменения сохранены'), findsNothing);
    final saveButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Сохранить изменения'),
    );
    expect(saveButton.onPressed, isNotNull);
    await tester.dragUntilVisible(
      find.text('Пригласить участников'),
      find.byType(ListView),
      const Offset(0, -200),
    );
    expect(find.text('Пригласить участников'), findsOneWidget);
    expect(find.byTooltip('Исключить'), findsNothing);
    expect(find.byTooltip('Удалить приглашение'), findsNothing);
  });

  testWidgets('a session change during the save does not apply it', (
    tester,
  ) async {
    var userId = 'organizer';
    readSessionUserId = () => userId;
    final group = _group();
    final gate = Completer<GroupDetailsUpdate>();
    final groups = _FakeGroups(
      onUpdate: (groupId, name, startsAt, endsAt) => gate.future,
    );

    await tester.pumpWidget(
      MaterialApp(home: EditGroupScreen(group: group, groups: groups)),
    );
    await tester.enterText(find.byType(TextField), 'Черновик');
    await tester.tap(find.text('Сохранить изменения'));
    await tester.pump();
    expect(groups.calls, 1);

    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(groups.calls, 1);

    userId = 'someone-else';
    sessionEpoch.value++;
    gate.complete(
      GroupDetailsUpdate(
        name: 'Подтверждено',
        startsAt: group.startsAt,
        endsAt: group.endsAt,
      ),
    );
    await tester.pump();

    expect(group.name, 'Прогулка');
    expect(find.text('Изменения сохранены'), findsNothing);
    expect(find.text('Редактировать группу'), findsOneWidget);
  });
}

typedef _Update = Future<GroupDetailsUpdate> Function(
  String groupId,
  String name,
  DateTime startsAt,
  DateTime? endsAt,
);

class _FakeGroups implements GroupReadRepository {
  _FakeGroups({required this.onUpdate});

  final _Update onUpdate;
  var calls = 0;

  @override
  Future<String> createGroup({
    required String name,
    required DateTime startsAt,
    DateTime? endsAt,
    String? displayName,
    String? avatarId,
  }) async {
    return 'unused';
  }

  @override
  Future<List<GeoGroup>> loadMyGroups() async => const [];

  @override
  Future<GroupDetailsUpdate> updateGroupDetails({
    required String groupId,
    required String name,
    required DateTime startsAt,
    DateTime? endsAt,
  }) {
    calls++;
    return onUpdate(groupId, name, startsAt, endsAt);
  }
}

GeoGroup _group() {
  final now = DateTime.now();
  final start = DateTime(
    now.year,
    now.month,
    now.day,
    now.hour,
  ).subtract(const Duration(hours: 2));
  final end = DateTime(
    now.year,
    now.month,
    now.day,
    now.hour,
  ).add(const Duration(days: 2));
  return GeoGroup(
    id: 'group-1',
    name: 'Прогулка',
    createdAt: start,
    startsAt: start,
    endsAt: end,
    createdByUserId: 'organizer',
    members: [
      GroupMember(
        id: 'organizer',
        name: 'Вы',
        role: MemberRole.organizer,
      ),
      GroupMember(
        id: 'guest',
        name: 'Гость',
        status: MembershipStatus.invited,
      ),
    ],
  );
}
