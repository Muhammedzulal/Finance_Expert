import 'dart:async';

import 'package:flutter/material.dart';

import '../data/finance_repository.dart';
import '../data/saved_news_store.dart';
import '../models/models.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'news_detail_screen.dart';

/// Alt bardaki bağımsız Haberler sekmesi: Tümü ve Kaydedilenler görünümü.
class NewsScreen extends StatefulWidget {
  const NewsScreen({super.key});

  @override
  State<NewsScreen> createState() => _NewsScreenState();
}

class _NewsScreenState extends State<NewsScreen> {
  final FinanceRepository _repo = FinanceRepository.instance;

  Loaded<List<NewsItem>>? _news;
  String? _error;
  final Map<String, NewsAnalysis?> _analyses = {};
  bool _loading = true;
  bool _showSavedOnly = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    SavedNewsStore.instance.load();
    _load();
    _timer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _load(silent: true),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final Loaded<List<NewsItem>> n = await _repo.news(limit: 25);
      if (!mounted) return;
      setState(() {
        _news = n;
        _error = null;
        _loading = false;
      });
      final List<NewsAnalysis?> results = await Future.wait(
        n.data.take(25).map((item) => _repo.analysis(item.newsId)),
      );
      if (!mounted) return;
      setState(() {
        for (int i = 0; i < results.length; i++) {
          _analyses[n.data[i].newsId] = results[i];
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (_news == null) _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ValueListenableBuilder<List<NewsItem>>(
        valueListenable: SavedNewsStore.instance,
        builder: (context, savedItems, _) {
          final List<NewsItem> items =
              _showSavedOnly ? savedItems : (_news?.data ?? const []);
          return RefreshIndicator(
            color: AppColors.accent,
            onRefresh: () => _load(),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const ScreenHeader(title: 'Haberler'),
                const SizedBox(height: 14),
                Row(
                  children: [
                    ChoiceChip(
                      selected: !_showSavedOnly,
                      checkmarkColor: Colors.white,
                      selectedColor: AppColors.accent,
                      backgroundColor: AppColors.card,
                      side: BorderSide(
                        color: !_showSavedOnly
                            ? AppColors.accent
                            : AppColors.border,
                      ),
                      label: Text(
                        'Tümü',
                        style: TextStyle(
                          color: !_showSavedOnly
                              ? Colors.white
                              : AppColors.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onSelected: (_) => setState(() => _showSavedOnly = false),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      selected: _showSavedOnly,
                      checkmarkColor: Colors.white,
                      selectedColor: AppColors.accent,
                      backgroundColor: AppColors.card,
                      side: BorderSide(
                        color: _showSavedOnly
                            ? AppColors.accent
                            : AppColors.border,
                      ),
                      label: Text(
                        'Kaydedilenler (${savedItems.length})',
                        style: TextStyle(
                          color: _showSavedOnly
                              ? Colors.white
                              : AppColors.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onSelected: (_) => setState(() => _showSavedOnly = true),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (!_showSavedOnly && (_news?.fromCache ?? false))
                  OfflineBanner(cachedAt: _news?.cachedAt),
                if (!_showSavedOnly && _loading && _news == null)
                  const LoadingBox(height: 160)
                else if (!_showSavedOnly && _error != null && _news == null)
                  ErrorBox(message: _error!, onRetry: () => _load())
                else if (items.isEmpty)
                  EmptyBox(
                    message: _showSavedOnly
                        ? 'Henüz kaydettiğiniz bir haber yok.'
                        : 'Henüz haber kaydı yok.',
                    icon: _showSavedOnly
                        ? Icons.bookmark_border_rounded
                        : Icons.newspaper_outlined,
                  )
                else
                  ...items.map(_buildNewsCard),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildNewsCard(NewsItem item) {
    final NewsAnalysis? analysis = _analyses[item.newsId];
    final AnalysisImpact? primaryImpact =
        (analysis != null && analysis.isCompleted && analysis.impacts.isNotEmpty)
            ? analysis.impacts.first
            : null;
    final bool saved = SavedNewsStore.instance.isSaved(item.newsId);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => NewsDetailScreen(item: item, analysis: analysis),
          ),
        ),
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(16),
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
                  const SizedBox(width: 8),
                  if (item.symbols.isNotEmpty)
                    Pill(text: item.symbols.first, color: AppColors.accent),
                  const Spacer(),
                  if (saved)
                    const Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: Icon(
                        Icons.bookmark_rounded,
                        color: AppColors.accent,
                        size: 16,
                      ),
                    ),
                  Text(
                    formatShortTime(item.publishedAt),
                    style: TextStyle(color: AppColors.subtle, fontSize: 11),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                item.title,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  height: 1.35,
                ),
              ),
              if (primaryImpact != null) ...[
                const SizedBox(height: 8),
                Builder(
                  builder: (_) {
                    final style = impactStyle(primaryImpact.direction);
                    return Row(
                      children: [
                        Pill(
                          text: style.label,
                          color: style.color,
                          icon: style.icon,
                        ),
                        if (!analysis!.isRuleBased) ...[
                          const SizedBox(width: 8),
                          Text(
                            'Dayanak %${(primaryImpact.confidence * 100).round()}',
                            style: TextStyle(
                              color: AppColors.subtle,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ],
              if (analysis?.summary != null &&
                  analysis!.summary!.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  analysis.summary!,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.muted,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
