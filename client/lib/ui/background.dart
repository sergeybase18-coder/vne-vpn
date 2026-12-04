/// Статичный фон (космос, горизонт Земли): рисуется один раз в изображение
/// и переиспользуется для показа и для преломления в кольце.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

final _backgroundProgram = ui.FragmentProgram.fromAsset(
  'shaders/background.frag',
);

Future<ui.Image> renderBackground({
  required ui.Size sizePx,
  required double horizonYPx,
  required double dpr,
}) async {
  final prog = await _backgroundProgram;
  final sh = prog.fragmentShader()
    ..setFloat(0, sizePx.width)
    ..setFloat(1, sizePx.height)
    ..setFloat(2, horizonYPx)
    ..setFloat(
      3,
      math.min(math.min(sizePx.width, sizePx.height * .8), 620 * dpr),
    ); // uU — как в прототипе
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawRect(ui.Offset.zero & sizePx, ui.Paint()..shader = sh);
  final picture = rec.endRecording();
  try {
    return await picture.toImage(sizePx.width.round(), sizePx.height.round());
  } finally {
    picture.dispose();
    sh.dispose();
  }
}
