import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/typography.dart' show kFontFallback;

/// 启动动效（对照「AI越狱词 1.2.0」的 splash 时间线移植到 Flutter）：
///
/// 1. 背景光斑缓慢推近（scale 1.14 → 1.0，透明度 0 → 0.62）；
/// 2. 徽标 96dp：渐变描边圆环先画（1.24s ease-out），随后书签形 glyph 描线（cubic），
///    最后一枚青色小点弹出（#22D3EE）；
/// 3. 标题「Prompt Vault」上浮 12→0、副标题字距 0.34em 淡入；
/// 4. 132×2 的扫光条无限循环（透明 → #7C6BFF → #22D3EE → 透明）；
/// 5. 收尾 20% 时间整体淡出并放大到 1.06，结束回调 [onDone]。
class SplashGate extends StatefulWidget {
  const SplashGate({
    super.key,
    required this.onDone,
    this.duration = const Duration(milliseconds: 2000),
  });

  final VoidCallback onDone;
  final Duration duration;

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate> with TickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: widget.duration,
  );
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1150),
  )..repeat();

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((AnimationStatus s) {
      if (s == AnimationStatus.completed) widget.onDone();
    });
    _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    _sweep.dispose();
    super.dispose();
  }

  static double _seg(double t, double a, double b, Curve curve) {
    if (t <= a) return 0;
    if (t >= b) return 1;
    return curve.transform((t - a) / (b - a));
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF070A0E),
      child: AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[_c, _sweep]),
        builder: (BuildContext context, Widget? _) {
          final double t = _c.value;
          final double out = _seg(t, 0.80, 1.0, Curves.easeInOut);
          final double fade = 1 - out;
          final double outScale = 1 + 0.06 * out;
          if (fade <= 0.001) return const SizedBox.expand();

          final double bgZoom = 1.14 - 0.14 * _seg(t, 0.0, 1.0, Curves.easeOut);
          final double bgOpacity = 0.62 * _seg(t, 0.0, 0.5, Curves.easeOut);

          final double ring = _seg(t, 0.0, 0.62, Curves.easeOutCubic);
          final double glyph = _seg(t, 0.27, 0.78, Curves.easeOutCubic);
          final double spark = _seg(t, 0.55, 0.72, Curves.easeOutBack);
          final double markIn = _seg(t, 0.0, 0.30, Curves.easeOutCubic);

          final double nameIn = _seg(t, 0.22, 0.55, Curves.easeOutCubic);
          final double subIn = _seg(t, 0.30, 0.64, Curves.easeOutCubic);

          return Opacity(
            opacity: fade,
            child: Transform.scale(
              scale: outScale,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  Opacity(
                    opacity: bgOpacity,
                    child: Transform.scale(
                      scale: bgZoom,
                      child: const CustomPaint(painter: _SplashBgPainter()),
                    ),
                  ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Color(0xB8070A0E),
                          Color(0x47070A0E),
                          Color(0xEB070A0E),
                        ],
                        stops: <double>[0.0, 0.45, 1.0],
                      ),
                    ),
                  ),
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Opacity(
                          opacity: markIn,
                          child: Transform.scale(
                            scale: 0.82 + 0.18 * markIn,
                            child: SizedBox(
                              width: 96,
                              height: 96,
                              child: CustomPaint(
                                painter: _MarkPainter(
                                  ring: ring,
                                  glyph: glyph,
                                  spark: spark,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Transform.translate(
                          offset: Offset(0, 12 * (1 - nameIn)),
                          child: Opacity(
                            opacity: nameIn,
                            child: const Text(
                              'Prompt Vault',
                              style: TextStyle(
                                fontSize: 27,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.6,
                                color: Color(0xFFE9EEF7),
                                fontFamilyFallback: kFontFallback,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Transform.translate(
                          offset: Offset(0, 12 * (1 - subIn)),
                          child: Opacity(
                            opacity: subIn,
                            child: const Text(
                              'AI PROMPT · VAULT · OFFLINE',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 3.4,
                                color: Color(0xFF8B7CFF),
                                fontFamilyFallback: kFontFallback,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 28),
                        Opacity(
                          opacity: subIn,
                          child: SizedBox(
                            width: 132,
                            height: 2,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LayoutBuilder(
                                builder: (BuildContext context, BoxConstraints c) {
                                  final double w = c.maxWidth;
                                  final double bar = w * 0.4;
                                  final double left = w * (-1.2 + 4.4 * _sweep.value);
                                  return Stack(
                                    children: <Widget>[
                                      Positioned.fill(
                                        child: ColoredBox(color: Colors.white.withValues(alpha: 0.10)),
                                      ),
                                      Positioned(
                                        left: left,
                                        top: 0,
                                        bottom: 0,
                                        width: bar,
                                        child: const DecoratedBox(
                                          decoration: BoxDecoration(
                                            gradient: LinearGradient(
                                              colors: <Color>[
                                                Color(0x007C6BFF),
                                                Color(0xFF7C6BFF),
                                                Color(0xFF22D3EE),
                                                Color(0x0022D3EE),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 徽标：渐变描边圆环 + 书签 glyph（SVG `M39 28h22v44l-11-8-11 8z`）+ 青色星点。
class _MarkPainter extends CustomPainter {
  const _MarkPainter({
    required this.ring,
    required this.glyph,
    required this.spark,
  });

  final double ring;
  final double glyph;
  final double spark;

  @override
  void paint(Canvas canvas, Size size) {
    final double k = size.shortestSide / 100.0;
    final Offset center = size.center(Offset.zero);

    // 圆环：stroke-dasharray 290 → 0，按 1.25s 画出；描边用左上行→右下行的 紫→青 线性渐变。
    if (ring > 0) {
      final Rect r = Rect.fromCircle(center: center, radius: 45 * k);
      final Paint ringPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2 * k
        ..strokeCap = StrokeCap.round
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[Color(0xFF7C6BFF), Color(0xFF22D3EE)],
        ).createShader(r);
      canvas.drawArc(r, -math.pi / 2, math.pi * 2 * ring, false, ringPaint);
    }

    // 书签 glyph：按路径长度截取，模拟 stroke-dashoffset 64 → 0 的描线。
    if (glyph > 0) {
      final Path p = Path()
        ..moveTo(39 * k, 28 * k)
        ..lineTo(61 * k, 28 * k)
        ..lineTo(61 * k, 72 * k)
        ..lineTo(50 * k, 64 * k)
        ..lineTo(39 * k, 72 * k)
        ..close();
      final Iterable<ui.PathMetric> metrics = p.computeMetrics();
      final Paint glyphPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4 * k
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = const Color(0xFFEAF1FF);
      for (final ui.PathMetric m in metrics) {
        canvas.drawPath(m.extractPath(0, m.length * glyph), glyphPaint);
      }
    }

    // 星点：#22D3EE，r=2.6，位置 (76, 30)，scale .4 → 1。
    if (spark > 0) {
      final double alpha = spark >= 1.0 ? 0.95 : 0.95 * spark;
      final Paint sparkPaint = Paint()
        ..color = const Color(0xFF22D3EE).withValues(alpha: alpha);
      canvas.drawCircle(Offset(76 * k, 30 * k), 2.6 * k * spark, sparkPaint);
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) =>
      old.ring != ring || old.glyph != glyph || old.spark != spark;
}

/// 启动背景：深色底 + 三团柔光（紫 / 青 / 蓝），对应 AI越狱词 的 splash.png + veil。
class _SplashBgPainter extends CustomPainter {
  const _SplashBgPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = const Color(0xFF070A0E));
    void bloom(Alignment align, double radiusFactor, Color color) {
      final Offset c = align.alongSize(size);
      final double radius = size.shortestSide * radiusFactor;
      final Rect r = Rect.fromCircle(center: c, radius: radius);
      final Paint p = Paint()
        ..shader = RadialGradient(
          colors: <Color>[color, color.withValues(alpha: 0)],
        ).createShader(r);
      canvas.drawCircle(c, radius, p);
    }

    bloom(const Alignment(-0.55, -0.35), 0.75, const Color(0x8C7C6BFF));
    bloom(const Alignment(0.85, 0.25), 0.7, const Color(0x6B22D3EE));
    bloom(const Alignment(-0.1, 0.9), 0.65, const Color(0x524E7DFF));
  }

  @override
  bool shouldRepaint(_SplashBgPainter oldDelegate) => false;
}
