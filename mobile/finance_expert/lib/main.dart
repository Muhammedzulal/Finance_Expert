import 'package:flutter/material.dart';

import 'app_state.dart';
import 'screens/login_screen.dart';
import 'screens/main_screen.dart';
import 'services/api_client.dart';
import 'services/auth_service.dart';
import 'services/local_notification_service.dart';
import 'theme/app_colors.dart';
import 'theme/theme_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ThemeController.instance.load();
  await LocalNotificationService.instance.init();

  // Kayıtlı oturum varsa doğrudan ana ekrana geçilir (internet gerekmez).
  final bool loggedIn = await AuthService.instance.restoreSession();

  // Token süresi dolarsa kullanıcıyı giriş ekranına gönder.
  bool handlingExpiry = false;
  ApiClient.instance.onUnauthorized = () async {
    // Aynı anda dönen birden çok 401 tek bir çıkışa dönüşür.
    if (handlingExpiry || !AuthService.instance.isLoggedIn) return;
    handlingExpiry = true;
    try {
      await AuthService.instance.logout();
      navigatorKey.currentState?.pushAndRemoveUntil(
        MaterialPageRoute(
          builder: (_) => const LoginScreen(sessionExpired: true),
        ),
        (route) => false,
      );
    } finally {
      handlingExpiry = false;
    }
  };

  runApp(FinanceExpertApp(loggedIn: loggedIn));
}

class FinanceExpertApp extends StatelessWidget {
  final bool loggedIn;

  const FinanceExpertApp({super.key, required this.loggedIn});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeController.instance,
      builder: (context, mode, _) {
        return MaterialApp(
          title: 'Finance Expert',
          debugShowCheckedModeBanner: false,
          navigatorKey: navigatorKey,
          themeMode: mode,
          theme: ThemeData.light().copyWith(
            scaffoldBackgroundColor: const Color(0xFFF3F6FB),
            colorScheme: ThemeData.light().colorScheme.copyWith(
              primary: AppColors.accent,
              secondary: AppColors.blue,
              surface: Colors.white,
            ),
            appBarTheme: const AppBarTheme(
              backgroundColor: Color(0xFFF3F6FB),
              foregroundColor: Color(0xFF0F172A),
              elevation: 0,
            ),
          ),
          darkTheme: ThemeData.dark().copyWith(
            scaffoldBackgroundColor: const Color(0xFF0B1221),
            colorScheme: ThemeData.dark().colorScheme.copyWith(
              primary: AppColors.accent,
              secondary: AppColors.accent,
            ),
            appBarTheme: const AppBarTheme(
              backgroundColor: Color(0xFF0B1221),
              foregroundColor: Colors.white,
              elevation: 0,
            ),
          ),
          home: loggedIn
              ? const MainScreen()
              : LoginScreen(
                  sessionExpired: AuthService.instance.restoredSessionExpired,
                ),
        );
      },
    );
  }
}
