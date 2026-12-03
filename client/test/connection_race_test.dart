import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:vne_client/core/connection_controller.dart';
import 'package:vne_client/core/models.dart';
import 'package:vne_client/core/vpn_engine.dart';

const country = Country(code: 'de', name: 'Germany', region: Region.europe);
const catalog = ServerCatalog([
  ServerNode(id: 'a', country: country, host: 'demo', protocols: [VpnProtocol.realityVision]),
]);

class DelayedEngine implements VpnEngine {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool running = false;
  @override
  Stream<EngineStatus> get status => const Stream.empty();
  @override
  Future<ProbeResult> probe(Candidate c) async => const ProbeResult(ok: true);
  @override
  Future<void> start(Candidate c) async {
    entered.complete();
    await release.future;
    running = true;
  }
  @override
  Future<void> switchTo(Candidate c) => start(c);
  @override
  Future<void> stop() async { running = false; }
}

void main() {
  test('disconnect during native start leaves engine stopped', () async {
    final engine = DelayedEngine();
    final ctrl = ConnectionController(engine: engine, catalog: catalog);
    addTearDown(ctrl.dispose);
    final connecting = ctrl.connect();
    await engine.entered.future;
    final disconnecting = ctrl.disconnect();
    engine.release.complete();
    await Future.wait([connecting, disconnecting]);
    expect(engine.running, isFalse);
    expect(ctrl.active, isNull);
    expect(ctrl.state, ConnState.off);
  });
}
