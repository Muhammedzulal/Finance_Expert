import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// Uygulama ayarları.
///
/// Backend adresi derleme sırasında değiştirilebilir:
///   flutter run --dart-define=API_BASE_URL=http://192.168.1.20:8001
///
/// Varsayılan değer:
/// - Android emülatöründe: http://10.0.2.2:8001 (bilgisayarın localhost'u)
/// - Web, Windows/macOS/Linux masaüstü ve iOS simülatöründe:
///   http://127.0.0.1:8001
class AppConfig {
  /// Uygulama varsayılan olarak gerçek backend'e bağlanır.
  /// Her zaman demo verisiyle açmak için:
  ///   flutter run --dart-define=DEMO_MODE=true
  static const bool forceDemo = bool.fromEnvironment(
    'DEMO_MODE',
    defaultValue: false,
  );

  /// Demo modu: backend'e bağlanmadan, uygulama içindeki örnek verilerle
  /// çalışır. Giriş ekranındaki "Demo hesabıyla dene" ile açılır,
  /// çıkış yapınca kapanır.
  static bool demoMode = forceDemo;

  static const String _definedApiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: '',
  );

  static String get apiBaseUrl {
    if (_definedApiBaseUrl.isNotEmpty) return _definedApiBaseUrl;
    final bool androidEmulator =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    return androidEmulator ? 'http://10.0.2.2:8001' : 'http://127.0.0.1:8001';
  }
}
