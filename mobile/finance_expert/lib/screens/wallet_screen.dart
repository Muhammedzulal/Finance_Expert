import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/finance_repository.dart';
import '../models/models.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/portfolio_allocation_chart.dart';
import 'automation_screen.dart';
import 'deposit_screen.dart';
import 'stock_detail_screen.dart';
import 'trade_screen.dart';

/// Sanal Cüzdan: portföy değeri, kâr/zarar, varlıklar ve işlem geçmişi.
class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key});

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen> {
  final FinanceRepository _repo = FinanceRepository.instance;

  Loaded<Valuation>? _valuation;
  Loaded<List<Trade>>? _trades;
  List<LimitOrder> _limitOrders = const [];
  List<TradeAutomation> _automations = const [];
  String? _error;
  bool _loading = true;
  Timer? _autoRefreshTimer;

  @override
  void initState() {
    super.initState();
    AppEvents.portfolioChanged.addListener(_load);
    _load();
    // Her 20 saniyede bir portföy değerlemesini sessizce yenile.
    _autoRefreshTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _load(silent: true),
    );
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    AppEvents.portfolioChanged.removeListener(_load);
    super.dispose();
  }

  bool _refreshing = false;

  Future<void> _load({bool silent = false}) async {
    if (!mounted || _refreshing) return;
    _refreshing = true;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final Loaded<Valuation> valuation = await _repo.valuation();
      Loaded<List<Trade>>? trades;
      List<LimitOrder>? limitOrders;
      List<TradeAutomation>? automations;
      try {
        trades = await _repo.trades(limit: 10);
      } catch (_) {
        trades = null;
      }
      try {
        limitOrders = await _repo.limitOrders();
      } catch (_) {
        limitOrders = null;
      }
      try {
        automations = await _repo.automations();
      } catch (_) {
        automations = null;
      }
      if (!mounted) return;
      setState(() {
        _valuation = valuation;
        // İşlem geçmişi alınamadıysa eldeki liste korunur.
        _trades = trades ?? _trades;
        if (limitOrders != null) _limitOrders = limitOrders;
        if (automations != null) _automations = automations;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      if (silent && _valuation != null) return;
      setState(() => _error = e.toString());
    } finally {
      _refreshing = false;
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _cancelLimitOrder(LimitOrder order) async {
    try {
      await _repo.cancelLimitOrder(order.orderId);
      if (mounted) showAppSnack(context, '${order.symbol} emri iptal edildi.');
      await _load();
    } catch (_) {
      if (mounted) showAppSnack(context, 'Emir iptal edilemedi.', error: true);
    }
  }

  Future<void> _cancelAutomation(TradeAutomation auto) async {
    try {
      await _repo.cancelAutomation(auto.automationId);
      if (mounted) {
        showAppSnack(context, '${auto.symbol} otomasyonu iptal edildi.');
      }
      await _load();
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Otomasyon iptal edilemedi.', error: true);
      }
    }
  }

  void _openAutomation() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AutomationScreen()),
    ).then((_) => _load(silent: true));
  }

  void _openTrade(bool isBuy) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => TradeScreen(initialIsBuy: isBuy)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: RefreshIndicator(
        color: AppColors.accent,
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(20.0),
          children: [
            const ScreenHeader(title: 'Sanal Cüzdanım'),
            const SizedBox(height: 24),
            if (_valuation?.fromCache ?? false)
              OfflineBanner(cachedAt: _valuation!.cachedAt),
            if (_valuation == null && _loading)
              const LoadingBox(height: 200)
            else if (_valuation == null)
              ErrorBox(
                message: _error ?? 'Cüzdan bilgisi alınamadı.',
                onRetry: _load,
              )
            else ...[
              _buildSummaryCard(_valuation!.data),
              const SizedBox(height: 18),
              _buildButtons(),
              const SizedBox(height: 18),
              PortfolioAllocationCard(valuation: _valuation!.data),
              if (_valuation!.data.warnings.isNotEmpty) ...[
                const SizedBox(height: 14),
                _buildWarnings(_valuation!.data.warnings),
              ],
              const SizedBox(height: 28),
              Row(
                children: [
                  Expanded(
                    child: SectionTitle(
                      'Al-Sat Otomasyonları (${_automations.where((a) => a.isActive).length})',
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _openAutomation,
                    icon: const Icon(
                      Icons.auto_mode_rounded,
                      size: 16,
                      color: AppColors.accent,
                    ),
                    label: const Text(
                      'Otomasyon Kur',
                      style: TextStyle(
                        color: AppColors.accent,
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _buildAutomations(),
              const SizedBox(height: 28),
              SectionTitle(
                'Bekleyen Emirler (${_limitOrders.where((o) => o.isPending).length})',
              ),
              const SizedBox(height: 14),
              _buildPendingOrders(),
              const SizedBox(height: 28),
              const SectionTitle('Varlıklarım'),
              const SizedBox(height: 14),
              _buildPositions(_valuation!.data),
              const SizedBox(height: 28),
              const SectionTitle('Son İşlemler'),
              const SizedBox(height: 14),
              _buildTrades(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryCard(Valuation v) {
    final double? pnl = v.unrealizedPnl;
    final double? pnlPercent = v.unrealizedPnlPercent;
    final bool positive = (pnl ?? 0) >= 0;
    final Color pnlColor = pnl == null
        ? AppColors.muted
        : (positive ? AppColors.accent : AppColors.negative);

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
        border: Border.all(color: AppColors.borderBlue),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Toplam Portföy Değeri',
            style: TextStyle(color: AppColors.muted, fontSize: 13),
          ),
          const SizedBox(height: 10),
          Text(
            formatMoney(v.displayTotal),
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 30,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (!v.isComplete)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Bazı hisselerin fiyatı olmadığı için maliyet üzerinden gösteriliyor.',
                style: TextStyle(color: AppColors.warning, fontSize: 11),
              ),
            ),
          const SizedBox(height: 16),
          Divider(color: AppColors.border, height: 1),
          const SizedBox(height: 14),
          _summaryRow('Nakit', formatMoney(v.cashBalance)),
          const SizedBox(height: 8),
          _summaryRow(
            'Gerçekleşmemiş kâr / zarar',
            pnl == null
                ? '—'
                : '${formatMoney(pnl)} (${formatPercent(pnlPercent)})',
            color: pnlColor,
          ),
          const SizedBox(height: 8),
          _summaryRow(
            'Gerçekleşen kâr / zarar',
            formatMoney(v.realizedPnl),
            color: v.realizedPnl >= 0 ? AppColors.accent : AppColors.negative,
          ),
        ],
      ),
    );
  }

  Widget _summaryRow(String label, String value, {Color? color}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(color: AppColors.muted, fontSize: 13),
        ),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: color ?? AppColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildButtons() {
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 48,
            child: OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const DepositScreen()),
              ),
              style: OutlinedButton.styleFrom(
                backgroundColor: AppColors.accent.withValues(alpha: 0.12),
                foregroundColor: AppColors.accent,
                side: BorderSide(color: AppColors.accent.withValues(alpha: 0.5)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const Text(
                'Para Yatır',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: SizedBox(
            height: 48,
            child: ElevatedButton(
              onPressed: () => _openTrade(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const Text(
                'Hisse Al',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: SizedBox(
            height: 48,
            child: OutlinedButton(
              onPressed: () => _openTrade(false),
              style: OutlinedButton.styleFrom(
                backgroundColor: AppColors.negative.withValues(alpha: 0.12),
                foregroundColor: AppColors.negative,
                side: BorderSide(color: AppColors.negative.withValues(alpha: 0.5)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const Text(
                'Hisse Sat',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWarnings(List<String> warnings) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        warnings.join('\n'),
        style: TextStyle(color: AppColors.warning, fontSize: 12),
      ),
    );
  }

  Widget _buildPositions(Valuation v) {
    if (v.positions.isEmpty) {
      return const EmptyBox(
        message: 'Henüz hisseniz yok. "Hisse Al" ile ilk işleminizi yapın.',
        icon: Icons.account_balance_wallet_outlined,
      );
    }
    final List<Widget> rows = [];
    for (int i = 0; i < v.positions.length; i++) {
      if (i > 0) rows.add(listDivider);
      rows.add(_buildPositionRow(v.positions[i]));
    }
    return CardBox(child: Column(children: rows));
  }

  Widget _buildPositionRow(ValuedPosition p) {
    final double? pnlPercent = p.unrealizedPnlPercent;
    final PriceTrend trend = pnlPercent == null
        ? PriceTrend.neutral
        : pnlPercent > 0.0001
            ? PriceTrend.up
            : pnlPercent < -0.0001
                ? PriceTrend.down
                : PriceTrend.neutral;
    final Color trendColor = priceTrendColor(trend);
    final IconData? arrow = trend == PriceTrend.up
        ? Icons.arrow_upward_rounded
        : trend == PriceTrend.down
            ? Icons.arrow_downward_rounded
            : null;
    return InkWell(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => StockDetailScreen(symbol: p.symbol)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: Row(
          children: [
            SymbolBadge(symbol: p.symbol),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.symbol,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${p.quantity} adet · ort. ${formatMoney(p.averageCost)}',
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      formatMoney(p.marketValue ?? p.costBasis),
                      style: TextStyle(
                        color: pnlPercent == null
                            ? AppColors.textPrimary
                            : trendColor,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (pnlPercent != null && arrow != null) ...[
                      const SizedBox(width: 3),
                      Icon(arrow, color: trendColor, size: 16),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  pnlPercent == null ? 'Fiyat yok' : formatPercent(pnlPercent),
                  style: TextStyle(
                    color: pnlPercent == null ? AppColors.muted : trendColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAutomations() {
    final List<TradeAutomation> active =
        _automations.where((a) => a.isActive).toList();
    if (active.isEmpty) {
      return const EmptyBox(
        message:
            'Aktif al-sat otomasyonun yok. "Otomasyon Kur" ile şu fiyattan al, şu fiyattan sat kuralı ekleyebilirsin.',
        icon: Icons.auto_mode_rounded,
      );
    }
    final List<Widget> rows = [];
    for (int i = 0; i < active.length; i++) {
      if (i > 0) rows.add(listDivider);
      final TradeAutomation a = active[i];
      final Color stColor =
          a.status == 'WAITING_BUY' ? AppColors.blue : AppColors.warning;
      final List<String> parts = [
        if (a.buyPrice != null) 'Al: ${formatMoney(a.buyPrice)}',
        if (a.sellPrice != null) 'Sat: ${formatMoney(a.sellPrice)}',
        if (a.stopLossPrice != null) 'Stop: ${formatMoney(a.stopLossPrice)}',
      ];
      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              SymbolBadge(symbol: a.symbol),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '${a.symbol} · ${a.quantity} adet',
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Pill(text: a.statusLabel, color: stColor),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      parts.join(' · '),
                      style: TextStyle(color: AppColors.muted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => _cancelAutomation(a),
                child: const Text(
                  'İptal',
                  style: TextStyle(
                    color: AppColors.negative,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return CardBox(child: Column(children: rows));
  }

  Widget _buildPendingOrders() {
    final List<LimitOrder> pending =
        _limitOrders.where((o) => o.isPending).toList();
    if (pending.isEmpty) {
      return const EmptyBox(
        message: 'Bekleyen limit veya stop-loss emriniz yok.',
        icon: Icons.schedule_rounded,
      );
    }
    final List<Widget> rows = [];
    for (int i = 0; i < pending.length; i++) {
      if (i > 0) rows.add(listDivider);
      final LimitOrder o = pending[i];
      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              SymbolBadge(symbol: o.symbol),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '${o.symbol} · ${o.quantity} adet',
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Pill(text: 'Bekliyor', color: AppColors.warning),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${o.typeLabel} · Hedef: ${formatMoney(o.triggerPrice)}',
                      style: TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => _cancelLimitOrder(o),
                child: const Text(
                  'İptal',
                  style: TextStyle(
                    color: AppColors.negative,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return CardBox(child: Column(children: rows));
  }

  Widget _buildTrades() {
    final List<Trade>? trades = _trades?.data;
    if (trades == null) {
      return const EmptyBox(message: 'İşlem geçmişi alınamadı.');
    }
    if (trades.isEmpty) {
      return const EmptyBox(
        message: 'Henüz işlem yapmadınız.',
        icon: Icons.receipt_long_outlined,
      );
    }
    final List<Widget> rows = [];
    for (int i = 0; i < trades.length; i++) {
      if (i > 0) rows.add(listDivider);
      final Trade t = trades[i];
      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: (t.isBuy ? AppColors.blue : AppColors.negative)
                      .withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  t.isBuy ? Icons.south_west_rounded : Icons.north_east_rounded,
                  color: t.isBuy ? AppColors.blue : AppColors.negative,
                  size: 18,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${t.symbol} · ${t.isBuy ? 'Alış' : 'Satış'}',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${t.quantity} adet × ${formatMoney(t.executionPrice)} · ${formatShortTime(t.executedAt)}',
                      style: TextStyle(color: AppColors.muted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              Text(
                formatMoney(t.grossAmount),
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return CardBox(child: Column(children: rows));
  }
}
