/// VNE — личный VPN-клиент. Этап К1: каркас (логика, ядро-интерфейс, кольцо, фон).
/// Полный перенос экранов утверждённого дизайна — этап К2. Данные серверов — демо.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'core/connection_controller.dart';
import 'core/models.dart';
import 'core/selection.dart';
import 'core/vpn_engine.dart';
import 'ui/background.dart';
import 'ui/ring_view.dart';

// Демо-каталог: Европа + Россия (реальные серверы — после согласования аренды).
const _de = Country(code: 'de', name: 'Германия', region: Region.europe);
const _nl = Country(code: 'nl', name: 'Нидерланды', region: Region.europe);
const _fi = Country(code: 'fi', name: 'Финляндия', region: Region.europe);
const _ru = Country(code: 'ru', name: 'Россия', region: Region.russia);
const demoCatalog = ServerCatalog([
  ServerNode(id: 'de-1', country: _de, host: 'demo', protocols: VpnProtocol.values),
  ServerNode(id: 'de-2', country: _de, host: 'demo', protocols: [VpnProtocol.hysteria2, VpnProtocol.amneziaWg]),
  ServerNode(id: 'nl-1', country: _nl, host: 'demo', protocols: VpnProtocol.values),
  ServerNode(id: 'fi-1', country: _fi, host: 'demo', protocols: VpnProtocol.values),
  ServerNode(id: 'ru-1', country: _ru, host: 'demo', protocols: [VpnProtocol.realityVision, VpnProtocol.amneziaWg]),
]);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Пока нативное ядро не подключено — имитация (все кандидаты «работают»).
  final engine = FakeVpnEngine(working: {
    for (final s in demoCatalog.servers)
      for (final p in s.protocols) '${s.id}/${p.name}'
  });
  final ctrl = ConnectionController(
    engine: engine,
    catalog: demoCatalog,
    deviceCountryCode: WidgetsBinding.instance.platformDispatcher.locale.countryCode,
  );
  runApp(VneApp(ctrl: ctrl));
}

class VneApp extends StatelessWidget {
  const VneApp({super.key, required this.ctrl});
  final ConnectionController ctrl;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'VNE',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(brightness: Brightness.dark, scaffoldBackgroundColor: const Color(0xFF05060D)),
        home: HomeScreen(ctrl: ctrl),
      );
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.ctrl});
  final ConnectionController ctrl;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  ui.Image? _bg;
  Size? _bgFor;
  final _ringKey = GlobalKey();

  static const _labels = {
    ConnState.off: 'VPN ОТКЛЮЧЕН',
    ConnState.connecting: 'ДЕМО: ПОДКЛЮЧЕНИЕ…',
    ConnState.on: 'ДЕМО: ПОДКЛЮЧЕНО',
    ConnState.switching: 'СМЕНА СЕРВЕРА…',
    ConnState.error: 'ОШИБКА ПОДКЛЮЧЕНИЯ',
  };

  @override
  void initState() {
    super.initState();
    widget.ctrl.addListener(_onCtrl);
  }

  void _onCtrl() { if (mounted) setState(() {}); }

  @override
  void dispose() {
    widget.ctrl.removeListener(_onCtrl);
    _bg?.dispose();
    super.dispose();
  }

  Future<void> _ensureBg(Size size, double dpr, double ringCenterY, double ringW) async {
    if (_bgFor == size) return;
    _bgFor = size;
    final img = await renderBackground(
      sizePx: Size(size.width * dpr, size.height * dpr),
      horizonYPx: (ringCenterY + ringW * .37) * dpr,
      dpr: dpr,
    );
    if (!mounted || _bgFor != size) { img.dispose(); return; }
    final old = _bg;
    setState(() => _bg = img);
    WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
  }

  Rect _ringRectUV(Size screen) {
    final box = _ringKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return const Rect.fromLTWH(0, 0, 1, 1);
    final o = box.localToGlobal(Offset.zero);
    return Rect.fromLTWH(o.dx / screen.width, o.dy / screen.height, box.size.width / screen.width, box.size.height / screen.height);
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final size = mq.size;
    final ringW = [size.width * .54, size.height * .36, 380.0].reduce((a, b) => a < b ? a : b);
    final ringTop = mq.padding.top + 110;
    _ensureBg(size, mq.devicePixelRatio, ringTop + ringW * .42, ringW);
    final c = widget.ctrl;
    final canConnect = c.state == ConnState.off || c.state == ConnState.error;

    return Scaffold(
      body: Stack(children: [
        if (_bg != null) Positioned.fill(child: RawImage(image: _bg, fit: BoxFit.fill)), // неподвижный фон
        Positioned(
          top: mq.padding.top + 12,
          left: 16,
          right: 16,
          child: const Text('ДЕМО • ТРАФИК НЕ ЗАЩИЩЁН', textAlign: TextAlign.center, style: TextStyle(color: Colors.amber, fontSize: 12)),
        ),
        Positioned(
          left: (size.width - ringW * 1.5) / 2,
          top: ringTop + ringW * .42 - ringW * .75,
          width: ringW * 1.5,
          height: ringW * 1.5,
          child: IgnorePointer(
            child: RingView(key: _ringKey, state: c.state, background: _bg, bgRect: () => _ringRectUV(size)),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: ringTop + ringW * .42 - 32,
          child: Center(
            child: IconButton(
              iconSize: 56,
              tooltip: canConnect ? 'Подключить' : 'Отключить',
              icon: const Icon(Icons.power_settings_new, color: Colors.white),
              onPressed: () => canConnect ? c.connect() : c.disconnect(),
            ),
          ),
        ),
        Positioned(
          left: 24,
          right: 24,
          top: ringTop + ringW * .9,
          child: Column(children: [
            const Text('ДЕМО • VPN-туннель не активен', style: TextStyle(fontSize: 12)),
            Text(_labels[c.state]!, style: const TextStyle(letterSpacing: 6, fontSize: 15)),
            if (c.errorText != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(c.errorText!, textAlign: TextAlign.center)),
            const SizedBox(height: 16),
            _CountryPicker(ctrl: c),
          ]),
        ),
      ]),
    );
  }
}

/// Временный выбор страны (авто/вручную). Оформление по утверждённому дизайну — этап К2.
class _CountryPicker extends StatelessWidget {
  const _CountryPicker({required this.ctrl});
  final ConnectionController ctrl;

  @override
  Widget build(BuildContext context) {
    final items = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: 'auto', child: Text('Авто (по местоположению)')),
      for (final c in ctrl.catalog.countries) DropdownMenuItem(value: c.code, child: Text(c.name)),
    ];
    final value = switch (ctrl.choice) { ManualCountry(:final country) => country.code, _ => 'auto' };
    return DropdownButton<String>(
      value: value,
      items: items,
      onChanged: (v) {
        if (v == null) return;
        ctrl.setChoice(v == 'auto'
            ? const AutoCountry()
            : ManualCountry(ctrl.catalog.countries.firstWhere((c) => c.code == v)));
      },
    );
  }
}
