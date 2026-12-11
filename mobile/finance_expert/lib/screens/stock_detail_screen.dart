import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/finance_repository.dart';
import '../data/watchlist_store.dart';
import '../models/models.dart';
import '../models/price_alert.dart';
import '../services/chart_pattern_analyzer.dart';
import '../services/price_alert_service.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/price_alert_sheet.dart';
import '../widgets/price_chart.dart';
import 'automation_screen.dart';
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

class _StockDetailScreenState extends State<StockDetailScreen>
    with WidgetsBindingObserver {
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
  bool _showFormationOverlay = true;
  int _selectedFormationIndex = 0;
  ChartAnalysisResult? _chartAnalysis;
  ChartCommentary? _aiChartCommentary;
  bool _loadingAiChart = false;
  Timer? _autoRefreshTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppEvents.portfolioChanged.addListener(_loadPosition);
    PriceAlertService.instance.addListener(_onAlertsChanged);
    WatchlistStore.instance.load();
    _load();
    // Her 20 saniyede bir son fiyat, grafik, haber ve pozisyonu sessizce yenile.
    _autoRefreshTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _refreshSilently(),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshSilently();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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

  Widget _chartToolbarBtn({
    required String tooltip,
    required IconData icon,
    required bool active,
    required Color activeColor,
    Color? idleColor,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 32,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? activeColor.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 17,
            color: active ? activeColor : (idleColor ?? AppColors.muted),
          ),
        ),
      ),
    );
  }

  Widget _buildFavoriteButton() {
    return ValueListenableBuilder<Set<String>>(
      valueListenable: WatchlistStore.instance,
      builder: (context, favs, _) {
        final bool isFav = favs.contains(widget.symbol.toUpperCase());
        return InkWell(
          onTap: () async {
            final bool added =
                await WatchlistStore.instance.toggle(widget.symbol);
            if (!context.mounted) return;
            showAppSnack(
              context,
              added
                  ? '${widget.symbol} izleme listenize eklendi.'
                  : '${widget.symbol} izleme listenizden çıkarıldı.',
            );
          },
          borderRadius: BorderRadius.circular(14),
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: isFav
                  ? AppColors.warning.withValues(alpha: 0.15)
                  : AppColors.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isFav ? AppColors.warning : AppColors.border,
              ),
            ),
            child: Icon(
              isFav ? Icons.star_rounded : Icons.star_outline_rounded,
              color: isFav ? AppColors.warning : AppColors.textPrimary,
              size: 22,
            ),
          ),
        );
      },
    );
  }

  Widget _buildAiChartCommentaryCard() {
    final ChartCommentary? c = _aiChartCommentary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: c != null && c.isAiModel
              ? AppColors.accent.withValues(alpha: 0.4)
              : AppColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.auto_awesome_rounded,
                color: c != null && c.isAiModel
                    ? AppColors.accent
                    : AppColors.blue,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Yapay Zekâ Grafik Yorumu',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 15.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (c != null)
                Pill(
                  text: c.isAiModel ? 'AI' : 'Özet',
                  color: c.isAiModel ? AppColors.accent : AppColors.blue,
                ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Yorumu yenile',
                visualDensity: VisualDensity.compact,
                onPressed: _loadingAiChart
                    ? null
                    : () => _loadAiChartCommentary(force: true),
                icon: _loadingAiChart
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.accent,
                        ),
                      )
                    : Icon(
                        Icons.refresh_rounded,
                        color: AppColors.accent,
                        size: 19,
                      ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (c == null && _loadingAiChart)
            Text(
              'Grafik göstergeleri analiz ediliyor...',
              style: TextStyle(color: AppColors.muted, fontSize: 13),
            )
          else if (c == null)
            Text(
              'Bu hisse için grafik AI yorumu henüz oluşturulamadı.',
              style: TextStyle(color: AppColors.muted, fontSize: 13),
            )
          else ...[
            Text(
              c.commentary,
              style: TextStyle(
                color: AppColors.textBody,
                fontSize: 13.5,
                height: 1.55,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              c.disclaimer,
              style: TextStyle(
                color: AppColors.subtle,
                fontSize: 11,
                height: 1.4,
              ),
            ),
          ],
        ],
      ),
    );
  }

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
      _loadAiChartCommentary(),
    ]);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadAiChartCommentary({bool force = false}) async {
    if (_loadingAiChart) return;
    setState(() => _loadingAiChart = true);
    try {
      final ChartCommentary? c = await _repo.chartCommentary(
        widget.symbol,
        forceRefresh: force,
      );
      if (!mounted) return;
      if (c != null) setState(() => _aiChartCommentary = c);
    } finally {
      if (mounted) setState(() => _loadingAiChart = false);
    }
  }

  Future<void> _loadPrices() async {
    try {
      final results = await Future.wait([
        _repo.quote(widget.symbol),
        _repo.history(widget.symbol, range: _selectedRange),
      ]);
      if (!mounted) return;
      final Loaded<PriceHistory> loadedHistory =
          results[1] as Loaded<PriceHistory>;
      final ChartAnalysisResult nextAnalysis = ChartPatternAnalyzer.analyze(
        loadedHistory.data.points,
      );
      setState(() {
        _quote = results[0] as Loaded<Quote?>;
        _history = loadedHistory;
        _chartAnalysis = nextAnalysis;
        if (nextAnalysis.formations.isEmpty) {
          _selectedFormationIndex = 0;
        } else {
          _selectedFormationIndex = _selectedFormationIndex.clamp(
            0,
            nextAnalysis.formations.length - 1,
          );
        }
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
        setState(() {
          _history = h;
          _chartAnalysis = ChartPatternAnalyzer.analyze(h.data.points);
          _selectedFormationIndex = 0;
        });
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

  Future<void> _openAutomation() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AutomationScreen(initialSymbol: widget.symbol),
      ),
    );
    _loadPrices();
    _loadPosition();
  }

  DetectedFormation? get _activeFormation {
    final ChartAnalysisResult? analysis = _chartAnalysis;
    if (analysis == null || analysis.formations.isEmpty) return null;
    final int idx = _selectedFormationIndex.clamp(
      0,
      analysis.formations.length - 1,
    );
    return analysis.formations[idx];
  }

  Future<void> _openFullScreenChart(List<Quote> points) async {
    final List<DetectedFormation> formations =
        _chartAnalysis?.formations ?? const [];
    final bool isDark = AppColors.card.computeLuminance() < 0.4;
    final Color peakColor =
        isDark ? const Color(0xFFFB923C) : const Color(0xFFEA580C);
    final Color troughColor =
        isDark ? const Color(0xFFC084FC) : const Color(0xFF7C3AED);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final DetectedFormation? active = formations.isEmpty
                ? null
                : formations[_selectedFormationIndex.clamp(
                    0,
                    formations.length - 1,
                  )];

            return SafeArea(
              child: DraggableScrollableSheet(
                initialChildSize: 0.88,
                minChildSize: 0.65,
                maxChildSize: 0.96,
                expand: false,
                builder: (_, scrollController) {
                  return ListView(
                    controller: scrollController,
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: AppColors.border,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${widget.symbol} · Detaylı Formasyon Grafiği',
                                  style: TextStyle(
                                    color: AppColors.textPrimary,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'İki parmakla grafiği yakınlaştırıp inceleyebilirsiniz.',
                                  style: TextStyle(
                                    color: AppColors.subtle,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.pop(sheetCtx),
                            icon: Icon(
                              Icons.close_rounded,
                              color: AppColors.muted,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          ChoiceChip(
                            selected: !_candlestick,
                            label: const Text('Çizgi'),
                            selectedColor: AppColors.accent,
                            labelStyle: TextStyle(
                              color: !_candlestick
                                  ? Colors.white
                                  : AppColors.textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                            backgroundColor: AppColors.background,
                            onSelected: (_) {
                              setState(() => _candlestick = false);
                              setSheetState(() {});
                            },
                          ),
                          const SizedBox(width: 8),
                          ChoiceChip(
                            selected: _candlestick,
                            label: const Text('Mum'),
                            selectedColor: AppColors.accent,
                            labelStyle: TextStyle(
                              color: _candlestick
                                  ? Colors.white
                                  : AppColors.textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                            backgroundColor: AppColors.background,
                            onSelected: (_) {
                              setState(() => _candlestick = true);
                              setSheetState(() {});
                            },
                          ),
                          const Spacer(),
                          FilterChip(
                            selected: _showFormationOverlay,
                            label: const Text('Formasyon'),
                            selectedColor: AppColors.warning,
                            checkmarkColor: Colors.white,
                            labelStyle: TextStyle(
                              color: _showFormationOverlay
                                  ? Colors.white
                                  : AppColors.textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                            backgroundColor: AppColors.background,
                            onSelected: (v) {
                              setState(() => _showFormationOverlay = v);
                              setSheetState(() {});
                            },
                          ),
                        ],
                      ),
                      if (formations.length > 1) ...[
                        const SizedBox(height: 10),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: List.generate(formations.length, (idx) {
                              final DetectedFormation f = formations[idx];
                              final bool selected =
                                  idx == _selectedFormationIndex;
                              final Color c = f.signal == FormationSignal.bullish
                                  ? AppColors.accent
                                  : f.signal == FormationSignal.bearish
                                      ? AppColors.negative
                                      : AppColors.warning;
                              return Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  selected: selected,
                                  checkmarkColor: Colors.white,
                                  selectedColor: c,
                                  backgroundColor: AppColors.background,
                                  side: BorderSide(
                                    color: selected ? c : AppColors.border,
                                  ),
                                  label: Text(
                                    '${f.shortName} (%${f.confidence})',
                                    style: TextStyle(
                                      color: selected
                                          ? Colors.white
                                          : AppColors.textPrimary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  onSelected: (_) {
                                    setState(() {
                                      _selectedFormationIndex = idx;
                                      _showFormationOverlay = true;
                                    });
                                    setSheetState(() {});
                                  },
                                ),
                              );
                            }),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      InteractiveViewer(
                        minScale: 1.0,
                        maxScale: 3.5,
                        child: PriceChart(
                          points: points,
                          height: 340,
                          candlestick: _candlestick,
                          formation: active,
                          showFormation: _showFormationOverlay,
                        ),
                      ),
                      if (active != null) ...[
                        const SizedBox(height: 16),
                        Text(
                          active.explanation,
                          style: TextStyle(
                            color: AppColors.textBody,
                            fontSize: 13,
                            height: 1.5,
                          ),
                        ),
                        if (active.pivots.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Text(
                            'Grafik Üzerindeki Noktalar',
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: List.generate(active.pivots.length, (i) {
                              final FormationPoint p = active.pivots[i];
                              final Color c =
                                  p.isPeak ? peakColor : troughColor;
                              final String numBadge = p.label.trim().length <= 2
                                  ? p.label.trim()
                                  : '${i + 1}';
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.background,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: c.withValues(alpha: 0.55),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 18,
                                      height: 18,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: c,
                                        shape: BoxShape.circle,
                                      ),
                                      child: Text(
                                        numBadge,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      '${p.label}: ${formatMoney(p.price)}',
                                      style: TextStyle(
                                        color: AppColors.textPrimary,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }),
                          ),
                        ],
                      ],
                    ],
                  );
                },
              ),
            );
          },
        );
      },
    );
  }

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
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildFavoriteButton(),
                    const SizedBox(width: 8),
                    _buildAlertButton(),
                  ],
                ),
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
              const SizedBox(height: 16),
              _buildChartFormationCard(),
              const SizedBox(height: 16),
              _buildAiChartCommentaryCard(),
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
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ('1d', '1G'),
                    ('5d', '5G'),
                    ('1mo', '1A'),
                    ('1y', '1Y'),
                  ].map((entry) {
                    final bool active = _selectedRange == entry.$1;
                    return Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: InkWell(
                        onTap: () => _changeRange(entry.$1),
                        borderRadius: BorderRadius.circular(9),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: active ? AppColors.accent : AppColors.chip,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Text(
                            entry.$2,
                            style: TextStyle(
                              color: active
                                  ? Colors.white
                                  : AppColors.textPrimary,
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: AppColors.chip,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _chartToolbarBtn(
                        tooltip: 'Çizgi Grafik',
                        icon: Icons.show_chart_rounded,
                        active: !_candlestick,
                        activeColor: AppColors.accent,
                        onTap: () => setState(() => _candlestick = false),
                      ),
                      _chartToolbarBtn(
                        tooltip: 'Mum Grafik',
                        icon: Icons.candlestick_chart_rounded,
                        active: _candlestick,
                        activeColor: AppColors.accent,
                        onTap: () => setState(() => _candlestick = true),
                      ),
                      _chartToolbarBtn(
                        tooltip: 'Formasyon Çizimi',
                        icon: Icons.auto_graph_rounded,
                        active: _showFormationOverlay,
                        activeColor: AppColors.warning,
                        onTap: () => setState(
                          () => _showFormationOverlay = !_showFormationOverlay,
                        ),
                      ),
                      if (history != null && history.points.length >= 2)
                        _chartToolbarBtn(
                          tooltip: 'Grafiği Büyüt',
                          icon: Icons.open_in_full_rounded,
                          active: false,
                          activeColor: AppColors.textPrimary,
                          idleColor: AppColors.textPrimary,
                          onTap: () => _openFullScreenChart(history.points),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (_loadingChart)
            const LoadingBox(height: 260)
          else if (history != null) ...[
            PriceChart(
              points: history.points,
              height: 260,
              candlestick: _candlestick,
              formation: _activeFormation,
              showFormation: _showFormationOverlay,
              onExpand: history.points.length >= 2
                  ? () => _openFullScreenChart(history.points)
                  : null,
            ),
            if ((_chartAnalysis?.formations.length ?? 0) > 1) ...[
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: List.generate(
                    _chartAnalysis!.formations.length,
                    (idx) {
                      final DetectedFormation f =
                          _chartAnalysis!.formations[idx];
                      final bool selected = idx == _selectedFormationIndex;
                      final Color c = f.signal == FormationSignal.bullish
                          ? AppColors.accent
                          : f.signal == FormationSignal.bearish
                              ? AppColors.negative
                              : AppColors.warning;
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          selected: selected,
                          visualDensity: VisualDensity.compact,
                          checkmarkColor: Colors.white,
                          selectedColor: c,
                          backgroundColor: AppColors.background,
                          side: BorderSide(
                            color: selected ? c : AppColors.border,
                          ),
                          label: Text(
                            '${f.shortName} (%${f.confidence})',
                            style: TextStyle(
                              color: selected
                                  ? Colors.white
                                  : AppColors.textPrimary,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          onSelected: (_) => setState(() {
                            _selectedFormationIndex = idx;
                            _showFormationOverlay = true;
                          }),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ]
          else
            const LoadingBox(height: 260),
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
    return Column(
      children: [
        Row(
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
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          height: 46,
          child: OutlinedButton.icon(
            onPressed: _openAutomation,
            icon: const Icon(Icons.auto_mode_rounded, size: 19),
            label: const Text(
              'Otomasyon Kur (Şu Fiyattan Al · Şu Fiyattan Sat)',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
            ),
            style: OutlinedButton.styleFrom(
              backgroundColor: AppColors.blue.withValues(alpha: 0.12),
              foregroundColor: AppColors.blue,
              side: BorderSide(color: AppColors.blue.withValues(alpha: 0.45)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChartFormationCard() {
    final ChartAnalysisResult? analysis = _chartAnalysis;
    if (analysis == null) return const SizedBox.shrink();
    final DetectedFormation? active = _activeFormation;

    Color signalColor(FormationSignal signal) {
      switch (signal) {
        case FormationSignal.bullish:
          return AppColors.accent;
        case FormationSignal.bearish:
          return AppColors.negative;
        case FormationSignal.neutral:
          return AppColors.warning;
      }
    }

    IconData signalIcon(FormationSignal signal) {
      switch (signal) {
        case FormationSignal.bullish:
          return Icons.trending_up_rounded;
        case FormationSignal.bearish:
          return Icons.trending_down_rounded;
        case FormationSignal.neutral:
          return Icons.trending_flat_rounded;
      }
    }

    Widget metricBox(String label, String value, {Color? valueColor}) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(color: AppColors.subtle, fontSize: 10.5),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: valueColor ?? AppColors.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      );
    }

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
              Icon(
                Icons.auto_graph_rounded,
                color: active != null
                    ? signalColor(active.signal)
                    : AppColors.accent,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Grafik & Formasyon Yorumu',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (active != null)
                Pill(
                  text: active.signalLabel,
                  color: signalColor(active.signal),
                  icon: signalIcon(active.signal),
                ),
            ],
          ),
          if (analysis.formations.length > 1) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: List.generate(analysis.formations.length, (idx) {
                final DetectedFormation f = analysis.formations[idx];
                final bool selected = idx == _selectedFormationIndex;
                final Color c = signalColor(f.signal);
                return ChoiceChip(
                  selected: selected,
                  checkmarkColor: Colors.white,
                  selectedColor: c,
                  backgroundColor: AppColors.background,
                  side: BorderSide(color: selected ? c : AppColors.border),
                  label: Text(
                    '${f.shortName} (%${f.confidence})',
                    style: TextStyle(
                      color: selected ? Colors.white : AppColors.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onSelected: (_) => setState(() {
                    _selectedFormationIndex = idx;
                    _showFormationOverlay = true;
                  }),
                );
              }),
            ),
          ],
          if (active != null) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Text(
                    active.name,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Text(
                  'Uyum %${active.confidence}',
                  style: TextStyle(
                    color: AppColors.subtle,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              active.explanation,
              style: TextStyle(
                color: AppColors.textBody,
                fontSize: 13,
                height: 1.5,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              metricBox(
                'Destek',
                formatMoney(analysis.support),
                valueColor: AppColors.accent,
              ),
              const SizedBox(width: 8),
              metricBox(
                'Direnç',
                formatMoney(analysis.resistance),
                valueColor: AppColors.negative,
              ),
              if (active?.keyLevel != null) ...[
                const SizedBox(width: 8),
                metricBox(
                  active!.keyLevelLabel ?? 'Kritik Seviye',
                  formatMoney(active.keyLevel),
                  valueColor: AppColors.warning,
                ),
              ],
            ],
          ),
          if (analysis.rsi14 != null || analysis.sma20 != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                if (analysis.rsi14 != null)
                  metricBox(
                    'RSI (14)',
                    analysis.rsi14!.toStringAsFixed(1),
                    valueColor: analysis.rsi14! >= 70
                        ? AppColors.negative
                        : analysis.rsi14! <= 30
                            ? AppColors.accent
                            : AppColors.warning,
                  ),
                if (analysis.rsi14 != null && analysis.sma20 != null)
                  const SizedBox(width: 8),
                if (analysis.sma20 != null)
                  metricBox('20 Ort. (SMA)', formatMoney(analysis.sma20)),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Text(
            analysis.indicatorSummary,
            style: TextStyle(
              color: AppColors.muted,
              fontSize: 12.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Grafik formasyon tespiti otomatik teknik analizdir; yatırım tavsiyesi değildir.',
            style: TextStyle(color: AppColors.subtle, fontSize: 11),
          ),
        ],
      ),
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
      final String msg = analysis?.status == 'processing'
          ? 'Yapay zekâ bu haberi analiz ediyor...'
          : analysis?.status == 'failed'
              ? 'Bu haber için yapay zekâ analizi üretilemedi.'
              : 'Bu haber analiz sırasında bekliyor...';
      return Row(
        children: [
          Icon(Icons.hourglass_top_rounded, color: AppColors.muted, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              msg,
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
              analysis.isRuleBased ? 'Otomatik özet' : 'Haberin Olası Etkisi',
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
            style: TextStyle(
              color: AppColors.textBody,
              fontSize: 13,
              height: 1.45,
            ),
          ),
        ],
        if (impact != null && impact.reason.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '${impact.symbol}: ${impact.reason}',
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 13,
              height: 1.45,
            ),
          ),
          // Kural tabanlı özette güven puanı anlamlı değildir.
          if (!analysis.isRuleBased) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  'Dayanak gücü',
                  style: TextStyle(color: AppColors.subtle, fontSize: 11.5),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: impact.confidence.clamp(0.0, 1.0),
                      minHeight: 4,
                      backgroundColor: AppColors.border,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        style?.color ?? AppColors.accent,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '%${(impact.confidence * 100).round()}',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ],
        ],
      ],
    );
  }
}
