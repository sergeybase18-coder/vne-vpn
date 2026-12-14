/// Машина состояний подключения (состояния кольца — prototype/README.md;
/// выбор страны и резерв — ARCHITECTURE.md §5А, D-018).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'selection.dart';
import 'vpn_engine.dart';

enum ConnState { off, connecting, on, switching, error }

class ConnectionController extends ChangeNotifier {
  ConnectionController({
    required this.engine,
    required this.catalog,
    this.countrySelector = const CountrySelector(),
    this.deviceCountryCode,
  }) {
    _sub = engine.status.listen(_onEngineStatus);
  }

  final VpnEngine engine;
  final ServerCatalog catalog;
  final CountrySelector countrySelector;

  /// Страна устройства (SIM/сеть/регион ОС), без сторонней геолокации.
  String? deviceCountryCode;

  CountryChoice choice = const AutoCountry();
  ConnState state = ConnState.off;
  Country? country;
  Candidate? active;
  String? errorText;

  final Map<String, int> latencyByServer = {};
  final Map<String, int> latencyByCountry = {};
  final Set<String> backoff = {};

  /// Последний способ, который реально заработал: пробуется первым,
  /// чтобы не ждать отказов неработающих способов в той же сети.
  String? remembered;
  void Function(String)? onWorking;
  Country? _lastCountry;
  StreamSubscription<EngineStatus>? _sub;
  Future<void> _engineQueue = Future<void>.value();

  Future<void> _serializeEngine(Future<void> Function() operation) {
    final next = _engineQueue.then((_) => operation());
    _engineQueue = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return next;
  }

  int _attempt = 0; // защита от гонок при отмене

  void setChoice(CountryChoice c) {
    choice = c;
    if (c is ManualCountry) _lastCountry = c.country;
    notifyListeners();
    // Смена страны пользователем при активном туннеле — переподключение в новой стране.
    if (state == ConnState.on ||
        state == ConnState.switching ||
        state == ConnState.connecting) {
      connect(switching: true);
    }
  }

  Future<void> connect({bool switching = false}) async {
    final attempt = ++_attempt;
    final target = countrySelector.resolve(
      choice: choice,
      catalog: catalog,
      deviceCountryCode: deviceCountryCode,
      latencyByCountry: latencyByCountry,
      lastCountry: _lastCountry,
    );
    if (target == null) {
      _fail('Нет серверов для выбранного режима');
      return;
    }
    country = target;
    _lastCountry = target;
    _set(switching ? ConnState.switching : ConnState.connecting);
    await _tryInCountry(target, attempt, exclude: null);
  }

  /// Перебор кандидатов только в стране [c]; страна не меняется (D-018).
  Future<void> _tryInCountry(Country c, int attempt, {String? exclude}) async {
    final list = candidatesInCountry(
      country: c,
      catalog: catalog,
      latencyByServer: latencyByServer,
      backoff: backoff,
      rememberedForNetwork: remembered,
    ).where((x) => x.toString() != exclude);

    for (final cand in list) {
      if (attempt != _attempt) return; // отменено
      ProbeResult r;
      try {
        // Native start arms the TUN/kill switch before the first handshake and
        // verifies the real tunnel. Preflight probing here would delay protection.
        r = engine is MethodChannelVpnEngine
            ? const ProbeResult(ok: true)
            : await engine.probe(cand);
      } catch (_) {
        if (attempt != _attempt) return;
        backoff.add(cand.toString());
        continue;
      }
      if (attempt != _attempt) return;
      if (!r.ok) {
        backoff.add(cand.toString());
        continue;
      }
      if (r.latencyMs != null) latencyByServer[cand.server.id] = r.latencyMs!;
      try {
        await _serializeEngine(() async {
          if (attempt != _attempt) return;
          if (active == null) {
            await engine.start(cand);
          } else {
            await engine.switchTo(cand);
          }
          active = cand;
        });
      } catch (_) {
        if (attempt != _attempt) return;
        backoff.add(cand.toString());
        continue;
      }
      if (attempt != _attempt) return;
      active = cand;
      backoff.remove(cand.toString());
      _set(ConnState.on);
      return;
    }
    if (attempt != _attempt) return;
    _fail('Нет доступных серверов: ${c.name}. Выберите другую страну вручную.');
  }

  void _onEngineStatus(EngineStatus s) {
    final native = engine;
    if (native is MethodChannelVpnEngine) {
      // The service performs failover even when the Flutter window is closed.
      if (_stopping || state == ConnState.connecting) return;
      if (s == EngineStatus.running) {
        active = native.activeCandidate;
        country = active?.server.country;
        if (country != null) _lastCountry = country;
        _set(ConnState.on);
      } else if (s == EngineStatus.switching) {
        _set(ConnState.switching);
      } else if (s == EngineStatus.unavailable) {
        _fail('Нет связи со службой VPN. Защита соединения не подтверждена.');
      } else if (s == EngineStatus.failed &&
          (state != ConnState.off ||
              native.snapshot.value['killSwitch'] == true)) {
        _fail(
          native.snapshot.value['killSwitch'] == true
              ? 'Соединение прервано. Kill Switch блокирует трафик.'
              : 'Ошибка службы VPN. Защита соединения не подтверждена.',
        );
      } else if (s == EngineStatus.stopped && state == ConnState.on) {
        active = null;
        _set(ConnState.off);
      }
      return;
    }
    // Обрыв/деградация в работе — резерв внутри той же страны.
    if ((s == EngineStatus.failed || s == EngineStatus.stopped) &&
        state == ConnState.on &&
        country != null &&
        !_stopping) {
      final failed = active?.toString();
      if (failed != null) backoff.add(failed);
      _set(ConnState.switching);
      _tryInCountry(country!, ++_attempt, exclude: failed);
    }
  }

  bool _stopping = false;

  Future<void> disconnect() async {
    _stopping = true;
    final attempt = ++_attempt;
    try {
      // Сразу: нативное ядро прерывает идущий start/переключение (M2).
      await engine.stop();
      // И после очереди: если start успел завершиться, туннель всё равно остановлен.
      await _serializeEngine(() async {
        await engine.stop();
        active = null;
      });
    } catch (_) {
      _stopping = false;
      if (attempt == _attempt) _fail('Не удалось остановить туннель');
      return;
    }
    _stopping = false;
    if (attempt != _attempt) return;
    active = null;
    _set(ConnState.off);
  }

  void _fail(String text) {
    errorText = text;
    // Kill switch остаётся на стороне ядра: трафик не идёт в обход (SECURITY.md §2).
    _set(ConnState.error);
  }

  void _set(ConnState s) {
    state = s;
    final working = s == ConnState.on ? active?.toString() : null;
    if (working != null && working != remembered) {
      remembered = working;
      onWorking?.call(working);
    }
    if (s != ConnState.error) errorText = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _attempt++;
    _sub?.cancel();
    super.dispose();
  }
}
