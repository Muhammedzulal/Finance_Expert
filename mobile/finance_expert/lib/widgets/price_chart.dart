import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/chart_pattern_analyzer.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';

/// Fiyat geçmişini Çizgi veya Mum (OHLC) grafik olarak çizer ve
/// tespit edilen grafik formasyonunu (tepe/çukur, boyun, destek/direnç) üzerinde gösterir.
class PriceChart extends StatelessWidget {
  final List<Quote> points;
  final double height;
  final bool candlestick;
  final DetectedFormation? formation;
  final bool showFormation;

  const PriceChart({
    super.key,
    required this.points,
    this.height = 220,
    this.candlestick = false,
    this.formation,
    this.showFormation = true,
  });

  @override
  Widget build(BuildContext context) {
    if (points.length < 2) {
      return SizedBox(
        height: height,
        child: Center(
          child: Text(
            'Grafik için yeterli fiyat verisi yok.',
            style: TextStyle(color: AppColors.muted, fontSize: 13),
          ),
        ),
      );
    }
    final List<double> lows =
        points.map((p) => math.min(p.low, p.price)).toList();
    final List<double> highs =
        points.map((p) => math.max(p.high, p.price)).toList();
    double minPrice = lows.reduce(math.min);
    double maxPrice = highs.reduce(math.max);

    final DetectedFormation? activeFormation = showFormation ? formation : null;
    if (activeFormation != null) {
      for (final FormationLine l in activeFormation.lines) {
        minPrice = math.min(minPrice, math.min(l.startPrice, l.endPrice));
        maxPrice = math.max(maxPrice, math.max(l.startPrice, l.endPrice));
      }
      for (final FormationPoint p in activeFormation.pivots) {
        minPrice = math.min(minPrice, p.price);
        maxPrice = math.max(maxPrice, p.price);
      }
      for (final FormationCurve c in activeFormation.curves) {
        for (final double v in c.values) {
          minPrice = math.min(minPrice, v);
          maxPrice = math.max(maxPrice, v);
        }
      }
    }

    final double diff = points.last.price - points.first.price;
    final Color lineColor = diff > 0.0001
        ? AppColors.accent
        : diff < -0.0001
            ? AppColors.negative
            : AppColors.warning;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: height,
          width: double.infinity,
          child: CustomPaint(
            painter: candlestick
                ? _CandlePainter(
                    points: points,
                    minPrice: minPrice,
                    maxPrice: maxPrice,
                    gridColor: AppColors.border,
                    formation: activeFormation,
                    labelBgColor: AppColors.card,
                    labelTextColor: AppColors.textPrimary,
                    warningColor: AppColors.warning,
                  )
                : _LinePainter(
                    prices: points.map((p) => p.price).toList(),
                    minPrice: minPrice,
                    maxPrice: maxPrice,
                    color: lineColor,
                    gridColor: AppColors.border,
                    formation: activeFormation,
                    labelBgColor: AppColors.card,
                    labelTextColor: AppColors.textPrimary,
                    warningColor: AppColors.warning,
                  ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              formatShortTime(points.first.asOf),
              style: TextStyle(color: AppColors.subtle, fontSize: 11),
            ),
            Text(
              'En düşük ${formatMoney(minPrice, suffix: '')} · En yüksek ${formatMoney(maxPrice, suffix: '')}',
              style: TextStyle(color: AppColors.subtle, fontSize: 11),
            ),
            Text(
              formatShortTime(points.last.asOf),
              style: TextStyle(color: AppColors.subtle, fontSize: 11),
            ),
          ],
        ),
      ],
    );
  }
}

void _drawDashedLine(
  Canvas canvas,
  Offset p1,
  Offset p2,
  Paint paint, {
  double dashLength = 6,
  double gapLength = 4,
}) {
  final double dx = p2.dx - p1.dx;
  final double dy = p2.dy - p1.dy;
  final double total = math.sqrt(dx * dx + dy * dy);
  if (total <= 0) return;
  final double ux = dx / total;
  final double uy = dy / total;
  double dist = 0;
  while (dist < total) {
    final double segEnd = math.min(dist + dashLength, total);
    canvas.drawLine(
      Offset(p1.dx + ux * dist, p1.dy + uy * dist),
      Offset(p1.dx + ux * segEnd, p1.dy + uy * segEnd),
      paint,
    );
    dist += dashLength + gapLength;
  }
}

void _drawPillTag(
  Canvas canvas,
  Size canvasSize,
  Offset anchor,
  String text, {
  required Color borderColor,
  required Color bgColor,
  required Color textColor,
  required bool above,
}) {
  final TextPainter tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        color: textColor,
        fontSize: 9.5,
        fontWeight: FontWeight.w700,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();

  const double hPad = 5;
  const double vPad = 2;
  final double boxW = tp.width + hPad * 2;
  final double boxH = tp.height + vPad * 2;

  double left = anchor.dx - boxW / 2;
  left = left.clamp(2.0, math.max(2.0, canvasSize.width - boxW - 2.0));

  double top = above ? (anchor.dy - boxH - 6) : (anchor.dy + 6);
  top = top.clamp(2.0, math.max(2.0, canvasSize.height - boxH - 2.0));

  final RRect rrect = RRect.fromRectAndRadius(
    Rect.fromLTWH(left, top, boxW, boxH),
    const Radius.circular(5),
  );
  canvas.drawRRect(rrect, Paint()..color = bgColor.withValues(alpha: 0.92));
  canvas.drawRRect(
    rrect,
    Paint()
      ..color = borderColor.withValues(alpha: 0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0,
  );
  tp.paint(canvas, Offset(left + hPad, top + vPad));
}

void _paintFormationOverlay({
  required Canvas canvas,
  required Size size,
  required DetectedFormation formation,
  required Offset Function(int index, double price) toOffset,
  required Color labelBgColor,
  required Color labelTextColor,
  required Color warningColor,
}) {
  final Color signalColor = formation.signal == FormationSignal.bullish
      ? AppColors.accent
      : formation.signal == FormationSignal.bearish
          ? AppColors.negative
          : warningColor;

  // 0. Formasyon stiline göre arka plan dolgusu, eğriler, kanatlar veya mum vurgusu
  switch (formation.drawStyle) {
    case FormationDrawStyle.shadedChannel:
      FormationLine? upperLine;
      FormationLine? lowerLine;
      for (final FormationLine line in formation.lines) {
        if (line.kind == FormationLineKind.resistance) upperLine = line;
        if (line.kind == FormationLineKind.support) lowerLine = line;
      }
      if (upperLine != null && lowerLine != null) {
        final Offset u1 = toOffset(upperLine.startIndex, upperLine.startPrice);
        final Offset u2 = toOffset(upperLine.endIndex, upperLine.endPrice);
        final Offset l1 = toOffset(lowerLine.startIndex, lowerLine.startPrice);
        final Offset l2 = toOffset(lowerLine.endIndex, lowerLine.endPrice);
        final Path bodyPath = Path()
          ..moveTo(u1.dx, u1.dy)
          ..lineTo(u2.dx, u2.dy)
          ..lineTo(l2.dx, l2.dy)
          ..lineTo(l1.dx, l1.dy)
          ..close();
        canvas.drawPath(
          bodyPath,
          Paint()
            ..color = signalColor.withValues(alpha: 0.12)
            ..style = PaintingStyle.fill,
        );
      }
    case FormationDrawStyle.diamond:
      if (formation.pivots.length >= 4) {
        final Offset p0 = toOffset(formation.pivots[0].index, formation.pivots[0].price);
        final Offset p1 = toOffset(formation.pivots[1].index, formation.pivots[1].price);
        final Offset p2 = toOffset(formation.pivots[2].index, formation.pivots[2].price);
        final Offset p3 = toOffset(formation.pivots[3].index, formation.pivots[3].price);
        final Path diamond = Path()
          ..moveTo(p0.dx, p0.dy)
          ..lineTo(p1.dx, p1.dy)
          ..lineTo(p2.dx, p2.dy)
          ..lineTo(p3.dx, p3.dy)
          ..close();
        canvas.drawPath(
          diamond,
          Paint()
            ..color = signalColor.withValues(alpha: 0.15)
            ..style = PaintingStyle.fill,
        );
        canvas.drawPath(
          diamond,
          Paint()
            ..color = signalColor.withValues(alpha: 0.92)
            ..strokeWidth = 2.2
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round,
        );
      }
    case FormationDrawStyle.harmonic:
      if (formation.pivots.length >= 4) {
        final List<Offset> pts = formation.pivots
            .map((p) => toOffset(p.index, p.price))
            .toList();
        final Paint wingFill = Paint()
          ..color = signalColor.withValues(alpha: 0.16)
          ..style = PaintingStyle.fill;
        if (pts.length >= 5) {
          // X-A-B ve B-C-D harmonik kanat üçgenleri
          final Path wing1 = Path()
            ..moveTo(pts[0].dx, pts[0].dy)
            ..lineTo(pts[1].dx, pts[1].dy)
            ..lineTo(pts[2].dx, pts[2].dy)
            ..close();
          final Path wing2 = Path()
            ..moveTo(pts[2].dx, pts[2].dy)
            ..lineTo(pts[3].dx, pts[3].dy)
            ..lineTo(pts[4].dx, pts[4].dy)
            ..close();
          canvas.drawPath(wing1, wingFill);
          canvas.drawPath(wing2, wingFill);
        } else {
          // 4 noktalı ABCD kanatları
          final Path wing1 = Path()
            ..moveTo(pts[0].dx, pts[0].dy)
            ..lineTo(pts[1].dx, pts[1].dy)
            ..lineTo(pts[2].dx, pts[2].dy)
            ..close();
          final Path wing2 = Path()
            ..moveTo(pts[1].dx, pts[1].dy)
            ..lineTo(pts[2].dx, pts[2].dy)
            ..lineTo(pts[3].dx, pts[3].dy)
            ..close();
          canvas.drawPath(wing1, wingFill);
          canvas.drawPath(wing2, wingFill);
        }
        final Path zigzag = Path()..moveTo(pts[0].dx, pts[0].dy);
        for (int i = 1; i < pts.length; i++) {
          zigzag.lineTo(pts[i].dx, pts[i].dy);
        }
        canvas.drawPath(
          zigzag,
          Paint()
            ..color = signalColor.withValues(alpha: 0.95)
            ..strokeWidth = 2.2
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round,
        );
      }
    case FormationDrawStyle.cupCurve:
      if (formation.pivots.length >= 3) {
        final Offset left = toOffset(
          formation.pivots[0].index,
          formation.pivots[0].price,
        );
        final Offset mid = toOffset(
          formation.pivots[1].index,
          formation.pivots[1].price,
        );
        final Offset right = toOffset(
          formation.pivots[2].index,
          formation.pivots[2].price,
        );
        // Parabolik kontrol noktası: eğri tam mid (dip/tepe) noktasından geçsin
        final Offset ctrl = Offset(
          2 * mid.dx - 0.5 * (left.dx + right.dx),
          2 * mid.dy - 0.5 * (left.dy + right.dy),
        );
        final Path cupPath = Path()
          ..moveTo(left.dx, left.dy)
          ..quadraticBezierTo(ctrl.dx, ctrl.dy, right.dx, right.dy);
        if (formation.pivots.length >= 4) {
          final Offset handle = toOffset(
            formation.pivots[3].index,
            formation.pivots[3].price,
          );
          cupPath.lineTo(handle.dx, handle.dy);
        }
        canvas.drawPath(
          cupPath,
          Paint()
            ..color = signalColor.withValues(alpha: 0.92)
            ..strokeWidth = 2.4
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }
    case FormationDrawStyle.candleHighlight:
      final int? hs = formation.highlightStartIndex;
      final int? he = formation.highlightEndIndex;
      if (hs != null && he != null && size.width > 16.0) {
        final double x1 = toOffset(hs, 0).dx;
        final double x2 = toOffset(he, 0).dx;
        final double maxLeft = math.max(2.0, size.width - 14.0);
        final double left = (math.min(x1, x2) - 9.0).clamp(2.0, maxLeft);
        final double minRight = math.min(size.width - 2.0, left + 12.0);
        final double right = (math.max(x1, x2) + 9.0).clamp(
          minRight,
          size.width - 2.0,
        );
        final RRect band = RRect.fromRectAndRadius(
          Rect.fromLTRB(left, 6.0, right, math.max(12.0, size.height - 6.0)),
          const Radius.circular(6),
        );
        canvas.drawRRect(
          band,
          Paint()
            ..color = signalColor.withValues(alpha: 0.16)
            ..style = PaintingStyle.fill,
        );
        canvas.drawRRect(
          band,
          Paint()
            ..color = signalColor.withValues(alpha: 0.72)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );
      }
    case FormationDrawStyle.crossCurves:
      for (final FormationCurve curve in formation.curves) {
        if (curve.values.length < 2) continue;
        final Color curveColor = curve.isFast ? AppColors.blue : warningColor;
        final Path path = Path();
        for (int i = 0; i < curve.values.length; i++) {
          final Offset pt = toOffset(curve.startIndex + i, curve.values[i]);
          if (i == 0) {
            path.moveTo(pt.dx, pt.dy);
          } else {
            path.lineTo(pt.dx, pt.dy);
          }
        }
        canvas.drawPath(
          path,
          Paint()
            ..color = curveColor.withValues(alpha: 0.92)
            ..strokeWidth = curve.isFast ? 2.1 : 1.9
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
        final Offset endPt = toOffset(
          curve.startIndex + curve.values.length - 1,
          curve.values.last,
        );
        _drawPillTag(
          canvas,
          size,
          Offset(endPt.dx - 18, endPt.dy),
          curve.label,
          borderColor: curveColor,
          bgColor: labelBgColor,
          textColor: curveColor,
          above: curve.isFast,
        );
      }
    case FormationDrawStyle.zigzag:
      if (formation.pivots.length >= 2) {
        final Path zigzag = Path();
        for (int i = 0; i < formation.pivots.length; i++) {
          final Offset pt = toOffset(
            formation.pivots[i].index,
            formation.pivots[i].price,
          );
          if (i == 0) {
            zigzag.moveTo(pt.dx, pt.dy);
          } else {
            zigzag.lineTo(pt.dx, pt.dy);
          }
        }
        canvas.drawPath(
          zigzag,
          Paint()
            ..color = signalColor.withValues(alpha: 0.9)
            ..strokeWidth = 2.2
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round,
        );
      }
  }

  // 1. Rehber çizgileri (Direk, Direnç, Destek, Boyun, Fibonacci oran çizgileri)
  for (final FormationLine line in formation.lines) {
    final Color c;
    switch (line.kind) {
      case FormationLineKind.resistance:
        c = AppColors.negative;
      case FormationLineKind.support:
        c = AppColors.accent;
      case FormationLineKind.neckline:
        c = warningColor;
      case FormationLineKind.pattern:
        c = signalColor;
    }
    final Offset p1 = toOffset(line.startIndex, line.startPrice);
    final Offset p2 = toOffset(line.endIndex, line.endPrice);
    final Paint lp = Paint()
      ..color = c.withValues(alpha: line.kind == FormationLineKind.pattern ? 0.95 : 0.85)
      ..strokeWidth = line.kind == FormationLineKind.pattern ? 2.6 : 1.6
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    if (line.dashed) {
      _drawDashedLine(canvas, p1, p2, lp);
    } else {
      canvas.drawLine(p1, p2, lp);
    }

    final bool centerLabel =
        line.kind == FormationLineKind.pattern ||
        formation.drawStyle == FormationDrawStyle.harmonic;
    final Offset tagAnchor = centerLabel
        ? Offset((p1.dx + p2.dx) / 2, (p1.dy + p2.dy) / 2)
        : Offset(math.max(p1.dx, p2.dx) - 24, p2.dy);
    final String tag = centerLabel
        ? line.label
        : '${line.label} ${formatMoney(line.endPrice, suffix: '')}';
    _drawPillTag(
      canvas,
      size,
      tagAnchor,
      tag,
      borderColor: c,
      bgColor: labelBgColor,
      textColor: c,
      above: line.kind != FormationLineKind.support,
    );
  }

  // 2. Pivot noktaları ve etiketleri (Tepe 1, Baş, Çukur, X-A-B-C-D, Kesişim, Mum...)
  for (final FormationPoint p in formation.pivots) {
    final Offset pt = toOffset(p.index, p.price);
    final Color dotColor = p.isPeak ? AppColors.negative : AppColors.accent;
    canvas.drawCircle(pt, 7.0, Paint()..color = dotColor.withValues(alpha: 0.22));
    canvas.drawCircle(pt, 3.8, Paint()..color = dotColor);
    canvas.drawCircle(
      pt,
      3.8,
      Paint()
        ..color = labelBgColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    _drawPillTag(
      canvas,
      size,
      pt,
      p.label,
      borderColor: dotColor,
      bgColor: labelBgColor,
      textColor: labelTextColor,
      above: p.isPeak,
    );
  }
}

class _LinePainter extends CustomPainter {
  final List<double> prices;
  final double minPrice;
  final double maxPrice;
  final Color color;
  final Color gridColor;
  final DetectedFormation? formation;
  final Color labelBgColor;
  final Color labelTextColor;
  final Color warningColor;

  _LinePainter({
    required this.prices,
    required this.minPrice,
    required this.maxPrice,
    required this.color,
    required this.gridColor,
    required this.formation,
    required this.labelBgColor,
    required this.labelTextColor,
    required this.warningColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double range = (maxPrice - minPrice).abs() < 1e-9
        ? 1
        : maxPrice - minPrice;
    final double padding = formation != null ? 22 : 8;
    final double usableHeight = math.max(10, size.height - padding * 2);

    Offset toOffset(int index, double price) {
      final int clamped = index.clamp(0, prices.length - 1);
      final double x = prices.length == 1
          ? 0
          : size.width * clamped / (prices.length - 1);
      final double y =
          padding + usableHeight * (1 - (price - minPrice) / range);
      return Offset(x, y);
    }

    final Paint grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (int i = 0; i < 4; i++) {
      final double y = padding + usableHeight * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final Path line = Path()
      ..moveTo(toOffset(0, prices[0]).dx, toOffset(0, prices[0]).dy);
    for (int i = 1; i < prices.length; i++) {
      final Offset pt = toOffset(i, prices[i]);
      line.lineTo(pt.dx, pt.dy);
    }

    final Path area = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    final Paint fill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [color.withValues(alpha: 0.24), color.withValues(alpha: 0.0)],
      ).createShader(Offset.zero & size);
    canvas.drawPath(area, fill);

    final Paint stroke = Paint()
      ..color = color
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(line, stroke);

    final Offset last = toOffset(prices.length - 1, prices.last);
    canvas.drawCircle(last, 4.2, Paint()..color = color);

    if (formation != null) {
      _paintFormationOverlay(
        canvas: canvas,
        size: size,
        formation: formation!,
        toOffset: toOffset,
        labelBgColor: labelBgColor,
        labelTextColor: labelTextColor,
        warningColor: warningColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LinePainter old) =>
      old.prices != prices ||
      old.color != color ||
      old.gridColor != gridColor ||
      old.formation != formation ||
      old.labelBgColor != labelBgColor;
}

class _CandlePainter extends CustomPainter {
  final List<Quote> points;
  final double minPrice;
  final double maxPrice;
  final Color gridColor;
  final DetectedFormation? formation;
  final Color labelBgColor;
  final Color labelTextColor;
  final Color warningColor;

  _CandlePainter({
    required this.points,
    required this.minPrice,
    required this.maxPrice,
    required this.gridColor,
    required this.formation,
    required this.labelBgColor,
    required this.labelTextColor,
    required this.warningColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double range = (maxPrice - minPrice).abs() < 1e-9
        ? 1
        : maxPrice - minPrice;
    final double padding = formation != null ? 22 : 8;
    final double usableHeight = math.max(10, size.height - padding * 2);

    double yFor(double price) =>
        padding + usableHeight * (1 - (price - minPrice) / range);

    final int count = points.length;
    final double step = size.width / math.max(count, 1);

    Offset toOffset(int index, double price) {
      final int clamped = index.clamp(0, math.max(0, count - 1));
      return Offset(step * clamped + step / 2, yFor(price));
    }

    final Paint grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (int i = 0; i < 4; i++) {
      final double y = padding + usableHeight * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final double candleWidth = math.max(3.0, math.min(12.0, step * 0.62));

    for (int i = 0; i < count; i++) {
      final Quote q = points[i];
      final double open = q.open;
      final double close = q.close;
      final double high = math.max(q.high, math.max(open, close));
      final double low = math.min(q.low, math.min(open, close));
      final bool bullish = close >= open;
      final Color c = bullish ? AppColors.accent : AppColors.negative;

      final double cx = step * i + step / 2;
      final double yHigh = yFor(high);
      final double yLow = yFor(low);
      final double yOpen = yFor(open);
      final double yClose = yFor(close);

      final Paint wickPaint = Paint()
        ..color = c
        ..strokeWidth = 1.4;
      canvas.drawLine(Offset(cx, yHigh), Offset(cx, yLow), wickPaint);

      final double top = math.min(yOpen, yClose);
      final double bodyH = math.max(2.0, (yClose - yOpen).abs());
      final Rect rect = Rect.fromLTWH(
        cx - candleWidth / 2,
        top,
        candleWidth,
        bodyH,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(1.5)),
        Paint()..color = c,
      );
    }

    if (formation != null) {
      _paintFormationOverlay(
        canvas: canvas,
        size: size,
        formation: formation!,
        toOffset: toOffset,
        labelBgColor: labelBgColor,
        labelTextColor: labelTextColor,
        warningColor: warningColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CandlePainter old) =>
      old.points != points ||
      old.gridColor != gridColor ||
      old.formation != formation ||
      old.labelBgColor != labelBgColor;
}
