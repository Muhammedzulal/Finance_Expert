import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';

import '../app_state.dart';
import '../data/finance_repository.dart';
import '../models/models.dart';
import '../services/auth_service.dart';
import '../services/update_service.dart';
import '../theme/app_colors.dart';
import '../theme/theme_controller.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'login_screen.dart';
import 'notification_settings_screen.dart';
import 'security_screen.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  final ImagePicker _picker = ImagePicker();

  Valuation? _valuation;
  String? _avatarPath;

  String get _avatarKey {
    final int uid = AuthService.instance.currentUser?.id ?? 0;
    return 'profile_avatar_path_$uid';
  }

  @override
  void initState() {
    super.initState();
    AppEvents.portfolioChanged.addListener(_loadValuation);
    _loadValuation();
    _loadAvatar();
  }

  @override
  void dispose() {
    AppEvents.portfolioChanged.removeListener(_loadValuation);
    super.dispose();
  }

  Future<void> _loadValuation() async {
    try {
      final Loaded<Valuation> res = await FinanceRepository.instance.valuation();
      if (mounted) setState(() => _valuation = res.data);
    } catch (_) {}
  }

  Future<void> _loadAvatar() async {
    try {
      final String? saved = await _storage.read(key: _avatarKey);
      if (mounted && saved != null && saved.isNotEmpty) {
        setState(() => _avatarPath = saved);
      }
    } catch (_) {}
  }

  Future<void> _pickAvatar() async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 85,
      );
      if (picked == null) return;
      await _storage.write(key: _avatarKey, value: picked.path);
      if (mounted) {
        setState(() => _avatarPath = picked.path);
        showAppSnack(context, 'Profil resmi güncellendi.');
      }
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'Profil resmi seçilemedi.', error: true);
      }
    }
  }

  Future<void> _removeAvatar() async {
    try {
      await _storage.delete(key: _avatarKey);
    } catch (_) {}
    if (mounted) {
      setState(() => _avatarPath = null);
      showAppSnack(context, 'Profil resmi kaldırıldı.');
    }
  }

  void _showAvatarOptions() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_library_outlined, color: AppColors.accent),
                title: Text(
                  'Galeriden Fotoğraf Seç',
                  style: TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.w600),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickAvatar();
                },
              ),
              if (_avatarPath != null)
                ListTile(
                  leading: const Icon(Icons.delete_outline_rounded, color: AppColors.negative),
                  title: const Text(
                    'Profil Resmini Kaldır',
                    style: TextStyle(color: AppColors.negative, fontWeight: FontWeight.w600),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _removeAvatar();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _open(BuildContext context, Widget screen) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
  }

  Future<void> _logout(BuildContext context) async {
    await AuthService.instance.logout();
    if (!context.mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final UserProfile? user = AuthService.instance.currentUser;
    final String fullName = user?.fullName ?? 'Misafir';
    final String email = user?.email ?? '';
    final Valuation? v = _valuation;
    final double? totalBalance = v?.displayTotal;
    final double? totalPnl = v == null
        ? null
        : (v.realizedPnl + (v.unrealizedPnl ?? 0));
    final bool pnlPositive = (totalPnl ?? 0) >= 0;

    final bool hasFileAvatar =
        !kIsWeb && _avatarPath != null && File(_avatarPath!).existsSync();

    return SafeArea(
      child: RefreshIndicator(
        onRefresh: _loadValuation,
        color: AppColors.accent,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(20.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'FINANCE EXPERT',
                        style: TextStyle(
                          color: AppColors.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.5,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Profil',
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const NotificationButton(),
                ],
              ),
              const SizedBox(height: 24),
              // Profil Kartı: Sadece Ad Soyad, Mail, Profil Resmi, Toplam Bakiye, Kâr/Zarar
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 20),
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  children: [
                    GestureDetector(
                      onTap: _showAvatarOptions,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            width: 84,
                            height: 84,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: AppColors.cardBlue,
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(
                                color: AppColors.accent,
                                width: 2.2,
                              ),
                              image: hasFileAvatar
                                  ? DecorationImage(
                                      image: FileImage(File(_avatarPath!)),
                                      fit: BoxFit.cover,
                                    )
                                  : null,
                            ),
                            child: hasFileAvatar
                                ? null
                                : Text(
                                    initialsOf(fullName),
                                    style: TextStyle(
                                      color: AppColors.textPrimary,
                                      fontSize: 24,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                          ),
                          Positioned(
                            right: -4,
                            bottom: -4,
                            child: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: AppColors.accent,
                                shape: BoxShape.circle,
                                border: Border.all(color: AppColors.card, width: 2),
                              ),
                              child: const Icon(
                                Icons.camera_alt_rounded,
                                color: Colors.white,
                                size: 14,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      fullName,
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 19,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      email,
                      style: TextStyle(color: AppColors.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 20),
                    Divider(color: AppColors.border, height: 1),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Toplam Bakiye',
                                style: TextStyle(
                                  color: AppColors.muted,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                totalBalance == null ? '—' : formatMoney(totalBalance),
                                style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                'Kâr / Zarar Durumu',
                                style: TextStyle(
                                  color: AppColors.muted,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                totalPnl == null
                                    ? '—'
                                    : '${pnlPositive ? '+' : ''}${formatMoney(totalPnl)}',
                                style: TextStyle(
                                  color: totalPnl == null
                                      ? AppColors.muted
                                      : (pnlPositive
                                          ? AppColors.accent
                                          : AppColors.negative),
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              // Ayarlar Kartı
              Container(
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  children: [
                    ValueListenableBuilder<ThemeMode>(
                      valueListenable: ThemeController.instance,
                      builder: (context, mode, _) {
                        final bool isLight = mode == ThemeMode.light;
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  color: AppColors.accent.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Icon(
                                  isLight
                                      ? Icons.light_mode_rounded
                                      : Icons.dark_mode_rounded,
                                  color: AppColors.accent,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Text(
                                  'Açık Tema',
                                  style: TextStyle(
                                    color: AppColors.textPrimary,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Switch(
                                value: isLight,
                                onChanged: (v) =>
                                    ThemeController.instance.setLight(v),
                                thumbColor: const WidgetStatePropertyAll(
                                  Colors.white,
                                ),
                                activeTrackColor: AppColors.accent,
                                inactiveTrackColor:
                                    AppColors.switchInactiveTrack,
                                trackOutlineColor: const WidgetStatePropertyAll(
                                  Colors.transparent,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    Divider(color: AppColors.border, height: 1),
                    _buildMenuItem(
                      icon: Icons.notifications_none_rounded,
                      title: 'Bildirim Ayarları',
                      onTap: () =>
                          _open(context, const NotificationSettingsScreen()),
                    ),
                    Divider(color: AppColors.border, height: 1),
                    _buildMenuItem(
                      icon: Icons.verified_user_outlined,
                      title: 'Güvenlik',
                      onTap: () => _open(context, const SecurityScreen()),
                    ),
                    Divider(color: AppColors.border, height: 1),
                    _buildMenuItem(
                      icon: Icons.system_update_rounded,
                      title: 'Güncellemeleri Kontrol Et',
                      onTap: () => UpdateService.instance.checkForUpdate(
                        context,
                        manual: true,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              // Çıkış Yap Butonu
              GestureDetector(
                onTap: () => _logout(context),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 16,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.negative.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: AppColors.negative.withValues(alpha: 0.4),
                    ),
                  ),
                  child: const Row(
                    children: [
                      Icon(
                        Icons.logout_rounded,
                        color: AppColors.negative,
                        size: 20,
                      ),
                      SizedBox(width: 12),
                      Text(
                        'Çıkış Yap',
                        style: TextStyle(
                          color: AppColors.negative,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMenuItem({
    required IconData icon,
    required String title,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: AppColors.accent, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: AppColors.subtle,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}
