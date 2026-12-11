import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';

class _Slice {
  final String label;
  final double value;
  final Color color;

  const _Slice({
    required this.label,
    required this.value,
    required this.color,
  });
}

/// Cüzdan portföy dağılımı (nakit + hisseler) için halka (donut) grafiği.
class PortfolioAllocationCard extends StatelessWidget {
  final Valuation valuation;

  const PortfolioAllocationCard({super.key, required this.valuation});

  static const List<Color> _palette = [
    Color(0xFF10B981), // Emerald
    Color(0xFF3B82F6), // Blue
    Color(0xFFF59E0B), // Amber
    Color(0xFF8B5CF6), // Violet
    Color(0xFFEC4899), // Pink
    Color(0xFF06B6D4), // Cyan
    Color(0xFF94A3B8), // Slate (Other)
  ];

  List<_Slice> _buildSlices() {
    final List<_Slice> raw = [];
    if (valuation.cashBalance > 0) {
      raw.add(
        _Slice(
          label: 'Nakit (TRY)',
          value: valuation.cashBalance,
          color: _palette[0],
        ),
      );
    }
    final List<ValuedPosition> sorted = List<ValuedPosition>.from(
      valuation.positions,
    )..sort((a, b) {
        final double va = a.marketValue ?? a.costBasis ?? 0;
        final double vb = b.marketValue ?? b.costBasis ?? 0;
        return vb.compareTo(va);
      });

    double otherTotal = 0;
    for (int i = 0; i < sorted.length; i++) {
      final ValuedPosition p = sorted[i];
      final double v = p.marketValue ?? p.costBasis ?? 0;
      if (v <= 0) continue;
      if (raw.length < 5) {
        raw.add(
          _Slice(
            label: p.symbol,
            value: v,
            color: _palette[raw.length % _palette.length],
          ),
        );
      } else {
        otherTotal += v;
      }
    }
    if (otherTotal > 0) {
      raw.add(
        _Slice(
          label: 'Diğer Hisseler',
          value: otherTotal,
          color: _palette.last,
        ),
      );
    }
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final List<_Slice> slices = _buildSlices();
    final double total = slices.fold<double>(0, (sum, s) => sum + s.value);
    if (total <= 0) return const SizedBox.shrink();

    final double invested = valuation.positionsCost;
    final double currentPositions =
        (valuation.portfolioValue ?? (valuation.cashBalance + invested)) -
        valuation.cashBalance;
    final double stockWeight = (currentPositions / total * 100).clamp(0, 100);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.pie_chart_rounded,
                color: AppColors.accent,
                size: 19,
              ),
              const SizedBox(width: 8),
              Text(
                'Portföy Dağılımı & Performans',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              SizedBox(
                width: 112,
                height: 112,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    CustomPaint(
                      size: const Size(112, 112),
                      painter: _DonutPainter(slices: slices, total: total),
                    ),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '%${stockWeight.toStringAsFixed(0)}',
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'Hisse',
                          style: TextStyle(
                            color: AppColors.muted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  children: slices.map((s) {
                    final double pct = s.value / total * 100;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 7),
                      child: Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: s.color,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              s.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Text(
                            '%${pct.toStringAsFixed(1)}',
                            style: TextStyle(
                              color: AppColors.muted,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Divider(color: AppColors.border, height: 1),
          const SizedBox(height: 12),
          Row(
            children: [
              _metric('Hisse Maliyeti', formatMoney(invested)),
              const SizedBox(width: 10),
              _metric('Güncel Hisse', formatMoney(currentPositions)),
              const SizedBox(width: 10),
              _metric(
                'Gerçekleşen K/Z',
                formatMoney(valuation.realizedPnl),
                color: valuation.realizedPnl >= 0
                    ? AppColors.accent
                    : AppColors.negative,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metric(String label, String value, {Color? color}) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(color: AppColors.subtle, fontSize: 10.5),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color ?? AppColors.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

class _DonutPainter extends CustomPainter {
  final List<_Slice> slices;
  final double total;

  const _DonutPainter({required this.slices, required this.total});

  @override
  void paint(Canvas canvas, Size size) {
    final double strokeWidth = 15;
    final Rect rect = Rect.fromLTWH(
      strokeWidth / 2,
      strokeWidth / 2,
      size.width - strokeWidth,
      size.height - strokeWidth,
    );
    double startAngle = -math.pi / 2;
    for (final _Slice slice in slices) {
      final double sweep = (slice.value / total) * 2 * math.pi;
      final Paint paint = Paint()
        ..color = slice.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.butt;
      canvas.drawArc(rect, startAngle, sweep - 0.03, false, paint);
      startAngle += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter oldDelegate) =>
      oldDelegate.total != total || oldDelegate.slices.length != slices.length;
}
