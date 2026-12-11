import '../utils/format.dart';

/// Backend (FastAPI) yanıtlarının Dart karşılıkları.
/// Alan adları contracts/ altındaki JSON sözleşmeleriyle aynıdır.

Map<String, dynamic> _map(dynamic json) =>
    Map<String, dynamic>.from(json as Map);

List<dynamic> _list(dynamic json) => (json as List?) ?? const [];

class UserProfile {
  final int id;
  final String fullName;
  final String email;
  final int? walletNumber;

  const UserProfile({
    required this.id,
    required this.fullName,
    required this.email,
    this.walletNumber,
  });

  /// API cüzdanı "wallet:1" biçiminde bekler.
  String? get walletId => walletNumber == null ? null : 'wallet:$walletNumber';

  String get firstName => fullName.trim().split(RegExp(r'\s+')).first;

  factory UserProfile.fromJson(dynamic json) {
    final m = _map(json);
    return UserProfile(
      id: (m['id'] as num).toInt(),
      fullName: (m['full_name'] ?? '').toString(),
      email: (m['email'] ?? '').toString(),
      walletNumber: (m['wallet_id'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'full_name': fullName,
    'email': email,
    'wallet_id': walletNumber,
  };
}

class Stock {
  final String symbol;
  final String companyName;
  final String market;
  final bool isActive;

  const Stock({
    required this.symbol,
    required this.companyName,
    required this.market,
    required this.isActive,
  });

  factory Stock.fromJson(dynamic json) {
    final m = _map(json);
    return Stock(
      symbol: m['symbol'].toString(),
      companyName: (m['company_name'] ?? '').toString(),
      market: (m['market'] ?? 'BIST').toString(),
      isActive: m['is_active'] != false,
    );
  }
}

enum PriceTrend { up, down, neutral }

class Quote {
  final String symbol;
  final double price;
  final double open;
  final double high;
  final double low;
  final double close;
  final double? previousPrice;
  final double? changePercent;
  final String? direction;
  final String currency;
  final DateTime? asOf;
  final String provider;
  final bool isDelayed;

  const Quote({
    required this.symbol,
    required this.price,
    double? open,
    double? high,
    double? low,
    double? close,
    this.previousPrice,
    this.changePercent,
    this.direction,
    required this.currency,
    required this.asOf,
    required this.provider,
    required this.isDelayed,
  }) : open = open ?? price,
       high = high ?? price,
       low = low ?? price,
       close = close ?? price;

  PriceTrend get trend {
    final String? dir = direction?.toLowerCase();
    if (dir == 'up') return PriceTrend.up;
    if (dir == 'down') return PriceTrend.down;
    if (dir == 'neutral') return PriceTrend.neutral;
    if (changePercent != null) {
      if (changePercent! > 0.0001) return PriceTrend.up;
      if (changePercent! < -0.0001) return PriceTrend.down;
      return PriceTrend.neutral;
    }
    if (previousPrice != null && previousPrice! > 0) {
      if (price > previousPrice!) return PriceTrend.up;
      if (price < previousPrice!) return PriceTrend.down;
      return PriceTrend.neutral;
    }
    if (close > open) return PriceTrend.up;
    if (close < open) return PriceTrend.down;
    return PriceTrend.neutral;
  }

  factory Quote.fromJson(dynamic json) {
    final m = _map(json);
    final double p = parseNum(m['price']) ?? parseNum(m['close']) ?? 0;
    return Quote(
      symbol: m['symbol'].toString(),
      price: p,
      open: parseNum(m['open']) ?? p,
      high: parseNum(m['high']) ?? p,
      low: parseNum(m['low']) ?? p,
      close: parseNum(m['close']) ?? p,
      previousPrice: parseNum(m['previous_price']),
      changePercent: parseNum(m['change_percent']),
      direction: m['direction']?.toString(),
      currency: (m['currency'] ?? 'TRY').toString(),
      asOf: parseDate(m['as_of']),
      provider: (m['provider'] ?? '').toString(),
      isDelayed: m['is_delayed'] == true,
    );
  }
}

class ActiveSession {
  final String sessionId;
  final String deviceName;
  final String ipAddress;
  final DateTime? createdAt;
  final DateTime? lastSeenAt;
  final bool isCurrent;

  const ActiveSession({
    required this.sessionId,
    required this.deviceName,
    required this.ipAddress,
    required this.createdAt,
    required this.lastSeenAt,
    required this.isCurrent,
  });

  factory ActiveSession.fromJson(dynamic json) {
    final m = _map(json);
    return ActiveSession(
      sessionId: (m['session_id'] ?? '').toString(),
      deviceName: (m['device_name'] ?? 'Bilinmeyen Cihaz').toString(),
      ipAddress: (m['ip_address'] ?? '').toString(),
      createdAt: parseDate(m['created_at']),
      lastSeenAt: parseDate(m['last_seen_at']),
      isCurrent: m['is_current'] == true,
    );
  }
}

class LimitOrder {
  final int orderId;
  final String symbol;
  final String side;
  final String orderType;
  final int quantity;
  final double triggerPrice;
  final String status;
  final double? executedPrice;
  final String? errorMessage;
  final DateTime? createdAt;
  final DateTime? executedAt;

  const LimitOrder({
    required this.orderId,
    required this.symbol,
    required this.side,
    required this.orderType,
    required this.quantity,
    required this.triggerPrice,
    required this.status,
    required this.executedPrice,
    required this.errorMessage,
    required this.createdAt,
    required this.executedAt,
  });

  bool get isBuy => side.toUpperCase() == 'BUY';
  bool get isPending => status.toUpperCase() == 'PENDING';

  String get typeLabel {
    switch (orderType) {
      case 'LIMIT_BUY':
        return 'Limit Alım';
      case 'TAKE_PROFIT_SELL':
        return 'Kâr Al (Limit Satış)';
      case 'STOP_LOSS_SELL':
        return 'Zarar Durdur (Stop-Loss)';
      default:
        return orderType;
    }
  }

  factory LimitOrder.fromJson(dynamic json) {
    final m = _map(json);
    return LimitOrder(
      orderId: (m['order_id'] as num).toInt(),
      symbol: (m['symbol'] ?? '').toString(),
      side: (m['side'] ?? '').toString(),
      orderType: (m['order_type'] ?? '').toString(),
      quantity: (m['quantity'] as num).toInt(),
      triggerPrice: parseNum(m['trigger_price']) ?? 0,
      status: (m['status'] ?? 'PENDING').toString(),
      executedPrice: parseNum(m['executed_price']),
      errorMessage: m['error_message']?.toString(),
      createdAt: parseDate(m['created_at']),
      executedAt: parseDate(m['executed_at']),
    );
  }
}

class TradeAutomation {
  final int automationId;
  final String symbol;
  final int quantity;
  final double? buyPrice;
  final double? sellPrice;
  final double? stopLossPrice;
  final bool repeatCycle;
  final String status;
  final double? lastBuyPrice;
  final double? lastSellPrice;
  final int cyclesCompleted;
  final String? errorMessage;
  final DateTime? createdAt;

  const TradeAutomation({
    required this.automationId,
    required this.symbol,
    required this.quantity,
    required this.buyPrice,
    required this.sellPrice,
    required this.stopLossPrice,
    required this.repeatCycle,
    required this.status,
    required this.lastBuyPrice,
    required this.lastSellPrice,
    required this.cyclesCompleted,
    required this.errorMessage,
    required this.createdAt,
  });

  bool get isActive =>
      status == 'WAITING_BUY' || status == 'WAITING_SELL';

  String get statusLabel {
    switch (status) {
      case 'WAITING_BUY':
        return 'Alım Bekliyor';
      case 'WAITING_SELL':
        return 'Satım Bekliyor';
      case 'COMPLETED':
        return 'Tamamlandı';
      case 'CANCELLED':
        return 'İptal';
      case 'FAILED':
        return 'Başarısız';
      default:
        return status;
    }
  }

  factory TradeAutomation.fromJson(dynamic json) {
    final m = _map(json);
    return TradeAutomation(
      automationId: (m['automation_id'] as num).toInt(),
      symbol: (m['symbol'] ?? '').toString(),
      quantity: (m['quantity'] as num).toInt(),
      buyPrice: parseNum(m['buy_price']),
      sellPrice: parseNum(m['sell_price']),
      stopLossPrice: parseNum(m['stop_loss_price']),
      repeatCycle: m['repeat_cycle'] == true,
      status: (m['status'] ?? 'WAITING_BUY').toString(),
      lastBuyPrice: parseNum(m['last_buy_price']),
      lastSellPrice: parseNum(m['last_sell_price']),
      cyclesCompleted: (m['cycles_completed'] as num?)?.toInt() ?? 0,
      errorMessage: m['error_message']?.toString(),
      createdAt: parseDate(m['created_at']),
    );
  }
}

class PriceHistory {
  final String symbol;
  final List<Quote> points;

  const PriceHistory({required this.symbol, required this.points});

  /// İlk ve son fiyata göre yüzde değişim.
  double? get changePercent {
    if (points.length < 2 || points.first.price == 0) return null;
    return (points.last.price - points.first.price) / points.first.price * 100;
  }

  factory PriceHistory.fromJson(dynamic json) {
    final m = _map(json);
    return PriceHistory(
      symbol: m['symbol'].toString(),
      points: _list(m['history']).map(Quote.fromJson).toList(),
    );
  }
}

class NewsItem {
  final String newsId;
  final String source;
  final String title;
  final String summary;
  final String url;
  final DateTime? publishedAt;
  final List<String> symbols;

  const NewsItem({
    required this.newsId,
    required this.source,
    required this.title,
    required this.summary,
    required this.url,
    required this.publishedAt,
    required this.symbols,
  });

  factory NewsItem.fromJson(dynamic json) {
    final m = _map(json);
    return NewsItem(
      newsId: m['news_id'].toString(),
      source: (m['source'] ?? '').toString(),
      title: (m['title'] ?? '').toString(),
      summary: (m['summary'] ?? '').toString(),
      url: (m['url'] ?? '').toString(),
      publishedAt: parseDate(m['published_at']),
      symbols: _list(m['symbols']).map((e) => e.toString()).toList(),
    );
  }
}

class AnalysisImpact {
  final String symbol;

  /// positive | negative | neutral | uncertain
  final String direction;
  final double confidence;
  final String reason;

  const AnalysisImpact({
    required this.symbol,
    required this.direction,
    required this.confidence,
    required this.reason,
  });

  factory AnalysisImpact.fromJson(dynamic json) {
    final m = _map(json);
    return AnalysisImpact(
      symbol: m['symbol'].toString(),
      direction: (m['direction'] ?? 'uncertain').toString(),
      confidence: parseNum(m['confidence']) ?? 0,
      reason: (m['reason'] ?? '').toString(),
    );
  }
}

class NewsAnalysis {
  final String newsId;

  /// completed ya da backend'deki iş durumu (pending, processing, failed...)
  final String status;
  final String? summary;
  final List<AnalysisImpact> impacts;

  /// Analizi üreten model (ör. "llama-3.3-70b-versatile" veya "kural-filtresi").
  final String? model;
  final String? disclaimer;

  const NewsAnalysis({
    required this.newsId,
    required this.status,
    required this.summary,
    required this.impacts,
    this.model,
    this.disclaimer,
  });

  bool get isCompleted => status == 'completed';

  /// AI modeli çağrılmadan, ilgi filtresi kurallarıyla yazılmış özet.
  /// Bunlar gerçek yapay zekâ yorumu olarak gösterilmez.
  bool get isRuleBased => model == ruleBasedModel;

  static const String ruleBasedModel = 'kural-filtresi';

  AnalysisImpact? impactFor(String symbol) {
    for (final i in impacts) {
      if (i.symbol == symbol) return i;
    }
    return impacts.isEmpty ? null : impacts.first;
  }

  factory NewsAnalysis.fromJson(dynamic json) {
    final m = _map(json);
    final analysis = m['analysis'];
    if (analysis == null) {
      return NewsAnalysis(
        newsId: m['news_id'].toString(),
        status: (m['status'] ?? 'pending').toString(),
        summary: null,
        impacts: const [],
      );
    }
    final a = _map(analysis);
    return NewsAnalysis(
      newsId: m['news_id'].toString(),
      status: (m['status'] ?? 'completed').toString(),
      summary: a['summary']?.toString(),
      impacts: _list(a['impacts']).map(AnalysisImpact.fromJson).toList(),
      model: a['model']?.toString(),
      disclaimer: a['disclaimer']?.toString(),
    );
  }
}

class ValuedPosition {
  final String symbol;
  final int quantity;
  final double averageCost;
  final double? costBasis;
  final double? lastPrice;
  final double? marketValue;
  final double? unrealizedPnl;
  final double? unrealizedPnlPercent;

  /// current | stale | test | missing | invalid | currency_mismatch
  final String priceStatus;

  const ValuedPosition({
    required this.symbol,
    required this.quantity,
    required this.averageCost,
    required this.costBasis,
    required this.lastPrice,
    required this.marketValue,
    required this.unrealizedPnl,
    required this.unrealizedPnlPercent,
    required this.priceStatus,
  });

  factory ValuedPosition.fromJson(dynamic json) {
    final m = _map(json);
    return ValuedPosition(
      symbol: m['symbol'].toString(),
      quantity: (m['quantity'] as num).toInt(),
      averageCost: parseNum(m['average_cost']) ?? 0,
      costBasis: parseNum(m['cost_basis']),
      lastPrice: parseNum(m['last_price']),
      marketValue: parseNum(m['market_value']),
      unrealizedPnl: parseNum(m['unrealized_pnl']),
      unrealizedPnlPercent: parseNum(m['unrealized_pnl_percent']),
      priceStatus: (m['price_status'] ?? 'missing').toString(),
    );
  }
}

/// GET /api/v1/wallets/{id}/valuation
class Valuation {
  final String walletId;
  final String currency;
  final double cashBalance;
  final double realizedPnl;
  final double positionsCost;
  final double? portfolioValue;
  final double? unrealizedPnl;
  final double? unrealizedPnlPercent;
  final bool isComplete;
  final bool isCurrent;
  final List<ValuedPosition> positions;
  final List<String> warnings;

  const Valuation({
    required this.walletId,
    required this.currency,
    required this.cashBalance,
    required this.realizedPnl,
    required this.positionsCost,
    required this.portfolioValue,
    required this.unrealizedPnl,
    required this.unrealizedPnlPercent,
    required this.isComplete,
    required this.isCurrent,
    required this.positions,
    required this.warnings,
  });

  /// Toplam değer hesaplanamazsa en azından nakit + maliyet gösterilir.
  double get displayTotal =>
      portfolioValue ?? (cashBalance + positionsCost);

  int quantityOf(String symbol) {
    for (final p in positions) {
      if (p.symbol == symbol) return p.quantity;
    }
    return 0;
  }

  factory Valuation.fromJson(dynamic json) {
    final m = _map(json);
    return Valuation(
      walletId: m['wallet_id'].toString(),
      currency: (m['currency'] ?? 'TRY').toString(),
      cashBalance: parseNum(m['cash_balance']) ?? 0,
      realizedPnl: parseNum(m['realized_pnl']) ?? 0,
      positionsCost: parseNum(m['positions_cost']) ?? 0,
      portfolioValue: parseNum(m['portfolio_value']),
      unrealizedPnl: parseNum(m['unrealized_pnl']),
      unrealizedPnlPercent: parseNum(m['unrealized_pnl_percent']),
      isComplete: m['valuation_complete'] == true,
      isCurrent: m['valuation_is_current'] == true,
      positions: _list(m['positions']).map(ValuedPosition.fromJson).toList(),
      warnings: _list(m['warnings']).map((e) => e.toString()).toList(),
    );
  }
}

class Trade {
  final String tradeId;
  final String symbol;

  /// buy | sell
  final String side;
  final int quantity;
  final double executionPrice;
  final double grossAmount;
  final double? realizedPnl;
  final DateTime? executedAt;

  const Trade({
    required this.tradeId,
    required this.symbol,
    required this.side,
    required this.quantity,
    required this.executionPrice,
    required this.grossAmount,
    required this.realizedPnl,
    required this.executedAt,
  });

  bool get isBuy => side == 'buy';

  factory Trade.fromJson(dynamic json) {
    final m = _map(json);
    return Trade(
      tradeId: m['trade_id'].toString(),
      symbol: m['symbol'].toString(),
      side: (m['side'] ?? 'buy').toString(),
      quantity: (m['quantity'] as num).toInt(),
      executionPrice: parseNum(m['execution_price']) ?? 0,
      grossAmount: parseNum(m['gross_amount']) ?? 0,
      realizedPnl: parseNum(m['realized_pnl']),
      executedAt: parseDate(m['executed_at']),
    );
  }
}

/// GET /api/v1/stocks/{symbol}/chart-commentary
class ChartCommentary {
  final String symbol;
  final String companyName;
  final String asOf;
  final String commentary;
  final List<String> facts;

  /// "model" | "sablon"
  final String source;
  final String? model;
  final String disclaimer;

  const ChartCommentary({
    required this.symbol,
    required this.companyName,
    required this.asOf,
    required this.commentary,
    required this.facts,
    required this.source,
    this.model,
    required this.disclaimer,
  });

  bool get isAiModel => source == 'model';

  factory ChartCommentary.fromJson(dynamic json) {
    final m = _map(json);
    return ChartCommentary(
      symbol: (m['symbol'] ?? '').toString(),
      companyName: (m['company_name'] ?? '').toString(),
      asOf: (m['as_of'] ?? '').toString(),
      commentary: (m['commentary'] ?? '').toString(),
      facts: _list(m['facts']).map((e) => e.toString()).toList(),
      source: (m['source'] ?? 'sablon').toString(),
      model: m['model']?.toString(),
      disclaimer: (m['disclaimer'] ??
              'Yatırım tavsiyesi değildir. Grafik göstergelerinin mevcut durumunu anlatan bilgilendirme amaçlı otomatik yorumdur.')
          .toString(),
    );
  }
}
