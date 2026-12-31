import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Metadata describing an available Android APK update from GitHub Releases.
class AppUpdateInfo {
  const AppUpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.tagName,
    required this.releaseNotes,
    required this.apkDownloadUrl,
    required this.apkSizeBytes,
    required this.htmlUrl,
  });

  final String currentVersion;
  final String latestVersion;
  final String tagName;
  final String releaseNotes;
  final String apkDownloadUrl;
  final int apkSizeBytes;
  final String htmlUrl;
}

/// Checks GitHub Releases for newer Android APK builds, downloads them, and
/// delegates installation to the native Android MethodChannel.
class AppUpdateService {
  AppUpdateService({
    String repo = defaultRepo,
    http.Client? httpClient,
    Future<String> Function()? versionProvider,
    Future<Directory> Function()? tempDirProvider,
    Future<bool> Function(String apkPath)? apkInstaller,
  })  : _repo = repo,
        _httpClient = httpClient ?? http.Client(),
        _versionProvider = versionProvider ?? _defaultVersionProvider,
        _tempDirProvider = tempDirProvider ?? getTemporaryDirectory,
        _apkInstaller = apkInstaller ?? _defaultApkInstaller;

  static const String defaultRepo = String.fromEnvironment(
    'UPDATE_REPO',
    defaultValue: 'damthuong/bible_app',
  );

  static const MethodChannel _channel =
      MethodChannel('org.bibleapp.mobile_app/updater');

  final String _repo;
  final http.Client _httpClient;
  final Future<String> Function() _versionProvider;
  final Future<Directory> Function() _tempDirProvider;
  final Future<bool> Function(String apkPath) _apkInstaller;

  static Future<String> _defaultVersionProvider() async {
    try {
      final version = await _channel.invokeMethod<String>('getAppVersion');
      return (version == null || version.isEmpty) ? '1.0.0' : version;
    } on MissingPluginException {
      return '1.0.0';
    }
  }

  static Future<bool> _defaultApkInstaller(String apkPath) async {
    final installed = await _channel.invokeMethod<bool>(
      'installApk',
      {'path': apkPath},
    );
    return installed ?? false;
  }

  /// Compares [remoteVersion] against [currentVersion] using numeric semver
  /// tuples, ignoring leading `v` prefixes and `-pre`/`+build` suffixes.
  static bool isNewerVersion(String remoteVersion, String currentVersion) {
    final remoteParts = _parseVersionTuple(remoteVersion);
    final currentParts = _parseVersionTuple(currentVersion);
    final maxLen = remoteParts.length > currentParts.length
        ? remoteParts.length
        : currentParts.length;

    for (var i = 0; i < maxLen; i++) {
      final r = i < remoteParts.length ? remoteParts[i] : 0;
      final c = i < currentParts.length ? currentParts[i] : 0;
      if (r != c) return r > c;
    }
    return false;
  }

  static List<int> _parseVersionTuple(String raw) {
    var cleaned = raw.trim();
    if (cleaned.startsWith('v') || cleaned.startsWith('V')) {
      cleaned = cleaned.substring(1);
    }
    cleaned = cleaned.split(RegExp(r'[+-]')).first;
    if (cleaned.isEmpty) return const [0];
    return cleaned.split('.').map((part) => int.tryParse(part) ?? 0).toList();
  }

  /// Queries GitHub Releases for the latest release and returns [AppUpdateInfo]
  /// when a newer version with an APK asset is available, or `null` otherwise.
  Future<AppUpdateInfo?> checkForUpdate() async {
    final uri = Uri.parse(
      'https://api.github.com/repos/$_repo/releases/latest',
    );
    final response = await _httpClient.get(
      uri,
      headers: const {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'KinhThanhAI-Mobile',
      },
    );

    if (response.statusCode != 200) {
      throw HttpException(
        'GitHub Releases check failed with HTTP ${response.statusCode}',
        uri: uri,
      );
    }

    final payload = jsonDecode(response.body) as Map<String, dynamic>;
    final tagName = (payload['tag_name'] as String?) ?? '';
    if (tagName.isEmpty) return null;

    final currentVersion = await _versionProvider();
    if (!isNewerVersion(tagName, currentVersion)) return null;

    final assets = (payload['assets'] as List<dynamic>?) ?? const [];
    final apkAsset = _pickApkAsset(assets);
    if (apkAsset == null) return null;

    final downloadUrl = (apkAsset['browser_download_url'] as String?) ?? '';
    if (downloadUrl.isEmpty) return null;

    final latestVersion =
        tagName.replaceFirst(RegExp(r'^[vV]'), '').split(RegExp(r'[+-]')).first;

    return AppUpdateInfo(
      currentVersion: currentVersion,
      latestVersion: latestVersion,
      tagName: tagName,
      releaseNotes: (payload['body'] as String?) ?? '',
      apkDownloadUrl: downloadUrl,
      apkSizeBytes: (apkAsset['size'] as num?)?.toInt() ?? 0,
      htmlUrl: (payload['html_url'] as String?) ?? '',
    );
  }

  static Map<String, dynamic>? _pickApkAsset(List<dynamic> assets) {
    Map<String, dynamic>? fallbackApk;
    for (final item in assets) {
      if (item is! Map<String, dynamic>) continue;
      final name = (item['name'] as String?) ?? '';
      if (name == 'app-release.apk') return item;
      if (fallbackApk == null && name.toLowerCase().endsWith('.apk')) {
        fallbackApk = item;
      }
    }
    return fallbackApk;
  }

  /// Downloads the APK described by [info] into `<tempDir>/updates/app-release.apk`,
  /// reporting progress in `[0.0, 1.0]` when content length is known.
  Future<File> downloadApk(
    AppUpdateInfo info, {
    void Function(double progress)? onProgress,
  }) async {
    final tempDir = await _tempDirProvider();
    final updatesDir = Directory(p.join(tempDir.path, 'updates'));
    await updatesDir.create(recursive: true);

    final targetFile = File(p.join(updatesDir.path, 'app-release.apk'));
    final request = http.Request('GET', Uri.parse(info.apkDownloadUrl));
    final streamed = await _httpClient.send(request);

    if (streamed.statusCode != 200) {
      throw HttpException(
        'APK download failed with HTTP ${streamed.statusCode}',
        uri: request.url,
      );
    }

    final totalBytes = streamed.contentLength ??
        (info.apkSizeBytes > 0 ? info.apkSizeBytes : 0);
    var receivedBytes = 0;

    final sink = targetFile.openWrite();
    try {
      await for (final chunk in streamed.stream) {
        sink.add(chunk);
        receivedBytes += chunk.length;
        if (totalBytes > 0) {
          onProgress?.call((receivedBytes / totalBytes).clamp(0.0, 1.0));
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    return targetFile;
  }

  /// Triggers native Android package installation for the APK at [apkPath].
  Future<bool> installApk(String apkPath) => _apkInstaller(apkPath);
}
