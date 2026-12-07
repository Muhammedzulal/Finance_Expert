import 'package:flutter/material.dart';

import 'theme_controller.dart';

/// Tasarım sistemindeki renkler — Açık ve Koyu tema destekli.
class AppColors {
  static bool get _light => ThemeController.instance.isLight;

  static Color get background =>
      _light ? const Color(0xFFF3F6FB) : const Color(0xFF0B1221);
  static Color get card =>
      _light ? const Color(0xFFFFFFFF) : const Color(0xFF161F30);
  static Color get cardDark =>
      _light ? const Color(0xFFEAF0F8) : const Color(0xFF111D38);
  static Color get cardBlue =>
      _light ? const Color(0xFFE0ECFF) : const Color(0xFF15264A);
  static Color get border =>
      _light ? const Color(0xFFD5DFEE) : const Color(0xFF26334D);
  static Color get borderBlue =>
      _light ? const Color(0xFFBFD4F8) : const Color(0xFF233862);
  static Color get chip =>
      _light ? const Color(0xFFE6EEF8) : const Color(0xFF232F46);
  static Color get textPrimary =>
      _light ? const Color(0xFF0F172A) : Colors.white;

  static const Color accent = Color(0xFF10B981);
  static const Color blue = Color(0xFF2563EB);
  static const Color negative = Color(0xFFEF4444);
  static const Color warning = Color(0xFFF59E0B);
  static const Color muted = Color(0xFF7B8FA8);
  static const Color subtle = Color(0xFF64748B);
}
