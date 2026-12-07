import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/finance_repository.dart';
import '../models/models.dart';
import '../models/price_alert.dart';
import '../services/price_alert_service.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/price_alert_sheet.dart';
import '../widgets/price_chart.dart';
import 'news_detail_screen.dart';
import 'trade_screen.dart';

/// Hisse Detay: son fiyat, fiyat grafiği, eldeki adet,
/// hisseyle ilgili haberler ve yapay zekâ yorumları.
class StockDetailScreen extends StatefulWidget {
  final String symbol;
  final String? companyName;

  const StockDetailScreen({super.key, required this.symbol, this.companyName});

  @override
  State<StockDetailScreen> createState() => _StockDetailScreenState();
}

class _StockDetailScreenState extends State<StockDetailScreen> {
  final FinanceRepository _repo = FinanceRepository.instance;

  Loaded<Quote?>? _quote;
  Loaded<PriceHistory>? _history;
  Loaded<List<NewsItem>>? _news;
  final Map<String, NewsAnalysis?> _analyses = {};
  int? _ownedQuantity;
  String? _error;
  bool _loading = true;
  bool _loadingChart = false;
  String _selectedRange = '1mo';
  bool _candlestick = false;
  Timer? _autoRefreshTimer;

  @override
  void initState() {
    super.initState();
    AppEvents.portfolioChanged.addListener(_loadPosition);
    PriceAlertService.instance.addListener(_onAlertsChanged);
    _load();
    // Her 1 dakikada bir son fiyat, haber ve AI yorumlarını sessizce yenile.
    _autoRefreshTimer = Timer.periodic(
      const Duration(seconds: 60),
      (_) => _refreshSilently(),
    );
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    AppEvents.portfolioChanged.removeListener(_loadPosition);
    PriceAlertService.instance.removeListener(_onAlertsChanged);
    super.dispose();
  }

  bool _refreshing = false;

  Future<void> _refreshSilently() async {
    if (!mounted || _refreshing) return;
    _refreshing = true;
    try {
      await Future.wait([_loadPrices(), _loadNews(), _loadPosition()]);
    } finally {
      _refreshing = false;
    }
  }

  void _onAlertsChanged() {
    if (mounted) setState(() {});
  }

  void _openAlert() => showPriceAlertSheet(
    context,
    symbol: widget.symbol,
    currentPrice: _quote?.data?.price,
  );

  Widget _buildAlertButton() {
    final PriceAlert? alert = PriceAlertService.instance.alertFor(
      widget.symbol,
    );
    final bool active = alert?.isWatching ?? false;
    return InkWell(
      onTap: _openAlert,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: active ? AppColors.warning.withValues(alpha: 0.15) : AppColors.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: active ? AppColors.warning : AppColors.border,
          ),
        ),
        child: Icon(
          active
              ? Icons.notifications_active_rounded
              : Icons.add_alert_outlined,
          color: active ? AppColors.warning : AppColors.textPrimary,
          size: 22,
        ),
      ),
    );
  }

  Widget _buildAlertSummary() {
    final PriceAlert? alert = PriceAlertService.instance.alertFor(
      widget.symbol,
    );
    if (alert == null) return const SizedBox.shrink();
    final List<String> parts = [
      if (alert.upper != null)
        'Üst ${formatMoney(alert.upper)}${alert.upperHitAt != null ? ' ✓' : ''}',
      if (alert.lower != null)
        'Alt ${formatMoney(alert.lower)}${alert.lowerHitAt != null ? ' ✓' : ''}',
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: InkWell(
        onTap: _openAlert,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.warning.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: AppColors.warning.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.notifications_active_outlined,
                color: AppColors.warning,
                size: 18,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${alert.enabled ? 'Fiyat alarmı' : 'Alarm kapalı'}: ${parts.join(' · ')}',
                  style: TextStyle(color: AppColors.textPrimary, fontSize: 13),
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: AppColors.muted,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    await Future.wait([
      _loadPrices(),
      _loadNews(),
      _loadPosition(),
    ]);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadPrices() async {
    try {
      final results = await Future.wait([
        _repo.quote(widget.symbol),
        _repo.history(widget.symbol, range: _selectedRange),
      ]);
      if (!mounted) return;
      setState(() {
        _quote = results[0] as Loaded<Quote?>;
        _history = results[1] as Loaded<PriceHistory>;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  Future<void> _changeRange(String range) async {
    if (_selectedRange == range) return;
    setState(() {
      _selectedRange = range;
      _loadingChart = true;
    });
    try {
      final Loaded<PriceHistory> h = await _repo.history(
        widget.symbol,
        range: range,
      );
      if (mounted && _selectedRange == range) {
        setState(() => _history = h);
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingChart = false);
    }
  }

  Future<void> _loadNews() async {
    try {
      final Loaded<List<NewsItem>> news = await _repo.news(
        symbol: widget.symbol,
        limit: 5,
      );
      if (!mounted) return;
      setState(() => _news = news);
      final List<NewsAnalysis?> analyses = await Future.wait(
        news.data.map((n) => _repo.analysis(n.newsId)),
      );
      if (!mounted) return;
      setState(() {
        for (int i = 0; i < news.data.length; i++) {
          _analyses[news.data[i].newsId] = analyses[i];
        }
      });
    } catch (_) {
      if (!mounted || _news != null) return;
      setState(() => _news = const Loaded<List<NewsItem>>([]));
    }
  }

  Future<void> _loadPosition() async {
    try {
      final Loaded<Valuation> v = await _repo.valuation();
      if (!mounted) return;
      setState(() => _ownedQuantity = v.data.quantityOf(widget.symbol));
    } catch (_) {
      // Pozisyon bilgisi olmadan da ekran çalışır.
    }
  }

  bool get _offline =>
      (_quote?.fromCache ?? false) ||
      (_history?.fromCache ?? false) ||
      (_news?.fromCache ?? false);

  Future<void> _openTrade(bool isBuy) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TradeScreen(
          initialSymbol: widget.symbol,
          initialIsBuy: isBuy,
        ),
      ),
    );
    _loadPrices();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: RefreshIndicator(
          color: AppColors.accent,
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              ScreenHeader(
                title: widget.symbol,
                leading: const BackSquareButton(),
                trailing: _buildAlertButton(),
              ),
              if ((widget.companyName ?? '').isNotEmpty) ...[
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.only(left: 56),
                  child: Text(
                    widget.companyName!,
                    style: TextStyle(color: AppColors.muted, fontSize: 13),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              if (_offline)
                OfflineBanner(
                  cachedAt: _quote?.cachedAt ?? _history?.cachedAt,
                ),
              _buildPriceCard(),
              _buildAlertSummary(),
              const SizedBox(height: 16),
              _buildTradeButtons(),
              const SizedBox(height: 28),
              const SectionTitle('Haberler ve AI Yorumları'),
              const SizedBox(height: 6),
              Text(
                'Yorumlar yapay zekâ tarafından üretilir ve yatırım tavsiyesi değildir.',
                style: TextStyle(color: AppColors.subtle, fontSize: 12),
              ),
              const SizedBox(height: 14),
              ..._buildNews(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPriceCard() {
    if (_quote == null && _loading) return const LoadingBox(height: 300);
    if (_quote == null) {
      return ErrorBox(
        message: _error ?? 'Fiyat bilgisi alınamadı.',
        onRetry: _load,
      );
    }
    final Quote? quote = _quote!.data;
    final PriceHistory? history = _history?.data;
    final double? change = history?.changePercent ?? quote?.changePercent;
    final PriceTrend trend = change != null
        ? (change > 0.0001
            ? PriceTrend.up
            : change < -0.0001
                ? PriceTrend.down
                : PriceTrend.neutral)
        : (quote?.trend ?? PriceTrend.neutral);
    final Color trendColor = priceTrendColor(trend);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [AppColors.cardBlue, AppColors.cardDark],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.borderBlue),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Güncel fiyat',
            style: TextStyle(color: AppColors.muted, fontSize: 13),
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              StockPriceText(
                quote: quote,
                trendOverride: trend,
                fontSize: 30,
                iconSize: 26,
                fallbackText: 'Fiyat yok',
              ),
              const SizedBox(width: 12),
              if (change != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Text(
                    formatPercent(change),
                    style: TextStyle(
                      color: trendColor,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            quote == null
                ? 'Bu hisse için henüz fiyat kaydı yok.'
                : '${formatDateTime(quote.asOf)} · ${quote.provider}${quote.isDelayed ? ' · gecikmeli' : ''}',
            style: TextStyle(
              color: quote?.isDelayed ?? false
                  ? AppColors.warning
                  : AppColors.subtle,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              ...[
                ('1d', '1G'),
                ('5d', '5G'),
                ('1mo', '1A'),
                ('1y', '1Y'),
              ].map((entry) {
                final bool active = _selectedRange == entry.$1;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: InkWell(
                    onTap: () => _changeRange(entry.$1),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: active ? AppColors.accent : AppColors.chip,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        entry.$2,
                        style: TextStyle(
                          color: active ? Colors.white : AppColors.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                );
              }),
              const Spacer(),
              Container(
                decoration: BoxDecoration(
                  color: AppColors.chip,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Çizgi Grafik',
                      constraints: const BoxConstraints(
                        minWidth: 34,
                        minHeight: 32,
                      ),
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.show_chart_rounded,
                        size: 18,
                        color: !_candlestick
                            ? AppColors.accent
                            : AppColors.muted,
                      ),
                      onPressed: () => setState(() => _candlestick = false),
                    ),
                    IconButton(
                      tooltip: 'Mum Grafik',
                      constraints: const BoxConstraints(
                        minWidth: 34,
                        minHeight: 32,
                      ),
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.candlestick_chart_rounded,
                        size: 18,
                        color: _candlestick
                            ? AppColors.accent
                            : AppColors.muted,
                      ),
                      onPressed: () => setState(() => _candlestick = true),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (_loadingChart)
            const LoadingBox(height: 190)
          else if (history != null)
            PriceChart(points: history.points, candlestick: _candlestick)
          else
            const LoadingBox(height: 190),
          if (_ownedQuantity != null) ...[
            const SizedBox(height: 16),
            Divider(color: AppColors.border, height: 1),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Portföyünüzde',
                  style: TextStyle(color: AppColors.muted, fontSize: 13),
                ),
                Text(
                  '$_ownedQuantity adet',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTradeButtons() {
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 50,
            child: ElevatedButton.icon(
              onPressed: () => _openTrade(true),
              icon: const Icon(Icons.add_chart_rounded, size: 20),
              label: const Text(
                'Al',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: SizedBox(
            height: 50,
            child: OutlinedButton.icon(
              onPressed: (_ownedQuantity ?? 0) > 0
                  ? () => _openTrade(false)
                  : null,
              icon: const Icon(Icons.sell_outlined, size: 20),
              label: const Text(
                'Sat',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              style: OutlinedButton.styleFrom(
                backgroundColor: (_ownedQuantity ?? 0) > 0
                    ? AppColors.negative.withValues(alpha: 0.14)
                    : AppColors.chip,
                foregroundColor: AppColors.negative,
                disabledForegroundColor: AppColors.muted,
                side: BorderSide(
                  color: (_ownedQuantity ?? 0) > 0
                      ? AppColors.negative
                      : AppColors.border,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildNews() {
    if (_news == null) return const [LoadingBox(height: 120)];
    if (_news!.data.isEmpty) {
      return const [
        EmptyBox(
          message: 'Bu hisseyle ilgili henüz haber yok.',
          icon: Icons.newspaper_rounded,
        ),
      ];
    }
    final List<Widget> cards = [];
    for (final NewsItem item in _news!.data) {
      cards.add(_buildNewsCard(item));
      cards.add(const SizedBox(height: 12));
    }
    return cards;
  }

  Widget _buildNewsCard(NewsItem item) {
    final bool loaded = _analyses.containsKey(item.newsId);
    final NewsAnalysis? analysis = _analyses[item.newsId];
    final AnalysisImpact? impact = analysis?.impactFor(widget.symbol);

    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => NewsDetailScreen(
            item: item,
            analysis: loaded ? analysis : null,
          ),
        ),
      ),
      child: Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${item.source.toUpperCase()} · ${formatShortTime(item.publishedAt)}',
            style: const TextStyle(
              color: AppColors.accent,
              fontSize: 11,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            item.title,
            style: TextStyle(
color: AppColors.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (item.summary.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              item.summary,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppColors.muted, fontSize: 13),
            ),
          ],
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.border),
            ),
            child: _buildAnalysisBody(loaded, analysis, impact),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildAnalysisBody(
    bool loaded,
    NewsAnalysis? analysis,
    AnalysisImpact? impact,
  ) {
    if (!loaded) {
      return Text(
        'AI yorumu yükleniyor...',
        style: TextStyle(color: AppColors.muted, fontSize: 13),
      );
    }
    if (analysis == null || !analysis.isCompleted) {
      return Row(
        children: [
          Icon(Icons.hourglass_empty_rounded, color: AppColors.muted, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Bu haber için AI yorumu henüz hazır değil.',
              style: TextStyle(color: AppColors.muted, fontSize: 13),
            ),
          ),
        ],
      );
    }
    final style = impact == null ? null : impactStyle(impact.direction);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              analysis.isRuleBased
                  ? Icons.notes_rounded
                  : Icons.auto_awesome_rounded,
              color: analysis.isRuleBased ? AppColors.muted : AppColors.accent,
              size: 16,
            ),
            const SizedBox(width: 6),
            Text(
              analysis.isRuleBased ? 'Otomatik özet' : 'AI yorumu',
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Spacer(),
            if (style != null)
              Pill(text: style.label, color: style.color, icon: style.icon),
          ],
        ),
        if (analysis.summary != null) ...[
          const SizedBox(height: 10),
          Text(
            analysis.summary!,
            style: TextStyle(color: AppColors.muted, fontSize: 13),
          ),
        ],
        if (impact != null && impact.reason.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '${impact.symbol}: ${impact.reason}',
            style: TextStyle(color: AppColors.textPrimary, fontSize: 13),
          ),
          // Kural tabanlı özette güven puanı anlamlı değildir.
          if (!analysis.isRuleBased) ...[
            const SizedBox(height: 6),
            Text(
              'Güven: %${(impact.confidence * 100).round()}',
              style: TextStyle(color: AppColors.subtle, fontSize: 12),
            ),
          ],
        ],
      ],
    );
  }
}
