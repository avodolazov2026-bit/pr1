import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import 'package:geo_groups/geo_coordinate.dart';

/// Итог проверки доступа. Не зависит от типов geolocator.
enum LocationAccess {
  /// Разрешение включает обновления вне экрана: Android «всегда» или аналог.
  granted,

  /// Разрешение только пока приложение на экране.
  ///
  /// Поток можно держать и после сворачивания, но система этого не гарантирует.
  whileInUse,
  denied,
  deniedForever,
  serviceDisabled,
  unavailable,
}

/// Источник текущей позиции устройства.
///
/// [ensurePermissionForJoin] — единственное место, где можно показать
/// системный запрос. [currentPosition] запрос не показывает.
/// [watchPositionFixes] — поток для UI; не пишет на сервер.
abstract class CurrentLocationProvider {
  Future<LocationAccess> ensurePermissionForJoin();

  Future<GeoCoordinate?> currentPosition();

  /// Непрерывные фиксации GPS. Ошибки потока не должны ронять подписчика.
  Stream<LocationFix> watchPositionFixes();
}

/// Порт системных служб геолокации. UI его не использует.
abstract class LocationDevice {
  Future<bool> isLocationServiceEnabled();

  Future<LocationAccess> checkPermission();

  Future<LocationAccess> requestPermission();

  Future<GeoCoordinate> getCurrentPosition();

  /// Поток позиций для переднего плана. Точность и время сохраняются.
  Stream<LocationFix> watchPositions();
}

/// Одно измерение устройства, ещё не прошедшее фильтр отправки.
class LocationFix {
  LocationFix({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.capturedAt,
  });

  final double latitude;
  final double longitude;
  final double accuracyMeters;
  final DateTime capturedAt;
}

class DeviceLocationProvider implements CurrentLocationProvider {
  DeviceLocationProvider({LocationDevice? device})
    : _device = device ?? GeolocatorLocationDevice();

  final LocationDevice _device;

  @override
  Future<LocationAccess> ensurePermissionForJoin() async {
    try {
      if (!await _device.isLocationServiceEnabled()) {
        return LocationAccess.serviceDisabled;
      }
      final status = await _device.checkPermission();
      if (status != LocationAccess.denied) {
        return status;
      }
      return await _device.requestPermission();
    } catch (_) {
      return LocationAccess.unavailable;
    }
  }

  @override
  Future<GeoCoordinate?> currentPosition() async {
    try {
      if (!await _device.isLocationServiceEnabled()) {
        return null;
      }
      if (!_usableAccess(await _device.checkPermission())) {
        return null;
      }
      return await _device.getCurrentPosition();
    } catch (_) {
      return null;
    }
  }

  @override
  Stream<LocationFix> watchPositionFixes() {
    try {
      return _device.watchPositions();
    } catch (_) {
      return const Stream<LocationFix>.empty();
    }
  }
}

class GeolocatorLocationDevice implements LocationDevice {
  @override
  Future<bool> isLocationServiceEnabled() {
    return Geolocator.isLocationServiceEnabled();
  }

  @override
  Future<LocationAccess> checkPermission() async {
    return _accessFrom(await Geolocator.checkPermission());
  }

  @override
  Future<LocationAccess> requestPermission() async {
    return _accessFrom(await Geolocator.requestPermission());
  }

  @override
  Future<GeoCoordinate> getCurrentPosition() async {
    final position = await Geolocator.getCurrentPosition();
    return GeoCoordinate(
      latitude: position.latitude,
      longitude: position.longitude,
    );
  }

  @override
  Stream<LocationFix> watchPositions() {
    return Geolocator.getPositionStream(
      locationSettings: _positionStreamSettings(),
    ).map(
      (position) => LocationFix(
        latitude: position.latitude,
        longitude: position.longitude,
        accuracyMeters: position.accuracy,
        capturedAt: position.timestamp,
      ),
    );
  }
}

LocationAccess _accessFrom(LocationPermission permission) {
  return switch (permission) {
    LocationPermission.always => LocationAccess.granted,
    LocationPermission.whileInUse => LocationAccess.whileInUse,
    LocationPermission.denied => LocationAccess.denied,
    LocationPermission.deniedForever => LocationAccess.deniedForever,
    LocationPermission.unableToDetermine => LocationAccess.unavailable,
  };
}

bool _usableAccess(LocationAccess access) {
  return access == LocationAccess.granted ||
      access == LocationAccess.whileInUse;
}

/// Настройки потока для уже подключённого geolocator.
///
/// Android показывает постоянное уведомление и поднимает приоритет процесса,
/// пока приложение свёрнуто. iOS просит фоновые обновления; для них нужно
/// разрешение «всегда» и режим location. Закрытое приложение не поднимается.
LocationSettings _positionStreamSettings() {
  if (kIsWeb) {
    return const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 0,
    );
  }
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Qunora передаёт позицию',
          notificationText:
              'Позиция обновляется для активных групп, пока приложение свёрнуто.',
          notificationChannelName: 'Передача позиции',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    case TargetPlatform.iOS:
      return AppleSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        pauseLocationUpdatesAutomatically: false,
        allowBackgroundLocationUpdates: true,
        showBackgroundLocationIndicator: true,
      );
    default:
      return const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
      );
  }
}
