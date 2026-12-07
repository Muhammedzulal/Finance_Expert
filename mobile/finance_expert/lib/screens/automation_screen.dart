import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../data/finance_repository.dart';
import '../models/models.dart';
import '../services/api_client.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';
import '../widgets/common.dart';

/// Şu fiyattan AL · Şu fiyattan SAT (Al-Sat Otomasyonu) kurma ve yönetme ekranı.
class AutomationScreen extends StatefulWidget {
  final String? initialSymbol;

  const AutomationScreen({super.key, this.initialSymbol});

  @override
  State<AutomationScreen> createState() => _AutomationScreenState();
}

class _AutomationScreenState extends State<AutomationScreen> {
  final FinanceRepository _repo = FinanceRepository.instance;
  final TextEditingController _qtyCtrl = TextEditingController(text: '1');
  final TextEditingController _buyCtrl = TextEditingController();
  final TextEditingController _sellCtrl = TextEditingController();
  final TextEditingController _stopLossCtrl = TextEditingController();

  List<Stock> _stocks = const [];
  List<TradeAutomation> _automations = const [];
  String? _symbol;
  Quote? _quote;
  Valuation? _valuation;
  bool _repeatCycle = false;
  bool _loading = true;
  bool _loadingQuote = false;
  bool _submitting = false;
  bool _refreshing = false;
  String? _error;
  Timer? _autoRefreshTimer;

  @override
  void initState() {
    super.initState();
    _symbol = widget.initialSymbol;
    _qtyCtrl.addListener(_onInputChanged);
    _buyCtrl.addListener(_onInputChanged);
    _sellCtrl.addListener(_onInputChanged);
    _stopLossCtrl.addListener(_onInputChanged);
    _load();
    _autoRefreshTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _refreshSilently(),
    );
  }

  void _onInputChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    _qtyCtrl.dispose();
    _buyCtrl.dispose();
    _sellCtrl.dispose();
    _stopLossCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshSilently() async {
    if (!mounted || _refreshing || _submitting) return;
    _refreshing = true;
    try {
      final String? sym = _symbol;
      Valuation? valuation = _valuation;
      List<TradeAutomation> autos = _automations;
      Quote? quote = _quote;
      try {
        valuation = (await _repo.valuation()).data;
      } catch (_) {}
      try {
        autos = await _repo.automations();
      } catch (_) {}
      if (sym != null) {
        try {
          quote = (await _repo.quote(sym)).data;
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _valuation = valuation;
        _automations = autos;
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
      List<TradeAutomation> autos = const [];
      try {
        valuation = (await _repo.valuation()).data;
      } catch (_) {}
      try {
        autos = await _repo.automations();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _stocks = stocks.data.where((s) => s.isActive).toList();
        _valuation = valuation;
        _automations = autos;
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
    final String? sym = _symbol;
    if (sym == null) return;
    setState(() => _loadingQuote = true);
    try {
      final Loaded<Quote?> q = await _repo.quote(sym);
      if (!mounted || sym != _symbol) return;
      setState(() => _quote = q.data);
    } catch (_) {
      if (!mounted) return;
      setState(() => _quote = null);
    } finally {
      if (mounted) setState(() => _loadingQuote = false);
    }
  }

  double? _parsePrice(TextEditingController c) {
    final String raw = c.text.trim();
    if (raw.isEmpty) return null;
    final String norm = raw.contains(',')
        ? raw.replaceAll('.', '').replaceAll(',', '.')
        : raw;
    return double.tryParse(norm);
  }

  int get _quantity => int.tryParse(_qtyCtrl.text.trim()) ?? 0;
  double? get _buyPrice => _parsePrice(_buyCtrl);
  double? get _sellPrice => _parsePrice(_sellCtrl);
  double? get _stopLossPrice => _parsePrice(_stopLossCtrl);
  int get _ownedQuantity =>
      _symbol == null ? 0 : (_valuation?.quantityOf(_symbol!) ?? 0);

  void _fillPercent(TextEditingController ctrl, double pct) {
    final double? base = _quote?.price;
    if (base == null || base <= 0) return;
    final double target = base * (1 + pct / 100);
    ctrl.text = target.toStringAsFixed(2);
    setState(() => _error = null);
  }

  String? _validate() {
    if (_symbol == null) return 'Bir hisse seçin.';
    if (_quantity <= 0) return 'Adet en az 1 olmalı.';
    final double? bp = _buyPrice;
    final double? sp = _sellPrice;
    final double? sl = _stopLossPrice;
    if (_buyCtrl.text.trim().isNotEmpty && (bp == null || bp <= 0)) {
      return 'Geçerli bir alım fiyatı girin.';
    }
    if (_sellCtrl.text.trim().isNotEmpty && (sp == null || sp <= 0)) {
      return 'Geçerli bir satım hedef fiyatı girin.';
    }
    if (_stopLossCtrl.text.trim().isNotEmpty && (sl == null || sl <= 0)) {
      return 'Geçerli bir zarar durdur fiyatı girin.';
    }
    if (bp == null && sp == null && sl == null) {
      return 'En az bir alım, satım veya zarar durdur fiyatı girin.';
    }
    if (bp != null && sp != null && sp <= bp) {
      return 'Satım hedef fiyatı alım fiyatından yüksek olmalı.';
    }
    if (bp != null && sl != null && sl >= bp) {
      return 'Zarar durdur fiyatı alım fiyatından düşük olmalı.';
    }
    if (sp != null && sl != null && sl >= sp) {
      return 'Zarar durdur fiyatı satım hedef fiyatından düşük olmalı.';
    }
    if (_repeatCycle && (bp == null || (sp == null && sl == null))) {
      return 'Döngüsel otomasyon için hem alım hem satım hedefi girin.';
    }
    if (bp == null && _valuation != null && _quantity > _ownedQuantity) {
      return 'Yalnızca satım otomasyonu için portföyünüzde en az $_quantity adet olmalı (mevcut: $_ownedQuantity).';
    }
    if (bp != null &&
        _valuation != null &&
        bp * _quantity > _valuation!.cashBalance) {
      return 'Alım tutarı kullanılabilir nakit bakiyenizden (${formatMoney(_valuation!.cashBalance)}) fazla.';
    }
    return null;
  }

  Future<void> _submit() async {
    final String? problem = _validate();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final TradeAutomation created = await _repo.createAutomation(
        symbol: _symbol!,
        quantity: _quantity,
        buyPrice: _buyPrice,
        sellPrice: _sellPrice,
        stopLossPrice: _stopLossPrice,
        repeatCycle: _repeatCycle,
      );
      AppEvents.portfolioChanged.value++;
      if (!mounted) return;
      showAppSnack(
        context,
        '${created.symbol} için otomasyon kuruldu (${created.statusLabel}).',
      );
      _buyCtrl.clear();
      _sellCtrl.clear();
      _stopLossCtrl.clear();
      setState(() => _repeatCycle = false);
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Otomasyon oluşturulamadı.');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _cancel(TradeAutomation item) async {
    try {
      await _repo.cancelAutomation(item.automationId);
      if (mounted) {
        showAppSnack(context, '${item.symbol} otomasyonu iptal edildi.');
      }
      await _load();
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message, error: true);
    }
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
            : RefreshIndicator(
                color: AppColors.accent,
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    const ScreenHeader(
                      title: 'Al-Sat Otomasyonu',
                      leading: BackSquareButton(),
                      trailing: SizedBox.shrink(),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Belirlediğin fiyata gelince otomatik alsın, hedef fiyata ulaşınca otomatik satsın.',
                      style: TextStyle(color: AppColors.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 18),
                    _label('Hisse'),
                    _buildStockSelector(),
                    const SizedBox(height: 14),
                    _buildLiveInfoBar(),
                    const SizedBox(height: 16),
                    _label('İşlem Adedi'),
                    _buildQuantityField(),
                    const SizedBox(height: 16),
                    _buildPriceInputCard(
                      title: 'Alım Fiyatı (Opsiyonel)',
                      subtitle: 'Fiyat bu seviyeye veya altına inince otomatik AL',
                      icon: Icons.south_west_rounded,
                      color: AppColors.accent,
                      controller: _buyCtrl,
                      hint: _quote == null
                          ? 'Örn: 240.00'
                          : (_quote!.price * 0.97).toStringAsFixed(2),
                      quickPercents: const [-2, -5, -10],
                    ),
                    const SizedBox(height: 12),
                    _buildPriceInputCard(
                      title: 'Satım / Kâr Al Fiyatı (Opsiyonel)',
                      subtitle: 'Fiyat bu seviyeye veya üzerine çıkınca otomatik SAT',
                      icon: Icons.north_east_rounded,
                      color: AppColors.blue,
                      controller: _sellCtrl,
                      hint: _quote == null
                          ? 'Örn: 265.00'
                          : (_quote!.price * 1.05).toStringAsFixed(2),
                      quickPercents: const [3, 5, 10],
                    ),
                    const SizedBox(height: 12),
                    _buildPriceInputCard(
                      title: 'Zarar Durdur / Stop-Loss (Opsiyonel)',
                      subtitle: 'Alım sonrası fiyat bu seviyeye düşerse zararı kes',
                      icon: Icons.shield_outlined,
                      color: AppColors.negative,
                      controller: _stopLossCtrl,
                      hint: _quote == null
                          ? 'Örn: 225.00'
                          : (_quote!.price * 0.92).toStringAsFixed(2),
                      quickPercents: const [-3, -5, -8],
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.card,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.autorenew_rounded,
                            color: AppColors.accent,
                            size: 20,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Döngüsel Otomasyon',
                                  style: TextStyle(
                                    color: AppColors.textPrimary,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  'Satış tamamlandıktan sonra yeniden alım hedefini bekle',
                                  style: TextStyle(
                                    color: AppColors.muted,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Switch(
                            value: _repeatCycle,
                            onChanged: (v) => setState(() => _repeatCycle = v),
                            thumbColor: const WidgetStatePropertyAll(
                              Colors.white,
                            ),
                            activeTrackColor: AppColors.accent,
                            inactiveTrackColor: AppColors.switchInactiveTrack,
                            trackOutlineColor: const WidgetStatePropertyAll(
                              Colors.transparent,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    _buildStrategyPreview(),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: const TextStyle(
                          color: AppColors.negative,
                          fontSize: 13,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: ElevatedButton.icon(
                        onPressed: _submitting || _loadingQuote ? null : _submit,
                        icon: _submitting
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.auto_mode_rounded, size: 20),
                        label: const Text(
                          'Otomasyonu Başlat',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.accent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 28),
                    SectionTitle('Kurulu Otomasyonlar (${_automations.length})'),
                    const SizedBox(height: 12),
                    if (_automations.isEmpty)
                      const EmptyBox(
                        message:
                            'Henüz kurulu al-sat otomasyonun yok. Yukarıdan hedef fiyatlarını girip hemen başlatabilirsin.',
                        icon: Icons.auto_mode_rounded,
                      )
                    else
                      ..._automations.map(_buildAutomationCard),
                  ],
                ),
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

  Widget _buildStockSelector() {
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
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 14,
                    ),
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

  Widget _buildLiveInfoBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.cardBlue,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.borderBlue),
      ),
      child: Row(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Güncel Fiyat',
                style: TextStyle(color: AppColors.muted, fontSize: 11.5),
              ),
              const SizedBox(height: 2),
              _loadingQuote
                  ? Text(
                      'Yükleniyor...',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.bold,
                      ),
                    )
                  : StockPriceText(quote: _quote, fontSize: 16),
            ],
          ),
          const Spacer(),
          if (_valuation != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  'Nakit: ${formatMoney(_valuation!.cashBalance)}',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Portföyde: $_ownedQuantity adet',
                  style: TextStyle(color: AppColors.muted, fontSize: 11.5),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildQuantityField() {
    return TextField(
      controller: _qtyCtrl,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      style: TextStyle(color: AppColors.textPrimary, fontSize: 16),
      decoration: InputDecoration(
        filled: true,
        fillColor: AppColors.card,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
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

  Widget _buildPriceInputCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required TextEditingController controller,
    required String hint,
    required List<double> quickPercents,
  }) {
    return Container(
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
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, color: color, size: 17),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: TextStyle(color: AppColors.muted, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: controller,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
            ],
            style: TextStyle(color: AppColors.textPrimary, fontSize: 15),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: TextStyle(color: AppColors.subtle, fontSize: 14),
              suffixText: '₺',
              suffixStyle: TextStyle(
                color: color,
                fontWeight: FontWeight.bold,
                fontSize: 15,
              ),
              filled: true,
              fillColor: AppColors.background,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 12,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: AppColors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: color, width: 1.4),
              ),
            ),
          ),
          if (_quote != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                for (final double p in quickPercents)
                  ActionChip(
                    label: Text(p > 0 ? '+%${p.toInt()}' : '-%${(-p).toInt()}'),
                    labelStyle: TextStyle(
                      color: color,
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                    ),
                    backgroundColor: color.withValues(alpha: 0.12),
                    side: BorderSide(color: color.withValues(alpha: 0.35)),
                    onPressed: () => _fillPercent(controller, p),
                  ),
                if (controller.text.isNotEmpty)
                  ActionChip(
                    label: const Text('Temizle'),
                    labelStyle: TextStyle(
                      color: AppColors.muted,
                      fontSize: 11.5,
                    ),
                    backgroundColor: AppColors.chip,
                    side: BorderSide(color: AppColors.border),
                    onPressed: () => setState(() => controller.clear()),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStrategyPreview() {
    final double? bp = _buyPrice;
    final double? sp = _sellPrice;
    final double? sl = _stopLossPrice;
    final int qty = _quantity;

    final List<String> steps = [];
    if (bp != null) {
      steps.add(
        '1) ${_symbol ?? ''} ${formatMoney(bp)} veya altına inince $qty adet otomatik AL (${formatMoney(bp * qty)}).',
      );
    }
    if (sp != null) {
      final String stepNo = bp != null ? '2)' : '1)';
      steps.add(
        '$stepNo ${formatMoney(sp)} veya üzerine çıkınca $qty adet otomatik SAT (${formatMoney(sp * qty)}).',
      );
    }
    if (sl != null) {
      steps.add(
        '• ${formatMoney(sl)} veya altına düşerse zarar durdur ile otomatik SAT.',
      );
    }
    if (_repeatCycle && bp != null && (sp != null || sl != null)) {
      steps.add('• Satış sonrası döngü başa sarar ve tekrar alım beklenir.');
    }

    double? projectedProfit;
    double? projectedPct;
    if (bp != null && sp != null && bp > 0 && qty > 0) {
      projectedProfit = (sp - bp) * qty;
      projectedPct = ((sp - bp) / bp) * 100;
    }

    return CardBox(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.route_rounded,
                color: AppColors.accent,
                size: 18,
              ),
              const SizedBox(width: 8),
              Text(
                'Otomasyon Özeti',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              if (projectedProfit != null && projectedPct != null)
                Pill(
                  text:
                      '+${formatMoney(projectedProfit)} (${formatPercent(projectedPct)})',
                  color: AppColors.accent,
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (steps.isEmpty)
            Text(
              'Yukarıdan en az bir alım veya satım fiyatı girerek otomasyon adımlarını gör.',
              style: TextStyle(color: AppColors.muted, fontSize: 12.5),
            )
          else
            for (final String s in steps)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  s,
                  style: TextStyle(
                    color: AppColors.textBody,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildAutomationCard(TradeAutomation a) {
    final Color statusColor = a.status == 'COMPLETED'
        ? AppColors.accent
        : a.status == 'WAITING_BUY'
            ? AppColors.blue
            : a.status == 'WAITING_SELL'
                ? AppColors.warning
                : a.status == 'FAILED'
                    ? AppColors.negative
                    : AppColors.muted;

    final List<String> targets = [
      if (a.buyPrice != null) 'Al: ${formatMoney(a.buyPrice)}',
      if (a.sellPrice != null) 'Sat: ${formatMoney(a.sellPrice)}',
      if (a.stopLossPrice != null) 'Stop: ${formatMoney(a.stopLossPrice)}',
    ];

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
                      Pill(text: a.statusLabel, color: statusColor),
                      if (a.repeatCycle)
                        const Pill(text: 'Döngülü', color: AppColors.accent),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    targets.join('  ·  '),
                    style: TextStyle(
                      color: AppColors.muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (a.cyclesCompleted > 0) ...[
                    const SizedBox(height: 3),
                    Text(
                      'Tamamlanan döngü: ${a.cyclesCompleted}',
                      style: TextStyle(color: AppColors.subtle, fontSize: 11),
                    ),
                  ],
                  if (a.errorMessage != null && a.errorMessage!.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      a.errorMessage!,
                      style: const TextStyle(
                        color: AppColors.negative,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (a.isActive)
              TextButton(
                onPressed: () => _cancel(a),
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
