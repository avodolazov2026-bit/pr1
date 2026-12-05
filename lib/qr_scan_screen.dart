import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'package:geo_groups/invite_link.dart';

/// Один распознанный код может закрыть этот маршрут только один раз.
/// Системный «Назад» во время остановки камеры помечает маршрут ушедшим,
/// и запоздалый результат его больше не закрывает.
class QrScanDelivery {
  var _accepted = false;
  var _left = false;

  bool get hasAccepted => _accepted;
  bool get hasLeft => _left;

  /// Текст приглашения, если маршрут ещё здесь и код проходит общее правило.
  String? accept(String raw) {
    if (_left || _accepted) {
      return null;
    }
    if (parseInviteQrPayload(raw) == null) {
      return null;
    }
    _accepted = true;
    return raw.trim();
  }

  /// Первый pop после [accept], пока маршрут не ушёл.
  bool takePop() {
    if (!_accepted || _left) {
      return false;
    }
    _left = true;
    return true;
  }

  void leave() {
    _left = true;
  }

  void resetAttempt() {
    if (_left) {
      return;
    }
    _accepted = false;
  }
}

/// Камера сканера. В тесте подменяется без платформенного плагина.
abstract class QrScanCamera {
  Widget buildPreview({
    required void Function(String? raw) onCode,
    required VoidCallback onRetry,
  });

  Future<void> stop();

  Future<void> dispose();
}

class _DeviceQrCamera implements QrScanCamera {
  _DeviceQrCamera()
    : _controller = MobileScannerController(
        formats: const [BarcodeFormat.qrCode],
      );

  final MobileScannerController _controller;

  @override
  Widget buildPreview({
    required void Function(String? raw) onCode,
    required VoidCallback onRetry,
  }) {
    return MobileScanner(
      controller: _controller,
      onDetect: (capture) {
        onCode(_firstRawValue(capture));
      },
      errorBuilder: (context, error) {
        final denied =
            error.errorCode == MobileScannerErrorCode.permissionDenied;
        return _ScanProblem(
          message: denied ? 'Нет доступа к камере' : 'Камера недоступна',
          onRetry: onRetry,
        );
      },
    );
  }

  @override
  Future<void> stop() => _controller.stop();

  @override
  Future<void> dispose() => _controller.dispose();
}

String? _firstRawValue(BarcodeCapture capture) {
  return capture.barcodes
      .map((barcode) => barcode.rawValue?.trim())
      .whereType<String>()
      .where((value) => value.isNotEmpty)
      .firstOrNull;
}

/// Камера для одного QR-кода. Успешный текст возвращается через [Navigator.pop].
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key, this.createCamera});

  final QrScanCamera Function()? createCamera;

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  final _delivery = QrScanDelivery();
  late QrScanCamera _camera;
  var _viewId = 0;
  String? _problem;

  @override
  void initState() {
    super.initState();
    _camera = _createCamera();
  }

  @override
  void dispose() {
    _delivery.leave();
    unawaited(_camera.dispose());
    super.dispose();
  }

  QrScanCamera _createCamera() {
    return widget.createCamera?.call() ?? _DeviceQrCamera();
  }

  void _retry() {
    final previous = _camera;
    _delivery.resetAttempt();
    setState(() {
      _problem = null;
      _viewId++;
      _camera = _createCamera();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(previous.dispose());
    });
  }

  void _onCode(String? raw) {
    if (_problem != null || !mounted) {
      return;
    }
    final value = raw?.trim();
    if (value == null || value.isEmpty || parseInviteQrPayload(value) == null) {
      unawaited(_stopWithProblem('Распознан не тот код'));
      return;
    }
    final accepted = _delivery.accept(value);
    if (accepted == null) {
      return;
    }
    unawaited(_stopAndPop(accepted));
  }

  Future<void> _stopWithProblem(String message) async {
    if (_problem != null || _delivery.hasAccepted || _delivery.hasLeft) {
      return;
    }
    _problem = message;
    try {
      await _camera.stop();
    } catch (_) {}
    if (!mounted || _delivery.hasLeft) {
      return;
    }
    setState(() {});
  }

  Future<void> _stopAndPop(String raw) async {
    try {
      await _camera.stop();
    } catch (_) {}
    if (!mounted || !_delivery.takePop()) {
      return;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      return;
    }
    Navigator.of(context).pop(raw);
  }

  void _close() {
    if (_delivery.hasAccepted || _delivery.hasLeft) {
      return;
    }
    _delivery.leave();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _delivery.leave();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: const Text('Сканирование QR'),
          actions: [TextButton(onPressed: _close, child: const Text('Назад'))],
        ),
        body: _problem == null
            ? KeyedSubtree(
                key: ValueKey(_viewId),
                child: _camera.buildPreview(onCode: _onCode, onRetry: _retry),
              )
            : _ScanProblem(message: _problem!, onRetry: _retry),
      ),
    );
  }
}

class _ScanProblem extends StatelessWidget {
  const _ScanProblem({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                message,
                style: Theme.of(context).textTheme.bodyLarge
                    ?.copyWith(color: Colors.white),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: onRetry, child: const Text('Повторить')),
            ],
          ),
        ),
      ),
    );
  }
}
