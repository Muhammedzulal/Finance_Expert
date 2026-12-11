import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/finance_repository.dart';
import '../data/local_cache.dart';
import '../data/settings_store.dart';
import '../data/watchlist_store.dart';
import '../models/models.dart';
import '../models/price_alert.dart';
import '../services/auth_service.dart';
import '../services/local_notification_service.dart';
import '../services/price_alert_service.dart';
import '../services/update_service.dart';
import '../theme/app_colors.dart';
import '../theme/theme_controller.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'automation_screen.dart';
import 'deposit_screen.dart';
import 'market_screen.dart';
import 'news_detail_screen.dart';
import 'news_screen.dart';
import 'price_alerts_screen.dart';
import 'profile_screen.dart';
import 'stock_detail_screen.dart';
import 'trade_screen.dart';
import 'wallet_screen.dart';

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  int _selectedIndex = 0;

  late final List<Widget> _pages = [
    HomeTab(onNavigateToTab: (int idx) => setState(() => _selectedIndex = idx)),
    const NewsScreen(),
    const MarketScreen(),
    const WalletScreen(),
    const ProfileScreen(),
  ];

  final PriceAlertService _alerts = PriceAlertService.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _alerts.lastTriggered.addListener(_onAlert);
    _alerts.start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(LocalNotificationService.instance.requestPermission());
        UpdateService.instance.checkForUpdate(context);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(AuthService.instance.refreshSessionIfExpiring());
      unawaited(UpdateService.instance.checkForUpdate(context));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _alerts.lastTriggered.removeListener(_onAlert);
    _alerts.stop();
    super.dispose();
  }

  Future<void> _onAlert() async {
    final PriceAlertEvent? e = _alerts.lastTriggered.value;
    final int count = _alerts.lastTriggeredCount;
    if (e == null || !mounted) return;
    final Map<String, bool> settings = await SettingsStore.read(
      'notifications',
      const {'push': true, 'stock': true},
    );
    if (settings['push'] == false || settings['stock'] == false || !mounted) {
      return;
    }
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    final String text = count > 1
        ? '${e.message}\n+${count - 1} alarm daha tetiklendi.'
        : e.message;
    final Color color = e.isUpper ? AppColors.accent : AppColors.negative;
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 6),
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: color.withValues(alpha: 0.6)),
        ),
        content: Row(
          children: [
            Icon(
              e.isUpper
                  ? Icons.trending_up_rounded
                  : Icons.trending_down_rounded,
              color: color,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: TextStyle(color: AppColors.textPrimary),
              ),
            ),
          ],
        ),
        action: SnackBarAction(
          label: count > 1 ? 'Tümü' : 'Gör',
          textColor: color,
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => count > 1
                  ? const PriceAlertsScreen()
                  : StockDetailScreen(symbol: e.symbol),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeController.instance,
      builder: (context, mode, _) {
        return KeyedSubtree(
          key: ValueKey(mode),
          child: Scaffold(
            backgroundColor: AppColors.background,
            body: IndexedStack(index: _selectedIndex, children: _pages),
            bottomNavigationBar: Container(
              height: 78,
              decoration: BoxDecoration(
                color: AppColors.card,
                border: Border(
                  top: BorderSide(color: AppColors.border, width: 1),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _buildNavItem(0, Icons.home_outlined, 'Ana Sayfa'),
                  _buildNavItem(1, Icons.newspaper_rounded, 'Haberler'),
                  _buildNavItem(2, Icons.show_chart_rounded, 'Piyasa'),
                  _buildNavItem(
                    3,
                    Icons.account_balance_wallet_outlined,
                    'Cüzdan',
                  ),
                  _buildNavItem(4, Icons.person_outline_rounded, 'Profil'),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildNavItem(int index, IconData icon, String label) {
    final bool isSelected = _selectedIndex == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _selectedIndex = index),
        behavior: HitTestBehavior.opaque,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              height: 3,
              width: isSelected ? 26 : 0,
              decoration: BoxDecoration(
                color: AppColors.accent,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: isSelected
                    ? AppColors.accent.withValues(alpha: 0.15)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                icon,
                size: 21,
                color: isSelected ? AppColors.accent : AppColors.muted,
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                  color: isSelected ? AppColors.accent : AppColors.muted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Ana Sayfa: Kişisel özet panel (portföy, varlıklarım, günün öne çıkanları ve son AI haberleri).
class HomeTab extends StatefulWidget {
  final ValueChanged<int>? onNavigateToTab;

  const HomeTab({super.key, this.onNavigateToTab});

  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  final FinanceRepository _repo = FinanceRepository.instance;

  Loaded<Valuation>? _valuation;
  String? _valuationError;
  Loaded<List<Stock>>? _stocks;
  Map<String, Quote?> _quotes = const {};
  List<TradeAutomation> _automations = const [];
  List<NewsItem> _latestNews = const [];
  final Map<String, NewsAnalysis?> _newsAnalyses = {};
  bool _showGainers = true;
  bool _loading = true;
  Timer? _autoRefreshTimer;

  @override
  void initState() {
    super.initState();
    AppEvents.portfolioChanged.addListener(_loadValuation);
    WatchlistStore.instance.load();
    WatchlistStore.instance.addListener(_onWatchlistChanged);
    _loadAll();
    _autoRefreshTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _refreshSilently(),
    );
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    WatchlistStore.instance.removeListener(_onWatchlistChanged);
    AppEvents.portfolioChanged.removeListener(_loadValuation);
    super.dispose();
  }

  void _onWatchlistChanged() {
    if (mounted) setState(() {});
  }

  bool _refreshing = false;

  Future<void> _refreshSilently() async {
    if (!mounted || _refreshing) return;
    _refreshing = true;
    try {
      await Future.wait([
        _loadValuation(),
        _loadStocks(),
        _loadAutomations(),
        _loadLatestNews(),
      ]);
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _loadAll() async {
    setState(() => _loading = true);
    await Future.wait([
      _loadValuation(),
      _loadStocks(),
      _loadAutomations(),
      _loadLatestNews(),
    ]);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadAutomations() async {
    try {
      final List<TradeAutomation> autos = await _repo.automations();
      if (!mounted) return;
      setState(() => _automations = autos.where((a) => a.isActive).toList());
    } catch (_) {}
  }

  Future<void> _loadValuation() async {
    try {
      final Loaded<Valuation> v = await _repo.valuation();
      if (!mounted) return;
      setState(() {
        _valuation = v;
        _valuationError = null;
      });
    } catch (e) {
      if (!mounted) return;
      if (_valuation != null) return;
      setState(() => _valuationError = e.toString());
    }
  }

  Future<void> _loadStocks() async {
    try {
      final Loaded<List<Stock>> s = await _repo.stocks();
      if (!mounted) return;
      final List<Stock> active = s.data.where((x) => x.isActive).toList();
      setState(() {
        _stocks = Loaded<List<Stock>>(
          active,
          fromCache: s.fromCache,
          cachedAt: s.cachedAt,
        );
      });
      final Map<String, Quote?> quotes = await _repo.quotes(
        active.map((e) => e.symbol),
      );
      if (!mounted) return;
      setState(() => _quotes = quotes);
    } catch (_) {
      // Sessiz hata: elde veri varsa korunur.
    }
  }

  Future<void> _loadLatestNews() async {
    try {
      final Loaded<List<NewsItem>> n = await _repo.news(limit: 4);
      if (!mounted) return;
      final List<NewsItem> top = n.data.take(3).toList();
      setState(() => _latestNews = top);
      final List<NewsAnalysis?> analyses = await Future.wait(
        top.map((item) => _repo.analysis(item.newsId)),
      );
      if (!mounted) return;
      setState(() {
        for (int i = 0; i < top.length; i++) {
          _newsAnalyses[top[i].newsId] = analyses[i];
        }
      });
      unawaited(_notifyImportantStockNews(top, analyses));
    } catch (_) {}
  }

  Future<void> _notifyImportantStockNews(
    List<NewsItem> items,
    List<NewsAnalysis?> analyses,
  ) async {
    final Set<String> tracked = {
      ...WatchlistStore.instance.value,
      ...(_valuation?.data.positions.map((p) => p.symbol.toUpperCase()) ??
          const <String>[]),
    };
    if (tracked.isEmpty) return;

    const String key = 'notified_ai_news_v1';
    Set<String> alreadyNotified = {};
    try {
      final CachedPayload? cached = await LocalCache.db.read(key);
      if (cached?.payload is List) {
        alreadyNotified =
            (cached!.payload as List).map((e) => e.toString()).toSet();
      }
    } catch (_) {}

    bool changed = false;
    for (int i = 0; i < items.length; i++) {
      final NewsItem item = items[i];
      final NewsAnalysis? analysis = analyses[i];
      if (analysis == null || !analysis.isCompleted || analysis.isRuleBased) {
        continue;
      }
      if (alreadyNotified.contains(item.newsId)) continue;
      for (final AnalysisImpact imp in analysis.impacts) {
        if (!tracked.contains(imp.symbol.toUpperCase())) continue;
        if (imp.confidence < 0.7) continue;
        if (imp.direction != 'positive' && imp.direction != 'negative') {
          continue;
        }
        alreadyNotified.add(item.newsId);
        changed = true;
        final String dirText = imp.direction == 'positive'
            ? 'Olumlu etki ihtimali'
            : 'Olumsuz etki ihtimali';
        await LocalNotificationService.instance.showIfEnabled(
          category: 'stock',
          title: '${imp.symbol}: $dirText',
          body: '${item.title} — Yatırım tavsiyesi değildir.',
        );
        break;
      }
    }
    if (changed) {
      try {
        final List<String> trimmed = alreadyNotified.toList();
        await LocalCache.db.put(
          key,
          trimmed.length > 100
              ? trimmed.sublist(trimmed.length - 100)
              : trimmed,
        );
      } catch (_) {}
    }
  }

  bool get _offline =>
      (_valuation?.fromCache ?? false) || (_stocks?.fromCache ?? false);

  Map<String, Stock> get _stockBySymbol {
    final Map<String, Stock> map = {};
    for (final Stock s in _stocks?.data ?? const []) {
      map[s.symbol] = s;
    }
    return map;
  }

  List<Stock> get _topMovers {
    final List<Stock> list = (_stocks?.data ?? const [])
        .where((s) => _quotes[s.symbol]?.changePercent != null)
        .toList();
    list.sort((a, b) {
      final double ca = _quotes[a.symbol]!.changePercent!;
      final double cb = _quotes[b.symbol]!.changePercent!;
      return _showGainers ? cb.compareTo(ca) : ca.compareTo(cb);
    });
    return list.take(4).toList();
  }

  @override
  Widget build(BuildContext context) {
    final String name = AuthService.instance.currentUser?.firstName ?? '';
    return SafeArea(
      child: RefreshIndicator(
        color: AppColors.accent,
        onRefresh: _loadAll,
        child: ListView(
          padding: const EdgeInsets.all(20.0),
          children: [
            ScreenHeader(title: name.isEmpty ? 'Merhaba' : 'Merhaba, $name'),
            const SizedBox(height: 20),
            if (_offline)
              OfflineBanner(
                cachedAt: _valuation?.cachedAt ?? _stocks?.cachedAt,
              ),
            _buildBalanceCard(),
            const SizedBox(height: 14),
            _buildQuickActions(),
            const SizedBox(height: 24),
            _buildSectionHeader(
              'Portföyümdeki Hisseler',
              actionLabel: 'Cüzdan →',
              onAction: () => widget.onNavigateToTab?.call(3),
            ),
            const SizedBox(height: 12),
            _buildMyPositions(),
            if (WatchlistStore.instance.value.isNotEmpty) ...[
              const SizedBox(height: 24),
              _buildSectionHeader(
                'İzleme Listem (${WatchlistStore.instance.value.length})',
                actionLabel: 'Piyasa →',
                onAction: () => widget.onNavigateToTab?.call(2),
              ),
              const SizedBox(height: 12),
              _buildWatchlist(),
            ],
            if (_automations.isNotEmpty) ...[
              const SizedBox(height: 24),
              _buildSectionHeader(
                'Aktif Otomasyonlar (${_automations.length})',
                actionLabel: 'Yönet →',
                onAction: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AutomationScreen()),
                ).then((_) => _loadAutomations()),
              ),
              const SizedBox(height: 12),
              _buildAutomationProgress(),
            ],
            const SizedBox(height: 24),
            _buildSectionHeader(
              'Günün Öne Çıkanları',
              actionLabel: 'Tüm Piyasa (${_stocks?.data.length ?? 0}) →',
              onAction: () => widget.onNavigateToTab?.call(2),
            ),
            const SizedBox(height: 12),
            _buildMoversToggle(),
            const SizedBox(height: 12),
            _buildTopMovers(),
            const SizedBox(height: 24),
            _buildSectionHeader(
              'AI Haber Özeti',
              actionLabel: 'Tüm Haberler →',
              onAction: () => widget.onNavigateToTab?.call(1),
            ),
            const SizedBox(height: 12),
            _buildNewsPreview(),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionHeader(
    String title, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Row(
      children: [
        Expanded(child: SectionTitle(title)),
        if (actionLabel != null && onAction != null)
          GestureDetector(
            onTap: onAction,
            child: Text(
              actionLabel,
              style: const TextStyle(
                color: AppColors.accent,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildBalanceCard() {
    final Valuation? v = _valuation?.data;
    final double? pnlPercent = v?.unrealizedPnlPercent;
    final bool positive = (pnlPercent ?? 0) >= 0;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [AppColors.cardBlue, AppColors.cardDark],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.borderBlue, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Toplam Portföy Değeri',
            style: TextStyle(color: AppColors.muted, fontSize: 13),
          ),
          const SizedBox(height: 10),
          if (v == null && _loading)
            const SizedBox(
              height: 36,
              child: Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: AppColors.accent,
                  ),
                ),
              ),
            )
          else if (v == null)
            Text(
              _valuationError ?? 'Portföy bilgisi alınamadı.',
              style: const TextStyle(color: AppColors.negative, fontSize: 13),
            )
          else ...[
            Text(
              formatMoney(v.displayTotal),
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 30,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Text(
                  'Nakit: ${formatMoney(v.cashBalance)}',
                  style: TextStyle(color: AppColors.muted, fontSize: 13),
                ),
                const Spacer(),
                if (pnlPercent != null)
                  Pill(
                    text: formatPercent(pnlPercent),
                    color: positive ? AppColors.accent : AppColors.negative,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQuickActions() {
    Widget btn({
      required IconData icon,
      required String label,
      required Color color,
      required VoidCallback onTap,
    }) {
      return Expanded(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              children: [
                Icon(icon, color: color, size: 20),
                const SizedBox(height: 5),
                Text(
                  label,
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        btn(
          icon: Icons.swap_vert_rounded,
          label: 'Al / Sat',
          color: AppColors.accent,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const TradeScreen()),
          ),
        ),
        const SizedBox(width: 10),
        btn(
          icon: Icons.add_card_rounded,
          label: 'Bakiye Ekle',
          color: AppColors.blue,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const DepositScreen()),
          ),
        ),
        const SizedBox(width: 10),
        btn(
          icon: Icons.notifications_active_outlined,
          label: 'Alarmlar',
          color: AppColors.warning,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const PriceAlertsScreen()),
          ),
        ),
      ],
    );
  }

  Widget _buildMyPositions() {
    final List<ValuedPosition> positions =
        _valuation?.data.positions ?? const [];
    if (_loading && _valuation == null) {
      return const LoadingBox(height: 90);
    }
    if (positions.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.pie_chart_outline_rounded,
                color: AppColors.accent,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Henüz hisse pozisyonunuz yok',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Piyasa sekmesinden BIST hisselerini inceleyip sanal alım yapabilirsiniz.',
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => widget.onNavigateToTab?.call(2),
              child: const Text(
                'Keşfet',
                style: TextStyle(
                  color: AppColors.accent,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final Map<String, Stock> stocksMap = _stockBySymbol;
    return CardBox(
      child: Column(
        children: [
          for (int i = 0; i < positions.length; i++) ...[
            if (i > 0) listDivider,
            _buildPositionRow(positions[i], stocksMap[positions[i].symbol]),
          ],
        ],
      ),
    );
  }

  Widget _buildPositionRow(ValuedPosition pos, Stock? stock) {
    final double? pnlPct = pos.unrealizedPnlPercent;
    final bool posUp = (pnlPct ?? 0) >= 0;
    return InkWell(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => StockDetailScreen(
            symbol: pos.symbol,
            companyName: stock?.companyName,
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            SymbolBadge(symbol: pos.symbol),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    pos.symbol,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${pos.quantity} adet · Ort. ${formatMoney(pos.averageCost)}',
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  formatMoney(pos.marketValue ?? pos.costBasis),
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                if (pnlPct != null)
                  Text(
                    formatPercent(pnlPct),
                    style: TextStyle(
                      color: posUp ? AppColors.accent : AppColors.negative,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWatchlist() {
    final Map<String, Stock> stocksMap = _stockBySymbol;
    final List<String> symbols = WatchlistStore.instance.value.toList()..sort();
    return CardBox(
      child: Column(
        children: [
          for (int i = 0; i < symbols.length; i++) ...[
            if (i > 0) listDivider,
            _buildMoverRow(
              stocksMap[symbols[i]] ??
                  Stock(
                    symbol: symbols[i],
                    companyName: 'BIST Hissesi',
                    market: 'BIST',
                    isActive: true,
                  ),
              _quotes[symbols[i]],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAutomationProgress() {
    return Column(
      children: _automations.take(4).map((auto) {
        final Quote? quote = _quotes[auto.symbol];
        final double? price = quote?.price;
        final bool waitingBuy = auto.status == 'WAITING_BUY';
        final double? target = waitingBuy
            ? auto.buyPrice
            : (auto.sellPrice ?? auto.stopLossPrice);
        double? pctDiff;
        double progress = 0.25;
        String hint = waitingBuy ? 'Alım hedefi bekleniyor' : 'Satış hedefi bekleniyor';
        if (price != null && price > 0 && target != null && target > 0) {
          pctDiff = ((target - price) / price * 100).abs();
          progress = (1.0 - (pctDiff / 15.0)).clamp(0.08, 0.98);
          hint = waitingBuy
              ? 'Alım hedefine (%${pctDiff.toStringAsFixed(1)}) kaldı'
              : 'Satış hedefine (%${pctDiff.toStringAsFixed(1)}) kaldı';
        }
        final Color c = waitingBuy ? AppColors.blue : AppColors.accent;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: InkWell(
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => AutomationScreen(initialSymbol: auto.symbol),
              ),
            ).then((_) => _loadAutomations()),
            borderRadius: BorderRadius.circular(14),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '${auto.symbol} · ${auto.quantity} adet',
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Spacer(),
                      Pill(
                        text: target != null ? formatMoney(target) : auto.status,
                        color: c,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 5,
                      backgroundColor: AppColors.border,
                      valueColor: AlwaysStoppedAnimation<Color>(c),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          hint,
                          style: TextStyle(color: AppColors.muted, fontSize: 12),
                        ),
                      ),
                      if (price != null)
                        Text(
                          'Güncel: ${formatMoney(price)}',
                          style: TextStyle(
                            color: AppColors.subtle,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildMoversToggle() {
    Widget chip(String label, bool active, Color color, VoidCallback onTap) {
      return Expanded(
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? color.withValues(alpha: 0.16) : AppColors.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: active ? color : AppColors.border),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: active ? color : AppColors.muted,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        chip(
          'En Çok Yükselenler',
          _showGainers,
          AppColors.accent,
          () => setState(() => _showGainers = true),
        ),
        const SizedBox(width: 10),
        chip(
          'En Çok Düşenler',
          !_showGainers,
          AppColors.negative,
          () => setState(() => _showGainers = false),
        ),
      ],
    );
  }

  Widget _buildTopMovers() {
    if (_loading && _stocks == null) {
      return const LoadingBox(height: 120);
    }
    final List<Stock> movers = _topMovers;
    if (movers.isEmpty) {
      return const EmptyBox(
        message: 'Piyasa verileri güncelleniyor...',
        icon: Icons.show_chart_rounded,
      );
    }
    return CardBox(
      child: Column(
        children: [
          for (int i = 0; i < movers.length; i++) ...[
            if (i > 0) listDivider,
            _buildMoverRow(movers[i], _quotes[movers[i].symbol]),
          ],
        ],
      ),
    );
  }

  Widget _buildMoverRow(Stock stock, Quote? quote) {
    return InkWell(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => StockDetailScreen(
            symbol: stock.symbol,
            companyName: stock.companyName,
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            SymbolBadge(symbol: stock.symbol),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    stock.symbol,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 14.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    stock.companyName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                StockPriceText(quote: quote, fontSize: 14.5),
                if (quote?.changePercent != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    formatPercent(quote!.changePercent),
                    style: TextStyle(
                      color: priceTrendColor(quote.trend),
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNewsPreview() {
    if (_loading && _latestNews.isEmpty) {
      return const LoadingBox(height: 110);
    }
    if (_latestNews.isEmpty) {
      return const EmptyBox(
        message: 'Henüz haber kaydı yok.',
        icon: Icons.newspaper_outlined,
      );
    }
    return Column(
      children: _latestNews.map((item) {
        final NewsAnalysis? analysis = _newsAnalyses[item.newsId];
        final AnalysisImpact? impact =
            (analysis != null && analysis.isCompleted && analysis.impacts.isNotEmpty)
                ? analysis.impacts.first
                : null;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: InkWell(
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => NewsDetailScreen(item: item, analysis: analysis),
              ),
            ),
            borderRadius: BorderRadius.circular(16),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Pill(text: item.source, color: AppColors.blue),
                      if (item.symbols.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Pill(text: item.symbols.first, color: AppColors.accent),
                      ],
                      const Spacer(),
                      if (impact != null)
                        Builder(
                          builder: (_) {
                            final style = impactStyle(impact.direction);
                            return Pill(
                              text: style.label,
                              color: style.color,
                              icon: style.icon,
                            );
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}
