import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/finance_repository.dart';
import '../data/settings_store.dart';
import '../models/models.dart';
import '../models/price_alert.dart';
import '../services/auth_service.dart';
import '../services/price_alert_service.dart';
import '../services/update_service.dart';
import '../theme/app_colors.dart';
import '../theme/theme_controller.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'market_screen.dart';
import 'news_screen.dart';
import 'price_alerts_screen.dart';
import 'profile_screen.dart';
import 'stock_detail_screen.dart';
import 'wallet_screen.dart';

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  int _selectedIndex = 0;

  final List<Widget> _pages = const [
    HomeTab(),
    NewsScreen(),
    MarketScreen(),
    WalletScreen(),
    ProfileScreen(),
  ];

  final PriceAlertService _alerts = PriceAlertService.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _alerts.lastTriggered.addListener(_onAlert);
    _alerts.start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) UpdateService.instance.checkForUpdate(context);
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

/// Ana Sayfa: Portföy özeti ve Hisseler listesi (haberler ayrı sekmede).
class HomeTab extends StatefulWidget {
  const HomeTab({super.key});

  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  final FinanceRepository _repo = FinanceRepository.instance;

  Loaded<Valuation>? _valuation;
  String? _valuationError;
  Loaded<List<Stock>>? _stocks;
  Map<String, Quote?> _quotes = const {};
  String? _stocksError;
  bool _loading = true;
  Timer? _autoRefreshTimer;

  @override
  void initState() {
    super.initState();
    AppEvents.portfolioChanged.addListener(_loadValuation);
    _loadAll();
    _autoRefreshTimer = Timer.periodic(
      const Duration(seconds: 60),
      (_) => _refreshSilently(),
    );
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    AppEvents.portfolioChanged.removeListener(_loadValuation);
    super.dispose();
  }

  bool _refreshing = false;

  Future<void> _refreshSilently() async {
    if (!mounted || _refreshing) return;
    _refreshing = true;
    try {
      await Future.wait([_loadValuation(), _loadStocks()]);
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _loadAll() async {
    setState(() => _loading = true);
    await Future.wait([_loadValuation(), _loadStocks()]);
    if (mounted) setState(() => _loading = false);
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
        _stocksError = null;
      });
      final Map<String, Quote?> quotes = await _repo.quotes(
        active.map((e) => e.symbol),
      );
      if (!mounted) return;
      setState(() => _quotes = quotes);
    } catch (e) {
      if (!mounted) return;
      if (_stocks != null) return;
      setState(() => _stocksError = e.toString());
    }
  }

  bool get _offline =>
      (_valuation?.fromCache ?? false) || (_stocks?.fromCache ?? false);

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
            const SizedBox(height: 24),
            if (_offline)
              OfflineBanner(
                cachedAt: _valuation?.cachedAt ?? _stocks?.cachedAt,
              ),
            _buildBalanceCard(),
            const SizedBox(height: 28),
            SectionTitle('Hisseler (${_stocks?.data.length ?? 0})'),
            const SizedBox(height: 14),
            ..._buildStocks(),
          ],
        ),
      ),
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

  List<Widget> _buildStocks() {
    if (_loading && _stocks == null) {
      return const [LoadingBox(height: 140)];
    }
    if (_stocksError != null && _stocks == null) {
      return [ErrorBox(message: _stocksError!, onRetry: _loadAll)];
    }
    final List<Stock> list = _stocks?.data ?? const [];
    if (list.isEmpty) {
      return const [
        EmptyBox(
          message: 'Gösterilecek hisse bulunamadı.',
          icon: Icons.show_chart_rounded,
        ),
      ];
    }
    return list.map((stock) {
      final Quote? quote = _quotes[stock.symbol];
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: InkWell(
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => StockDetailScreen(
                symbol: stock.symbol,
                companyName: stock.companyName,
              ),
            ),
          ),
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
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
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.chip,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    stock.symbol.length > 4
                        ? stock.symbol.substring(0, 4)
                        : stock.symbol,
                    style: const TextStyle(
                      color: AppColors.accent,
                      fontWeight: FontWeight.bold,
                      fontSize: 11.5,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        stock.symbol,
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        stock.companyName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.muted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    StockPriceText(quote: quote, fontSize: 15),
                    const SizedBox(height: 2),
                    Text(
                      quote == null
                          ? stock.market
                          : quote.changePercent != null
                              ? '${formatPercent(quote.changePercent)} · ${quote.provider}'
                              : quote.provider,
                      style: TextStyle(
                        color: quote?.changePercent != null
                            ? priceTrendColor(quote!.trend)
                            : AppColors.subtle,
                        fontSize: 11,
                        fontWeight: quote?.changePercent != null
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }).toList();
  }
}
