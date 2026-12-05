import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_invitation.dart';
import 'package:geo_groups/group_invitation_repository.dart' as invites;
import 'package:geo_groups/invite_source_sheet.dart';
import 'package:geo_groups/qr_invite_screen.dart';
import 'package:geo_groups/theme/app_theme.dart';

void main() {
  setUp(() {
    readSessionUserId = () => 'fixture-user';
  });

  GeoGroup organizerGroup({
    required String id,
    required String name,
    required DateTime? endsAt,
    DateTime? startsAt,
    String token = 'token-1',
  }) {
    final now = DateTime.now();
    return GeoGroup(
      id: id,
      name: name,
      createdAt: now,
      startsAt:
          startsAt ??
          (endsAt != null && !endsAt.isAfter(now)
              ? endsAt.subtract(const Duration(hours: 1))
              : now.subtract(const Duration(minutes: 5))),
      endsAt: endsAt,
      createdByUserId: sessionUserId!,
      qrInviteToken: token,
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

  void _putOrganizerGroupInStore(GeoGroup group) {
    GroupsStore.instance.replaceGroups([
      for (final existing in GroupsStore.instance.groups)
        if (existing.id != group.id) existing,
      group,
    ]);
    expect(identical(GroupsStore.instance.groupById(group.id), group), isTrue);
    expect(group.currentUserIsActiveOrganizer, isTrue);
    expect(group.isFinished, isFalse);
  }

  test('payload uses the stable invite token', () {
    final group = organizerGroup(
      id: 'walk',
      name: 'Прогулка',
      endsAt: DateTime.now().add(const Duration(days: 1)),
      token: 'token-walk',
    );
    final link = buildGroupInviteLink(group);
    expect(link, 'https://qunora.pro/invite/token-walk');
    expect(link.contains('groupId='), isFalse);
    expect(link.contains('geo-groups'), isFalse);
    expect(buildGroupInvitePayload(group), link);
    final parsed = parseGroupInvitePayload(link);
    expect(parsed, isNotNull);
    expect(parsed!.inviteToken, group.qrInviteToken);
    expect(group.qrInviteToken, 'token-walk');

    group.updateDetails(
      name: 'Новое имя',
      startsAt: group.startsAt,
      endsAt: group.endsAt,
      members: List<GroupMember>.of(group.members),
    );
    expect(group.qrInviteToken, 'token-walk');
    expect(group.name, 'Новое имя');
  });

  test('personal invitations still follow the switched demo user', () {
    final group = GeoGroup(
      id: 'switch-check',
      name: 'Проверка приглашения',
      createdAt: DateTime.now(),
      startsAt: DateTime.now().subtract(const Duration(minutes: 5)),
      endsAt: DateTime.now().add(const Duration(days: 1)),
      createdByUserId: 'fixture-user',
      members: [
        GroupMember(
          id: 'fixture-user',
          name: 'Вы',
          role: MemberRole.organizer,
        ),
        GroupMember(
          id: 'anna-smirnova',
          name: 'Анна Смирнова',
          status: MembershipStatus.invited,
        ),
      ],
    );
    GroupsStore.instance.addGroup(group);
    GroupsStore.instance.syncInvitations(group);

    expect(
      GroupsStore.instance.incomingPending.any(
        (invitation) => invitation.groupId == group.id,
      ),
      isFalse,
    );

    readSessionUserId = () => 'anna-smirnova';
    final incoming = GroupsStore.instance.incomingPending
        .where((invitation) => invitation.groupId == group.id)
        .toList();
    expect(incoming, hasLength(1));
    expect(incoming.single.inviteeId, 'anna-smirnova');
    expect(incoming.single.status, InvitationStatus.pending);
    expect(incoming.single.source, InvitationSource.demoList);

    GroupsStore.instance.declineInvitation(incoming.single);
    expect(
      GroupsStore.instance.incomingPending.any(
        (invitation) => invitation.groupId == group.id,
      ),
      isFalse,
    );
    expect(
      group.members.any((member) => member.id == 'anna-smirnova'),
      isFalse,
    );
    expect(group.qrInviteToken, isEmpty);
  });

  test('demo groups keep a default token without resetting members', () {
    final group = GeoGroup(
      id: 'picnic',
      name: 'Пикник в парке',
      createdAt: DateTime.now(),
      startsAt: DateTime.now().subtract(const Duration(minutes: 5)),
      endsAt: DateTime.now().add(const Duration(hours: 3)),
      members: [GroupMember(id: 'maria', name: 'Мария')],
    );
    expect(group.qrInviteToken, isEmpty);
    expect(group.members.single.name, 'Мария');
  });

  testWidgets('organizer of an active group sees the QR and can close it', (
    tester,
  ) async {
    final endsAt = DateTime.now().add(const Duration(hours: 2));
    final group = organizerGroup(
      id: 'active-qr',
      name: 'Тестовая встреча',
      endsAt: endsAt,
    );
    _putOrganizerGroupInStore(group);
    final payload = groupInviteUrl('token-1');

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => QrInviteScreen(
                      group: group,
                      inviteLink: payload,
                    ),
                  ),
                );
              },
              child: const Text('Открыть код'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Открыть код'));
    await tester.pumpAndSettle();

    expect(find.text('QR-код приглашения'), findsOneWidget);
    expect(find.text('Тестовая встреча'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('До ${formatGroupDateTime(endsAt)}'),
      200,
    );
    expect(find.text('До ${formatGroupDateTime(endsAt)}'), findsOneWidget);
    expect(
      find.text(
        'Покажите этот код человеку, которого хотите пригласить в группу.',
      ),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.text(
        'Код не передаёт вашу геолокацию. Присоединение к группе потребует отдельного подтверждения.',
      ),
      200,
    );
    expect(
      find.text(
        'Код не передаёт вашу геолокацию. Присоединение к группе потребует отдельного подтверждения.',
      ),
      findsOneWidget,
    );
    expect(
      tester.widget<QrInviteScreen>(find.byType(QrInviteScreen)).inviteLink,
      payload,
    );
    expect(find.text('Скопировать код приглашения'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(payload, 'https://qunora.pro/invite/token-1');
    expect(payload.contains('groupId='), isFalse);
    expect(payload.contains('Мария'), isFalse);

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final arguments = call.arguments as Map<Object?, Object?>;
          copied = arguments['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    await tester.tap(find.text('Скопировать код приглашения'));
    await tester.pump();
    expect(copied, group.inviteMessage(payload));
    expect(copied, contains(payload));
    expect(find.text('Код приглашения скопирован'), findsOneWidget);

    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();
    expect(find.text('QR-код приглашения'), findsNothing);
  });

  testWidgets('copy button stays hidden when the group is not active', (
    tester,
  ) async {
    final expired = organizerGroup(
      id: 'expired-qr',
      name: 'Завершённая встреча',
      endsAt: DateTime.now().subtract(const Duration(hours: 2)),
    );
    final ended = organizerGroup(
      id: 'ended-qr-copy',
      name: 'Остановленная встреча',
      endsAt: DateTime.now().add(const Duration(days: 1)),
    );
    ended.endedByOrganizer = true;
    final foreign = organizerGroup(
      id: 'foreign-qr',
      name: 'Чужая встреча',
      endsAt: DateTime.now().add(const Duration(days: 1)),
    );
    GroupsStore.instance
      ..addGroup(expired)
      ..addGroup(ended)
      ..addGroup(foreign);

    await tester.pumpWidget(MaterialApp(home: QrInviteScreen(group: expired)));
    expect(find.text('Скопировать код приглашения'), findsNothing);

    await tester.pumpWidget(MaterialApp(home: QrInviteScreen(group: ended)));
    expect(find.text('Скопировать код приглашения'), findsNothing);

    readSessionUserId = () => 'anna-smirnova';
    await tester.pumpWidget(MaterialApp(home: QrInviteScreen(group: foreign)));
    expect(find.text('Скопировать код приглашения'), findsNothing);
  });

  testWidgets('unsaved group does not show the copy button', (tester) async {
    final group = organizerGroup(
      id: 'unsaved-copy',
      name: 'Черновик',
      endsAt: DateTime.now().add(const Duration(days: 1)),
      token: 'draft-token',
    );

    await tester.pumpWidget(MaterialApp(home: QrInviteScreen(group: group)));

    expect(group.isActive, isTrue);
    expect(group.qrInviteToken, isNotEmpty);
    expect(group.currentUserIsActiveOrganizer, isTrue);
    expect(GroupsStore.instance.groupById(group.id), isNull);
    expect(find.text('Скопировать код приглашения'), findsNothing);
  });

  testWidgets('unsaved group does not open a QR code', (tester) async {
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
    expect(find.text('QR-код приглашения'), findsNothing);
    expect(find.byType(QrImageView), findsNothing);
  });

  testWidgets('ended group does not open a QR code', (tester) async {
    final group = organizerGroup(
      id: 'ended-qr',
      name: 'Кино',
      endsAt: DateTime.now().subtract(const Duration(hours: 2)),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () =>
                  showGroupInviteOptions(context: context, group: group),
              child: const Text('Пригласить'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Пригласить'));
    await tester.pumpAndSettle();

    expect(
      find.text('В завершённую группу нельзя приглашать участников'),
      findsNWidgets(2),
    );
    expect(find.text('QR-код приглашения'), findsNothing);

    await tester.tap(find.text('QR-код группы'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('QR-код приглашения'), findsNothing);
    expect(find.byType(QrImageView), findsNothing);
  });

  testWidgets('share link is available for saved active and planned groups', (
    tester,
  ) async {
    final shared = <({String text, String subject})>[];
    Future<void> record({required String text, required String subject}) async {
      shared.add((text: text, subject: subject));
    }

    final active = organizerGroup(
      id: 'share-active',
      name: 'Прогулка',
      endsAt: DateTime.now().add(const Duration(hours: 3)),
      token: 'token-active',
    );
    final invitesBefore = GroupsStore.instance.invitations.length;
    final membersBefore = active.members.length;

    await _openInviteSheet(tester, group: active, shareInvite: record);
    expect(find.text('Поделиться ссылкой'), findsOneWidget);
    expect(
      find.text('Отправить приглашение через другое приложение'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ListTile>(find.widgetWithText(ListTile, 'Поделиться ссылкой'))
          .onTap,
      isNotNull,
    );

    await tester.tap(find.text('Поделиться ссылкой'));
    await tester.pumpAndSettle();

    expect(shared, hasLength(1));
    expect(shared.single.subject, 'Приглашение в Qunora');
    expect(
      shared.single.text,
      active.inviteMessage(buildGroupInviteLink(active)),
    );
    expect(find.text('Пригласить участников'), findsNothing);
    expect(GroupsStore.instance.invitations, hasLength(invitesBefore));
    expect(active.members, hasLength(membersBefore));
    expect(active.qrInviteToken, 'token-active');

    final planned = organizerGroup(
      id: 'share-planned',
      name: 'Завтра',
      startsAt: DateTime.now().add(const Duration(days: 1)),
      endsAt: DateTime.now().add(const Duration(days: 2)),
      token: 'token-planned',
    );
    expect(planned.isUpcoming, isTrue);

    await _openInviteSheet(tester, group: planned, shareInvite: record);
    expect(
      tester
          .widget<ListTile>(find.widgetWithText(ListTile, 'Поделиться ссылкой'))
          .onTap,
      isNotNull,
    );
    expect(
      find.text('Отправить приглашение через другое приложение'),
      findsOneWidget,
    );
  });

  testWidgets('share link is disabled for a finished group', (tester) async {
    final group = organizerGroup(
      id: 'share-finished',
      name: 'Кино',
      endsAt: DateTime.now().subtract(const Duration(hours: 2)),
    );
    var shares = 0;

    await _openInviteSheet(
      tester,
      group: group,
      shareInvite: ({required String text, required String subject}) async {
        shares += 1;
      },
    );

    final tile = tester.widget<ListTile>(
      find.widgetWithText(ListTile, 'Поделиться ссылкой'),
    );
    expect(tile.onTap, isNull);
    expect(
      find.text('В завершённую группу нельзя приглашать участников'),
      findsWidgets,
    );

    await tester.tap(find.text('Поделиться ссылкой'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(shares, 0);
    expect(find.text('Ссылка-приглашение'), findsNothing);
  });

  testWidgets('invite panel shows the period and highlights the link', (
    tester,
  ) async {
    final now = DateTime.now();
    final startsAt = now.subtract(const Duration(days: 2));
    final endsAt = now.add(const Duration(days: 2));
    final token = 'ab' * 32;
    final link = groupInviteUrl(token);
    final group = organizerGroup(
      id: 'invite-period',
      name: '11',
      startsAt: startsAt,
      endsAt: endsAt,
      token: token,
    );
    _putOrganizerGroupInStore(group);
    final invitations = _TokenInvites(token);

    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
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
      await tester.tap(find.text('QR-код группы'));
      await tester.pumpAndSettle();

      expect(invitations.createOrGetCalls, greaterThan(0));
      expect(find.byType(QrInviteScreen), findsOneWidget);
      expect(
        tester.widget<QrInviteScreen>(find.byType(QrInviteScreen)).inviteLink,
        link,
      );
      expect(find.text('Скопировать код приглашения'), findsOneWidget);

      final startLine =
          'Начало: ${formatGroupSchedulePoint(startsAt)}';
      final endLine = 'Окончание: ${formatGroupSchedulePoint(endsAt)}';
      await tester.scrollUntilVisible(find.textContaining(startLine), 200);
      expect(find.textContaining(startLine), findsOneWidget);
      expect(find.textContaining(endLine), findsOneWidget);
      final rich = _inviteRichText(tester);
      expect(rich.softWrap, isTrue);
      final linkSpan = _inviteLinkSpan(rich.textSpan!);
      expect(linkSpan.text, link);
      expect(linkSpan.style?.color, theme.colorScheme.primary);
      expect(linkSpan.style?.decoration, TextDecoration.underline);
      expect(linkSpan.style?.overflow, isNot(TextOverflow.ellipsis));

      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    invitations.createOrGetCalls = 0;
    expect(identical(GroupsStore.instance.groupById(group.id), group), isTrue);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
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
    await tester.tap(find.text('QR-код группы'));
    await tester.pumpAndSettle();
    expect(find.text('Скопировать код приглашения'), findsOneWidget);

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final arguments = call.arguments as Map<Object?, Object?>;
          copied = arguments['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    await tester.tap(find.text('Скопировать код приглашения'));
    await tester.pump();
    expect(copied, contains(link));
    expect(copied, group.inviteMessage(link));

    final openToken = 'cd' * 32;
    final open = organizerGroup(
      id: 'invite-open',
      name: 'Без конца',
      startsAt: startsAt,
      endsAt: null,
      token: openToken,
    );
    // Без store: только QR и подсказка open-ended, без кнопки копирования.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: QrInviteScreen(
          group: open,
          inviteLink: groupInviteUrl(openToken),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('Без конца'), findsOneWidget);
    expect(find.text(groupScheduleOpenEnded), findsOneWidget);
    expect(
      _inviteRichText(tester).textSpan!.toPlainText(),
      contains('Окончание: $groupScheduleOpenEnded'),
    );
    await tester.scrollUntilVisible(
      find.text(
        'Покажите этот код человеку, которого хотите пригласить в группу.',
      ),
      200,
    );
    expect(
      find.text(
        'Покажите этот код человеку, которого хотите пригласить в группу.',
      ),
      findsOneWidget,
    );
    expect(find.text('Скопировать код приглашения'), findsNothing);
  });
}

Text _inviteRichText(WidgetTester tester) {
  return tester.widget<Text>(
    find.byWidgetPredicate((widget) {
      return widget is Text &&
          (widget.textSpan?.toPlainText().contains(
                'https://qunora.pro/invite/',
              ) ??
              false);
    }),
  );
}

TextSpan _inviteLinkSpan(InlineSpan span) {
  if (span is TextSpan &&
      span.text != null &&
      span.text!.startsWith('https://qunora.pro/invite/')) {
    return span;
  }
  if (span is TextSpan) {
    for (final child in span.children ?? const <InlineSpan>[]) {
      final found = _inviteLinkSpan(child);
      if (found.text != null) {
        return found;
      }
    }
  }
  return const TextSpan();
}

Future<void> _openInviteSheet(
  WidgetTester tester, {
  required GeoGroup group,
  required ShareGroupInvite shareInvite,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: FilledButton(
            onPressed: () => showGroupInviteOptions(
              context: context,
              group: group,
              shareInvite: shareInvite,
              invitations: _TokenInvites(group.qrInviteToken),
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

class _TokenInvites implements invites.GroupInvitationRepository {
  _TokenInvites(this.token);

  final String token;
  var createOrGetCalls = 0;

  @override
  Future<invites.GroupInvitation?> createOrGet(String groupId) async {
    createOrGetCalls++;
    return invites.GroupInvitation(
      invitationId: 'link-$groupId',
      inviteToken: token,
      groupId: groupId,
      isActive: true,
    );
  }

  @override
  Future<bool> revoke(String groupId) async => false;

  @override
  Future<invites.ResolvedInvitation?> resolve(String token) async => null;

  @override
  Future<invites.SavedGroupInvitation?> save(String token) async => null;

  @override
  Future<List<invites.SavedGroupInvitation>> listSaved() async => const [];

  @override
  Future<int> countUnseen() async => 0;

  @override
  Future<int> markSeen() async => 0;

  @override
  Future<invites.AcceptResult?> accept(String token) async => null;

  @override
  Future<invites.AcceptResult?> acceptSaved(String savedInvitationId) async =>
      null;

  @override
  Future<void> setMembershipIdentity({
    required String groupId,
    required String displayName,
    required String avatarId,
  }) async {}
}
