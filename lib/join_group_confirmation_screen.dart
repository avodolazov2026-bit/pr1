import 'dart:async';

import 'package:flutter/material.dart';

import 'package:geo_groups/current_location_provider.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/user_profile.dart';

/// Выбор имени и аватара без вступления и без записи в группу.
class MembershipIdentityChoice {
  const MembershipIdentityChoice({
    required this.displayName,
    required this.avatarId,
  });

  final String displayName;
  final String avatarId;
}

class JoinGroupConfirmationScreen extends StatefulWidget {
  const JoinGroupConfirmationScreen({
    super.key,
    this.group,
    required this.userId,
    required this.fallbackName,
    this.onJoin,
    this.repository,
    this.locationProvider,
    this.initialDisplayName,
    this.initialAvatarId,
    this.title = 'Вступление в группу',
    this.confirmLabel = 'Вступить в группу',
    this.showGroupHeader = true,
    this.requestLocationOnSuccess = true,
    this.resultOnly = false,
  }) : assert(
         resultOnly || (group != null && onJoin != null),
         'group and onJoin are required when resultOnly is false',
       );

  final GeoGroup? group;
  final String userId;
  final String fallbackName;
  final Future<InvitationAcceptResult> Function(String name, String avatarId)?
  onJoin;
  final UserProfileRepository? repository;
  final CurrentLocationProvider? locationProvider;

  /// Если заданы, подставляются вместо (или поверх) профиля после загрузки.
  final String? initialDisplayName;
  final String? initialAvatarId;
  final String title;
  final String confirmLabel;
  final bool showGroupHeader;
  final bool requestLocationOnSuccess;

  /// Только вернуть [MembershipIdentityChoice]; без accept*/RPC и без group.
  final bool resultOnly;

  @override
  State<JoinGroupConfirmationScreen> createState() =>
      _JoinGroupConfirmationScreenState();
}

class _JoinGroupConfirmationScreenState
    extends State<JoinGroupConfirmationScreen> {
  final _nameController = TextEditingController();
  UserProfileRepository get _repository =>
      widget.repository ?? UserProfileStore.instance;

  var _loading = true;
  var _submitting = false;
  var _avatarId = defaultAvatarId;
  var _loadId = 0;
  String? _joinError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(JoinGroupConfirmationScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId ||
        oldWidget.fallbackName != widget.fallbackName ||
        oldWidget.repository != widget.repository) {
      _load();
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_loadId;
    final userId = widget.userId;
    final fallbackName = widget.fallbackName;
    UserProfile profile;
    try {
      profile = await _repository.loadProfile(
        userId: userId,
        fallbackName: fallbackName,
      );
    } catch (_) {
      profile = UserProfile(
        userId: userId,
        displayName: fallbackName,
        avatarId: defaultAvatarId,
      );
    }
    if (!mounted || request != _loadId || userId != widget.userId) {
      return;
    }
    final initialName = widget.initialDisplayName?.trim();
    final initialAvatar = widget.initialAvatarId?.trim();
    _nameController.text =
        initialName != null && initialName.isNotEmpty
        ? initialName
        : profile.displayName;
    setState(() {
      _avatarId = initialAvatar != null && initialAvatar.isNotEmpty
          ? initialAvatar
          : profile.avatarId;
      _loading = false;
      _submitting = false;
    });
  }

  Future<void> _submit() async {
    final name = _nameController.text.trim();
    final avatarId = _avatarId.trim();
    if (name.isEmpty || _submitting || _loading) {
      return;
    }

    if (widget.resultOnly) {
      if (avatarId.isEmpty) {
        return;
      }
      Navigator.of(context).pop(
        MembershipIdentityChoice(displayName: name, avatarId: avatarId),
      );
      return;
    }

    final group = widget.group!;
    final onJoin = widget.onJoin!;
    final blocked = widget.showGroupHeader && group.isFinished;
    if (blocked) {
      return;
    }
    final userId = widget.userId;
    setState(() {
      _submitting = true;
      _joinError = null;
    });
    late final InvitationAcceptResult result;
    try {
      result = await onJoin(name, avatarId);
    } catch (_) {
      if (mounted && userId == widget.userId) {
        setState(() {
          _submitting = false;
          _joinError = 'Не удалось вступить в группу';
        });
      }
      return;
    }
    if (!mounted || userId != widget.userId) {
      return;
    }
    if (result == InvitationAcceptResult.joined) {
      if (widget.requestLocationOnSuccess) {
        final provider = widget.locationProvider ?? DeviceLocationProvider();
        unawaited(_requestLocationAccess(provider));
      }
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _submitting = false;
      _joinError = _messageFor(result);
    });
  }

  Future<void> _requestLocationAccess(CurrentLocationProvider provider) async {
    try {
      await provider.ensurePermissionForJoin();
    } catch (_) {}
  }

  String _messageFor(InvitationAcceptResult result) {
    return switch (result) {
      InvitationAcceptResult.joined => 'Вы вступили в группу',
      InvitationAcceptResult.alreadyMember => 'Вы уже участвуете в этой группе',
      InvitationAcceptResult.groupEnded => 'В эту группу уже нельзя вступить',
      InvitationAcceptResult.missingGroup => 'Группа недоступна',
      InvitationAcceptResult.notPending => 'Приглашение больше не действует',
    };
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;
    final group = widget.resultOnly ? null : widget.group;
    final name = _nameController.text.trim();
    final showHeader = !widget.resultOnly && widget.showGroupHeader;
    final blocked = showHeader && (group?.isFinished ?? false);
    final canConfirm =
        !_loading &&
        !_submitting &&
        name.isNotEmpty &&
        (!widget.resultOnly || _avatarId.trim().isNotEmpty) &&
        !blocked;

    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                children: [
                  if (showHeader && group != null) ...[
                    Text(group.name, style: textTheme.headlineSmall),
                    const SizedBox(height: 8),
                    Text(group.statusBadge, style: textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(group.scheduleSummary, style: textTheme.bodyLarge),
                    if (group.isUpcoming) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Группа ещё не началась. Карта и обмен геопозицией станут доступны после её начала.',
                        style: textTheme.bodyLarge,
                      ),
                    ],
                    const SizedBox(height: 24),
                  ],
                  Center(
                    child: ProfileAvatar(
                      avatarId: _avatarId,
                      displayName: name,
                      radius: 48,
                    ),
                  ),
                  const SizedBox(height: 24),
                  TextField(
                    controller: _nameController,
                    textCapitalization: TextCapitalization.words,
                    decoration: InputDecoration(
                      labelText: 'Имя',
                      errorText: name.isEmpty ? 'Введите имя' : null,
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 24),
                  Text('Аватар', style: textTheme.titleMedium),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final option in profileAvatarOptions)
                        _AvatarChoice(
                          option: option,
                          selected: option.id == _avatarId,
                          displayName: name,
                          onSelected: (avatarId) {
                            setState(() => _avatarId = avatarId);
                          },
                        ),
                    ],
                  ),
                  if (blocked || _joinError != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      blocked
                          ? 'В эту группу уже нельзя вступить'
                          : _joinError!,
                      style: textTheme.bodyMedium?.copyWith(
                        color: colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
      bottomNavigationBar: _loading
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _submitting
                            ? null
                            : () => Navigator.of(context).pop(
                                widget.resultOnly ? null : false,
                              ),
                        child: const Text('Отмена'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: canConfirm ? _submit : null,
                        child: _submitting
                            ? SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: colorScheme.onPrimary,
                                ),
                              )
                            : Text(widget.confirmLabel),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _AvatarChoice extends StatelessWidget {
  const _AvatarChoice({
    required this.option,
    required this.selected,
    required this.displayName,
    required this.onSelected,
  });

  final ProfileAvatarOption option;
  final bool selected;
  final String displayName;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final label = selected
        ? 'Выбран аватар ${option.id}'
        : 'Аватар ${option.id}';
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      onTap: () => onSelected(option.id),
      child: ExcludeSemantics(
        child: InkWell(
          onTap: () => onSelected(option.id),
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 64,
            height: 64,
            child: Stack(
              alignment: Alignment.center,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected
                          ? colorScheme.primary
                          : Colors.transparent,
                      width: 3,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: ProfileAvatar(
                      avatarId: option.id,
                      displayName: displayName,
                      radius: 22,
                    ),
                  ),
                ),
                if (selected)
                  Align(
                    alignment: Alignment.bottomRight,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colorScheme.surface,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.check_circle,
                        size: 18,
                        color: colorScheme.primary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
