import 'dart:async';

import 'package:geo_groups/current_location_provider.dart';
import 'package:geo_groups/geo_coordinate.dart';

class FakeLocationDevice implements LocationDevice {
  FakeLocationDevice({
    this.servicesEnabled = true,
    this.permission = LocationAccess.denied,
    this.afterRequest = LocationAccess.denied,
    this.position,
    this.serviceError,
    this.readError,
    this.readGate,
    this.readCompleters,
    this.permissionRequestGate,
    this.serviceGate,
    this.positionUpdates,
  });

  bool servicesEnabled;
  LocationAccess permission;
  LocationAccess afterRequest;
  GeoCoordinate? position;
  Object? serviceError;
  Object? readError;
  Completer<GeoCoordinate>? readGate;

  /// Последовательные one-shot: каждый [getCurrentPosition] берёт следующий.
  List<Completer<GeoCoordinate>>? readCompleters;
  Completer<LocationAccess>? permissionRequestGate;
  Completer<void>? serviceGate;
  StreamController<LocationFix>? positionUpdates;

  int checks = 0;
  int requests = 0;
  int reads = 0;
  int watches = 0;

  /// Сколько [watchPositions] сейчас слушают (не суммарно открытых).
  int activeWatches = 0;
  var _readCompleterIndex = 0;

  @override
  Future<bool> isLocationServiceEnabled() async {
    final gate = serviceGate;
    if (gate != null) {
      await gate.future;
    }
    if (serviceError != null) {
      throw serviceError!;
    }
    return servicesEnabled;
  }

  @override
  Future<LocationAccess> checkPermission() async {
    checks++;
    return permission;
  }

  @override
  Future<LocationAccess> requestPermission() async {
    requests++;
    final gate = permissionRequestGate;
    if (gate != null) {
      return gate.future;
    }
    permission = afterRequest;
    return afterRequest;
  }

  @override
  Future<GeoCoordinate> getCurrentPosition() async {
    reads++;
    final completers = readCompleters;
    if (completers != null && _readCompleterIndex < completers.length) {
      return completers[_readCompleterIndex++].future;
    }
    final gate = readGate;
    if (gate != null) {
      return gate.future;
    }
    if (readError != null) {
      throw readError!;
    }
    final value = position;
    if (value == null) {
      throw StateError('Координата не задана');
    }
    return value;
  }

  @override
  Stream<LocationFix> watchPositions() {
    watches++;
    final upstream = positionUpdates;
    if (upstream == null) {
      return Stream<LocationFix>.multi((listener) {
        var held = true;
        void release() {
          if (!held) {
            return;
          }
          held = false;
          activeWatches--;
        }

        activeWatches++;
        listener.onCancel = () async {
          release();
        };
        scheduleMicrotask(() {
          if (!listener.isClosed) {
            listener.closeSync();
          }
          release();
        });
      });
    }
    return Stream<LocationFix>.multi((listener) {
      var held = true;
      void release() {
        if (!held) {
          return;
        }
        held = false;
        activeWatches--;
      }

      activeWatches++;
      final sub = upstream.stream.listen(
        listener.addSync,
        onError: (Object error, StackTrace stackTrace) {
          listener.addErrorSync(error, stackTrace);
        },
        onDone: () {
          release();
          if (!listener.isClosed) {
            listener.closeSync();
          }
        },
      );
      listener.onCancel = () async {
        release();
        await sub.cancel();
      };
    });
  }
}
