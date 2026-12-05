import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:geo_groups/current_location_provider.dart';
import 'package:geo_groups/geo_coordinate.dart';
import 'package:geo_groups/location_sharing_coordinator.dart';
import 'package:geo_groups/location_sharing_service.dart';

/// Сообщает уже запущенной передаче, что набор групп изменился.
///
/// До [ForegroundLocationSharing.start] вызов ничего не делает.
void notifySharingTargetsChanged() {
  _startedSharing?.onSharingTargetsChanged();
}

/// Тот же GPS-поток, что уже открыт для передачи. Не создаёт вторую подписку.
///
/// null, если [ForegroundLocationSharing] ещё не запущен. Отмена слушателя
/// карты не останавливает передачу на сервер.
Stream<LocationFix>? activeSharingPositionFixes() {
  return _startedSharing?.positionFixes;
}

/// Есть ли слушатели fan-out у текущего [ForegroundLocationSharing].
@visibleForTesting
bool activeSharingFanOutHasListener() {
  return _startedSharing?._positionFixes.hasListener ?? false;
}

/// Карта подписывается, чтобы подключиться к fan-out после позднего [start].
void addSharingStartedListener(void Function() listener) {
  _sharingStartedListeners.add(listener);
}

void removeSharingStartedListener(void Function() listener) {
  _sharingStartedListeners.remove(listener);
}

ForegroundLocationSharing? _startedSharing;
final List<void Function()> _sharingStartedListeners = <void Function()>[];

void _emitSharingStarted() {
  for (final listener in List<void Function()>.of(_sharingStartedListeners)) {
    listener();
  }
}

/// Держит GPS-поток, пока есть активная группа и процесс приложения жив.
///
/// Свёрнутое приложение поток не останавливает. Закрытие и снятие движка
/// останавливают. Разрешение запрашивается только на экране.
/// Непрерывность зависит от уведомления Android, разрешения «всегда» на iOS
/// и ограничений системы.
class ForegroundLocationSharing extends WidgetsBindingObserver {
  ForegroundLocationSharing({
    required this.coordinator,
    LocationDevice? device,
    DateTime Function()? now,
  }) : _device = device ?? GeolocatorLocationDevice(),
       _now = now ?? DateTime.now;

  final LocationSharingCoordinator coordinator;
  final LocationDevice _device;
  final DateTime Function() _now;

  StreamSubscription<LocationFix>? _positions;
  final _positionFixes = StreamController<LocationFix>.broadcast();
  Timer? _boundaryTimer;
  Future<void>? _evaluation;
  var _generation = 0;
  var _listenId = 0;
  var _resumed = false;
  var _inBackground = false;
  var _observing = false;
  var _disposed = false;
  var _sharing = false;
  var _opening = false;
  var _retryAfterOpen = false;
  var _sendsHeld = false;
  var _confirmTicket = 0;
  var _requestedThisResume = false;
  var _askedForBackground = false;

  /// Зеркало фиксаций из уже открытого [watchPositions], без повторного upsert.
  Stream<LocationFix> get positionFixes => _positionFixes.stream;

  /// Подписывается на жизненный цикл. Новый поток открывается только на экране.
  void start() {
    if (_observing || _disposed) {
      return;
    }
    _observing = true;
    _startedSharing = this;
    WidgetsBinding.instance.addObserver(this);
    // Карты без GPS-fallback подключаются к fan-out до открытия _positions.
    _emitSharingStarted();
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null) {
      return;
    }
    didChangeAppLifecycleState(state);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) {
      return;
    }
    _confirmTicket++;
    if (state == AppLifecycleState.resumed) {
      _resumed = true;
      _inBackground = false;
      if (_opening) {
        _retryAfterOpen = true;
        return;
      }
      _evaluation = _evaluate();
      return;
    }
    if (state == AppLifecycleState.detached) {
      _resumed = false;
      _inBackground = false;
      _generation++;
      _stopStream();
      _boundaryTimer?.cancel();
      return;
    }
    _resumed = false;
    _inBackground = true;
    if (_opening) {
      _retryAfterOpen = true;
      return;
    }
    _evaluation = _evaluate();
  }

  /// Завершает текущую проверку разрешений. Нужно тестам после смены состояния.
  Future<void> settle() => _evaluation ?? Future<void>.value();

  /// Пересчитывает цели после создания, вступления или загрузки групп.
  ///
  /// Пока сервис не запущен, ничего не делает и второй поток не открывает.
  /// В том же [AppLifecycleState.resumed] разрешение по-прежнему спрашивает
  /// не больше одного раза. Границу расписания заново ставит [_evaluate].
  void onSharingTargetsChanged() {
    if (_disposed || !_observing || !_alive) {
      return;
    }
    if (!coordinator.hasSharingTarget(_now())) {
      _stopBecauseNoTargets();
      return;
    }
    if (_opening) {
      _generation++;
      _confirmTicket++;
      _retryAfterOpen = true;
      _scheduleBoundary();
      return;
    }
    _evaluation = _evaluate();
  }

  void dispose() {
    _disposed = true;
    _resumed = false;
    _generation++;
    _confirmTicket++;
    _stopStream();
    _boundaryTimer?.cancel();
    if (!_positionFixes.isClosed) {
      _positionFixes.close();
    }
    if (identical(_startedSharing, this)) {
      _startedSharing = null;
    }
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
  }

  Future<void> _evaluate() async {
    if (_disposed || !_alive || _opening) {
      return;
    }
    final generation = _generation;
    if (!coordinator.hasSharingTarget(_now())) {
      _stopStream();
      _scheduleBoundary();
      return;
    }
    // Уже открытый поток сворачивание само по себе не закрывает и вторую
    // подписку не создаёт. Пока возврат не подтверждён, отправки ждут.
    // Повторное сворачивание не оставляет этот запрет до следующего открытия:
    // устаревшая проверка сменяется одной новой, без запроса разрешения.
    if (_positions != null) {
      if (!_resumed && !_sendsHeld) {
        _scheduleBoundary();
        return;
      }
      _opening = true;
      _sendsHeld = true;
      final ticket = ++_confirmTicket;
      try {
        await _confirmOpenStream(generation, ticket);
      } catch (_) {
        _failOpenStream(generation, ticket, null);
      } finally {
        _finishOpening(generation);
      }
      return;
    }
    if (!_canStart(generation)) {
      _scheduleBoundary();
      return;
    }
    _opening = true;
    try {
      final enabled = await _serviceEnabled();
      if (!_canStart(generation) || enabled != true) {
        return;
      }
      var access = await _readAccess();
      if (!_canStart(generation) || access == null) {
        return;
      }
      if (access == LocationAccess.denied) {
        if (_requestedThisResume) {
          return;
        }
        _requestedThisResume = true;
        try {
          await _device.requestPermission();
        } catch (_) {
          // Ответ запроса не используется: ниже читается фактический статус.
        }
        if (!_canStart(generation)) {
          return;
        }
        access = await _readAccess();
        if (!_canStart(generation) || access == null) {
          return;
        }
      }
      if (access == LocationAccess.whileInUse &&
          !_askedForBackground &&
          _canStart(generation)) {
        _askedForBackground = true;
        _requestedThisResume = true;
        try {
          await _device.requestPermission();
        } catch (_) {
          // Ошибка запроса не сохраняет и не отменяет прежний доступ.
        }
        if (!_canStart(generation)) {
          return;
        }
        access = await _readAccess();
      }
      if (!_canStart(generation) || access == null || !_canUse(access)) {
        return;
      }
      _sendsHeld = false;
      final listenId = _listenId;
      _positions = _device.watchPositions().listen(
        (fix) {
          if (listenId != _listenId) {
            return;
          }
          if (_usable(fix) && !_positionFixes.isClosed) {
            _positionFixes.add(fix);
          }
          _onFix(fix);
        },
        onError: (Object _, StackTrace _) {
          if (listenId != _listenId) {
            return;
          }
          _stopStream();
        },
      );
      _scheduleBoundary();
    } on MissingPluginException {
      _stopStream();
      _scheduleBoundary();
    } on PlatformException {
      _stopStream();
      _scheduleBoundary();
    } finally {
      _finishOpening(generation);
    }
  }

  /// Повторно читает разрешение уже открытой подписки. Новую не создаёт.
  ///
  /// До успеха этой проверки новые отправки не начинаются. Устаревший
  /// результат не снимает запрет и не сохраняет подписку.
  Future<void> _confirmOpenStream(int generation, int ticket) async {
    final enabled = await _serviceEnabled();
    if (!_attemptCurrent(generation, ticket)) {
      return;
    }
    if (enabled != true || !coordinator.hasSharingTarget(_now())) {
      _failOpenStream(generation, ticket, null);
      return;
    }
    final access = await _readAccess();
    if (!_attemptCurrent(generation, ticket)) {
      return;
    }
    if (access == null || !_canUse(access)) {
      _failOpenStream(generation, ticket, access);
      return;
    }
    if (!_attemptCurrent(generation, ticket)) {
      return;
    }
    if (_positions == null || !coordinator.hasSharingTarget(_now())) {
      _failOpenStream(generation, ticket, null);
      return;
    }
    _sendsHeld = false;
  }

  /// Любая ошибка службы — это неизвестный статус, а не сохранённый доступ.
  Future<bool?> _serviceEnabled() async {
    try {
      return await _device.isLocationServiceEnabled();
    } catch (_) {
      return null;
    }
  }

  bool _attemptCurrent(int generation, int ticket) {
    return ticket == _confirmTicket &&
        generation == _generation &&
        !_disposed &&
        _alive;
  }

  void _stopBecauseNoTargets() {
    _generation++;
    _confirmTicket++;
    _sendsHeld = true;
    _stopStream();
    if (_opening) {
      _retryAfterOpen = true;
      _scheduleBoundary();
      return;
    }
    _evaluation = _evaluate();
  }

  void _failOpenStream(int generation, int ticket, LocationAccess? access) {
    if (!_attemptCurrent(generation, ticket)) {
      return;
    }
    _sendsHeld = true;
    if (access == LocationAccess.denied ||
        access == LocationAccess.deniedForever) {
      _requestedThisResume = true;
    }
    _stopStream();
  }

  /// Фактический статус. null — проверка не удалась, доступ не считается сохранённым.
  Future<LocationAccess?> _readAccess() async {
    try {
      return await _device.checkPermission();
    } on MissingPluginException {
      rethrow;
    } on PlatformException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  void _finishOpening(int generation) {
    _opening = false;
    final retry = _retryAfterOpen || generation != _generation;
    _retryAfterOpen = false;
    if (!_disposed && _alive && retry) {
      _evaluation = _evaluate();
    } else if (_alive) {
      _scheduleBoundary();
    }
  }

  void _onFix(LocationFix fix) {
    if (!_alive || _sharing || _sendsHeld || !_usable(fix)) {
      return;
    }
    final sample = LocationSample(
      coordinate: _coordinate(fix),
      accuracyMeters: fix.accuracyMeters,
      capturedAt: fix.capturedAt,
    );
    if (!coordinator.hasSharingTarget(sample.capturedAt)) {
      _stopStream();
      _scheduleBoundary();
      return;
    }
    _sharing = true;
    _evaluation = coordinator.shareSample(sample).whenComplete(() {
      _sharing = false;
      if (!_alive) {
        return;
      }
      if (!coordinator.hasSharingTarget(_now())) {
        _stopStream();
      }
      _scheduleBoundary();
    });
  }

  void _scheduleBoundary() {
    _boundaryTimer?.cancel();
    _boundaryTimer = null;
    if (_disposed || !_alive) {
      return;
    }
    final moment = _now();
    final boundary = coordinator.nextSharingBoundary(moment);
    if (boundary == null) {
      return;
    }
    final delay = boundary.difference(moment);
    if (delay <= Duration.zero) {
      return;
    }
    _boundaryTimer = Timer(delay, () {
      if (!_alive) {
        return;
      }
      if (!coordinator.hasSharingTarget(_now())) {
        _stopBecauseNoTargets();
        return;
      }
      if (_opening) {
        _scheduleBoundary();
        return;
      }
      _evaluation = _evaluate();
    });
  }

  bool get _alive => !_disposed && (_resumed || _inBackground);

  bool _canStart(int generation) {
    return !_disposed &&
        _resumed &&
        generation == _generation &&
        coordinator.hasSharingTarget(_now());
  }

  bool _canUse(LocationAccess access) {
    return access == LocationAccess.granted ||
        access == LocationAccess.whileInUse;
  }

  void _stopStream() {
    _listenId++;
    final current = _positions;
    _positions = null;
    current?.cancel();
  }
}

bool _usable(LocationFix fix) {
  return fix.latitude.isFinite &&
      fix.longitude.isFinite &&
      fix.accuracyMeters.isFinite &&
      fix.accuracyMeters >= 0 &&
      fix.latitude >= -90 &&
      fix.latitude <= 90 &&
      fix.longitude >= -180 &&
      fix.longitude <= 180;
}

/// Собирает координату только после проверки границ.
GeoCoordinate _coordinate(LocationFix fix) {
  return GeoCoordinate(latitude: fix.latitude, longitude: fix.longitude);
}
