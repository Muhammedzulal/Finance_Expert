/// Uygulama ayarları.
///
/// Backend adresi derleme sırasında değiştirilebilir:
///   flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8001
///
/// Varsayılan değer: Render canlı sunucusu (https://finance-expert.onrender.com)
class AppConfig {
  static const String currentVersion = '1.2.0';
  static const int currentBuildNumber = 3;
  static const String defaultApiBaseUrl = 'https://finance-expert.onrender.com';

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
    return defaultApiBaseUrl;
  }
}
