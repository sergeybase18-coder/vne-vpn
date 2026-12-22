/// Интерфейс к VPN-ядру (D-019). Реализация на платформе:
/// Android — VpnService + Go-артефакт (Xray-core + amneziawg-go, D-013) через gomobile;
/// Windows — служба + Wintun + тот же Go-артефакт (DLL).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'profiles.dart';
import 'ru_bypass.dart';

import 'package:flutter/services.dart';

import 'models.dart';

enum EngineStatus { stopped, starting, running, switching, failed, unavailable }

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

/// Native services own the TUN and health monitoring, including in background.
class MethodChannelVpnEngine implements VpnEngine {
  MethodChannelVpnEngine({required this.catalog, required this.settings});
  final ServerCatalog catalog;
  final VpnSettings settings;
  static const channel = MethodChannel('vne/engine');
  final snapshot = ValueNotifier<Map<String, dynamic>>({});
  late final Stream<EngineStatus> _status =
      Stream<void>.periodic(const Duration(seconds: 2))
          .asyncMap((_) async {
            try {
              final data = await call('status');
              snapshot.value = data;
              return EngineStatus.values.firstWhere(
                (s) => s.name == data['status'],
                orElse: () => EngineStatus.failed,
              );
            } catch (_) {
              snapshot.value = {'status': 'unavailable', 'killSwitch': false};
              return EngineStatus.unavailable;
            }
          })
          .asBroadcastStream(onCancel: (subscription) => subscription.cancel());
  static Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {
    final raw = await channel.invokeMethod<String>(method, jsonEncode(args));
    final data = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
    if (data['ok'] != true)
      throw PlatformException(
        code: 'VPN',
        message: data['error'] as String? ?? 'Ошибка VPN',
      );
    return data;
  }

  Map<String, dynamic> candidate(Candidate c) => {
    'id': c.server.id,
    'country': c.server.country.code,
    'protocol': c.protocol.name,
    'outbound': withSingleXmux(
      Map<String, dynamic>.from(c.server.configurations[c.protocol] ?? {}),
    ),
  };
  Map<String, dynamic> _args(Candidate c) => {
    ...candidate(c),
    'directDomains': ruBypassActive(settings.ruBypass, c.server.country.code)
        ? mergeUnique(settings.directDomains, ruDirectDomains)
        : settings.directDomains,
    'directIPs': settings.directIPs,
    'excludedApps': ruBypassActive(settings.ruBypass, c.server.country.code)
        ? mergeUnique(settings.excludedApps, ruBypassApps)
        : settings.excludedApps,
    'fallbacks': [
      for (final server in catalog.inCountry(c.server.country))
        for (final p in server.protocols)
          if (server.id != c.server.id || p != c.protocol)
            candidate(Candidate(server, p)),
    ],
  };
  Candidate? get activeCandidate {
    final data = snapshot.value;
    for (final server in catalog.servers) {
      if (server.id == data['id']) {
        for (final p in server.protocols) {
          if (p.name == data['protocol']) return Candidate(server, p);
        }
      }
    }
    return null;
  }

  @override
  Future<ProbeResult> probe(Candidate c) async {
    try {
      final r = await call('probe', candidate(c));
      return ProbeResult(
        ok: true,
        latencyMs: (r['latencyMs'] as num?)?.toInt(),
      );
    } catch (_) {
      return const ProbeResult(
        ok: false,
        error: 'Сервер не отвечает через VPN',
      );
    }
  }

  @override
  Future<void> start(Candidate c) async {
    await call('start', _args(c));
  }

  @override
  Future<void> switchTo(Candidate c) async {
    await call('switchTo', _args(c));
  }

  @override
  Future<void> stop() async {
    await call('stop');
  }

  @override
  Stream<EngineStatus> get status => _status;
}

/// Имитация ядра для интерфейса и тестов: [working] — кандидаты, которые «работают».
class FakeVpnEngine implements VpnEngine {
  FakeVpnEngine({
    Set<String>? working,
    this.delay = const Duration(milliseconds: 300),
  }) : working = working ?? {};

  final Set<String> working;
  final Duration delay;
  final _status = StreamController<EngineStatus>.broadcast();
  final List<String> started = [];

  @override
  Future<ProbeResult> probe(Candidate c) async {
    await Future<void>.delayed(delay);
    final ok = working.contains(c.toString());
    return ProbeResult(
      ok: ok,
      latencyMs: ok ? 30 : null,
      error: ok ? null : 'timeout',
    );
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
