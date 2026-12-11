import 'package:flutter/foundation.dart';

import 'local_cache.dart';

/// Kullanıcının yıldızladığı favori hisseler (İzleme Listesi / Watchlist).
class WatchlistStore extends ValueNotifier<Set<String>> {
  WatchlistStore._() : super(const {});

  static final WatchlistStore instance = WatchlistStore._();

  static const String _key = 'watchlist_symbols_v1';
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final CachedPayload? cached = await LocalCache.db.read(_key);
      if (cached?.payload is List) {
        value = (cached!.payload as List)
            .map((e) => e.toString().toUpperCase())
            .toSet();
      }
    } catch (_) {}
  }

  bool isFavorite(String symbol) => value.contains(symbol.toUpperCase());

  Future<bool> toggle(String symbol) async {
    await load();
    final String sym = symbol.toUpperCase();
    final Set<String> next = Set<String>.from(value);
    final bool added;
    if (next.contains(sym)) {
      next.remove(sym);
      added = false;
    } else {
      next.add(sym);
      added = true;
    }
    value = next;
    try {
      await LocalCache.db.put(_key, next.toList()..sort());
    } catch (_) {}
    return added;
  }

  void clearMemory() {
    _loaded = false;
    value = const {};
  }
}
