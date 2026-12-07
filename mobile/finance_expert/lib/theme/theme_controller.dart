import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Uygulama genelinde Açık / Koyu tema yönetimi (kalıcı olarak saklanır).
class ThemeController extends ValueNotifier<ThemeMode> {
  ThemeController._() : super(ThemeMode.dark);

  static final ThemeController instance = ThemeController._();
  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static const String _key = 'app_theme_mode';

  bool get isLight => value == ThemeMode.light;
  bool get isDark => value != ThemeMode.light;

  Future<void> load() async {
    try {
      final String? saved = await _storage.read(key: _key);
      if (saved == 'light') {
        value = ThemeMode.light;
      } else {
        value = ThemeMode.dark;
      }
    } catch (_) {}
  }

  Future<void> setLight(bool light) async {
    value = light ? ThemeMode.light : ThemeMode.dark;
    try {
      await _storage.write(key: _key, value: light ? 'light' : 'dark');
    } catch (_) {}
  }

  Future<void> toggle() => setLight(!isLight);
}
