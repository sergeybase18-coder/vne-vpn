/// Стеклянное кольцо — перенос утверждённого прототипа (дизайн и анимацию не менять).
/// Ориентация — функция накопленной фазы; фаза интегрируется по времени кадра.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../core/connection_controller.dart';

/// Параметры состояний — как в prototype/web/index.html (STATES).
class RingLook {
  const RingLook(this.period, this.glow, this.amt, this.energy);
  final double period; // с на оборот
  final List<double> glow;
  final double amt, energy;

  static const Map<ConnState, RingLook> byState = {
    ConnState.off: RingLook(18, [.62, .50, 1.00], .32, 0),
    ConnState.connecting: RingLook(3.4, [.74, .56, 1.00], 1.0, .9),
    ConnState.on: RingLook(26, [.42, .66, 1.00], .78, .25),
    ConnState.switching: RingLook(9, [1.00, .66, .24], .85, .45),
    ConnState.error: RingLook(30, [1.00, .34, .36], .6, 0),
  };
}

enum AnimMode { fps60, fps30, off }

class RingView extends StatefulWidget {
  const RingView({
    super.key,
    required this.state,
    required this.background,
    required this.bgRect,
    this.mode = AnimMode.fps60,
  });
  final ConnState state;
  final ui.Image? background; // статичный фон (для преломления)
  final Rect Function() bgRect; // прямоугольник холста кольца в UV фона (0..1)
  final AnimMode mode;

  @override
  State<RingView> createState() => _RingViewState();
}

class _RingViewState extends State<RingView>
    with SingleTickerProviderStateMixin {
  static const _tau = math.pi * 2, _t0 = 0.86, _roll = 0.40;
  ui.FragmentProgram? _prog;
  ui.FragmentShader? _shader;
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  double _phase = 0, _speed = _tau / 18, _amt = .32, _energy = 0;
  final List<double> _glow = [.62, .5, 1];

  @override
  void initState() {
    super.initState();
    ui.FragmentProgram.fromAsset('shaders/ring.frag').then((p) {
      if (mounted)
        setState(() {
          _prog = p;
          _shader = p.fragmentShader();
        });
    });
    _ticker = createTicker(_tick)..start();
  }

  @override
  void didUpdateWidget(covariant RingView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mode != widget.mode || oldWidget.state != widget.state) {
      if (!_ticker.isActive) {
        _last = Duration.zero;
        _ticker.start();
      }
    }
  }

  void _tick(Duration now) {
    final minDt = widget.mode == AnimMode.fps30
        ? const Duration(microseconds: 31800)
        : Duration.zero;
    if (_last != Duration.zero && now - _last < minDt) return;
    final dt = _last == Duration.zero
        ? 1 / 60
        : math.min((now - _last).inMicroseconds / 1e6, 0.1);
    _last = now;
    final s = RingLook.byState[widget.state]!;
    final k1 = 1 - math.exp(-dt / 0.8), k2 = 1 - math.exp(-dt / 0.55);
    final target = widget.mode == AnimMode.off ? 0.0 : _tau / s.period;
    _speed += (target - _speed) * k1;
    if (widget.mode == AnimMode.off && _speed.abs() < 0.004) _speed = 0;
    for (var i = 0; i < 3; i++) {
      _glow[i] += (s.glow[i] - _glow[i]) * k2;
    }
    _amt += (s.amt - _amt) * k2;
    _energy += (s.energy - _energy) * k2;
    _phase += _speed * dt;
    if (_phase > _tau * 1e4)
      _phase -= _tau * 1e4; // кратно 4π — ориентация не меняется
    setState(() {});
    if (widget.mode == AnimMode.off &&
        _speed == 0 &&
        (_amt - s.amt).abs() < .001 &&
        (_energy - s.energy).abs() < .001 &&
        List.generate(
          3,
          (i) => (_glow[i] - s.glow[i]).abs(),
        ).every((v) => v < .001)) {
      _ticker.stop();
      _last = Duration.zero;
    }
  }

  // Матрицы 3×3 построчно — как orientation() в прототипе.
  static List<double> _mul(List<double> a, List<double> b) => [
    for (var i = 0; i < 3; i++)
      for (var j = 0; j < 3; j++)
        a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j],
  ];
  static List<double> _rx(double a) => [
    1,
    0,
    0,
    0,
    math.cos(a),
    -math.sin(a),
    0,
    math.sin(a),
    math.cos(a),
  ];
  static List<double> _ry(double a) => [
    math.cos(a),
    0,
    math.sin(a),
    0,
    1,
    0,
    -math.sin(a),
    0,
    math.cos(a),
  ];
  static List<double> _rz(double a) => [
    math.cos(a),
    -math.sin(a),
    0,
    math.sin(a),
    math.cos(a),
    0,
    0,
    0,
    1,
  ];
  static List<double> orientation(double ph) => _mul(
    _rz(_roll),
    _mul(_ry(ph), _mul(_rx(_t0 + 0.16 * math.sin(ph * 0.5)), _ry(ph * 0.5))),
  );

  @override
  void dispose() {
    _ticker.dispose();
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final prog = _prog, bg = widget.background;
    if (prog == null || bg == null) return const SizedBox.expand();
    return CustomPaint(
      size: Size.infinite,
      painter: _RingPainter(
        _shader!,
        bg,
        orientation(_phase),
        _glow,
        _amt,
        _energy,
        widget.bgRect(),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(
    this.sh,
    this.bg,
    this.m,
    this.glow,
    this.amt,
    this.energy,
    this.rect,
  );
  final ui.FragmentShader sh;
  final ui.Image bg;
  final List<double> m, glow;
  final double amt, energy;
  final Rect rect;

  @override
  void paint(Canvas canvas, Size size) {
    var i = 0;
    void f(double v) => sh.setFloat(i++, v);
    f(size.width);
    f(size.height);
    for (var c = 0; c < 3; c++) {
      f(m[c]);
      f(m[3 + c]);
      f(m[6 + c]); // столбцы uRot
    }
    for (var c = 0; c < 3; c++) {
      f(m[c * 3]);
      f(m[c * 3 + 1]);
      f(m[c * 3 + 2]); // столбцы uInv = строки uRot
    }
    glow.forEach(f);
    f(amt);
    f(energy);
    f(0.40); // uTanF
    f(rect.left);
    f(rect.top);
    f(rect.width);
    f(rect.height);
    sh.setImageSampler(0, bg);
    canvas.drawRect(Offset.zero & size, Paint()..shader = sh);
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}
