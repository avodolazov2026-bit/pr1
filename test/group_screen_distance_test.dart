import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_groups/current_location_provider.dart';
import 'package:geo_groups/foreground_location_sharing.dart';
import 'package:geo_groups/geo_coordinate.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_map_screen.dart';
import 'package:geo_groups/group_screen.dart';
import 'package:geo_groups/location_repository.dart';
import 'package:geo_groups/location_sharing_coordinator.dart';
import 'package:geo_groups/location_sharing_service.dart';
import 'package:geo_groups/member_distance.dart';

import 'fake_location_device.dart';

void _ensureTallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUp(() {
    readSessionUserId = () => 'fixture-user';
  });

  testWidgets('an active member shows distance and update time', (
    tester,
  ) async {
    final now = DateTime.now();
    final group = _activeGroup(
      now: now,
      locations: [
        _location(sessionUserId!, 55.75, 37.62, now),
        _location(
          'maria',
          55.753,
          37.62,
          now.subtract(const Duration(minutes: 5)),
        ),
      ],
    );
    final meters = geodesicDistanceMeters(55.75, 37.62, 55.753, 37.62)!;

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now),
      ),
    );

    expect(find.text(formatDistanceMeters(meters)!), findsOneWidget);
    expect(find.text('Обновлено 5 мин назад'), findsOneWidget);
    expect(find.text('Вы'), findsOneWidget);
    expect(find.text('Организатор'), findsNothing);
    expect(find.text('Участник'), findsNothing);
    expect(find.text('Нет данных о расстоянии'), findsNothing);
    expect(find.textContaining('Ваша позиция'), findsNothing);
  });

  testWidgets('a missing position shows an em dash instead of a distance', (
    tester,
  ) async {
    final now = DateTime.now();
    final group = _activeGroup(
      now: now,
      locations: [
        _location(
          'maria',
          55.76,
          37.62,
          now.subtract(const Duration(minutes: 1)),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now),
      ),
    );

    expect(find.text('—'), findsOneWidget);
    expect(find.text('Обновлено 1 мин назад'), findsOneWidget);
    expect(find.text('Нет данных о расстоянии'), findsNothing);
    expect(find.textContaining(RegExp(r'^\d+ м$')), findsNothing);
    expect(find.textContaining('км'), findsNothing);
  });

  testWidgets('an old position stays visible with its update time', (
    tester,
  ) async {
    final now = DateTime.now();
    final group = _activeGroup(
      now: now,
      locations: [
        _location(sessionUserId!, 55.75, 37.62, now),
        _location('maria', 55.76, 37.63, now.subtract(const Duration(days: 3))),
      ],
    );
    final meters = geodesicDistanceMeters(55.75, 37.62, 55.76, 37.63)!;

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now),
      ),
    );

    expect(find.text(formatDistanceMeters(meters)!), findsOneWidget);
    expect(find.text('Обновлено 3 дн назад'), findsOneWidget);
    expect(find.text('—'), findsNothing);
  });

  testWidgets('a planned group does not show distances', (tester) async {
    final now = DateTime.now();
    final group = _activeGroup(
      now: now,
      startsAt: now.add(const Duration(hours: 2)),
      endsAt: now.add(const Duration(hours: 4)),
      locations: [
        _location(sessionUserId!, 55.75, 37.62, now),
        _location('maria', 55.76, 37.62, now),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now),
      ),
    );

    expect(find.text('Расстояние от вас'), findsNothing);
    expect(find.text('—'), findsNothing);
    expect(find.text('Мария'), findsOneWidget);
    expect(
      tester
          .widget<ListTile>(
            find.ancestor(
              of: find.text('Вы'),
              matching: find.byType(ListTile),
            ),
          )
          .trailing,
      isA<Text>().having((text) => text.data, 'data', 'Участник'),
    );
    expect(
      tester
          .widget<ListTile>(
            find.ancestor(
              of: find.text('Мария'),
              matching: find.byType(ListTile),
            ),
          )
          .trailing,
      isA<Text>().having((text) => text.data, 'data', 'Участник'),
    );
  });

  testWidgets('initial repository load shows distance without reopening', (
    tester,
  ) async {
    final now = DateTime.now();
    final group = _activeGroup(now: now, locations: const []);
    final loaded = [
      _location(sessionUserId!, 55.75, 37.62, now),
      _location('maria', 55.753, 37.62, now),
    ];
    final meters = geodesicDistanceMeters(55.75, 37.62, 55.753, 37.62)!;
    final locations = _MemoryLocations(loaded);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now, locations: locations),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(locations.loads, 1);
    expect(find.text(formatDistanceMeters(meters)!), findsOneWidget);
  });

  testWidgets('a realtime peer location updates distance without reopening', (
    tester,
  ) async {
    final now = DateTime.now();
    final group = _activeGroup(
      now: now,
      locations: [
        _location(sessionUserId!, 55.75, 37.62, now),
        _location('maria', 55.751, 37.62, now),
      ],
    );
    final locations = _LiveLocations(
      loaded: [
        _location(sessionUserId!, 55.75, 37.62, now),
        _location('maria', 55.751, 37.62, now),
      ],
    );
    final first = geodesicDistanceMeters(55.75, 37.62, 55.751, 37.62)!;
    final second = geodesicDistanceMeters(55.75, 37.62, 55.76, 37.62)!;

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now, locations: locations),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text(formatDistanceMeters(first)!), findsOneWidget);

    locations.updates.add(
      _location('maria', 55.76, 37.62, now.add(const Duration(seconds: 2))),
    );
    await tester.pump();
    expect(find.text(formatDistanceMeters(second)!), findsOneWidget);
    expect(find.text(formatDistanceMeters(first)!), findsNothing);
  });

  testWidgets('sharing fan-out updates own position without a second GPS watch', (
    tester,
  ) async {
    final now = DateTime.now();
    final updates = StreamController<LocationFix>.broadcast();
    addTearDown(updates.close);
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      position: GeoCoordinate(latitude: 55.75, longitude: 37.61),
      positionUpdates: updates,
    );
    final group = _activeGroup(
      now: now,
      locations: [_location('maria', 55.76, 37.62, now)],
    );
    final locations = _MemoryLocations([_location('maria', 55.76, 37.62, now)]);
    final sharing = await _startSharing(device: device, groups: [group]);
    addTearDown(sharing.dispose);
    expect(device.activeWatches, 1);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now, locations: locations),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('—'), findsOneWidget);
    expect(device.activeWatches, 1);
    expect(device.watches, 1);
    expect(device.reads, 0);

    updates.add(
      LocationFix(
        latitude: 55.75,
        longitude: 37.62,
        accuracyMeters: 5,
        capturedAt: now.add(const Duration(seconds: 1)),
      ),
    );
    await tester.pump();
    await tester.pump();

    final meters = geodesicDistanceMeters(55.75, 37.62, 55.76, 37.62)!;
    expect(find.text(formatDistanceMeters(meters)!), findsOneWidget);
    expect(device.activeWatches, 1);
    expect(device.watches, 1);
    sharing.dispose();
  });

  testWidgets('late sharing.start updates distance without reopening', (
    tester,
  ) async {
    final now = DateTime.now();
    final updates = StreamController<LocationFix>.broadcast();
    addTearDown(updates.close);
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      position: GeoCoordinate(latitude: 55.75, longitude: 37.61),
      positionUpdates: updates,
    );
    final group = _activeGroup(
      now: now,
      locations: [_location('maria', 55.76, 37.62, now)],
    );
    final locations = _MemoryLocations([_location('maria', 55.76, 37.62, now)]);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now, locations: locations),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('—'), findsOneWidget);
    expect(device.watches, 0);

    final sharing = await _startSharing(device: device, groups: [group]);
    addTearDown(sharing.dispose);
    await tester.pump();
    expect(device.activeWatches, 1);

    updates.add(
      LocationFix(
        latitude: 55.75,
        longitude: 37.62,
        accuracyMeters: 5,
        capturedAt: now.add(const Duration(seconds: 1)),
      ),
    );
    await tester.pump();
    await tester.pump();

    final meters = geodesicDistanceMeters(55.75, 37.62, 55.76, 37.62)!;
    expect(find.text(formatDistanceMeters(meters)!), findsOneWidget);
    expect(device.activeWatches, 1);
    expect(device.watches, 1);
    sharing.dispose();
  });

  testWidgets('a stale snapshot does not replace a newer realtime location', (
    tester,
  ) async {
    final now = DateTime.now();
    final group = _activeGroup(now: now, locations: const []);
    final gate = Completer<List<GroupMemberLocation>>();
    final locations = _LiveLocations(loadGate: gate);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now, locations: locations),
      ),
    );
    await tester.pump();

    locations.updates.add(
      _location('maria', 55.76, 37.62, now.add(const Duration(seconds: 5))),
    );
    locations.updates.add(
      _location(sessionUserId!, 55.75, 37.62, now.add(const Duration(seconds: 5))),
    );
    await tester.pump();
    final fresh = geodesicDistanceMeters(55.75, 37.62, 55.76, 37.62)!;
    expect(find.text(formatDistanceMeters(fresh)!), findsOneWidget);

    gate.complete([
      _location(sessionUserId!, 55.75, 37.62, now),
      _location('maria', 55.751, 37.62, now),
    ]);
    await tester.pump();
    await tester.pump();

    expect(find.text(formatDistanceMeters(fresh)!), findsOneWidget);
    final stale = geodesicDistanceMeters(55.75, 37.62, 55.751, 37.62)!;
    expect(find.text(formatDistanceMeters(stale)!), findsNothing);
  });

  testWidgets('group change drops a late snapshot from the previous group', (
    tester,
  ) async {
    final now = DateTime.now();
    final firstGate = Completer<List<GroupMemberLocation>>();
    final firstLocations = _LiveLocations(loadGate: firstGate);
    final first = _activeGroup(
      id: 'distance-first',
      now: now,
      locations: const [],
    );
    final second = _activeGroup(
      id: 'distance-second',
      now: now,
      locations: [
        _location(sessionUserId!, 55.75, 37.62, now),
        _location('maria', 55.753, 37.62, now),
      ],
    );
    final secondMeters = geodesicDistanceMeters(55.75, 37.62, 55.753, 37.62)!;

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: first, now: now, locations: firstLocations),
      ),
    );
    await tester.pump();

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: second,
          now: now,
          locations: _MemoryLocations(const []),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text(formatDistanceMeters(secondMeters)!), findsOneWidget);

    firstGate.complete([
      _location(sessionUserId!, 50.0, 30.0, now),
      _location('maria', 50.1, 30.1, now),
    ]);
    await tester.pump();
    await tester.pump();

    expect(find.text(formatDistanceMeters(secondMeters)!), findsOneWidget);
    expect(find.textContaining('50'), findsNothing);
  });

  testWidgets('sessionEpoch user change clears coords without widget.group fallback', (
    tester,
  ) async {
    _ensureTallView(tester);
    final now = DateTime.now();
    final updates = StreamController<LocationFix>.broadcast();
    addTearDown(updates.close);
    final hungLoad = Completer<List<GroupMemberLocation>>();
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      positionUpdates: updates,
    );
    final group = GeoGroup(
      id: 'distance-user-switch',
      name: 'Прогулка',
      createdAt: now.subtract(const Duration(days: 1)),
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      members: [
        GroupMember(id: 'fixture-user', name: 'Вы'),
        GroupMember(id: 'other-user', name: 'Друг'),
        GroupMember(id: 'maria', name: 'Мария'),
      ],
      // Устаревшие точки в widget.group, в т.ч. для нового UID — не должны
      // всплыть после смены пользователя, пока снимок завис.
      memberLocations: [
        _location('fixture-user', 55.75, 37.62, now),
        _location('other-user', 55.74, 37.61, now),
        _location('maria', 55.76, 37.62, now),
      ],
    );
    final locations = _SequencedLocations([
      Future.value([
        _location('fixture-user', 55.75, 37.62, now),
        _location('maria', 55.76, 37.62, now),
      ]),
      hungLoad.future,
    ]);
    final sharing = await _startSharing(device: device, groups: [group]);
    addTearDown(sharing.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now, locations: locations),
      ),
    );
    await tester.pump();
    await tester.pump();

    updates.add(
      LocationFix(
        latitude: 55.75,
        longitude: 37.62,
        accuracyMeters: 5,
        capturedAt: now,
      ),
    );
    await tester.pump();
    await tester.pump();
    final meters = geodesicDistanceMeters(55.75, 37.62, 55.76, 37.62)!;
    expect(find.text(formatDistanceMeters(meters)!), findsOneWidget);

    readSessionUserId = () => 'other-user';
    sessionEpoch.value++;
    await tester.pump();
    expect(find.text(formatDistanceMeters(meters)!), findsNothing);
    final staleOwn = geodesicDistanceMeters(55.74, 37.61, 55.76, 37.62)!;
    expect(find.text(formatDistanceMeters(staleOwn)!), findsNothing);
    expect(
      tester
          .widget<ListTile>(
            find.ancestor(
              of: find.text('Друг'),
              matching: find.byType(ListTile),
            ),
          )
          .trailing,
      isNull,
    );
    expect(
      tester
          .widget<ListTile>(
            find.ancestor(
              of: find.text('Вы'),
              matching: find.byType(ListTile),
            ),
          )
          .trailing,
      isA<Text>().having((text) => text.data, 'data', '—'),
    );
    expect(
      tester
          .widget<ListTile>(
            find.ancestor(
              of: find.text('Мария'),
              matching: find.byType(ListTile),
            ),
          )
          .trailing,
      isA<Text>().having((text) => text.data, 'data', '—'),
    );

    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text(formatDistanceMeters(meters)!), findsNothing);
    expect(find.text(formatDistanceMeters(staleOwn)!), findsNothing);
    expect(
      tester
          .widget<ListTile>(
            find.ancestor(
              of: find.text('Друг'),
              matching: find.byType(ListTile),
            ),
          )
          .trailing,
      isNull,
    );
    expect(
      tester
          .widget<ListTile>(
            find.ancestor(
              of: find.text('Вы'),
              matching: find.byType(ListTile),
            ),
          )
          .trailing,
      isA<Text>().having((text) => text.data, 'data', '—'),
    );
    expect(
      tester
          .widget<ListTile>(
            find.ancestor(
              of: find.text('Мария'),
              matching: find.byType(ListTile),
            ),
          )
          .trailing,
      isA<Text>().having((text) => text.data, 'data', '—'),
    );
    expect(hungLoad.isCompleted, isFalse);
    sharing.dispose();
  });

  testWidgets('equal snapshot timestamp keeps the newer tracked peer point', (
    tester,
  ) async {
    final now = DateTime.now();
    final stamp = now.add(const Duration(seconds: 5));
    final gate = Completer<List<GroupMemberLocation>>();
    final locations = _LiveLocations(loadGate: gate);
    final group = _activeGroup(now: now, locations: const []);
    final fresh = geodesicDistanceMeters(55.75, 37.62, 55.76, 37.62)!;
    final stale = geodesicDistanceMeters(55.75, 37.62, 55.751, 37.62)!;

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now, locations: locations),
      ),
    );
    await tester.pump();

    locations.updates.add(_location(sessionUserId!, 55.75, 37.62, stamp));
    locations.updates.add(_location('maria', 55.76, 37.62, stamp));
    await tester.pump();
    expect(find.text(formatDistanceMeters(fresh)!), findsOneWidget);

    gate.complete([
      _location(sessionUserId!, 55.75, 37.62, stamp),
      _location('maria', 55.751, 37.62, stamp),
    ]);
    await tester.pump();
    await tester.pump();
    expect(find.text(formatDistanceMeters(fresh)!), findsOneWidget);
    expect(find.text(formatDistanceMeters(stale)!), findsNothing);
  });

  testWidgets('pending location applies after roster gains the member', (
    tester,
  ) async {
    _ensureTallView(tester);
    final now = DateTime.now();
    final storeGroup = GeoGroup(
      id: 'distance-roster',
      name: 'Прогулка',
      createdAt: now.subtract(const Duration(days: 1)),
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      members: [
        GroupMember(id: sessionUserId!, name: 'Вы'),
        GroupMember(id: 'maria', name: 'Мария'),
      ],
    );
    GroupsStore.instance.groups
      ..clear()
      ..add(storeGroup);
    addTearDown(GroupsStore.instance.groups.clear);

    final screenCopy = GeoGroup(
      id: 'distance-roster',
      name: 'Копия',
      createdAt: now.subtract(const Duration(days: 1)),
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      members: [
        GroupMember(id: sessionUserId!, name: 'Копия'),
      ],
    );
    final locations = _LiveLocations(
      loaded: [_location(sessionUserId!, 55.75, 37.62, now)],
    );
    final meters = geodesicDistanceMeters(55.75, 37.62, 55.76, 37.62)!;

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: screenCopy, now: now, locations: locations),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('Мария'), findsOneWidget);
    expect(find.text('Копия'), findsNothing);

    locations.updates.add(
      _location('alex', 55.76, 37.62, now.add(const Duration(seconds: 1))),
    );
    await tester.pump();
    expect(find.text('Алексей'), findsNothing);

    storeGroup.members.add(GroupMember(id: 'alex', name: 'Алексей'));
    GroupsStore.instance.notifyListeners();
    await tester.pump();

    expect(find.text('Алексей'), findsOneWidget);
    expect(find.text(formatDistanceMeters(meters)!), findsOneWidget);
  });

  testWidgets('pending before UID change is dropped when member appears later', (
    tester,
  ) async {
    _ensureTallView(tester);
    final now = DateTime.utc(2026, 6, 1, 12);
    final epochBefore = sessionEpoch.value;
    final group = GeoGroup(
      id: 'distance-pending-uid',
      name: 'Прогулка',
      createdAt: now.subtract(const Duration(days: 1)),
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      members: [
        GroupMember(id: 'fixture-user', name: 'Вы'),
        GroupMember(id: 'other-user', name: 'Друг'),
        GroupMember(id: 'maria', name: 'Мария'),
      ],
      memberLocations: [
        _location('fixture-user', 55.75, 37.62, now),
        _location('maria', 55.753, 37.62, now),
      ],
    );
    GroupsStore.instance.groups
      ..clear()
      ..add(group);
    final locations = _LiveLocations(
      loaded: [
        _location('fixture-user', 55.75, 37.62, now),
        _location('maria', 55.753, 37.62, now),
      ],
    );
    addTearDown(() {
      GroupsStore.instance.groups.clear();
      sessionEpoch.value = epochBefore;
      locations.updates.close();
    });
    final staleAlex = geodesicDistanceMeters(55.75, 37.62, 50.0, 30.0)!;
    final mariaMeters = geodesicDistanceMeters(55.75, 37.62, 55.753, 37.62)!;

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          now: now,
          clock: () => now,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    locations.updates.add(_location('alex', 50.0, 30.0, now));
    await tester.pump();
    expect(find.text('Алексей'), findsNothing);

    readSessionUserId = () => 'other-user';
    sessionEpoch.value++;
    await tester.pump();

    final afterSwitch = now.add(const Duration(seconds: 1));
    locations.updates.add(
      _location('other-user', 55.75, 37.62, afterSwitch),
    );
    locations.updates.add(
      _location('maria', 55.753, 37.62, afterSwitch),
    );
    await tester.pump();
    expect(find.text(formatDistanceMeters(mariaMeters)!), findsOneWidget);

    group.members.add(GroupMember(id: 'alex', name: 'Алексей'));
    GroupsStore.instance.notifyListeners();
    await tester.pump();
    final alexName = find.text('Алексей', skipOffstage: false);
    await tester.scrollUntilVisible(
      alexName,
      80,
      scrollable: find.byType(Scrollable),
    );
    await tester.pump();
    expect(find.text('Алексей'), findsOneWidget);
    final alexTile = find.ancestor(
      of: find.text('Алексей'),
      matching: find.byType(ListTile),
    );
    expect(find.text(formatDistanceMeters(staleAlex)!), findsNothing);
    expect(
      tester.widget<ListTile>(alexTile).trailing,
      isA<Text>().having((text) => text.data, 'data', '—'),
    );
  });

  testWidgets('fresher group model location updates distance after tracking start', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 6, 1, 12);
    final group = _activeGroup(
      now: now,
      locations: [
        _location(sessionUserId!, 55.75, 37.62, now),
        _location('maria', 55.751, 37.62, now),
      ],
    );
    final locations = _MemoryLocations(const []);
    final first = geodesicDistanceMeters(55.75, 37.62, 55.751, 37.62)!;
    final second = geodesicDistanceMeters(55.75, 37.62, 55.76, 37.62)!;

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          now: now,
          clock: () => now,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    expect(find.text(formatDistanceMeters(first)!), findsOneWidget);

    group.updateMemberLocation(
      _location('maria', 55.76, 37.62, now.add(const Duration(seconds: 2))),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          now: now,
          clock: () => now,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    expect(find.text(formatDistanceMeters(second)!), findsOneWidget);
    expect(find.text(formatDistanceMeters(first)!), findsNothing);
  });

  testWidgets('older or equal group model location does not replace tracked point', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 6, 1, 12);
    final stamp = now.add(const Duration(seconds: 3));
    final group = _activeGroup(now: now, locations: const []);
    final locations = _LiveLocations(loaded: const []);
    final fresh = geodesicDistanceMeters(55.75, 37.62, 55.76, 37.62)!;
    final stale = geodesicDistanceMeters(55.75, 37.62, 55.751, 37.62)!;

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          now: now,
          clock: () => now,
          locations: locations,
        ),
      ),
    );
    await tester.pump();

    locations.updates.add(_location(sessionUserId!, 55.75, 37.62, stamp));
    locations.updates.add(_location('maria', 55.76, 37.62, stamp));
    await tester.pump();
    expect(find.text(formatDistanceMeters(fresh)!), findsOneWidget);

    group.updateMemberLocation(_location('maria', 55.751, 37.62, stamp));
    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          now: now,
          clock: () => now,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    expect(find.text(formatDistanceMeters(fresh)!), findsOneWidget);
    expect(find.text(formatDistanceMeters(stale)!), findsNothing);

    group.updateMemberLocation(
      _location('maria', 55.751, 37.62, stamp.subtract(const Duration(seconds: 1))),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          now: now,
          clock: () => now,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    expect(find.text(formatDistanceMeters(fresh)!), findsOneWidget);
  });

  testWidgets('crossing startsAt via clock starts tracking', (tester) async {
    final start = DateTime.utc(2026, 6, 1, 10);
    var clock = start;
    final startsAt = start.add(const Duration(hours: 1));
    final group = _activeGroup(
      now: start,
      startsAt: startsAt,
      endsAt: start.add(const Duration(hours: 3)),
      locations: [
        _location(sessionUserId!, 55.75, 37.62, start),
        _location('maria', 55.753, 37.62, start),
      ],
    );
    final locations = _CountingLocations();
    final meters = geodesicDistanceMeters(55.75, 37.62, 55.753, 37.62)!;

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          clock: () => clock,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    expect(locations.loads, 0);
    expect(find.text('Расстояние от вас'), findsNothing);

    clock = startsAt;
    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          clock: () => clock,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    expect(locations.loads, 1);
    expect(find.text('Расстояние от вас'), findsOneWidget);
    expect(find.text(formatDistanceMeters(meters)!), findsOneWidget);
  });

  testWidgets('crossing endsAt via clock stops tracking', (tester) async {
    final start = DateTime.utc(2026, 6, 1, 12);
    var clock = start;
    final endsAt = start.add(const Duration(hours: 1));
    final group = _activeGroup(
      now: start,
      startsAt: start.subtract(const Duration(hours: 1)),
      endsAt: endsAt,
      locations: [
        _location(sessionUserId!, 55.75, 37.62, start),
        _location('maria', 55.753, 37.62, start),
      ],
    );
    final locations = _LiveLocations(
      loaded: [
        _location(sessionUserId!, 55.75, 37.62, start),
        _location('maria', 55.753, 37.62, start),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          clock: () => clock,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(locations.hasWatchListener, isTrue);
    expect(find.text('Расстояние от вас'), findsOneWidget);

    clock = endsAt;
    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          clock: () => clock,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    expect(locations.hasWatchListener, isFalse);
    expect(find.text('Расстояние от вас'), findsNothing);
    expect(
      tester
          .widget<ListTile>(
            find.ancestor(
              of: find.text('Вы'),
              matching: find.byType(ListTile),
            ),
          )
          .trailing,
      isA<Text>().having((text) => text.data, 'data', 'Участник'),
    );
    expect(
      tester
          .widget<ListTile>(
            find.ancestor(
              of: find.text('Мария'),
              matching: find.byType(ListTile),
            ),
          )
          .trailing,
      isA<Text>().having((text) => text.data, 'data', 'Участник'),
    );
  });

  testWidgets('schedule change on same instance re-arms tracking', (
    tester,
  ) async {
    final start = DateTime.utc(2026, 6, 1, 12);
    final group = _activeGroup(
      now: start,
      startsAt: start.add(const Duration(hours: 2)),
      endsAt: start.add(const Duration(hours: 4)),
      locations: [
        _location(sessionUserId!, 55.75, 37.62, start),
        _location('maria', 55.753, 37.62, start),
      ],
    );
    final locations = _CountingLocations();

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          clock: () => start,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    expect(locations.loads, 0);

    group.startsAt = start.subtract(const Duration(minutes: 1));
    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          clock: () => start,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    expect(locations.loads, 1);
    expect(find.text('Расстояние от вас'), findsOneWidget);
  });

  testWidgets('closing the screen cancels the schedule timer', (tester) async {
    final start = DateTime.utc(2026, 6, 1, 12);
    final group = _activeGroup(
      now: start,
      startsAt: start.add(const Duration(hours: 1)),
      endsAt: start.add(const Duration(hours: 2)),
      locations: const [],
    );
    final locations = _CountingLocations();

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(
          group: group,
          clock: () => start,
          locations: locations,
        ),
      ),
    );
    await tester.pump();
    expect(locations.loads, 0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(hours: 2));
    expect(tester.takeException(), isNull);
    expect(locations.loads, 0);
  });

  testWidgets('closing the group screen cancels location and fan-out listeners', (
    tester,
  ) async {
    final now = DateTime.now();
    final updates = StreamController<LocationFix>.broadcast();
    addTearDown(updates.close);
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      positionUpdates: updates,
    );
    final group = _activeGroup(
      now: now,
      locations: [_location('maria', 55.76, 37.62, now)],
    );
    final locations = _LiveLocations(
      loaded: [_location('maria', 55.76, 37.62, now)],
    );
    final sharing = await _startSharing(device: device, groups: [group]);
    addTearDown(sharing.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now, locations: locations),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(locations.hasWatchListener, isTrue);
    expect(activeSharingFanOutHasListener(), isTrue);
    expect(device.activeWatches, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(locations.hasWatchListener, isFalse);
    expect(activeSharingFanOutHasListener(), isFalse);
    expect(device.activeWatches, 1);

    updates.add(
      LocationFix(
        latitude: 55.9,
        longitude: 37.9,
        accuracyMeters: 5,
        capturedAt: now.add(const Duration(seconds: 1)),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    sharing.dispose();
  });

  testWidgets('an inactive group does not start location tracking', (
    tester,
  ) async {
    final now = DateTime.now();
    final group = _activeGroup(
      now: now,
      startsAt: now.add(const Duration(hours: 2)),
      endsAt: now.add(const Duration(hours: 4)),
      locations: const [],
    );
    final locations = _CountingLocations();

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now, locations: locations),
      ),
    );
    await tester.pump();

    expect(locations.loads, 0);
    expect(locations.watches, 0);
    expect(find.text('Расстояние от вас'), findsNothing);
  });

  testWidgets('tapping a peer opens the map focused on that member', (
    tester,
  ) async {
    _ensureTallView(tester);
    final now = DateTime.now();
    final group = _activeGroup(
      now: now,
      locations: [
        _location(sessionUserId!, 55.75, 37.62, now),
        _location('maria', 55.753, 37.62, now),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now),
      ),
    );

    final peer = find.text('Мария');
    await tester.scrollUntilVisible(peer, 80);
    await tester.tap(peer);
    await tester.pumpAndSettle();

    expect(find.byType(GroupMapScreen), findsOneWidget);
    expect(
      tester.widget<GroupMapScreen>(find.byType(GroupMapScreen)).focusMemberId,
      'maria',
    );
  });

  testWidgets('tapping the current user does not open the map', (tester) async {
    final now = DateTime.now();
    final group = _activeGroup(
      now: now,
      locations: [
        _location(sessionUserId!, 55.75, 37.62, now),
        _location('maria', 55.753, 37.62, now),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupScreen(group: group, now: now),
      ),
    );

    await tester.tap(find.text('Вы'));
    await tester.pumpAndSettle();

    expect(find.byType(GroupMapScreen), findsNothing);
    expect(find.byType(GroupScreen), findsOneWidget);
  });
}

GeoGroup _activeGroup({
  String id = 'distance-group',
  required DateTime now,
  required List<GroupMemberLocation> locations,
  DateTime? startsAt,
  DateTime? endsAt,
}) {
  return GeoGroup(
    id: id,
    name: 'Прогулка',
    createdAt: now.subtract(const Duration(days: 1)),
    startsAt: startsAt ?? now.subtract(const Duration(hours: 1)),
    endsAt: endsAt ?? now.add(const Duration(hours: 2)),
    members: [
      GroupMember(id: sessionUserId!, name: 'Вы'),
      GroupMember(id: 'maria', name: 'Мария', distanceMeters: 120),
    ],
    memberLocations: locations,
  );
}

GroupMemberLocation _location(
  String memberId,
  double latitude,
  double longitude,
  DateTime updatedAt,
) {
  return GroupMemberLocation(
    memberId: memberId,
    coordinate: GeoCoordinate(latitude: latitude, longitude: longitude),
    updatedAt: updatedAt,
  );
}

Future<ForegroundLocationSharing> _startSharing({
  required FakeLocationDevice device,
  required List<GeoGroup> groups,
}) async {
  final sharing = ForegroundLocationSharing(
    coordinator: LocationSharingCoordinator(
      sharing: LocationSharingService(
        repository: const LocalLocationRepository(),
      ),
      readGroups: () => groups,
      readUserId: () => sessionUserId ?? '',
    ),
    device: device,
  );
  sharing.start();
  sharing.didChangeAppLifecycleState(AppLifecycleState.resumed);
  await sharing.settle();
  return sharing;
}

class _MemoryLocations implements LocationRepository {
  _MemoryLocations(this.locations, {this.error});

  final List<GroupMemberLocation> locations;
  final Object? error;
  var loads = 0;

  @override
  Future<List<GroupMemberLocation>> loadGroupLocations(String groupId) async {
    loads++;
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return locations;
  }

  @override
  Stream<GroupMemberLocation> watchGroupLocations(String groupId) {
    return const Stream.empty();
  }

  @override
  Future<void> upsertMyLocation({
    required String groupId,
    required String userId,
    required GeoCoordinate coordinate,
  }) async {}
}

class _SequencedLocations implements LocationRepository {
  _SequencedLocations(this.loads);

  final List<Future<List<GroupMemberLocation>>> loads;
  var _index = 0;
  final updates = StreamController<GroupMemberLocation>.broadcast(sync: true);

  @override
  Future<List<GroupMemberLocation>> loadGroupLocations(String groupId) {
    if (_index >= loads.length) {
      return Future<List<GroupMemberLocation>>.value(const []);
    }
    return loads[_index++];
  }

  @override
  Stream<GroupMemberLocation> watchGroupLocations(String groupId) {
    return updates.stream;
  }

  @override
  Future<void> upsertMyLocation({
    required String groupId,
    required String userId,
    required GeoCoordinate coordinate,
  }) async {}
}

class _CountingLocations implements LocationRepository {
  var loads = 0;
  var watches = 0;

  @override
  Future<List<GroupMemberLocation>> loadGroupLocations(String groupId) async {
    loads++;
    return const [];
  }

  @override
  Stream<GroupMemberLocation> watchGroupLocations(String groupId) {
    watches++;
    return const Stream.empty();
  }

  @override
  Future<void> upsertMyLocation({
    required String groupId,
    required String userId,
    required GeoCoordinate coordinate,
  }) async {}
}

class _LiveLocations implements LocationRepository {
  _LiveLocations({this.loaded = const [], this.loadGate});

  final List<GroupMemberLocation> loaded;
  final Completer<List<GroupMemberLocation>>? loadGate;
  final updates = StreamController<GroupMemberLocation>.broadcast(sync: true);
  var _watchers = 0;

  bool get hasWatchListener => _watchers > 0;

  @override
  Future<List<GroupMemberLocation>> loadGroupLocations(String groupId) {
    final gate = loadGate;
    if (gate != null) {
      return gate.future;
    }
    return Future<List<GroupMemberLocation>>.value(loaded);
  }

  @override
  Stream<GroupMemberLocation> watchGroupLocations(String groupId) {
    return Stream<GroupMemberLocation>.multi((listener) {
      _watchers++;
      final sub = updates.stream.listen(
        listener.addSync,
        onError: listener.addErrorSync,
        onDone: listener.closeSync,
      );
      listener.onCancel = () async {
        _watchers--;
        await sub.cancel();
      };
    });
  }

  @override
  Future<void> upsertMyLocation({
    required String groupId,
    required String userId,
    required GeoCoordinate coordinate,
  }) async {}
}
