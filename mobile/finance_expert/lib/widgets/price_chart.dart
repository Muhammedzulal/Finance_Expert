import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/chart_pattern_analyzer.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';

/// Fiyat geçmişini Çizgi veya Mum (OHLC) grafik olarak çizer ve
/// tespit edilen grafik formasyonunu yüksek kontrastlı, çakışmasız etiketler,
/// numaralı pivot noktaları, bölge vurgusu ve kırılım yön okuyla gösterir.
class PriceChart extends StatelessWidget {
  final List<Quote> points;
  final double height;
  final bool candlestick;
  final DetectedFormation? formation;
  final bool showFormation;
  final VoidCallback? onExpand;

  const PriceChart({
    super.key,
    required this.points,
    this.height = 260,
    this.candlestick = false,
    this.formation,
    this.showFormation = true,
    this.onExpand,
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

    final bool isDark = AppColors.card.computeLuminance() < 0.4;
    // Fiyat grafiğinin yeşil/kırmızı renklerinden tamamen farklı, yüksek kontrastlı formasyon paleti
    final _FormationPalette palette = _FormationPalette.forBrightness(isDark);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (activeFormation != null) ...[
          _buildFormationHeader(activeFormation, palette),
          const SizedBox(height: 8),
        ],
        Container(
          decoration: BoxDecoration(
            color: AppColors.background.withValues(alpha: isDark ? 0.45 : 0.65),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: activeFormation != null
                  ? palette.pattern.withValues(alpha: 0.45)
                  : AppColors.border,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            height: height,
            width: double.infinity,
            child: CustomPaint(
              painter: candlestick
                  ? _CandlePainter(
                      points: points,
                      minPrice: minPrice,
                      maxPrice: maxPrice,
                      gridColor: AppColors.border,
                      subtleTextColor: AppColors.subtle,
                      formation: activeFormation,
                      labelBgColor: AppColors.card,
                      labelTextColor: AppColors.textPrimary,
                      palette: palette,
                      isDark: isDark,
                    )
                  : _LinePainter(
                      prices: points.map((p) => p.price).toList(),
                      minPrice: minPrice,
                      maxPrice: maxPrice,
                      color: lineColor,
                      gridColor: AppColors.border,
                      subtleTextColor: AppColors.subtle,
                      formation: activeFormation,
                      labelBgColor: AppColors.card,
                      labelTextColor: AppColors.textPrimary,
                      palette: palette,
                      isDark: isDark,
                    ),
            ),
          ),
        ),
        if (activeFormation != null) ...[
          const SizedBox(height: 8),
          _buildLegendRow(activeFormation, palette),
        ],
        const SizedBox(height: 6),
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

  Widget _buildFormationHeader(
    DetectedFormation f,
    _FormationPalette palette,
  ) {
    final Color sigColor = f.signal == FormationSignal.bullish
        ? AppColors.accent
        : f.signal == FormationSignal.bearish
            ? AppColors.negative
            : AppColors.warning;
    final IconData sigIcon = f.signal == FormationSignal.bullish
        ? Icons.north_east_rounded
        : f.signal == FormationSignal.bearish
            ? Icons.south_east_rounded
            : Icons.east_rounded;

    return GestureDetector(
      onTap: onExpand,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: palette.pattern.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: palette.pattern.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: sigColor.withValues(alpha: 0.2),
                shape: BoxShape.circle,
              ),
              child: Icon(sigIcon, size: 14, color: sigColor),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                f.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: palette.pattern.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '%${f.confidence}',
                style: TextStyle(
                  color: palette.pattern,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            if (onExpand != null) ...[
              const SizedBox(width: 6),
              Icon(
                Icons.open_in_full_rounded,
                size: 15,
                color: palette.pattern,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildLegendRow(DetectedFormation f, _FormationPalette palette) {
    final List<Widget> items = [];

    Widget chip(Color c, String label, {bool dot = false, bool dashed = false}) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot)
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(color: c, shape: BoxShape.circle),
            )
          else
            Container(
              width: 14,
              height: dashed ? 2 : 3.2,
              decoration: BoxDecoration(
                color: c,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: AppColors.muted,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      );
    }

    if (f.drawStyle == FormationDrawStyle.crossCurves) {
      for (final FormationCurve c in f.curves) {
        items.add(chip(c.isFast ? palette.pattern : palette.neckline, c.label));
      }
    } else if (f.drawStyle == FormationDrawStyle.candleHighlight) {
      items.add(chip(palette.pattern, 'Mum Formasyon Bölgesi'));
    } else {
      items.add(chip(palette.pattern, 'Formasyon Çizimi'));
    }

    final bool hasRes =
        f.lines.any((l) => l.kind == FormationLineKind.resistance);
    final bool hasSup =
        f.lines.any((l) => l.kind == FormationLineKind.support);
    final bool hasNeck =
        f.lines.any((l) => l.kind == FormationLineKind.neckline);
    final bool hasPeaks = f.pivots.any((p) => p.isPeak);
    final bool hasTroughs = f.pivots.any((p) => !p.isPeak);

    if (hasRes || hasPeaks) {
      items.add(
        chip(
          palette.peakResistance,
          hasRes ? 'Tepe / Direnç' : 'Tepe',
          dot: !hasRes,
          dashed: hasRes,
        ),
      );
    }
    if (hasSup || hasTroughs) {
      items.add(
        chip(
          palette.troughSupport,
          hasSup ? 'Dip / Destek' : 'Dip',
          dot: !hasSup,
          dashed: hasSup,
        ),
      );
    }
    if (hasNeck) {
      items.add(
        chip(
          palette.neckline,
          f.drawStyle == FormationDrawStyle.harmonic ? 'Fibonacci' : 'Boyun',
          dashed: true,
        ),
      );
    }
    if (f.signal != FormationSignal.neutral && f.id != 'trend_overview') {
      items.add(
        chip(
          f.signal == FormationSignal.bullish
              ? palette.bullArrow
              : palette.bearArrow,
          'Kırılım Yönü',
          dashed: true,
        ),
      );
    }

    return Wrap(
      spacing: 11,
      runSpacing: 5,
      children: items,
    );
  }
}

/// Yeşil/kırmızı fiyat grafiğinden tamamen ayrışan yüksek kontrastlı formasyon renk paleti.
class _FormationPalette {
  /// Ana formasyon gövdesi (ZigZag, Kupa, Elmas, Harmonik, Bayrak Direği) — Turkuaz / Mavi
  final Color pattern;

  /// Tepe noktaları ve Direnç çizgileri — Parlak Turuncu
  final Color peakResistance;

  /// Dip/Çukur noktaları ve Destek çizgileri — Parlak Mor
  final Color troughSupport;

  /// Boyun çizgisi ve Fibonacci oranları — Altın Sarı
  final Color neckline;

  /// Yükseliş kırılım oku — Parlak Turkuaz-Yeşil
  final Color bullArrow;

  /// Düşüş kırılım oku — Parlak Fuşya / Pembe
  final Color bearArrow;

  const _FormationPalette({
    required this.pattern,
    required this.peakResistance,
    required this.troughSupport,
    required this.neckline,
    required this.bullArrow,
    required this.bearArrow,
  });

  factory _FormationPalette.forBrightness(bool isDark) {
    if (isDark) {
      return const _FormationPalette(
        pattern: Color(0xFF22D3EE), // Parlak Turkuaz (Cyan)
        peakResistance: Color(0xFFFB923C), // Parlak Turuncu
        troughSupport: Color(0xFFC084FC), // Parlak Mor (Violet)
        neckline: Color(0xFFFACC15), // Altın Sarı
        bullArrow: Color(0xFF2DD4BF), // Parlak Teal
        bearArrow: Color(0xFFF472B6), // Parlak Fuşya
      );
    }
    return const _FormationPalette(
      pattern: Color(0xFF0284C7), // Koyu Canlı Mavi
      peakResistance: Color(0xFFEA580C), // Koyu Turuncu
      troughSupport: Color(0xFF7C3AED), // Canlı Mor
      neckline: Color(0xFFD97706), // Koyu Amber / Altın
      bullArrow: Color(0xFF0D9488), // Koyu Teal
      bearArrow: Color(0xFFDB2777), // Canlı Fuşya
    );
  }
}

/// Çizim alanı kenar boşlukları ve fiyat ekseni ölçeği
class _ChartViewport {
  final double leftPad;
  final double rightPad;
  final double topPad;
  final double bottomPad;
  final double usableWidth;
  final double usableHeight;
  final double minPrice;
  final double range;

  _ChartViewport({
    required Size size,
    required this.minPrice,
    required double maxPrice,
    required bool hasFormation,
  })  : leftPad = 12,
        rightPad = 56,
        topPad = hasFormation ? 28 : 12,
        bottomPad = hasFormation ? 26 : 12,
        usableWidth = math.max(20, size.width - 12 - 56),
        usableHeight = math.max(
          20,
          size.height - (hasFormation ? 28 : 12) - (hasFormation ? 26 : 12),
        ),
        range = (maxPrice - minPrice).abs() < 1e-9 ? 1 : (maxPrice - minPrice);

  double yFor(double price) =>
      topPad + usableHeight * (1 - (price - minPrice) / range);
}

void _drawGridAndPriceAxis(
  Canvas canvas,
  Size size,
  _ChartViewport vp,
  Color gridColor,
  Color textColor,
) {
  final Paint grid = Paint()
    ..color = gridColor.withValues(alpha: 0.65)
    ..strokeWidth = 0.9;

  for (int i = 0; i < 4; i++) {
    final double ratio = i / 3;
    final double y = vp.topPad + vp.usableHeight * ratio;
    canvas.drawLine(
      Offset(vp.leftPad, y),
      Offset(size.width - vp.rightPad + 4, y),
      grid,
    );

    final double price = vp.minPrice + vp.range * (1 - ratio);
    final TextPainter tp = TextPainter(
      text: TextSpan(
        text: formatMoney(price, suffix: ''),
        style: TextStyle(
          color: textColor,
          fontSize: 9.5,
          fontWeight: FontWeight.w500,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: vp.rightPad - 6);
    tp.paint(
      canvas,
      Offset(size.width - vp.rightPad + 6, y - tp.height / 2),
    );
  }
}

void _drawDashedLine(
  Canvas canvas,
  Offset p1,
  Offset p2,
  Paint paint, {
  double dashLength = 7,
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

/// Halo (arka plan konturu) + parlak ön plan çizgisi çizer; mum veya fiyat
/// çizgisiyle çakışsa bile her zaman jilet gibi net görünür.
void _drawCasedPath(
  Canvas canvas,
  Path path, {
  required Color color,
  required Color haloColor,
  double strokeWidth = 2.8,
}) {
  canvas.drawPath(
    path,
    Paint()
      ..color = haloColor.withValues(alpha: 0.85)
      ..strokeWidth = strokeWidth + 3.0
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round,
  );
  canvas.drawPath(
    path,
    Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round,
  );
}

void _drawCasedLine(
  Canvas canvas,
  Offset p1,
  Offset p2, {
  required Color color,
  required Color haloColor,
  double strokeWidth = 2.2,
  bool dashed = false,
}) {
  final Paint halo = Paint()
    ..color = haloColor.withValues(alpha: 0.8)
    ..strokeWidth = strokeWidth + 2.4
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.stroke;
  final Paint fg = Paint()
    ..color = color
    ..strokeWidth = strokeWidth
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.stroke;
  if (dashed) {
    _drawDashedLine(canvas, p1, p2, halo);
    _drawDashedLine(canvas, p1, p2, fg);
  } else {
    canvas.drawLine(p1, p2, halo);
    canvas.drawLine(p1, p2, fg);
  }
}

void _drawDirectionArrow(
  Canvas canvas,
  Offset start,
  Offset end, {
  required Color color,
  required Color haloColor,
}) {
  _drawCasedLine(
    canvas,
    start,
    end,
    color: color,
    haloColor: haloColor,
    strokeWidth: 2.4,
    dashed: true,
  );
  final double angle = math.atan2(end.dy - start.dy, end.dx - start.dx);
  const double headLen = 9.0;
  const double spread = 0.52;
  final Offset leftWing = Offset(
    end.dx - headLen * math.cos(angle - spread),
    end.dy - headLen * math.sin(angle - spread),
  );
  final Offset rightWing = Offset(
    end.dx - headLen * math.cos(angle + spread),
    end.dy - headLen * math.sin(angle + spread),
  );
  final Path arrowHead = Path()
    ..moveTo(leftWing.dx, leftWing.dy)
    ..lineTo(end.dx, end.dy)
    ..lineTo(rightWing.dx, rightWing.dy);
  _drawCasedPath(
    canvas,
    arrowHead,
    color: color,
    haloColor: haloColor,
    strokeWidth: 2.4,
  );
}

/// Etiketlerin üst üste binmesini engelleyen 2B çarpışma önleyici yerleştirici.
class _LabelPlacer {
  final Size canvasSize;
  final double maxRight;
  final List<Rect> _occupied = [];

  _LabelPlacer(this.canvasSize, {required this.maxRight});

  void drawPill({
    required Canvas canvas,
    required Offset anchor,
    required String text,
    required Color borderColor,
    required Color bgColor,
    required Color textColor,
    required bool preferAbove,
    bool drawLeader = true,
  }) {
    final TextPainter tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: textColor,
          fontSize: 10.0,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();

    const double hPad = 6;
    const double vPad = 2.5;
    final double boxW = tp.width + hPad * 2;
    final double boxH = tp.height + vPad * 2;
    final double rightLimit = math.max(boxW + 4.0, maxRight);

    double clampX(double x) =>
        x.clamp(4.0, math.max(4.0, rightLimit - boxW - 2.0));
    double clampY(double y) =>
        y.clamp(4.0, math.max(4.0, canvasSize.height - boxH - 4.0));

    final double aboveY = anchor.dy - boxH - 12;
    final double belowY = anchor.dy + 12;
    final double farAboveY = anchor.dy - boxH * 2 - 16;
    final double farBelowY = anchor.dy + boxH + 18;

    final List<Offset> candidates = preferAbove
        ? [
            Offset(clampX(anchor.dx - boxW / 2), clampY(aboveY)),
            Offset(clampX(anchor.dx - boxW / 2), clampY(belowY)),
            Offset(clampX(anchor.dx + 10), clampY(aboveY)),
            Offset(clampX(anchor.dx - boxW - 10), clampY(aboveY)),
            Offset(clampX(anchor.dx + 10), clampY(belowY)),
            Offset(clampX(anchor.dx - boxW - 10), clampY(belowY)),
            Offset(clampX(anchor.dx - boxW / 2), clampY(farAboveY)),
            Offset(clampX(anchor.dx - boxW / 2), clampY(farBelowY)),
          ]
        : [
            Offset(clampX(anchor.dx - boxW / 2), clampY(belowY)),
            Offset(clampX(anchor.dx - boxW / 2), clampY(aboveY)),
            Offset(clampX(anchor.dx + 10), clampY(belowY)),
            Offset(clampX(anchor.dx - boxW - 10), clampY(belowY)),
            Offset(clampX(anchor.dx + 10), clampY(aboveY)),
            Offset(clampX(anchor.dx - boxW - 10), clampY(aboveY)),
            Offset(clampX(anchor.dx - boxW / 2), clampY(farBelowY)),
            Offset(clampX(anchor.dx - boxW / 2), clampY(farAboveY)),
          ];

    Rect chosen = Rect.fromLTWH(candidates[0].dx, candidates[0].dy, boxW, boxH);
    bool foundClear = false;
    for (final Offset c in candidates) {
      final Rect rect = Rect.fromLTWH(c.dx, c.dy, boxW, boxH);
      final Rect padded = rect.inflate(2.5);
      final bool collides = _occupied.any((o) => o.overlaps(padded));
      if (!collides) {
        chosen = rect;
        foundClear = true;
        break;
      }
    }
    if (!foundClear) {
      // Son çare: en az çakışan adayı seç
      double bestOverlap = double.infinity;
      for (final Offset c in candidates) {
        final Rect rect = Rect.fromLTWH(c.dx, c.dy, boxW, boxH);
        double area = 0;
        for (final Rect o in _occupied) {
          final Rect inter = rect.intersect(o);
          if (!inter.isEmpty) area += inter.width * inter.height;
        }
        if (area < bestOverlap) {
          bestOverlap = area;
          chosen = rect;
        }
      }
    }

    _occupied.add(chosen);

    if (drawLeader) {
      final Offset boxCenter = chosen.center;
      final double dist = (boxCenter - anchor).distance;
      if (dist > 14) {
        final Offset edgePt = Offset(
          anchor.dx.clamp(chosen.left + 4, chosen.right - 4),
          boxCenter.dy < anchor.dy ? chosen.bottom : chosen.top,
        );
        canvas.drawLine(
          anchor,
          edgePt,
          Paint()
            ..color = borderColor.withValues(alpha: 0.7)
            ..strokeWidth = 1.1,
        );
      }
    }

    final RRect rrect = RRect.fromRectAndRadius(
      chosen,
      const Radius.circular(6),
    );
    canvas.drawRRect(
      rrect,
      Paint()..color = bgColor.withValues(alpha: 0.96),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = borderColor.withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    tp.paint(canvas, Offset(chosen.left + hPad, chosen.top + vPad));
  }
}

(int, int)? _formationIndexSpan(DetectedFormation formation) {
  int? minIdx;
  int? maxIdx;
  void include(int idx) {
    minIdx = minIdx == null ? idx : math.min(minIdx!, idx);
    maxIdx = maxIdx == null ? idx : math.max(maxIdx!, idx);
  }

  for (final FormationPoint p in formation.pivots) {
    include(p.index);
  }
  for (final FormationLine l in formation.lines) {
    include(l.startIndex);
    include(l.endIndex);
  }
  final int? hs = formation.highlightStartIndex;
  final int? he = formation.highlightEndIndex;
  if (hs != null) include(hs);
  if (he != null) include(he);

  if (minIdx == null || maxIdx == null) return null;
  return (minIdx!, maxIdx!);
}

String _shortNodeBadge(FormationPoint p, int orderIndex) {
  final String trimmed = p.label.trim();
  if (trimmed.length <= 2) return trimmed;
  return '${orderIndex + 1}';
}

void _paintFormationOverlay({
  required Canvas canvas,
  required Size size,
  required _ChartViewport vp,
  required DetectedFormation formation,
  required Offset Function(int index, double price) toOffset,
  required Color labelBgColor,
  required Color labelTextColor,
  required _FormationPalette palette,
}) {
  final Color patternColor = palette.pattern;
  final Color arrowColor = formation.signal == FormationSignal.bullish
      ? palette.bullArrow
      : formation.signal == FormationSignal.bearish
          ? palette.bearArrow
          : palette.neckline;

  final double chartRight = size.width - vp.rightPad + 2;
  final _LabelPlacer placer = _LabelPlacer(size, maxRight: chartRight);

  // 0. Formasyonun gerçekleştiği zaman aralığını arka planda hafifçe vurgula
  final (int, int)? span = _formationIndexSpan(formation);
  if (span != null &&
      formation.id != 'trend_overview' &&
      formation.drawStyle != FormationDrawStyle.candleHighlight &&
      span.$2 > span.$1) {
    final double sx1 = (toOffset(span.$1, vp.minPrice).dx - 6)
        .clamp(vp.leftPad, chartRight);
    final double sx2 = (toOffset(span.$2, vp.minPrice).dx + 6)
        .clamp(sx1, chartRight);
    final Rect zoneRect = Rect.fromLTRB(
      sx1,
      vp.topPad - 8,
      sx2,
      size.height - vp.bottomPad + 8,
    );
    canvas.drawRect(
      zoneRect,
      Paint()
        ..color = patternColor.withValues(alpha: 0.07)
        ..style = PaintingStyle.fill,
    );
    final Paint edgePaint = Paint()
      ..color = patternColor.withValues(alpha: 0.32)
      ..strokeWidth = 1.0;
    _drawDashedLine(
      canvas,
      Offset(sx1, zoneRect.top),
      Offset(sx1, zoneRect.bottom),
      edgePaint,
      dashLength: 4,
      gapLength: 4,
    );
    _drawDashedLine(
      canvas,
      Offset(sx2, zoneRect.top),
      Offset(sx2, zoneRect.bottom),
      edgePaint,
      dashLength: 4,
      gapLength: 4,
    );
  }

  // 1. Formasyon stiline göre yüksek kontrastlı ana geometri çizimi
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
            ..color = patternColor.withValues(alpha: 0.17)
            ..style = PaintingStyle.fill,
        );
      }
    case FormationDrawStyle.diamond:
      if (formation.pivots.length >= 4) {
        final Offset p0 =
            toOffset(formation.pivots[0].index, formation.pivots[0].price);
        final Offset p1 =
            toOffset(formation.pivots[1].index, formation.pivots[1].price);
        final Offset p2 =
            toOffset(formation.pivots[2].index, formation.pivots[2].price);
        final Offset p3 =
            toOffset(formation.pivots[3].index, formation.pivots[3].price);
        final Path diamond = Path()
          ..moveTo(p0.dx, p0.dy)
          ..lineTo(p1.dx, p1.dy)
          ..lineTo(p2.dx, p2.dy)
          ..lineTo(p3.dx, p3.dy)
          ..close();
        canvas.drawPath(
          diamond,
          Paint()
            ..color = patternColor.withValues(alpha: 0.22)
            ..style = PaintingStyle.fill,
        );
        _drawCasedPath(
          canvas,
          diamond,
          color: patternColor,
          haloColor: labelBgColor,
          strokeWidth: 3.0,
        );
      }
    case FormationDrawStyle.harmonic:
      if (formation.pivots.length >= 4) {
        final List<Offset> pts = formation.pivots
            .map((p) => toOffset(p.index, p.price))
            .toList();
        final Paint wingFill1 = Paint()
          ..color = patternColor.withValues(alpha: 0.22)
          ..style = PaintingStyle.fill;
        final Paint wingFill2 = Paint()
          ..color = palette.troughSupport.withValues(alpha: 0.22)
          ..style = PaintingStyle.fill;
        if (pts.length >= 5) {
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
          canvas.drawPath(wing1, wingFill1);
          canvas.drawPath(wing2, wingFill2);
        } else {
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
          canvas.drawPath(wing1, wingFill1);
          canvas.drawPath(wing2, wingFill2);
        }
        final Path zigzag = Path()..moveTo(pts[0].dx, pts[0].dy);
        for (int i = 1; i < pts.length; i++) {
          zigzag.lineTo(pts[i].dx, pts[i].dy);
        }
        _drawCasedPath(
          canvas,
          zigzag,
          color: patternColor,
          haloColor: labelBgColor,
          strokeWidth: 3.0,
        );
      }
    case FormationDrawStyle.cupCurve:
      if (formation.pivots.length >= 3) {
        final Offset left =
            toOffset(formation.pivots[0].index, formation.pivots[0].price);
        final Offset mid =
            toOffset(formation.pivots[1].index, formation.pivots[1].price);
        final Offset right =
            toOffset(formation.pivots[2].index, formation.pivots[2].price);
        final Offset ctrl = Offset(
          2 * mid.dx - 0.5 * (left.dx + right.dx),
          2 * mid.dy - 0.5 * (left.dy + right.dy),
        );
        final Path cupFill = Path()
          ..moveTo(left.dx, left.dy)
          ..quadraticBezierTo(ctrl.dx, ctrl.dy, right.dx, right.dy)
          ..close();
        canvas.drawPath(
          cupFill,
          Paint()
            ..color = patternColor.withValues(alpha: 0.16)
            ..style = PaintingStyle.fill,
        );
        final Path cupPath = Path()
          ..moveTo(left.dx, left.dy)
          ..quadraticBezierTo(ctrl.dx, ctrl.dy, right.dx, right.dy);
        if (formation.pivots.length >= 4) {
          final Offset handle =
              toOffset(formation.pivots[3].index, formation.pivots[3].price);
          cupPath.lineTo(handle.dx, handle.dy);
        }
        _drawCasedPath(
          canvas,
          cupPath,
          color: patternColor,
          haloColor: labelBgColor,
          strokeWidth: 3.2,
        );
      }
    case FormationDrawStyle.candleHighlight:
      final int? hs = formation.highlightStartIndex;
      final int? he = formation.highlightEndIndex;
      if (hs != null && he != null && chartRight > 20.0) {
        final double x1 = toOffset(hs, vp.minPrice).dx;
        final double x2 = toOffset(he, vp.minPrice).dx;
        final double maxLeft = math.max(vp.leftPad, chartRight - 18.0);
        final double left = (math.min(x1, x2) - 10.0).clamp(vp.leftPad, maxLeft);
        final double minRight = math.min(chartRight, left + 16.0);
        final double right = (math.max(x1, x2) + 10.0).clamp(minRight, chartRight);
        final RRect band = RRect.fromRectAndRadius(
          Rect.fromLTRB(
            left,
            vp.topPad - 8,
            right,
            math.max(vp.topPad + 12, size.height - vp.bottomPad + 8),
          ),
          const Radius.circular(8),
        );
        canvas.drawRRect(
          band,
          Paint()
            ..color = patternColor.withValues(alpha: 0.22)
            ..style = PaintingStyle.fill,
        );
        canvas.drawRRect(
          band,
          Paint()
            ..color = patternColor.withValues(alpha: 0.95)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0,
        );
      }
    case FormationDrawStyle.crossCurves:
      for (final FormationCurve curve in formation.curves) {
        if (curve.values.length < 2) continue;
        final Color curveColor =
            curve.isFast ? patternColor : palette.neckline;
        final Path path = Path();
        for (int i = 0; i < curve.values.length; i++) {
          final Offset pt = toOffset(curve.startIndex + i, curve.values[i]);
          if (i == 0) {
            path.moveTo(pt.dx, pt.dy);
          } else {
            path.lineTo(pt.dx, pt.dy);
          }
        }
        _drawCasedPath(
          canvas,
          path,
          color: curveColor,
          haloColor: labelBgColor,
          strokeWidth: curve.isFast ? 2.8 : 2.5,
        );
        final Offset endPt = toOffset(
          curve.startIndex + curve.values.length - 1,
          curve.values.last,
        );
        placer.drawPill(
          canvas: canvas,
          anchor: Offset(endPt.dx - 12, endPt.dy),
          text: curve.label,
          borderColor: curveColor,
          bgColor: labelBgColor,
          textColor: curveColor,
          preferAbove: curve.isFast,
          drawLeader: false,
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
        _drawCasedPath(
          canvas,
          zigzag,
          color: patternColor,
          haloColor: labelBgColor,
          strokeWidth: 3.2,
        );
      }
  }

  // 2. Rehber çizgileri (Direk=Turkuaz, Direnç=Turuncu, Destek=Mor, Boyun/Fib=Altın)
  for (final FormationLine line in formation.lines) {
    final Color c;
    switch (line.kind) {
      case FormationLineKind.resistance:
        c = palette.peakResistance;
      case FormationLineKind.support:
        c = palette.troughSupport;
      case FormationLineKind.neckline:
        c = palette.neckline;
      case FormationLineKind.pattern:
        c = patternColor;
    }
    final Offset p1 = toOffset(line.startIndex, line.startPrice);
    final Offset p2 = toOffset(line.endIndex, line.endPrice);
    _drawCasedLine(
      canvas,
      p1,
      p2,
      color: c,
      haloColor: labelBgColor,
      strokeWidth: line.kind == FormationLineKind.pattern ? 3.4 : 2.2,
      dashed: line.dashed,
    );

    final bool centerLabel = line.kind == FormationLineKind.pattern ||
        formation.drawStyle == FormationDrawStyle.harmonic;
    final Offset tagAnchor = centerLabel
        ? Offset((p1.dx + p2.dx) / 2, (p1.dy + p2.dy) / 2)
        : Offset(math.max(p1.dx, p2.dx) - 8, p2.dy);
    final String tag = centerLabel
        ? line.label
        : '${line.label} ${formatMoney(line.endPrice, suffix: '')}';
    placer.drawPill(
      canvas: canvas,
      anchor: tagAnchor,
      text: tag,
      borderColor: c,
      bgColor: labelBgColor,
      textColor: c,
      preferAbove: line.kind != FormationLineKind.support,
      drawLeader: false,
    );
  }

  // 3. Kırılım / beklenen yön oku (Yükseliş=Teal, Düşüş=Fuşya)
  if (formation.signal != FormationSignal.neutral &&
      formation.id != 'trend_overview' &&
      formation.pivots.isNotEmpty) {
    final FormationPoint lastPivot = formation.pivots.last;
    final Offset anchor = toOffset(lastPivot.index, lastPivot.price);
    final double dyDir =
        formation.signal == FormationSignal.bullish ? -26.0 : 26.0;
    final double dxStep =
        math.min(28.0, math.max(12.0, chartRight - anchor.dx - 4));
    final Offset arrowStart = Offset(
      math.min(anchor.dx + 4, chartRight - 14),
      anchor.dy,
    );
    final Offset arrowEnd = Offset(
      (arrowStart.dx + dxStep).clamp(vp.leftPad + 8, chartRight - 2),
      (arrowStart.dy + dyDir).clamp(vp.topPad, size.height - vp.bottomPad),
    );
    if ((arrowEnd - arrowStart).distance >= 12) {
      _drawDirectionArrow(
        canvas,
        arrowStart,
        arrowEnd,
        color: arrowColor,
        haloColor: labelBgColor,
      );
    }
  }

  // 4. Numaralı / harfli pivot daireleri (Tepe=Turuncu, Dip=Mor) ve çakışmasız etiketler
  for (int i = 0; i < formation.pivots.length; i++) {
    final FormationPoint p = formation.pivots[i];
    final Offset pt = toOffset(p.index, p.price);
    final Color dotColor =
        p.isPeak ? palette.peakResistance : palette.troughSupport;
    final String badge = _shortNodeBadge(p, i);

    canvas.drawCircle(
      pt,
      11.5,
      Paint()..color = dotColor.withValues(alpha: 0.26),
    );
    canvas.drawCircle(pt, 7.8, Paint()..color = dotColor);
    canvas.drawCircle(
      pt,
      7.8,
      Paint()
        ..color = labelBgColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.7,
    );

    final TextPainter badgeTp = TextPainter(
      text: TextSpan(
        text: badge,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 8.5,
          fontWeight: FontWeight.w900,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    badgeTp.paint(
      canvas,
      Offset(pt.dx - badgeTp.width / 2, pt.dy - badgeTp.height / 2),
    );

    // Harf zaten dairenin içindeyse (X, A, B, C, D) ekstra kutuyla kalabalık yapma
    if (p.label.trim().length > 2) {
      placer.drawPill(
        canvas: canvas,
        anchor: pt,
        text: p.label,
        borderColor: dotColor,
        bgColor: labelBgColor,
        textColor: labelTextColor,
        preferAbove: p.isPeak,
      );
    }
  }
}

class _LinePainter extends CustomPainter {
  final List<double> prices;
  final double minPrice;
  final double maxPrice;
  final Color color;
  final Color gridColor;
  final Color subtleTextColor;
  final DetectedFormation? formation;
  final Color labelBgColor;
  final Color labelTextColor;
  final _FormationPalette palette;
  final bool isDark;

  _LinePainter({
    required this.prices,
    required this.minPrice,
    required this.maxPrice,
    required this.color,
    required this.gridColor,
    required this.subtleTextColor,
    required this.formation,
    required this.labelBgColor,
    required this.labelTextColor,
    required this.palette,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final _ChartViewport vp = _ChartViewport(
      size: size,
      minPrice: minPrice,
      maxPrice: maxPrice,
      hasFormation: formation != null,
    );

    Offset toOffset(int index, double price) {
      final int clamped = index.clamp(0, prices.length - 1);
      final double x = prices.length == 1
          ? vp.leftPad
          : vp.leftPad + vp.usableWidth * clamped / (prices.length - 1);
      return Offset(x, vp.yFor(price));
    }

    _drawGridAndPriceAxis(canvas, size, vp, gridColor, subtleTextColor);

    final Path line = Path()
      ..moveTo(toOffset(0, prices[0]).dx, toOffset(0, prices[0]).dy);
    for (int i = 1; i < prices.length; i++) {
      final Offset pt = toOffset(i, prices[i]);
      line.lineTo(pt.dx, pt.dy);
    }

    final double baseLineAlpha = formation != null ? 0.45 : 1.0;
    final double areaTopAlpha = formation != null ? 0.07 : 0.22;

    final Offset firstPt = toOffset(0, prices[0]);
    final Offset lastPt = toOffset(prices.length - 1, prices.last);
    final Path area = Path.from(line)
      ..lineTo(lastPt.dx, size.height)
      ..lineTo(firstPt.dx, size.height)
      ..close();
    final Paint fill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          color.withValues(alpha: areaTopAlpha),
          color.withValues(alpha: 0.0),
        ],
      ).createShader(Offset.zero & size);
    canvas.drawPath(area, fill);

    final Paint stroke = Paint()
      ..color = color.withValues(alpha: baseLineAlpha)
      ..strokeWidth = formation != null ? 1.8 : 2.3
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(line, stroke);

    canvas.drawCircle(
      lastPt,
      3.8,
      Paint()..color = color.withValues(alpha: formation != null ? 0.65 : 1.0),
    );

    if (formation != null) {
      _paintFormationOverlay(
        canvas: canvas,
        size: size,
        vp: vp,
        formation: formation!,
        toOffset: toOffset,
        labelBgColor: labelBgColor,
        labelTextColor: labelTextColor,
        palette: palette,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LinePainter old) =>
      old.prices != prices ||
      old.color != color ||
      old.gridColor != gridColor ||
      old.formation != formation ||
      old.labelBgColor != labelBgColor ||
      old.isDark != isDark;
}

class _CandlePainter extends CustomPainter {
  final List<Quote> points;
  final double minPrice;
  final double maxPrice;
  final Color gridColor;
  final Color subtleTextColor;
  final DetectedFormation? formation;
  final Color labelBgColor;
  final Color labelTextColor;
  final _FormationPalette palette;
  final bool isDark;

  _CandlePainter({
    required this.points,
    required this.minPrice,
    required this.maxPrice,
    required this.gridColor,
    required this.subtleTextColor,
    required this.formation,
    required this.labelBgColor,
    required this.labelTextColor,
    required this.palette,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final _ChartViewport vp = _ChartViewport(
      size: size,
      minPrice: minPrice,
      maxPrice: maxPrice,
      hasFormation: formation != null,
    );

    final int count = points.length;
    final double step = vp.usableWidth / math.max(count, 1);

    Offset toOffset(int index, double price) {
      final int clamped = index.clamp(0, math.max(0, count - 1));
      return Offset(vp.leftPad + step * clamped + step / 2, vp.yFor(price));
    }

    _drawGridAndPriceAxis(canvas, size, vp, gridColor, subtleTextColor);

    final (int, int)? span =
        formation != null ? _formationIndexSpan(formation!) : null;
    final double candleWidth = math.max(3.0, math.min(11.0, step * 0.62));

    for (int i = 0; i < count; i++) {
      final Quote q = points[i];
      final double open = q.open;
      final double close = q.close;
      final double high = math.max(q.high, math.max(open, close));
      final double low = math.min(q.low, math.min(open, close));
      final bool bullish = close >= open;
      final bool inZone =
          span == null || (i >= span.$1 && i <= span.$2);
      final double alpha = formation == null
          ? 1.0
          : inZone
              ? 0.85
              : 0.32;
      final Color c =
          (bullish ? AppColors.accent : AppColors.negative).withValues(alpha: alpha);

      final double cx = vp.leftPad + step * i + step / 2;
      final double yHigh = vp.yFor(high);
      final double yLow = vp.yFor(low);
      final double yOpen = vp.yFor(open);
      final double yClose = vp.yFor(close);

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
        vp: vp,
        formation: formation!,
        toOffset: toOffset,
        labelBgColor: labelBgColor,
        labelTextColor: labelTextColor,
        palette: palette,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CandlePainter old) =>
      old.points != points ||
      old.gridColor != gridColor ||
      old.formation != formation ||
      old.labelBgColor != labelBgColor ||
      old.isDark != isDark;
}
