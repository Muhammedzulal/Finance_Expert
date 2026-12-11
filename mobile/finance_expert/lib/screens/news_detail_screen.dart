import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/finance_repository.dart';
import '../data/saved_news_store.dart';
import '../models/models.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'stock_detail_screen.dart';

/// Haber Detay ekranı (Furkan'ın tasarımı).
class NewsDetailScreen extends StatefulWidget {
  final NewsItem item;

  /// Liste ekranında zaten yüklendiyse tekrar istenmez.
  final NewsAnalysis? analysis;

  const NewsDetailScreen({super.key, required this.item, this.analysis});

  @override
  State<NewsDetailScreen> createState() => _NewsDetailScreenState();
}

class _NewsDetailScreenState extends State<NewsDetailScreen> {
  NewsAnalysis? _analysis;
  bool _analysisLoaded = false;
  bool _saved = false;
  Timer? _analysisTimer;

  @override
  void initState() {
    super.initState();
    SavedNewsStore.instance.load().then((_) {
      if (mounted) {
        setState(() => _saved = SavedNewsStore.instance.isSaved(widget.item.newsId));
      }
    });
    if (widget.analysis != null && widget.analysis!.isCompleted) {
      _analysis = widget.analysis;
      _analysisLoaded = true;
    } else {
      _analysis = widget.analysis;
      _loadAnalysis();
      _analysisTimer = Timer.periodic(
        const Duration(seconds: 8),
        (_) {
          if (_analysis != null && _analysis!.isCompleted) {
            _analysisTimer?.cancel();
          } else {
            _loadAnalysis();
          }
        },
      );
    }
  }

  @override
  void dispose() {
    _analysisTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadAnalysis() async {
    final NewsAnalysis? a = await FinanceRepository.instance.analysis(
      widget.item.newsId,
    );
    if (!mounted) return;
    if (a != null && a.isCompleted) {
      _analysisTimer?.cancel();
    }
    setState(() {
      _analysis = a;
      _analysisLoaded = true;
    });
  }

  String get _sourceBadge {
    final String s = widget.item.source.trim();
    if (s.toLowerCase().contains('bloomberg')) return 'BHT';
    if (s.length <= 4) return s.toUpperCase();
    return s
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(3)
        .map((w) => w[0].toUpperCase())
        .join();
  }

  String get _dateLine {
    final DateTime? d = widget.item.publishedAt?.toLocal();
    if (d == null) return '';
    final DateTime now = DateTime.now();
    final bool today =
        d.year == now.year && d.month == now.month && d.day == now.day;
    final String hm =
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    final String day = today ? 'Bugün' : formatDateTime(d).split(' ').first;
    final int words =
        '${widget.item.title} ${widget.item.summary}'.split(RegExp(r'\s+')).length;
    final int minutes = (words / 180).ceil().clamp(1, 60);
    return '$day, $hm · $minutes dk okuma';
  }

  Future<void> _share() async {
    final String text = widget.item.url.isNotEmpty
        ? '${widget.item.title}\n${widget.item.url}'
        : widget.item.title;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    showAppSnack(context, 'Haber bağlantısı panoya kopyalandı.');
  }

  @override
  Widget build(BuildContext context) {
    final NewsItem item = widget.item;
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            Row(
              children: [
                const BackSquareButton(),
                const Spacer(),
                _topButton(
                  icon: _saved
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_border_rounded,
                  label: _saved ? 'Kaydedildi' : 'Kaydet',
                  highlighted: _saved,
                  onTap: () async {
                    final bool nowSaved =
                        await SavedNewsStore.instance.toggle(widget.item);
                    if (!context.mounted) return;
                    setState(() => _saved = nowSaved);
                    showAppSnack(
                      context,
                      nowSaved
                          ? 'Haber kaydedilenlere eklendi.'
                          : 'Haber kaydedilenlerden çıkarıldı.',
                    );
                  },
                ),
                const SizedBox(width: 10),
                _topButton(
                  icon: Icons.share_outlined,
                  label: 'Paylaş',
                  onTap: _share,
                ),
              ],
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.blue,
                    borderRadius: BorderRadius.circular(10),
                  ),
                    child: Text(
                      _sourceBadge,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.source,
                        style: TextStyle(
color: AppColors.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _dateLine,
                        style: TextStyle(
                          color: AppColors.muted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Text(
              item.title,
              style: TextStyle(
color: AppColors.textPrimary,
                fontSize: 26,
                height: 1.25,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 22),
            _buildBanner(item),
            const SizedBox(height: 22),
            Text(
              item.summary.isEmpty ? 'Bu haber için özet bulunmuyor.' : item.summary,
              style: TextStyle(
                color: AppColors.textBody,
                fontSize: 15,
                height: 1.65,
              ),
            ),
            const SizedBox(height: 24),
            _buildAnalysis(),
            if (item.symbols.isNotEmpty) ...[
              const SizedBox(height: 24),
              const SectionTitle('İlgili Hisseler'),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: item.symbols
                    .map(
                      (s) => ActionChip(
                        backgroundColor: AppColors.card,
                        side: BorderSide(color: AppColors.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        avatar: const Icon(
                          Icons.show_chart_rounded,
                          size: 16,
                          color: AppColors.accent,
                        ),
                        label: Text(
                          s,
                          style: TextStyle(
color: AppColors.textPrimary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => StockDetailScreen(symbol: s),
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _topButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool highlighted = false,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: highlighted ? AppColors.accent : AppColors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 18,
              color: highlighted ? AppColors.accent : AppColors.textPrimary,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
color: AppColors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Haber kaynağında görsel olmadığı için tasarımdaki fotoğraf alanı
  /// kaynak ve ilgili hisselerle doldurulur.
  Widget _buildBanner(NewsItem item) {
    return Container(
      height: 180,
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [AppColors.cardBlue, AppColors.cardDark],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.borderBlue),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -20,
            bottom: -30,
            child: Icon(
              Icons.trending_up_rounded,
              size: 190,
              color: AppColors.blue.withValues(alpha: 0.12),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.newspaper_rounded,
                  color: AppColors.accent,
                  size: 30,
                ),
                const Spacer(),
                Text(
                  item.symbols.isEmpty ? 'Piyasa Gündemi' : item.symbols.join(' · '),
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Kaynak: ${item.source}',
                  style: TextStyle(color: AppColors.muted, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAnalysis() {
    final NewsAnalysis? a = _analysis;
    final bool completed = a != null && a.isCompleted;
    final bool ruleBased = completed && a.isRuleBased;
    Widget body;
    if (!_analysisLoaded) {
      body = Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: AppColors.accent,
            ),
          ),
          const SizedBox(width: 10),
          Text(
            'AI yorumu yükleniyor...',
            style: TextStyle(color: AppColors.muted, fontSize: 13),
          ),
        ],
      );
    } else if (!completed) {
      final String statusText = a?.status == 'processing'
          ? 'Yapay zekâ bu haberi şu an analiz ediyor...'
          : a?.status == 'failed'
              ? 'Bu haber için yapay zekâ analizi üretilemedi.'
              : 'Bu haber analiz sırasında bekliyor, kısa süre içinde güncellenecek.';
      body = Row(
        children: [
          Icon(
            a?.status == 'failed'
                ? Icons.info_outline_rounded
                : Icons.hourglass_top_rounded,
            color: AppColors.muted,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              statusText,
              style: TextStyle(color: AppColors.muted, fontSize: 13, height: 1.4),
            ),
          ),
        ],
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (a.summary != null)
            Text(
              a.summary!,
              style: TextStyle(
                color: AppColors.textBody,
                fontSize: 14,
                height: 1.55,
              ),
            ),
          for (final AnalysisImpact i in a.impacts) ...[
            const SizedBox(height: 14),
            Builder(
              builder: (_) {
                final style = impactStyle(i.direction);
                final int confPct = (i.confidence * 100).round().clamp(0, 100);
                return Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: style.color.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          InkWell(
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) =>
                                    StockDetailScreen(symbol: i.symbol),
                              ),
                            ),
                            child: Text(
                              i.symbol,
                              style: TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Pill(
                            text: style.label,
                            color: style.color,
                            icon: style.icon,
                          ),
                        ],
                      ),
                      if (!a.isRuleBased) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Text(
                              'Dayanak gücü',
                              style: TextStyle(
                                color: AppColors.subtle,
                                fontSize: 11.5,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: i.confidence.clamp(0.0, 1.0),
                                  minHeight: 5,
                                  backgroundColor: AppColors.border,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    style.color,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '%$confPct',
                              style: TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ],
                      if (i.reason.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                          i.reason,
                          style: TextStyle(
                            color: AppColors.textBody,
                            fontSize: 13,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      );
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: completed && !ruleBased
              ? AppColors.accent.withValues(alpha: 0.35)
              : AppColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                ruleBased ? Icons.notes_rounded : Icons.auto_awesome_rounded,
                color: ruleBased ? AppColors.muted : AppColors.accent,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  ruleBased ? 'Otomatik Özet' : 'Haberin Olası Etkisi (AI)',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (!completed)
                IconButton(
                  tooltip: 'Analizi yenile',
                  visualDensity: VisualDensity.compact,
                  onPressed: _loadAnalysis,
                  icon: Icon(
                    Icons.refresh_rounded,
                    color: AppColors.accent,
                    size: 19,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          body,
          const SizedBox(height: 14),
          Text(
            ruleBased
                ? 'Bu özet, haber yapay zekâ ile analiz edilmeden otomatik kurallarla oluşturulmuştur. Yatırım tavsiyesi değildir.'
                : (a?.disclaimer?.isNotEmpty == true
                    ? a!.disclaimer!
                    : 'Yatırım tavsiyesi değildir. Haberlerin olası etkilerine ilişkin bilgilendirme amaçlı otomatik analizdir; kişisel yatırım danışmanlığı sunmaz.'),
            style: TextStyle(color: AppColors.subtle, fontSize: 11, height: 1.4),
          ),
        ],
      ),
    );
  }
}
