import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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

  // Oturum süresi yaklaşırken veya 401 alınınca refresh token ile sessizce yenile.
  ApiClient.instance.onRefreshToken = () =>
      AuthService.instance.refreshSession();

  // Token tamamen iptal edildiyse veya yenilenemiyorsa giriş ekranına gönder.
  // Kurulu fiyat alarmları ve bildirim tercihleri korunur.
  bool handlingExpiry = false;
  ApiClient.instance.onUnauthorized = () async {
    // Aynı anda dönen birden çok 401 tek bir çıkışa dönüşür.
    if (handlingExpiry || !AuthService.instance.isLoggedIn) return;
    handlingExpiry = true;
    try {
      await AuthService.instance.logout(preserveAlerts: true);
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

  // Kayıtlı oturum varsa doğrudan ana ekrana geçilir (gerekirse token yenilenir).
  final bool loggedIn = await AuthService.instance.restoreSession();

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
        final bool isLight = mode == ThemeMode.light;
        final SystemUiOverlayStyle overlayStyle = isLight
            ? SystemUiOverlayStyle.dark.copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: const Color(0xFFFFFFFF),
                systemNavigationBarIconBrightness: Brightness.dark,
              )
            : SystemUiOverlayStyle.light.copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: const Color(0xFF161F30),
                systemNavigationBarIconBrightness: Brightness.light,
              );
        SystemChrome.setSystemUIOverlayStyle(overlayStyle);

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: MaterialApp(
            title: 'Finance Expert',
            debugShowCheckedModeBanner: false,
            navigatorKey: navigatorKey,
            themeMode: mode,
            theme: ThemeData.light().copyWith(
              scaffoldBackgroundColor: const Color(0xFFF3F6FB),
              cardColor: const Color(0xFFFFFFFF),
              dividerColor: const Color(0xFFD5DFEE),
              colorScheme: ThemeData.light().colorScheme.copyWith(
                primary: AppColors.accent,
                secondary: AppColors.blue,
                surface: Colors.white,
                onSurface: const Color(0xFF0F172A),
              ),
              appBarTheme: const AppBarTheme(
                backgroundColor: Color(0xFFF3F6FB),
                foregroundColor: Color(0xFF0F172A),
                elevation: 0,
              ),
              dialogTheme: const DialogThemeData(
                backgroundColor: Color(0xFFFFFFFF),
              ),
              bottomSheetTheme: const BottomSheetThemeData(
                backgroundColor: Color(0xFFFFFFFF),
              ),
            ),
            darkTheme: ThemeData.dark().copyWith(
              scaffoldBackgroundColor: const Color(0xFF0B1221),
              cardColor: const Color(0xFF161F30),
              dividerColor: const Color(0xFF26334D),
              colorScheme: ThemeData.dark().colorScheme.copyWith(
                primary: AppColors.accent,
                secondary: AppColors.accent,
                surface: const Color(0xFF161F30),
                onSurface: Colors.white,
              ),
              appBarTheme: const AppBarTheme(
                backgroundColor: Color(0xFF0B1221),
                foregroundColor: Colors.white,
                elevation: 0,
              ),
              dialogTheme: const DialogThemeData(
                backgroundColor: Color(0xFF161F30),
              ),
              bottomSheetTheme: const BottomSheetThemeData(
                backgroundColor: Color(0xFF161F30),
              ),
            ),
            home: loggedIn
                ? const MainScreen()
                : LoginScreen(
                    sessionExpired: AuthService.instance.restoredSessionExpired,
                  ),
          ),
        );
      },
    );
  }
}
