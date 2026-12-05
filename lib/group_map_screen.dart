import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'dart:async';

import 'package:geo_groups/current_location_provider.dart';
import 'package:geo_groups/foreground_location_sharing.dart';
import 'package:geo_groups/geo_coordinate.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/location_repository.dart';
import 'package:geo_groups/map_time_format.dart';
import 'package:geo_groups/member_distance.dart';

class GroupMapScreen extends StatefulWidget {
  const GroupMapScreen({
    super.key,
    required this.group,
    this.locationProvider,
    this.locations,
    this.focusMemberId,
  });

  final GeoGroup group;
  final CurrentLocationProvider? locationProvider;

  /// Если не задан, берётся репозиторий из [LocationRepositoryScope] или локальный.
  final LocationRepository? locations;

  /// Участник, на которого нужно центрировать карту при открытии.
  final String? focusMemberId;

  @override
  State<GroupMapScreen> createState() => _GroupMapScreenState();
}

class _GroupMapScreenState extends State<GroupMapScreen> {
  late GeoGroup _group;
  late final String? _focusMemberId;
  StreamSubscription<GroupMemberLocation>? _locations;
  GeoGroup? _watchedGroup;
  LocationRepository? _watchedRepository;
  var _generation = 0;

  @override
  void initState() {
    super.initState();
    _group = widget.group;
    _focusMemberId = widget.focusMemberId;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _watchLocations();
  }

  @override
  void didUpdateWidget(GroupMapScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.group, widget.group)) {
      _group = widget.group;
    }
    if (!identical(oldWidget.group, widget.group) ||
        oldWidget.locations != widget.locations) {
      _watchLocations(force: true);
    }
  }

  @override
  void dispose() {
    _generation++;
    _stopWatching();
    super.dispose();
  }

  LocationRepository _repository() {
    final explicit = widget.locations;
    if (explicit != null) {
      return explicit;
    }
    return LocationRepositoryScope.maybeOf(context) ??
        const LocalLocationRepository();
  }

  /// Подписка и снимок запускаются только для карты, которой можно пользоваться.
  void _watchLocations({bool force = false}) {
    final repository = _repository();
    if (!widget.group.canUseMap) {
      _generation++;
      _stopWatching();
      _watchedGroup = null;
      _watchedRepository = null;
      return;
    }
    final sameSource =
        identical(_watchedGroup, widget.group) &&
        identical(_watchedRepository, repository);
    if (!force && sameSource && _locations != null) {
      return;
    }
    _generation++;
    final generation = _generation;
    _stopWatching();
    _watchedGroup = widget.group;
    _watchedRepository = repository;
    _group = widget.group;
    _locations = repository
        .watchGroupLocations(widget.group.id)
        .listen(
          (location) => _onLocation(location, generation),
          onError: (Object _, StackTrace _) {},
        );
    _loadLocations(repository, generation);
  }

  Future<void> _loadLocations(
    LocationRepository repository,
    int generation,
  ) async {
    final List<GroupMemberLocation> loaded;
    try {
      loaded = await repository.loadGroupLocations(widget.group.id);
    } catch (_) {
      return;
    }
    if (!mounted || generation != _generation) {
      return;
    }
    _applyLoaded(loaded);
  }

  void _onLocation(GroupMemberLocation location, int generation) {
    if (!mounted || generation != _generation) {
      return;
    }
    if (!_belongsToGroup(location)) {
      return;
    }
    if (!_isNewer(location)) {
      return;
    }
    final next = _copyGroup(_group);
    next.updateMemberLocation(location);
    setState(() => _group = next);
  }

  /// Снимок не затирает точку, которая уже новее. Равные времена не трогает.
  void _applyLoaded(List<GroupMemberLocation> loaded) {
    final next = _copyGroup(_group);
    var changed = false;
    for (final location in loaded) {
      if (!next.members.any((member) => member.id == location.memberId)) {
        continue;
      }
      final current = next.memberLocation(location.memberId);
      if (current != null && !location.updatedAt.isAfter(current.updatedAt)) {
        continue;
      }
      next.updateMemberLocation(location);
      changed = true;
    }
    if (!changed || !mounted) {
      return;
    }
    setState(() => _group = next);
  }

  bool _belongsToGroup(GroupMemberLocation location) {
    return _group.members.any((member) => member.id == location.memberId);
  }

  bool _isNewer(GroupMemberLocation location) {
    final current = _group.memberLocation(location.memberId);
    return current == null || location.updatedAt.isAfter(current.updatedAt);
  }

  void _stopWatching() {
    _locations?.cancel();
    _locations = null;
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final group = _group;

    return Scaffold(
      appBar: AppBar(title: const Text('Карта группы')),
      body: group.canUseMap
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                  child: Text(
                    'Группа: «${group.name}»',
                    style: textTheme.titleMedium,
                  ),
                ),
                Expanded(
                  child: _MemberMap(
                    group: group,
                    locationProvider: widget.locationProvider,
                    focusMemberId: _focusMemberId,
                  ),
                ),
              ],
            )
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Карта доступна только в активной группе.',
                  style: textTheme.bodyLarge,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
    );
  }
}

GeoGroup _copyGroup(GeoGroup source) {
  final copy = GeoGroup(
    id: source.id,
    name: source.name,
    createdAt: source.createdAt,
    startsAt: source.startsAt,
    endsAt: source.endsAt,
    createdByUserId: source.createdByUserId,
    qrInviteToken: source.qrInviteToken,
    members: List<GroupMember>.of(source.members),
    memberLocations: source.memberLocations,
  );
  copy.endedByOrganizer = source.endedByOrganizer;
  copy.endedAt = source.endedAt;
  return copy;
}

class _MemberMap extends StatefulWidget {
  const _MemberMap({
    required this.group,
    required this.locationProvider,
    this.focusMemberId,
  });

  final GeoGroup group;
  final CurrentLocationProvider? locationProvider;
  final String? focusMemberId;

  @override
  State<_MemberMap> createState() => _MemberMapState();
}

class _VisibleMember {
  const _VisibleMember({
    required this.member,
    required this.location,
    required this.point,
  });

  final GroupMember member;
  final GroupMemberLocation location;
  final LatLng point;
}

class _MemberMapState extends State<_MemberMap> {
  final MapController _mapController = MapController();
  String? _selectedMemberId;
  GeoCoordinate? _devicePosition;
  DateTime? _deviceReadAt;
  int _locationRequest = 0;
  StreamSubscription<LocationFix>? _deviceFixes;
  String? _trackedUserId;
  var _streamHasUpdated = false;
  var _initialCameraConsumed = false;
  var _accessReady = false;
  var _mapReady = false;
  var _focusCentered = false;
  var _focusScheduled = false;
  late final String? _focusMemberId;
  late final void Function() _sharingStartedListener;

  @override
  void initState() {
    super.initState();
    _focusMemberId = widget.focusMemberId;
    _sharingStartedListener = _onSharingStarted;
    addSharingStartedListener(_sharingStartedListener);
    sessionEpoch.addListener(_onSessionEpoch);
    _startDeviceTracking();
  }

  @override
  void didUpdateWidget(_MemberMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final userId = sessionUserId;
    if (oldWidget.group.id != widget.group.id || userId != _trackedUserId) {
      _resetDeviceTracking();
      _startDeviceTracking();
    }
  }

  @override
  void dispose() {
    _locationRequest++;
    sessionEpoch.removeListener(_onSessionEpoch);
    removeSharingStartedListener(_sharingStartedListener);
    _stopDeviceFixes();
    _mapController.dispose();
    super.dispose();
  }

  /// Смена UID через [sessionEpoch] без перестроения родителя.
  void _onSessionEpoch() {
    if (!mounted) {
      return;
    }
    final userId = sessionUserId;
    if (userId == _trackedUserId) {
      return;
    }
    setState(_resetDeviceTracking);
    _startDeviceTracking();
  }

  void _resetDeviceTracking() {
    _stopDeviceFixes();
    _devicePosition = null;
    _deviceReadAt = null;
    _trackedUserId = null;
    _streamHasUpdated = false;
    _initialCameraConsumed = false;
    _accessReady = false;
  }

  void _stopDeviceFixes() {
    final previous = _deviceFixes;
    _deviceFixes = null;
    previous?.cancel();
  }

  bool _deviceTrackingCurrent(int request, String groupId, String? userId) {
    return mounted &&
        request == _locationRequest &&
        widget.group.id == groupId &&
        sessionUserId == userId;
  }

  void _onSharingStarted() {
    if (!mounted || !_accessReady) {
      return;
    }
    final request = _locationRequest;
    final groupId = widget.group.id;
    final userId = _trackedUserId;
    if (!_deviceTrackingCurrent(request, groupId, userId)) {
      return;
    }
    notifySharingTargetsChanged();
    _bindSharingFixStream(request, groupId, userId);
  }

  Future<void> _startDeviceTracking() async {
    final request = ++_locationRequest;
    final groupId = widget.group.id;
    final userId = sessionUserId;
    _trackedUserId = userId;
    final provider = widget.locationProvider ?? DeviceLocationProvider();
    _streamHasUpdated = false;
    _initialCameraConsumed = false;
    _accessReady = false;
    _stopDeviceFixes();

    LocationAccess access;
    try {
      access = await provider.ensurePermissionForJoin();
    } catch (_) {
      return;
    }
    if (!_deviceTrackingCurrent(request, groupId, userId)) {
      return;
    }
    if (access != LocationAccess.granted &&
        access != LocationAccess.whileInUse) {
      return;
    }
    _accessReady = true;

    // Будит sharing, в т.ч. если _evaluate уже шёл (_retryAfterOpen).
    notifySharingTargetsChanged();
    // Только fan-out sharing — без provider.watchPositionFixes().
    _bindSharingFixStream(request, groupId, userId);

    GeoCoordinate? position;
    try {
      position = await provider.currentPosition();
    } catch (_) {
      position = null;
    }
    if (!_deviceTrackingCurrent(request, groupId, userId) || position == null) {
      return;
    }
    if (_streamHasUpdated) {
      return;
    }
    _applyDevicePosition(
      position,
      readAt: DateTime.now(),
      request: request,
      groupId: groupId,
      userId: userId,
      allowCamera: !_initialCameraConsumed,
    );
  }

  /// Подписка только на fan-out. Нет sharing — ждём [addSharingStartedListener].
  /// Новый [start] всегда сменяет подписку; запоздалый onDone старого потока
  /// не трогает уже созданную новую.
  void _bindSharingFixStream(int request, String groupId, String? userId) {
    final sharing = activeSharingPositionFixes();
    if (sharing == null) {
      return;
    }
    final previous = _deviceFixes;
    _deviceFixes = null;
    previous?.cancel();

    late final StreamSubscription<LocationFix> subscription;
    subscription = sharing.listen(
      (fix) => _onDeviceFix(fix, request, groupId, userId),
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

  void _onDeviceFix(
    LocationFix fix,
    int request,
    String groupId,
    String? userId,
  ) {
    if (!_deviceTrackingCurrent(request, groupId, userId)) {
      return;
    }
    if (!_usableMapFix(fix)) {
      return;
    }
    _streamHasUpdated = true;
    _applyDevicePosition(
      GeoCoordinate(latitude: fix.latitude, longitude: fix.longitude),
      readAt: fix.capturedAt,
      request: request,
      groupId: groupId,
      userId: userId,
      allowCamera: !_initialCameraConsumed,
    );
  }

  void _applyDevicePosition(
    GeoCoordinate position, {
    required DateTime readAt,
    required int request,
    required String groupId,
    required String? userId,
    required bool allowCamera,
  }) {
    if (!_deviceTrackingCurrent(request, groupId, userId)) {
      return;
    }
    var update = DeviceCameraUpdate.keep;
    if (allowCamera) {
      _initialCameraConsumed = true;
      update = cameraUpdateForDevicePosition(
        otherParticipantVisible: _otherParticipantVisible(),
      );
    }
    setState(() {
      _devicePosition = position;
      _deviceReadAt = readAt;
    });
    if (update != DeviceCameraUpdate.moveToDevice) {
      return;
    }
    final point = LatLng(position.latitude, position.longitude);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_deviceTrackingCurrent(request, groupId, userId)) {
        return;
      }
      _mapController.move(point, 13);
    });
  }

  bool _otherParticipantVisible() {
    for (final location in widget.group.memberLocations) {
      GroupMember? member;
      for (final candidate in widget.group.members) {
        if (candidate.id == location.memberId) {
          member = candidate;
          break;
        }
      }
      if (member != null &&
          member.status == MembershipStatus.active &&
          !member.isCurrentUser) {
        return true;
      }
    }
    return false;
  }

  void _toggleMember(String memberId) {
    setState(() {
      _selectedMemberId = _selectedMemberId == memberId ? null : memberId;
    });
  }

  void _clearSelection() {
    if (_selectedMemberId == null) {
      return;
    }
    setState(() => _selectedMemberId = null);
  }

  List<_VisibleMember> _visibleMembers() {
    final visible = <_VisibleMember>[];
    for (final location in widget.group.memberLocations) {
      GroupMember? member;
      for (final candidate in widget.group.members) {
        if (candidate.id == location.memberId) {
          member = candidate;
          break;
        }
      }
      if (member == null || member.status != MembershipStatus.active) {
        continue;
      }
      visible.add(
        _VisibleMember(
          member: member,
          location: location,
          point: LatLng(
            location.coordinate.latitude,
            location.coordinate.longitude,
          ),
        ),
      );
    }
    return _withDevicePosition(visible);
  }

  List<_VisibleMember> _withDevicePosition(List<_VisibleMember> visible) {
    final device = _devicePosition;
    final readAt = _deviceReadAt;
    if (device == null || readAt == null) {
      return visible;
    }
    GroupMember? current;
    for (final member in widget.group.members) {
      if (member.isCurrentUser && member.status == MembershipStatus.active) {
        current = member;
        break;
      }
    }
    if (current == null) {
      return visible;
    }
    final overlay = _VisibleMember(
      member: current,
      location: GroupMemberLocation(
        memberId: current.id,
        coordinate: device,
        updatedAt: readAt,
      ),
      point: LatLng(device.latitude, device.longitude),
    );
    final index = visible.indexWhere((item) => item.member.id == current!.id);
    if (index >= 0) {
      visible[index] = overlay;
    } else {
      visible.add(overlay);
    }
    return visible;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visible = _visibleMembers();
    final selectedId = _selectedMemberId;
    final selectionVisible =
        selectedId != null &&
        visible.any((item) => item.member.id == selectedId);
    if (selectedId != null && !selectionVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _selectedMemberId == null) {
          return;
        }
        final stillVisible = _visibleMembers().any(
          (item) => item.member.id == _selectedMemberId,
        );
        if (stillVisible) {
          return;
        }
        setState(() => _selectedMemberId = null);
      });
    }
    _VisibleMember? selected;
    for (final item in visible) {
      if (item.member.id == _selectedMemberId) {
        selected = item;
        break;
      }
    }
    final points = [for (final item in visible) item.point];
    final shown = _withoutStackedMarkers(visible);
    final markers = [
      for (final item in shown)
        _memberMarker(item, selected: item.member.id == selected?.member.id),
    ];
    _scheduleFocusCentering(visible);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Stack(
            children: [
              FlutterMap(
                mapController: _mapController,
                options: _optionsFor(points),
                children: [
                  TileLayer(
                    urlTemplate:
                        'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.example.geo_groups',
                  ),
                  MarkerLayer(markers: markers),
                  const SimpleAttributionWidget(
                    source: Text('OpenStreetMap contributors'),
                  ),
                ],
              ),
              if (visible.isNotEmpty)
                SafeArea(
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Material(
                        elevation: 2,
                        shape: const CircleBorder(),
                        clipBehavior: Clip.antiAlias,
                        color: theme.colorScheme.surface,
                        child: IconButton(
                          tooltip: 'Показать всех участников',
                          onPressed: _showAllVisibleMembers,
                          icon: const Icon(
                            Icons.fit_screen,
                            semanticLabel: 'Показать всех участников',
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
            child: selected == null
                ? Text(
                    markers.isEmpty
                        ? 'Нет актуальных позиций участников'
                        : _mapParticipantsText(markers.length),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        selected.member.name,
                        style: theme.textTheme.titleMedium,
                      ),
                      Text(
                        'Обновлено: ${formatUpdatedAgo(selected.location.updatedAt)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        _selectionDistanceLabel(selected, visible),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }

  GeoCoordinate? _ownCoordinate(List<_VisibleMember> visible) {
    final device = _devicePosition;
    if (device != null) {
      return device;
    }
    for (final item in visible) {
      if (item.member.isCurrentUser) {
        return item.location.coordinate;
      }
    }
    return null;
  }

  String _selectionDistanceLabel(
    _VisibleMember selected,
    List<_VisibleMember> visible,
  ) {
    if (selected.member.isCurrentUser) {
      return '—';
    }
    final own = _ownCoordinate(visible);
    if (own == null) {
      return '—';
    }
    final meters = geodesicDistanceMeters(
      own.latitude,
      own.longitude,
      selected.location.coordinate.latitude,
      selected.location.coordinate.longitude,
    );
    if (meters == null) {
      return '—';
    }
    return formatDistanceMeters(meters) ?? '—';
  }

  void _onMapReady() {
    _mapReady = true;
    _scheduleFocusCentering(_visibleMembers());
  }

  void _scheduleFocusCentering(List<_VisibleMember> visible) {
    if (_focusCentered ||
        _focusScheduled ||
        !_mapReady ||
        _focusMemberId == null) {
      return;
    }
    _VisibleMember? target;
    for (final item in visible) {
      if (item.member.id == _focusMemberId) {
        target = item;
        break;
      }
    }
    if (target == null) {
      return;
    }
    final point = target.point;
    final memberId = target.member.id;
    _focusScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _focusCentered) {
        return;
      }
      try {
        _mapController.move(point, _mapController.camera.zoom);
      } catch (_) {
        _focusScheduled = false;
        return;
      }
      _focusCentered = true;
      setState(() => _selectedMemberId = memberId);
    });
  }

  MapOptions _optionsFor(List<LatLng> points) {
    points = _uniquePoints(points);
    if (points.isEmpty) {
      return MapOptions(
        initialCenter: const LatLng(0, 0),
        initialZoom: 2,
        onMapReady: _onMapReady,
        onTap: (_, _) => _clearSelection(),
      );
    }
    if (points.length == 1) {
      return MapOptions(
        initialCenter: points.single,
        initialZoom: 13,
        onMapReady: _onMapReady,
        onTap: (_, _) => _clearSelection(),
      );
    }
    return MapOptions(
      initialCameraFit: CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(points),
        padding: const EdgeInsets.all(48),
      ),
      onMapReady: _onMapReady,
      onTap: (_, _) => _clearSelection(),
    );
  }

  Marker _memberMarker(_VisibleMember item, {required bool selected}) {
    final organizer = item.member.role == MemberRole.organizer;
    final currentUser = item.member.isCurrentUser;
    final iconSize = selected ? 56.0 : 44.0;
    final pinExtent = iconSize + (organizer ? 12 : 4);
    final name = item.member.displayName;
    final scheme = Theme.of(context).colorScheme;
    const labelMaxWidth = 120.0;
    const labelGap = 2.0;
    const labelBlockHeight = 20.0;
    final width = pinExtent > labelMaxWidth ? pinExtent : labelMaxWidth;
    final height = pinExtent + labelGap + labelBlockHeight;
    return Marker(
      key: ValueKey(item.member.id),
      point: item.point,
      width: width,
      height: height,
      alignment: Marker.computePixelAlignment(
        width: width,
        height: height,
        left: width / 2,
        top: pinExtent,
      ),
      child: GestureDetector(
        onTap: () => _toggleMember(item.member.id),
        behavior: HitTestBehavior.opaque,
        child: Tooltip(
          message: name,
          child: Semantics(
            label: _markerLabel(item.member),
            child: SizedBox(
              width: width,
              height: height,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    top: 0,
                    left: (width - pinExtent) / 2,
                    width: pinExtent,
                    height: pinExtent,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: Icon(
                            Icons.location_on,
                            color: _pinColor(item.member, scheme),
                            size: iconSize,
                            shadows: _pinShadows(
                              scheme: scheme,
                              outlined: currentUser || selected,
                              selected: selected,
                            ),
                          ),
                        ),
                        if (organizer)
                          Positioned(
                            top: 0,
                            right: 0,
                            child: _OrganizerBadge(),
                          ),
                      ],
                    ),
                  ),
                  Positioned(
                    top: pinExtent + labelGap,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: labelMaxWidth,
                        ),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: scheme.surface.withValues(alpha: 0.85),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            ),
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showAllVisibleMembers() {
    final points = _uniquePoints([
      for (final item in _visibleMembers()) item.point,
    ]);
    if (points.isEmpty) {
      return;
    }
    if (points.length == 1) {
      _mapController.move(points.single, 13);
      return;
    }
    _mapController.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(points),
        padding: const EdgeInsets.all(48),
      ),
    );
  }
}

List<LatLng> _uniquePoints(List<LatLng> points) {
  final unique = <(double, double), LatLng>{};
  for (final point in points) {
    unique.putIfAbsent((point.latitude, point.longitude), () => point);
  }
  return unique.values.toList();
}

List<_VisibleMember> _withoutStackedMarkers(List<_VisibleMember> visible) {
  int priority(_VisibleMember item) {
    if (item.member.isCurrentUser) {
      return 0;
    }
    if (item.member.role == MemberRole.organizer) {
      return 1;
    }
    return 2;
  }

  final kept = <(double, double), _VisibleMember>{};
  for (final item in visible) {
    final key = (item.point.latitude, item.point.longitude);
    final current = kept[key];
    if (current == null || priority(item) < priority(current)) {
      kept[key] = item;
    }
  }
  return [
    for (final item in visible)
      if (identical(kept[(item.point.latitude, item.point.longitude)], item))
        item,
  ];
}

String _markerLabel(GroupMember member) {
  final organizer = member.role == MemberRole.organizer;
  if (member.isCurrentUser && organizer) {
    return 'Ваше местоположение, организатор';
  }
  if (member.isCurrentUser) {
    return 'Ваше местоположение';
  }
  if (organizer) {
    return 'Позиция организатора: ${member.name}';
  }
  return 'Позиция участника: ${member.name}';
}

Color _pinColor(GroupMember member, ColorScheme scheme) {
  if (member.isCurrentUser) {
    return scheme.primary;
  }
  if (member.role == MemberRole.organizer) {
    return scheme.tertiary;
  }
  return scheme.secondary;
}

List<Shadow> _pinShadows({
  required ColorScheme scheme,
  required bool outlined,
  required bool selected,
}) {
  const spread = 1.4;
  return [
    if (outlined) ...[
      for (final offset in const [
        Offset(-spread, 0),
        Offset(spread, 0),
        Offset(0, -spread),
        Offset(0, spread),
        Offset(-spread, -spread),
        Offset(spread, -spread),
        Offset(-spread, spread),
        Offset(spread, spread),
      ])
        Shadow(color: scheme.surface, offset: offset),
    ],
    if (selected)
      Shadow(
        color: scheme.onSurface.withValues(alpha: 0.54),
        blurRadius: 6,
        offset: const Offset(0, 2),
      ),
  ];
}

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

/// Как сдвинуть камеру, когда пришла позиция устройства.
enum DeviceCameraUpdate { moveToDevice, keep }

DeviceCameraUpdate cameraUpdateForDevicePosition({
  required bool otherParticipantVisible,
}) {
  if (otherParticipantVisible) {
    return DeviceCameraUpdate.keep;
  }
  return DeviceCameraUpdate.moveToDevice;
}

String _mapParticipantsText(int count) {
  final lastTwo = count % 100;
  final last = count % 10;
  final word = lastTwo >= 11 && lastTwo <= 14
      ? 'участников'
      : switch (last) {
          1 => 'участник',
          2 || 3 || 4 => 'участника',
          _ => 'участников',
        };
  return 'На карте: $count $word';
}

bool _usableMapFix(LocationFix fix) {
  return fix.latitude.isFinite &&
      fix.longitude.isFinite &&
      fix.accuracyMeters.isFinite &&
      fix.accuracyMeters >= 0 &&
      fix.latitude >= -90 &&
      fix.latitude <= 90 &&
      fix.longitude >= -180 &&
      fix.longitude <= 180;
}
