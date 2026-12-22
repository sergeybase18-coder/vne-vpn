import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'core/admin.dart';
import 'core/connection_controller.dart';
import 'core/models.dart';
import 'core/profiles.dart';
import 'core/selection.dart';
import 'core/vpn_engine.dart';
import 'ui/background.dart';
import 'ui/invite_dialog.dart';
import 'ui/ring_view.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString(
      'packages/vne_native/assets/THIRD_PARTY_LICENSES.txt',
    );
    yield LicenseEntryWithLineBreaks(['VNE native dependencies'], text);
  });
  ServerCatalog catalog = const ServerCatalog([]);
  var settings = VpnSettings();
  String? warning;
  try {
    final stored = await MethodChannelVpnEngine.channel.invokeMethod<String>(
      'load',
    );
    if (stored != null) {
      final doc = jsonDecode(stored) as Map<String, dynamic>;
      catalog = ProfileCodec.decode(doc['catalog']);
      settings = VpnSettings.fromJson(doc['settings'] as Map<String, dynamic>);
    }
  } catch (_) {
    warning =
        'Не удалось прочитать сохранённые профили. Данные не перезаписаны.';
  }
  runApp(VneApp(catalog: catalog, settings: settings, warning: warning));
}

class VneApp extends StatelessWidget {
  const VneApp({
    super.key,
    required this.catalog,
    required this.settings,
    this.warning,
  });
  final ServerCatalog catalog;
  final VpnSettings settings;
  final String? warning;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'VNE VPN',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: const Color(0xff05060d),
      colorSchemeSeed: const Color(0xffa48aff),
      useMaterial3: true,
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
    ),
    home: VneShell(
      initialCatalog: catalog,
      settings: settings,
      warning: warning,
    ),
  );
}

class VneShell extends StatefulWidget {
  const VneShell({
    super.key,
    required this.initialCatalog,
    required this.settings,
    this.warning,
  });
  final ServerCatalog initialCatalog;
  final VpnSettings settings;
  final String? warning;
  @override
  State<VneShell> createState() => _VneShellState();
}

class _VneShellState extends State<VneShell> with WidgetsBindingObserver {
  late ServerCatalog _catalog;
  late ConnectionController _ctrl;
  late MethodChannelVpnEngine _engine;
  int _tab = 0;
  bool _resumed = true, _saving = false;
  ui.Image? _bg;
  Size? _bgFor;
  final _ringKey = GlobalKey();
  Timer? _timer;
  int _lastUp = 0, _lastDown = 0;
  double _upRate = 0, _downRate = 0;
  DateTime? _lastSample;
  DateTime? _lastPoll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _catalog = widget.initialCatalog;
    _newController();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    if (widget.warning != null)
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _message(widget.warning!),
      );
    WidgetsBinding.instance.addPostFrameCallback((_) => _inviteFromClipboard());
  }

  void _newController() {
    _engine = MethodChannelVpnEngine(
      catalog: _catalog,
      settings: widget.settings,
    );
    _ctrl = ConnectionController(
      engine: _engine,
      catalog: _catalog,
      // Язык системы не равен местоположению (H4): страна берётся из мобильной
      // сети Android; на Windows её нет — «Авто» опирается на последний выбор.
      deviceCountryCode: null,
    );
    final ctrl = _ctrl;
    if (widget.settings.lastGood.isNotEmpty) ctrl.remembered = widget.settings.lastGood;
    ctrl.onWorking = (key) {
      widget.settings.lastGood = key;
      _save().catchError((Object _) {});
    };
    MethodChannelVpnEngine.channel
        .invokeMethod<String>('country')
        .then((code) {
          if (code != null && identical(ctrl, _ctrl)) ctrl.deviceCountryCode = code;
        })
        .catchError((Object _) {});
    final chosen = _catalog.countries
        .where((c) => c.code == widget.settings.country)
        .firstOrNull;
    if (chosen != null) {
      _ctrl.choice = ManualCountry(chosen);
      _ctrl.country = chosen;
    }
    _ctrl.addListener(_changed);
    _engine.snapshot.addListener(_stats);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _stats() {
    final data = _engine.snapshot.value;
    final now = DateTime.now();
    final last = _lastSample;
    final up = (data['up'] as num?)?.toInt() ?? 0,
        down = (data['down'] as num?)?.toInt() ?? 0;
    if (last != null) {
      final dt = math.max(now.difference(last).inMilliseconds / 1000, .1);
      _upRate = math.max(0, up - _lastUp) * 8 / dt / 1000000;
      _downRate = math.max(0, down - _lastDown) * 8 / dt / 1000000;
    }
    _lastUp = up;
    _lastDown = down;
    _lastSample = now;
    _changed();
  }

  Future<void> _save() async {
    if (_saving) throw StateError('Сохранение уже выполняется');
    _saving = true;
    try {
      await MethodChannelVpnEngine.channel.invokeMethod<bool>(
        'save',
        jsonEncode({
          'catalog': ProfileCodec.encode(_catalog),
          'settings': widget.settings.toJson(),
        }),
      );
    } finally {
      _saving = false;
    }
  }

  bool get _editable =>
      _ctrl.state == ConnState.off &&
      _engine.snapshot.value['killSwitch'] != true;
  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => _resumed = state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _ctrl.removeListener(_changed);
    _engine.snapshot.removeListener(_stats);
    _ctrl.dispose();
    _bg?.dispose();
    super.dispose();
  }

  Future<void> _background(Size size, double dpr) async {
    if (_bgFor == size) return;
    _bgFor = size;
    final image = await renderBackground(
      sizePx: Size(size.width * dpr, size.height * dpr),
      horizonYPx: math.min(size.height * .61, 460) * dpr,
      dpr: dpr,
    );
    if (!mounted || _bgFor != size) {
      image.dispose();
      return;
    }
    final old = _bg;
    setState(() => _bg = image);
    WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
  }

  Rect _ringRect(Size screen) {
    final box = _ringKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return const Rect.fromLTWH(0, 0, 1, 1);
    final p = box.localToGlobal(Offset.zero);
    return Rect.fromLTWH(
      p.dx / screen.width,
      p.dy / screen.height,
      box.size.width / screen.width,
      box.size.height / screen.height,
    );
  }

  Future<void> _connect() async {
    if (_catalog.servers.isEmpty) {
      await _import();
      return;
    }
    await _ctrl.connect();
  }

  Future<void> _choose(CountryChoice choice) async {
    _ctrl.setChoice(choice);
    widget.settings.country = choice is ManualCountry
        ? choice.country.code
        : 'auto';
    try {
      await _save();
    } catch (_) {
      _message('Не удалось сохранить выбор страны');
    }
  }

  Future<void> _import() async {
    if (!_editable) {
      _message('Отключите VPN перед изменением профилей');
      return;
    }
    final text = TextEditingController();
    var country = knownCountries.first;
    String? error;
    final result = await showDialog<ServerCatalog>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Добавить VPN-профиль'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Вставьте ссылку VLESS, Hysteria 2 или профиль VNE JSON. Несколько протоколов одной страны станут резервом.',
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String>(
                    initialValue: country.code,
                    decoration: const InputDecoration(
                      labelText: 'Страна выхода',
                    ),
                    items: [
                      for (final c in knownCountries)
                        DropdownMenuItem(value: c.code, child: Text(c.name)),
                    ],
                    onChanged: (v) {
                      country = knownCountries.firstWhere((c) => c.code == v);
                    },
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: text,
                    minLines: 4,
                    maxLines: 8,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'Профиль подключения',
                      errorText: error,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Ключи хранятся зашифрованно на этом устройстве.',
                    style: TextStyle(fontSize: 12, color: Colors.white60),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () async {
                var value = text.text;
                final page = invitePageIn(value);
                if (page != null) {
                  try {
                    value = await fetchInviteKeys(page);
                  } on AdminException catch (e) {
                    update(() => error = e.message);
                    return;
                  }
                }
                if (!context.mounted) return;
                try {
                  Navigator.pop(
                    context,
                    ProfileCodec.import(value, country),
                  );
                } on ProfileFormatException catch (e) {
                  update(() => error = e.message);
                }
              },
              child: const Text('Добавить'),
            ),
          ],
        ),
      ),
    );
    // The dialog may still animate out while its TextField uses the controller.
    if (result == null || !mounted) return;
    await _applyImport(result);
  }

  /// Ключи из приглашения: если VNE пустой, а в буфере обмена ссылка
  /// страницы приглашения (её кладёт туда кнопка «Скачать»), добавляем сами.
  bool _inviteChecked = false;
  Future<void> _inviteFromClipboard() async {
    if (_inviteChecked || _catalog.servers.isNotEmpty || !_editable) return;
    _inviteChecked = true;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final page = invitePageIn(data?.text ?? '');
      if (page == null) return;
      final keys = await fetchInviteKeys(page);
      if (!mounted || _catalog.servers.isNotEmpty) return;
      await _applyImport(ProfileCodec.import(keys, knownCountries.first), auto: true);
    } on AdminException catch (e) {
      _message(e.message);
    } catch (_) {}
  }

  Future<void> _applyImport(ServerCatalog result, {bool auto = false}) async {
    final old = _catalog;
    final oldCountry = widget.settings.country;
    try {
      _catalog = ProfileCodec.merge(_catalog, result);
      if (auto) {
        widget.settings.country = 'auto';
      } else if (old.servers.isEmpty && result.countries.isNotEmpty) {
        widget.settings.country = result.countries.first.code;
      }
      await _save();
      _ctrl.removeListener(_changed);
      _engine.snapshot.removeListener(_stats);
      _ctrl.dispose();
      _newController();
      setState(() {});
      _message(auto ? 'Ключ из приглашения добавлен — нажмите «Подключиться»' : 'Профиль добавлен');
    } catch (_) {
      _catalog = old;
      widget.settings.country = oldCountry;
      _message('Не удалось сохранить профиль');
    }
  }

  Future<void> _remove(ServerNode server) async {
    if (!_editable) return;
    final old = _catalog;
    _catalog = ServerCatalog(
      _catalog.servers.where((s) => s.id != server.id).toList(),
    );
    try {
      await _save();
      _ctrl.removeListener(_changed);
      _engine.snapshot.removeListener(_stats);
      _ctrl.dispose();
      _newController();
      setState(() {});
    } catch (_) {
      _catalog = old;
      _message('Не удалось удалить профиль');
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    _background(mq.size, mq.devicePixelRatio);
    return Scaffold(
      body: Stack(
        children: [
          if (_bg != null)
            Positioned.fill(
              child: RawImage(image: _bg, fit: BoxFit.fill),
            ),
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => setState(() => _tab = 3),
                        icon: const Icon(Icons.menu),
                        tooltip: 'Настройки',
                      ),
                      const Expanded(
                        child: Column(
                          children: [
                            SizedBox(
                              width: 150,
                              height: 36,
                              child: CustomPaint(painter: _BrandPainter()),
                            ),
                            Text(
                              'ВНЕ ОБЫЧНОГО',
                              style: TextStyle(
                                letterSpacing: 4,
                                fontSize: 10,
                                color: Color(0xffd0cbe8),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 48),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1050),
                        child: switch (_tab) {
                          0 => _home(mq),
                          1 => _servers(),
                          2 => _split(),
                          _ => _diagnostics(),
                        },
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 700),
                      child: _Glass(
                        child: Row(
                          children: [
                            for (var i = 0; i < 4; i++)
                              Expanded(
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(26),
                                  onTap: () => setState(() => _tab = i),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          [
                                            Icons.home_outlined,
                                            Icons.dns_outlined,
                                            Icons.hub_outlined,
                                            Icons.bar_chart,
                                          ][i],
                                          color: _tab == i
                                              ? const Color(0xffc7b5ff)
                                              : Colors.white60,
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          [
                                            'Главная',
                                            'Серверы',
                                            'Разделение',
                                            'Диагностика',
                                          ][i],
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: _tab == i
                                                ? Colors.white
                                                : Colors.white60,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _home(MediaQueryData mq) {
    final wide = mq.size.width > 850;
    final scene = _scene(mq, wide);
    final cards = Column(
      children: [
        _Glass(
          child: SwitchListTile(
            value: _ctrl.choice is AutoCountry,
            onChanged: _catalog.countries.isEmpty
                ? null
                : (v) => _choose(
                    v
                        ? const AutoCountry()
                        : ManualCountry(
                            _ctrl.country ?? _catalog.countries.first,
                          ),
                  ),
            secondary: const Icon(Icons.bolt, color: Color(0xffba9bff)),
            title: const Text('Автоподключение'),
            subtitle: const Text(
              'К оптимальному выходу',
              style: TextStyle(fontSize: 12),
            ),
          ),
        ),
        const SizedBox(height: 12),
        _Glass(
          child: ListTile(
            onTap: () => setState(() => _tab = 1),
            leading: const Icon(Icons.public),
            title: Text(
              _ctrl.country?.name ??
                  (_catalog.servers.isEmpty
                      ? 'Добавьте сервер'
                      : 'Выберите страну'),
            ),
            subtitle: Text(
              _engine.activeCandidate?.protocol.title ??
                  'Резерв внутри выбранной страны',
              style: const TextStyle(fontSize: 12),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_engine.snapshot.value['latencyMs'] is num &&
                    _ctrl.state == ConnState.on)
                  Text(
                    '${_engine.snapshot.value['latencyMs']} мс',
                    style: const TextStyle(color: Color(0xff84e991)),
                  ),
                const Icon(Icons.chevron_right, color: Colors.white54),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        _statsPanel(),
        if (_catalog.servers.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 18),
            child: Text(
              'Для подключения нужен действующий VPN-профиль. Добавьте свой сервер — VNE проверит соединение.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ),
      ],
    );
    return wide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: scene),
              const SizedBox(width: 36),
              Expanded(child: cards),
            ],
          )
        : Column(children: [scene, const SizedBox(height: 18), cards]);
  }

  Widget _scene(MediaQueryData mq, bool wide) {
    final width = math.min(wide ? 420.0 : mq.size.width - 40, 440.0);
    final ring = math.min(width * .86, mq.size.height * .34);
    final active = _ctrl.state == ConnState.on;
    final busy =
        _ctrl.state == ConnState.connecting ||
        _ctrl.state == ConnState.switching;
    final labels = {
      ConnState.off: 'VPN ОТКЛЮЧЕН',
      ConnState.connecting: 'ПОДКЛЮЧЕНИЕ',
      ConnState.on: 'VPN ПОДКЛЮЧЕН',
      ConnState.switching: 'СМЕНА ПРОТОКОЛА',
      ConnState.error: 'СОЕДИНЕНИЕ ПРЕРВАНО',
    };
    return Column(
      children: [
        SizedBox(
          height: ring * 1.05,
          width: width,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: (width - ring * 1.5) / 2,
                top: -ring * .20,
                width: ring * 1.5,
                height: ring * 1.5,
                child: IgnorePointer(
                  child: TickerMode(
                    enabled: _resumed && !mq.disableAnimations,
                    child: RingView(
                      key: _ringKey,
                      state: _ctrl.state,
                      background: _bg,
                      bgRect: () => _ringRect(mq.size),
                      mode:
                          AnimMode.values
                              .where((m) => m.name == widget.settings.animation)
                              .firstOrNull ??
                          AnimMode.fps60,
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: Center(
                  child: IconButton(
                    iconSize: 52,
                    tooltip: active || busy
                        ? 'Отключить VPN'
                        : 'Подключить VPN',
                    onPressed: active || busy ? _ctrl.disconnect : _connect,
                    icon: const Icon(
                      Icons.power_settings_new,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Text(
          labels[_ctrl.state]!,
          textAlign: TextAlign.center,
          style: const TextStyle(
            letterSpacing: 3,
            fontSize: 12,
            color: Color(0xffdcd7ef),
            shadows: [
              Shadow(color: Colors.black, blurRadius: 8, offset: Offset(0, 1)),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Container(
          width: math.min(width, 420),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(40),
            gradient: const LinearGradient(
              colors: [Color(0xff7150b5), Color(0xff362253)],
            ),
            border: Border.all(color: const Color(0xffd5a5ff)),
            boxShadow: const [
              BoxShadow(color: Color(0x885f2ab8), blurRadius: 18),
            ],
          ),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.all(17),
            ),
            onPressed: active || busy ? _ctrl.disconnect : _connect,
            icon: Icon(
              active || busy ? Icons.stop_circle_outlined : Icons.rocket_launch,
            ),
            label: Text(
              active || busy ? 'Отключиться' : 'Подключиться',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
          ),
        ),
        if (_ctrl.errorText != null)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              _ctrl.errorText!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xffffb0b6)),
            ),
          ),
        if (_ctrl.state == ConnState.error)
          TextButton(
            onPressed: _ctrl.disconnect,
            child: const Text('Отключить VPN и снять блокировку'),
          ),
      ],
    );
  }

  Widget _statsPanel() {
    final since = (_engine.snapshot.value['since'] as num?)?.toInt();
    final seconds = since == null || since == 0
        ? 0
        : math.max(0, (DateTime.now().millisecondsSinceEpoch - since) ~/ 1000);
    final time =
        '${(seconds ~/ 3600).toString().padLeft(2, '0')}:${(seconds ~/ 60 % 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
    return _Glass(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Row(
          children: [
            for (final item in [
              (
                Icons.arrow_downward,
                '${_downRate.toStringAsFixed(1)} Мбит/с',
                'Загрузка',
              ),
              (
                Icons.arrow_upward,
                '${_upRate.toStringAsFixed(1)} Мбит/с',
                'Отдача',
              ),
              (Icons.timer_outlined, time, 'Время'),
            ])
              Expanded(
                child: Column(
                  children: [
                    Icon(item.$1, size: 20, color: const Color(0xffc8bce8)),
                    const SizedBox(height: 8),
                    FittedBox(
                      child: Text(
                        item.$2,
                        style: const TextStyle(fontSize: 14),
                      ),
                    ),
                    Text(
                      item.$3,
                      style: const TextStyle(
                        fontSize: 10,
                        color: Colors.white54,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _servers() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _title('Серверы', 'Автоматический резерв остаётся в выбранной стране.'),
      FilledButton.icon(
        onPressed: _editable ? _import : null,
        icon: const Icon(Icons.add),
        label: const Text('Добавить профиль'),
      ),
      const SizedBox(height: 18),
      if (_catalog.servers.isEmpty)
        const _Glass(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Профилей пока нет. Можно добавить VLESS, XHTTP + REALITY или Hysteria 2.',
            ),
          ),
        ),
      if (_catalog.servers.isNotEmpty)
        RadioListTile<String>(
          value: 'auto',
          groupValue: widget.settings.country,
          onChanged: (_) => _choose(const AutoCountry()),
          title: const Text('Авто'),
          subtitle: const Text('По региону устройства'),
        ),
      for (final country in _catalog.countries)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _Glass(
            child: Column(
              children: [
                ListTile(
                  title: Text(country.name),
                  leading: Icon(
                    widget.settings.country == country.code
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                  ),
                  onTap: () => _choose(ManualCountry(country)),
                  trailing: const Icon(Icons.chevron_right),
                ),
                for (final server in _catalog.inCountry(country))
                  ListTile(
                    dense: true,
                    title: Text(server.host),
                    subtitle: Text(
                      server.protocols.map((p) => p.title).join(' • '),
                    ),
                    trailing: IconButton(
                      tooltip: 'Удалить профиль',
                      onPressed: _editable ? () => _remove(server) : null,
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ),
              ],
            ),
          ),
        ),
    ],
  );
  Widget _split() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _title(
        'Раздельное туннелирование',
        'Указанные сайты и адреса будут открываться напрямую. DNS остаётся внутри VPN.',
      ),
      _Glass(
        child: SwitchListTile(
          secondary: const Icon(Icons.shield_moon_outlined),
          title: const Text('Российские сайты и приложения — без VPN'),
          subtitle: const Text(
            'Для зарубежных стран: .ru, .рф, Яндекс, VK, банки, Госуслуги идут напрямую. Так сервер реже блокируют.',
          ),
          value: widget.settings.ruBypass,
          onChanged: _editable ? _toggleRuBypass : null,
        ),
      ),
      const SizedBox(height: 12),
      _Glass(
        child: ListTile(
          leading: const Icon(Icons.language),
          title: const Text('Домены напрямую'),
          subtitle: Text(
            widget.settings.directDomains.isEmpty
                ? 'Не выбраны'
                : widget.settings.directDomains
                      .map((d) => d.replaceFirst('domain:', ''))
                      .join(', '),
          ),
          onTap: _editable ? () => _editRules(true) : null,
          trailing: const Icon(Icons.edit_outlined),
        ),
      ),
      const SizedBox(height: 12),
      _Glass(
        child: ListTile(
          leading: const Icon(Icons.route_outlined),
          title: const Text('IP-адреса и подсети напрямую'),
          subtitle: Text(
            widget.settings.directIPs.isEmpty
                ? 'Не выбраны'
                : widget.settings.directIPs.join(', '),
          ),
          onTap: _editable ? () => _editRules(false) : null,
          trailing: const Icon(Icons.edit_outlined),
        ),
      ),
      if (Platform.isAndroid) ...[
        const SizedBox(height: 12),
        _Glass(
          child: ListTile(
            leading: const Icon(Icons.apps),
            title: const Text('Приложения без VPN'),
            subtitle: Text('Исключено: ${widget.settings.excludedApps.length}'),
            onTap: _editable ? _editApps : null,
            trailing: const Icon(Icons.chevron_right),
          ),
        ),
      ],
      const SizedBox(height: 16),
      Text(
        _editable
            ? 'Исключения применятся при следующем подключении.'
            : 'Для изменения исключений отключите VPN.',
        style: const TextStyle(color: Colors.white60),
      ),
    ],
  );
  Future<void> _editRules(bool domains) async {
    final old = domains
        ? widget.settings.directDomains
        : widget.settings.directIPs;
    final text = TextEditingController(
      text: old.map((d) => d.replaceFirst('domain:', '')).join('\n'),
    );
    String? error;
    final updated = await showDialog<List<String>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(domains ? 'Домены напрямую' : 'IP-адреса напрямую'),
          content: SizedBox(
            width: 420,
            child: TextField(
              controller: text,
              minLines: 5,
              maxLines: 10,
              autocorrect: false,
              decoration: InputDecoration(
                errorText: error,
                hintText: domains ? 'example.ru' : '192.168.1.0/24',
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () {
                try {
                  Navigator.pop(
                    context,
                    domains
                        ? VpnSettings.parseDomains(text.text)
                        : VpnSettings.parseIPs(text.text),
                  );
                } on ProfileFormatException catch (e) {
                  update(() => error = e.message);
                }
              },
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (updated == null) return;
    if (domains) {
      widget.settings.directDomains = updated;
    } else {
      widget.settings.directIPs = updated;
    }
    try {
      await _save();
      _changed();
    } catch (_) {
      if (domains) {
        widget.settings.directDomains = old;
      } else {
        widget.settings.directIPs = old;
      }
      _message('Не удалось сохранить правила');
    }
  }

  Future<void> _toggleRuBypass(bool value) async {
    final old = widget.settings.ruBypass;
    setState(() => widget.settings.ruBypass = value);
    try {
      await _save();
      _changed();
    } catch (_) {
      setState(() => widget.settings.ruBypass = old);
      _message('Не удалось сохранить настройку');
    }
  }

  Future<void> _editApps() async {
    try {
      final raw = await MethodChannelVpnEngine.channel.invokeMethod<String>(
        'apps',
      );
      final apps = (jsonDecode(raw ?? '[]') as List)
          .cast<Map<String, dynamic>>();
      final selected = widget.settings.excludedApps.toSet();
      if (!mounted) return;
      final saved = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: const Text('Приложения без VPN'),
            content: SizedBox(
              width: 500,
              height: 400,
              child: ListView(
                children: [
                  const Text(
                    'У исключённых приложений трафик и DNS идут напрямую. В режиме Android «Блокировать без VPN» они могут потерять доступ.',
                  ),
                  for (final app in apps)
                    CheckboxListTile(
                      value: selected.contains(app['id']),
                      title: Text(app['name'] as String),
                      onChanged: (v) => update(() {
                        if (v == true) {
                          selected.add(app['id'] as String);
                        } else {
                          selected.remove(app['id']);
                        }
                      }),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Сохранить'),
              ),
            ],
          ),
        ),
      );
      if (saved == true) {
        final old = widget.settings.excludedApps;
        widget.settings.excludedApps = selected.toList();
        try {
          await _save();
          _changed();
        } catch (_) {
          widget.settings.excludedApps = old;
          rethrow;
        }
      }
    } catch (_) {
      _message('Не удалось прочитать или сохранить список приложений');
    }
  }

  Future<bool> _setupAdmin() async {
    final text = TextEditingController();
    String? error;
    final link = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Управление серверами'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Вставьте ключ управления vneadmin://… Он выдаётся один раз при настройке сервера и хранится зашифрованно только на этом устройстве.',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: text,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: 'Ключ управления',
                    errorText: error,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () {
                if (AdminLink.parse(text.text) == null) {
                  update(() => error = 'Это не ключ управления VNE');
                } else {
                  Navigator.pop(context, text.text.trim());
                }
              },
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (link == null) return false;
    final old = widget.settings.admin;
    widget.settings.admin = link;
    try {
      await _save();
      return true;
    } catch (_) {
      widget.settings.admin = old;
      _message('Не удалось сохранить ключ управления');
      return false;
    }
  }

  Future<void> _invite() async {
    var link = AdminLink.parse(widget.settings.admin);
    if (link == null) {
      if (!await _setupAdmin()) return;
      link = AdminLink.parse(widget.settings.admin);
      if (link == null || !mounted) return;
    }
    final client = AdminClient(link);
    await showDialog<void>(
      context: context,
      builder: (_) => InviteDialog(
        client: client,
        onForget: () async {
          final ok = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('Отвязать сервер?'),
              content: const Text(
                'Ключ управления удалится с этого устройства. Приглашённые продолжат работать.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('Отвязать'),
                ),
              ],
            ),
          );
          if (ok != true) return;
          widget.settings.admin = '';
          try {
            await _save();
          } catch (_) {
            _message('Не удалось сохранить настройки');
          }
          _changed();
        },
      ),
    );
  }

  Widget _diagnostics() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _title('Диагностика', 'VNE 0.2.0 • Xray 26.9.30'),
      _Glass(
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.shield_outlined),
              title: const Text('Kill Switch'),
              subtitle: Text(
                _engine.snapshot.value['killSwitch'] == true
                    ? 'Включён • трафик при обрыве блокируется'
                    : 'Включается при подключении',
              ),
            ),
            const ListTile(
              leading: Icon(Icons.dns_outlined),
              title: Text('Защита DNS и IPv6'),
              subtitle: Text('DNS и IPv6 захватываются туннелем'),
            ),
            if (Platform.isAndroid)
              ListTile(
                title: const Text('Защита при остановке Android'),
                subtitle: const Text(
                  'Для защиты после сбоя службы включите «Постоянная VPN» и «Блокировать без VPN» в настройках Android.',
                ),
                trailing: const Icon(Icons.open_in_new),
                onTap: () => MethodChannelVpnEngine.channel.invokeMethod<void>(
                  'vpnSettings',
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      _Glass(
        child: ListTile(
          leading: const Icon(Icons.person_add_alt_1),
          title: const Text('Пригласить человека'),
          subtitle: Text(
            widget.settings.admin.isEmpty
                ? 'Подключите управление серверами'
                : 'Личные ключи на все серверы • список и отключение',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: _invite,
        ),
      ),
      const SizedBox(height: 12),
      _Glass(
        child: ListTile(
          title: const Text('Проверить серверы'),
          subtitle: Text(
            _lastPoll == null
                ? 'Проверка через зашифрованное соединение'
                : 'Последняя проверка: ${_lastPoll!.hour}:${_lastPoll!.minute.toString().padLeft(2, '0')}',
          ),
          trailing: const Icon(Icons.network_check),
          onTap: _editable
              ? _probeAll
              : () => _message(
                  _ctrl.state == ConnState.off
                      ? 'Сначала снимите блокировку на главном экране'
                      : 'Отключите VPN, чтобы проверить серверы',
                ),
        ),
      ),
      const SizedBox(height: 12),
      _Glass(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Анимация кольца'),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final option in [
                    ('fps60', '60 FPS'),
                    ('fps30', '30 FPS'),
                    ('off', 'Отключена'),
                  ])
                    ChoiceChip(
                      label: Text(option.$2),
                      selected: widget.settings.animation == option.$1,
                      onSelected: (_) async {
                        final old = widget.settings.animation;
                        setState(() => widget.settings.animation = option.$1);
                        try {
                          await _save();
                        } catch (_) {
                          widget.settings.animation = old;
                          _message('Не удалось сохранить настройку');
                        }
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 16),
      TextButton(
        onPressed: () => showLicensePage(
          context: context,
          applicationName: 'VNE VPN',
          applicationVersion: '0.2.0',
        ),
        child: const Text('Лицензии компонентов'),
      ),
      const Text(
        'Ключи профилей защищены Android Keystore / Windows DPAPI. История посещений и ключи в журнал не записываются.',
        style: TextStyle(fontSize: 12, color: Colors.white60),
      ),
    ],
  );
  Future<void> _probeAll() async {
    if (_catalog.servers.isEmpty) {
      _message('Сначала добавьте профиль');
      return;
    }
    _message('Проверяю серверы…');
    var success = 0;
    for (final server in _catalog.servers) {
      for (final p in server.protocols) {
        final result = await _engine.probe(Candidate(server, p));
        if (!mounted) return;
        if (result.ok) {
          success++;
          if (result.latencyMs != null) {
            _ctrl.latencyByServer[server.id] = result.latencyMs!;
            final old = _ctrl.latencyByCountry[server.country.code];
            _ctrl.latencyByCountry[server.country.code] = math.min(
              old ?? result.latencyMs!,
              result.latencyMs!,
            );
          }
        }
      }
    }
    setState(() => _lastPoll = DateTime.now());
    _message('Рабочих профилей: $success');
  }

  Widget _title(String title, String subtitle) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Text(subtitle, style: const TextStyle(color: Colors.white60)),
      ],
    ),
  );
}

class _Glass extends StatelessWidget {
  const _Glass({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(26),
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xcc282b40), Color(0xe6090c19)],
      ),
      border: Border.all(color: const Color(0x665f607e)),
      boxShadow: const [BoxShadow(color: Color(0x33190946), blurRadius: 16)],
    ),
    child: child,
  );
}

class _BrandPainter extends CustomPainter {
  const _BrandPainter();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 340, size.height / 66);
    final paint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xfffafaff), Color(0xffa39bc0)],
      ).createShader(const Rect.fromLTWH(0, 0, 340, 66))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(8, 8)
        ..lineTo(52, 58)
        ..lineTo(96, 8),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(122, 58)
        ..lineTo(122, 9)
        ..lineTo(176, 57)
        ..lineTo(176, 8),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(330, 9)
        ..lineTo(226, 9)
        ..quadraticBezierTo(208, 9, 208, 22)
        ..lineTo(208, 45)
        ..quadraticBezierTo(208, 58, 226, 58)
        ..lineTo(330, 58),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(222, 33.5)
        ..lineTo(322, 33.5),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
