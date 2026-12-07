import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import '../services/api_client.dart';
import '../theme/app_colors.dart';
import '../widgets/common.dart';

class AppVersionInfo {
  final String latestVersion;
  final int buildNumber;
  final String apkUrl;
  final String releaseNotes;
  final bool forceUpdate;

  const AppVersionInfo({
    required this.latestVersion,
    required this.buildNumber,
    required this.apkUrl,
    required this.releaseNotes,
    required this.forceUpdate,
  });

  bool get hasUpdate => buildNumber > AppConfig.currentBuildNumber;

  factory AppVersionInfo.fromJson(dynamic json) {
    final Map<String, dynamic> m = Map<String, dynamic>.from(json as Map);
    return AppVersionInfo(
      latestVersion: (m['latest_version'] ?? AppConfig.currentVersion).toString(),
      buildNumber: (m['build_number'] as num?)?.toInt() ?? AppConfig.currentBuildNumber,
      apkUrl: (m['apk_url'] ?? '').toString(),
      releaseNotes: (m['release_notes'] ?? '').toString(),
      forceUpdate: m['force_update'] == true,
    );
  }
}

/// Sunucudan en son APK sürümünü kontrol eder ve güncelleme varsa indirir.
class UpdateService {
  UpdateService._();

  static final UpdateService instance = UpdateService._();
  static bool _checkedThisSession = false;

  Future<void> checkForUpdate(
    BuildContext context, {
    bool manual = false,
  }) async {
    if (!manual && _checkedThisSession) return;
    _checkedThisSession = true;
    try {
      final dynamic data = await ApiClient.instance.get('/api/v1/app/version');
      final AppVersionInfo info = AppVersionInfo.fromJson(data);
      if (!context.mounted) return;
      if (!info.hasUpdate) {
        if (manual) {
          showAppSnack(
            context,
            'Uygulamanız güncel (v${AppConfig.currentVersion}).',
          );
        }
        return;
      }
      await showDialog<void>(
        context: context,
        barrierDismissible: !info.forceUpdate,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: AppColors.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Row(
            children: [
              const Icon(Icons.system_update_rounded, color: AppColors.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Yeni Güncelleme (v${info.latestVersion})',
                  style: TextStyle(color: AppColors.textPrimary, fontSize: 17),
                ),
              ),
            ],
          ),
          content: Text(
            info.releaseNotes.isEmpty
                ? 'Uygulamanın yeni sürümü hazır. Güncellemek için indirin.'
                : info.releaseNotes,
            style: const TextStyle(color: AppColors.muted, height: 1.5),
          ),
          actions: [
            if (!info.forceUpdate)
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text(
                  'Sonra',
                  style: TextStyle(color: AppColors.muted),
                ),
              ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () async {
                final Uri? uri = Uri.tryParse(info.apkUrl);
                if (uri != null) {
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                }
                if (!info.forceUpdate && dialogContext.mounted) {
                  Navigator.of(dialogContext).pop();
                }
              },
              child: const Text('Güncellemeyi İndir'),
            ),
          ],
        ),
      );
    } catch (_) {
      if (manual && context.mounted) {
        showAppSnack(context, 'Güncelleme kontrolü yapılamadı.', error: true);
      }
    }
  }
}
