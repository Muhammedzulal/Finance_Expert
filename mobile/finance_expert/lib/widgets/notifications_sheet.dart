import 'package:flutter/material.dart';

import '../data/finance_repository.dart';
import '../data/local_cache.dart';
import '../models/models.dart';
import '../models/price_alert.dart';
import '../services/price_alert_service.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';

/// Bildirimler paneli: tekil silme ve tümünü silme destekli.
Future<void> showNotificationsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (_) => const _NotificationsSheet(),
  );
}

class _NotificationItem {
  final String id;
  final IconData icon;
  final Color color;
  final String text;
  final String time;
  final bool unread;

  const _NotificationItem({
    required this.id,
    required this.icon,
    required this.color,
    required this.text,
    required this.time,
    this.unread = false,
  });
}

class _NotificationsSheet extends StatefulWidget {
  const _NotificationsSheet();

  @override
  State<_NotificationsSheet> createState() => _NotificationsSheetState();
}

class _NotificationsSheetState extends State<_NotificationsSheet> {
  static const String _dismissedKey = 'dismissed_notifications_v1';

  List<_NotificationItem>? _items;
  Set<String> _dismissedIds = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _ago(DateTime? t) {
    if (t == null) return '';
    final Duration d = DateTime.now().difference(t.toLocal());
    if (d.inMinutes < 1) return 'Az önce';
    if (d.inMinutes < 60) return '${d.inMinutes} dk önce';
    if (d.inHours < 24) return '${d.inHours} saat önce';
    if (d.inDays == 1) return 'Dün';
    return '${d.inDays} gün önce';
  }

  Future<Set<String>> _readDismissed() async {
    try {
      final CachedPayload? cached = await LocalCache.db.read(_dismissedKey);
      if (cached?.payload is List) {
        return (cached!.payload as List).map((e) => e.toString()).toSet();
      }
    } catch (_) {}
    return {};
  }

  Future<void> _saveDismissed() async {
    try {
      await LocalCache.db.put(_dismissedKey, _dismissedIds.toList());
    } catch (_) {}
  }

  Future<void> _deleteItem(_NotificationItem item) async {
    _dismissedIds.add(item.id);
    setState(() {
      _items = _items?.where((i) => i.id != item.id).toList();
    });
    await _saveDismissed();
  }

  Future<void> _deleteAll() async {
    final List<_NotificationItem> current = _items ?? const [];
    for (final _NotificationItem item in current) {
      _dismissedIds.add(item.id);
    }
    setState(() => _items = []);
    await _saveDismissed();
  }

  Future<void> _load() async {
    _dismissedIds = await _readDismissed();
    final List<_NotificationItem> items = [];
    final PriceAlertService alerts = PriceAlertService.instance;
    await alerts.load();
    for (final PriceAlertEvent e in alerts.events.take(15)) {
      final String id = 'alert:${e.symbol}:${e.at.toIso8601String()}';
      if (_dismissedIds.contains(id)) continue;
      items.add(
        _NotificationItem(
          id: id,
          icon: e.isUpper
              ? Icons.trending_up_rounded
              : Icons.trending_down_rounded,
          color: e.isUpper ? AppColors.accent : AppColors.negative,
          text: e.message,
          time: _ago(e.at),
          unread: !e.read,
        ),
      );
    }
    await alerts.markAllRead();
    final bool hadAlerts = items.isNotEmpty;
    try {
      final List<Trade> trades =
          (await FinanceRepository.instance.trades(limit: 8)).data;
      for (int i = 0; i < trades.length; i++) {
        final Trade t = trades[i];
        final String id = 'trade:${t.tradeId}';
        if (_dismissedIds.contains(id)) continue;
        items.add(
          _NotificationItem(
            id: id,
            icon: Icons.account_balance_wallet_outlined,
            color: t.isBuy ? AppColors.blue : AppColors.negative,
            text:
                '${t.quantity} adet ${t.symbol} hisse ${t.isBuy ? 'alım' : 'satış'} emriniz gerçekleşti (${formatMoney(t.grossAmount)}).',
            time: _ago(t.executedAt),
            unread: !hadAlerts && i < 3,
          ),
        );
      }
    } catch (_) {}

    if (!_dismissedIds.contains('sys:welcome')) {
      items.add(
        const _NotificationItem(
          id: 'sys:welcome',
          icon: Icons.check_rounded,
          color: AppColors.accent,
          text: 'Hesabınıza ₺100.000 sanal bakiye tanımlandı.',
          time: 'Hesap açılışı',
        ),
      );
    }
    if (!_dismissedIds.contains('sys:login')) {
      items.add(
        const _NotificationItem(
          id: 'sys:login',
          icon: Icons.lock_outline_rounded,
          color: AppColors.warning,
          text: 'Hesabınıza bu cihazdan giriş yapıldı.',
          time: 'Bu oturum',
        ),
      );
    }
    if (mounted) setState(() => _items = items);
  }

  @override
  Widget build(BuildContext context) {
    final List<_NotificationItem>? items = _items;
    final int unread = items?.where((i) => i.unread).length ?? 0;
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.75,
      ),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 44,
              height: 5,
              decoration: BoxDecoration(
                color: AppColors.subtle,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Bildirimler',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      items == null
                          ? 'Yükleniyor...'
                          : items.isEmpty
                              ? 'Tüm bildirimler temizlendi'
                              : (unread > 0
                                  ? '$unread okunmamış bildirim'
                                  : '${items.length} bildirim'),
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (items != null && items.isNotEmpty)
                TextButton(
                  onPressed: _deleteAll,
                  child: const Text(
                    'Tümünü Sil',
                    style: TextStyle(
                      color: AppColors.negative,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: Icon(Icons.close_rounded, color: AppColors.textPrimary),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (items == null)
            const Padding(
              padding: EdgeInsets.all(28),
              child: Center(
                child: CircularProgressIndicator(color: AppColors.accent),
              ),
            )
          else if (items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text(
                  'Hiç bildiriminiz yok.',
                  style: TextStyle(color: AppColors.muted, fontSize: 14),
                ),
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (_, index) {
                  final _NotificationItem item = items[index];
                  return Dismissible(
                    key: ValueKey(item.id),
                    direction: DismissDirection.endToStart,
                    onDismissed: (_) => _deleteItem(item),
                    background: Container(
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 18),
                      decoration: BoxDecoration(
                        color: AppColors.negative.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Icon(
                        Icons.delete_outline_rounded,
                        color: AppColors.negative,
                      ),
                    ),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppColors.background,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: item.unread
                              ? AppColors.accent.withValues(alpha: 0.5)
                              : AppColors.border,
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: item.color.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(11),
                            ),
                            child: Icon(item.icon, color: item.color, size: 19),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.text,
                                  style: TextStyle(
                                    color: AppColors.textPrimary,
                                    fontSize: 13,
                                    height: 1.35,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  item.time,
                                  style: const TextStyle(
                                    color: AppColors.muted,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Sil',
                            onPressed: () => _deleteItem(item),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: AppColors.muted,
                              size: 19,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
