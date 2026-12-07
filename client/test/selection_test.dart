import 'package:flutter_test/flutter_test.dart';
import 'package:vne_client/core/connection_controller.dart';
import 'package:vne_client/core/models.dart';
import 'package:vne_client/core/selection.dart';
import 'package:vne_client/core/vpn_engine.dart';

const de = Country(code: 'de', name: 'Германия', region: Region.europe);
const nl = Country(code: 'nl', name: 'Нидерланды', region: Region.europe);
const ru = Country(code: 'ru', name: 'Россия', region: Region.russia);
const cat = ServerCatalog([
  ServerNode(id: 'de-1', country: de, host: 'x', protocols: [VpnProtocol.xhttpReality, VpnProtocol.amneziaWg]),
  ServerNode(id: 'de-2', country: de, host: 'x', protocols: [VpnProtocol.hysteria2]),
  ServerNode(id: 'nl-1', country: nl, host: 'x', protocols: [VpnProtocol.xhttpReality]),
  ServerNode(id: 'ru-1', country: ru, host: 'x', protocols: [VpnProtocol.realityVision]),
]);

void main() {
  const sel = CountrySelector();

  test('авто: из РФ — лучшая страна Европы', () {
    expect(sel.resolve(choice: const AutoCountry(), catalog: cat, deviceCountryCode: 'RU', latencyByCountry: {'de': 40, 'nl': 25}), nl);
  });

  test('авто: из-за границы — Россия', () {
    expect(sel.resolve(choice: const AutoCountry(), catalog: cat, deviceCountryCode: 'BG'), ru);
  });

  test('вручную — выбранная страна', () {
    expect(sel.resolve(choice: const ManualCountry(de), catalog: cat, deviceCountryCode: 'BG'), de);
  });

  test('кандидаты только внутри страны, по задержке, затем протоколы', () {
    final l = candidatesInCountry(country: de, catalog: cat, latencyByServer: {'de-1': 50, 'de-2': 20});
    expect(l.map((c) => c.toString()), ['de-2/hysteria2', 'de-1/xhttpReality', 'de-1/amneziaWg']);
    expect(l.every((c) => c.server.country == de), isTrue);
  });

  test('резерв не меняет страну: всё в стране упало — ошибка, а не другая страна', () async {
    final eng = FakeVpnEngine(working: {'nl-1/xhttpReality'}, delay: Duration.zero);
    final c = ConnectionController(engine: eng, catalog: cat)..choice = const ManualCountry(de);
    await c.connect();
    expect(c.state, ConnState.error);
    expect(c.country, de);
    expect(eng.started, isEmpty);
  });

  test('обрыв в работе — переключение на другой кандидат той же страны', () async {
    final eng = FakeVpnEngine(working: {'de-1/xhttpReality', 'de-2/hysteria2', 'nl-1/xhttpReality'}, delay: Duration.zero);
    final c = ConnectionController(engine: eng, catalog: cat)..choice = const ManualCountry(de);
    await c.connect();
    expect(c.state, ConnState.on);
    final first = c.active.toString();
    eng.simulateFailure();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.state, ConnState.on);
    expect(c.active!.server.country, de);
    expect(c.active.toString(), isNot(first));
  });

  test('авто: нет серверов нужного региона — берётся доступная страна', () {
    const onlyEu = ServerCatalog([
      ServerNode(id: 'de-1', country: de, host: 'x', protocols: [VpnProtocol.xhttpReality]),
    ]);
    expect(sel.resolve(choice: const AutoCountry(), catalog: onlyEu, deviceCountryCode: 'bg'), de);
  });
}
