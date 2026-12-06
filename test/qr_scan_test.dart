import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_invitation_repository.dart';
import 'package:geo_groups/invite_link.dart';
import 'package:geo_groups/invitations_screen.dart';
import 'package:geo_groups/qr_scan_screen.dart';

const _token =
    'abababababababababababababababababababababababababababababababab';
const _link = 'https://qunora.pro/invite/$_token';

void main() {
  late _Repo repo;

  setUp(() {
    repo = _Repo();
  });

  test('invite link and qunora scheme return the identifier', () {
    expect(parseInviteQrPayload('https://qunora.pro/invite/$_token'), _token);
    expect(parseInviteQrPayload('  qunora://join/$_token  '), _token);
  });

  test('foreign url, empty text and arbitrary text are rejected', () {
    expect(parseInviteQrPayload('https://example.com/invite/$_token'), isNull);
    expect(parseInviteQrPayload(''), isNull);
    expect(parseInviteQrPayload('   '), isNull);
    expect(parseInviteQrPayload('просто текст'), isNull);
    expect(parseInviteQrPayload('qunora://join/abc'), isNull);
    expect(parseInviteQrPayload('https://qunora.pro/invite/abc'), isNull);
  });

  test('a route that already left does not pop again', () {
    final delivery = QrScanDelivery();
    expect(delivery.accept('qunora://join/abc'), isNull);
    expect(delivery.accept(_link), _link);
    delivery.leave();
    expect(delivery.takePop(), isFalse);

    final second = QrScanDelivery();
    expect(second.accept(_link), _link);
    expect(second.takePop(), isTrue);
    expect(second.takePop(), isFalse);
  });

  testWidgets('a failed scan keeps the field and shows the error', (
    tester,
  ) async {
    await _pumpWide(
      tester,
      InvitationsScreen(
        showInviteByCodeBlock: true,
        openQrScan: (_) async => 'https://example.com/not-qunora',
      ),
    );
    await tester.enterText(find.byType(TextField), 'уже введено');
    await tester.tap(find.text('Сканировать QR'));
    await tester.pump();

    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'уже введено',
    );
    expect(find.text('Это не приглашение Qunora'), findsOneWidget);
    expect(find.byType(InvitationsScreen), findsOneWidget);
    expect(find.text('Вступление в группу'), findsNothing);
  });

  testWidgets('scan and manual entry save on the server and do not join', (
    tester,
  ) async {
    _useSession('scanner-user');
    await _pumpWide(
      tester,
      InvitationsScreen(
        invitations: repo,
        showInviteByCodeBlock: true,
        openQrScan: (_) async => _link,
      ),
    );

    await tester.enterText(find.byType(TextField), _link);
    await tester.tap(find.text('Обработать приглашение'));
    await tester.pumpAndSettle();

    expect(repo.resolved, [_token]);
    expect(repo.saved, [_token]);
    expect(repo.accepted, isEmpty);
    expect(find.text('Прогулка'), findsOneWidget);
    expect(find.text('Приглашение добавлено в список.'), findsOneWidget);
    expect(find.text('Вы вступили в группу'), findsNothing);
    expect(find.text('Вступить в группу'), findsOneWidget);

    await tester.tap(find.text('Сканировать QR'));
    await tester.pumpAndSettle();

    expect(repo.resolved, [_token, _token]);
    expect(repo.saved, [_token, _token]);
    expect(repo.accepted, isEmpty);
    expect(find.text('Вы вступили в группу'), findsNothing);
  });

  testWidgets('an invalid link and a server error do not save the invite', (
    tester,
  ) async {
    _useSession('scanner-user');
    await _pumpWide(tester, InvitationsScreen(
      invitations: repo,
      showInviteByCodeBlock: true,
    ));

    await tester.enterText(
      find.byType(TextField),
      'https://example.com/invite/$_token',
    );
    await tester.tap(find.text('Обработать приглашение'));
    await tester.pump();

    expect(repo.resolved, isEmpty);
    expect(repo.saved, isEmpty);
    expect(find.text('Это не приглашение Qunora'), findsOneWidget);
    expect(find.text('Приглашение добавлено в список.'), findsNothing);

    repo.resolveError = const PostgrestException(
      message: 'Приглашение недоступно',
    );
    await tester.enterText(find.byType(TextField), _link);
    await tester.tap(find.text('Обработать приглашение'));
    await tester.pumpAndSettle();

    expect(repo.resolved, [_token]);
    expect(repo.saved, isEmpty);
    expect(repo.rows, isEmpty);
    expect(find.text('Приглашение недоступно'), findsOneWidget);
    expect(find.text('Приглашение добавлено в список.'), findsNothing);
    expect(find.text('Прогулка'), findsNothing);
  });

  testWidgets('a second tap does not start another save', (tester) async {
    _useSession('scanner-user');
    repo.holdResolve = Completer<void>();
    await _pumpWide(tester, InvitationsScreen(
      invitations: repo,
      showInviteByCodeBlock: true,
    ));
    await tester.enterText(find.byType(TextField), _link);

    await tester.tap(find.text('Обработать приглашение'));
    await tester.pump();
    await tester.tap(find.text('Обработать приглашение'));
    await tester.pump();

    expect(repo.resolved, [_token]);
    expect(repo.saved, isEmpty);

    repo.holdResolve!.complete();
    await tester.pumpAndSettle();

    expect(repo.resolved, [_token]);
    expect(repo.saved, [_token]);
    expect(repo.accepted, isEmpty);
  });

  testWidgets('a late response does not update the next session', (
    tester,
  ) async {
    final previousUser = readSessionUserId;
    final previousEpoch = sessionEpoch.value;
    var user = 'session-a';
    readSessionUserId = () => user;
    addTearDown(() {
      readSessionUserId = previousUser;
      sessionEpoch.value = previousEpoch;
    });
    repo.holdResolve = Completer<void>();
    await _pumpWide(tester, InvitationsScreen(
      invitations: repo,
      showInviteByCodeBlock: true,
    ));
    await tester.enterText(find.byType(TextField), _link);
    await tester.tap(find.text('Обработать приглашение'));
    await tester.pump();
    expect(repo.resolved, [_token]);

    user = 'session-b';
    sessionEpoch.value++;
    await tester.pump();
    repo.holdResolve!.complete();
    await tester.pumpAndSettle();

    expect(repo.saved, isEmpty);
    expect(find.text('Приглашение добавлено в список.'), findsNothing);
    expect(find.text('Прогулка'), findsNothing);
    expect(find.text('Нет новых приглашений'), findsOneWidget);
  });

  testWidgets('a failed list refresh can be retried without another save', (
    tester,
  ) async {
    _useSession('scanner-user');
    await _pumpWide(tester, InvitationsScreen(
      invitations: repo,
      showInviteByCodeBlock: true,
    ));
    repo.listError = const PostgrestException(message: 'Сеть недоступна');
    await tester.enterText(find.byType(TextField), _link);
    await tester.tap(find.text('Обработать приглашение'));
    await tester.pumpAndSettle();

    expect(repo.saved, [_token]);
    expect(
      find.text('Приглашение сохранено, но список не обновился.'),
      findsOneWidget,
    );
    expect(find.text('Приглашение добавлено в список.'), findsNothing);
    expect(find.text('Прогулка'), findsNothing);

    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(repo.saved, [_token]);
    expect(find.text('Прогулка'), findsNothing);

    repo.listError = null;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();

    expect(repo.saved, [_token]);
    expect(find.text('Прогулка'), findsOneWidget);
    expect(
      find.text('Приглашение сохранено, но список не обновился.'),
      findsNothing,
    );
  });

  testWidgets('text typed during the request stays in the field', (
    tester,
  ) async {
    _useSession('scanner-user');
    repo.holdSave = Completer<void>();
    await _pumpWide(tester, InvitationsScreen(
      invitations: repo,
      showInviteByCodeBlock: true,
    ));
    await tester.enterText(find.byType(TextField), _link);
    await tester.tap(find.text('Обработать приглашение'));
    await tester.pump();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.enabled, isFalse);
    expect(
      tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Вставить из буфера'),
          )
          .onPressed,
      isNull,
    );
    field.controller!.text = 'новый текст';
    repo.holdSave!.complete();
    await tester.pumpAndSettle();

    expect(repo.saved, [_token]);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'новый текст',
    );
  });

  testWidgets('a save already sent does not update the next session', (
    tester,
  ) async {
    final previousUser = readSessionUserId;
    final previousEpoch = sessionEpoch.value;
    var user = 'session-a';
    readSessionUserId = () => user;
    addTearDown(() {
      readSessionUserId = previousUser;
      sessionEpoch.value = previousEpoch;
    });
    repo.holdSave = Completer<void>();
    await _pumpWide(tester, InvitationsScreen(
      invitations: repo,
      showInviteByCodeBlock: true,
    ));
    await tester.enterText(find.byType(TextField), _link);
    await tester.tap(find.text('Обработать приглашение'));
    await tester.pump();
    expect(repo.saved, [_token]);

    user = 'session-b';
    sessionEpoch.value++;
    await tester.pump();
    repo.holdSave!.complete();
    await tester.pumpAndSettle();

    expect(repo.saved, [_token]);
    expect(find.text('Приглашение добавлено в список.'), findsNothing);
    expect(find.text('Прогулка'), findsNothing);
    expect(find.text('Нет новых приглашений'), findsOneWidget);
  });

  testWidgets('system back during stop does not pop the screen below', (
    tester,
  ) async {
    final gate = Completer<void>();
    final camera = _FakeCamera(stopGate: gate);
    await _pumpWide(
      tester,
      Builder(
        builder: (context) {
          return TextButton(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (context) =>
                      QrScanScreen(createCamera: () => camera),
                ),
              );
            },
            child: const Text('Открыть сканер'),
          );
        },
      ),
    );
    await tester.tap(find.text('Открыть сканер'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Распознать'));
    await tester.pump();
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();

    expect(find.text('Открыть сканер'), findsOneWidget);
    expect(find.text('Сканирование QR'), findsNothing);
    expect(camera.disposed, isTrue);
  });

  testWidgets(
    'a wrong code stays on the scanner and retry replaces the camera',
    (tester) async {
      final cameras = <_FakeCamera>[];
      await _pumpWide(
        tester,
        QrScanScreen(
          createCamera: () {
            final camera = _FakeCamera();
            cameras.add(camera);
            return camera;
          },
        ),
      );
      await tester.tap(find.text('Чужой код'));
      await tester.pumpAndSettle();

      expect(find.text('Распознан не тот код'), findsOneWidget);
      expect(find.text('Сканирование QR'), findsOneWidget);
      await tester.tap(find.text('Повторить'));
      await tester.pump();

      expect(cameras, hasLength(2));
      expect(cameras.first.disposed, isTrue);
      expect(cameras.last.disposed, isFalse);
    },
  );
}

void _useSession(String userId) {
  final previousUser = readSessionUserId;
  readSessionUserId = () => userId;
  addTearDown(() => readSessionUserId = previousUser);
}

Future<void> _pumpWide(WidgetTester tester, Widget home) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(home: home));
  await tester.pump();
}

class _Repo implements GroupInvitationRepository {
  final resolved = <String>[];
  final saved = <String>[];
  final accepted = <String>[];
  final rows = <SavedGroupInvitation>[];
  Completer<void>? holdResolve;
  Completer<void>? holdSave;
  Object? resolveError;
  Object? listError;

  @override
  Future<ResolvedInvitation?> resolve(String token) async {
    resolved.add(token);
    final hold = holdResolve;
    if (hold != null) {
      await hold.future;
    }
    final error = resolveError;
    if (error != null) {
      throw error;
    }
    return ResolvedInvitation(
      invitationId: 'invitation',
      groupId: 'group',
      groupName: 'Прогулка',
      startsAt: DateTime.utc(2026, 6, 1, 10),
      organizerDisplayName: 'Организатор',
    );
  }

  @override
  Future<SavedGroupInvitation?> save(String token) async {
    saved.add(token);
    final hold = holdSave;
    if (hold != null) {
      await hold.future;
    }
    final row = SavedGroupInvitation(
      savedInvitationId: 'saved-${saved.length}',
      invitationId: 'invitation',
      groupId: 'group',
      groupName: 'Прогулка',
      startsAt: DateTime.utc(2026, 6, 1, 10),
      organizerDisplayName: 'Организатор',
      isPending: true,
    );
    rows.add(row);
    return row;
  }

  @override
  Future<List<SavedGroupInvitation>> listSaved() async {
    final error = listError;
    if (error != null) {
      throw error;
    }
    return List<SavedGroupInvitation>.of(rows);
  }

  @override
  Future<AcceptResult?> acceptSaved(String savedInvitationId) async {
    accepted.add(savedInvitationId);
    return const AcceptResult(
      groupId: 'group',
      membershipResult: MembershipResult.joined,
    );
  }

  @override
  Future<AcceptResult?> accept(String token) async {
    accepted.add(token);
    return const AcceptResult(
      groupId: 'group',
      membershipResult: MembershipResult.joined,
    );
  }

  @override
  Future<GroupInvitation?> createOrGet(String groupId) {
    throw UnimplementedError();
  }

  @override
  Future<bool> revoke(String groupId) {
    throw UnimplementedError();
  }

  @override
  Future<int> countUnseen() async => rows.length;

  @override
  Future<int> markSeen() async => 0;

  @override
  Future<void> setMembershipIdentity({
    required String groupId,
    required String displayName,
    required String avatarId,
  }) async {}
}

class _FakeCamera implements QrScanCamera {
  _FakeCamera({this.stopGate});

  final Completer<void>? stopGate;
  var disposed = false;

  @override
  Widget buildPreview({
    required void Function(String? raw) onCode,
    required VoidCallback onRetry,
  }) {
    return Column(
      children: [
        TextButton(
          onPressed: () => onCode(_link),
          child: const Text('Распознать'),
        ),
        TextButton(
          onPressed: () => onCode('qunora://join/abc'),
          child: const Text('Чужой код'),
        ),
        TextButton(onPressed: onRetry, child: const Text('Повторить камеру')),
      ],
    );
  }

  @override
  Future<void> stop() async {
    final gate = stopGate;
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}
