import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../config.dart';
import '../data/finance_repository.dart';
import '../data/local_cache.dart';
import '../models/models.dart';
import '../models/price_alert.dart';
import 'auth_service.dart';
import 'local_notification_service.dart';

/// Alt / üst fiyat limiti alarmları.
///
/// Backend'de alarm servisi olmadığı için alarmlar cihazdaki önbellek
/// veritabanında tutulur. Uygulama ön plandayken son fiyatlar belirli
/// aralıkla GET /api/v1/stocks/{symbol}/quote ile kontrol edilir; fiyat
/// limite ulaşınca bildirim üretilir.
///
/// Kararlılık kuralları:
/// - Her limit bir kez tetiklenir; tetiklenme kalıcı kaydedilir, uygulama
///   yeniden açılınca aynı alarm tekrar çalmaz.
/// - Önbellekten gelen (çevrimdışı) fiyatla ve alarm kurulmadan önceki
///   tarihli fiyatla alarm tetiklenmez.
/// - Ağ hatasında kontrol aralığı 5 dakikaya kadar uzar, ilk başarılı
///   kontrolde normale döner.
/// - Uygulama arka plandayken kontrol durur, öne gelince hemen yapılır.
/// - Çıkış yapılınca devam eden kontrol eski kullanıcının verisini yazmaz.
class PriceAlertService extends ChangeNotifier with WidgetsBindingObserver {
  PriceAlertService._();

  static final PriceAlertService instance = PriceAlertService._();

  static const String _alertsKey = 'price_alerts';
  static const String _eventsKey = 'price_alert_events';
  static const int _maxEvents = 30;
  static const Duration _maxBackoff = Duration(minutes: 5);

  /// Saat farkı payı: fiyat zamanı alarmın kurulmasından en çok bu kadar
  /// önce olabilir.
  static const Duration _clockSkew = Duration(seconds: 5);

  final FinanceRepository _repo = FinanceRepository.instance;

  List<PriceAlert> _alerts = [];
  List<PriceAlertEvent> _events = [];
  bool _loaded = false;
  Future<void>? _loading;
  bool _running = false;
  bool _foreground = true;
  bool _checking = false;
  bool _checkAgain = false;
  int _failures = 0;
  Timer? _timer;

  /// Her start/stop'ta artar; eski oturumdan kalan işler bunu görüp durur.
  int _generation = 0;

  /// Son tetiklenen alarm; ana ekran dinleyip kullanıcıya gösterir.
  final ValueNotifier<PriceAlertEvent?> lastTriggered =
      ValueNotifier<PriceAlertEvent?>(null);

  /// Son kontrolde birlikte tetiklenen alarm sayısı (bildirim metni için).
  int lastTriggeredCount = 0;

  /// Son başarılı kontrolde okunan fiyatlar.
  final Map<String, double> lastPrices = {};
  DateTime? lastCheckAt;

  /// Son kontrol başarısız olduysa nedeni (ekranda gösterilir).
  String? lastError;

  List<PriceAlert> get alerts => List.unmodifiable(_alerts);
  List<PriceAlertEvent> get events => List.unmodifiable(_events);
  int get unreadCount => _events.where((e) => !e.read).length;

  /// Normal kontrol aralığı. Demo modunda fiyat hızlı değiştiği için kısa.
  Duration get interval => AppConfig.demoMode
      ? const Duration(seconds: 10)
      : const Duration(seconds: 30);

  /// Arka plandayken pil dostu kontrol aralığı (OS süreci açık tuttuğu sürece).
  static const Duration _backgroundInterval = Duration(minutes: 2);

  /// Art arda hatalarda iki katına çıkan bekleme (en çok 5 dk).
  Duration get _nextDelay {
    final Duration base = _foreground ? interval : _backgroundInterval;
    if (_failures == 0) return base;
    final int ms = base.inMilliseconds * math.pow(2, _failures).toInt();
    return Duration(milliseconds: math.min(ms, _maxBackoff.inMilliseconds));
  }

  PriceAlert? alertFor(String symbol) {
    for (final PriceAlert a in _alerts) {
      if (a.symbol == symbol) return a;
    }
    return null;
  }

  // ---------------- Yaşam döngüsü ----------------

  /// Alarmları önbellekten bir kez okur; aynı anda gelen çağrılar
  /// aynı okumayı bekler.
  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _readFromCache().whenComplete(() => _loading = null);
  }

  Future<void> _readFromCache() async {
    final int gen = _generation;
    List<PriceAlert> alerts = [];
    List<PriceAlertEvent> events = [];
    try {
      final CachedPayload? a = await LocalCache.db.read(_alertsKey);
      final CachedPayload? e = await LocalCache.db.read(_eventsKey);
      alerts = _decodeList(a?.payload, PriceAlert.fromJson);
      events = _decodeList(e?.payload, PriceAlertEvent.fromJson);
    } catch (_) {
      // Okunamayan kayıt: boş listeyle devam edilir.
    }
    if (gen != _generation) return; // Bu arada çıkış yapıldı.
    _alerts = alerts;
    _events = events;
    _loaded = true;
    notifyListeners();
  }

  /// Bozuk tek bir kayıt bütün listeyi kaybettirmesin.
  static List<T> _decodeList<T>(dynamic payload, T Function(dynamic) parse) {
    if (payload is! List) return [];
    final List<T> out = [];
    for (final dynamic item in payload) {
      try {
        out.add(parse(item));
      } catch (_) {}
    }
    return out;
  }

  /// Ana ekran açıldığında çağrılır.
  Future<void> start() async {
    if (_running) return;
    _running = true;
    _failures = 0;
    WidgetsBinding.instance.addObserver(this);
    await load();
    if (!_running) return;
    unawaited(check());
  }

  /// Çıkış yapıldığında / ana ekran kapandığında çağrılır.
  void stop() {
    _running = false;
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _timer = null;
    _alerts = [];
    _events = [];
    lastPrices.clear();
    lastCheckAt = null;
    lastError = null;
    lastTriggered.value = null;
    lastTriggeredCount = 0;
    _failures = 0;
    _checkAgain = false;
    _loaded = false;
    _loading = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool foreground =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (foreground == _foreground) return;
    _foreground = foreground;
    if (!foreground) {
      // Arka planda daha seyrek kontrolle devam et (süreç yaşadıkça bildirim gelir).
      _scheduleNext();
    } else if (_running) {
      unawaited(check());
    }
  }

  void _scheduleNext() {
    _timer?.cancel();
    _timer = null;
    if (!_running) return;
    _timer = Timer(_nextDelay, () => unawaited(check()));
  }

  // ---------------- Alarm yönetimi ----------------

  /// Alarmı kaydeder; aynı hisse için önceki alarmın yerine geçer ve
  /// tetiklenmiş limitleri yeniden kurar.
  Future<void> save({
    required String symbol,
    required double? lower,
    required double? upper,
    double? basePrice,
  }) async {
    await load();
    _alerts.removeWhere((a) => a.symbol == symbol);
    _alerts.insert(
      0,
      PriceAlert(
        symbol: symbol,
        lower: lower,
        upper: upper,
        basePrice: basePrice,
        createdAt: DateTime.now(),
      ),
    );
    await _persistAlerts();
    notifyListeners();
    unawaited(check());
  }

  Future<void> setEnabled(String symbol, bool enabled) async {
    final int i = _alerts.indexWhere((a) => a.symbol == symbol);
    if (i < 0) return;
    _alerts[i] = _alerts[i].withEnabled(enabled);
    await _persistAlerts();
    notifyListeners();
    if (enabled) unawaited(check());
  }

  Future<void> remove(String symbol) async {
    _alerts.removeWhere((a) => a.symbol == symbol);
    await _persistAlerts();
    notifyListeners();
  }

  Future<void> markAllRead() async {
    if (unreadCount == 0) return;
    _events = _events.map((e) => e.markRead()).toList();
    await _persistEvents();
    notifyListeners();
  }

  // ---------------- Fiyat kontrolü ----------------

  /// Takipteki hisselerin son fiyatını alır ve limitleri karşılaştırır.
  /// Kontrol sürerken gelen istek kaybolmaz, bitince bir kez daha çalışır.
  Future<void> check() async {
    if (_checking) {
      _checkAgain = true;
      return;
    }
    _checking = true;
    try {
      do {
        _checkAgain = false;
        await _checkOnce();
      } while (_checkAgain && _running);
    } catch (_) {
      // Beklenmeyen hata zamanlayıcıyı durdurmasın.
      _failures++;
    } finally {
      _checking = false;
      _scheduleNext();
    }
  }

  Future<void> _checkOnce() async {
    final int gen = _generation;
    await load();
    if (gen != _generation) return;
    if (AuthService.instance.currentUser == null) return;

    final List<PriceAlert> watching = _alerts
        .where((a) => a.isWatching)
        .toList();
    if (watching.isEmpty) {
      _failures = 0;
      lastError = null;
      return;
    }

    // Aynı hisse bir kez sorulur; istekler paralel gider.
    final List<String> symbols = watching.map((a) => a.symbol).toSet().toList();
    final List<_QuoteResult> results = await Future.wait(
      symbols.map(_freshQuote),
    );
    if (gen != _generation) return; // Kontrol sırasında çıkış yapıldı.

    final Map<String, Quote> quotes = {};
    int networkFailures = 0;
    for (int i = 0; i < symbols.length; i++) {
      final _QuoteResult r = results[i];
      if (r.quote != null) quotes[symbols[i]] = r.quote!;
      if (r.failed) networkFailures++;
    }

    if (networkFailures == symbols.length) {
      _failures++;
      lastError = 'Sunucuya ulaşılamadı, fiyatlar kontrol edilemedi.';
      notifyListeners();
      return;
    }
    _failures = 0;
    lastError = null;

    final DateTime now = DateTime.now();
    final List<PriceAlertEvent> fired = [];
    for (final PriceAlert alert in watching) {
      final Quote? quote = quotes[alert.symbol];
      if (quote == null) continue;
      final double price = quote.price;
      if (!price.isFinite || price <= 0) continue;
      lastPrices[alert.symbol] = price;

      // Saat farkı / yfinance gün sonu damgası yüzünden geçerli hedefleri kaçırma:
      // Yalnızca fiyat, alarm kurulurken zaten limitin ötesindeyse VE asOf alarmdan
      // eskiyse (yeni hareket gelmemişse) tetiklemeyi beklet.
      final DateTime? asOf = quote.asOf;
      final bool quotePredatesAlert =
          asOf != null &&
          asOf.toLocal().isBefore(alert.createdAt.subtract(_clockSkew));
      final double? base = alert.basePrice;

      // Kontrol sırasında alarm silinmiş/değiştirilmiş olabilir.
      final int i = _alerts.indexWhere(
        (a) => a.symbol == alert.symbol && a.createdAt == alert.createdAt,
      );
      if (i < 0) continue;
      final PriceAlert current = _alerts[i];
      if (!current.isWatching) continue;

      DateTime? upperHit;
      DateTime? lowerHit;
      final bool upperAlreadyPassedAtCreate =
          base != null && current.upper != null && base >= current.upper!;
      if (current.upperActive &&
          price >= current.upper! &&
          !(quotePredatesAlert && upperAlreadyPassedAtCreate)) {
        upperHit = now;
        fired.add(
          PriceAlertEvent(
            symbol: current.symbol,
            isUpper: true,
            limit: current.upper!,
            price: price,
            at: now,
          ),
        );
      }
      final bool lowerAlreadyPassedAtCreate =
          base != null && current.lower != null && base <= current.lower!;
      if (current.lowerActive &&
          price <= current.lower! &&
          !(quotePredatesAlert && lowerAlreadyPassedAtCreate)) {
        lowerHit = now;
        fired.add(
          PriceAlertEvent(
            symbol: current.symbol,
            isUpper: false,
            limit: current.lower!,
            price: price,
            at: now,
          ),
        );
      }
      if (upperHit != null || lowerHit != null) {
        _alerts[i] = current.withHits(lowerHit: lowerHit, upperHit: upperHit);
      }
    }
    lastCheckAt = now;

    if (fired.isNotEmpty) {
      _events = [...fired.reversed, ..._events];
      if (_events.length > _maxEvents) {
        _events = _events.sublist(0, _maxEvents);
      }
      // Tetiklenme önce kaydedilir: uygulama kapansa da tekrar çalmaz.
      await _persistAlerts();
      await _persistEvents();
      if (gen != _generation) return;
      try {
        await HapticFeedback.heavyImpact();
        await SystemSound.play(SystemSoundType.alert);
      } catch (_) {}
      // Birden çok alarm aynı anda çaldıysa tek bildirim gösterilir.
      lastTriggeredCount = fired.length;
      lastTriggered.value = fired.last;
      unawaited(_deliverSystemNotification(fired.last, fired.length));
    }
    notifyListeners();
  }

  Future<void> _deliverSystemNotification(
    PriceAlertEvent latest,
    int count,
  ) async {
    final String body = count > 1
        ? '${latest.message}\n+${count - 1} alarm daha tetiklendi.'
        : latest.message;
    await LocalNotificationService.instance.showIfEnabled(
      category: 'stock',
      title: 'Fiyat Alarmı (${latest.symbol})',
      body: body,
    );
  }

  /// Önbellekten gelen (eski) fiyatla alarm tetiklenmez.
  Future<_QuoteResult> _freshQuote(String symbol) async {
    try {
      final Loaded<Quote?> q = await _repo.quote(symbol);
      if (q.fromCache) return const _QuoteResult(null, failed: true);
      return _QuoteResult(q.data);
    } catch (_) {
      return const _QuoteResult(null, failed: true);
    }
  }

  Future<void> _persistAlerts() async {
    if (!_loaded) return;
    try {
      await LocalCache.db.put(
        _alertsKey,
        _alerts.map((a) => a.toJson()).toList(),
      );
    } catch (_) {}
  }

  Future<void> _persistEvents() async {
    if (!_loaded) return;
    try {
      await LocalCache.db.put(
        _eventsKey,
        _events.map((e) => e.toJson()).toList(),
      );
    } catch (_) {}
  }
}

class _QuoteResult {
  final Quote? quote;

  /// Ağ/sunucu hatası yüzünden fiyat alınamadı.
  final bool failed;

  const _QuoteResult(this.quote, {this.failed = false});
}
