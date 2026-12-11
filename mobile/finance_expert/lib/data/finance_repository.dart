import 'package:uuid/uuid.dart';

import '../models/models.dart';
import '../services/api_client.dart';
import '../services/auth_service.dart';
import 'local_cache.dart';

/// Ekranın gösterdiği veri ve nereden geldiği.
class Loaded<T> {
  final T data;

  /// true: internet yoktu, veri Drift önbelleğinden geldi.
  final bool fromCache;
  final DateTime? cachedAt;

  const Loaded(this.data, {this.fromCache = false, this.cachedAt});
}

/// Ekranların kullandığı tek veri kaynağı.
///
/// Önce API denenir; başarılı yanıt önbelleğe yazılır. Sunucuya
/// ulaşılamazsa son kaydedilen yanıt gösterilir (offline-first).
class FinanceRepository {
  FinanceRepository._();

  static final FinanceRepository instance = FinanceRepository._();

  final ApiClient _api = ApiClient.instance;
  LocalCacheStore get _cache => LocalCache.db;

  Future<Loaded<T>> _load<T>(
    String cacheKey,
    Future<dynamic> Function() fetch,
    T Function(dynamic json) parse,
  ) async {
    try {
      final dynamic json = await fetch();
      final T data = _parseOrThrow(json, parse);
      try {
        await _cache.put(cacheKey, json);
      } catch (_) {
        // Önbellek hatası ekranı bozmasın.
      }
      return Loaded(data);
    } on ApiException catch (e) {
      if (!e.canUseCache) rethrow;
      CachedPayload? cached;
      try {
        cached = await _cache.read(cacheKey);
      } catch (_) {
        cached = null;
      }
      if (cached == null) rethrow;
      try {
        return Loaded(
          parse(cached.payload),
          fromCache: true,
          cachedAt: cached.updatedAt,
        );
      } catch (_) {
        // Eski sürümden kalan, artık okunamayan önbellek kaydı.
        throw e;
      }
    }
  }

  /// Yanıt beklenen biçimde değilse ekrana TypeError yerine
  /// anlaşılır bir hata gider; bozuk yanıt önbelleğe yazılmaz.
  T _parseOrThrow<T>(dynamic json, T Function(dynamic json) parse) {
    try {
      return parse(json);
    } catch (_) {
      throw ApiException(
        'Sunucudan beklenmeyen bir yanıt alındı.',
        isBadResponse: true,
      );
    }
  }

  String get _walletId {
    final String? id = AuthService.instance.currentUser?.walletId;
    if (id == null) {
      throw ApiException('Bu hesaba bağlı bir cüzdan bulunamadı.');
    }
    return id;
  }

  // ---------------- Piyasa ----------------

  /// GET /api/v1/stocks
  Future<Loaded<List<Stock>>> stocks() => _load(
    'stocks',
    () => _api.get('/api/v1/stocks'),
    (json) => ((json as Map)['stocks'] as List).map(Stock.fromJson).toList(),
  );

  /// GET /api/v1/stocks/{symbol}/quote — fiyat yoksa data null döner.
  Future<Loaded<Quote?>> quote(String symbol) async {
    try {
      return await _load<Quote?>(
        'quote:$symbol',
        () => _api.get('/api/v1/stocks/$symbol/quote'),
        Quote.fromJson,
      );
    } on ApiException catch (e) {
      if (e.statusCode == 404) return const Loaded<Quote?>(null);
      rethrow;
    }
  }

  /// Birden çok hissenin son fiyatı (önce tek toplu istek, olmazsa paralel tekil istekler).
  Future<Map<String, Quote?>> quotes(Iterable<String> symbols) async {
    final List<String> list = symbols.toList();
    if (list.isEmpty) return const {};
    try {
      final Loaded<List<Quote>> bulk = await _load<List<Quote>>(
        'quotes:all',
        () => _api.get('/api/v1/stocks/quotes'),
        (json) => ((json as Map)['quotes'] as List).map(Quote.fromJson).toList(),
      );
      final Map<String, Quote> bySymbol = {
        for (final Quote q in bulk.data) q.symbol: q,
      };
      if (bySymbol.isNotEmpty) {
        return {for (final String s in list) s: bySymbol[s]};
      }
    } catch (_) {
      // Eski backend veya geçici hata: tekil uçlara düş.
    }
    final List<Quote?> results = await Future.wait(
      list.map((s) async {
        try {
          return (await quote(s)).data;
        } catch (_) {
          return null;
        }
      }),
    );
    return {for (int i = 0; i < list.length; i++) list[i]: results[i]};
  }

  /// GET /api/v1/stocks/{symbol}/history
  Future<Loaded<PriceHistory>> history(
    String symbol, {
    int limit = 100,
    String? range,
  }) =>
      _load(
        'history:$symbol:${range ?? limit}',
        () => _api.get(
          '/api/v1/stocks/$symbol/history',
          query: {'limit': limit, 'range': ?range},
        ),
        PriceHistory.fromJson,
      );

  /// GET /api/v1/stocks/{symbol}/chart-commentary — AI grafik yorumu
  Future<ChartCommentary?> chartCommentary(
    String symbol, {
    bool forceRefresh = false,
  }) async {
    try {
      final dynamic json = await _api.get(
        '/api/v1/stocks/$symbol/chart-commentary',
        query: forceRefresh ? {'force_refresh': 'true'} : null,
      );
      return _parseOrThrow<ChartCommentary>(json, ChartCommentary.fromJson);
    } catch (_) {
      return null;
    }
  }

  /// POST /api/v1/users/send-verification-code
  Future<Map<String, dynamic>> sendEmailVerificationCode(String email) async {
    final dynamic json = await _api.post('/api/v1/users/send-verification-code', {
      'email': email.trim().toLowerCase(),
    });
    return Map<String, dynamic>.from(json as Map);
  }

  /// POST /api/v1/users/verify-email-code
  Future<bool> verifyEmailCode({
    required String email,
    required String code,
  }) async {
    final dynamic json = await _api.post('/api/v1/users/verify-email-code', {
      'email': email.trim().toLowerCase(),
      'code': code.trim(),
    });
    return (json is Map && json['verified'] == true);
  }

  // ---------------- Haber ve AI analizi ----------------

  /// GET /api/v1/news?symbol=...&limit=...
  Future<Loaded<List<NewsItem>>> news({String? symbol, int limit = 10}) =>
      _load(
        'news:${symbol ?? 'all'}:$limit',
        () => _api.get(
          '/api/v1/news',
          query: {'limit': limit, 'symbol': ?symbol},
        ),
        (json) =>
            ((json as Map)['items'] as List).map(NewsItem.fromJson).toList(),
      );

  /// GET /api/v1/news/{id}/analysis — analiz yoksa null döner.
  Future<NewsAnalysis?> analysis(String newsId) async {
    try {
      final Loaded<NewsAnalysis> loaded = await _load(
        'analysis:$newsId',
        () => _api.get(
          '/api/v1/news/${Uri.encodeComponent(newsId)}/analysis',
        ),
        NewsAnalysis.fromJson,
      );
      return loaded.data;
    } catch (_) {
      return null;
    }
  }

  // ---------------- Cüzdan ----------------

  /// GET /api/v1/wallets/{id}/valuation — nakit, pozisyonlar, kâr/zarar
  Future<Loaded<Valuation>> valuation() {
    final String walletId = _walletId;
    return _load(
      'valuation:$walletId',
      () => _api.get('/api/v1/wallets/$walletId/valuation'),
      Valuation.fromJson,
    );
  }

  /// GET /api/v1/wallets/{id}/trades
  Future<Loaded<List<Trade>>> trades({int limit = 20}) {
    final String walletId = _walletId;
    return _load(
      'trades:$walletId:$limit',
      () => _api.get(
        '/api/v1/wallets/$walletId/trades',
        query: {'limit': limit},
      ),
      (json) => ((json as Map)['items'] as List).map(Trade.fromJson).toList(),
    );
  }

  /// Sanal cüzdana bakiye ekler ve yeni nakit bakiyesini döndürür.
  Future<double> deposit(double amount) async {
    final dynamic json = await _api.post(
      '/api/v1/wallets/$_walletId/deposit',
      {'amount': amount.toStringAsFixed(2)},
    );
    return double.tryParse('${(json as Map)['cash_balance']}') ?? 0;
  }

  /// POST /api/v1/users/change-password
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    await _api.post('/api/v1/users/change-password', {
      'current_password': currentPassword,
      'new_password': newPassword,
    });
  }

  /// POST /api/v1/users/change-email
  Future<String> changeEmail({
    required String currentPassword,
    required String newEmail,
  }) async {
    final dynamic json = await _api.post('/api/v1/users/change-email', {
      'current_password': currentPassword,
      'new_email': newEmail.trim().toLowerCase(),
    });
    return (json is Map && json['email'] != null)
        ? json['email'].toString()
        : newEmail.trim().toLowerCase();
  }

  /// GET /api/v1/users/sessions
  Future<List<ActiveSession>> sessions() async {
    final dynamic json = await _api.get('/api/v1/users/sessions');
    final List<dynamic> items =
        (json is Map && json['sessions'] is List) ? json['sessions'] as List : const [];
    return items.map(ActiveSession.fromJson).toList();
  }

  /// POST /api/v1/users/sessions/logout-all
  Future<void> logoutAllSessions() async {
    await _api.post('/api/v1/users/sessions/logout-all', {});
  }

  /// DELETE /api/v1/users/sessions/{session_id}
  Future<void> revokeSession(String sessionId) async {
    await _api.delete('/api/v1/users/sessions/$sessionId');
  }

  /// GET /api/v1/wallets/{id}/limit-orders
  Future<List<LimitOrder>> limitOrders() async {
    final dynamic json = await _api.get('/api/v1/wallets/$_walletId/limit-orders');
    final List<dynamic> items =
        (json is Map && json['orders'] is List) ? json['orders'] as List : const [];
    return items.map(LimitOrder.fromJson).toList();
  }

  /// POST /api/v1/wallets/{id}/limit-orders
  Future<LimitOrder> createLimitOrder({
    required String symbol,
    required String side,
    required String orderType,
    required int quantity,
    required double triggerPrice,
  }) async {
    final dynamic json = await _api.post(
      '/api/v1/wallets/$_walletId/limit-orders',
      {
        'symbol': symbol,
        'side': side,
        'order_type': orderType,
        'quantity': quantity,
        'trigger_price': triggerPrice.toStringAsFixed(2),
      },
    );
    return _parseOrThrow(json, LimitOrder.fromJson);
  }

  /// DELETE /api/v1/wallets/{id}/limit-orders/{order_id}
  Future<void> cancelLimitOrder(int orderId) async {
    await _api.delete('/api/v1/wallets/$_walletId/limit-orders/$orderId');
  }

  /// GET /api/v1/wallets/{id}/automations
  Future<List<TradeAutomation>> automations() async {
    final dynamic json = await _api.get('/api/v1/wallets/$_walletId/automations');
    final List<dynamic> items =
        (json is Map && json['automations'] is List)
            ? json['automations'] as List
            : const [];
    return items.map(TradeAutomation.fromJson).toList();
  }

  /// POST /api/v1/wallets/{id}/automations
  Future<TradeAutomation> createAutomation({
    required String symbol,
    required int quantity,
    double? buyPrice,
    double? sellPrice,
    double? stopLossPrice,
    bool repeatCycle = false,
  }) async {
    final Map<String, dynamic> body = {
      'symbol': symbol,
      'quantity': quantity,
      'buy_price': buyPrice?.toStringAsFixed(2),
      'sell_price': sellPrice?.toStringAsFixed(2),
      'stop_loss_price': stopLossPrice?.toStringAsFixed(2),
      'repeat_cycle': repeatCycle,
    };
    final dynamic json = await _api.post(
      '/api/v1/wallets/$_walletId/automations',
      body,
    );
    return _parseOrThrow(json, TradeAutomation.fromJson);
  }

  /// DELETE /api/v1/wallets/{id}/automations/{automation_id}
  Future<void> cancelAutomation(int automationId) async {
    await _api.delete('/api/v1/wallets/$_walletId/automations/$automationId');
  }

  /// Yeni bir al/sat emri için tekrar gönderimde de aynı kalacak anahtar.
  static String newIdempotencyKey() => const Uuid().v4();

  /// POST /api/v1/wallets/{id}/trades — sanal alım/satım.
  ///
  /// [idempotencyKey] kullanıcı "Al/Sat"a bastığında bir kez üretilir.
  /// Bağlantı koparsa veya kayıt çakışırsa istek AYNI anahtarla en çok iki
  /// kez daha gönderilir; sunucu aynı anahtarlı emri ikinci kez işlemez,
  /// ilk sonucu döndürür. Böylece zaman aşımında çift işlem oluşmaz.
  Future<Trade> placeTrade({
    required String symbol,
    required bool isBuy,
    required int quantity,
    required String idempotencyKey,
  }) async {
    final Map<String, dynamic> body = {
      'schema_version': '1.0',
      'symbol': symbol,
      'side': isBuy ? 'buy' : 'sell',
      'quantity': quantity,
      'idempotency_key': idempotencyKey,
    };
    const List<Duration> delays = [
      Duration(milliseconds: 600),
      Duration(milliseconds: 1500),
    ];
    for (int attempt = 0; ; attempt++) {
      try {
        final dynamic json = await _api.post(
          '/api/v1/wallets/$_walletId/trades',
          body,
        );
        final Trade trade = _parseOrThrow<Trade>(json, Trade.fromJson);
        return trade;
      } on ApiException catch (e) {
        final bool retry =
            e.isTransient || e.code == 'TRADE_CONFLICT';
        if (!retry || attempt >= delays.length) {
          if (e.isNetworkError && e.outcomeUnknown) {
            throw ApiException(
              'Bağlantı koptu; emrin gerçekleşip gerçekleşmediği doğrulanamadı. '
              'Cüzdanınızı kontrol edin veya tekrar deneyin — tekrar denemek '
              'aynı emri ikinci kez gerçekleştirmez.',
              isNetworkError: true,
              outcomeUnknown: true,
            );
          }
          rethrow;
        }
        await Future<void>.delayed(delays[attempt]);
      }
    }
  }
}
