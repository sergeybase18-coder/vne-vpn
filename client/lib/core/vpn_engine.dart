/// Интерфейс к VPN-ядру (D-019). Реализация на платформе:
/// Android — VpnService + Go-артефакт (Xray-core + amneziawg-go, D-013) через gomobile;
/// Windows — служба + Wintun + тот же Go-артефакт (DLL).
library;

import 'dart:async';

import 'package:flutter/services.dart';

import 'models.dart';

enum EngineStatus { stopped, starting, running, failed }

abstract class VpnEngine {
  /// Настоящая проверка кандидата (handshake + загрузка ≥100 КБ, ARCHITECTURE.md §5.3).
  Future<ProbeResult> probe(Candidate c);

  /// Поднять туннель на кандидате. Kill switch включается до начала соединения.
  Future<void> start(Candidate c);

  /// Переключить туннель без разрыва kill switch (бесшовная смена кандидата).
  Future<void> switchTo(Candidate c);

  Future<void> stop();

  /// Статус туннеля от платформы (деградация, обрыв).
  Stream<EngineStatus> get status;
}

/// Реализация через платформенный канал (нативная часть — следующие этапы).
class MethodChannelVpnEngine implements VpnEngine {
  MethodChannelVpnEngine()
      : _ch = const MethodChannel('vne/engine'),
        _ev = const EventChannel('vne/engine/status');

  final MethodChannel _ch;
  final EventChannel _ev;

  Map<String, Object> _args(Candidate c) => {
        'server': c.server.id,
        'host': c.server.host,
        'protocol': c.protocol.name,
      };

  @override
  Future<ProbeResult> probe(Candidate c) async {
    final r = await _ch.invokeMapMethod<String, Object?>('probe', _args(c));
    return ProbeResult(
      ok: r?['ok'] == true,
      latencyMs: r?['latencyMs'] as int?,
      error: r?['error'] as String?,
    );
  }

  @override
  Future<void> start(Candidate c) => _ch.invokeMethod('start', _args(c));

  @override
  Future<void> switchTo(Candidate c) => _ch.invokeMethod('switchTo', _args(c));

  @override
  Future<void> stop() => _ch.invokeMethod('stop');

  @override
  Stream<EngineStatus> get status => _ev
      .receiveBroadcastStream()
      .map((e) => EngineStatus.values.firstWhere((s) => s.name == e, orElse: () => EngineStatus.failed));
}

/// Имитация ядра для интерфейса и тестов: [working] — кандидаты, которые «работают».
class FakeVpnEngine implements VpnEngine {
  FakeVpnEngine({Set<String>? working, this.delay = const Duration(milliseconds: 300)})
      : working = working ?? {};

  final Set<String> working;
  final Duration delay;
  final _status = StreamController<EngineStatus>.broadcast();
  final List<String> started = [];

  @override
  Future<ProbeResult> probe(Candidate c) async {
    await Future<void>.delayed(delay);
    final ok = working.contains(c.toString());
    return ProbeResult(ok: ok, latencyMs: ok ? 30 : null, error: ok ? null : 'timeout');
  }

  @override
  Future<void> start(Candidate c) async {
    started.add(c.toString());
    _status.add(EngineStatus.running);
  }

  @override
  Future<void> switchTo(Candidate c) => start(c);

  @override
  Future<void> stop() async => _status.add(EngineStatus.stopped);

  /// Для тестов: сымитировать обрыв туннеля.
  void simulateFailure() => _status.add(EngineStatus.failed);

  @override
  Stream<EngineStatus> get status => _status.stream;
}
