import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:geo_groups/app_link_handler.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_invitation.dart';
import 'package:geo_groups/group_invitation_repository.dart'
    hide GroupInvitation;
import 'package:geo_groups/invite_link.dart';
import 'package:geo_groups/join_group_route.dart';
import 'package:geo_groups/qr_scan_screen.dart';
import 'package:geo_groups/user_profile.dart';

class InvitationsScreen extends StatefulWidget {
  const InvitationsScreen({
    super.key,
    this.invitations,
    this.onInvitationsChanged,
    this.reloadGroups,
    this.openQrScan,
    @visibleForTesting this.showInviteByCodeBlock,
  });

  final GroupInvitationRepository? invitations;
  final Future<void> Function()? onInvitationsChanged;

  /// Подмена камеры в тесте. По умолчанию открывается [QrScanScreen].
  final Future<String?> Function(BuildContext context)? openQrScan;

  /// Загрузка групп текущей сессии после записи членства.
  /// true — список этого пользователя записан.
  final Future<bool> Function()? reloadGroups;

  /// Переопределяет [kShowInviteByCodeBlock] в тестах.
  @visibleForTesting
  final bool? showInviteByCodeBlock;

  @override
  State<InvitationsScreen> createState() => _InvitationsScreenState();
}

/// Отладочный ввод кода приглашения. Логика вступления сохраняется,
/// но интерфейс скрыт от пользователя.
const kShowInviteByCodeBlock = false;

class _InvitationsScreenState extends State<InvitationsScreen> {
  final _payloadController = TextEditingController();
  String? _qrError;
  var _loadingSaved = false;
  var _saved = const <SavedGroupInvitation>[];
  String? _joiningId;
  String? _boundSession;
  var _claimBusy = false;
  var _claimTicket = 0;

  @override
  void initState() {
    super.initState();
    groupFlowRevision.addListener(_onGroupFlowChanged);
    sessionEpoch.addListener(_onSessionEpoch);
    _boundSession = sessionUserId;
    if (widget.invitations != null) {
      _loadingSaved = sessionUserId != null;
      _loadSaved(forUser: sessionUserId);
    }
  }

  @override
  void dispose() {
    groupFlowRevision.removeListener(_onGroupFlowChanged);
    sessionEpoch.removeListener(_onSessionEpoch);
    _payloadController.dispose();
    super.dispose();
  }

  void _onGroupFlowChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  /// Смена UID на открытом экране. Экран подтверждения вступления закрывается.
  void _onSessionEpoch() {
    if (!mounted) {
      return;
    }
    final current = sessionUserId;
    if (current == _boundSession) {
      return;
    }
    _boundSession = current;
    ScaffoldMessenger.of(context).clearSnackBars();
    _claimTicket++;
    _closeJoinConfirmation();
    setState(() {
      _saved = const [];
      _joiningId = null;
      _claimBusy = false;
      _qrError = null;
      _loadingSaved = current != null && widget.invitations != null;
    });
    if (current != null) {
      _loadSaved(forUser: current);
    }
  }

  /// false — список этой сессии не записан в экран.
  Future<bool> _loadSaved({
    bool reportErrors = true,
    String? forUser,
    int? generation,
  }) async {
    final invitations = widget.invitations;
    if (invitations == null) {
      return false;
    }
    final userId = forUser ?? sessionUserId;
    final epoch = generation ?? sessionEpoch.value;
    if (userId == null || !_sameSession(userId, epoch)) {
      return false;
    }
    try {
      final rows = await invitations.listSaved();
      if (!_sameSession(userId, epoch)) {
        return false;
      }
      setState(() {
        _saved = rows;
        _loadingSaved = false;
      });
      return true;
    } on PostgrestException catch (error) {
      if (!_sameSession(userId, epoch)) {
        return false;
      }
      setState(() => _loadingSaved = false);
      if (reportErrors) {
        _showSnackBar(error.message);
      }
      return false;
    } catch (_) {
      if (!_sameSession(userId, epoch)) {
        return false;
      }
      setState(() => _loadingSaved = false);
      return false;
    }
  }

  Future<void> _acceptSaved(SavedGroupInvitation invitation) async {
    final invitations = widget.invitations;
    if (invitations == null || _joiningId != null) {
      return;
    }
    final existing = GroupsStore.instance.groupById(invitation.groupId);
    if (existing != null && existing.currentUserIsActiveMember) {
      _showSnackBar('Вы уже участвуете в этой группе');
      return;
    }

    final preview = _previewGroupForSaved(invitation);
    if (preview.isFinished) {
      _showSnackBar('В эту группу уже нельзя вступить');
      return;
    }

    final joinedAs = sessionUserId;
    final generation = sessionEpoch.value;
    final savedBefore = _saved;
    var listUpdated = true;

    final joined = await _openJoin(
      group: preview,
      onJoin: (name, avatarId) async {
        // Локальный профиль обновляется сразу. После acceptSaved имя и аватар
        // пишутся в memberships через set_membership_identity.
        final userId = joinedAs;
        if (userId != null) {
          try {
            await UserProfileStore.instance.saveProfile(
              UserProfile(
                userId: userId,
                displayName: name,
                avatarId: avatarId,
              ),
            );
          } catch (_) {}
        }
        setState(() => _joiningId = invitation.savedInvitationId);
        try {
          final result = await invitations.acceptSaved(
            invitation.savedInvitationId,
          );
          if (!_sameSession(joinedAs, generation)) {
            _closeJoinConfirmation();
            return InvitationAcceptResult.notPending;
          }
          if (result == null) {
            return InvitationAcceptResult.missingGroup;
          }
          if (result.membershipResult == MembershipResult.alreadyMember) {
            await _reloadGroups();
            if (!_sameSession(joinedAs, generation)) {
              _closeJoinConfirmation();
              return InvitationAcceptResult.notPending;
            }
            await _refreshInvitationViews(joinedAs, generation);
            return InvitationAcceptResult.alreadyMember;
          }
          final trimmedName = name.trim();
          final trimmedAvatar = avatarId.trim();
          if (trimmedName.isNotEmpty && trimmedAvatar.isNotEmpty) {
            try {
              await invitations.setMembershipIdentity(
                groupId: result.groupId,
                displayName: trimmedName,
                avatarId: trimmedAvatar,
              );
            } on PostgrestException catch (error) {
              if (_sameSession(joinedAs, generation)) {
                _showSnackBar(error.message);
              }
            } catch (_) {
              if (_sameSession(joinedAs, generation)) {
                _showSnackBar('Не удалось сохранить имя и аватар');
              }
            }
          }
          if (!_sameSession(joinedAs, generation)) {
            _closeJoinConfirmation();
            return InvitationAcceptResult.notPending;
          }
          try {
            await GroupsStore.instance.reloadGroup(result.groupId);
          } catch (_) {}
          listUpdated = await _reloadGroups();
          if (!_sameSession(joinedAs, generation)) {
            _closeJoinConfirmation();
            return InvitationAcceptResult.notPending;
          }
          await _refreshInvitationViews(joinedAs, generation);
          if (!_sameSession(joinedAs, generation)) {
            _closeJoinConfirmation();
            return InvitationAcceptResult.notPending;
          }
          return InvitationAcceptResult.joined;
        } on PostgrestException catch (error) {
          if (_sameSession(joinedAs, generation)) {
            setState(() => _saved = savedBefore);
            _showSnackBar(error.message);
          }
          rethrow;
        } finally {
          if (_sameSession(joinedAs, generation) && mounted) {
            setState(() => _joiningId = null);
          }
        }
      },
    );

    if (!_sameSession(joinedAs, generation) || !mounted) {
      return;
    }
    if (joined && !listUpdated) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.clearSnackBars();
      _showReloadProblem(joinedAs, generation);
    }
  }

  /// Закрывает экран подтверждения, если он ещё поверх списка приглашений.
  void _closeJoinConfirmation() {
    if (!mounted) {
      return;
    }
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop(false);
    }
  }

  /// Карточка для экрана подтверждения до появления группы в store.
  GeoGroup _previewGroupForSaved(SavedGroupInvitation invitation) {
    return GeoGroup(
      id: invitation.groupId,
      name: invitation.groupName,
      createdAt: invitation.createdAt ?? invitation.startsAt,
      startsAt: invitation.startsAt,
      endsAt: invitation.endsAt,
      members: [
        GroupMember(
          id: invitation.organizerDisplayName,
          name: invitation.organizerDisplayName,
          role: MemberRole.organizer,
          status: MembershipStatus.active,
        ),
      ],
    );
  }

  /// Сессия и её поколение те же, что начали операцию.
  /// Повторный вход того же UID — уже другое поколение.
  bool _sameSession(String? userId, int generation) =>
      mounted && sessionUserId == userId && sessionEpoch.value == generation;

  /// Ошибка списка приглашений или счётчика не отменяет уже принятое приглашение.
  Future<void> _refreshInvitationViews(String? userId, int generation) async {
    if (!_sameSession(userId, generation)) {
      return;
    }
    try {
      await _loadSaved(
        reportErrors: false,
        forUser: userId,
        generation: generation,
      );
    } catch (_) {}
    if (!_sameSession(userId, generation)) {
      return;
    }
    try {
      await widget.onInvitationsChanged?.call();
    } catch (_) {}
  }

  /// true, если загрузчик не задан или список этого пользователя записан.
  /// Ошибка загрузки не отменяет уже сохранённое членство.
  Future<bool> _reloadGroups() async {
    final reload = widget.reloadGroups;
    if (reload == null) {
      return true;
    }
    try {
      return await reload();
    } catch (_) {
      return false;
    }
  }

  Future<void> _retryReload(String? userId, int generation) async {
    if (!_sameSession(userId, generation)) {
      return;
    }
    final listUpdated = await _reloadGroups();
    if (!_sameSession(userId, generation)) {
      return;
    }
    if (listUpdated) {
      _showSnackBar('Список групп обновлён.');
      return;
    }
    _showReloadProblem(userId, generation);
  }

  void _showReloadProblem(String? userId, int generation) {
    _showSnackBar(
      'Вступление сохранено, но список групп не обновился.',
      onRetry: () {
        if (!_sameSession(userId, generation)) {
          return;
        }
        unawaited(_retryReload(userId, generation));
      },
    );
  }

  Future<void> _pastePayload() async {
    String? text;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      text = data?.text?.trim();
    } catch (_) {
      if (!mounted) {
        return;
      }
      _showSnackBar('Не удалось прочитать буфер обмена');
      return;
    }
    if (!mounted) {
      return;
    }
    final pasted = text;
    if (pasted == null || pasted.isEmpty) {
      _showSnackBar('В буфере обмена нет кода приглашения');
      return;
    }
    setState(() {
      _payloadController.text = pasted;
      _qrError = null;
    });
  }

  Future<void> _scanQr() async {
    final server = widget.invitations != null;
    if (server && _claimBusy) {
      return;
    }
    final previous = _payloadController.text;
    final startedAs = sessionUserId;
    final epoch = sessionEpoch.value;
    final ticket = server ? ++_claimTicket : _claimTicket;
    if (server) {
      setState(() => _claimBusy = true);
    }
    try {
      final opener = widget.openQrScan ?? _openQrScanner;
      final raw = await opener(context);
      if (!mounted || raw == null || ticket != _claimTicket) {
        return;
      }
      if (server && !_sameSession(startedAs, epoch)) {
        return;
      }
      final id = parseInviteQrPayload(raw);
      if (id == null) {
        setState(() => _qrError = 'Это не приглашение Qunora');
        return;
      }
      if (_payloadController.text != previous) {
        return;
      }
      final link = parseGroupInvitePayload(raw.trim()) != null
          ? raw.trim()
          : groupInviteUrl(id);
      setState(() {
        _qrError = null;
        _payloadController.text = link;
      });
      await _applyPayload(startedAs, epoch);
    } finally {
      if (server && mounted && ticket == _claimTicket) {
        setState(() => _claimBusy = false);
      }
    }
  }

  Future<String?> _openQrScanner(BuildContext context) {
    return Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (context) => const QrScanScreen()),
    );
  }

  void _showSnackBar(String message, {VoidCallback? onRetry}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        action: onRetry == null
            ? null
            : SnackBarAction(label: 'Повторить', onPressed: onRetry),
      ),
    );
  }

  Future<void> _claimPayload() async {
    if (widget.invitations == null) {
      await _claimLocal();
      return;
    }
    if (_claimBusy) {
      return;
    }
    final startedAs = sessionUserId;
    final epoch = sessionEpoch.value;
    final ticket = ++_claimTicket;
    setState(() => _claimBusy = true);
    try {
      await _applyPayload(startedAs, epoch);
    } finally {
      if (mounted && ticket == _claimTicket) {
        setState(() => _claimBusy = false);
      }
    }
  }

  /// Локальные группы без серверного репозитория. Боевой экран сюда не попадает.
  Future<void> _claimLocal() async {
    final payload = _payloadController.text;
    final inspection = GroupsStore.instance.inspectQrInvitation(payload);
    final group = inspection.group;
    final canConfirm =
        group != null &&
        (inspection.result == QrInviteClaimResult.added ||
            inspection.result == QrInviteClaimResult.alreadyPending);
    if (!canConfirm) {
      setState(() {});
      _showSnackBar(messageForQrInviteClaim(inspection.result));
      return;
    }
    final joined = await _openJoin(
      group: group,
      onJoin: (name, avatarId) {
        return Future.value(
          GroupsStore.instance.joinFromQrPayload(
            payload,
            displayName: name,
            avatarId: avatarId,
          ),
        );
      },
    );
    if (joined && mounted) {
      setState(() => _payloadController.clear());
    }
  }

  Future<void> _applyPayload(String? startedAs, int epoch) async {
    final repository = widget.invitations;
    if (repository == null) {
      await _claimLocal();
      return;
    }
    if (startedAs == null) {
      if (_sameSession(startedAs, epoch)) {
        _showSnackBar(messageForQrInviteClaim(QrInviteClaimResult.unavailable));
      }
      return;
    }
    final submitted = _payloadController.text;
    final token = groupInviteTokenFromText(submitted);
    if (token == null) {
      if (_sameSession(startedAs, epoch)) {
        _showSnackBar(_unrecognizedInviteMessage(submitted));
      }
      return;
    }
    final result = await saveResolvedGroupInvite(
      repository: repository,
      token: token,
      stillCurrent: () => _sameSession(startedAs, epoch),
    );
    if (!_sameSession(startedAs, epoch) ||
        result.status == SavedInviteStatus.stale) {
      return;
    }
    if (!result.isSaved) {
      if (result.message != null) {
        _showSnackBar(result.message!);
      }
      return;
    }
    final listed = await _loadSaved(
      reportErrors: false,
      forUser: startedAs,
      generation: epoch,
    );
    if (!_sameSession(startedAs, epoch)) {
      return;
    }
    if (!listed) {
      _clearSubmittedLink(submitted);
      _showListRefreshProblem(startedAs, epoch);
      return;
    }
    try {
      await widget.onInvitationsChanged?.call();
    } catch (_) {}
    if (!_sameSession(startedAs, epoch)) {
      return;
    }
    _clearSubmittedLink(submitted);
    _showSnackBar('Приглашение добавлено в список.');
  }

  void _clearSubmittedLink(String submitted) {
    if (_payloadController.text != submitted) {
      return;
    }
    setState(() => _payloadController.clear());
  }

  void _showListRefreshProblem(String? userId, int generation) {
    _showSnackBar(
      'Приглашение сохранено, но список не обновился.',
      onRetry: () {
        if (!_sameSession(userId, generation)) {
          return;
        }
        unawaited(_retryInviteList(userId, generation));
      },
    );
  }

  /// Повторяет только загрузку списка. save ещё раз не вызывается.
  Future<void> _retryInviteList(String? userId, int generation) async {
    if (!_sameSession(userId, generation)) {
      return;
    }
    final listed = await _loadSaved(
      reportErrors: false,
      forUser: userId,
      generation: generation,
    );
    if (!_sameSession(userId, generation)) {
      return;
    }
    if (listed) {
      return;
    }
    _showListRefreshProblem(userId, generation);
  }

  String _unrecognizedInviteMessage(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri != null &&
        (isMalformedGroupInviteLink(uri) ||
            parseInviteQrPayload(raw) != null)) {
      return 'Не удалось распознать приглашение';
    }
    return 'Это не приглашение Qunora';
  }

  Future<bool> _openJoin({
    required GeoGroup group,
    required Future<InvitationAcceptResult> Function(
      String name,
      String avatarId,
    )
    onJoin,
  }) {
    return openJoinGroupConfirmation(
      context: context,
      group: group,
      onJoin: onJoin,
    );
  }

  Future<void> _decline(GroupInvitation invitation) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final errorColor = Theme.of(dialogContext).colorScheme.error;
        return AlertDialog(
          title: const Text('Отклонить приглашение?'),
          content: const Text(
            'Вы не станете участником группы и не будете делиться геолокацией.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Отмена'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: TextButton.styleFrom(foregroundColor: errorColor),
              child: const Text('Отклонить'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) {
      return;
    }
    GroupsStore.instance.declineInvitation(invitation);
    setState(() {});
  }

  Future<void> _join(GroupInvitation invitation) async {
    final group = GroupsStore.instance.groupById(invitation.groupId);
    if (group == null || group.isFinished || group.currentUserIsActiveMember) {
      setState(() {});
      return;
    }

    await _openJoin(
      group: group,
      onJoin: (name, avatarId) {
        return Future.value(
          GroupsStore.instance.acceptInvitation(
            invitation,
            displayName: name,
            avatarId: avatarId,
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;
    final localInvitations = GroupsStore.instance.incomingPending;
    final useSaved = widget.invitations != null;

    return Scaffold(
      appBar: AppBar(title: const Text('Приглашения')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Offstage(
              offstage: !(widget.showInviteByCodeBlock ??
                  kShowInviteByCodeBlock),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Получить приглашение по коду',
                    style: textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Вставьте ссылку приглашения или отсканируйте QR-код. '
                    'В группу вы вступите только после подтверждения.',
                    style: textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _payloadController,
                    enabled: !_claimBusy,
                    minLines: 2,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'Данные приглашения',
                      alignLabelWithHint: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (_qrError != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _qrError!,
                      style: textTheme.bodyMedium?.copyWith(
                        color: colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(
                      spacing: 8,
                      children: [
                        TextButton.icon(
                          onPressed: _claimBusy ? null : _pastePayload,
                          icon: const Icon(Icons.content_paste_outlined),
                          label: const Text('Вставить из буфера'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: _claimBusy ? null : _claimPayload,
                    child: const Text('Обработать приглашение'),
                  ),
                ],
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _claimBusy ? null : _scanQr,
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Сканировать QR'),
              ),
            ),
            const SizedBox(height: 24),
            Text('Ожидающие приглашения', style: textTheme.titleMedium),
            const SizedBox(height: 12),
            ..._pendingInvitations(
              textTheme: textTheme,
              colorScheme: colorScheme,
              useSaved: useSaved,
              localInvitations: localInvitations,
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _pendingInvitations({
    required TextTheme textTheme,
    required ColorScheme colorScheme,
    required bool useSaved,
    required List<GroupInvitation> localInvitations,
  }) {
    if (useSaved) {
      if (_loadingSaved && _saved.isEmpty) {
        return const [
          Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          ),
        ];
      }
      if (_saved.isEmpty) {
        return [
          _EmptyInvitations(textTheme: textTheme, colorScheme: colorScheme),
        ];
      }
      return [
        for (var index = 0; index < _saved.length; index++) ...[
          _SavedInvitationCard(
            invitation: _saved[index],
            joining: _joiningId == _saved[index].savedInvitationId,
            enabled: _joiningId == null,
            onJoin: () => _acceptSaved(_saved[index]),
          ),
          if (index != _saved.length - 1) const SizedBox(height: 12),
        ],
      ];
    }
    if (localInvitations.isEmpty) {
      return [
        _EmptyInvitations(textTheme: textTheme, colorScheme: colorScheme),
      ];
    }
    return [
      for (var index = 0; index < localInvitations.length; index++) ...[
        _InvitationCard(
          invitation: localInvitations[index],
          onDecline: () => _decline(localInvitations[index]),
          onJoin: () => _join(localInvitations[index]),
        ),
        if (index != localInvitations.length - 1) const SizedBox(height: 12),
      ],
    ];
  }
}

class _EmptyInvitations extends StatelessWidget {
  const _EmptyInvitations({required this.textTheme, required this.colorScheme});

  final TextTheme textTheme;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        children: [
          Icon(
            Icons.mark_email_unread_outlined,
            size: 48,
            color: colorScheme.primary,
          ),
          const SizedBox(height: 16),
          Text(
            'Нет новых приглашений',
            style: textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            'Здесь появятся приглашения в группы.',
            style: textTheme.bodyLarge,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

class _SavedInvitationCard extends StatelessWidget {
  const _SavedInvitationCard({
    required this.invitation,
    required this.joining,
    required this.enabled,
    required this.onJoin,
  });

  final SavedGroupInvitation invitation;
  final bool joining;
  final bool enabled;
  final VoidCallback onJoin;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;
    final endsAt = invitation.endsAt;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(invitation.groupName, style: textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              'Организатор: ${invitation.organizerDisplayName}',
              style: textTheme.bodyLarge,
            ),
            const SizedBox(height: 4),
            Text(
              endsAt == null
                  ? 'Начнётся ${formatGroupDateTime(invitation.startsAt)}'
                  : 'До ${formatGroupDateTime(endsAt)}',
              style: textTheme.bodyLarge,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: enabled ? onJoin : null,
              child: joining
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colorScheme.onPrimary,
                      ),
                    )
                  : const Text('Вступить в группу'),
            ),
          ],
        ),
      ),
    );
  }
}

class _InvitationCard extends StatelessWidget {
  const _InvitationCard({
    required this.invitation,
    required this.onDecline,
    required this.onJoin,
  });

  final GroupInvitation invitation;
  final VoidCallback onDecline;
  final VoidCallback onJoin;

  String _scheduleLabel(GeoGroup? group) {
    if (group == null) {
      return 'Группа завершена';
    }
    if (group.isFinished) {
      return group.wasCancelledBeforeStart ? 'Отменена' : 'Группа завершена';
    }
    return group.scheduleSummary;
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;
    final group = GroupsStore.instance.groupById(invitation.groupId);
    final ended = group == null || group.isFinished;
    final alreadyMember = group?.currentUserIsActiveMember ?? false;
    final canJoin = group != null && !group.isFinished && !alreadyMember;
    final scheduleLabel = _scheduleLabel(group);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              group?.name ?? 'Группа недоступна',
              style: textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'Организатор: ${invitation.inviterName}',
              style: textTheme.bodyLarge,
            ),
            const SizedBox(height: 4),
            Text(
              invitation.source.incomingLabel,
              style: textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              scheduleLabel,
              style: textTheme.bodyLarge?.copyWith(
                color: ended ? colorScheme.error : null,
                fontWeight: ended ? FontWeight.w600 : null,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: onDecline,
                    child: const Text('Отклонить'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: canJoin ? onJoin : null,
                    child: const Text('Присоединиться'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
