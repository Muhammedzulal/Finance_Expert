import 'dart:math' as math;

import '../models/models.dart';
import '../utils/format.dart';

enum FormationSignal { bullish, bearish, neutral }

enum FormationLineKind { pattern, resistance, support, neckline }

class FormationPoint {
  final int index;
  final double price;
  final String label;
  final bool isPeak;

  const FormationPoint({
    required this.index,
    required this.price,
    required this.label,
    required this.isPeak,
  });
}

class FormationLine {
  final int startIndex;
  final double startPrice;
  final int endIndex;
  final double endPrice;
  final String label;
  final FormationLineKind kind;
  final bool dashed;

  const FormationLine({
    required this.startIndex,
    required this.startPrice,
    required this.endIndex,
    required this.endPrice,
    required this.label,
    required this.kind,
    this.dashed = false,
  });
}

class DetectedFormation {
  final String id;
  final String name;
  final String shortName;
  final FormationSignal signal;
  final int confidence;
  final String explanation;
  final List<FormationPoint> pivots;
  final List<FormationLine> lines;
  final double? keyLevel;
  final String? keyLevelLabel;

  const DetectedFormation({
    required this.id,
    required this.name,
    required this.shortName,
    required this.signal,
    required this.confidence,
    required this.explanation,
    required this.pivots,
    required this.lines,
    this.keyLevel,
    this.keyLevelLabel,
  });

  String get signalLabel {
    switch (signal) {
      case FormationSignal.bullish:
        return 'Yükseliş Formasyonu';
      case FormationSignal.bearish:
        return 'Düşüş Formasyonu';
      case FormationSignal.neutral:
        return 'Yatay / Sıkışma';
    }
  }
}

class ChartAnalysisResult {
  final List<DetectedFormation> formations;
  final double? rsi14;
  final double? sma20;
  final double support;
  final double resistance;
  final String indicatorSummary;

  const ChartAnalysisResult({
    required this.formations,
    required this.rsi14,
    required this.sma20,
    required this.support,
    required this.resistance,
    required this.indicatorSummary,
  });

  DetectedFormation? get primary =>
      formations.isEmpty ? null : formations.first;
}

class _Pivot {
  final int index;
  final double price;
  final bool isHigh;

  const _Pivot(this.index, this.price, this.isHigh);
}

/// Fiyat/mum serisi üzerinde klasik teknik grafik formasyonlarını
/// (Üçlü Tepe/Dip, Omuz Baş Omuz, Ters OBO, İkili Tepe/Dip, Üçgenler ve Kanallar)
/// ve temel göstergeleri (RSI 14, SMA 20, Destek/Direnç) tespit eder.
class ChartPatternAnalyzer {
  ChartPatternAnalyzer._();

  static ChartAnalysisResult analyze(List<Quote> points) {
    if (points.length < 5) {
      final double fallback = points.isEmpty ? 0 : points.last.price;
      return ChartAnalysisResult(
        formations: const [],
        rsi14: null,
        sma20: null,
        support: fallback,
        resistance: fallback,
        indicatorSummary:
            'Formasyon ve teknik analiz için daha fazla fiyat verisi gerekiyor.',
      );
    }

    final List<double> closes = points.map((p) => p.close).toList();
    final List<double> highs =
        points.map((p) => math.max(p.high, p.close)).toList();
    final List<double> lows =
        points.map((p) => math.min(p.low, p.close)).toList();

    final double minPrice = lows.reduce(math.min);
    final double maxPrice = highs.reduce(math.max);
    final double totalRange = math.max(maxPrice - minPrice, 1e-6);

    final double? rsi14 = _computeRsi(closes, 14);
    final double? sma20 = _computeSma(closes, math.min(20, closes.length));

    final List<_Pivot> pivots = _extractAlternatingPivots(highs, lows, totalRange);
    final List<_Pivot> peaks = pivots.where((p) => p.isHigh).toList();
    final List<_Pivot> troughs = pivots.where((p) => !p.isHigh).toList();

    final List<DetectedFormation> found = [];

    final DetectedFormation? tripleTop = _detectTripleTop(peaks, troughs, points.length);
    if (tripleTop != null) found.add(tripleTop);

    final DetectedFormation? tripleBottom = _detectTripleBottom(peaks, troughs, points.length);
    if (tripleBottom != null) found.add(tripleBottom);

    final DetectedFormation? headShoulders = _detectHeadAndShoulders(peaks, troughs, points.length);
    if (headShoulders != null) found.add(headShoulders);

    final DetectedFormation? invHeadShoulders = _detectInverseHeadAndShoulders(peaks, troughs, points.length);
    if (invHeadShoulders != null) found.add(invHeadShoulders);

    final DetectedFormation? doubleTop = _detectDoubleTop(peaks, troughs, points.length);
    if (doubleTop != null && tripleTop == null) found.add(doubleTop);

    final DetectedFormation? doubleBottom = _detectDoubleBottom(peaks, troughs, points.length);
    if (doubleBottom != null && tripleBottom == null) found.add(doubleBottom);

    final DetectedFormation? triangleOrChannel =
        _detectTriangleOrChannel(peaks, troughs, highs, lows, points.length);
    if (triangleOrChannel != null) found.add(triangleOrChannel);

    // Eğer belirgin klasik formasyon çıkmadıysa yine de son destek-direnç / trend yapısını çiz.
    if (found.isEmpty) {
      found.add(_buildFallbackTrend(points, highs, lows, peaks, troughs));
    }

    found.sort((a, b) => b.confidence.compareTo(a.confidence));

    final double support = troughs.isNotEmpty
        ? troughs.sublist(math.max(0, troughs.length - 3))
            .map((e) => e.price)
            .reduce(math.min)
        : minPrice;
    final double resistance = peaks.isNotEmpty
        ? peaks.sublist(math.max(0, peaks.length - 3))
            .map((e) => e.price)
            .reduce(math.max)
        : maxPrice;

    final String indicatorSummary = _buildIndicatorSummary(
      lastPrice: closes.last,
      sma20: sma20,
      rsi14: rsi14,
      support: support,
      resistance: resistance,
    );

    return ChartAnalysisResult(
      formations: found,
      rsi14: rsi14,
      sma20: sma20,
      support: support,
      resistance: resistance,
      indicatorSummary: indicatorSummary,
    );
  }

  /// Uyarlanabilir ZigZag benzeri tepe/çukur (swing high/low) tespiti.
  static List<_Pivot> _extractAlternatingPivots(
    List<double> highs,
    List<double> lows,
    double totalRange,
  ) {
    final int n = highs.length;
    final int win = math.max(1, math.min(3, n ~/ 14));
    final List<_Pivot> raw = [];

    for (int i = win; i < n - win; i++) {
      bool isLocalHigh = true;
      bool isLocalLow = true;
      for (int k = i - win; k <= i + win; k++) {
        if (k == i) continue;
        if (highs[k] > highs[i]) isLocalHigh = false;
        if (lows[k] < lows[i]) isLocalLow = false;
      }
      if (isLocalHigh) raw.add(_Pivot(i, highs[i], true));
      if (isLocalLow) raw.add(_Pivot(i, lows[i], false));
    }

    if (raw.length < 3) {
      // Çok kısa veya yumuşak grafiklerde en azından uç noktaları yakala.
      final int step = math.max(1, n ~/ 6);
      for (int i = 1; i < n - 1; i += step) {
        final int end = math.min(n - 1, i + step);
        int hiIdx = i;
        int loIdx = i;
        for (int j = i; j <= end; j++) {
          if (highs[j] > highs[hiIdx]) hiIdx = j;
          if (lows[j] < lows[loIdx]) loIdx = j;
        }
        if (hiIdx < loIdx) {
          raw.add(_Pivot(hiIdx, highs[hiIdx], true));
          raw.add(_Pivot(loIdx, lows[loIdx], false));
        } else {
          raw.add(_Pivot(loIdx, lows[loIdx], false));
          raw.add(_Pivot(hiIdx, highs[hiIdx], true));
        }
      }
    }

    raw.sort((a, b) => a.index.compareTo(b.index));

    // Aynı türdeki ardışık pivotları en uç değerde birleştir (alternating tepe-çukur).
    final List<_Pivot> alt = [];
    for (final _Pivot p in raw) {
      if (alt.isEmpty) {
        alt.add(p);
        continue;
      }
      final _Pivot last = alt.last;
      if (last.isHigh == p.isHigh) {
        if ((p.isHigh && p.price >= last.price) ||
            (!p.isHigh && p.price <= last.price)) {
          alt[alt.length - 1] = p;
        }
      } else {
        // Küçük gürültü dalgalanmalarını ele.
        final double minMove = totalRange * 0.08;
        if ((p.price - last.price).abs() >= minMove || alt.length < 2) {
          alt.add(p);
        }
      }
    }
    return alt;
  }

  static bool _nearPrice(double a, double b, {double tol = 0.032}) {
    final double avg = (a + b) / 2;
    if (avg <= 0) return false;
    return (a - b).abs() / avg <= tol;
  }

  static _Pivot? _between(List<_Pivot> list, int startIdx, int endIdx, {required bool wantMin}) {
    _Pivot? best;
    for (final _Pivot p in list) {
      if (p.index > startIdx && p.index < endIdx) {
        if (best == null ||
            (wantMin ? p.price < best.price : p.price > best.price)) {
          best = p;
        }
      }
    }
    return best;
  }

  /// 1. Üçlü Tepe (Tepe - Çukur - Tepe - Çukur - Tepe)
  static DetectedFormation? _detectTripleTop(
    List<_Pivot> peaks,
    List<_Pivot> troughs,
    int totalLen,
  ) {
    if (peaks.length < 3 || troughs.length < 2) return null;
    for (int i = peaks.length - 1; i >= 2; i--) {
      final _Pivot p3 = peaks[i];
      final _Pivot p2 = peaks[i - 1];
      final _Pivot p1 = peaks[i - 2];
      if (!_nearPrice(p1.price, p2.price) ||
          !_nearPrice(p2.price, p3.price) ||
          !_nearPrice(p1.price, p3.price)) {
        continue;
      }
      final _Pivot? t1 = _between(troughs, p1.index, p2.index, wantMin: true);
      final _Pivot? t2 = _between(troughs, p2.index, p3.index, wantMin: true);
      if (t1 == null || t2 == null) continue;
      final double avgTop = (p1.price + p2.price + p3.price) / 3;
      final double neck = math.min(t1.price, t2.price);
      if ((avgTop - neck) / avgTop < 0.015) continue;

      return DetectedFormation(
        id: 'triple_top',
        name: 'Üçlü Tepe Formasyonu',
        shortName: 'Üçlü Tepe',
        signal: FormationSignal.bearish,
        confidence: 86,
        keyLevel: neck,
        keyLevelLabel: 'Boyun Çizgisi',
        explanation:
            'Grafikte birbirine yakın üç tepe (${formatMoney(p1.price)}, ${formatMoney(p2.price)}, ${formatMoney(p3.price)}) '
            've aralarında iki çukur tespit edildi. Direnç bölgesi (${formatMoney(avgTop)}) üç kez aşılamamış görünüyor; '
            'boyun çizgisi (${formatMoney(neck)}) aşağı kırıldığında düşüş eğilimi güçlenebilir.',
        pivots: [
          FormationPoint(index: p1.index, price: p1.price, label: 'Tepe 1', isPeak: true),
          FormationPoint(index: t1.index, price: t1.price, label: 'Çukur 1', isPeak: false),
          FormationPoint(index: p2.index, price: p2.price, label: 'Tepe 2', isPeak: true),
          FormationPoint(index: t2.index, price: t2.price, label: 'Çukur 2', isPeak: false),
          FormationPoint(index: p3.index, price: p3.price, label: 'Tepe 3', isPeak: true),
        ],
        lines: [
          FormationLine(
            startIndex: p1.index,
            startPrice: avgTop,
            endIndex: math.min(totalLen - 1, p3.index + 2),
            endPrice: avgTop,
            label: 'Direnç',
            kind: FormationLineKind.resistance,
            dashed: true,
          ),
          FormationLine(
            startIndex: p1.index,
            startPrice: neck,
            endIndex: totalLen - 1,
            endPrice: neck,
            label: 'Boyun',
            kind: FormationLineKind.neckline,
            dashed: true,
          ),
        ],
      );
    }
    return null;
  }

  /// 2. Üçlü Dip (Çukur - Tepe - Çukur - Tepe - Çukur)
  static DetectedFormation? _detectTripleBottom(
    List<_Pivot> peaks,
    List<_Pivot> troughs,
    int totalLen,
  ) {
    if (troughs.length < 3 || peaks.length < 2) return null;
    for (int i = troughs.length - 1; i >= 2; i--) {
      final _Pivot b3 = troughs[i];
      final _Pivot b2 = troughs[i - 1];
      final _Pivot b1 = troughs[i - 2];
      if (!_nearPrice(b1.price, b2.price) ||
          !_nearPrice(b2.price, b3.price) ||
          !_nearPrice(b1.price, b3.price)) {
        continue;
      }
      final _Pivot? p1 = _between(peaks, b1.index, b2.index, wantMin: false);
      final _Pivot? p2 = _between(peaks, b2.index, b3.index, wantMin: false);
      if (p1 == null || p2 == null) continue;
      final double avgBot = (b1.price + b2.price + b3.price) / 3;
      final double neck = math.max(p1.price, p2.price);
      if ((neck - avgBot) / neck < 0.015) continue;

      return DetectedFormation(
        id: 'triple_bottom',
        name: 'Üçlü Dip Formasyonu',
        shortName: 'Üçlü Dip',
        signal: FormationSignal.bullish,
        confidence: 86,
        keyLevel: neck,
        keyLevelLabel: 'Boyun Çizgisi',
        explanation:
            'Grafikte benzer destek bölgesinde üç dip (${formatMoney(b1.price)}, ${formatMoney(b2.price)}, ${formatMoney(b3.price)}) '
            'oluştu. Destek seviyesi (${formatMoney(avgBot)}) üç kez korunmuş görünüyor; '
            'boyun çizgisi (${formatMoney(neck)}) üzerinde kalıcılık yükseliş ivmesini destekleyebilir.',
        pivots: [
          FormationPoint(index: b1.index, price: b1.price, label: 'Dip 1', isPeak: false),
          FormationPoint(index: p1.index, price: p1.price, label: 'Tepe 1', isPeak: true),
          FormationPoint(index: b2.index, price: b2.price, label: 'Dip 2', isPeak: false),
          FormationPoint(index: p2.index, price: p2.price, label: 'Tepe 2', isPeak: true),
          FormationPoint(index: b3.index, price: b3.price, label: 'Dip 3', isPeak: false),
        ],
        lines: [
          FormationLine(
            startIndex: b1.index,
            startPrice: avgBot,
            endIndex: math.min(totalLen - 1, b3.index + 2),
            endPrice: avgBot,
            label: 'Destek',
            kind: FormationLineKind.support,
            dashed: true,
          ),
          FormationLine(
            startIndex: b1.index,
            startPrice: neck,
            endIndex: totalLen - 1,
            endPrice: neck,
            label: 'Boyun',
            kind: FormationLineKind.neckline,
            dashed: true,
          ),
        ],
      );
    }
    return null;
  }

  /// 3. Omuz Baş Omuz (OBO)
  static DetectedFormation? _detectHeadAndShoulders(
    List<_Pivot> peaks,
    List<_Pivot> troughs,
    int totalLen,
  ) {
    if (peaks.length < 3 || troughs.length < 2) return null;
    for (int i = peaks.length - 1; i >= 2; i--) {
      final _Pivot rs = peaks[i];
      final _Pivot head = peaks[i - 1];
      final _Pivot ls = peaks[i - 2];
      if (head.price <= ls.price * 1.015 || head.price <= rs.price * 1.015) {
        continue;
      }
      if (!_nearPrice(ls.price, rs.price, tol: 0.055)) continue;
      final _Pivot? t1 = _between(troughs, ls.index, head.index, wantMin: true);
      final _Pivot? t2 = _between(troughs, head.index, rs.index, wantMin: true);
      if (t1 == null || t2 == null) continue;
      final double neckAvg = (t1.price + t2.price) / 2;

      return DetectedFormation(
        id: 'head_and_shoulders',
        name: 'Omuz Baş Omuz (OBO)',
        shortName: 'OBO',
        signal: FormationSignal.bearish,
        confidence: 88,
        keyLevel: neckAvg,
        keyLevelLabel: 'Boyun Çizgisi',
        explanation:
            'Sol omuz (${formatMoney(ls.price)}), daha yüksek baş (${formatMoney(head.price)}) ve sağ omuz (${formatMoney(rs.price)}) '
            'yapısı gözlemlendi. İki çukuru birleştiren boyun çizgisi yaklaşık ${formatMoney(neckAvg)} seviyesinde; '
            'bu seviyenin altında satış baskısı artabilir.',
        pivots: [
          FormationPoint(index: ls.index, price: ls.price, label: 'Sol Omuz', isPeak: true),
          FormationPoint(index: t1.index, price: t1.price, label: 'Çukur 1', isPeak: false),
          FormationPoint(index: head.index, price: head.price, label: 'Baş', isPeak: true),
          FormationPoint(index: t2.index, price: t2.price, label: 'Çukur 2', isPeak: false),
          FormationPoint(index: rs.index, price: rs.price, label: 'Sağ Omuz', isPeak: true),
        ],
        lines: [
          FormationLine(
            startIndex: t1.index,
            startPrice: t1.price,
            endIndex: math.min(totalLen - 1, rs.index + 2),
            endPrice: t2.price,
            label: 'Boyun',
            kind: FormationLineKind.neckline,
            dashed: true,
          ),
        ],
      );
    }
    return null;
  }

  /// 4. Ters Omuz Baş Omuz (TOBO)
  static DetectedFormation? _detectInverseHeadAndShoulders(
    List<_Pivot> peaks,
    List<_Pivot> troughs,
    int totalLen,
  ) {
    if (troughs.length < 3 || peaks.length < 2) return null;
    for (int i = troughs.length - 1; i >= 2; i--) {
      final _Pivot rs = troughs[i];
      final _Pivot head = troughs[i - 1];
      final _Pivot ls = troughs[i - 2];
      if (head.price >= ls.price * 0.985 || head.price >= rs.price * 0.985) {
        continue;
      }
      if (!_nearPrice(ls.price, rs.price, tol: 0.055)) continue;
      final _Pivot? p1 = _between(peaks, ls.index, head.index, wantMin: false);
      final _Pivot? p2 = _between(peaks, head.index, rs.index, wantMin: false);
      if (p1 == null || p2 == null) continue;
      final double neckAvg = (p1.price + p2.price) / 2;

      return DetectedFormation(
        id: 'inverse_head_and_shoulders',
        name: 'Ters Omuz Baş Omuz (TOBO)',
        shortName: 'Ters OBO',
        signal: FormationSignal.bullish,
        confidence: 88,
        keyLevel: neckAvg,
        keyLevelLabel: 'Boyun Çizgisi',
        explanation:
            'Sol omuz (${formatMoney(ls.price)}), daha derin baş (${formatMoney(head.price)}) ve sağ omuz (${formatMoney(rs.price)}) '
            'yapısıyla yükseliş dönüş formasyonu (TOBO) görülüyor. Boyun çizgisi (~${formatMoney(neckAvg)}) '
            'yukarı aşıldığında alım momentumu güçlenebilir.',
        pivots: [
          FormationPoint(index: ls.index, price: ls.price, label: 'Sol Omuz', isPeak: false),
          FormationPoint(index: p1.index, price: p1.price, label: 'Tepe 1', isPeak: true),
          FormationPoint(index: head.index, price: head.price, label: 'Baş', isPeak: false),
          FormationPoint(index: p2.index, price: p2.price, label: 'Tepe 2', isPeak: true),
          FormationPoint(index: rs.index, price: rs.price, label: 'Sağ Omuz', isPeak: false),
        ],
        lines: [
          FormationLine(
            startIndex: p1.index,
            startPrice: p1.price,
            endIndex: math.min(totalLen - 1, rs.index + 2),
            endPrice: p2.price,
            label: 'Boyun',
            kind: FormationLineKind.neckline,
            dashed: true,
          ),
        ],
      );
    }
    return null;
  }

  /// 5. İkili Tepe ("M" Formasyonu)
  static DetectedFormation? _detectDoubleTop(
    List<_Pivot> peaks,
    List<_Pivot> troughs,
    int totalLen,
  ) {
    if (peaks.length < 2 || troughs.isEmpty) return null;
    for (int i = peaks.length - 1; i >= 1; i--) {
      final _Pivot p2 = peaks[i];
      final _Pivot p1 = peaks[i - 1];
      if (!_nearPrice(p1.price, p2.price, tol: 0.032)) continue;
      final _Pivot? valley = _between(troughs, p1.index, p2.index, wantMin: true);
      if (valley == null) continue;
      final double avgTop = (p1.price + p2.price) / 2;
      if ((avgTop - valley.price) / avgTop < 0.018) continue;

      return DetectedFormation(
        id: 'double_top',
        name: 'İkili Tepe (M Formasyonu)',
        shortName: 'İkili Tepe',
        signal: FormationSignal.bearish,
        confidence: 81,
        keyLevel: valley.price,
        keyLevelLabel: 'Boyun (Çukur)',
        explanation:
            'İki benzer tepe (${formatMoney(p1.price)} ve ${formatMoney(p2.price)}) ile aralarında '
            '${formatMoney(valley.price)} seviyesinde bir çukur oluştu. Direnç iki kez test edilip aşılamadığı için '
            'çukur seviyesinin altı takip edilir.',
        pivots: [
          FormationPoint(index: p1.index, price: p1.price, label: 'Tepe 1', isPeak: true),
          FormationPoint(index: valley.index, price: valley.price, label: 'Çukur', isPeak: false),
          FormationPoint(index: p2.index, price: p2.price, label: 'Tepe 2', isPeak: true),
        ],
        lines: [
          FormationLine(
            startIndex: p1.index,
            startPrice: avgTop,
            endIndex: math.min(totalLen - 1, p2.index + 2),
            endPrice: avgTop,
            label: 'Direnç',
            kind: FormationLineKind.resistance,
            dashed: true,
          ),
          FormationLine(
            startIndex: p1.index,
            startPrice: valley.price,
            endIndex: totalLen - 1,
            endPrice: valley.price,
            label: 'Boyun',
            kind: FormationLineKind.neckline,
            dashed: true,
          ),
        ],
      );
    }
    return null;
  }

  /// 6. İkili Dip ("W" Formasyonu)
  static DetectedFormation? _detectDoubleBottom(
    List<_Pivot> peaks,
    List<_Pivot> troughs,
    int totalLen,
  ) {
    if (troughs.length < 2 || peaks.isEmpty) return null;
    for (int i = troughs.length - 1; i >= 1; i--) {
      final _Pivot b2 = troughs[i];
      final _Pivot b1 = troughs[i - 1];
      if (!_nearPrice(b1.price, b2.price, tol: 0.032)) continue;
      final _Pivot? midPeak = _between(peaks, b1.index, b2.index, wantMin: false);
      if (midPeak == null) continue;
      final double avgBot = (b1.price + b2.price) / 2;
      if ((midPeak.price - avgBot) / midPeak.price < 0.018) continue;

      return DetectedFormation(
        id: 'double_bottom',
        name: 'İkili Dip (W Formasyonu)',
        shortName: 'İkili Dip',
        signal: FormationSignal.bullish,
        confidence: 81,
        keyLevel: midPeak.price,
        keyLevelLabel: 'Boyun (Tepe)',
        explanation:
            'Destek bölgesinde iki dip (${formatMoney(b1.price)} ve ${formatMoney(b2.price)}) ve aralarında '
            '${formatMoney(midPeak.price)} tepesi oluştu. W yapısında boyun seviyesinin aşılması toparlanma işareti olarak izlenir.',
        pivots: [
          FormationPoint(index: b1.index, price: b1.price, label: 'Dip 1', isPeak: false),
          FormationPoint(index: midPeak.index, price: midPeak.price, label: 'Tepe', isPeak: true),
          FormationPoint(index: b2.index, price: b2.price, label: 'Dip 2', isPeak: false),
        ],
        lines: [
          FormationLine(
            startIndex: b1.index,
            startPrice: avgBot,
            endIndex: math.min(totalLen - 1, b2.index + 2),
            endPrice: avgBot,
            label: 'Destek',
            kind: FormationLineKind.support,
            dashed: true,
          ),
          FormationLine(
            startIndex: b1.index,
            startPrice: midPeak.price,
            endIndex: totalLen - 1,
            endPrice: midPeak.price,
            label: 'Boyun',
            kind: FormationLineKind.neckline,
            dashed: true,
          ),
        ],
      );
    }
    return null;
  }

  /// 7-12. Üçgenler (Yükselen / Alçalan / Simetrik) ve Kanallar (Yükselen / Alçalan / Yatay)
  static DetectedFormation? _detectTriangleOrChannel(
    List<_Pivot> peaks,
    List<_Pivot> troughs,
    List<double> highs,
    List<double> lows,
    int totalLen,
  ) {
    if (peaks.length < 2 || troughs.length < 2) return null;
    final _Pivot p1 = peaks[peaks.length - 2];
    final _Pivot p2 = peaks[peaks.length - 1];
    final _Pivot t1 = troughs[troughs.length - 2];
    final _Pivot t2 = troughs[troughs.length - 1];

    final double avgHigh = (p1.price + p2.price) / 2;
    final double avgLow = (t1.price + t2.price) / 2;
    if (avgHigh <= 0 || avgLow <= 0) return null;

    final double highSlopePct = (p2.price - p1.price) / avgHigh;
    final double lowSlopePct = (t2.price - t1.price) / avgLow;

    const double flatTol = 0.016;
    final bool highFlat = highSlopePct.abs() <= flatTol;
    final bool lowFlat = lowSlopePct.abs() <= flatTol;
    final bool highRising = highSlopePct > flatTol;
    final bool highFalling = highSlopePct < -flatTol;
    final bool lowRising = lowSlopePct > flatTol;
    final bool lowFalling = lowSlopePct < -flatTol;

    final List<FormationLine> lines = [
      FormationLine(
        startIndex: p1.index,
        startPrice: p1.price,
        endIndex: p2.index,
        endPrice: p2.price,
        label: 'Üst Trend',
        kind: FormationLineKind.resistance,
        dashed: true,
      ),
      FormationLine(
        startIndex: t1.index,
        startPrice: t1.price,
        endIndex: t2.index,
        endPrice: t2.price,
        label: 'Alt Trend',
        kind: FormationLineKind.support,
        dashed: true,
      ),
    ];

    final List<FormationPoint> pivotList = [
      FormationPoint(index: p1.index, price: p1.price, label: 'T1', isPeak: true),
      FormationPoint(index: p2.index, price: p2.price, label: 'T2', isPeak: true),
      FormationPoint(index: t1.index, price: t1.price, label: 'Ç1', isPeak: false),
      FormationPoint(index: t2.index, price: t2.price, label: 'Ç2', isPeak: false),
    ]..sort((a, b) => a.index.compareTo(b.index));

    if (highFlat && lowRising) {
      return DetectedFormation(
        id: 'ascending_triangle',
        name: 'Yükselen Üçgen Formasyonu',
        shortName: 'Yükselen Üçgen',
        signal: FormationSignal.bullish,
        confidence: 77,
        keyLevel: avgHigh,
        keyLevelLabel: 'Üst Direnç',
        explanation:
            'Üstte ${formatMoney(avgHigh)} civarında yatay bir direnç, altta ise giderek yükselen çukurlar '
            '(${formatMoney(t1.price)} → ${formatMoney(t2.price)}) görülüyor. Alıcıların daha yüksek seviyelerden '
            'devreye girdiği bu sıkışmada üst direnç kırılımı takip edilir.',
        pivots: pivotList,
        lines: lines,
      );
    }

    if (lowFlat && highFalling) {
      return DetectedFormation(
        id: 'descending_triangle',
        name: 'Alçalan Üçgen Formasyonu',
        shortName: 'Alçalan Üçgen',
        signal: FormationSignal.bearish,
        confidence: 77,
        keyLevel: avgLow,
        keyLevelLabel: 'Alt Destek',
        explanation:
            'Altta ${formatMoney(avgLow)} civarında yatay destek korunurken tepeler giderek alçalıyor '
            '(${formatMoney(p1.price)} → ${formatMoney(p2.price)}). Satış baskısının sıkıştığı bu yapıda alt destek seviyesi kritik görülüyor.',
        pivots: pivotList,
        lines: lines,
      );
    }

    if (highFalling && lowRising) {
      return DetectedFormation(
        id: 'symmetrical_triangle',
        name: 'Simetrik Üçgen (Sıkışma)',
        shortName: 'Simetrik Üçgen',
        signal: FormationSignal.neutral,
        confidence: 74,
        keyLevel: (p2.price + t2.price) / 2,
        keyLevelLabel: 'Sıkışma Odağı',
        explanation:
            'Tepeler alçalırken (${formatMoney(p1.price)} → ${formatMoney(p2.price)}) dipler yükseliyor '
            '(${formatMoney(t1.price)} → ${formatMoney(t2.price)}). Fiyat daralan bir üçgen içine sıkıştı; '
            'üst veya alt trend çizgisinden gerçekleşecek kırılım yön belirleyici olabilir.',
        pivots: pivotList,
        lines: lines,
      );
    }

    if (highRising && lowRising) {
      return DetectedFormation(
        id: 'ascending_channel',
        name: 'Yükselen Trend Kanalı',
        shortName: 'Yükselen Kanal',
        signal: FormationSignal.bullish,
        confidence: 75,
        keyLevel: t2.price,
        keyLevelLabel: 'Kanal Desteği',
        explanation:
            'Hem tepeler (${formatMoney(p1.price)} → ${formatMoney(p2.price)}) hem de çukurlar '
            '(${formatMoney(t1.price)} → ${formatMoney(t2.price)}) yukarı yönlü ilerliyor. '
            'Fiyat yükselen kanal içinde pozitif trend yapısını koruyor.',
        pivots: pivotList,
        lines: lines,
      );
    }

    if (highFalling && lowFalling) {
      return DetectedFormation(
        id: 'descending_channel',
        name: 'Alçalan Trend Kanalı',
        shortName: 'Alçalan Kanal',
        signal: FormationSignal.bearish,
        confidence: 75,
        keyLevel: p2.price,
        keyLevelLabel: 'Kanal Direnci',
        explanation:
            'Hem tepeler (${formatMoney(p1.price)} → ${formatMoney(p2.price)}) hem de çukurlar '
            '(${formatMoney(t1.price)} → ${formatMoney(t2.price)}) aşağı yönlü hareket ediyor. '
            'Fiyat alçalan kanal içinde; üst trend çizgisi (${formatMoney(p2.price)}) direnç konumunda.',
        pivots: pivotList,
        lines: lines,
      );
    }

    if (highFlat && lowFlat) {
      return DetectedFormation(
        id: 'horizontal_channel',
        name: 'Yatay Bant (Konsolidasyon)',
        shortName: 'Yatay Kanal',
        signal: FormationSignal.neutral,
        confidence: 70,
        keyLevel: avgHigh,
        keyLevelLabel: 'Üst Bant',
        explanation:
            'Fiyat ${formatMoney(avgLow)} desteği ile ${formatMoney(avgHigh)} direnci arasında '
            'yatay bir bant içinde dalgalanıyor. Bant sınırlarının kırılımı yeni yön sinyali üretebilir.',
        pivots: pivotList,
        lines: lines,
      );
    }

    return null;
  }

  static DetectedFormation _buildFallbackTrend(
    List<Quote> points,
    List<double> highs,
    List<double> lows,
    List<_Pivot> peaks,
    List<_Pivot> troughs,
  ) {
    final double first = points.first.price;
    final double last = points.last.price;
    final double pct = first > 0 ? ((last - first) / first * 100) : 0;

    int maxIdx = 0;
    int minIdx = 0;
    for (int i = 1; i < points.length; i++) {
      if (highs[i] > highs[maxIdx]) maxIdx = i;
      if (lows[i] < lows[minIdx]) minIdx = i;
    }

    final FormationSignal signal = pct > 1.2
        ? FormationSignal.bullish
        : pct < -1.2
            ? FormationSignal.bearish
            : FormationSignal.neutral;
    final String name = signal == FormationSignal.bullish
        ? 'Yükseliş Eğilimi'
        : signal == FormationSignal.bearish
            ? 'Düşüş Eğilimi'
            : 'Yatay Seyir';

    final List<FormationPoint> pts = [
      FormationPoint(index: minIdx, price: lows[minIdx], label: 'Dip', isPeak: false),
      FormationPoint(index: maxIdx, price: highs[maxIdx], label: 'Tepe', isPeak: true),
    ]..sort((a, b) => a.index.compareTo(b.index));

    return DetectedFormation(
      id: 'trend_overview',
      name: name,
      shortName: name,
      signal: signal,
      confidence: 62,
      keyLevel: signal == FormationSignal.bearish ? lows[minIdx] : highs[maxIdx],
      keyLevelLabel: signal == FormationSignal.bearish ? 'Dönem Dibi' : 'Dönem Tepesi',
      explanation:
          'Seçili dönemde belirgin bir çoklu tepe/dip veya üçgen formasyonu henüz olgunlaşmadı. '
          'Fiyat ${formatMoney(lows[minIdx])} dip ile ${formatMoney(highs[maxIdx])} tepe aralığında '
          '${formatPercent(pct)} değişim gösterdi.',
      pivots: pts,
      lines: [
        FormationLine(
          startIndex: 0,
          startPrice: highs[maxIdx],
          endIndex: points.length - 1,
          endPrice: highs[maxIdx],
          label: 'Direnç',
          kind: FormationLineKind.resistance,
          dashed: true,
        ),
        FormationLine(
          startIndex: 0,
          startPrice: lows[minIdx],
          endIndex: points.length - 1,
          endPrice: lows[minIdx],
          label: 'Destek',
          kind: FormationLineKind.support,
          dashed: true,
        ),
      ],
    );
  }

  static double? _computeSma(List<double> values, int period) {
    if (values.isEmpty || period <= 0) return null;
    final int start = math.max(0, values.length - period);
    double sum = 0;
    for (int i = start; i < values.length; i++) {
      sum += values[i];
    }
    return sum / (values.length - start);
  }

  static double? _computeRsi(List<double> closes, int period) {
    if (closes.length <= period) return null;
    double gains = 0;
    double losses = 0;
    final int start = closes.length - period;
    for (int i = start; i < closes.length; i++) {
      final double diff = closes[i] - closes[i - 1];
      if (diff > 0) {
        gains += diff;
      } else {
        losses += -diff;
      }
    }
    final double avgGain = gains / period;
    final double avgLoss = losses / period;
    if (avgLoss == 0) return avgGain == 0 ? 50.0 : 100.0;
    final double rs = avgGain / avgLoss;
    return 100.0 - (100.0 / (1.0 + rs));
  }

  static String _buildIndicatorSummary({
    required double lastPrice,
    required double? sma20,
    required double? rsi14,
    required double support,
    required double resistance,
  }) {
    final List<String> parts = [];
    if (sma20 != null && sma20 > 0) {
      final double diffPct = ((lastPrice - sma20) / sma20) * 100;
      if (diffPct > 0.3) {
        parts.add(
          'Fiyat 20 dönemlik ortalamanın (${formatMoney(sma20)}) %${diffPct.toStringAsFixed(1)} üzerinde.',
        );
      } else if (diffPct < -0.3) {
        parts.add(
          'Fiyat 20 dönemlik ortalamanın (${formatMoney(sma20)}) %${diffPct.abs().toStringAsFixed(1)} altında.',
        );
      } else {
        parts.add('Fiyat 20 dönemlik ortalama (${formatMoney(sma20)}) civarında dengeleniyor.');
      }
    }
    if (rsi14 != null) {
      final String rsiText = rsi14.toStringAsFixed(1);
      if (rsi14 >= 70) {
        parts.add('RSI (14) $rsiText ile aşırı alım bölgesinde (70 üzeri).');
      } else if (rsi14 <= 30) {
        parts.add('RSI (14) $rsiText ile aşırı satım bölgesinde (30 altı).');
      } else {
        parts.add('RSI (14) $rsiText ile dengeli bölgede.');
      }
    }
    parts.add(
      'Yakın destek ${formatMoney(support)}, yakın direnç ${formatMoney(resistance)} seviyesinde.',
    );
    return parts.join(' ');
  }
}
