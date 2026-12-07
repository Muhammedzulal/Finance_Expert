import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../config.dart';
import '../data/local_cache.dart';
import '../models/models.dart';
import 'api_client.dart';

/// Giriş, kayıt ve kalıcı oturum yönetimi.
///
/// Access + refresh JWT ve kullanıcı bilgisi cihazın güvenli deposunda
/// (Android Keystore / iOS Keychain) saklanır; oturum süresi yaklaşsa veya
/// dolsa bile refresh token ile sessizce yenilenir, böylece bildirimler ve
/// fiyat alarmları kesintiye uğramaz.
class AuthService {
  AuthService._();

  static final AuthService instance = AuthService._();

  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static const String _tokenKey = 'access_token';
  static const String _refreshTokenKey = 'refresh_token';
  static const String _profileKey = 'user_profile';
  static const String _demoKey = 'demo_mode';
  static const String demoEmail = 'demo@financeexpert.app';

  UserProfile? currentUser;
  String? _refreshToken;

  bool get isLoggedIn => currentUser != null && ApiClient.instance.token != null;

  /// Uygulama açılırken oturum sunucu tarafından iptal edilmiş veya refresh
  /// token da tamamen dolmuş bulunduysa true.
  bool restoredSessionExpired = false;

  /// Kayıtlı oturum varsa geri yükler.
  ///
  /// Access token süresi dolduysa hemen çıkış yapmak yerine önce refresh token
  /// ile sessizce yenilemeyi dener; geçici ağ hatasında kullanıcıyı oturumdan
  /// düşürmez (çevrimdışı önbellek ve alarmlar korunur).
  Future<bool> restoreSession() async {
    restoredSessionExpired = false;
    try {
      final String? token = await _storage.read(key: _tokenKey);
      final String? refreshToken = await _storage.read(key: _refreshTokenKey);
      final String? profileJson = await _storage.read(key: _profileKey);
      if (token == null || token.isEmpty || profileJson == null) return false;
      final bool demo =
          AppConfig.forceDemo || await _storage.read(key: _demoKey) == '1';
      final UserProfile profile = UserProfile.fromJson(jsonDecode(profileJson));
      if (profile.walletId == null) return false;

      AppConfig.demoMode = demo;
      ApiClient.instance.token = token;
      _refreshToken = refreshToken;
      currentUser = profile;

      if (demo) return true;

      if (isTokenExpired(token)) {
        final bool hasUsableRefresh =
            refreshToken != null &&
            refreshToken.isNotEmpty &&
            !isTokenExpired(refreshToken);
        if (!hasUsableRefresh) {
          restoredSessionExpired = true;
          await logout(preserveAlerts: true);
          return false;
        }
        final bool refreshed = await refreshSession();
        if (refreshed) return true;
        if (ApiClient.instance.lastRefreshWasNetworkError) {
          // Ağ geçici olarak yok: kullanıcıyı düşürmeden çevrimdışı aç;
          // internet gelince ApiClient otomatik yeniler.
          return true;
        }
        restoredSessionExpired = true;
        await logout(preserveAlerts: true);
        return false;
      }

      if (isTokenExpiringSoon(token)) {
        unawaited(refreshSession());
      }
      return true;
    } catch (_) {
      // Bozuk kayıt: temiz bir girişle devam edilir.
      ApiClient.instance.token = null;
      _refreshToken = null;
      currentUser = null;
      return false;
    }
  }

  /// Refresh token (veya hâlâ geçerliyse access token) ile oturumu yeniler.
  Future<bool> refreshSession() async {
    ApiClient.instance.lastRefreshWasNetworkError = false;
    if (AppConfig.demoMode) return true;
    final String? rt =
        _refreshToken ?? await _storage.read(key: _refreshTokenKey);
    final String? at = ApiClient.instance.token;
    final String? candidate = (rt != null && rt.isNotEmpty) ? rt : at;
    if (candidate == null || candidate.isEmpty) return false;

    try {
      final dynamic data = await ApiClient.instance.post(
        '/api/v1/users/refresh',
        {'refresh_token': candidate},
        skipAuthRefresh: true,
      );
      if (data is! Map) return false;
      final dynamic rawAccess = data['access_token'];
      if (rawAccess is! String || rawAccess.isEmpty) return false;
      final dynamic rawRefresh = data['refresh_token'];
      final String? nextRefresh =
          (rawRefresh is String && rawRefresh.isNotEmpty) ? rawRefresh : rt;

      ApiClient.instance.token = rawAccess;
      _refreshToken = nextRefresh;
      try {
        await _storage.write(key: _tokenKey, value: rawAccess);
        if (nextRefresh != null && nextRefresh.isNotEmpty) {
          await _storage.write(key: _refreshTokenKey, value: nextRefresh);
        }
      } catch (_) {}
      return true;
    } on ApiException catch (e) {
      if (e.isNetworkError || (e.statusCode ?? 0) >= 500) {
        ApiClient.instance.lastRefreshWasNetworkError = true;
      }
      return false;
    } catch (_) {
      ApiClient.instance.lastRefreshWasNetworkError = true;
      return false;
    }
  }

  /// Uygulama ön plana döndüğünde token süresi yaklaşmışsa sessizce yeniler.
  Future<void> refreshSessionIfExpiring() async {
    if (!isLoggedIn || AppConfig.demoMode) return;
    final String? current = ApiClient.instance.token;
    if (current == null || current.isEmpty) return;
    if (isTokenExpired(current) || isTokenExpiringSoon(current)) {
      await refreshSession();
    }
  }

  /// POST /api/v1/users/login, ardından GET /api/v1/users/me
  Future<UserProfile> login(String email, String password) async {
    ApiClient.instance.token = null;
    _refreshToken = null;
    currentUser = null;
    final dynamic data = await ApiClient.instance.post(
      '/api/v1/users/login',
      {'email': email.trim().toLowerCase(), 'password': password},
      skipAuthRefresh: true,
    );
    final dynamic rawToken = data is Map ? data['access_token'] : null;
    if (rawToken is! String || rawToken.isEmpty) {
      throw ApiException(
        'Giriş yanıtı okunamadı, lütfen tekrar deneyin.',
        isBadResponse: true,
      );
    }
    final String token = rawToken;
    final dynamic rawRefresh = data is Map ? data['refresh_token'] : null;
    final String? refreshToken =
        (rawRefresh is String && rawRefresh.isNotEmpty) ? rawRefresh : null;

    ApiClient.instance.token = token;
    _refreshToken = refreshToken;

    final UserProfile me;
    try {
      me = UserProfile.fromJson(
        await ApiClient.instance.get('/api/v1/users/me'),
      );
    } on ApiException {
      ApiClient.instance.token = null;
      _refreshToken = null;
      rethrow;
    } catch (_) {
      ApiClient.instance.token = null;
      _refreshToken = null;
      throw ApiException(
        'Profil bilgileri okunamadı, lütfen tekrar deneyin.',
        isBadResponse: true,
      );
    }

    currentUser = me;
    // Güvenli depoya yazılamasa da (ör. bazı masaüstü/Web ortamları)
    // oturum bu açılışta çalışır; sadece uygulama yeniden açılınca sorar.
    try {
      await _storage.write(key: _tokenKey, value: token);
      if (refreshToken != null) {
        await _storage.write(key: _refreshTokenKey, value: refreshToken);
      } else {
        await _storage.delete(key: _refreshTokenKey);
      }
      await _storage.write(key: _profileKey, value: jsonEncode(me.toJson()));
      await _storage.write(key: _demoKey, value: AppConfig.demoMode ? '1' : '0');
    } catch (_) {}
    return me;
  }

  /// Backend olmadan uygulamayı denemek için örnek verilerle giriş.
  Future<UserProfile> loginDemo() async {
    AppConfig.demoMode = true;
    try {
      return await login(demoEmail, 'demo');
    } catch (_) {
      AppConfig.demoMode = AppConfig.forceDemo;
      rethrow;
    }
  }

  /// POST /api/v1/users/register — kayıt sonrası otomatik giriş yapılır.
  /// Backend her yeni kullanıcıya 100.000 TL sanal bakiye açar.
  Future<UserProfile> register(
    String fullName,
    String email,
    String password,
  ) async {
    ApiClient.instance.token = null;
    _refreshToken = null;
    await ApiClient.instance.post(
      '/api/v1/users/register',
      {
        'full_name': fullName.trim(),
        'email': email.trim().toLowerCase(),
        'password': password,
      },
      skipAuthRefresh: true,
    );
    return login(email, password);
  }

  /// E-posta değiştiğinde yerel oturum profilini günceller.
  Future<void> updateEmail(String newEmail) async {
    final UserProfile? u = currentUser;
    if (u == null) return;
    final UserProfile updated = UserProfile(
      id: u.id,
      fullName: u.fullName,
      email: newEmail,
      walletNumber: u.walletNumber,
    );
    currentUser = updated;
    try {
      await _storage.write(
        key: _profileKey,
        value: jsonEncode(updated.toJson()),
      );
    } catch (_) {}
  }

  /// Token, kullanıcı bilgisi ve önbellek silinir.
  /// [preserveAlerts] true ise (ör. otomatik oturum sonlanması) kurulu fiyat
  /// alarmları ve bildirim tercihleri korunur.
  Future<void> logout({bool preserveAlerts = false}) async {
    ApiClient.instance.token = null;
    _refreshToken = null;
    currentUser = null;
    try {
      await _storage.delete(key: _tokenKey);
      await _storage.delete(key: _refreshTokenKey);
      await _storage.delete(key: _profileKey);
      await _storage.delete(key: _demoKey);
    } catch (_) {}
    AppConfig.demoMode = AppConfig.forceDemo;
    try {
      CachedPayload? savedAlerts;
      CachedPayload? savedEvents;
      CachedPayload? savedNotifSettings;
      if (preserveAlerts) {
        savedAlerts = await LocalCache.db.read('price_alerts');
        savedEvents = await LocalCache.db.read('price_alert_events');
        savedNotifSettings = await LocalCache.db.read('settings:notifications');
      }
      await LocalCache.db.clear();
      if (preserveAlerts) {
        if (savedAlerts != null) {
          await LocalCache.db.put('price_alerts', savedAlerts.payload);
        }
        if (savedEvents != null) {
          await LocalCache.db.put('price_alert_events', savedEvents.payload);
        }
        if (savedNotifSettings != null) {
          await LocalCache.db.put(
            'settings:notifications',
            savedNotifSettings.payload,
          );
        }
      }
    } catch (_) {}
  }
}
