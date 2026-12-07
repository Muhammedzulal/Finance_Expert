import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';

/// Fiyat geçmişini Çizgi veya Mum (OHLC) grafik olarak çizer.
class PriceChart extends StatelessWidget {
  final List<Quote> points;
  final double height;
  final bool candlestick;

  const PriceChart({
    super.key,
    required this.points,
    this.height = 190,
    this.candlestick = false,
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
    final List<double> lows = points.map((p) => math.min(p.low, p.price)).toList();
    final List<double> highs = points.map((p) => math.max(p.high, p.price)).toList();
    final double minPrice = lows.reduce(math.min);
    final double maxPrice = highs.reduce(math.max);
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
                  )
                : _LinePainter(
                    prices: points.map((p) => p.price).toList(),
                    minPrice: minPrice,
                    maxPrice: maxPrice,
                    color: lineColor,
                    gridColor: AppColors.border,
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

class _LinePainter extends CustomPainter {
  final List<double> prices;
  final double minPrice;
  final double maxPrice;
  final Color color;
  final Color gridColor;

  _LinePainter({
    required this.prices,
    required this.minPrice,
    required this.maxPrice,
    required this.color,
    required this.gridColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double range = (maxPrice - minPrice).abs() < 1e-9
        ? 1
        : maxPrice - minPrice;
    const double padding = 6;
    final double usableHeight = size.height - padding * 2;

    Offset pointAt(int i) {
      final double x = prices.length == 1
          ? 0
          : size.width * i / (prices.length - 1);
      final double y =
          padding + usableHeight * (1 - (prices[i] - minPrice) / range);
      return Offset(x, y);
    }

    final Paint grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (int i = 0; i < 4; i++) {
      final double y = padding + usableHeight * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final Path line = Path()..moveTo(pointAt(0).dx, pointAt(0).dy);
    for (int i = 1; i < prices.length; i++) {
      line.lineTo(pointAt(i).dx, pointAt(i).dy);
    }

    final Path area = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    final Paint fill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [color.withValues(alpha: 0.28), color.withValues(alpha: 0.0)],
      ).createShader(Offset.zero & size);
    canvas.drawPath(area, fill);

    final Paint stroke = Paint()
      ..color = color
      ..strokeWidth = 2.4
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(line, stroke);

    final Offset last = pointAt(prices.length - 1);
    canvas.drawCircle(last, 4.5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _LinePainter old) =>
      old.prices != prices || old.color != color || old.gridColor != gridColor;
}

class _CandlePainter extends CustomPainter {
  final List<Quote> points;
  final double minPrice;
  final double maxPrice;
  final Color gridColor;

  _CandlePainter({
    required this.points,
    required this.minPrice,
    required this.maxPrice,
    required this.gridColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double range = (maxPrice - minPrice).abs() < 1e-9
        ? 1
        : maxPrice - minPrice;
    const double padding = 8;
    final double usableHeight = size.height - padding * 2;

    double yFor(double price) =>
        padding + usableHeight * (1 - (price - minPrice) / range);

    final Paint grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (int i = 0; i < 4; i++) {
      final double y = padding + usableHeight * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final int count = points.length;
    final double step = size.width / math.max(count, 1);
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
  }

  @override
  bool shouldRepaint(covariant _CandlePainter old) =>
      old.points != points || old.gridColor != gridColor;
}
