import 'package:flutter_test/flutter_test.dart';
import 'package:vne_client/core/connection_controller.dart';
import 'package:vne_client/core/models.dart';
import 'package:vne_client/core/selection.dart';
import 'package:vne_client/core/vpn_engine.dart';

const country = Country(code: 'fi', name: 'Финляндия', region: Region.europe);
const catalog = ServerCatalog([
  ServerNode(id: 'vision', country: country, host: 'fi', protocols: [VpnProtocol.realityVision]),
  ServerNode(id: 'xhttp', country: country, host: 'fi', protocols: [VpnProtocol.xhttpReality]),
]);

/// Сеть, где работает только XHTTP.
class OnlyXhttp implements VpnEngine {
  final tried = <String>[];
  @override
  Stream<EngineStatus> get status => const Stream.empty();
  @override
  Future<ProbeResult> probe(Candidate c) async {
    tried.add(c.toString());
    return ProbeResult(ok: c.protocol == VpnProtocol.xhttpReality);
  }
  @override
  Future<void> start(Candidate c) async {}
  @override
  Future<void> switchTo(Candidate c) => start(c);
  @override
  Future<void> stop() async {}
}

void main() {
  test('working method is reported and tried first next time', () async {
    final engine = OnlyXhttp();
    String? saved;
    final first = ConnectionController(engine: engine, catalog: catalog)
      ..choice = const ManualCountry(country)
      ..onWorking = (k) => saved = k;
    addTearDown(first.dispose);
    await first.connect();
    expect(first.state, ConnState.on);
    expect(saved, 'xhttp/xhttpReality');

    final second = ConnectionController(engine: OnlyXhttp(), catalog: catalog)
      ..choice = const ManualCountry(country)
      ..remembered = saved;
    addTearDown(second.dispose);
    final e2 = second.engine as OnlyXhttp;
    await second.connect();
    // Сразу рабочий способ, без ожидания отказа Vision.
    expect(e2.tried, ['xhttp/xhttpReality']);
    expect(engine.tried.first, 'vision/realityVision');
  });
}
