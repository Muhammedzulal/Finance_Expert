import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

/// Önbellekten okunan bir API yanıtı.
class CachedPayload {
  final dynamic payload;
  final DateTime updatedAt;

  const CachedPayload(this.payload, this.updatedAt);
}

/// Offline-first önbellek: mobil cihazlarda Drift (SQLite), Web tarayıcıda
/// ek WASM dosyası gerektirmemesi için bellek içi önbellek kullanır.
class CacheDatabase extends GeneratedDatabase {
  CacheDatabase() : super(driftDatabase(name: 'finance_expert_cache'));

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => const [];

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await customStatement('''
        CREATE TABLE IF NOT EXISTS api_cache (
          cache_key TEXT NOT NULL PRIMARY KEY,
          payload TEXT NOT NULL,
          updated_at INTEGER NOT NULL
        )
      ''');
    },
  );

  Future<void> put(String key, Object? data) {
    return customStatement(
      'INSERT OR REPLACE INTO api_cache (cache_key, payload, updated_at) '
      'VALUES (?, ?, ?)',
      [key, jsonEncode(data), DateTime.now().millisecondsSinceEpoch],
    );
  }

  Future<CachedPayload?> read(String key) async {
    final QueryRow? row = await customSelect(
      'SELECT payload, updated_at FROM api_cache WHERE cache_key = ?',
      variables: [Variable.withString(key)],
    ).getSingleOrNull();
    if (row == null) return null;
    return CachedPayload(
      jsonDecode(row.read<String>('payload')),
      DateTime.fromMillisecondsSinceEpoch(row.read<int>('updated_at')),
    );
  }

  Future<void> clear() => customStatement('DELETE FROM api_cache');
}

/// Web platformunda Drift/WASM olmadan çalışan hafif bellek önbelleği.
class _WebMemoryCache {
  final Map<String, CachedPayload> _store = <String, CachedPayload>{};

  Future<void> put(String key, Object? data) async {
    _store[key] = CachedPayload(
      jsonDecode(jsonEncode(data)),
      DateTime.now(),
    );
  }

  Future<CachedPayload?> read(String key) async => _store[key];

  Future<void> clear() async => _store.clear();
}

/// Uygulama boyunca tek önbellek arayüzü.
class LocalCacheStore {
  LocalCacheStore._();

  CacheDatabase? _nativeDb;
  final _WebMemoryCache _webCache = _WebMemoryCache();

  CacheDatabase get _native => _nativeDb ??= CacheDatabase();

  Future<void> put(String key, Object? data) =>
      kIsWeb ? _webCache.put(key, data) : _native.put(key, data);

  Future<CachedPayload?> read(String key) =>
      kIsWeb ? _webCache.read(key) : _native.read(key);

  Future<void> clear() =>
      kIsWeb ? _webCache.clear() : _native.clear();
}

/// Uygulama boyunca tek veritabanı bağlantısı.
class LocalCache {
  LocalCache._();

  static final LocalCacheStore db = LocalCacheStore._();
}
