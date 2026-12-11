import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../data/finance_repository.dart';
import '../models/models.dart';
import '../services/api_client.dart';
import '../services/local_notification_service.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';
import '../widgets/common.dart';

/// Hisse İşlemleri: Piyasa Emri + Limit Alım / Kâr Al / Zarar Durdur (Stop-Loss).
class TradeScreen extends StatefulWidget {
  final String? initialSymbol;
  final bool initialIsBuy;

  const TradeScreen({super.key, this.initialSymbol, this.initialIsBuy = true});

  @override
  State<TradeScreen> createState() => _TradeScreenState();
}

class _TradeScreenState extends State<TradeScreen> {
  final FinanceRepository _repo = FinanceRepository.instance;
  final TextEditingController _quantityController = TextEditingController(text: '1');
  final TextEditingController _limitPriceController = TextEditingController();

  late bool _isBuy = widget.initialIsBuy;

  /// 'MARKET' | 'LIMIT_BUY' | 'TAKE_PROFIT_SELL' | 'STOP_LOSS_SELL'
  String _orderType = 'MARKET';

  List<Stock> _stocks = const [];
  List<LimitOrder> _limitOrders = const [];
  String? _symbol;
  Quote? _quote;
  Valuation? _valuation;
  bool _loading = true;
  bool _loadingQuote = false;
  bool _submitting = false;
  bool _refreshing = false;
  String? _error;
  Timer? _autoRefreshTimer;

  String? _pendingKey;
  String? _pendingSignature;

  @override
  void initState() {
    super.initState();
    _symbol = widget.initialSymbol;
    _quantityController.addListener(() => setState(() {}));
    _limitPriceController.addListener(() => setState(() {}));
    _load();
    _autoRefreshTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _refreshSilently(),
    );
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    _quantityController.dispose();
    _limitPriceController.dispose();
    super.dispose();
  }

  Future<void> _refreshSilently() async {
    if (!mounted || _refreshing || _submitting) return;
    _refreshing = true;
    try {
      final String? sym = _symbol;
      Valuation? valuation = _valuation;
      List<LimitOrder> orders = _limitOrders;
      Quote? quote = _quote;
      try {
        valuation = (await _repo.valuation()).data;
      } catch (_) {}
      try {
        orders = await _repo.limitOrders();
      } catch (_) {}
      if (sym != null) {
        try {
          quote = (await _repo.quote(sym)).data;
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _valuation = valuation;
        _limitOrders = orders;
        if (sym == _symbol && quote != null) {
          _quote = quote;
        }
      });
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final Loaded<List<Stock>> stocks = await _repo.stocks();
      Valuation? valuation;
      List<LimitOrder> orders = const [];
      try {
        valuation = (await _repo.valuation()).data;
      } catch (_) {}
      try {
        orders = await _repo.limitOrders();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _stocks = stocks.data.where((s) => s.isActive).toList();
        _valuation = valuation;
        _limitOrders = orders;
        if (_symbol == null && _stocks.isNotEmpty) {
          _symbol = _stocks.first.symbol;
        }
      });
      await _loadQuote();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadQuote() async {
    final String? symbol = _symbol;
    if (symbol == null) return;
    setState(() => _loadingQuote = true);
    try {
      final Loaded<Quote?> q = await _repo.quote(symbol);
      if (!mounted || symbol != _symbol) return;
      setState(() => _quote = q.data);
    } catch (_) {
      if (!mounted) return;
      setState(() => _quote = null);
    } finally {
      if (mounted) setState(() => _loadingQuote = false);
    }
  }

  int get _quantity => int.tryParse(_quantityController.text.trim()) ?? 0;

  double? get _limitPrice {
    final String raw = _limitPriceController.text.trim();
    if (raw.isEmpty) return null;
    final String norm = raw.contains(',')
        ? raw.replaceAll('.', '').replaceAll(',', '.')
        : raw;
    return double.tryParse(norm);
  }

  double? get _effectivePrice =>
      _orderType == 'MARKET' ? _quote?.price : (_limitPrice ?? _quote?.price);

  double? get _estimatedAmount =>
      _effectivePrice == null ? null : _effectivePrice! * _quantity;

  int get _ownedQuantity =>
      _symbol == null ? 0 : (_valuation?.quantityOf(_symbol!) ?? 0);

  void _switchSide(bool isBuy) {
    setState(() {
      _isBuy = isBuy;
      _orderType = 'MARKET';
      _error = null;
    });
  }

  String? get _localProblem {
    if (_symbol == null) return 'Bir hisse seçin.';
    if (_quantity <= 0) return 'Adet en az 1 olmalı.';
    if (_orderType == 'MARKET' && _quote == null) {
      return 'Bu hisse için güncel fiyat yok; işlem yapılamaz.';
    }
    if (_orderType != 'MARKET') {
      final double? lp = _limitPrice;
      if (lp == null || lp <= 0) {
        return 'Geçerli bir hedef/limit fiyatı girin.';
      }
    }
    final double? amount = _estimatedAmount;
    if (_isBuy &&
        _valuation != null &&
        amount != null &&
        amount > _valuation!.cashBalance) {
      return 'Yetersiz bakiye: kullanılabilir nakit ${formatMoney(_valuation!.cashBalance)}.';
    }
    if (!_isBuy && _valuation != null && _quantity > _ownedQuantity) {
      return 'Yetersiz hisse: portföyünüzde $_ownedQuantity adet var.';
    }
    return null;
  }

  Future<void> _submit() async {
    final String? problem = _localProblem;
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      if (_orderType == 'MARKET') {
        final String signature = '$_symbol|$_isBuy|$_quantity';
        if (_pendingKey == null || _pendingSignature != signature) {
          _pendingKey = FinanceRepository.newIdempotencyKey();
          _pendingSignature = signature;
        }
        final Trade trade = await _repo.placeTrade(
          symbol: _symbol!,
          isBuy: _isBuy,
          quantity: _quantity,
          idempotencyKey: _pendingKey!,
        );
        _pendingKey = null;
        _pendingSignature = null;
        AppEvents.portfolioChanged.value++;
        unawaited(
          LocalNotificationService.instance.showIfEnabled(
            category: 'stock',
            title: '${trade.symbol} ${trade.isBuy ? 'Alım' : 'Satış'} İşlemi',
            body:
                '${trade.quantity} adet ${trade.symbol} ${trade.isBuy ? 'alındı' : 'satıldı'} (${formatMoney(trade.grossAmount)}).',
          ),
        );
        if (!mounted) return;
        await _showMarketSuccess(trade);
        if (mounted) Navigator.of(context).pop(true);
      } else {
        final LimitOrder order = await _repo.createLimitOrder(
          symbol: _symbol!,
          side: _isBuy ? 'BUY' : 'SELL',
          orderType: _orderType,
          quantity: _quantity,
          triggerPrice: _limitPrice!,
        );
        AppEvents.portfolioChanged.value++;
        unawaited(
          LocalNotificationService.instance.showIfEnabled(
            category: 'stock',
            title: order.status == 'EXECUTED'
                ? '${order.symbol} Emri Gerçekleşti'
                : '${order.symbol} ${order.typeLabel} Emri',
            body: order.status == 'EXECUTED'
                ? '${order.quantity} adet ${order.symbol} emriniz anında gerçekleşti.'
                : '${order.quantity} adet ${order.symbol} için ${formatMoney(order.triggerPrice)} hedefiyle emir oluşturuldu.',
          ),
        );
        if (!mounted) return;
        showAppSnack(
          context,
          order.status == 'EXECUTED'
              ? '${order.symbol} emri anında gerçekleşti!'
              : '${order.symbol} için ${order.typeLabel} emri oluşturuldu (${formatMoney(order.triggerPrice)}).',
        );
        _limitPriceController.clear();
        await _load();
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Emir gönderilemedi.');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _cancelOrder(LimitOrder order) async {
    try {
      await _repo.cancelLimitOrder(order.orderId);
      if (mounted) showAppSnack(context, 'Emir iptal edildi.');
      await _load();
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message, error: true);
    }
  }

  Future<void> _showMarketSuccess(Trade trade) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            const Icon(Icons.check_circle_rounded, color: AppColors.accent),
            const SizedBox(width: 10),
            Text(
              'İşlem gerçekleşti',
              style: TextStyle(color: AppColors.textPrimary, fontSize: 18),
            ),
          ],
        ),
        content: Text(
          '${trade.symbol} · ${trade.isBuy ? 'Alım' : 'Satım'}\n'
          '${trade.quantity} adet × ${formatMoney(trade.executionPrice)}\n'
          'Toplam: ${formatMoney(trade.grossAmount)}',
          style: TextStyle(color: AppColors.muted, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Tamam', style: TextStyle(color: AppColors.accent)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: _loading
            ? const Center(
                child: CircularProgressIndicator(color: AppColors.accent),
              )
            : ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  const ScreenHeader(
                    title: 'Al / Sat',
                    leading: BackSquareButton(),
                    trailing: SizedBox.shrink(),
                  ),
                  const SizedBox(height: 20),
                  _buildSideSwitch(),
                  const SizedBox(height: 16),
                  _buildOrderTypeSelector(),
                  const SizedBox(height: 18),
                  _label('Hisse'),
                  _buildStockDropdown(),
                  const SizedBox(height: 16),
                  _label('Adet'),
                  _buildQuantityField(),
                  if (_orderType != 'MARKET') ...[
                    const SizedBox(height: 16),
                    _label(
                      _orderType == 'LIMIT_BUY'
                          ? 'Limit Alım Fiyatı (fiyat buraya düşünce al)'
                          : _orderType == 'TAKE_PROFIT_SELL'
                              ? 'Kâr Al Fiyatı (fiyat buraya yükselince otomatik sat)'
                              : 'Zarar Durdur / Stop-Loss Fiyatı (düşüşte otomatik sat)',
                    ),
                    _buildLimitPriceField(),
                  ],
                  const SizedBox(height: 18),
                  _buildSummary(),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      style: const TextStyle(color: AppColors.negative, fontSize: 13),
                    ),
                  ],
                  const SizedBox(height: 18),
                  _buildSubmitButton(),
                  if (_limitOrders.isNotEmpty) ...[
                    const SizedBox(height: 28),
                    const SectionTitle('Limit & Stop-Loss Emirlerim'),
                    const SizedBox(height: 10),
                    ..._limitOrders.map(_buildOrderCard),
                  ],
                ],
              ),
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: TextStyle(
        color: AppColors.textPrimary,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _buildSideSwitch() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              onTap: () => _switchSide(true),
              child: Container(
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _isBuy ? AppColors.accent : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Al',
                  style: TextStyle(
                    color: _isBuy ? Colors.white : AppColors.muted,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: GestureDetector(
              onTap: () => _switchSide(false),
              child: Container(
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: !_isBuy ? AppColors.negative : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Sat',
                  style: TextStyle(
                    color: !_isBuy ? Colors.white : AppColors.muted,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrderTypeSelector() {
    final List<(String, String)> options = _isBuy
        ? const [('MARKET', 'Piyasa'), ('LIMIT_BUY', 'Limit Alım')]
        : const [
            ('MARKET', 'Piyasa'),
            ('TAKE_PROFIT_SELL', 'Kâr Al (Limit)'),
            ('STOP_LOSS_SELL', 'Zarar Durdur'),
          ];
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: options.map((o) {
        final bool selected = _orderType == o.$1;
        return ChoiceChip(
          selected: selected,
          checkmarkColor: Colors.white,
          selectedColor: AppColors.blue,
          backgroundColor: AppColors.card,
          side: BorderSide(color: selected ? AppColors.blue : AppColors.border),
          label: Text(
            o.$2,
            style: TextStyle(
              color: selected ? Colors.white : AppColors.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          onSelected: (_) => setState(() {
            _orderType = o.$1;
            _error = null;
            if (_orderType != 'MARKET' &&
                _limitPriceController.text.isEmpty &&
                _quote != null) {
              _limitPriceController.text = _quote!.price.toStringAsFixed(2);
            }
          }),
        );
      }).toList(),
    );
  }

  Widget _buildStockDropdown() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _symbol,
          isExpanded: true,
          dropdownColor: AppColors.card,
          iconEnabledColor: AppColors.muted,
          items: _stocks
              .map(
                (s) => DropdownMenuItem<String>(
                  value: s.symbol,
                  child: Text(
                    '${s.symbol} · ${s.companyName}',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
                  ),
                ),
              )
              .toList(),
          onChanged: (value) {
            setState(() {
              _symbol = value;
              _quote = null;
              _error = null;
            });
            _loadQuote();
          },
        ),
      ),
    );
  }

  Widget _buildQuantityField() {
    return TextField(
      controller: _quantityController,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      style: TextStyle(color: AppColors.textPrimary, fontSize: 16),
      decoration: InputDecoration(
        filled: true,
        fillColor: AppColors.card,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.blue, width: 1.5),
        ),
      ),
    );
  }

  Widget _buildLimitPriceField() {
    return TextField(
      controller: _limitPriceController,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
      style: TextStyle(color: AppColors.textPrimary, fontSize: 16),
      decoration: InputDecoration(
        hintText: _quote == null ? 'Örn: 300.00' : _quote!.price.toStringAsFixed(2),
        hintStyle: TextStyle(color: AppColors.subtle),
        suffixText: '₺',
        suffixStyle: const TextStyle(color: AppColors.accent, fontWeight: FontWeight.bold),
        filled: true,
        fillColor: AppColors.card,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.accent, width: 1.5),
        ),
      ),
    );
  }

  Widget _buildSummary() {
    Widget row(String label, String value, {Color? color}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: TextStyle(color: AppColors.muted, fontSize: 13)),
            Text(
              value,
              style: TextStyle(
                color: color ?? AppColors.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      );
    }

    final String priceText = _loadingQuote
        ? 'Yükleniyor...'
        : (_quote == null ? 'Fiyat yok' : formatMoney(_quote!.price));

    return CardBox(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        children: [
          row(
            'Güncel fiyat',
            priceText,
            color: _quote != null ? priceTrendColor(_quote!.trend) : null,
          ),
          row(
            'Emir türü',
            _orderType == 'MARKET'
                ? (_isBuy ? 'Piyasa Alım' : 'Piyasa Satım')
                : (_orderType == 'LIMIT_BUY'
                    ? 'Limit Alım'
                    : _orderType == 'TAKE_PROFIT_SELL'
                        ? 'Kâr Al (Otomatik Sat)'
                        : 'Zarar Durdur (Otomatik Sat)'),
            color: _isBuy ? AppColors.accent : AppColors.negative,
          ),
          row('Tahmini tutar', formatMoney(_estimatedAmount)),
          if (_valuation != null)
            _isBuy
                ? row('Kullanılabilir nakit', formatMoney(_valuation!.cashBalance))
                : row('Portföydeki adet', '$_ownedQuantity adet'),
        ],
      ),
    );
  }

  Widget _buildSubmitButton() {
    final String label = _orderType == 'MARKET'
        ? (_isBuy ? 'Al Emrini Onayla' : 'Sat Emrini Onayla')
        : 'Otomatik Emri Kaydet';
    return SizedBox(
      width: double.infinity,
      height: 54,
      child: ElevatedButton.icon(
        onPressed: _submitting || _loadingQuote ? null : _submit,
        icon: _submitting
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
              )
            : const Icon(Icons.show_chart_rounded, size: 20),
        label: Text(
          label,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.blue,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
    );
  }

  Widget _buildOrderCard(LimitOrder order) {
    final Color statusColor = order.status == 'EXECUTED'
        ? AppColors.accent
        : order.status == 'PENDING'
            ? AppColors.warning
            : AppColors.muted;
    final String statusText = order.status == 'EXECUTED'
        ? 'Gerçekleşti'
        : order.status == 'PENDING'
            ? 'Bekliyor'
            : order.status == 'CANCELLED'
                ? 'İptal'
                : 'Başarısız';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '${order.symbol} · ${order.quantity} adet',
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Pill(text: statusText, color: statusColor),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${order.typeLabel} · Hedef: ${formatMoney(order.triggerPrice)}',
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            if (order.isPending)
              TextButton(
                onPressed: () => _cancelOrder(order),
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
}
