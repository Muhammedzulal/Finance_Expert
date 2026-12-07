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

/// Fiyat/mum serisi üzerinde tüm klasik teknik grafik formasyonlarını tespit eder:
/// - Üçlü Tepe / Üçlü Dip (Tepe-Tepe-Tepe / Çukur-Çukur-Çukur)
/// - Omuz Baş Omuz (OBO) / Ters OBO (TOBO)
/// - İkili Tepe (M) / İkili Dip (W)
/// - Fincan Kulp (Kupa) / Ters Fincan Kulp
/// - Çanak (Yuvarlak Dip) / Ters Çanak (Yuvarlak Tepe)
/// - Boğa Bayrağı / Ayı Bayrağı
/// - Boğa Flaması / Ayı Flaması
/// - Yükselen Takoz / Alçalan Takoz
/// - Yükselen / Alçalan / Simetrik Üçgen
/// - Genişleyen Üçgen (Megafon)
/// - Yükselen / Alçalan / Yatay Kanal
/// + RSI (14), SMA (20) ve Destek/Direnç seviyeleri.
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

    // 1. Üçlü Tepe & Üçlü Dip
    final DetectedFormation? tripleTop = _detectTripleTop(peaks, troughs, points.length);
    if (tripleTop != null) found.add(tripleTop);

    final DetectedFormation? tripleBottom = _detectTripleBottom(peaks, troughs, points.length);
    if (tripleBottom != null) found.add(tripleBottom);

    // 2. Omuz Baş Omuz & Ters OBO
    final DetectedFormation? headShoulders = _detectHeadAndShoulders(peaks, troughs, points.length);
    if (headShoulders != null) found.add(headShoulders);

    final DetectedFormation? invHeadShoulders = _detectInverseHeadAndShoulders(peaks, troughs, points.length);
    if (invHeadShoulders != null) found.add(invHeadShoulders);

    // 3. Fincan Kulp (Kupa) & Ters Fincan Kulp & Çanak / Ters Çanak
    final DetectedFormation? cupHandle = _detectCupAndHandle(highs, lows, closes);
    if (cupHandle != null) found.add(cupHandle);

    final DetectedFormation? invCupHandle = _detectInverseCupAndHandle(highs, lows, closes);
    if (invCupHandle != null) found.add(invCupHandle);

    if (cupHandle == null) {
      final DetectedFormation? roundingBottom = _detectRoundingBottom(highs, lows, closes);
      if (roundingBottom != null) found.add(roundingBottom);
    }
    if (invCupHandle == null) {
      final DetectedFormation? roundingTop = _detectRoundingTop(highs, lows, closes);
      if (roundingTop != null) found.add(roundingTop);
    }

    // 4. Bayrak (Boğa / Ayı) & Flama (Boğa / Ayı)
    final DetectedFormation? flagOrPennant = _detectFlagOrPennant(highs, lows, closes);
    if (flagOrPennant != null) found.add(flagOrPennant);

    // 5. İkili Tepe (M) & İkili Dip (W)
    final DetectedFormation? doubleTop = _detectDoubleTop(peaks, troughs, points.length);
    if (doubleTop != null && tripleTop == null) found.add(doubleTop);

    final DetectedFormation? doubleBottom = _detectDoubleBottom(peaks, troughs, points.length);
    if (doubleBottom != null && tripleBottom == null) found.add(doubleBottom);

    // 6. Üçgenler, Takozlar, Megafon ve Kanallar
    final DetectedFormation? geometric =
        _detectGeometricPattern(peaks, troughs, highs, lows, points.length);
    if (geometric != null) found.add(geometric);

    if (found.isEmpty) {
      found.add(_buildFallbackTrend(points, highs, lows));
    }

    found.sort((a, b) => b.confidence.compareTo(a.confidence));

    final double support = troughs.isNotEmpty
        ? troughs
            .sublist(math.max(0, troughs.length - 3))
            .map((e) => e.price)
            .reduce(math.min)
        : minPrice;
    final double resistance = peaks.isNotEmpty
        ? peaks
            .sublist(math.max(0, peaks.length - 3))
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

  static _Pivot? _between(
    List<_Pivot> list,
    int startIdx,
    int endIdx, {
    required bool wantMin,
  }) {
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

  static int _argMax(List<double> values, int start, int end) {
    int best = start;
    for (int i = start + 1; i <= end; i++) {
      if (values[i] > values[best]) best = i;
    }
    return best;
  }

  static int _argMin(List<double> values, int start, int end) {
    int best = start;
    for (int i = start + 1; i <= end; i++) {
      if (values[i] < values[best]) best = i;
    }
    return best;
  }

  /// Doğrusal regresyon (eğim ve başlangıç/bitiş değerleri)
  static ({double slope, double startVal, double endVal}) _linReg(
    List<double> vals,
    int start,
    int end,
  ) {
    final int m = end - start + 1;
    if (m <= 1) {
      final double v = vals[start];
      return (slope: 0, startVal: v, endVal: v);
    }
    double sumX = 0;
    double sumY = 0;
    double sumXY = 0;
    double sumXX = 0;
    for (int i = 0; i < m; i++) {
      final double x = i.toDouble();
      final double y = vals[start + i];
      sumX += x;
      sumY += y;
      sumXY += x * y;
      sumXX += x * x;
    }
    final double denom = m * sumXX - sumX * sumX;
    final double slope = denom.abs() < 1e-9 ? 0 : (m * sumXY - sumX * sumY) / denom;
    final double intercept = (sumY - slope * sumX) / m;
    return (
      slope: slope,
      startVal: intercept,
      endVal: intercept + slope * (m - 1),
    );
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

  /// 5. Fincan Kulp (Kupa) Formasyonu — Cup & Handle
  static DetectedFormation? _detectCupAndHandle(
    List<double> highs,
    List<double> lows,
    List<double> closes,
  ) {
    final int n = closes.length;
    if (n < 14) return null;

    // Sol kenar ilk %32 içinde, fincan dibi ortada, sağ kenar %55-%82 arası, kulp son bölümde.
    final int leftEnd = (n * 0.34).floor().clamp(1, n - 6);
    final int leftRimIdx = _argMax(highs, 0, leftEnd);
    final double leftRim = highs[leftRimIdx];

    final int rightStart = math.max(leftRimIdx + 4, (n * 0.54).floor());
    final int rightEnd = math.min(n - 3, (n * 0.86).floor());
    if (rightStart >= rightEnd) return null;

    final int rightRimIdx = _argMax(highs, rightStart, rightEnd);
    final double rightRim = highs[rightRimIdx];
    if (!_nearPrice(leftRim, rightRim, tol: 0.055)) return null;

    if (rightRimIdx - leftRimIdx < 5) return null;
    final int cupBotIdx = _argMin(lows, leftRimIdx + 1, rightRimIdx - 1);
    final double cupBot = lows[cupBotIdx];

    final double rimAvg = (leftRim + rightRim) / 2;
    final double cupDepth = rimAvg - cupBot;
    if (rimAvg <= 0 || cupDepth / rimAvg < 0.035) return null;

    // Fincanın tabanı sol ve sağ kenarların ortalarına yakın olmalı (U biçimi)
    final double botPos = (cupBotIdx - leftRimIdx) / (rightRimIdx - leftRimIdx);
    if (botPos < 0.22 || botPos > 0.78) return null;

    // Kulp: sağ kenardan sonraki küçük geri çekilme (< fincan derinliğinin %55'i)
    final int handleStart = rightRimIdx + 1;
    if (handleStart >= n - 1) return null;
    final int handleLowIdx = _argMin(lows, handleStart, n - 1);
    final double handleLow = lows[handleLowIdx];
    final double handleDrop = rightRim - handleLow;
    if (handleDrop <= cupDepth * 0.08 || handleDrop > cupDepth * 0.58) {
      return null;
    }

    return DetectedFormation(
      id: 'cup_and_handle',
      name: 'Fincan Kulp (Kupa) Formasyonu',
      shortName: 'Fincan Kulp',
      signal: FormationSignal.bullish,
      confidence: 85,
      keyLevel: rimAvg,
      keyLevelLabel: 'Kırılım (Ağız)',
      explanation:
          'Sol kenar (${formatMoney(leftRim)}), ${formatMoney(cupBot)} seviyesinde yuvarlak fincan dibi, '
          'sağ kenar (${formatMoney(rightRim)}) ve ardından ${formatMoney(handleLow)} seviyesine kadar sınırlı bir kulp düzeltmesi '
          'tespit edildi. Fincan ağız çizgisi (${formatMoney(rimAvg)}) üzerinde kırılım yükseliş devamı olarak izlenir.',
      pivots: [
        FormationPoint(index: leftRimIdx, price: leftRim, label: 'Sol Kenar', isPeak: true),
        FormationPoint(index: cupBotIdx, price: cupBot, label: 'Fincan Dibi', isPeak: false),
        FormationPoint(index: rightRimIdx, price: rightRim, label: 'Sağ Kenar', isPeak: true),
        FormationPoint(index: handleLowIdx, price: handleLow, label: 'Kulp', isPeak: false),
      ],
      lines: [
        FormationLine(
          startIndex: leftRimIdx,
          startPrice: rimAvg,
          endIndex: n - 1,
          endPrice: rimAvg,
          label: 'Boyun',
          kind: FormationLineKind.neckline,
          dashed: true,
        ),
      ],
    );
  }

  /// 6. Ters Fincan Kulp (Ters Kupa) — Inverse Cup & Handle
  static DetectedFormation? _detectInverseCupAndHandle(
    List<double> highs,
    List<double> lows,
    List<double> closes,
  ) {
    final int n = closes.length;
    if (n < 14) return null;

    final int leftEnd = (n * 0.34).floor().clamp(1, n - 6);
    final int leftRimIdx = _argMin(lows, 0, leftEnd);
    final double leftRim = lows[leftRimIdx];

    final int rightStart = math.max(leftRimIdx + 4, (n * 0.54).floor());
    final int rightEnd = math.min(n - 3, (n * 0.86).floor());
    if (rightStart >= rightEnd) return null;

    final int rightRimIdx = _argMin(lows, rightStart, rightEnd);
    final double rightRim = lows[rightRimIdx];
    if (!_nearPrice(leftRim, rightRim, tol: 0.055)) return null;

    if (rightRimIdx - leftRimIdx < 5) return null;
    final int domeTopIdx = _argMax(highs, leftRimIdx + 1, rightRimIdx - 1);
    final double domeTop = highs[domeTopIdx];

    final double rimAvg = (leftRim + rightRim) / 2;
    final double cupHeight = domeTop - rimAvg;
    if (domeTop <= 0 || cupHeight / domeTop < 0.035) return null;

    final double topPos = (domeTopIdx - leftRimIdx) / (rightRimIdx - leftRimIdx);
    if (topPos < 0.22 || topPos > 0.78) return null;

    final int handleStart = rightRimIdx + 1;
    if (handleStart >= n - 1) return null;
    final int handleHighIdx = _argMax(highs, handleStart, n - 1);
    final double handleHigh = highs[handleHighIdx];
    final double handleRise = handleHigh - rightRim;
    if (handleRise <= cupHeight * 0.08 || handleRise > cupHeight * 0.58) {
      return null;
    }

    return DetectedFormation(
      id: 'inverse_cup_and_handle',
      name: 'Ters Fincan Kulp (Ters Kupa)',
      shortName: 'Ters Kupa',
      signal: FormationSignal.bearish,
      confidence: 84,
      keyLevel: rimAvg,
      keyLevelLabel: 'Destek (Ağız)',
      explanation:
          'Sol kenar (${formatMoney(leftRim)}), ${formatMoney(domeTop)} tepesiyle ters kupa kubbesi, '
          'sağ kenar (${formatMoney(rightRim)}) ve ${formatMoney(handleHigh)} seviyesinde kısa bir kulp tepkisi oluştu. '
          'Alt ağız çizgisi (${formatMoney(rimAvg)}) aşağı kırıldığında düşüş eğilimi öne çıkabilir.',
      pivots: [
        FormationPoint(index: leftRimIdx, price: leftRim, label: 'Sol Kenar', isPeak: false),
        FormationPoint(index: domeTopIdx, price: domeTop, label: 'Kupa Tepesi', isPeak: true),
        FormationPoint(index: rightRimIdx, price: rightRim, label: 'Sağ Kenar', isPeak: false),
        FormationPoint(index: handleHighIdx, price: handleHigh, label: 'Kulp', isPeak: true),
      ],
      lines: [
        FormationLine(
          startIndex: leftRimIdx,
          startPrice: rimAvg,
          endIndex: n - 1,
          endPrice: rimAvg,
          label: 'Boyun',
          kind: FormationLineKind.neckline,
          dashed: true,
        ),
      ],
    );
  }

  /// 7. Çanak (Yuvarlak Dip) Formasyonu — Rounding Bottom
  static DetectedFormation? _detectRoundingBottom(
    List<double> highs,
    List<double> lows,
    List<double> closes,
  ) {
    final int n = closes.length;
    if (n < 12) return null;

    final int leftRimIdx = _argMax(highs, 0, (n * 0.28).floor().clamp(1, n - 4));
    final int rightRimIdx = _argMax(highs, (n * 0.72).floor(), n - 1);
    if (rightRimIdx - leftRimIdx < 6) return null;

    final double leftRim = highs[leftRimIdx];
    final double rightRim = highs[rightRimIdx];
    if (!_nearPrice(leftRim, rightRim, tol: 0.06)) return null;

    final int botIdx = _argMin(lows, leftRimIdx + 1, rightRimIdx - 1);
    final double bot = lows[botIdx];
    final double rimAvg = (leftRim + rightRim) / 2;
    if (rimAvg <= 0 || (rimAvg - bot) / rimAvg < 0.04) return null;

    final double botPos = (botIdx - leftRimIdx) / (rightRimIdx - leftRimIdx);
    if (botPos < 0.25 || botPos > 0.75) return null;

    return DetectedFormation(
      id: 'rounding_bottom',
      name: 'Çanak (Yuvarlak Dip) Formasyonu',
      shortName: 'Çanak',
      signal: FormationSignal.bullish,
      confidence: 78,
      keyLevel: rimAvg,
      keyLevelLabel: 'Çanak Direnci',
      explanation:
          'Sol tepe (${formatMoney(leftRim)}) sonrası ${formatMoney(bot)} tabanında kademeli toparlanma ile '
          'sağ kenara (${formatMoney(rightRim)}) uzanan çanak yapısı oluştu. ${formatMoney(rimAvg)} direncinin aşılması izlenir.',
      pivots: [
        FormationPoint(index: leftRimIdx, price: leftRim, label: 'Sol Kenar', isPeak: true),
        FormationPoint(index: botIdx, price: bot, label: 'Çanak Dibi', isPeak: false),
        FormationPoint(index: rightRimIdx, price: rightRim, label: 'Sağ Kenar', isPeak: true),
      ],
      lines: [
        FormationLine(
          startIndex: leftRimIdx,
          startPrice: rimAvg,
          endIndex: n - 1,
          endPrice: rimAvg,
          label: 'Direnç',
          kind: FormationLineKind.resistance,
          dashed: true,
        ),
      ],
    );
  }

  /// 8. Ters Çanak (Yuvarlak Tepe) Formasyonu — Rounding Top
  static DetectedFormation? _detectRoundingTop(
    List<double> highs,
    List<double> lows,
    List<double> closes,
  ) {
    final int n = closes.length;
    if (n < 12) return null;

    final int leftRimIdx = _argMin(lows, 0, (n * 0.28).floor().clamp(1, n - 4));
    final int rightRimIdx = _argMin(lows, (n * 0.72).floor(), n - 1);
    if (rightRimIdx - leftRimIdx < 6) return null;

    final double leftRim = lows[leftRimIdx];
    final double rightRim = lows[rightRimIdx];
    if (!_nearPrice(leftRim, rightRim, tol: 0.06)) return null;

    final int topIdx = _argMax(highs, leftRimIdx + 1, rightRimIdx - 1);
    final double top = highs[topIdx];
    final double rimAvg = (leftRim + rightRim) / 2;
    if (top <= 0 || (top - rimAvg) / top < 0.04) return null;

    final double topPos = (topIdx - leftRimIdx) / (rightRimIdx - leftRimIdx);
    if (topPos < 0.25 || topPos > 0.75) return null;

    return DetectedFormation(
      id: 'rounding_top',
      name: 'Ters Çanak (Yuvarlak Tepe)',
      shortName: 'Ters Çanak',
      signal: FormationSignal.bearish,
      confidence: 78,
      keyLevel: rimAvg,
      keyLevelLabel: 'Çanak Desteği',
      explanation:
          'Fiyat ${formatMoney(top)} zirvesinde ivme kaybedip yuvarlak tepe çizerek ${formatMoney(rightRim)} '
          'destek çizgisine döndü. ${formatMoney(rimAvg)} desteği aşağı yönlü izlenir.',
      pivots: [
        FormationPoint(index: leftRimIdx, price: leftRim, label: 'Sol Taban', isPeak: false),
        FormationPoint(index: topIdx, price: top, label: 'Ters Çanak', isPeak: true),
        FormationPoint(index: rightRimIdx, price: rightRim, label: 'Sağ Taban', isPeak: false),
      ],
      lines: [
        FormationLine(
          startIndex: leftRimIdx,
          startPrice: rimAvg,
          endIndex: n - 1,
          endPrice: rimAvg,
          label: 'Destek',
          kind: FormationLineKind.support,
          dashed: true,
        ),
      ],
    );
  }

  /// 9-12. Boğa Bayrağı, Ayı Bayrağı, Boğa Flaması ve Ayı Flaması
  static DetectedFormation? _detectFlagOrPennant(
    List<double> highs,
    List<double> lows,
    List<double> closes,
  ) {
    final int n = closes.length;
    if (n < 12) return null;

    // Son %30-%45 arası konsolidasyon (bayrak/flama), öncesi keskin direk hareketi.
    final int flagLen = math.max(5, (n * 0.35).round()).clamp(5, n - 5);
    final int flagStart = n - flagLen;
    final int poleSearchStart = math.max(0, flagStart - math.max(6, (n * 0.45).round()));

    final int poleLowIdx = _argMin(lows, poleSearchStart, flagStart);
    final int poleHighIdx = _argMax(highs, poleSearchStart, flagStart);

    final double bullPolePct = lows[poleLowIdx] > 0 && poleHighIdx > poleLowIdx
        ? (highs[poleHighIdx] - lows[poleLowIdx]) / lows[poleLowIdx]
        : 0;
    final double bearPolePct = highs[poleHighIdx] > 0 && poleLowIdx > poleHighIdx
        ? (highs[poleHighIdx] - lows[poleLowIdx]) / highs[poleHighIdx]
        : 0;

    final int bodyStart = math.min(
      n - 4,
      bullPolePct >= bearPolePct ? poleHighIdx : poleLowIdx,
    );
    if (n - bodyStart < 5) return null;

    final double bodyHigh = highs.sublist(bodyStart).reduce(math.max);
    final double bodyLow = lows.sublist(bodyStart).reduce(math.min);
    final double bodyRange = bodyHigh - bodyLow;

    final ({double slope, double startVal, double endVal}) hiReg =
        _linReg(highs, bodyStart, n - 1);
    final ({double slope, double startVal, double endVal}) loReg =
        _linReg(lows, bodyStart, n - 1);
    final double avgBody = (bodyHigh + bodyLow) / 2;
    if (avgBody <= 0) return null;

    final double hiDeltaPct = (hiReg.endVal - hiReg.startVal) / avgBody;
    final double loDeltaPct = (loReg.endVal - loReg.startVal) / avgBody;
    final double startWidth = math.max(1e-6, hiReg.startVal - loReg.startVal);
    final double endWidth = math.max(0.0, hiReg.endVal - loReg.endVal);
    final bool converging =
        hiDeltaPct < -0.006 && loDeltaPct > 0.006 && endWidth < startWidth * 0.78;

    // Boğa Bayrağı / Boğa Flaması
    if (bullPolePct >= 0.035 && poleHighIdx > poleLowIdx) {
      final double poleHeight = highs[poleHighIdx] - lows[poleLowIdx];
      // Bayrak/flama direk boyunun %60'ından fazla geri çekilmemeli
      if (bodyRange <= poleHeight * 0.65 &&
          (highs[poleHighIdx] - bodyLow) <= poleHeight * 0.6) {
        if (converging) {
          return DetectedFormation(
            id: 'bull_pennant',
            name: 'Boğa Flaması (Yükselen Flama)',
            shortName: 'Boğa Flaması',
            signal: FormationSignal.bullish,
            confidence: 83,
            keyLevel: hiReg.endVal,
            keyLevelLabel: 'Flama Üst Bandı',
            explanation:
                '${formatMoney(lows[poleLowIdx])} → ${formatMoney(highs[poleHighIdx])} arasındaki güçlü yükseliş '
                'direğinin ardından fiyat daralan bir flama içine sıkıştı. Üst bandın (${formatMoney(hiReg.endVal)}) '
                'yukarı kırılması yükseliş devamı olarak izlenir.',
            pivots: [
              FormationPoint(index: poleLowIdx, price: lows[poleLowIdx], label: 'Direk Dibi', isPeak: false),
              FormationPoint(index: poleHighIdx, price: highs[poleHighIdx], label: 'Direk Tepesi', isPeak: true),
              FormationPoint(index: n - 1, price: closes.last, label: 'Flama Ucu', isPeak: false),
            ],
            lines: [
              FormationLine(
                startIndex: poleLowIdx,
                startPrice: lows[poleLowIdx],
                endIndex: poleHighIdx,
                endPrice: highs[poleHighIdx],
                label: 'Direk',
                kind: FormationLineKind.pattern,
              ),
              FormationLine(
                startIndex: bodyStart,
                startPrice: hiReg.startVal,
                endIndex: n - 1,
                endPrice: hiReg.endVal,
                label: 'Üst Flama',
                kind: FormationLineKind.resistance,
                dashed: true,
              ),
              FormationLine(
                startIndex: bodyStart,
                startPrice: loReg.startVal,
                endIndex: n - 1,
                endPrice: loReg.endVal,
                label: 'Alt Flama',
                kind: FormationLineKind.support,
                dashed: true,
              ),
            ],
          );
        }

        // Bayrak: hafif aşağı eğimli veya yatay paralel konsolidasyon
        if (hiDeltaPct <= 0.012 && loDeltaPct <= 0.012) {
          return DetectedFormation(
            id: 'bull_flag',
            name: 'Boğa Bayrağı (Yükselen Bayrak)',
            shortName: 'Boğa Bayrağı',
            signal: FormationSignal.bullish,
            confidence: 84,
            keyLevel: hiReg.endVal,
            keyLevelLabel: 'Bayrak Üst Bandı',
            explanation:
                '${formatMoney(lows[poleLowIdx])} → ${formatMoney(highs[poleHighIdx])} hızlı yükseliş direğinden '
                'sonra fiyat dar ve hafif aşağı/yatay bir bayrak kanalında dinleniyor. Üst bayrak çizgisi '
                '(${formatMoney(hiReg.endVal)}) yukarı kırıldığında yükseliş trendinin devamı izlenir.',
            pivots: [
              FormationPoint(index: poleLowIdx, price: lows[poleLowIdx], label: 'Direk Dibi', isPeak: false),
              FormationPoint(index: poleHighIdx, price: highs[poleHighIdx], label: 'Direk Tepesi', isPeak: true),
              FormationPoint(index: n - 1, price: closes.last, label: 'Bayrak', isPeak: false),
            ],
            lines: [
              FormationLine(
                startIndex: poleLowIdx,
                startPrice: lows[poleLowIdx],
                endIndex: poleHighIdx,
                endPrice: highs[poleHighIdx],
                label: 'Direk',
                kind: FormationLineKind.pattern,
              ),
              FormationLine(
                startIndex: bodyStart,
                startPrice: hiReg.startVal,
                endIndex: n - 1,
                endPrice: hiReg.endVal,
                label: 'Üst Bayrak',
                kind: FormationLineKind.resistance,
                dashed: true,
              ),
              FormationLine(
                startIndex: bodyStart,
                startPrice: loReg.startVal,
                endIndex: n - 1,
                endPrice: loReg.endVal,
                label: 'Alt Bayrak',
                kind: FormationLineKind.support,
                dashed: true,
              ),
            ],
          );
        }
      }
    }

    // Ayı Bayrağı / Ayı Flaması
    if (bearPolePct >= 0.035 && poleLowIdx > poleHighIdx) {
      final double poleHeight = highs[poleHighIdx] - lows[poleLowIdx];
      if (bodyRange <= poleHeight * 0.65 &&
          (bodyHigh - lows[poleLowIdx]) <= poleHeight * 0.6) {
        if (converging) {
          return DetectedFormation(
            id: 'bear_pennant',
            name: 'Ayı Flaması (Düşen Flama)',
            shortName: 'Ayı Flaması',
            signal: FormationSignal.bearish,
            confidence: 83,
            keyLevel: loReg.endVal,
            keyLevelLabel: 'Flama Alt Bandı',
            explanation:
                '${formatMoney(highs[poleHighIdx])} → ${formatMoney(lows[poleLowIdx])} sert düşüş direğinin '
                'ardından fiyat daralan bir flama içine girdi. Alt bandın (${formatMoney(loReg.endVal)}) '
                'aşağı kırılması düşüş devamı olarak değerlendirilir.',
            pivots: [
              FormationPoint(index: poleHighIdx, price: highs[poleHighIdx], label: 'Direk Tepesi', isPeak: true),
              FormationPoint(index: poleLowIdx, price: lows[poleLowIdx], label: 'Direk Dibi', isPeak: false),
              FormationPoint(index: n - 1, price: closes.last, label: 'Flama Ucu', isPeak: true),
            ],
            lines: [
              FormationLine(
                startIndex: poleHighIdx,
                startPrice: highs[poleHighIdx],
                endIndex: poleLowIdx,
                endPrice: lows[poleLowIdx],
                label: 'Direk',
                kind: FormationLineKind.pattern,
              ),
              FormationLine(
                startIndex: bodyStart,
                startPrice: hiReg.startVal,
                endIndex: n - 1,
                endPrice: hiReg.endVal,
                label: 'Üst Flama',
                kind: FormationLineKind.resistance,
                dashed: true,
              ),
              FormationLine(
                startIndex: bodyStart,
                startPrice: loReg.startVal,
                endIndex: n - 1,
                endPrice: loReg.endVal,
                label: 'Alt Flama',
                kind: FormationLineKind.support,
                dashed: true,
              ),
            ],
          );
        }

        if (hiDeltaPct >= -0.012 && loDeltaPct >= -0.012) {
          return DetectedFormation(
            id: 'bear_flag',
            name: 'Ayı Bayrağı (Düşen Bayrak)',
            shortName: 'Ayı Bayrağı',
            signal: FormationSignal.bearish,
            confidence: 84,
            keyLevel: loReg.endVal,
            keyLevelLabel: 'Bayrak Alt Bandı',
            explanation:
                '${formatMoney(highs[poleHighIdx])} → ${formatMoney(lows[poleLowIdx])} sert düşüş sonrası '
                'fiyat yukarı/yatay eğimli dar bir bayrak kanalında tepki veriyor. Alt çizginin '
                '(${formatMoney(loReg.endVal)}) kırılması satış baskısını hızlandırabilir.',
            pivots: [
              FormationPoint(index: poleHighIdx, price: highs[poleHighIdx], label: 'Direk Tepesi', isPeak: true),
              FormationPoint(index: poleLowIdx, price: lows[poleLowIdx], label: 'Direk Dibi', isPeak: false),
              FormationPoint(index: n - 1, price: closes.last, label: 'Bayrak', isPeak: true),
            ],
            lines: [
              FormationLine(
                startIndex: poleHighIdx,
                startPrice: highs[poleHighIdx],
                endIndex: poleLowIdx,
                endPrice: lows[poleLowIdx],
                label: 'Direk',
                kind: FormationLineKind.pattern,
              ),
              FormationLine(
                startIndex: bodyStart,
                startPrice: hiReg.startVal,
                endIndex: n - 1,
                endPrice: hiReg.endVal,
                label: 'Üst Bayrak',
                kind: FormationLineKind.resistance,
                dashed: true,
              ),
              FormationLine(
                startIndex: bodyStart,
                startPrice: loReg.startVal,
                endIndex: n - 1,
                endPrice: loReg.endVal,
                label: 'Alt Bayrak',
                kind: FormationLineKind.support,
                dashed: true,
              ),
            ],
          );
        }
      }
    }

    return null;
  }

  /// 13. İkili Tepe ("M" Formasyonu)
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

  /// 14. İkili Dip ("W" Formasyonu)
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

  /// 15-22. Takozlar (Yükselen/Alçalan), Üçgenler (Yükselen/Alçalan/Simetrik),
  /// Genişleyen Megafon ve Kanallar (Yükselen/Alçalan/Yatay)
  static DetectedFormation? _detectGeometricPattern(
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

    const double flatTol = 0.015;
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

    // Yükselen Takoz: ikisi de yükseliyor ama alt trend üstten belirgin daha dik (daralma)
    if (highRising && lowRising && lowSlopePct > highSlopePct * 1.45) {
      return DetectedFormation(
        id: 'rising_wedge',
        name: 'Yükselen Takoz Formasyonu',
        shortName: 'Yükselen Takoz',
        signal: FormationSignal.bearish,
        confidence: 79,
        keyLevel: t2.price,
        keyLevelLabel: 'Takoz Alt Desteği',
        explanation:
            'Hem tepeler (${formatMoney(p1.price)} → ${formatMoney(p2.price)}) hem dipler (${formatMoney(t1.price)} → ${formatMoney(t2.price)}) '
            'yükselirken alt trendin daha dik olmasıyla fiyat daralan bir yükselen takoza sıkıştı. '
            'Alt trend desteğinin (${formatMoney(t2.price)}) kırılması düşüş dönüşü sinyali olarak izlenir.',
        pivots: pivotList,
        lines: lines,
      );
    }

    // Alçalan Takoz: ikisi de düşüyor ama üst trend alttan belirgin daha dik (daralma)
    if (highFalling && lowFalling && highSlopePct.abs() > lowSlopePct.abs() * 1.45) {
      return DetectedFormation(
        id: 'falling_wedge',
        name: 'Alçalan Takoz Formasyonu',
        shortName: 'Alçalan Takoz',
        signal: FormationSignal.bullish,
        confidence: 79,
        keyLevel: p2.price,
        keyLevelLabel: 'Takoz Üst Direnci',
        explanation:
            'Tepeler (${formatMoney(p1.price)} → ${formatMoney(p2.price)}) diplere (${formatMoney(t1.price)} → ${formatMoney(t2.price)}) '
            'göre daha hızlı alçalarak daralan bir alçalan takoz oluşturdu. Satış ivmesinin zayıfladığı bu yapıda '
            'üst trend (${formatMoney(p2.price)}) kırılımı yükseliş dönüşü olarak izlenir.',
        pivots: pivotList,
        lines: lines,
      );
    }

    // Genişleyen Üçgen (Megafon): tepeler yükselirken dipler düşüyor
    if (highRising && lowFalling) {
      return DetectedFormation(
        id: 'broadening_megaphone',
        name: 'Genişleyen Üçgen (Megafon)',
        shortName: 'Megafon',
        signal: FormationSignal.neutral,
        confidence: 73,
        keyLevel: p2.price,
        keyLevelLabel: 'Üst Sınır',
        explanation:
            'Tepeler yükselirken (${formatMoney(p1.price)} → ${formatMoney(p2.price)}) dipler daha aşağı iniyor '
            '(${formatMoney(t1.price)} → ${formatMoney(t2.price)}). Dalga boyunun büyüdüğü bu megafon yapısında '
            'yüksek oynaklık dikkat çeker.',
        pivots: pivotList,
        lines: lines,
      );
    }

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
        name: 'Yatay Dikdörtgen (Kanal)',
        shortName: 'Yatay Kanal',
        signal: FormationSignal.neutral,
        confidence: 70,
        keyLevel: avgHigh,
        keyLevelLabel: 'Üst Bant',
        explanation:
            'Fiyat ${formatMoney(avgLow)} desteği ile ${formatMoney(avgHigh)} direnci arasında '
            'yatay dikdörtgen bant içinde dalgalanıyor. Bant sınırlarının kırılımı yeni yön sinyali üretebilir.',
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
          'Seçili dönemde klasik bir formasyon henüz tam olgunlaşmadı. '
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
