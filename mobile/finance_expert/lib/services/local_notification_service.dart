import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../data/settings_store.dart';

/// Telefonda gerçek sistem bildirimleri (Android/iOS) gösterir ve izin ister.
class LocalNotificationService {
  LocalNotificationService._();

  static final LocalNotificationService instance = LocalNotificationService._();

  static const String _channelId = 'finance_expert_alerts_v2';
  static const String _channelName = 'Fiyat Alarmları ve İşlemler';
  static const String _channelDescription =
      'Hisse fiyat alarmları, alım/satım ve bakiye bildirimleri';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  int _nextId = 100;
  String? lastError;

  Future<void> init() async {
    if (kIsWeb || _initialized) return;
    try {
      const AndroidInitializationSettings androidSettings =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      const DarwinInitializationSettings iosSettings =
          DarwinInitializationSettings(
        requestAlertPermission: true,
        requestBadgePermission: true,
        requestSoundPermission: true,
      );
      const InitializationSettings settings = InitializationSettings(
        android: androidSettings,
        iOS: iosSettings,
      );
      await _plugin.initialize(settings);
      final AndroidFlutterLocalNotificationsPlugin? androidImpl =
          _plugin.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidImpl != null) {
        await androidImpl.createNotificationChannel(
          const AndroidNotificationChannel(
            _channelId,
            _channelName,
            description: _channelDescription,
            importance: Importance.max,
            playSound: true,
            enableVibration: true,
          ),
        );
      }
      _initialized = true;
      lastError = null;
    } catch (e) {
      lastError = e.toString();
    }
  }

  /// Android 13+ / iOS bildirim iznini Activity hazır olduktan sonra ister.
  Future<bool> requestPermission() async {
    if (kIsWeb) return false;
    if (!_initialized) await init();
    try {
      final AndroidFlutterLocalNotificationsPlugin? androidImpl =
          _plugin.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidImpl != null) {
        final bool? granted =
            await androidImpl.requestNotificationsPermission();
        if (granted != null) return granted;
        return await androidImpl.areNotificationsEnabled() ?? true;
      }
      final IOSFlutterLocalNotificationsPlugin? iosImpl =
          _plugin.resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin>();
      if (iosImpl != null) {
        return await iosImpl.requestPermissions(
              alert: true,
              badge: true,
              sound: true,
            ) ??
            false;
      }
      return true;
    } catch (e) {
      lastError = e.toString();
      return false;
    }
  }

  Future<bool?> areNotificationsEnabled() async {
    if (kIsWeb) return false;
    if (!_initialized) await init();
    try {
      final AndroidFlutterLocalNotificationsPlugin? androidImpl =
          _plugin.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidImpl != null) {
        return await androidImpl.areNotificationsEnabled();
      }
      return true;
    } catch (_) {
      return null;
    }
  }

  /// Kullanıcının bildirim ayarlarına ('push' + kategori) uyarak bildirim gönderir.
  Future<bool> showIfEnabled({
    required String category,
    required String title,
    required String body,
  }) async {
    try {
      final Map<String, bool> settings = await SettingsStore.read(
        'notifications',
        const {'push': true, 'stock': true, 'balance': true},
      );
      if (settings['push'] == false) return false;
      if (settings[category] == false) return false;
      return await show(title: title, body: body);
    } catch (_) {
      return false;
    }
  }

  Future<bool> show({required String title, required String body}) async {
    if (kIsWeb) return false;
    if (!_initialized) await init();
    if (!_initialized) return false;
    try {
      const AndroidNotificationDetails androidDetails =
          AndroidNotificationDetails(
        _channelId,
        _channelName,
        channelDescription: _channelDescription,
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
        visibility: NotificationVisibility.public,
        ticker: 'Finance Expert',
      );
      const DarwinNotificationDetails iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      );
      const NotificationDetails details = NotificationDetails(
        android: androidDetails,
        iOS: iosDetails,
      );
      await _plugin.show(_nextId++, title, body, details);
      lastError = null;
      return true;
    } catch (e) {
      lastError = e.toString();
      return false;
    }
  }
}
