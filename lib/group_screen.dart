import 'dart:async';

import 'package:flutter/material.dart';

import 'package:geo_groups/current_location_provider.dart';
import 'package:geo_groups/edit_group_screen.dart';
import 'package:geo_groups/foreground_location_sharing.dart';
import 'package:geo_groups/geo_coordinate.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_map_screen.dart';
import 'package:geo_groups/group_repository.dart';
import 'package:geo_groups/group_invitation_repository.dart';
import 'package:geo_groups/group_status_style.dart';
import 'package:geo_groups/group_status_text.dart';
import 'package:geo_groups/invite_source_sheet.dart';
import 'package:geo_groups/location_repository.dart';
import 'package:geo_groups/map_time_format.dart';
import 'package:geo_groups/member_distance.dart';
import 'package:geo_groups/user_profile.dart';

class GroupScreen extends StatefulWidget {
  const GroupScreen({
    super.key,
    required this.group,
    this.onChanged,
    this.now,
    this.clock,
    this.groups,
    this.locations,
  });

  final GeoGroup group;
  final VoidCallback? onChanged;
  final GroupReadRepository? groups;

  /// Фиксированный момент для подписей «обновлено …». В приложении это текущее время.
  final DateTime? now;

  /// Часы для активности группы и таймера границ. Если null — [DateTime.now].
  final DateTime Function()? clock;

  /// Если не задан, берётся репозиторий из [LocationRepositoryScope] или локальный.
  final LocationRepository? locations;

  @override
  State<GroupScreen> createState() => _GroupScreenState();
}

class _GroupScreenState extends State<GroupScreen> with WidgetsBindingObserver {
  bool _isEnding = false;
  bool _isLeaving = false;

  final Map<String, GroupMemberLocation> _locations = {};
  final Map<String, GroupMemberLocation> _pendingLocations = {};
  StreamSubscription<GroupMemberLocation>? _locationSub;
  StreamSubscription<LocationFix>? _deviceFixes;
  Timer? _scheduleTimer;
  LocationRepository? _watchedRepository;
  String? _watchedGroupId;
  String? _trackedUserId;
  var _locationGeneration = 0;
  var _rosterGeneration = 0;
  var _sharingStartedAttached = false;
  var _trackingActive = false;
  /// После смены UID не подставляем точки из модели группы в пустой кэш.
  var _ignoreGroupSeed = false;
  GeoCoordinate? _devicePosition;
  late final void Function() _sharingStartedListener;

  /// Группа из хранилища, если есть; иначе экземпляр, с которым открыли экран.
  GeoGroup get _displayGroup {
    return GroupsStore.instance.groupById(widget.group.id) ?? widget.group;
  }

  DateTime _now() => widget.clock?.call() ?? widget.now ?? DateTime.now();

  /// Активность для карты/дистанций по [_now], а не по [DateTime.now] внутри модели.
  bool _canUseMapNow(GeoGroup group) {
    final now = _now();
    final endsAt = group.endsAt;
    return group.endedAt == null &&
        !group.endedByOrganizer &&
        !now.isBefore(group.startsAt) &&
        (endsAt == null || now.isBefore(endsAt));
  }

  bool _isUpcomingNow(GeoGroup group) {
    return group.endedAt == null &&
        !group.endedByOrganizer &&
        _now().isBefore(group.startsAt);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sharingStartedListener = _onSharingStarted;
    sessionEpoch.addListener(_onSessionEpoch);
    GroupsStore.instance.addListener(_onGroupsStoreChanged);
    _armScheduleBoundary();
    _reloadRoster();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncLocationTracking();
  }

  @override
  void didUpdateWidget(GroupScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final groupIdChanged = oldWidget.group.id != widget.group.id;
    if (groupIdChanged) {
      _rosterGeneration++;
      _ignoreGroupSeed = false;
    }
    final scheduleChanged =
        oldWidget.group.startsAt != widget.group.startsAt ||
        oldWidget.group.endsAt != widget.group.endsAt ||
        oldWidget.group.endedByOrganizer != widget.group.endedByOrganizer ||
        oldWidget.group.endedAt != widget.group.endedAt;
    final trackingRestart =
        groupIdChanged ||
        oldWidget.locations != widget.locations ||
        scheduleChanged;
    _armScheduleBoundary();
    if (trackingRestart) {
      _syncLocationTracking(force: true);
    } else {
      _absorbPendingLocations();
      _mergeGroupModelLocations();
      _syncLocationTracking();
    }
  }

  @override
  void dispose() {
    sessionEpoch.removeListener(_onSessionEpoch);
    GroupsStore.instance.removeListener(_onGroupsStoreChanged);
    _scheduleTimer?.cancel();
    _scheduleTimer = null;
    _stopLocationTracking();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _armScheduleBoundary();
      _syncLocationTracking();
      _reloadRoster();
    }
  }

  void _onGroupsStoreChanged() {
    if (!mounted) {
      return;
    }
    _absorbPendingLocations();
    _mergeGroupModelLocations();
    _armScheduleBoundary();
    setState(() {});
    _syncLocationTracking();
  }

  void _onSessionEpoch() {
    if (!mounted) {
      return;
    }
    if (sessionUserId == _trackedUserId) {
      return;
    }
    _rosterGeneration++;
    _ignoreGroupSeed = true;
    _pendingLocations.clear();
    if (!_canUseMapNow(_displayGroup)) {
      setState(() {
        _devicePosition = null;
        _locations.clear();
      });
      return;
    }
    // Без seed из модели: очистка видна сразу; pending предыдущей сессии сброшен.
    _startLocationTracking(_repository(), seedFromGroup: false);
    setState(() {});
  }

  /// Состав на экране — тот объект, с которым экран открыли.
  /// Пока его не перечитать, новый участник виден только после перезапуска.
  Future<void> _reloadRoster() async {
    final request = _rosterGeneration;
    final groupId = widget.group.id;
    final userId = sessionUserId;
    try {
      await GroupsStore.instance.reloadGroup(groupId);
    } catch (_) {
      return;
    }
    if (!mounted ||
        request != _rosterGeneration ||
        widget.group.id != groupId ||
        sessionUserId != userId) {
      return;
    }
    _absorbPendingLocations();
    _mergeGroupModelLocations();
    _armScheduleBoundary();
    setState(() {});
    _syncLocationTracking();
  }

  LocationRepository _repository() {
    final explicit = widget.locations;
    if (explicit != null) {
      return explicit;
    }
    return LocationRepositoryScope.maybeOf(context) ??
        const LocalLocationRepository();
  }

  void _armScheduleBoundary() {
    _scheduleTimer?.cancel();
    _scheduleTimer = null;
    final group = _displayGroup;
    final now = _now();
    final active = group.endedAt == null && !group.endedByOrganizer;
    final boundary = now.isBefore(group.startsAt)
        ? group.startsAt
        : group.endsAt;
    if (!active || boundary == null) {
      return;
    }
    var delay = boundary.difference(now);
    if (delay.isNegative || delay == Duration.zero) {
      return;
    }
    if (delay > const Duration(minutes: 1)) {
      delay = const Duration(minutes: 1);
    }
    _scheduleTimer = Timer(delay, () {
      if (!mounted) {
        return;
      }
      setState(() {});
      _syncLocationTracking(force: true);
      _armScheduleBoundary();
    });
  }

  void _syncLocationTracking({bool force = false}) {
    if (!_canUseMapNow(_displayGroup)) {
      _stopLocationTracking();
      return;
    }
    final repository = _repository();
    final groupId = _displayGroup.id;
    final userId = sessionUserId;
    final same =
        !force &&
        _trackingActive &&
        _locationSub != null &&
        _watchedGroupId == groupId &&
        identical(_watchedRepository, repository) &&
        _trackedUserId == userId;
    if (same) {
      _bindDeviceFixes();
      _mergeGroupModelLocations();
      return;
    }
    _startLocationTracking(
      repository,
      seedFromGroup: !_ignoreGroupSeed,
    );
  }

  void _stopLocationTracking() {
    _locationGeneration++;
    _locationSub?.cancel();
    _locationSub = null;
    _stopDeviceFixes();
    if (_sharingStartedAttached) {
      removeSharingStartedListener(_sharingStartedListener);
      _sharingStartedAttached = false;
    }
    _locations.clear();
    _pendingLocations.clear();
    _devicePosition = null;
    _watchedGroupId = null;
    _watchedRepository = null;
    _trackedUserId = null;
    _trackingActive = false;
  }

  void _startLocationTracking(
    LocationRepository repository, {
    required bool seedFromGroup,
  }) {
    _locationGeneration++;
    final generation = _locationGeneration;
    final groupId = _displayGroup.id;
    final userId = sessionUserId;
    final groupChanged = _watchedGroupId != null && _watchedGroupId != groupId;

    _locationSub?.cancel();
    _locationSub = null;
    _stopDeviceFixes();
    _locations.clear();
    _devicePosition = null;
    if (groupChanged) {
      _pendingLocations.clear();
      _ignoreGroupSeed = false;
    }

    if (seedFromGroup && !_ignoreGroupSeed) {
      for (final location in _displayGroup.memberLocations) {
        _locations[location.memberId] = location;
      }
    }
    _absorbPendingLocations();

    _watchedGroupId = groupId;
    _watchedRepository = repository;
    _trackedUserId = userId;
    _trackingActive = true;

    if (!_sharingStartedAttached) {
      addSharingStartedListener(_sharingStartedListener);
      _sharingStartedAttached = true;
    }

    _locationSub = repository
        .watchGroupLocations(groupId)
        .listen(
          (location) => _onLocation(location, generation, groupId, userId),
          onError: (Object _, StackTrace _) {},
        );
    _loadLocations(repository, generation, groupId, userId);
    _bindDeviceFixes();
  }

  Future<void> _loadLocations(
    LocationRepository repository,
    int generation,
    String groupId,
    String? userId,
  ) async {
    final List<GroupMemberLocation> loaded;
    try {
      loaded = await repository.loadGroupLocations(groupId);
    } catch (_) {
      return;
    }
    if (!_locationTrackingCurrent(generation, groupId, userId)) {
      return;
    }
    _applyLoaded(loaded);
  }

  void _onLocation(
    GroupMemberLocation location,
    int generation,
    String groupId,
    String? userId,
  ) {
    if (!_locationTrackingCurrent(generation, groupId, userId)) {
      return;
    }
    if (!_belongsToGroup(location.memberId)) {
      _storePending(location);
      return;
    }
    if (!_isNewerThanStored(location)) {
      return;
    }
    setState(() {
      _locations[location.memberId] = location;
    });
  }

  void _storePending(GroupMemberLocation location) {
    final current = _pendingLocations[location.memberId];
    if (current != null && !location.updatedAt.isAfter(current.updatedAt)) {
      return;
    }
    _pendingLocations[location.memberId] = location;
  }

  /// Событие участника, пришедшее до обновления состава, подхватывается здесь.
  void _absorbPendingLocations() {
    if (_pendingLocations.isEmpty) {
      return;
    }
    final absorbed = <String>[];
    for (final entry in _pendingLocations.entries) {
      if (!_belongsToGroup(entry.key)) {
        continue;
      }
      final location = entry.value;
      if (_isNewerThanStored(location)) {
        _locations[location.memberId] = location;
      }
      absorbed.add(entry.key);
    }
    for (final id in absorbed) {
      _pendingLocations.remove(id);
    }
  }

  /// Более свежие точки из модели группы после старта tracking.
  /// При [_ignoreGroupSeed] пустые слоты из модели не заполняются.
  bool _mergeGroupModelLocations() {
    if (!_trackingActive) {
      return false;
    }
    var changed = false;
    for (final location in _displayGroup.memberLocations) {
      if (!_belongsToGroup(location.memberId)) {
        continue;
      }
      final current = _locations[location.memberId];
      if (current == null) {
        if (_ignoreGroupSeed) {
          continue;
        }
        _locations[location.memberId] = location;
        changed = true;
        continue;
      }
      if (location.updatedAt.isAfter(current.updatedAt)) {
        _locations[location.memberId] = location;
        changed = true;
      }
    }
    return changed;
  }

  /// Снимок не затирает точку, которая уже новее. Равные времена не трогает.
  void _applyLoaded(List<GroupMemberLocation> loaded) {
    var changed = false;
    for (final location in loaded) {
      if (!_belongsToGroup(location.memberId)) {
        _storePending(location);
        continue;
      }
      if (!_isNewerThanStored(location)) {
        continue;
      }
      _locations[location.memberId] = location;
      changed = true;
    }
    if (!changed || !mounted) {
      return;
    }
    setState(() {});
  }

  bool _locationTrackingCurrent(
    int generation,
    String groupId,
    String? userId,
  ) {
    return mounted &&
        _trackingActive &&
        generation == _locationGeneration &&
        _displayGroup.id == groupId &&
        _canUseMapNow(_displayGroup) &&
        sessionUserId == userId;
  }

  bool _belongsToGroup(String memberId) {
    return _displayGroup.members.any((member) => member.id == memberId);
  }

  bool _isNewerThanStored(GroupMemberLocation location) {
    final current = _locations[location.memberId];
    return current == null || location.updatedAt.isAfter(current.updatedAt);
  }

  void _onSharingStarted() {
    if (!mounted || !_canUseMapNow(_displayGroup) || !_trackingActive) {
      return;
    }
    _bindDeviceFixes();
  }

  void _stopDeviceFixes() {
    final previous = _deviceFixes;
    _deviceFixes = null;
    previous?.cancel();
  }

  /// Только fan-out sharing — без provider.watchPositionFixes() и без one-shot.
  void _bindDeviceFixes() {
    final sharing = activeSharingPositionFixes();
    if (sharing == null) {
      return;
    }
    final previous = _deviceFixes;
    _deviceFixes = null;
    previous?.cancel();

    late final StreamSubscription<LocationFix> subscription;
    subscription = sharing.listen(
      _onDeviceFix,
      onError: (Object _, StackTrace _) {},
      onDone: () {
        if (identical(_deviceFixes, subscription)) {
          _deviceFixes = null;
        }
      },
      cancelOnError: false,
    );
    _deviceFixes = subscription;
  }

  void _onDeviceFix(LocationFix fix) {
    if (!mounted || !_canUseMapNow(_displayGroup) || !_trackingActive) {
      return;
    }
    if (!_usableGroupFix(fix)) {
      return;
    }
    setState(() {
      _devicePosition = GeoCoordinate(
        latitude: fix.latitude,
        longitude: fix.longitude,
      );
    });
  }

  /// Пока tracking активен, источник — только [_locations], не widget.group.
  GroupMemberLocation? _storedLocation(String memberId) {
    if (_trackingActive) {
      return _locations[memberId];
    }
    return _displayGroup.memberLocation(memberId);
  }

  GeoCoordinate? _ownCoordinate() {
    final device = _devicePosition;
    if (device != null) {
      return device;
    }
    return _storedLocation(groupActorUserId)?.coordinate;
  }

  String? _distanceTrailing(GroupMember member) {
    if (member.isCurrentUser) {
      return null;
    }
    final own = _ownCoordinate();
    final peer = _storedLocation(member.id);
    if (own == null || peer == null) {
      return '—';
    }
    final meters = geodesicDistanceMeters(
      own.latitude,
      own.longitude,
      peer.coordinate.latitude,
      peer.coordinate.longitude,
    );
    if (meters == null) {
      return '—';
    }
    return formatDistanceMeters(meters) ?? '—';
  }

  Future<void> _confirmLeave(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final errorColor = Theme.of(dialogContext).colorScheme.error;
        return AlertDialog(
          title: const Text('Покинуть группу?'),
          content: const Text(
            'Вы перестанете делиться своей геопозицией с участниками этой группы.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Отмена'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: TextButton.styleFrom(foregroundColor: errorColor),
              child: const Text('Покинуть'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !context.mounted || _isLeaving) {
      return;
    }
    setState(() => _isLeaving = true);
    try {
      final left = await GroupsStore.instance.leaveGroupAsync(widget.group.id);
      if (!left || !context.mounted) {
        return;
      }
      notifySharingTargetsChanged();
      widget.onChanged?.call();
      Navigator.of(context).pop(widget.group.name);
    } on GroupRequestException catch (error) {
      if (!context.mounted) {
        return;
      }
      setState(() {});
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) {
        setState(() => _isLeaving = false);
      }
    }
  }

  Future<void> _confirmEnd() async {
    final upcoming = _isUpcomingNow(_displayGroup);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final errorColor = Theme.of(dialogContext).colorScheme.error;
        return AlertDialog(
          title: Text(upcoming ? 'Отменить группу?' : 'Завершить группу?'),
          content: Text(
            upcoming
                ? 'Группа не начнётся. Приглашения перестанут действовать, а отменённую группу нельзя будет изменить или восстановить.'
                : 'Обмен геолокацией для всех участников будет остановлен. Завершённую группу нельзя будет изменить или восстановить.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Отмена'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: TextButton.styleFrom(foregroundColor: errorColor),
              child: Text(upcoming ? 'Отменить группу' : 'Завершить группу'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted || _isEnding) {
      return;
    }
    setState(() => _isEnding = true);
    try {
      final ended = await GroupsStore.instance.endGroupAsync(widget.group.id);
      if (!ended || !mounted) {
        return;
      }
      notifySharingTargetsChanged();
      widget.onChanged?.call();
      _armScheduleBoundary();
      _syncLocationTracking(force: true);
    } on GroupRequestException catch (error) {
      if (!mounted) {
        return;
      }
      notifySharingTargetsChanged();
      widget.onChanged?.call();
      _armScheduleBoundary();
      _syncLocationTracking(force: true);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) {
        setState(() => _isEnding = false);
      }
    }
  }

  Future<void> _edit() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (context) =>
            EditGroupScreen(group: _displayGroup, groups: widget.groups),
      ),
    );
    if (saved != true || !mounted) {
      return;
    }
    await _reloadRoster();
    if (!mounted) {
      return;
    }
    setState(() {});
    notifySharingTargetsChanged();
    widget.onChanged?.call();
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Изменения сохранены')));
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;
    final group = _displayGroup;
    _absorbPendingLocations();
    _mergeGroupModelLocations();
    final mapAvailable = _canUseMapNow(group);
    final upcoming = _isUpcomingNow(group);
    final canPrepare = !group.isFinished && group.currentUserIsActiveOrganizer;
    final canEdit = canPrepare;
    final canCancel = upcoming && group.currentUserIsActiveOrganizer;
    final canEnd = mapAvailable && group.currentUserIsActiveOrganizer;
    final canLeave =
        mapAvailable &&
        group.currentUserIsActiveMember &&
        !group.currentUserIsActiveOrganizer;
    final participants = _listedMembers(group);
    final invited = group.members
        .where((member) => member.status == MembershipStatus.invited)
        .toList();
    final now = _now();
    final finished =
        group.endedAt != null ||
        group.endedByOrganizer ||
        (group.endsAt != null && !now.isBefore(group.endsAt!));
    final canInvite = !finished && group.currentUserIsActiveMember;

    return Scaffold(
      appBar: AppBar(
        title: Text(group.name),
        actions: [
          if (canEdit)
            IconButton(
              tooltip: 'Редактировать',
              onPressed: _edit,
              icon: const Icon(Icons.edit_outlined),
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            _GroupScheduleBlock(group: group, now: now),
            if (upcoming) ...[
              const SizedBox(height: 12),
              Text(
                'Карта станет доступна после начала группы',
                style: textTheme.bodyLarge,
              ),
            ],
            const SizedBox(height: 24),
            Text('Участники', style: textTheme.titleMedium),
            if (mapAvailable) ...[
              const SizedBox(height: 4),
              Text(
                'Расстояние от вас',
                style: textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 8),
            for (final member in participants)
              _MemberTile(
                member: member,
                trailing: mapAvailable
                    ? _distanceTrailing(member)
                    : (member.role == MemberRole.organizer
                          ? 'Организатор'
                          : 'Участник'),
                lines: mapAvailable && !member.isCurrentUser
                    ? _memberLocationLines(member, now)
                    : const [],
                onTap: !mapAvailable || member.isCurrentUser
                    ? null
                    : () => _openMap(focusMemberId: member.id),
              ),
            if (invited.isNotEmpty) ...[
              const SizedBox(height: 24),
              Text('Приглашены', style: textTheme.titleMedium),
              const SizedBox(height: 8),
              for (final member in invited)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: ProfileAvatar(
                    avatarId: member.displayAvatarId,
                    displayName: member.name,
                    radius: 20,
                  ),
                  title: Text(member.name),
                  trailing: Text(
                    'Ожидает ответа',
                    style: textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: mapAvailable || canCancel || canLeave || canInvite
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (canInvite)
                      OutlinedButton.icon(
                        onPressed: () => showGroupInviteOptions(
                          context: context,
                          group: group,
                          invitations: defaultGroupInvitationRepository(),
                        ),
                        icon: const Icon(Icons.qr_code),
                        label: const Text('Пригласить в группу'),
                      ),
                    if (mapAvailable) ...[
                      if (canInvite) const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: () => _openMap(),
                        icon: const Icon(Icons.map),
                        label: const Text('Открыть карту'),
                      ),
                    ],
                    if (canEnd || canCancel || canLeave) ...[
                      if (mapAvailable || canInvite) const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _isLeaving || _isEnding
                            ? null
                            : canEnd || canCancel
                            ? _confirmEnd
                            : () => _confirmLeave(context),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: colorScheme.error,
                          side: BorderSide(color: colorScheme.error),
                        ),
                        icon: Icon(canLeave ? Icons.logout : Icons.event_busy),
                        label: Text(
                          canCancel
                              ? 'Отменить группу'
                              : canEnd
                              ? 'Завершить группу'
                              : 'Покинуть группу',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            )
          : null,
    );
  }

  List<String> _memberLocationLines(GroupMember member, DateTime now) {
    final location = _storedLocation(member.id);
    if (location == null) {
      return const [];
    }
    return [formatLocationUpdated(location.updatedAt, now: now)];
  }

  Future<void> _openMap({String? focusMemberId}) async {
    final group = _displayGroup;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => GroupMapScreen(
          group: group,
          focusMemberId: focusMemberId,
          locations: widget.locations,
        ),
      ),
    );
    await _reloadRoster();
  }
}

/// Активные участники, включая текущего пользователя.
Iterable<GroupMember> _listedMembers(GeoGroup group) {
  return group.members.where(
    (member) => member.status == MembershipStatus.active,
  );
}

bool _usableGroupFix(LocationFix fix) {
  return fix.latitude.isFinite &&
      fix.longitude.isFinite &&
      fix.accuracyMeters.isFinite &&
      fix.accuracyMeters >= 0 &&
      fix.latitude >= -90 &&
      fix.latitude <= 90 &&
      fix.longitude >= -180 &&
      fix.longitude <= 180;
}

class _MemberTile extends StatelessWidget {
  const _MemberTile({
    required this.member,
    required this.lines,
    this.trailing,
    this.onTap,
  });

  final GroupMember member;
  final List<String> lines;
  final String? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    final organizer = member.role == MemberRole.organizer;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      isThreeLine: lines.length > 1,
      onTap: onTap,
      leading: ProfileAvatar(
        avatarId: member.displayAvatarId,
        displayName: member.name,
        radius: 20,
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              member.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (organizer) ...[
            const SizedBox(width: 6),
            Semantics(
              label: 'Организатор',
              child: const ExcludeSemantics(child: _OrganizerBadge()),
            ),
          ],
        ],
      ),
      trailing: trailing == null
          ? null
          : Text(
              trailing!,
              style: textTheme.bodyMedium?.copyWith(color: color),
            ),
      subtitle: lines.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final line in lines)
                  Text(
                    line,
                    style: textTheme.bodyMedium?.copyWith(color: color),
                  ),
              ],
            ),
    );
  }
}

/// Tertiary-круг со звездой, как значок организатора на карте.
class _OrganizerBadge extends StatelessWidget {
  const _OrganizerBadge();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colorScheme.tertiary,
        shape: BoxShape.circle,
        border: Border.fromBorderSide(
          BorderSide(color: colorScheme.surface, width: 1.5),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Icon(Icons.star, size: 12, color: colorScheme.onTertiary),
      ),
    );
  }
}

class _GroupScheduleBlock extends StatelessWidget {
  const _GroupScheduleBlock({required this.group, required this.now});

  final GeoGroup group;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;
    final endsAt = group.endsAt;
    final statusLine = groupStatusLine(group, now);
    final endingSoon = statusLine.startsWith('Заканчивается');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Расписание', style: textTheme.titleMedium),
        const SizedBox(height: 12),
        _ScheduleLine(
          label: 'Начало',
          value: formatGroupSchedulePoint(group.startsAt),
        ),
        const SizedBox(height: 8),
        _ScheduleLine(
          label: 'Окончание',
          value: endsAt == null
              ? groupScheduleOpenEnded
              : formatGroupSchedulePoint(endsAt),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            SizedBox(
              width: 108,
              child: Text(
                'Статус',
                style: textTheme.bodyLarge?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Flexible(child: GroupStatusBadge(group: group)),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          statusLine,
          style: textTheme.bodyMedium?.copyWith(
            color: endingSoon
                ? colorScheme.tertiary
                : colorScheme.onSurfaceVariant,
          ),
        ),
        if (group.scheduleStatus == GroupScheduleStatus.finished) ...[
          const SizedBox(height: 12),
          Text(
            group.scheduleSummary,
            style: textTheme.bodyLarge?.copyWith(
              color: colorScheme.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }
}

class _ScheduleLine extends StatelessWidget {
  const _ScheduleLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 108,
          child: Text(
            label,
            style: textTheme.bodyLarge?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(child: Text(value, style: textTheme.bodyLarge)),
      ],
    );
  }
}
