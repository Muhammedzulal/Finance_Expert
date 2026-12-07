import 'package:flutter/material.dart';

import '../data/finance_repository.dart';
import '../models/models.dart';
import '../services/api_client.dart';
import '../services/auth_service.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'login_screen.dart';

/// Ayar ekranlarında kullanılan simgeli, anahtarlı satır.
class SettingRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final String? subtitle;
  final bool? value;
  final ValueChanged<bool>? onChanged;
  final VoidCallback? onTap;

  const SettingRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.value,
    this.onChanged,
    this.onTap,
    this.iconColor = AppColors.accent,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap ?? (value == null ? null : () => onChanged?.call(!value!)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (value != null)
              Switch(
                value: value!,
                onChanged: onChanged,
                thumbColor: const WidgetStatePropertyAll(Colors.white),
                activeTrackColor: AppColors.accent,
                inactiveTrackColor: AppColors.switchInactiveTrack,
                trackOutlineColor: const WidgetStatePropertyAll(
                  Colors.transparent,
                ),
              )
            else
              Icon(
                Icons.chevron_right_rounded,
                color: AppColors.subtle,
              ),
          ],
        ),
      ),
    );
  }
}

/// Satırları tek kart içinde, aralarında çizgiyle gösterir.
Widget settingsGroup(List<Widget> rows) {
  final List<Widget> children = [];
  for (int i = 0; i < rows.length; i++) {
    if (i > 0) children.add(Divider(color: AppColors.border, height: 1));
    children.add(rows[i]);
  }
  return Container(
    decoration: BoxDecoration(
      color: AppColors.card,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: AppColors.border),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(children: children),
  );
}

/// Güvenlik ekranı: Şifre değiştirme ve çoklu cihaz oturum yönetimi.
class SecurityScreen extends StatefulWidget {
  const SecurityScreen({super.key});

  @override
  State<SecurityScreen> createState() => _SecurityScreenState();
}

class _SecurityScreenState extends State<SecurityScreen> {
  List<ActiveSession> _sessions = const [];
  bool _loadingSessions = true;
  String? _sessionError;

  @override
  void initState() {
    super.initState();
    _loadSessions();
  }

  Future<void> _loadSessions() async {
    setState(() {
      _loadingSessions = true;
      _sessionError = null;
    });
    try {
      final List<ActiveSession> items = await FinanceRepository.instance.sessions();
      if (mounted) {
        setState(() {
          _sessions = items;
          _loadingSessions = false;
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _sessionError = e.message;
          _loadingSessions = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _sessionError = 'Aktif cihazlar yüklenemedi.';
          _loadingSessions = false;
        });
      }
    }
  }

  Future<void> _showChangePasswordDialog() async {
    final TextEditingController currentCtrl = TextEditingController();
    final TextEditingController newCtrl = TextEditingController();
    final TextEditingController confirmCtrl = TextEditingController();
    String? dialogError;
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: AppColors.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Text(
            'Şifre Değiştir',
            style: TextStyle(color: AppColors.textPrimary, fontSize: 18),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: currentCtrl,
                  obscureText: true,
                  style: TextStyle(color: AppColors.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Mevcut Şifre',
                    labelStyle: TextStyle(color: AppColors.muted),
                    filled: true,
                    fillColor: AppColors.background,
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: AppColors.accent),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: newCtrl,
                  obscureText: true,
                  style: TextStyle(color: AppColors.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Yeni Şifre (en az 8 karakter)',
                    labelStyle: TextStyle(color: AppColors.muted),
                    filled: true,
                    fillColor: AppColors.background,
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: AppColors.accent),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: confirmCtrl,
                  obscureText: true,
                  style: TextStyle(color: AppColors.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Yeni Şifre (Tekrar)',
                    labelStyle: TextStyle(color: AppColors.muted),
                    filled: true,
                    fillColor: AppColors.background,
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: AppColors.accent),
                    ),
                  ),
                ),
                if (dialogError != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    dialogError!,
                    style: const TextStyle(color: AppColors.negative, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(dialogContext).pop(),
              child: Text('Vazgeç', style: TextStyle(color: AppColors.muted)),
            ),
            TextButton(
              onPressed: saving
                  ? null
                  : () async {
                      final String cur = currentCtrl.text;
                      final String nw = newCtrl.text;
                      final String cnf = confirmCtrl.text;
                      if (cur.isEmpty || nw.length < 8) {
                        setDialogState(
                          () => dialogError = 'Yeni şifre en az 8 karakter olmalı.',
                        );
                        return;
                      }
                      if (nw != cnf) {
                        setDialogState(
                          () => dialogError = 'Yeni şifreler eşleşmiyor.',
                        );
                        return;
                      }
                      setDialogState(() {
                        saving = true;
                        dialogError = null;
                      });
                      try {
                        await FinanceRepository.instance.changePassword(
                          currentPassword: cur,
                          newPassword: nw,
                        );
                        if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                        if (mounted) {
                          showAppSnack(context, 'Şifreniz başarıyla güncellendi.');
                        }
                      } on ApiException catch (e) {
                        setDialogState(() {
                          saving = false;
                          dialogError = e.message;
                        });
                      } catch (_) {
                        setDialogState(() {
                          saving = false;
                          dialogError = 'Şifre değiştirilemedi.';
                        });
                      }
                    },
              child: Text(
                saving ? 'Kaydediliyor...' : 'Güncelle',
                style: const TextStyle(
                  color: AppColors.accent,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    currentCtrl.dispose();
    newCtrl.dispose();
    confirmCtrl.dispose();
  }

  Future<void> _showChangeEmailDialog() async {
    final TextEditingController passwordCtrl = TextEditingController();
    final TextEditingController emailCtrl = TextEditingController(
      text: AuthService.instance.currentUser?.email ?? '',
    );
    String? dialogError;
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: AppColors.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Text(
            'E-posta Değiştir',
            style: TextStyle(color: AppColors.textPrimary, fontSize: 18),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  style: TextStyle(color: AppColors.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Yeni E-posta Adresi',
                    labelStyle: TextStyle(color: AppColors.muted),
                    filled: true,
                    fillColor: AppColors.background,
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: AppColors.accent),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: passwordCtrl,
                  obscureText: true,
                  style: TextStyle(color: AppColors.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Mevcut Şifre (Doğrulama)',
                    labelStyle: TextStyle(color: AppColors.muted),
                    filled: true,
                    fillColor: AppColors.background,
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: AppColors.accent),
                    ),
                  ),
                ),
                if (dialogError != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    dialogError!,
                    style: const TextStyle(color: AppColors.negative, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(dialogContext).pop(),
              child: Text('Vazgeç', style: TextStyle(color: AppColors.muted)),
            ),
            TextButton(
              onPressed: saving
                  ? null
                  : () async {
                      final String mail = emailCtrl.text.trim();
                      final String pw = passwordCtrl.text;
                      if (!mail.contains('@') || !mail.contains('.')) {
                        setDialogState(
                          () => dialogError = 'Geçerli bir e-posta adresi girin.',
                        );
                        return;
                      }
                      if (pw.isEmpty) {
                        setDialogState(
                          () => dialogError = 'Mevcut şifrenizi girin.',
                        );
                        return;
                      }
                      setDialogState(() {
                        saving = true;
                        dialogError = null;
                      });
                      try {
                        final String updated =
                            await FinanceRepository.instance.changeEmail(
                          currentPassword: pw,
                          newEmail: mail,
                        );
                        await AuthService.instance.updateEmail(updated);
                        if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                        if (mounted) {
                          showAppSnack(context, 'E-posta adresiniz güncellendi.');
                        }
                      } on ApiException catch (e) {
                        setDialogState(() {
                          saving = false;
                          dialogError = e.message;
                        });
                      } catch (_) {
                        setDialogState(() {
                          saving = false;
                          dialogError = 'E-posta değiştirilemedi.';
                        });
                      }
                    },
              child: Text(
                saving ? 'Kaydediliyor...' : 'Güncelle',
                style: const TextStyle(
                  color: AppColors.accent,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    passwordCtrl.dispose();
    emailCtrl.dispose();
  }

  Future<void> _revokeSession(ActiveSession session) async {
    try {
      await FinanceRepository.instance.revokeSession(session.sessionId);
      if (session.isCurrent) {
        await AuthService.instance.logout();
        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
          (route) => false,
        );
        return;
      }
      if (mounted) {
        showAppSnack(context, '${session.deviceName} oturumu kapatıldı.');
      }
      await _loadSessions();
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message, error: true);
    }
  }

  Future<void> _logoutAll() async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          'Tüm cihazlardan çıkış',
          style: TextStyle(color: AppColors.textPrimary, fontSize: 18),
        ),
        content: Text(
          'Bu cihaz dahil tüm aktif oturumlarınız sunucudan kapatılacak. Devam edilsin mi?',
          style: TextStyle(color: AppColors.muted, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text('Vazgeç', style: TextStyle(color: AppColors.muted)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text(
              'Çıkış yap',
              style: TextStyle(color: AppColors.negative),
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await FinanceRepository.instance.logoutAllSessions();
    } catch (_) {}
    await AuthService.instance.logout();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _loadSessions,
          color: AppColors.accent,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const ScreenHeader(
                title: 'Güvenlik',
                leading: BackSquareButton(),
                trailing: SizedBox.shrink(),
              ),
              const SizedBox(height: 22),
              settingsGroup([
                SettingRow(
                  icon: Icons.lock_outline_rounded,
                  iconColor: AppColors.blue,
                  title: 'Şifre Değiştir',
                  subtitle: 'Hesap şifrenizi güncelleyin',
                  onTap: _showChangePasswordDialog,
                ),
                SettingRow(
                  icon: Icons.mail_outline_rounded,
                  iconColor: AppColors.accent,
                  title: 'E-posta Değiştir',
                  subtitle: AuthService.instance.currentUser?.email ??
                      'Kayıtlı e-postanızı güncelleyin',
                  onTap: _showChangeEmailDialog,
                ),
              ]),
              const SizedBox(height: 26),
              Row(
                children: [
                  Expanded(
                    child: SectionTitle(
                      'Aktif Cihazlar (${_sessions.length})',
                    ),
                  ),
                  TextButton(
                    onPressed: _logoutAll,
                    child: const Text(
                      'Tüm Cihazlardan Çıkış Yap',
                      style: TextStyle(
                        color: AppColors.negative,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_loadingSessions)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(
                    child: CircularProgressIndicator(color: AppColors.accent),
                  ),
                )
              else if (_sessionError != null)
                ErrorBox(message: _sessionError!, onRetry: _loadSessions)
              else if (_sessions.isEmpty)
                const EmptyBox(
                  message: 'Aktif cihaz kaydı bulunamadı.',
                  icon: Icons.devices_outlined,
                )
              else
                settingsGroup(
                  _sessions.map((s) {
                    final String when = s.lastSeenAt != null
                        ? formatDateTime(s.lastSeenAt!)
                        : 'Aktif';
                    final String detail = s.isCurrent
                        ? 'Bu cihaz · $when'
                        : '${s.ipAddress.isNotEmpty ? '${s.ipAddress} · ' : ''}$when';
                    return _DeviceRow(
                      icon: s.deviceName.toLowerCase().contains('web') ||
                              s.deviceName.toLowerCase().contains('windows') ||
                              s.deviceName.toLowerCase().contains('mac')
                          ? Icons.laptop_mac_rounded
                          : Icons.smartphone_rounded,
                      name: s.deviceName,
                      detail: detail,
                      isCurrent: s.isCurrent,
                      onRevoke: () => _revokeSession(s),
                    );
                  }).toList(),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DeviceRow extends StatelessWidget {
  final IconData icon;
  final String name;
  final String detail;
  final bool isCurrent;
  final VoidCallback onRevoke;

  const _DeviceRow({
    required this.icon,
    required this.name,
    required this.detail,
    required this.isCurrent,
    required this.onRevoke,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.chip,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              icon,
              color: isCurrent ? AppColors.accent : AppColors.muted,
              size: 20,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  detail,
                  style: TextStyle(color: AppColors.muted, fontSize: 12),
                ),
              ],
            ),
          ),
          if (!isCurrent)
            IconButton(
              tooltip: 'Oturumu kapat',
              icon: const Icon(
                Icons.logout_rounded,
                color: AppColors.negative,
                size: 20,
              ),
              onPressed: onRevoke,
            ),
        ],
      ),
    );
  }
}
