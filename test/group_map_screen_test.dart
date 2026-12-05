import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:geo_groups/current_location_provider.dart';
import 'package:geo_groups/foreground_location_sharing.dart';
import 'package:geo_groups/geo_coordinate.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_map_screen.dart';
import 'package:geo_groups/location_repository.dart';
import 'package:geo_groups/location_sharing_coordinator.dart';
import 'package:geo_groups/location_sharing_service.dart';
import 'package:geo_groups/member_distance.dart';

import 'fake_location_device.dart';

void main() {
  setUp(() {
    readSessionUserId = () => 'fixture-user';
  });

  GeoGroup group({
    required String id,
    required String name,
    required DateTime startsAt,
    DateTime? endsAt,
  }) {
    return GeoGroup(
      id: id,
      name: name,
      createdAt: DateTime.now().subtract(const Duration(days: 1)),
      startsAt: startsAt,
      endsAt: endsAt,
      members: const [],
    );
  }

  testWidgets('an active group shows a marker for each active member', (
    tester,
  ) async {
    final now = DateTime.now();
    final active = GeoGroup(
      id: 'map-active',
      name: 'Прогулка',
      createdAt: now.subtract(const Duration(days: 1)),
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      members: [
        GroupMember(id: 'maria', name: 'Мария'),
        GroupMember(
          id: 'olga',
          name: 'Ольга',
          status: MembershipStatus.invited,
        ),
        GroupMember(id: 'alexey', name: 'Алексей'),
      ],
      memberLocations: [
        GroupMemberLocation(
          memberId: 'maria',
          coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
          updatedAt: now,
        ),
        GroupMemberLocation(
          memberId: 'olga',
          coordinate: GeoCoordinate(latitude: 55.7601, longitude: 37.6186),
          updatedAt: now,
        ),
        GroupMemberLocation(
          memberId: 'alexey',
          coordinate: GeoCoordinate(latitude: 55.749, longitude: 37.605),
          updatedAt: now,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(locationProvider: _silentLocation, group: active),
      ),
    );
    await tester.pump();

    expect(find.text('Карта группы'), findsOneWidget);
    expect(find.text('Группа: «Прогулка»'), findsOneWidget);
    expect(find.text('Тестовая точка на карте'), findsNothing);
    expect(find.text('OpenStreetMap contributors'), findsOneWidget);
    expect(find.byType(FlutterMap), findsOneWidget);
    expect(find.byIcon(Icons.location_on), findsNWidgets(2));
    expect(_positionLabel('Мария'), findsOneWidget);
    expect(_positionLabel('Алексей'), findsOneWidget);
    expect(_positionLabel('Ольга'), findsNothing);
    expect(find.byTooltip('Мария'), findsOneWidget);
    expect(find.byTooltip('Ольга'), findsNothing);
    expect(find.text('На карте: 2 участника'), findsOneWidget);
    expect(find.textContaining('Обновлено:'), findsNothing);
  });

  testWidgets('tap on a marker shows the member and the update time', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _twoActiveMembers(now),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Мария'));
    await tester.pump();

    expect(_detailName('Мария'), findsOneWidget);
    expect(find.textContaining('Обновлено:'), findsOneWidget);
    expect(_detailName('Алексей'), findsNothing);
    expect(find.text('На карте: 2 участника'), findsNothing);
  });

  testWidgets('focusMemberId shows distance and update time under the map', (
    tester,
  ) async {
    final now = DateTime.now();
    final meters = geodesicDistanceMeters(55.75, 37.62, 55.753, 37.62)!;
    final group = GeoGroup(
      id: 'map-focus',
      name: 'Прогулка',
      createdAt: now.subtract(const Duration(days: 1)),
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      members: [
        GroupMember(id: 'fixture-user', name: 'Вы'),
        GroupMember(id: 'maria', name: 'Мария'),
      ],
      memberLocations: [
        GroupMemberLocation(
          memberId: 'fixture-user',
          coordinate: GeoCoordinate(latitude: 55.75, longitude: 37.62),
          updatedAt: now,
        ),
        GroupMemberLocation(
          memberId: 'maria',
          coordinate: GeoCoordinate(latitude: 55.753, longitude: 37.62),
          updatedAt: now.subtract(const Duration(minutes: 5)),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: group,
          focusMemberId: 'maria',
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(_detailName('Мария'), findsOneWidget);
    expect(find.textContaining('Обновлено:'), findsOneWidget);
    expect(find.text(formatDistanceMeters(meters)!), findsOneWidget);
  });

  testWidgets(
    'focusMemberId without coordinates opens the map without details',
    (tester) async {
      final now = DateTime.now();
      final group = GeoGroup(
        id: 'map-focus-missing',
        name: 'Прогулка',
        createdAt: now.subtract(const Duration(days: 1)),
        startsAt: now.subtract(const Duration(hours: 1)),
        endsAt: now.add(const Duration(hours: 2)),
        members: [
          GroupMember(id: 'fixture-user', name: 'Вы'),
          GroupMember(id: 'maria', name: 'Мария'),
          GroupMember(id: 'olga', name: 'Ольга'),
        ],
        memberLocations: [
          GroupMemberLocation(
            memberId: 'maria',
            coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
            updatedAt: now,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: _silentLocation,
            group: group,
            focusMemberId: 'olga',
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byType(FlutterMap), findsOneWidget);
      expect(_detailName('Ольга'), findsNothing);
      expect(find.textContaining('Обновлено:'), findsNothing);
      expect(find.text('На карте: 1 участник'), findsOneWidget);
    },
  );

  testWidgets('tap on the same marker again hides the details', (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _twoActiveMembers(now),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Мария'));
    await tester.pump();
    await tester.tap(find.byTooltip('Мария'));
    await tester.pump();

    expect(find.textContaining('Обновлено:'), findsNothing);
    expect(find.text('На карте: 2 участника'), findsOneWidget);
  });

  testWidgets('tap on empty map hides the member details', (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _twoActiveMembers(now),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Мария'));
    await tester.pump();
    expect(find.textContaining('Обновлено:'), findsOneWidget);

    final mapBox = tester.getRect(find.byType(FlutterMap));
    await tester.tapAt(mapBox.topLeft + const Offset(8, 8));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('Обновлено:'), findsNothing);
    expect(find.text('На карте: 2 участника'), findsOneWidget);
  });

  testWidgets(
    'a removed position clears the selection and does not restore it',
    (tester) async {
      final now = DateTime.now();
      GeoGroup withMaria({required bool located}) {
        return GeoGroup(
          id: 'map-maria',
          name: 'Прогулка',
          createdAt: now.subtract(const Duration(days: 1)),
          startsAt: now.subtract(const Duration(hours: 1)),
          endsAt: now.add(const Duration(hours: 2)),
          members: [GroupMember(id: 'maria', name: 'Мария')],
          memberLocations: located
              ? [
                  GroupMemberLocation(
                    memberId: 'maria',
                    coordinate: GeoCoordinate(
                      latitude: 55.7558,
                      longitude: 37.6173,
                    ),
                    updatedAt: now.subtract(const Duration(minutes: 5)),
                  ),
                ]
              : const [],
        );
      }

      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: _silentLocation,
            group: withMaria(located: true),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byTooltip('Мария'));
      await tester.pump();
      expect(find.textContaining('Обновлено:'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: _silentLocation,
            group: withMaria(located: false),
          ),
        ),
      );
      await tester.pump();

      expect(find.textContaining('Обновлено:'), findsNothing);
      expect(find.text('Нет актуальных позиций участников'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: _silentLocation,
            group: withMaria(located: true),
          ),
        ),
      );
      await tester.pump();

      expect(find.textContaining('Обновлено:'), findsNothing);
      expect(find.text('На карте: 1 участник'), findsOneWidget);
    },
  );

  testWidgets('an active group without locations shows an empty map', (
    tester,
  ) async {
    final now = DateTime.now();
    final active = GeoGroup(
      id: 'map-empty',
      name: 'Без позиций',
      createdAt: now.subtract(const Duration(days: 1)),
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      members: [GroupMember(id: 'maria', name: 'Мария')],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(locationProvider: _silentLocation, group: active),
      ),
    );
    await tester.pump();

    expect(find.byType(FlutterMap), findsOneWidget);
    final emptyOptions = tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .options;
    expect(emptyOptions.initialCenter, const LatLng(0, 0));
    expect(emptyOptions.initialZoom, 2);
    expect(emptyOptions.initialCameraFit, isNull);
    expect(find.byIcon(Icons.location_on), findsNothing);
    expect(find.text('Нет актуальных позиций участников'), findsOneWidget);
    expect(find.textContaining('Обновлено:'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one visible position centers the map on that member', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: GeoGroup(
            id: 'map-one',
            name: 'Одна точка',
            createdAt: now.subtract(const Duration(days: 1)),
            startsAt: now.subtract(const Duration(hours: 1)),
            endsAt: now.add(const Duration(hours: 2)),
            members: [GroupMember(id: 'maria', name: 'Мария')],
            memberLocations: [
              GroupMemberLocation(
                memberId: 'maria',
                coordinate: GeoCoordinate(
                  latitude: 55.7558,
                  longitude: 37.6173,
                ),
                updatedAt: now,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    final options = tester.widget<FlutterMap>(find.byType(FlutterMap)).options;
    expect(options.initialCenter, const LatLng(55.7558, 37.6173));
    expect(options.initialZoom, 13);
    expect(options.initialCameraFit, isNull);
  });

  testWidgets('two distant positions fit inside the initial camera bounds', (
    tester,
  ) async {
    final now = DateTime.now();
    const moscow = LatLng(55.7558, 37.6173);
    const vladivostok = LatLng(43.1155, 131.8855);
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: GeoGroup(
            id: 'map-bounds',
            name: 'Две точки',
            createdAt: now.subtract(const Duration(days: 1)),
            startsAt: now.subtract(const Duration(hours: 1)),
            endsAt: now.add(const Duration(hours: 2)),
            members: [
              GroupMember(id: 'maria', name: 'Мария'),
              GroupMember(id: 'alexey', name: 'Алексей'),
            ],
            memberLocations: [
              GroupMemberLocation(
                memberId: 'maria',
                coordinate: GeoCoordinate(
                  latitude: moscow.latitude,
                  longitude: moscow.longitude,
                ),
                updatedAt: now,
              ),
              GroupMemberLocation(
                memberId: 'alexey',
                coordinate: GeoCoordinate(
                  latitude: vladivostok.latitude,
                  longitude: vladivostok.longitude,
                ),
                updatedAt: now,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    final fit = tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .options
        .initialCameraFit;
    expect(fit, isA<FitBounds>());
    final boundsFit = fit! as FitBounds;
    expect(boundsFit.padding, const EdgeInsets.all(48));
    expect(boundsFit.bounds.contains(moscow), isTrue);
    expect(boundsFit.bounds.contains(vladivostok), isTrue);
  });

  testWidgets('two active members show the fit-all button', (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _twoActiveMembers(now),
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('Показать всех участников'), findsOneWidget);
    expect(find.byIcon(Icons.fit_screen), findsOneWidget);
  });

  testWidgets('an empty map hides the fit-all button', (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: GeoGroup(
            id: 'map-empty-button',
            name: 'Без позиций',
            createdAt: now.subtract(const Duration(days: 1)),
            startsAt: now.subtract(const Duration(hours: 1)),
            endsAt: now.add(const Duration(hours: 2)),
            members: [GroupMember(id: 'maria', name: 'Мария')],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('Показать всех участников'), findsNothing);
    expect(find.byIcon(Icons.fit_screen), findsNothing);
  });

  testWidgets('fitting all members keeps the selected member card', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _twoActiveMembers(now),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Мария'));
    await tester.pump();
    await tester.tap(find.byTooltip('Показать всех участников'));
    await tester.pump();

    expect(_detailName('Мария'), findsOneWidget);
    expect(find.textContaining('Обновлено:'), findsOneWidget);
    expect(find.text('На карте: 2 участника'), findsNothing);
  });

  testWidgets('fitting all members does not throw', (tester) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _twoActiveMembers(now),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Показать всех участников'));
    await tester.pump();

    expect(tester.takeException(), isNull);
  });

  testWidgets('organizer and participant markers use different labels', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _organizerAndParticipant(now),
        ),
      ),
    );
    await tester.pump();

    expect(_semantics('Позиция организатора: Мария'), findsOneWidget);
    expect(_semantics('Позиция участника: Алексей'), findsOneWidget);
    expect(_semantics('Позиция организатора: Алексей'), findsNothing);
    expect(
      find.descendant(
        of: _semantics('Позиция организатора: Мария'),
        matching: find.byIcon(Icons.star),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _semantics('Позиция участника: Алексей'),
        matching: find.byIcon(Icons.star),
      ),
      findsNothing,
    );
    final scheme = _mapScheme(tester);
    expect(_pin(tester, 'Позиция организатора: Мария').color, scheme.tertiary);
    expect(_pin(tester, 'Позиция участника: Алексей').color, scheme.secondary);
  });

  testWidgets('current user who organizes the group has one marker', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _currentUserOrganizer(now),
        ),
      ),
    );
    await tester.pump();

    expect(_semantics('Ваше местоположение, организатор'), findsOneWidget);
    expect(find.byIcon(Icons.location_on), findsNWidgets(2));
    expect(find.byIcon(Icons.star), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            (widget.properties.label ?? '').startsWith('Позиция организатора:'),
      ),
      findsNothing,
    );
    final pin = _pin(tester, 'Ваше местоположение, организатор');
    expect(pin.color, _mapScheme(tester).primary);
    expect(_hasSurfaceOutline(tester, pin), isTrue);
  });

  testWidgets('selecting the organizer keeps the organizer marker', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _organizerAndParticipant(now),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Мария'));
    await tester.pump();

    expect(_detailName('Мария'), findsOneWidget);
    expect(find.textContaining('Обновлено:'), findsOneWidget);
    expect(_semantics('Позиция организатора: Мария'), findsOneWidget);
    expect(
      find.descendant(
        of: _semantics('Позиция организатора: Мария'),
        matching: find.byIcon(Icons.star),
      ),
      findsOneWidget,
    );
    final pin = _pin(tester, 'Позиция организатора: Мария');
    expect(pin.color, _mapScheme(tester).tertiary);
    expect(pin.size, 56);
    expect(pin.shadows?.any((shadow) => shadow.blurRadius > 0), isTrue);
    expect(_hasSurfaceOutline(tester, pin), isTrue);
    expect(
      _pin(tester, 'Позиция участника: Алексей').color,
      _mapScheme(tester).secondary,
    );
    expect(_pin(tester, 'Позиция участника: Алексей').size, 44);
  });

  testWidgets('coincident positions keep only the current user marker', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _samePoint(
            id: 'map-same-self',
            now: now,
            members: [
              GroupMember(id: sessionUserId!, name: 'Вы'),
              GroupMember(
                id: 'maria',
                name: 'Мария',
                role: MemberRole.organizer,
              ),
              GroupMember(id: 'alexey', name: 'Алексей'),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byIcon(Icons.location_on), findsOneWidget);
    expect(_semantics('Ваше местоположение'), findsOneWidget);
    expect(_semantics('Позиция организатора: Мария'), findsNothing);
    expect(_semantics('Позиция участника: Алексей'), findsNothing);
    expect(find.byIcon(Icons.star), findsNothing);
  });

  testWidgets('coincident organizer and participant keep the organizer', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: _samePoint(
            id: 'map-same-organizer',
            now: now,
            members: [
              GroupMember(
                id: 'maria',
                name: 'Мария',
                role: MemberRole.organizer,
              ),
              GroupMember(id: 'alexey', name: 'Алексей'),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byIcon(Icons.location_on), findsOneWidget);
    expect(_semantics('Позиция организатора: Мария'), findsOneWidget);
    expect(_semantics('Позиция участника: Алексей'), findsNothing);
    expect(find.byIcon(Icons.star), findsOneWidget);
    expect(
      _pin(tester, 'Позиция организатора: Мария').color,
      _mapScheme(tester).tertiary,
    );
  });

  testWidgets('current user who is not the organizer keeps their own marker', (
    tester,
  ) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          group: GeoGroup(
            id: 'map-self',
            name: 'Своя точка',
            createdAt: now.subtract(const Duration(days: 1)),
            startsAt: now.subtract(const Duration(hours: 1)),
            endsAt: now.add(const Duration(hours: 2)),
            members: [GroupMember(id: sessionUserId!, name: 'Вы')],
            memberLocations: [
              GroupMemberLocation(
                memberId: sessionUserId!,
                coordinate: GeoCoordinate(
                  latitude: 55.7539,
                  longitude: 37.6208,
                ),
                updatedAt: now,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(_semantics('Ваше местоположение'), findsOneWidget);
    expect(_semantics('Ваше местоположение, организатор'), findsNothing);
    expect(find.byIcon(Icons.star), findsNothing);
    final pin = _pin(tester, 'Ваше местоположение');
    expect(pin.color, _mapScheme(tester).primary);
    expect(_hasSurfaceOutline(tester, pin), isTrue);
  });

  testWidgets('a device position shows the current user marker', (
    tester,
  ) async {
    final now = DateTime.now();
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      position: GeoCoordinate(latitude: 55.7539, longitude: 37.6208),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: _locatedGroup(
            id: 'map-device',
            now: now,
            members: [
              GroupMember(id: sessionUserId!, name: 'Вы'),
              GroupMember(id: 'maria', name: 'Мария'),
            ],
            locations: [
              GroupMemberLocation(
                memberId: 'maria',
                coordinate: GeoCoordinate(
                  latitude: 55.7558,
                  longitude: 37.6173,
                ),
                updatedAt: now,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(device.requests, 0);
    expect(_semantics('Ваше местоположение'), findsOneWidget);
    expect(_semantics('Позиция участника: Мария'), findsOneWidget);
    final pin = _pin(tester, 'Ваше местоположение');
    expect(pin.color, _mapScheme(tester).primary);
    expect(_hasSurfaceOutline(tester, pin), isTrue);
    expect(find.byIcon(Icons.star), findsNothing);
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(55.7539, 37.6208),
    );
  });

  testWidgets('a missing device position keeps the other markers', (
    tester,
  ) async {
    final now = DateTime.now();
    final cases = [
      FakeLocationDevice(servicesEnabled: false),
      FakeLocationDevice(permission: LocationAccess.denied),
      FakeLocationDevice(permission: LocationAccess.deniedForever),
      FakeLocationDevice(
        permission: LocationAccess.granted,
        readError: StateError('gps'),
      ),
    ];
    for (var index = 0; index < cases.length; index++) {
      final device = cases[index];
      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: DeviceLocationProvider(device: device),
            group: _locatedGroup(
              id: 'map-device-fail-$index',
              now: now,
              members: [
                GroupMember(id: sessionUserId!, name: 'Вы'),
                GroupMember(id: 'maria', name: 'Мария'),
              ],
              locations: [
                GroupMemberLocation(
                  memberId: 'maria',
                  coordinate: GeoCoordinate(
                    latitude: 55.7558,
                    longitude: 37.6173,
                  ),
                  updatedAt: now,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(device.requests, index == 1 ? 1 : 0);
      expect(device.reads, index == 3 ? 1 : 0);
      expect(_semantics('Ваше местоположение'), findsNothing);
      expect(_semantics('Позиция участника: Мария'), findsOneWidget);
      expect(find.text('На карте: 1 участник'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('denied map access asks once and shows the user marker', (
    tester,
  ) async {
    final now = DateTime.now();
    final device = FakeLocationDevice(
      permission: LocationAccess.denied,
      afterRequest: LocationAccess.granted,
      position: GeoCoordinate(latitude: 55.7539, longitude: 37.6208),
    );
    final group = _locatedGroup(
      id: 'map-ask-once',
      now: now,
      members: [GroupMember(id: sessionUserId!, name: 'Вы')],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: group,
        ),
      ),
    );
    await tester.pump();

    expect(device.requests, 1);
    expect(device.reads, 1);
    expect(find.byType(FlutterMap), findsOneWidget);
    expect(_semantics('Ваше местоположение'), findsOneWidget);
    expect(find.byTooltip('Показать всех участников'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: _locatedGroup(
            id: group.id,
            now: now,
            members: [GroupMember(id: sessionUserId!, name: 'Вы')],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(device.requests, 1);
  });

  testWidgets('an already granted map reads the position without asking', (
    tester,
  ) async {
    final now = DateTime.now();
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      position: GeoCoordinate(latitude: 55.76, longitude: 37.64),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: _locatedGroup(
            id: 'map-already-granted',
            now: now,
            members: [GroupMember(id: sessionUserId!, name: 'Вы')],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(device.requests, 0);
    expect(device.reads, 1);
    expect(_semantics('Ваше местоположение'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed device read leaves an empty map usable', (
    tester,
  ) async {
    final now = DateTime.now();
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      readError: StateError('gps'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: _locatedGroup(
            id: 'map-device-empty',
            now: now,
            members: [GroupMember(id: sessionUserId!, name: 'Вы')],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(device.requests, 0);
    expect(find.byType(FlutterMap), findsOneWidget);
    expect(_semantics('Ваше местоположение'), findsNothing);
    expect(find.text('Нет актуальных позиций участников'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a fresh device position replaces the stored user point', (
    tester,
  ) async {
    final now = DateTime.now();
    final stored = GeoCoordinate(latitude: 55.7, longitude: 37.6);
    final group = _locatedGroup(
      id: 'map-device-replace',
      now: now,
      members: [
        GroupMember(id: sessionUserId!, name: 'Вы'),
        GroupMember(id: 'maria', name: 'Мария'),
      ],
      locations: [
        GroupMemberLocation(
          memberId: sessionUserId!,
          coordinate: stored,
          updatedAt: now.subtract(const Duration(minutes: 30)),
        ),
        GroupMemberLocation(
          memberId: 'maria',
          coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
          updatedAt: now,
        ),
      ],
    );
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      position: GeoCoordinate(latitude: 59.93, longitude: 30.31),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: group,
        ),
      ),
    );
    await tester.pump();

    expect(device.requests, 0);
    final pin = _configuredPin(tester, 'Ваше местоположение');
    expect(pin.color, _mapScheme(tester).primary);
    expect(_hasSurfaceOutline(tester, pin), isTrue);
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(59.93, 30.31),
    );
    expect(_semantics('Позиция участника: Мария'), findsOneWidget);
    expect(group.memberLocation(sessionUserId!)!.coordinate, stored);
  });

  testWidgets('device stream updates move own marker without reopening', (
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
    final group = _locatedGroup(
      id: 'map-device-stream',
      now: now,
      members: [
        GroupMember(id: sessionUserId!, name: 'Вы'),
        GroupMember(id: 'maria', name: 'Мария'),
      ],
      locations: [
        GroupMemberLocation(
          memberId: 'maria',
          coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
          updatedAt: now,
        ),
      ],
    );
    final sharing = await _startMapSharing(device: device, groups: [group]);
    addTearDown(sharing.dispose);
    expect(device.watches, 1);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: group,
        ),
      ),
    );
    await tester.pump();
    await sharing.settle();

    expect(device.watches, 1);
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(55.75, 37.61),
    );

    await _emitDeviceFix(
      tester,
      updates,
      LocationFix(
        latitude: 55.751,
        longitude: 37.611,
        accuracyMeters: 5,
        capturedAt: now.add(const Duration(seconds: 1)),
      ),
    );
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(55.751, 37.611),
    );

    await _emitDeviceFix(
      tester,
      updates,
      LocationFix(
        latitude: 55.752,
        longitude: 37.612,
        accuracyMeters: 4,
        capturedAt: now.add(const Duration(seconds: 2)),
      ),
    );
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(55.752, 37.612),
    );
    expect(_semantics('Позиция участника: Мария'), findsOneWidget);
    expect(
      _markerPoint(tester, 'Позиция участника: Мария'),
      const LatLng(55.7558, 37.6173),
    );
    sharing.dispose();
  });

  testWidgets('late one-shot does not overwrite stream position', (
    tester,
  ) async {
    final now = DateTime.now();
    final updates = StreamController<LocationFix>.broadcast();
    addTearDown(updates.close);
    final gate = Completer<GeoCoordinate>();
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      readGate: gate,
      positionUpdates: updates,
    );
    final group = _locatedGroup(
      id: 'map-device-late-oneshot',
      now: now,
      members: [GroupMember(id: sessionUserId!, name: 'Вы')],
    );
    final sharing = await _startMapSharing(device: device, groups: [group]);
    addTearDown(sharing.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: group,
        ),
      ),
    );
    await tester.pump();
    await sharing.settle();

    expect(device.watches, 1);
    expect(_semantics('Ваше местоположение'), findsNothing);

    await _emitDeviceFix(
      tester,
      updates,
      LocationFix(
        latitude: 55.76,
        longitude: 37.62,
        accuracyMeters: 5,
        capturedAt: now.add(const Duration(seconds: 1)),
      ),
    );
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(55.76, 37.62),
    );

    gate.complete(GeoCoordinate(latitude: 50.0, longitude: 30.0));
    await tester.pump();
    await tester.pump();
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(55.76, 37.62),
    );
    sharing.dispose();
  });

  testWidgets('closing the map cancels only the map sharing subscription', (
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
    final group = _locatedGroup(
      id: 'map-device-cancel',
      now: now,
      members: [GroupMember(id: sessionUserId!, name: 'Вы')],
    );
    final sharing = await _startMapSharing(device: device, groups: [group]);
    addTearDown(sharing.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: group,
        ),
      ),
    );
    await tester.pump();
    await sharing.settle();
    expect(device.watches, 1);
    expect(device.activeWatches, 1);
    expect(updates.hasListener, isTrue);
    expect(activeSharingFanOutHasListener(), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    // Sharing keeps the device GPS watch; map fan-out listener is gone.
    expect(device.watches, 1);
    expect(device.activeWatches, 1);
    expect(updates.hasListener, isTrue);
    expect(activeSharingFanOutHasListener(), isFalse);

    await _emitDeviceFix(
      tester,
      updates,
      LocationFix(
        latitude: 55.9,
        longitude: 37.9,
        accuracyMeters: 5,
        capturedAt: now.add(const Duration(seconds: 3)),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(activeSharingFanOutHasListener(), isFalse);
    expect(device.activeWatches, 1);
    sharing.dispose();
    await tester.pump();
    expect(device.activeWatches, 0);
  });

  testWidgets(
    'first permission on open map notifies sharing and opens one GPS stream',
    (tester) async {
      final now = DateTime.now();
      final updates = StreamController<LocationFix>.broadcast();
      addTearDown(updates.close);
      final device = FakeLocationDevice(
        permission: LocationAccess.denied,
        afterRequest: LocationAccess.denied,
        position: GeoCoordinate(latitude: 55.75, longitude: 37.61),
        positionUpdates: updates,
      );
      final groups = [
        _locatedGroup(
          id: 'map-share-permission',
          now: now,
          members: [GroupMember(id: sessionUserId!, name: 'Вы')],
        ),
      ];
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
      addTearDown(sharing.dispose);
      sharing.start();
      sharing.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await sharing.settle();
      expect(device.watches, 0);

      device.afterRequest = LocationAccess.granted;
      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: DeviceLocationProvider(device: device),
            group: groups.single,
          ),
        ),
      );
      await tester.pump();
      await sharing.settle();
      await tester.pump();

      expect(device.requests, greaterThan(0));
      expect(device.watches, 1);

      await _emitDeviceFix(
        tester,
        updates,
        LocationFix(
          latitude: 55.751,
          longitude: 37.611,
          accuracyMeters: 5,
          capturedAt: now.add(const Duration(seconds: 1)),
        ),
      );
      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(55.751, 37.611),
      );
      sharing.dispose();
    },
  );

  testWidgets(
    'notify during sharing evaluate still opens a single GPS stream',
    (tester) async {
      final now = DateTime.now();
      final updates = StreamController<LocationFix>.broadcast();
      addTearDown(updates.close);
      final serviceGate = Completer<void>();
      final device = FakeLocationDevice(
        permission: LocationAccess.granted,
        position: GeoCoordinate(latitude: 55.75, longitude: 37.61),
        positionUpdates: updates,
        serviceGate: serviceGate,
      );
      final groups = [
        _locatedGroup(
          id: 'map-share-notify-opening',
          now: now,
          members: [GroupMember(id: sessionUserId!, name: 'Вы')],
        ),
      ];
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
      addTearDown(sharing.dispose);
      sharing.start();
      sharing.didChangeAppLifecycleState(AppLifecycleState.resumed);
      final opening = sharing.settle();
      await tester.pump();
      expect(device.watches, 0);

      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: DeviceLocationProvider(device: device),
            group: groups.single,
          ),
        ),
      );
      await tester.pump();

      serviceGate.complete();
      await opening;
      await sharing.settle();
      await tester.pump();

      expect(device.watches, 1);
      sharing.dispose();
    },
  );

  testWidgets(
    'late sharing GPS start after permission does not open a second watch',
    (tester) async {
      final now = DateTime.now();
      final updates = StreamController<LocationFix>.broadcast();
      addTearDown(updates.close);
      final device = FakeLocationDevice(
        permission: LocationAccess.denied,
        afterRequest: LocationAccess.denied,
        position: GeoCoordinate(latitude: 55.75, longitude: 37.61),
        positionUpdates: updates,
      );
      final groups = [
        _locatedGroup(
          id: 'map-share-late-gps',
          now: now,
          members: [GroupMember(id: sessionUserId!, name: 'Вы')],
        ),
      ];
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
      addTearDown(sharing.dispose);
      sharing.start();
      sharing.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await sharing.settle();
      expect(device.watches, 0);

      device.afterRequest = LocationAccess.granted;
      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: DeviceLocationProvider(device: device),
            group: groups.single,
          ),
        ),
      );
      await tester.pump();
      await sharing.settle();
      await tester.pump();

      expect(device.watches, 1);

      await _emitDeviceFix(
        tester,
        updates,
        LocationFix(
          latitude: 55.752,
          longitude: 37.612,
          accuracyMeters: 5,
          capturedAt: now.add(const Duration(seconds: 2)),
        ),
      );
      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(55.752, 37.612),
      );
      expect(device.watches, 1);
      sharing.dispose();
    },
  );

  testWidgets(
    'late sharing.start while map is open moves marker with one GPS watch',
    (tester) async {
      final now = DateTime.now();
      final updates = StreamController<LocationFix>.broadcast();
      addTearDown(updates.close);
      final device = FakeLocationDevice(
        permission: LocationAccess.granted,
        position: GeoCoordinate(latitude: 55.75, longitude: 37.61),
        positionUpdates: updates,
      );
      final group = _locatedGroup(
        id: 'map-late-sharing-start',
        now: now,
        members: [GroupMember(id: sessionUserId!, name: 'Вы')],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: DeviceLocationProvider(device: device),
            group: group,
          ),
        ),
      );
      await tester.pump();
      expect(device.watches, 0);
      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(55.75, 37.61),
      );

      final sharing = await _startMapSharing(device: device, groups: [group]);
      addTearDown(sharing.dispose);
      await tester.pump();
      await sharing.settle();

      expect(device.watches, 1);

      await _emitDeviceFix(
        tester,
        updates,
        LocationFix(
          latitude: 55.753,
          longitude: 37.613,
          accuracyMeters: 5,
          capturedAt: now.add(const Duration(seconds: 1)),
        ),
      );
      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(55.753, 37.613),
      );
      expect(device.watches, 1);
      sharing.dispose();
    },
  );

  testWidgets(
    'closing map before late sharing.start leaves no map listener',
    (tester) async {
      final now = DateTime.now();
      final updates = StreamController<LocationFix>.broadcast();
      addTearDown(updates.close);
      final device = FakeLocationDevice(
        permission: LocationAccess.granted,
        position: GeoCoordinate(latitude: 55.75, longitude: 37.61),
        positionUpdates: updates,
      );
      final group = _locatedGroup(
        id: 'map-close-before-sharing',
        now: now,
        members: [GroupMember(id: sessionUserId!, name: 'Вы')],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: DeviceLocationProvider(device: device),
            group: group,
          ),
        ),
      );
      await tester.pump();
      expect(device.watches, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      final sharing = await _startMapSharing(device: device, groups: [group]);
      addTearDown(sharing.dispose);
      expect(device.watches, 1);

      await _emitDeviceFix(
        tester,
        updates,
        LocationFix(
          latitude: 55.9,
          longitude: 37.9,
          accuracyMeters: 5,
          capturedAt: now.add(const Duration(seconds: 1)),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(device.watches, 1);
      sharing.dispose();
    },
  );

  testWidgets(
    'map rebinds to a new sharing instance without reopening',
    (tester) async {
      final now = DateTime.now();
      final firstUpdates = StreamController<LocationFix>.broadcast();
      final secondUpdates = StreamController<LocationFix>.broadcast();
      addTearDown(firstUpdates.close);
      addTearDown(secondUpdates.close);
      final device = FakeLocationDevice(
        permission: LocationAccess.granted,
        position: GeoCoordinate(latitude: 55.75, longitude: 37.61),
        positionUpdates: firstUpdates,
      );
      final group = _locatedGroup(
        id: 'map-sharing-rebind',
        now: now,
        members: [GroupMember(id: sessionUserId!, name: 'Вы')],
      );
      final first = await _startMapSharing(device: device, groups: [group]);

      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: DeviceLocationProvider(device: device),
            group: group,
          ),
        ),
      );
      await tester.pump();
      await first.settle();
      expect(device.activeWatches, 1);
      expect(activeSharingFanOutHasListener(), isTrue);

      await _emitDeviceFix(
        tester,
        firstUpdates,
        LocationFix(
          latitude: 55.751,
          longitude: 37.611,
          accuracyMeters: 5,
          capturedAt: now.add(const Duration(seconds: 1)),
        ),
      );
      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(55.751, 37.611),
      );

      first.dispose();
      await tester.pump();
      expect(device.activeWatches, 0);
      expect(activeSharingFanOutHasListener(), isFalse);

      device.positionUpdates = secondUpdates;
      final second = await _startMapSharing(device: device, groups: [group]);
      addTearDown(second.dispose);
      await tester.pump();
      await second.settle();
      expect(device.watches, 2);
      expect(device.activeWatches, 1);
      expect(activeSharingFanOutHasListener(), isTrue);

      // Старый upstream больше не питает карту.
      await _emitDeviceFix(
        tester,
        firstUpdates,
        LocationFix(
          latitude: 50.0,
          longitude: 30.0,
          accuracyMeters: 5,
          capturedAt: now.add(const Duration(seconds: 2)),
        ),
      );
      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(55.751, 37.611),
      );

      await _emitDeviceFix(
        tester,
        secondUpdates,
        LocationFix(
          latitude: 55.752,
          longitude: 37.612,
          accuracyMeters: 5,
          capturedAt: now.add(const Duration(seconds: 3)),
        ),
      );
      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(55.752, 37.612),
      );
      // Гонку «onDone старого fan-out после bind нового» здесь не фиксируем:
      // close() отдаёт done асинхронно, но порядок относительно start()+listen
      // из теста надёжно не задать без тестового хука в подписку карты.
      second.dispose();
      await tester.pump();
      expect(device.activeWatches, 0);
    },
  );

  testWidgets('user change with same group id resets own marker tracking', (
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
    final group = _locatedGroup(
      id: 'map-user-switch',
      now: now,
      members: [
        GroupMember(id: 'fixture-user', name: 'Вы'),
        GroupMember(id: 'other-user', name: 'Друг'),
      ],
    );
    final sharing = await _startMapSharing(device: device, groups: [group]);
    addTearDown(sharing.dispose);
    late StateSetter hostSetState;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            hostSetState = setState;
            return GroupMapScreen(
              locationProvider: DeviceLocationProvider(device: device),
              group: group,
            );
          },
        ),
      ),
    );
    await tester.pump();
    await sharing.settle();
    expect(_semantics('Ваше местоположение'), findsOneWidget);
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(55.75, 37.61),
    );

    readSessionUserId = () => 'other-user';
    hostSetState(() {});
    await tester.pump();
    await sharing.settle();

    expect(_semantics('Ваше местоположение'), findsNothing);

    await _emitDeviceFix(
      tester,
      updates,
      LocationFix(
        latitude: 55.8,
        longitude: 37.7,
        accuracyMeters: 5,
        capturedAt: now.add(const Duration(seconds: 1)),
      ),
    );
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(55.8, 37.7),
    );
    sharing.dispose();
  });

  testWidgets(
    'sessionEpoch UID change resets tracking without parent rebuild',
    (tester) async {
      final now = DateTime.now();
      final updates = StreamController<LocationFix>.broadcast();
      addTearDown(updates.close);
      final oldRead = Completer<GeoCoordinate>();
      final newRead = Completer<GeoCoordinate>();
      final device = FakeLocationDevice(
        permission: LocationAccess.granted,
        readCompleters: [oldRead, newRead],
        positionUpdates: updates,
      );
      final group = _locatedGroup(
        id: 'map-session-epoch',
        now: now,
        members: [
          GroupMember(id: 'fixture-user', name: 'Вы'),
          GroupMember(id: 'other-user', name: 'Друг'),
        ],
      );
      final sharing = await _startMapSharing(device: device, groups: [group]);
      addTearDown(sharing.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: DeviceLocationProvider(device: device),
            group: group,
          ),
        ),
      );
      await tester.pump();
      await sharing.settle();
      expect(device.reads, 1);
      expect(_semantics('Ваше местоположение'), findsNothing);

      // Epoch без смены UID не перезапускает tracking (ждём oldRead).
      final epochBefore = sessionEpoch.value;
      sessionEpoch.value++;
      await tester.pump();
      expect(sessionEpoch.value, epochBefore + 1);
      expect(device.reads, 1);
      expect(_semantics('Ваше местоположение'), findsNothing);

      // Смена UID только через sessionEpoch, без setState родителя.
      readSessionUserId = () => 'other-user';
      sessionEpoch.value++;
      await tester.pump();
      expect(device.reads, 2);

      oldRead.complete(GeoCoordinate(latitude: 50.0, longitude: 30.0));
      await tester.pump();
      await tester.pump();
      expect(_semantics('Ваше местоположение'), findsNothing);

      newRead.complete(GeoCoordinate(latitude: 55.81, longitude: 37.71));
      await tester.pump();
      await tester.pump();
      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(55.81, 37.71),
      );
      sharing.dispose();
    },
  );

  testWidgets(
    'early stream fix centers camera once when map is otherwise empty',
    (tester) async {
      final now = DateTime.now();
      final updates = StreamController<LocationFix>.broadcast();
      addTearDown(updates.close);
      final gate = Completer<GeoCoordinate>();
      final device = FakeLocationDevice(
        permission: LocationAccess.granted,
        readGate: gate,
        positionUpdates: updates,
      );
      final group = _locatedGroup(
        id: 'map-early-stream-camera',
        now: now,
        members: [GroupMember(id: sessionUserId!, name: 'Вы')],
      );
      final sharing = await _startMapSharing(device: device, groups: [group]);
      addTearDown(sharing.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: GroupMapScreen(
            locationProvider: DeviceLocationProvider(device: device),
            group: group,
          ),
        ),
      );
      await tester.pump();
      await sharing.settle();

      await _emitDeviceFix(
        tester,
        updates,
        LocationFix(
          latitude: 59.93,
          longitude: 30.31,
          accuracyMeters: 5,
          capturedAt: now.add(const Duration(seconds: 1)),
        ),
      );

      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(59.93, 30.31),
      );
      expect(_camera(tester).center, const LatLng(59.93, 30.31));
      expect(_camera(tester).zoom, 13);

      await _emitDeviceFix(
        tester,
        updates,
        LocationFix(
          latitude: 60.0,
          longitude: 30.0,
          accuracyMeters: 5,
          capturedAt: now.add(const Duration(seconds: 2)),
        ),
      );
      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(60.0, 30.0),
      );
      expect(_camera(tester).center, const LatLng(59.93, 30.31));

      gate.complete(GeoCoordinate(latitude: 50.0, longitude: 40.0));
      await tester.pump();
      await tester.pump();
      expect(
        _markerPoint(tester, 'Ваше местоположение'),
        const LatLng(60.0, 30.0),
      );
      expect(_camera(tester).center, const LatLng(59.93, 30.31));
      sharing.dispose();
    },
  );

  testWidgets('other member realtime updates still move their marker', (
    tester,
  ) async {
    final now = DateTime.now();
    final updates = StreamController<LocationFix>.broadcast();
    addTearDown(updates.close);
    final locations = _LiveLocations(
      loaded: [
        GroupMemberLocation(
          memberId: 'maria',
          coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
          updatedAt: now,
        ),
      ],
    );
    addTearDown(locations.updates.close);
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      position: GeoCoordinate(latitude: 55.75, longitude: 37.61),
      positionUpdates: updates,
    );
    final group = _locatedGroup(
      id: 'map-device-others',
      now: now,
      members: [
        GroupMember(id: sessionUserId!, name: 'Вы'),
        GroupMember(id: 'maria', name: 'Мария'),
      ],
      locations: [
        GroupMemberLocation(
          memberId: 'maria',
          coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
          updatedAt: now,
        ),
      ],
    );
    final sharing = await _startMapSharing(device: device, groups: [group]);
    addTearDown(sharing.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          locations: locations,
          group: group,
        ),
      ),
    );
    await tester.pump();
    await sharing.settle();
    await tester.pump();

    expect(
      _markerPoint(tester, 'Позиция участника: Мария'),
      const LatLng(55.7558, 37.6173),
    );

    locations.updates.add(
      GroupMemberLocation(
        memberId: 'maria',
        coordinate: GeoCoordinate(latitude: 55.76, longitude: 37.63),
        updatedAt: now.add(const Duration(seconds: 5)),
      ),
    );
    await tester.pump();
    expect(
      _markerPoint(tester, 'Позиция участника: Мария'),
      const LatLng(55.76, 37.63),
    );
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(55.75, 37.61),
    );
    sharing.dispose();
  });

  testWidgets('own position does not clear another member card', (
    tester,
  ) async {
    final now = DateTime.now();
    final gate = Completer<GeoCoordinate>();
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      readGate: gate,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: _locatedGroup(
            id: 'map-device-selection',
            now: now,
            members: [
              GroupMember(id: sessionUserId!, name: 'Вы'),
              GroupMember(id: 'maria', name: 'Мария'),
            ],
            locations: [
              GroupMemberLocation(
                memberId: 'maria',
                coordinate: GeoCoordinate(
                  latitude: 55.7558,
                  longitude: 37.6173,
                ),
                updatedAt: now.subtract(const Duration(minutes: 4)),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Мария'));
    await tester.pump();
    expect(_detailName('Мария'), findsOneWidget);
    expect(find.textContaining('Обновлено:'), findsOneWidget);

    gate.complete(GeoCoordinate(latitude: 55.7539, longitude: 37.6208));
    await tester.pump();
    await tester.pump();

    expect(device.requests, 0);
    expect(_detailName('Мария'), findsOneWidget);
    expect(find.textContaining('Обновлено:'), findsOneWidget);
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(55.7539, 37.6208),
    );
    expect(find.text('На карте: 2 участника'), findsNothing);
  });

  test('device camera moves only when nobody else is visible', () {
    expect(
      cameraUpdateForDevicePosition(otherParticipantVisible: false),
      DeviceCameraUpdate.moveToDevice,
    );
    expect(
      cameraUpdateForDevicePosition(otherParticipantVisible: true),
      DeviceCameraUpdate.keep,
    );
  });

  testWidgets('device position centers an otherwise empty map', (tester) async {
    final now = DateTime.now();
    const fresh = LatLng(59.93, 30.31);
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      position: GeoCoordinate(
        latitude: fresh.latitude,
        longitude: fresh.longitude,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: _locatedGroup(
            id: 'map-device-empty-camera',
            now: now,
            members: [GroupMember(id: sessionUserId!, name: 'Вы')],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(device.requests, 0);
    expect(_markerPoint(tester, 'Ваше местоположение'), fresh);
    final camera = _camera(tester);
    expect(camera.center, fresh);
    expect(camera.zoom, 13);
  });

  testWidgets('device position keeps the camera when someone else is visible', (
    tester,
  ) async {
    final now = DateTime.now();
    const maria = LatLng(55.7558, 37.6173);
    final gate = Completer<GeoCoordinate>();
    final device = FakeLocationDevice(
      permission: LocationAccess.granted,
      readGate: gate,
      position: GeoCoordinate(latitude: 59.93, longitude: 30.31),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: DeviceLocationProvider(device: device),
          group: _locatedGroup(
            id: 'map-device-keep-camera',
            now: now,
            members: [
              GroupMember(id: sessionUserId!, name: 'Вы'),
              GroupMember(id: 'maria', name: 'Мария'),
            ],
            locations: [
              GroupMemberLocation(
                memberId: 'maria',
                coordinate: GeoCoordinate(
                  latitude: maria.latitude,
                  longitude: maria.longitude,
                ),
                updatedAt: now,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final before = _camera(tester);

    gate.complete(GeoCoordinate(latitude: 59.93, longitude: 30.31));
    await tester.pump();
    await tester.pump();

    expect(device.requests, 0);
    expect(
      _markerPoint(tester, 'Ваше местоположение'),
      const LatLng(59.93, 30.31),
    );
    expect(_camera(tester).center, before.center);
    expect(_camera(tester).zoom, before.zoom);
    expect(_camera(tester).center, isNot(const LatLng(59.93, 30.31)));
  });

  testWidgets('a planned group does not build the map', (tester) async {
    final now = DateTime.now();
    final planned = group(
      id: 'map-planned',
      name: 'Позже',
      startsAt: now.add(const Duration(days: 1)),
      endsAt: now.add(const Duration(days: 2)),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(locationProvider: _silentLocation, group: planned),
      ),
    );
    await tester.pump();

    expect(
      find.text('Карта доступна только в активной группе.'),
      findsOneWidget,
    );
    expect(find.byType(FlutterMap), findsNothing);
    expect(find.text('Тестовая точка на карте'), findsNothing);
  });

  testWidgets('a loaded member location appears as that member marker', (
    tester,
  ) async {
    final now = DateTime.now();
    final active = GeoGroup(
      id: 'map-loaded',
      name: 'Прогулка',
      createdAt: now.subtract(const Duration(days: 1)),
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      members: [GroupMember(id: 'maria', name: 'Мария')],
    );
    final loaded = GroupMemberLocation(
      memberId: 'maria',
      coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
      updatedAt: now,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          locations: _MemoryLocations([loaded]),
          group: active,
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('Мария'), findsOneWidget);
    expect(find.byIcon(Icons.location_on), findsOneWidget);
    expect(active.memberLocations, isEmpty);
  });

  testWidgets('a failed location load keeps the original markers', (
    tester,
  ) async {
    final now = DateTime.now();
    final active = GeoGroup(
      id: 'map-load-failed',
      name: 'Прогулка',
      createdAt: now.subtract(const Duration(days: 1)),
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      members: [GroupMember(id: 'maria', name: 'Мария')],
      memberLocations: [
        GroupMemberLocation(
          memberId: 'maria',
          coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
          updatedAt: now,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          locations: _MemoryLocations(
            const [],
            error: StateError('locations failed'),
          ),
          group: active,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(FlutterMap), findsOneWidget);
    expect(find.byTooltip('Мария'), findsOneWidget);
    expect(active.memberLocations, hasLength(1));
  });

  testWidgets('an active map loads locations once', (tester) async {
    final now = DateTime.now();
    final active = GeoGroup(
      id: 'map-load-once',
      name: 'Прогулка',
      createdAt: now.subtract(const Duration(days: 1)),
      startsAt: now.subtract(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
      members: [GroupMember(id: 'maria', name: 'Мария')],
    );
    final locations = _CountingLocations();

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          locations: locations,
          group: active,
        ),
      ),
    );

    expect(locations.loads, 1);

    await tester.pump();

    expect(locations.loads, 1);
  });

  testWidgets('a realtime location appears on the open map', (tester) async {
    final now = DateTime.now();
    final locations = _LiveLocations();
    final active = _locatedGroup(
      id: 'map-live',
      now: now,
      members: [GroupMember(id: 'maria', name: 'Мария')],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          locations: locations,
          group: active,
        ),
      ),
    );
    await tester.pump();

    locations.updates.add(
      GroupMemberLocation(
        memberId: 'maria',
        coordinate: GeoCoordinate(latitude: 55.76, longitude: 37.62),
        updatedAt: now,
      ),
    );
    await tester.pump();

    expect(find.byTooltip('Мария'), findsOneWidget);
    expect(
      _markerPoint(tester, 'Позиция участника: Мария'),
      const LatLng(55.76, 37.62),
    );
    expect(active.memberLocations, isEmpty);
  });

  testWidgets('a newer realtime location replaces the marker', (tester) async {
    final now = DateTime.now();
    final locations = _LiveLocations(
      loaded: [
        GroupMemberLocation(
          memberId: 'maria',
          coordinate: GeoCoordinate(latitude: 55.75, longitude: 37.61),
          updatedAt: now.subtract(const Duration(minutes: 5)),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          locations: locations,
          group: _locatedGroup(
            id: 'map-move',
            now: now,
            members: [GroupMember(id: 'maria', name: 'Мария')],
          ),
        ),
      ),
    );
    await tester.pump();

    locations.updates.add(
      GroupMemberLocation(
        memberId: 'maria',
        coordinate: GeoCoordinate(latitude: 55.8, longitude: 37.7),
        updatedAt: now,
      ),
    );
    await tester.pump();

    expect(
      _markerPoint(tester, 'Позиция участника: Мария'),
      const LatLng(55.8, 37.7),
    );
  });

  testWidgets('a realtime location of an unknown member is ignored', (
    tester,
  ) async {
    final now = DateTime.now();
    final locations = _LiveLocations();

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          locations: locations,
          group: _locatedGroup(
            id: 'map-unknown',
            now: now,
            members: [GroupMember(id: 'maria', name: 'Мария')],
          ),
        ),
      ),
    );
    await tester.pump();

    locations.updates.add(
      GroupMemberLocation(
        memberId: 'stranger',
        coordinate: GeoCoordinate(latitude: 55.8, longitude: 37.7),
        updatedAt: now,
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Мария'), findsNothing);
    expect(find.byIcon(Icons.location_on), findsNothing);
  });

  testWidgets('a stale snapshot does not replace a newer realtime location', (
    tester,
  ) async {
    final now = DateTime.now();
    final gate = Completer<List<GroupMemberLocation>>();
    final locations = _LiveLocations(loadGate: gate);

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          locations: locations,
          group: _locatedGroup(
            id: 'map-race',
            now: now,
            members: [GroupMember(id: 'maria', name: 'Мария')],
          ),
        ),
      ),
    );

    locations.updates.add(
      GroupMemberLocation(
        memberId: 'maria',
        coordinate: GeoCoordinate(latitude: 55.81, longitude: 37.71),
        updatedAt: now,
      ),
    );
    await tester.pump();
    gate.complete([
      GroupMemberLocation(
        memberId: 'maria',
        coordinate: GeoCoordinate(latitude: 55.7, longitude: 37.6),
        updatedAt: now.subtract(const Duration(minutes: 10)),
      ),
    ]);
    await tester.pump();

    expect(
      _markerPoint(tester, 'Позиция участника: Мария'),
      const LatLng(55.81, 37.71),
    );
  });

  testWidgets('a late event from the previous map source is ignored', (
    tester,
  ) async {
    final now = DateTime.now();
    final first = _LiveLocations();
    final second = _LiveLocations();

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          locations: first,
          group: _locatedGroup(
            id: 'map-first',
            now: now,
            members: [GroupMember(id: 'maria', name: 'Мария')],
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          locations: second,
          group: _locatedGroup(
            id: 'map-second',
            now: now,
            members: [GroupMember(id: 'alexey', name: 'Алексей')],
          ),
        ),
      ),
    );

    first.updates.add(
      GroupMemberLocation(
        memberId: 'maria',
        coordinate: GeoCoordinate(latitude: 55.76, longitude: 37.62),
        updatedAt: now,
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Мария'), findsNothing);
    expect(find.byIcon(Icons.location_on), findsNothing);
  });

  testWidgets('a realtime error keeps the current marker', (tester) async {
    final now = DateTime.now();
    final locations = _LiveLocations();
    final active = _locatedGroup(
      id: 'map-error',
      now: now,
      members: [GroupMember(id: 'maria', name: 'Мария')],
      locations: [
        GroupMemberLocation(
          memberId: 'maria',
          coordinate: GeoCoordinate(latitude: 55.75, longitude: 37.61),
          updatedAt: now,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapScreen(
          locationProvider: _silentLocation,
          locations: locations,
          group: active,
        ),
      ),
    );
    await tester.pump();

    locations.updates.addError(StateError('realtime failed'));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Мария'), findsOneWidget);
    expect(
      _markerPoint(tester, 'Позиция участника: Мария'),
      const LatLng(55.75, 37.61),
    );
  });
}

GeoGroup _twoActiveMembers(DateTime now) {
  return GeoGroup(
    id: 'map-tap',
    name: 'Прогулка',
    createdAt: now.subtract(const Duration(days: 1)),
    startsAt: now.subtract(const Duration(hours: 1)),
    endsAt: now.add(const Duration(hours: 2)),
    members: [
      GroupMember(id: 'maria', name: 'Мария'),
      GroupMember(id: 'alexey', name: 'Алексей'),
    ],
    memberLocations: [
      GroupMemberLocation(
        memberId: 'maria',
        coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
        updatedAt: now.subtract(const Duration(minutes: 5)),
      ),
      GroupMemberLocation(
        memberId: 'alexey',
        coordinate: GeoCoordinate(latitude: 55.749, longitude: 37.605),
        updatedAt: now.subtract(const Duration(minutes: 8)),
      ),
    ],
  );
}

Finder _positionLabel(String name) {
  return _semantics('Позиция участника: $name');
}

Finder _semantics(String label, {bool skipOffstage = true}) {
  return find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.label == label,
    skipOffstage: skipOffstage,
  );
}

Icon _pin(WidgetTester tester, String label) {
  return tester.widget<Icon>(
    find.descendant(
      of: _semantics(label),
      matching: find.byIcon(Icons.location_on),
    ),
  );
}

ColorScheme _mapScheme(WidgetTester tester) {
  return Theme.of(tester.element(find.byType(GroupMapScreen))).colorScheme;
}

bool _hasSurfaceOutline(WidgetTester tester, Icon pin) {
  return pin.shadows?.any(
        (shadow) => shadow.color == _mapScheme(tester).surface,
      ) ??
      false;
}

/// Имя в карточке выбранного участника (не плашка на маркере, fontSize 12).
Finder _detailName(String name) {
  return find.byWidgetPredicate(
    (widget) =>
        widget is Text &&
        widget.data == name &&
        (widget.style?.fontSize ?? 0) > 12,
  );
}

LatLng _markerPoint(WidgetTester tester, String label) {
  return _markerFor(tester, label).point;
}

MapCamera _camera(WidgetTester tester) {
  return MapController.of(tester.element(find.byType(MarkerLayer))).camera;
}

Icon _configuredPin(WidgetTester tester, String label) {
  final icon = _iconIn(_markerFor(tester, label).child);
  if (icon == null) {
    throw StateError('У маркера «$label» нет значка');
  }
  return icon;
}

Marker _markerFor(WidgetTester tester, String label) {
  final layer = tester.widget<MarkerLayer>(find.byType(MarkerLayer));
  for (final marker in layer.markers) {
    if (_semanticsLabel(marker.child) == label) {
      return marker;
    }
  }
  throw StateError('Маркер «$label» не найден');
}

Icon? _iconIn(Widget widget) {
  return switch (widget) {
    Icon() => widget,
    GestureDetector(:final child) when child != null => _iconIn(child),
    Tooltip(:final child) when child != null => _iconIn(child),
    Semantics(:final child) when child != null => _iconIn(child),
    Align(:final child) when child != null => _iconIn(child),
    SizedBox(:final child) when child != null => _iconIn(child),
    Center(:final child) when child != null => _iconIn(child),
    Padding(:final Widget child) => _iconIn(child),
    DecoratedBox(:final child) when child != null => _iconIn(child),
    ConstrainedBox(:final Widget child) => _iconIn(child),
    Positioned(:final Widget child) => _iconIn(child),
    Stack(:final children) =>
      children.map(_iconIn).whereType<Icon>().firstOrNull,
    _ => null,
  };
}

String? _semanticsLabel(Widget widget) {
  return switch (widget) {
    Semantics() => widget.properties.label,
    GestureDetector(:final child) when child != null => _semanticsLabel(child),
    Tooltip(:final child) when child != null => _semanticsLabel(child),
    SizedBox(:final child) when child != null => _semanticsLabel(child),
    Stack(:final children) =>
      children.map(_semanticsLabel).whereType<String>().firstOrNull,
    _ => null,
  };
}

class _SilentLocation implements CurrentLocationProvider {
  const _SilentLocation();

  @override
  Future<LocationAccess> ensurePermissionForJoin() async {
    return LocationAccess.unavailable;
  }

  @override
  Future<GeoCoordinate?> currentPosition() async => null;

  @override
  Stream<LocationFix> watchPositionFixes() => const Stream.empty();
}

const _silentLocation = _SilentLocation();

class _MemoryLocations implements LocationRepository {
  _MemoryLocations(this.locations, {this.error});

  final List<GroupMemberLocation> locations;
  final Object? error;

  @override
  Future<List<GroupMemberLocation>> loadGroupLocations(String groupId) async {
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

class _CountingLocations implements LocationRepository {
  var loads = 0;

  @override
  Future<List<GroupMemberLocation>> loadGroupLocations(String groupId) async {
    loads++;
    return const [];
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

class _LiveLocations implements LocationRepository {
  _LiveLocations({this.loaded = const [], this.loadGate});

  final List<GroupMemberLocation> loaded;
  final Completer<List<GroupMemberLocation>>? loadGate;
  final updates = StreamController<GroupMemberLocation>.broadcast(sync: true);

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
    return updates.stream;
  }

  @override
  Future<void> upsertMyLocation({
    required String groupId,
    required String userId,
    required GeoCoordinate coordinate,
  }) async {}
}

Future<ForegroundLocationSharing> _startMapSharing({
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

Future<void> _emitDeviceFix(
  WidgetTester tester,
  StreamController<LocationFix> updates,
  LocationFix fix,
) async {
  updates.add(fix);
  await tester.pump();
  await tester.pump();
}

GeoGroup _locatedGroup({
  required String id,
  required DateTime now,
  required List<GroupMember> members,
  List<GroupMemberLocation> locations = const [],
}) {
  return GeoGroup(
    id: id,
    name: 'Прогулка',
    createdAt: now.subtract(const Duration(days: 1)),
    startsAt: now.subtract(const Duration(hours: 1)),
    endsAt: now.add(const Duration(hours: 2)),
    members: members,
    memberLocations: locations,
  );
}

GeoGroup _samePoint({
  required String id,
  required DateTime now,
  required List<GroupMember> members,
}) {
  return GeoGroup(
    id: id,
    name: 'Одна точка',
    createdAt: now.subtract(const Duration(days: 1)),
    startsAt: now.subtract(const Duration(hours: 1)),
    endsAt: now.add(const Duration(hours: 2)),
    members: members,
    memberLocations: [
      for (final member in members)
        GroupMemberLocation(
          memberId: member.id,
          coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
          updatedAt: now,
        ),
    ],
  );
}

GeoGroup _organizerAndParticipant(DateTime now) {
  return GeoGroup(
    id: 'map-roles',
    name: 'Роли',
    createdAt: now.subtract(const Duration(days: 1)),
    startsAt: now.subtract(const Duration(hours: 1)),
    endsAt: now.add(const Duration(hours: 2)),
    members: [
      GroupMember(id: 'maria', name: 'Мария', role: MemberRole.organizer),
      GroupMember(id: 'alexey', name: 'Алексей'),
    ],
    memberLocations: [
      GroupMemberLocation(
        memberId: 'maria',
        coordinate: GeoCoordinate(latitude: 55.7558, longitude: 37.6173),
        updatedAt: now.subtract(const Duration(minutes: 3)),
      ),
      GroupMemberLocation(
        memberId: 'alexey',
        coordinate: GeoCoordinate(latitude: 55.749, longitude: 37.605),
        updatedAt: now.subtract(const Duration(minutes: 6)),
      ),
    ],
  );
}

GeoGroup _currentUserOrganizer(DateTime now) {
  return GeoGroup(
    id: 'map-self-organizer',
    name: 'Сам организатор',
    createdAt: now.subtract(const Duration(days: 1)),
    startsAt: now.subtract(const Duration(hours: 1)),
    endsAt: now.add(const Duration(hours: 2)),
    members: [
      GroupMember(
        id: sessionUserId!,
        name: 'Вы',
        role: MemberRole.organizer,
      ),
      GroupMember(id: 'alexey', name: 'Алексей'),
    ],
    memberLocations: [
      GroupMemberLocation(
        memberId: sessionUserId!,
        coordinate: GeoCoordinate(latitude: 55.7539, longitude: 37.6208),
        updatedAt: now.subtract(const Duration(minutes: 2)),
      ),
      GroupMemberLocation(
        memberId: 'alexey',
        coordinate: GeoCoordinate(latitude: 55.749, longitude: 37.605),
        updatedAt: now.subtract(const Duration(minutes: 6)),
      ),
    ],
  );
}
