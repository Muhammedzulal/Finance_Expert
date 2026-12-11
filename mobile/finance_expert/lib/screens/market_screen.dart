import 'dart:async';

import 'package:flutter/material.dart';

import '../data/finance_repository.dart';
import '../data/watchlist_store.dart';
import '../models/models.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'stock_detail_screen.dart';

enum _MarketSort {
  symbolAsc('Sembol (A → Z)'),
  symbolDesc('Sembol (Z → A)'),
  changeDesc('En Çok Yükselenler'),
  changeAsc('En Çok Düşenler'),
  priceDesc('En Yüksek Fiyat'),
  priceAsc('En Düşük Fiyat');

  final String label;
  const _MarketSort(this.label);
}

enum _TrendFilter {
  all('Tümü'),
  up('Yükselenler'),
  down('Düşenler'),
  neutral('Yatay');

  final String label;
  const _TrendFilter(this.label);
}

/// Piyasa ekranı: GET /api/v1/stocks + her hissenin son fiyatı, sıralama ve filtreleme.
class MarketScreen extends StatefulWidget {
  const MarketScreen({super.key});

  @override
  State<MarketScreen> createState() => _MarketScreenState();
}

class _MarketScreenState extends State<MarketScreen> {
  final FinanceRepository _repo = FinanceRepository.instance;
  final TextEditingController _searchController = TextEditingController();

  int _selectedMarketIndex = 0; // 0: Tümü, 1: BIST, 2: Diğer
  final List<String> _marketFilters = ['Tümü', 'BIST', 'Diğer'];
  _MarketSort _sort = _MarketSort.symbolAsc;
  _TrendFilter _trendFilter = _TrendFilter.all;
  bool _onlyWithPrice = false;
  bool _onlyFavorites = false;

  Loaded<List<Stock>>? _stocks;
  Map<String, Quote?> _quotes = {};
  String? _error;
  bool _loading = true;
  Timer? _autoRefreshTimer;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() => setState(() {}));
    WatchlistStore.instance.load();
    WatchlistStore.instance.addListener(_onWatchlistChanged);
    _load();
    // Her 20 saniyede bir hisse fiyatlarını sessizce güncelle.
    _autoRefreshTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _load(silent: true),
    );
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    WatchlistStore.instance.removeListener(_onWatchlistChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onWatchlistChanged() {
    if (mounted) setState(() {});
  }

  bool _refreshing = false;

  Future<void> _load({bool silent = false}) async {
    // Önceki yükleme sürerken zamanlayıcı yeni istek başlatmasın.
    if (_refreshing) return;
    _refreshing = true;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final Loaded<List<Stock>> stocks = await _repo.stocks();
      final Map<String, Quote?> quotes = await _repo.quotes(
        stocks.data.map((s) => s.symbol),
      );
      if (!mounted) return;
      setState(() {
        _stocks = stocks;
        _quotes = quotes;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      // Ekranda veri varsa sessiz yenileme hatası onu silmez.
      if (silent && _stocks != null) return;
      setState(() => _error = e.toString());
    } finally {
      _refreshing = false;
      if (mounted) setState(() => _loading = false);
    }
  }

  int get _activeFilterCount {
    int c = 0;
    if (_selectedMarketIndex != 0) c++;
    if (_trendFilter != _TrendFilter.all) c++;
    if (_onlyWithPrice) c++;
    if (_onlyFavorites) c++;
    return c;
  }

  List<Stock> get _visibleStocks {
    final List<Stock> all = _stocks?.data ?? const [];
    final String query = _searchController.text.trim().toUpperCase();
    final List<Stock> filtered = all.where((s) {
      if (!s.isActive) return false;
      if (_onlyFavorites && !WatchlistStore.instance.isFavorite(s.symbol)) {
        return false;
      }
      if (_selectedMarketIndex == 1 && s.market.toUpperCase() != 'BIST') {
        return false;
      }
      if (_selectedMarketIndex == 2 && s.market.toUpperCase() == 'BIST') {
        return false;
      }
      final Quote? q = _quotes[s.symbol];
      if (_onlyWithPrice && q == null) return false;
      if (_trendFilter != _TrendFilter.all) {
        if (q == null) return false;
        if (_trendFilter == _TrendFilter.up && q.trend != PriceTrend.up) {
          return false;
        }
        if (_trendFilter == _TrendFilter.down && q.trend != PriceTrend.down) {
          return false;
        }
        if (_trendFilter == _TrendFilter.neutral &&
            q.trend != PriceTrend.neutral) {
          return false;
        }
      }
      if (query.isEmpty) return true;
      return s.symbol.toUpperCase().contains(query) ||
          s.companyName.toUpperCase().contains(query);
    }).toList();

    filtered.sort((a, b) {
      final Quote? qa = _quotes[a.symbol];
      final Quote? qb = _quotes[b.symbol];
      switch (_sort) {
        case _MarketSort.symbolAsc:
          return a.symbol.compareTo(b.symbol);
        case _MarketSort.symbolDesc:
          return b.symbol.compareTo(a.symbol);
        case _MarketSort.changeDesc:
          final double ca = qa?.changePercent ?? double.negativeInfinity;
          final double cb = qb?.changePercent ?? double.negativeInfinity;
          return cb.compareTo(ca);
        case _MarketSort.changeAsc:
          final double ca = qa?.changePercent ?? double.infinity;
          final double cb = qb?.changePercent ?? double.infinity;
          return ca.compareTo(cb);
        case _MarketSort.priceDesc:
          final double pa = qa?.price ?? -1;
          final double pb = qb?.price ?? -1;
          return pb.compareTo(pa);
        case _MarketSort.priceAsc:
          final double pa = qa?.price ?? double.infinity;
          final double pb = qb?.price ?? double.infinity;
          return pa.compareTo(pb);
      }
    });
    return filtered;
  }

  void _openSortSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.subtle,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Sıralama',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                for (final _MarketSort option in _MarketSort.values)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      option.label,
                      style: TextStyle(
                        color: _sort == option
                            ? AppColors.accent
                            : AppColors.textPrimary,
                        fontWeight: _sort == option
                            ? FontWeight.bold
                            : FontWeight.w500,
                      ),
                    ),
                    trailing: _sort == option
                        ? const Icon(Icons.check_rounded, color: AppColors.accent)
                        : null,
                    onTap: () {
                      setState(() => _sort = option);
                      Navigator.of(ctx).pop();
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openFilterSheet() {
    int tempMarket = _selectedMarketIndex;
    _TrendFilter tempTrend = _trendFilter;
    bool tempOnlyWithPrice = _onlyWithPrice;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: AppColors.subtle,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Text(
                          'Filtreleme',
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () {
                            setModalState(() {
                              tempMarket = 0;
                              tempTrend = _TrendFilter.all;
                              tempOnlyWithPrice = false;
                            });
                          },
                          child: const Text(
                            'Sıfırla',
                            style: TextStyle(
                              color: AppColors.negative,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Piyasa',
                      style: TextStyle(
                        color: AppColors.muted,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: List.generate(_marketFilters.length, (i) {
                        final bool sel = tempMarket == i;
                        return ChoiceChip(
                          selected: sel,
                          selectedColor: AppColors.accent,
                          backgroundColor: AppColors.background,
                          checkmarkColor: Colors.white,
                          label: Text(
                            _marketFilters[i],
                            style: TextStyle(
                              color: sel ? Colors.white : AppColors.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          onSelected: (_) => setModalState(() => tempMarket = i),
                        );
                      }),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Fiyat Yönü',
                      style: TextStyle(
                        color: AppColors.muted,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: _TrendFilter.values.map((t) {
                        final bool sel = tempTrend == t;
                        return ChoiceChip(
                          selected: sel,
                          selectedColor: AppColors.accent,
                          backgroundColor: AppColors.background,
                          checkmarkColor: Colors.white,
                          label: Text(
                            t.label,
                            style: TextStyle(
                              color: sel ? Colors.white : AppColors.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          onSelected: (_) => setModalState(() => tempTrend = t),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      activeThumbColor: AppColors.accent,
                      title: Text(
                        'Sadece fiyatı bulunan hisseler',
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      value: tempOnlyWithPrice,
                      onChanged: (v) =>
                          setModalState(() => tempOnlyWithPrice = v),
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton(
                        onPressed: () {
                          setState(() {
                            _selectedMarketIndex = tempMarket;
                            _trendFilter = tempTrend;
                            _onlyWithPrice = tempOnlyWithPrice;
                          });
                          Navigator.of(ctx).pop();
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.accent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: const Text(
                          'Uygula',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<Stock> visible = _visibleStocks;
    final int filterCount = _activeFilterCount;
    return SafeArea(
      child: RefreshIndicator(
        color: AppColors.accent,
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(20.0),
          children: [
            const ScreenHeader(title: 'Piyasa'),
            const SizedBox(height: 18),
            // Arama Çubuğu
            TextField(
              controller: _searchController,
              style: TextStyle(color: AppColors.textPrimary),
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                hintText: 'Hisse kodu veya şirket ara...',
                hintStyle: TextStyle(
                  color: AppColors.subtle,
                  fontSize: 14,
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: AppColors.subtle,
                ),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.close_rounded, color: AppColors.muted),
                        onPressed: _searchController.clear,
                      )
                    : null,
                filled: true,
                fillColor: AppColors.card,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: AppColors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: AppColors.accent),
                ),
              ),
            ),
            const SizedBox(height: 12),
            // Sıralama ve Filtreleme Butonları
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _openSortSheet,
                    icon: const Icon(Icons.sort_rounded, size: 18),
                    label: Text(
                      _sort == _MarketSort.symbolAsc ? 'Sırala' : _sort.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: _sort != _MarketSort.symbolAsc
                          ? AppColors.accent.withValues(alpha: 0.14)
                          : AppColors.card,
                      foregroundColor: _sort != _MarketSort.symbolAsc
                          ? AppColors.accent
                          : AppColors.textPrimary,
                      side: BorderSide(
                        color: _sort != _MarketSort.symbolAsc
                            ? AppColors.accent
                            : AppColors.border,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _openFilterSheet,
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    label: Text(
                      filterCount > 0 ? 'Filtrele ($filterCount)' : 'Filtrele',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: filterCount > 0
                          ? AppColors.accent.withValues(alpha: 0.14)
                          : AppColors.card,
                      foregroundColor: filterCount > 0
                          ? AppColors.accent
                          : AppColors.textPrimary,
                      side: BorderSide(
                        color: filterCount > 0
                            ? AppColors.accent
                            : AppColors.border,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            // Hızlı Yön ve Favori Chip'leri
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: GestureDetector(
                      onTap: () =>
                          setState(() => _onlyFavorites = !_onlyFavorites),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: _onlyFavorites
                              ? AppColors.warning
                              : AppColors.card,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: _onlyFavorites
                                ? AppColors.warning
                                : AppColors.border,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _onlyFavorites
                                  ? Icons.star_rounded
                                  : Icons.star_outline_rounded,
                              size: 15,
                              color: _onlyFavorites
                                  ? Colors.white
                                  : AppColors.warning,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'Favoriler (${WatchlistStore.instance.value.length})',
                              style: TextStyle(
                                color: _onlyFavorites
                                    ? Colors.white
                                    : AppColors.muted,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  ..._TrendFilter.values.map((trend) {
                    final bool isSelected = _trendFilter == trend;
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: GestureDetector(
                        onTap: () => setState(() => _trendFilter = trend),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color:
                                isSelected ? AppColors.accent : AppColors.card,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: isSelected
                                  ? AppColors.accent
                                  : AppColors.border,
                            ),
                          ),
                          child: Text(
                            trend.label,
                            style: TextStyle(
                              color:
                                  isSelected ? Colors.white : AppColors.muted,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  '${visible.length} hisse gösteriliyor',
                  style: TextStyle(color: AppColors.muted, fontSize: 12),
                ),
                const Spacer(),
                if (filterCount > 0 || _sort != _MarketSort.symbolAsc)
                  GestureDetector(
                    onTap: () => setState(() {
                      _selectedMarketIndex = 0;
                      _trendFilter = _TrendFilter.all;
                      _onlyWithPrice = false;
                      _onlyFavorites = false;
                      _sort = _MarketSort.symbolAsc;
                    }),
                    child: const Text(
                      'Temizle',
                      style: TextStyle(
                        color: AppColors.accent,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (_stocks?.fromCache ?? false)
              OfflineBanner(cachedAt: _stocks!.cachedAt),
            _buildList(visible),
          ],
        ),
      ),
    );
  }

  Widget _buildList(List<Stock> stocks) {
    if (_stocks == null && _loading) return const LoadingBox(height: 240);
    if (_stocks == null) {
      return ErrorBox(message: _error ?? 'Hisseler alınamadı.', onRetry: _load);
    }
    if (stocks.isEmpty) {
      return const EmptyBox(
        message: 'Aramanıza veya filtrenize uyan hisse bulunamadı.',
        icon: Icons.search_off_rounded,
      );
    }
    final List<Widget> rows = [];
    for (int i = 0; i < stocks.length; i++) {
      if (i > 0) rows.add(listDivider);
      rows.add(_buildStockRow(stocks[i], _quotes[stocks[i].symbol]));
    }
    return CardBox(child: Column(children: rows));
  }

  Widget _buildStockRow(Stock stock, Quote? quote) {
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
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: Row(
          children: [
            SymbolBadge(symbol: stock.symbol),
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
                  const SizedBox(height: 3),
                  Text(
                    stock.companyName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                StockPriceText(quote: quote, fontSize: 15),
                const SizedBox(height: 3),
                Text(
                  quote == null
                      ? 'Fiyat yok'
                      : '${quote.changePercent != null ? '${formatPercent(quote.changePercent)} · ' : ''}${quote.isDelayed ? 'Gecikmeli · ' : ''}${formatShortTime(quote.asOf)}',
                  style: TextStyle(
                    color: quote == null
                        ? AppColors.muted
                        : quote.changePercent != null
                            ? priceTrendColor(quote.trend)
                            : (quote.isDelayed
                                ? AppColors.warning
                                : AppColors.muted),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: WatchlistStore.instance.isFavorite(stock.symbol)
                  ? 'Favorilerden çıkar'
                  : 'Favorilere ekle',
              visualDensity: VisualDensity.compact,
              onPressed: () => WatchlistStore.instance.toggle(stock.symbol),
              icon: Icon(
                WatchlistStore.instance.isFavorite(stock.symbol)
                    ? Icons.star_rounded
                    : Icons.star_outline_rounded,
                color: WatchlistStore.instance.isFavorite(stock.symbol)
                    ? AppColors.warning
                    : AppColors.subtle,
                size: 20,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
