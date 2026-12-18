// Draws Book Buddy's app icon and writes it for every platform.
//
//   cd app && flutter test tool/app_icon/generate_app_icon_test.dart
//
// With ICON_PREVIEW_DIR set it only writes previews there.
//
// iOS rejects icons with an alpha channel, so flatten those afterwards:
//
//   python3 -c "import glob; from PIL import Image; [Image.open(f).convert('RGB').save(f) for f in glob.glob('ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png')]"
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

/// Design canvas size; everything below is in these units.
const _s = 1024.0;

const _cream = Color(0xFFFFF8EE);
const _pageEdge = Color(0xFFF3D9BD);
const _ribbon = Color(0xFF9E3B22);

/// The background: a diagonal terracotta-to-amber gradient with a soft
/// light in the top-left.
void _paintBackground(Canvas canvas, Rect r) {
  canvas.drawRect(
    r,
    Paint()
      ..shader = ui.Gradient.linear(
        r.topLeft,
        r.bottomRight,
        const [Color(0xFFC0432A), Color(0xFFE2683A), Color(0xFFF5B24F)],
        const [0, 0.48, 1],
      ),
  );
  canvas.drawRect(
    r,
    Paint()
      ..shader = ui.Gradient.radial(
        r.topLeft + Offset(r.width * 0.3, r.height * 0.15),
        r.width * 0.65,
        [const Color(0x1FFFF1E0), const Color(0x00FFF1E0)],
      ),
  );
}

/// The open book with its ribbon and sparkles, centered in the canvas.
void _paintMotif(Canvas canvas) {
  // Drawn around (546, 500); enlarged and moved to the middle.
  canvas.save();
  canvas.translate(_s / 2, _s / 2 + 4);
  canvas.scale(1.14);
  canvas.translate(-546, -500);
  _paintBook(canvas);
  canvas.restore();
}

void _paintBook(Canvas canvas) {
  const spine = _s / 2;
  const gap = 7.0;

  Path page(double dir, double drop) {
    // dir: -1 left page, 1 right page. Outer corners sit higher than the
    // spine, like a book lying open.
    final inner = spine + dir * gap;
    final outer = spine + dir * 268;
    return Path()
      ..moveTo(inner, 432 + drop)
      ..quadraticBezierTo(spine + dir * 140, 330 + drop, outer, 398 + drop)
      ..lineTo(outer, 676 + drop)
      ..quadraticBezierTo(spine + dir * 140, 632 + drop, inner, 712 + drop)
      ..close();
  }

  // Soft shadow under the book.
  canvas.drawOval(
    Rect.fromCenter(center: const Offset(spine, 742), width: 560, height: 70),
    Paint()
      ..color = const Color(0x40501A08)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 26),
  );

  for (final dir in [-1.0, 1.0]) {
    // The stack of pages underneath, then the open page.
    canvas.drawPath(page(dir, 22), Paint()..color = _pageEdge);
    canvas.drawPath(page(dir, 11), Paint()..color = const Color(0xFFFBEAD6));
    canvas.drawPath(page(dir, 0), Paint()..color = _cream);
  }

  // A faint crease beside the spine on each page.
  for (final dir in [-1.0, 1.0]) {
    canvas.drawPath(
      page(dir, 0),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(spine + dir * gap, 0),
          Offset(spine + dir * 90, 0),
          [const Color(0x24A0522D), const Color(0x00A0522D)],
        ),
    );
  }

  // The ribbon starts under the right page's top edge and hangs below the
  // book, ending in a notch.
  const left = 600.0, right = 652.0, bottom = 800.0, notch = 30.0;
  final ribbon = Path()
    ..moveTo(left, 300)
    ..lineTo(right, 300)
    ..lineTo(right, bottom)
    ..lineTo((left + right) / 2, bottom - notch)
    ..lineTo(left, bottom)
    ..close();
  final belowTop = Path()
    ..moveTo(spine + gap, 432)
    ..quadraticBezierTo(spine + 140, 330, spine + 268, 398)
    ..lineTo(spine + 268, _s)
    ..lineTo(spine + gap, _s)
    ..close();
  canvas.drawPath(
    Path.combine(PathOperation.intersect, ribbon, belowTop),
    Paint()..color = _ribbon,
  );

  // Sparkles: the reading buddy.
  _sparkle(canvas, const Offset(742, 262), 64);
  _sparkle(canvas, const Offset(820, 360), 28);
}

void _sparkle(Canvas canvas, Offset c, double r) {
  final path = Path()..moveTo(c.dx, c.dy - r);
  for (var i = 0; i < 4; i++) {
    final a = -math.pi / 2 + i * math.pi / 2;
    final tip = c + Offset(math.cos(a), math.sin(a)) * r;
    final next =
        c + Offset(math.cos(a + math.pi / 2), math.sin(a + math.pi / 2)) * r;
    if (i == 0) path.moveTo(tip.dx, tip.dy);
    // Pinched sides make the star's arms slim and curved.
    path.quadraticBezierTo(c.dx, c.dy, next.dx, next.dy);
  }
  path.close();
  canvas.drawPath(path, Paint()..color = _cream);
}

enum IconStyle {
  /// Edge to edge, for iOS and Android: the system rounds the corners.
  fullBleed,

  /// macOS: a rounded square inset in the canvas, with a shadow.
  macos,

  /// Android adaptive icon background layer.
  background,

  /// Android adaptive icon foreground layer (transparent).
  foreground,
}

Future<List<int>> _render(IconStyle style, int px) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(px / _s);
  const full = Rect.fromLTWH(0, 0, _s, _s);

  switch (style) {
    case IconStyle.fullBleed:
      _paintBackground(canvas, full);
      _paintMotif(canvas);
    case IconStyle.background:
      _paintBackground(canvas, full);
    case IconStyle.foreground:
      // Adaptive icons show the middle 72 of 108 units; keep the book in
      // the middle 66 so round masks don't clip it.
      canvas.translate(_s / 2, _s / 2);
      canvas.scale(0.66);
      canvas.translate(-_s / 2, -_s / 2);
      _paintMotif(canvas);
    case IconStyle.macos:
      // Apple's grid: an 824-unit rounded square in a 1024 canvas.
      final tile = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: const Offset(_s / 2, _s / 2 - 6),
          width: 824,
          height: 824,
        ),
        const Radius.circular(186),
      );
      canvas.drawRRect(
        tile.shift(const Offset(0, 10)),
        Paint()
          ..color = const Color(0x4D000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
      );
      canvas.save();
      canvas.clipRRect(tile);
      _paintBackground(canvas, tile.outerRect);
      canvas.translate(_s / 2, _s / 2 - 6);
      canvas.scale(824 / _s);
      canvas.translate(-_s / 2, -_s / 2);
      _paintMotif(canvas);
      canvas.restore();
  }

  final image = await recorder.endRecording().toImage(px, px);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

void main() {
  testWidgets('generate app icons', (tester) async {
    await tester.runAsync(() async {
      Future<void> write(String path, IconStyle style, int px) async {
        final file = File(path);
        await file.parent.create(recursive: true);
        await file.writeAsBytes(await _render(style, px));
      }

      final preview = Platform.environment['ICON_PREVIEW_DIR'];
      if (preview != null) {
        await write('$preview/full_bleed.png', IconStyle.fullBleed, 512);
        await write('$preview/macos.png', IconStyle.macos, 512);
        await write('$preview/macos_32.png', IconStyle.macos, 32);
        await write('$preview/foreground.png', IconStyle.foreground, 432);
        return;
      }

      // Beside the title in the app's own bar, which rounds the corners.
      await write('assets/images/app_icon.png', IconStyle.fullBleed, 256);

      const mac = 'macos/Runner/Assets.xcassets/AppIcon.appiconset';
      for (final px in [16, 32, 64, 128, 256, 512, 1024]) {
        await write('$mac/app_icon_$px.png', IconStyle.macos, px);
      }

      const ios = 'ios/Runner/Assets.xcassets/AppIcon.appiconset';
      for (final (pt, scales) in [
        (20.0, [1, 2, 3]),
        (29.0, [1, 2, 3]),
        (40.0, [1, 2, 3]),
        (60.0, [2, 3]),
        (76.0, [1, 2]),
        (83.5, [2]),
        (1024.0, [1]),
      ]) {
        for (final x in scales) {
          final name = pt == pt.roundToDouble() ? '${pt.round()}' : '$pt';
          await write(
            '$ios/Icon-App-${name}x$name@${x}x.png',
            IconStyle.fullBleed,
            (pt * x).round(),
          );
        }
      }

      const res = 'android/app/src/main/res';
      for (final (density, scale) in [
        ('mdpi', 1.0),
        ('hdpi', 1.5),
        ('xhdpi', 2.0),
        ('xxhdpi', 3.0),
        ('xxxhdpi', 4.0),
      ]) {
        // Older Androids use the legacy 48dp icon as is.
        await write(
          '$res/mipmap-$density/ic_launcher.png',
          IconStyle.fullBleed,
          (48 * scale).round(),
        );
        final layer = (108 * scale).round();
        await write(
          '$res/mipmap-$density/ic_launcher_foreground.png',
          IconStyle.foreground,
          layer,
        );
        await write(
          '$res/mipmap-$density/ic_launcher_background.png',
          IconStyle.background,
          layer,
        );
      }
      await File('$res/mipmap-anydpi-v26/ic_launcher.xml')
          .create(recursive: true)
          .then(
            (f) => f.writeAsString(
              '<?xml version="1.0" encoding="utf-8"?>\n'
              '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
              '    <background android:drawable="@mipmap/ic_launcher_background" />\n'
              '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
              '</adaptive-icon>\n',
            ),
          );
    });
  });
}
