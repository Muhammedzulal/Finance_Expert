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

/// Para Yatır ekranı: Sadece eklenecek tutar ve para ekleme butonu.
class DepositScreen extends StatefulWidget {
  const DepositScreen({super.key});

  @override
  State<DepositScreen> createState() => _DepositScreenState();
}

class _DepositScreenState extends State<DepositScreen> {
  final TextEditingController _amount = TextEditingController();

  double? _cash;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadBalance();
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _loadBalance() async {
    try {
      final Valuation v = (await FinanceRepository.instance.valuation()).data;
      if (mounted) setState(() => _cash = v.cashBalance);
    } catch (_) {}
  }

  double? get _amountValue {
    final String raw = _amount.text.trim();
    final String normalized = raw.contains(',')
        ? raw.replaceAll('.', '').replaceAll(',', '.')
        : raw;
    return double.tryParse(normalized);
  }

  Future<void> _submit() async {
    final double? amount = _amountValue;
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Geçerli bir tutar girin.');
      return;
    }
    if (amount > 10000000) {
      setState(() => _error = 'Tek seferde en fazla 10.000.000 ₺ eklenebilir.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final double newBalance = await FinanceRepository.instance.deposit(amount);
      AppEvents.portfolioChanged.value++;
      unawaited(
        LocalNotificationService.instance.showIfEnabled(
          category: 'balance',
          title: 'Bakiye Eklendi',
          body:
              'Cüzdanınıza ${formatMoney(amount)} eklendi. Yeni nakit bakiye: ${formatMoney(newBalance)}',
        ),
      );
      if (!mounted) return;
      setState(() => _cash = newBalance);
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
                'Bakiye Eklendi',
                style: TextStyle(color: AppColors.textPrimary, fontSize: 18),
              ),
            ],
          ),
          content: Text(
            '${formatMoney(amount)} cüzdanınıza eklendi.\n'
            'Yeni nakit bakiye: ${formatMoney(newBalance)}',
            style: TextStyle(color: AppColors.muted, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text(
                'Tamam',
                style: TextStyle(color: AppColors.accent),
              ),
            ),
          ],
        ),
      );
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Para ekleme işlemi tamamlanamadı.');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const ScreenHeader(
              title: 'Para Yatır',
              leading: BackSquareButton(),
              trailing: SizedBox.shrink(),
            ),
            const SizedBox(height: 22),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.cardBlue,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppColors.borderBlue),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Mevcut Nakit Bakiye',
                    style: TextStyle(color: AppColors.muted, fontSize: 13),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _cash == null ? 'Yükleniyor...' : formatMoney(_cash),
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'Eklenecek Para Miktarı',
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
              ],
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
              decoration: InputDecoration(
                hintText: 'Örn: 10000',
                hintStyle: TextStyle(color: AppColors.subtle, fontSize: 16),
                suffixText: '₺',
                suffixStyle: const TextStyle(
                  color: AppColors.accent,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
                filled: true,
                fillColor: AppColors.card,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 16,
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
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [1000, 5000, 10000, 50000].map((val) {
                return ActionChip(
                  backgroundColor: AppColors.chip,
                  side: BorderSide(color: AppColors.border),
                  label: Text(
                    '+${formatMoney(val.toDouble())}',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onPressed: () {
                    setState(() {
                      _amount.text = val.toString();
                      _error = null;
                    });
                  },
                );
              }).toList(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 14),
              Text(
                _error!,
                style: const TextStyle(color: AppColors.negative, fontSize: 13),
              ),
            ],
            const SizedBox(height: 24),
            SizedBox(
              height: 54,
              child: ElevatedButton.icon(
                onPressed: _submitting ? null : _submit,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                icon: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.add_circle_outline_rounded),
                label: Text(
                  _submitting ? 'Ekleniyor...' : 'Para Ekle',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
