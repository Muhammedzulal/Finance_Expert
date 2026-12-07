import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Telefonda gerçek sistem bildirimleri (Android/iOS) gösterir ve izin ister.
class LocalNotificationService {
  LocalNotificationService._();

  static final LocalNotificationService instance = LocalNotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  int _nextId = 100;

  Future<void> init() async {
    if (kIsWeb || _initialized) return;
    try {
      const AndroidInitializationSettings androidSettings =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      const InitializationSettings settings = InitializationSettings(
        android: androidSettings,
      );
      await _plugin.initialize(settings);
      final AndroidFlutterLocalNotificationsPlugin? androidImpl =
          _plugin.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      await androidImpl?.requestNotificationsPermission();
      _initialized = true;
    } catch (_) {}
  }

  Future<void> show({required String title, required String body}) async {
    if (kIsWeb) return;
    if (!_initialized) await init();
    try {
      const AndroidNotificationDetails androidDetails =
          AndroidNotificationDetails(
        'finance_expert_alerts',
        'Fiyat Alarmları ve İşlemler',
        channelDescription: 'Hisse fiyat alarmları ve hesap bildirimleri',
        importance: Importance.high,
        priority: Priority.high,
      );
      const NotificationDetails details = NotificationDetails(
        android: androidDetails,
      );
      await _plugin.show(_nextId++, title, body, details);
    } catch (_) {}
  }
}
