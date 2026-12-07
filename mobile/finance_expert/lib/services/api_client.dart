import 'dart:convert';
import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../config.dart';
import '../data/demo_backend.dart';

/// Ekranlarda doğrudan gösterilebilecek Türkçe hata.
class ApiException implements Exception {
  final String message;
  final int? statusCode;

  /// Backend'in sabit hata kodu (ör. INSUFFICIENT_FUNDS).
  /// Önce yanıttaki "code" alanı, yoksa "detail" başındaki kod kullanılır.
  final String? code;

  /// Sunucuya hiç ulaşılamadıysa true (internet yok, backend kapalı...)
  final bool isNetworkError;

  /// İstek gönderildi ama yanıt gelmedi (zaman aşımı / bağlantı koptu).
  /// POST isteklerinde sunucunun işlemi yapıp yapmadığı bilinemez.
  final bool outcomeUnknown;

  /// Sunucu yanıt verdi ama beklenen biçimde değil (HTML hata sayfası vb.)
  final bool isBadResponse;

  ApiException(
    this.message, {
    this.statusCode,
    this.code,
    this.isNetworkError = false,
    this.outcomeUnknown = false,
    this.isBadResponse = false,
  });

  /// Önbellekteki veriye geri dönülebilecek hata mı?
  bool get canUseCache =>
      isNetworkError || isBadResponse || (statusCode ?? 0) >= 500;

  /// Aynı isteği kısa süre sonra tekrar denemek mantıklı mı?
  bool get isTransient =>
      isNetworkError ||
      statusCode == 502 ||
      statusCode == 503 ||
      statusCode == 504;

  @override
  String toString() => message;
}

/// JWT'nin "exp" alanını okur (imza doğrulaması sunucuda yapılır).
DateTime? jwtExpiry(String token) {
  final List<String> parts = token.split('.');
  if (parts.length != 3) return null;
  try {
    final dynamic payload = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    final dynamic exp = payload is Map ? payload['exp'] : null;
    if (exp is num) {
      return DateTime.fromMillisecondsSinceEpoch(
        (exp * 1000).round(),
        isUtc: true,
      );
    }
  } catch (_) {
    // Çözülemeyen token: süresi bilinmiyor kabul edilir.
  }
  return null;
}

/// Token'ın süresi dolmuş mu (saat farkı için 30 sn pay bırakılır)?
bool isTokenExpired(
  String token, {
  Duration leeway = const Duration(seconds: 30),
}) {
  final DateTime? exp = jwtExpiry(token);
  if (exp == null) return false;
  return DateTime.now().toUtc().isAfter(exp.subtract(leeway));
}

/// Token'ın süresi yakında dolacak mı (proaktif yenileme için)?
bool isTokenExpiringSoon(
  String token, {
  Duration threshold = const Duration(days: 2),
}) {
  final DateTime? exp = jwtExpiry(token);
  if (exp == null) return false;
  return DateTime.now().toUtc().isAfter(exp.subtract(threshold));
}

/// Tüm HTTP isteklerinin geçtiği tek Dio istemcisi.
///
/// - Oturum açıksa her isteğe `Authorization: Bearer <JWT>` ekler.
/// - Süresi dolmuş veya yaklaşan token'ı arka planda otomatik yeniler.
/// - 401 alındığında oturumu kapatmadan önce token'ı bir kez yenilemeyi dener.
/// - GET isteklerini geçici hatalarda (ağ, 502/503/504) iki kez daha dener.
/// - Aynı anda gelen aynı GET isteklerini tek isteğe indirir.
class ApiClient {
  ApiClient._() {
    dio = Dio(
      BaseOptions(
        baseUrl: AppConfig.apiBaseUrl,
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(seconds: 20),
        headers: {
          'Accept': 'application/json',
          'X-Device-Name': _deviceLabel(),
        },
      ),
    );
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final bool skipRefresh =
              options.extra[_skipRefreshKey] == true ||
              _isAuthEndpoint(options.path);
          String? currentToken = token;
          if (!skipRefresh &&
              currentToken != null &&
              currentToken.isNotEmpty &&
              (isTokenExpired(currentToken) ||
                  isTokenExpiringSoon(currentToken))) {
            final bool refreshed = await _tryRefreshToken();
            if (refreshed) {
              currentToken = token;
            }
          }
          if (currentToken != null &&
              currentToken.isNotEmpty &&
              !isTokenExpired(currentToken)) {
            options.headers['Authorization'] = 'Bearer $currentToken';
            options.extra[_sentTokenKey] = currentToken;
          }
          handler.next(options);
        },
        onError: (error, handler) async {
          if (error.response?.statusCode == 401) {
            final RequestOptions req = error.requestOptions;
            final bool canRetryRefresh =
                req.extra[_retriedRefreshKey] != true &&
                req.extra[_skipRefreshKey] != true &&
                !_isAuthEndpoint(req.path) &&
                token != null;
            if (canRetryRefresh) {
              final bool refreshed = await _tryRefreshToken();
              final String? freshToken = token;
              if (refreshed && freshToken != null && freshToken.isNotEmpty) {
                try {
                  req.headers['Authorization'] = 'Bearer $freshToken';
                  req.extra[_sentTokenKey] = freshToken;
                  req.extra[_retriedRefreshKey] = true;
                  final Response<dynamic> retried = await dio.fetch<dynamic>(
                    req,
                  );
                  return handler.resolve(retried);
                } on DioException catch (retryError) {
                  if (retryError.response?.statusCode == 401) {
                    _handleUnauthorized(retryError);
                  }
                  return handler.next(retryError);
                }
              }
            }
            if (!lastRefreshWasNetworkError) {
              _handleUnauthorized(error);
            }
          }
          handler.next(error);
        },
      ),
    );
  }

  static final ApiClient instance = ApiClient._();

  static const String _sentTokenKey = 'fe_sent_token';
  static const String _skipRefreshKey = 'fe_skip_refresh';
  static const String _retriedRefreshKey = 'fe_retried_refresh';

  /// GET denemeleri arasındaki bekleme süreleri.
  static const List<Duration> _retryDelays = [
    Duration(milliseconds: 400),
    Duration(milliseconds: 1200),
  ];

  late final Dio dio;

  /// Bellekteki JWT. Kalıcı kopyası AuthService'te güvenli depoda tutulur.
  String? token;

  /// main.dart'ta ayarlanır: oturum gerçekten geçersizse giriş ekranına gider.
  void Function()? onUnauthorized;

  /// main.dart'ta ayarlanır: refresh token ile yeni access token alır.
  Future<bool> Function()? onRefreshToken;

  /// Son token yenileme girişimi ağ hatası yüzünden başarısız olduysa true;
  /// bu durumda kullanıcıyı haksız yere oturumdan düşürmeyiz.
  bool lastRefreshWasNetworkError = false;

  Future<bool>? _refreshFuture;

  /// Aynı anda yapılan aynı GET istekleri bu tabloda paylaşılır.
  final Map<String, Future<dynamic>> _inFlight = {};

  static bool _isAuthEndpoint(String path) =>
      path.contains('/api/v1/users/login') ||
      path.contains('/api/v1/users/register') ||
      path.contains('/api/v1/users/refresh');

  Future<bool> _tryRefreshToken() {
    final Future<bool> Function()? cb = onRefreshToken;
    if (cb == null || AppConfig.demoMode) return Future<bool>.value(false);
    final Future<bool>? running = _refreshFuture;
    if (running != null) return running;
    final Future<bool> future = cb().catchError((_) => false);
    _refreshFuture = future;
    return future.whenComplete(() => _refreshFuture = null);
  }

  /// Yalnızca o anki oturumun token'ı reddedildiyse çıkış yapılır.
  /// (Eski oturumdan kalan geç yanıt, yeni girişi bozmaz.)
  void _handleUnauthorized(DioException error) {
    final String? current = token;
    if (current == null) return; // Giriş denemesi: yanlış şifre.
    final Object? sent = error.requestOptions.extra[_sentTokenKey];
    // sent == null: token süresi dolduğu için hiç gönderilmedi.
    if (sent == null || sent == current) onUnauthorized?.call();
  }

  Future<dynamic> get(String path, {Map<String, dynamic>? query}) async {
    if (AppConfig.demoMode) {
      return DemoBackend.instance.handle('GET', path, query: query);
    }
    final String key = '$path?${_queryKey(query)}|${token ?? ''}';
    final Future<dynamic>? running = _inFlight[key];
    if (running != null) return running;
    final Future<dynamic> future = _getWithRetry(path, query);
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<dynamic> _getWithRetry(String path, Map<String, dynamic>? query) async {
    for (int attempt = 0; ; attempt++) {
      try {
        final Response<dynamic> response = await dio.get<dynamic>(
          path,
          queryParameters: query,
        );
        return _checkBody(response);
      } on DioException catch (e) {
        final ApiException error = _toApiException(e);
        if (!error.isTransient || attempt >= _retryDelays.length) throw error;
        await Future<void>.delayed(_retryDelays[attempt]);
      }
    }
  }

  /// POST istekleri otomatik tekrar edilmez (çift işlem riski).
  /// Al/sat gibi idempotent istekleri çağıran taraf aynı anahtarla tekrarlar.
  Future<dynamic> post(
    String path,
    Object? body, {
    bool skipAuthRefresh = false,
  }) async {
    if (AppConfig.demoMode) {
      return DemoBackend.instance.handle('POST', path, body: body);
    }
    try {
      final Response<dynamic> response = await dio.post<dynamic>(
        path,
        data: body,
        options: skipAuthRefresh
            ? Options(extra: const {_skipRefreshKey: true})
            : null,
      );
      return _checkBody(response);
    } on DioException catch (e) {
      throw _toApiException(e);
    }
  }

  Future<dynamic> delete(String path) async {
    if (AppConfig.demoMode) {
      return DemoBackend.instance.handle('DELETE', path);
    }
    try {
      final Response<dynamic> response = await dio.delete<dynamic>(path);
      return _checkBody(response);
    } on DioException catch (e) {
      throw _toApiException(e);
    }
  }

  static String _deviceLabel() {
    if (kIsWeb) return 'Web Tarayıcı';
    try {
      if (Platform.isAndroid) return 'Android Cihaz';
      if (Platform.isIOS) return 'iOS Cihaz';
      if (Platform.isWindows) return 'Windows Uygulama';
      if (Platform.isMacOS) return 'macOS Uygulama';
      if (Platform.isLinux) return 'Linux Uygulama';
    } catch (_) {}
    return 'Mobil Cihaz';
  }

  static String _queryKey(Map<String, dynamic>? query) {
    if (query == null || query.isEmpty) return '';
    final List<String> keys = query.keys.toList()..sort();
    return keys.map((k) => '$k=${query[k]}').join('&');
  }

  /// JSON yerine HTML/metin dönen yanıtlar (proxy hata sayfası vb.)
  static dynamic _checkBody(Response<dynamic> response) {
    final dynamic data = response.data;
    if (data is Map || data is List) return data;
    if (data is String) {
      try {
        final dynamic decoded = jsonDecode(data);
        if (decoded is Map || decoded is List) return decoded;
      } catch (_) {}
    }
    throw ApiException(
      'Sunucudan beklenmeyen bir yanıt alındı.',
      statusCode: response.statusCode,
      isBadResponse: true,
    );
  }

  ApiException _toApiException(DioException e) {
    final Response<dynamic>? response = e.response;
    if (response == null) {
      final bool sent =
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout;
      final bool timeout =
          sent || e.type == DioExceptionType.connectionTimeout;
      return ApiException(
        timeout
            ? 'Sunucu zamanında yanıt vermedi. Bağlantınızı kontrol edip tekrar deneyin.'
            : 'Sunucuya ulaşılamadı. İnternet bağlantınızı kontrol edin.',
        isNetworkError: true,
        // İstek sunucuya ulaşmış ama yanıt gelmemiş olabilir.
        outcomeUnknown: sent || e.type == DioExceptionType.unknown,
      );
    }
    final int? status = response.statusCode;
    String? detail;
    String? code;
    dynamic data = response.data;
    if (data is String) {
      try {
        data = jsonDecode(data);
      } catch (_) {}
    }
    if (data is Map) {
      if (data['code'] is String) code = data['code'] as String;
      final dynamic d = data['detail'];
      if (d is String) {
        detail = d;
      } else if (d is List && d.isNotEmpty && d.first is Map) {
        detail = (d.first as Map)['msg']?.toString();
      }
    }
    // Eski backend sürümü: kod "detail" başında ("STALE_QUOTE: ...").
    code ??= RegExp(
      r'^([A-Z][A-Z0-9_]+)(?::|$)',
    ).firstMatch(detail ?? '')?.group(1);
    return ApiException(
      _friendlyMessage(status, code, detail),
      statusCode: status,
      code: code,
      isBadResponse: data is! Map && (status ?? 0) >= 500,
    );
  }

  static String _friendlyMessage(int? status, String? code, String? detail) {
    final String d = detail ?? '';
    switch (code) {
      case 'INSUFFICIENT_FUNDS':
        return 'Yetersiz bakiye: bu işlem için cüzdanınızda yeterli para yok.';
      case 'INSUFFICIENT_POSITION':
        return 'Yetersiz hisse: satmak istediğiniz adet portföyünüzdekinden fazla.';
      case 'STALE_QUOTE':
        return 'Bu hisse için şu an güncel fiyat yok; işlem yapılamıyor. Biraz sonra tekrar deneyin.';
      case 'IDEMPOTENCY_CONFLICT':
        return 'Bu işlem anahtarı başka bir emirde kullanılmış. Lütfen tekrar deneyin.';
      case 'TRADE_CONFLICT':
        return 'İşlem kaydı çakıştı, lütfen tekrar deneyin.';
      case 'UNKNOWN_SYMBOL':
        return 'Bu hisse şu anda işlem görmüyor.';
      case 'STOCK_NOT_FOUND':
        return 'Hisse bulunamadı.';
      case 'WALLET_NOT_FOUND':
        return 'Cüzdan bulunamadı. Lütfen çıkış yapıp tekrar giriş yapın.';
      case 'INVALID_WALLET_ID':
      case 'INVALID_SYMBOL':
        return 'Uygulama geçersiz bir istek gönderdi.';
      case 'DATABASE_UNAVAILABLE':
        return 'Veritabanına şu anda ulaşılamıyor, biraz sonra tekrar deneyin.';
      case 'INTERNAL_ERROR':
      case 'POSITION_INTEGRITY_ERROR':
        return 'Bir sorun oluştu, lütfen tekrar deneyin.';
    }
    if (status == 401) {
      return d.toLowerCase().contains('sifre')
          ? 'E-posta veya şifre hatalı.'
          : 'Oturumunuzun süresi doldu, lütfen tekrar giriş yapın.';
    }
    if (status == 409 && d.toLowerCase().contains('e-posta')) {
      return 'Bu e-posta adresi zaten kayıtlı.';
    }
    if (status == 404) {
      return d.isNotEmpty && d != 'Not Found' ? d : 'Kayıt bulunamadı.';
    }
    if (status == 422) {
      return d.isNotEmpty ? 'Geçersiz bilgi: $d' : 'Girilen bilgiler geçersiz.';
    }
    if (status == 429) {
      return 'Çok fazla istek gönderildi, biraz bekleyip tekrar deneyin.';
    }
    if (status != null && status >= 500) {
      return 'Servis şu anda yanıt vermiyor, biraz sonra tekrar deneyin.';
    }
    if (d.isNotEmpty) return d;
    return 'Beklenmeyen bir hata oluştu (HTTP ${status ?? '-'}).';
  }
}
