import 'package:dio/dio.dart';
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

  bool get hasUpdate =>
      buildNumber > AppConfig.currentBuildNumber ||
      _isNewerVersion(latestVersion, AppConfig.currentVersion);

  static bool _isNewerVersion(String remote, String current) {
    final List<int> r = _parseSemver(remote);
    final List<int> c = _parseSemver(current);
    final int len = r.length > c.length ? r.length : c.length;
    for (int i = 0; i < len; i++) {
      final int rv = i < r.length ? r[i] : 0;
      final int cv = i < c.length ? c[i] : 0;
      if (rv != cv) return rv > cv;
    }
    return false;
  }

  static List<int> _parseSemver(String raw) {
    final String clean = raw
        .trim()
        .replaceFirst(RegExp(r'^v', caseSensitive: false), '')
        .split(RegExp(r'[-+]'))
        .first;
    return clean
        .split('.')
        .map((part) => int.tryParse(part) ?? 0)
        .toList();
  }

  factory AppVersionInfo.fromJson(dynamic json) {
    final Map<String, dynamic> m = Map<String, dynamic>.from(json as Map);
    return AppVersionInfo(
      latestVersion:
          (m['latest_version'] ?? AppConfig.currentVersion).toString(),
      buildNumber:
          (m['build_number'] as num?)?.toInt() ?? AppConfig.currentBuildNumber,
      apkUrl: (m['apk_url'] ?? '').toString(),
      releaseNotes: (m['release_notes'] ?? '').toString(),
      forceUpdate: m['force_update'] == true,
    );
  }

  factory AppVersionInfo.fromGithubRelease(Map<String, dynamic> m) {
    final String tag = (m['tag_name'] ?? '').toString().trim();
    final String version = tag
        .replaceFirst(RegExp(r'^v', caseSensitive: false), '')
        .split(RegExp(r'[-+]'))
        .first;
    int build = 0;
    final RegExpMatch? buildMatch =
        RegExp(r'(?:build\.|\+)(\d+)$', caseSensitive: false).firstMatch(tag);
    if (buildMatch != null) {
      build = int.tryParse(buildMatch.group(1) ?? '') ?? 0;
    }

    String apkUrl =
        'https://github.com/${AppConfig.githubRepo}/releases/latest/download/app-release.apk';
    final dynamic assets = m['assets'];
    if (assets is List) {
      for (final dynamic item in assets) {
        if (item is Map) {
          final String name = (item['name'] ?? '').toString().toLowerCase();
          final String url = (item['browser_download_url'] ?? '').toString();
          if (name.endsWith('.apk') && url.isNotEmpty) {
            apkUrl = url;
            break;
          }
        }
      }
    }

    final String notes = (m['body'] ?? '').toString().trim();
    return AppVersionInfo(
      latestVersion: version.isEmpty ? AppConfig.currentVersion : version,
      buildNumber: build,
      apkUrl: apkUrl,
      releaseNotes: notes,
      forceUpdate: false,
    );
  }
}

/// Sunucudan ve GitHub Releases'tan en son APK sürümünü kontrol eder,
/// yeni sürüm varsa kullanıcıya güncelleme penceresi gösterir.
class UpdateService {
  UpdateService._();

  static final UpdateService instance = UpdateService._();
  static const Duration _autoCheckCooldown = Duration(minutes: 15);

  DateTime? _lastSuccessfulCheckAt;
  bool _checking = false;
  bool _dialogVisible = false;

  Future<AppVersionInfo?> _fetchFromBackend() async {
    try {
      final dynamic data = await ApiClient.instance.get('/api/v1/app/version');
      return AppVersionInfo.fromJson(data);
    } catch (_) {
      return null;
    }
  }

  Future<AppVersionInfo?> _fetchFromGithub() async {
    try {
      final Dio dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 6),
          receiveTimeout: const Duration(seconds: 10),
          headers: const {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'FinanceExpert-Mobile',
          },
        ),
      );
      final Response<dynamic> res = await dio.get<dynamic>(
        'https://api.github.com/repos/${AppConfig.githubRepo}/releases/latest',
      );
      if (res.data is Map) {
        return AppVersionInfo.fromGithubRelease(
          Map<String, dynamic>.from(res.data as Map),
        );
      }
    } catch (_) {}
    return null;
  }

  Future<AppVersionInfo?> _resolveLatest() async {
    final List<AppVersionInfo?> results = await Future.wait([
      _fetchFromBackend(),
      AppConfig.demoMode ? Future<AppVersionInfo?>.value(null) : _fetchFromGithub(),
    ]);
    final AppVersionInfo? backendInfo = results[0];
    final AppVersionInfo? githubInfo = results[1];
    if (backendInfo == null) return githubInfo;
    if (githubInfo == null) return backendInfo;
    if (githubInfo.buildNumber > backendInfo.buildNumber ||
        (githubInfo.buildNumber == backendInfo.buildNumber &&
            AppVersionInfo._isNewerVersion(
              githubInfo.latestVersion,
              backendInfo.latestVersion,
            ))) {
      return AppVersionInfo(
        latestVersion: githubInfo.latestVersion,
        buildNumber: githubInfo.buildNumber,
        apkUrl: githubInfo.apkUrl.isNotEmpty
            ? githubInfo.apkUrl
            : backendInfo.apkUrl,
        releaseNotes: githubInfo.releaseNotes.isNotEmpty
            ? githubInfo.releaseNotes
            : backendInfo.releaseNotes,
        forceUpdate: backendInfo.forceUpdate,
      );
    }
    return backendInfo;
  }

  Future<void> checkForUpdate(
    BuildContext context, {
    bool manual = false,
  }) async {
    if (_checking || _dialogVisible) return;
    if (!manual && _lastSuccessfulCheckAt != null) {
      final Duration elapsed =
          DateTime.now().difference(_lastSuccessfulCheckAt!);
      if (elapsed < _autoCheckCooldown) return;
    }

    _checking = true;
    try {
      final AppVersionInfo? info = await _resolveLatest();
      if (info == null) {
        if (manual && context.mounted) {
          showAppSnack(
            context,
            'Güncelleme kontrolü yapılamadı. İnternet bağlantınızı kontrol edin.',
            error: true,
          );
        }
        return;
      }

      _lastSuccessfulCheckAt = DateTime.now();
      if (!context.mounted) return;

      if (!info.hasUpdate) {
        if (manual) {
          showAppSnack(
            context,
            'Uygulamanız güncel (v${AppConfig.currentVersion} · Build ${AppConfig.currentBuildNumber}).',
          );
        }
        return;
      }

      _dialogVisible = true;
      try {
        await showDialog<void>(
          context: context,
          barrierDismissible: !info.forceUpdate,
          builder: (dialogContext) => AlertDialog(
            backgroundColor: AppColors.card,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: AppColors.border),
            ),
            title: Row(
              children: [
                const Icon(
                  Icons.system_update_rounded,
                  color: AppColors.accent,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Yeni Güncelleme (v${info.latestVersion})',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            content: Text(
              info.releaseNotes.isEmpty
                  ? 'Uygulamanın yeni sürümü hazır. Güncellemek için indirin.'
                  : info.releaseNotes,
              style: TextStyle(color: AppColors.muted, height: 1.5),
            ),
            actions: [
              if (!info.forceUpdate)
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text(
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
                  final Uri? uri = Uri.tryParse(info.apkUrl.trim());
                  bool launched = false;
                  if (uri != null &&
                      (uri.scheme == 'https' || uri.scheme == 'http')) {
                    launched = await launchUrl(
                      uri,
                      mode: LaunchMode.externalApplication,
                    );
                  }
                  if (!launched && context.mounted) {
                    showAppSnack(
                      context,
                      'İndirme bağlantısı açılamadı.',
                      error: true,
                    );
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
      } finally {
        _dialogVisible = false;
      }
    } catch (_) {
      if (manual && context.mounted) {
        showAppSnack(context, 'Güncelleme kontrolü yapılamadı.', error: true);
      }
    } finally {
      _checking = false;
    }
  }
}
