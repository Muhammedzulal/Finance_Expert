import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'local_cache.dart';

/// Kaydedilen haberleri cihazda kalıcı olarak saklar.
class SavedNewsStore extends ValueNotifier<List<NewsItem>> {
  SavedNewsStore._() : super(const []);

  static final SavedNewsStore instance = SavedNewsStore._();
  static const String _cacheKey = 'saved_news_items_v1';

  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final CachedPayload? cached = await LocalCache.db.read(_cacheKey);
      if (cached?.payload is List) {
        value = (cached!.payload as List).map(NewsItem.fromJson).toList();
      }
    } catch (_) {}
  }

  bool isSaved(String newsId) => value.any((n) => n.newsId == newsId);

  Future<bool> toggle(NewsItem item) async {
    await load();
    final List<NewsItem> list = List<NewsItem>.from(value);
    final int idx = list.indexWhere((n) => n.newsId == item.newsId);
    final bool nowSaved;
    if (idx >= 0) {
      list.removeAt(idx);
      nowSaved = false;
    } else {
      list.insert(0, item);
      nowSaved = true;
    }
    value = list;
    await _persist();
    return nowSaved;
  }

  Future<void> _persist() async {
    try {
      final List<Map<String, dynamic>> raw = value
          .map(
            (n) => {
              'news_id': n.newsId,
              'source': n.source,
              'title': n.title,
              'summary': n.summary,
              'url': n.url,
              'published_at': n.publishedAt?.toUtc().toIso8601String(),
              'symbols': n.symbols,
            },
          )
          .toList();
      await LocalCache.db.put(_cacheKey, raw);
    } catch (_) {}
  }
}
