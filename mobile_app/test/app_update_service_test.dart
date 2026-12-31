import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/services/app_update_service.dart';
import 'package:path/path.dart' as p;

void main() {
  group('AppUpdateService.isNewerVersion', () {
    test('detects newer versions and handles v prefix and suffixes', () {
      expect(AppUpdateService.isNewerVersion('v1.0.1', '1.0.0'), isTrue);
      expect(AppUpdateService.isNewerVersion('v1.1.0', '1.0.9'), isTrue);
      expect(AppUpdateService.isNewerVersion('2.0.0', '1.9.9'), isTrue);
      expect(AppUpdateService.isNewerVersion('v1.0.1+5', '1.0.0+10'), isTrue);
      expect(AppUpdateService.isNewerVersion('v1.0.0', '1.0.0'), isFalse);
      expect(AppUpdateService.isNewerVersion('1.0.0+2', '1.0.0+1'), isFalse);
      expect(AppUpdateService.isNewerVersion('v0.9.9', '1.0.0'), isFalse);
    });
  });

  group('AppUpdateService.checkForUpdate', () {
    test('returns AppUpdateInfo when newer release with app-release.apk exists',
        () async {
      final client = MockClient((request) async {
        expect(
          request.url.toString(),
          'https://api.github.com/repos/owner/repo/releases/latest',
        );
        expect(request.headers['Accept'], 'application/vnd.github+json');
        expect(request.headers['User-Agent'], 'KinhThanhAI-Mobile');

        return http.Response(
          jsonEncode({
            'tag_name': 'v1.2.0',
            'body': 'Bug fixes and improvements',
            'html_url': 'https://github.com/owner/repo/releases/tag/v1.2.0',
            'assets': [
              {
                'name': 'other-build.apk',
                'browser_download_url': 'https://example.com/other.apk',
                'size': 100,
              },
              {
                'name': 'app-release.apk',
                'browser_download_url': 'https://example.com/app-release.apk',
                'size': 2048,
              },
            ],
          }),
          200,
        );
      });

      final service = AppUpdateService(
        repo: 'owner/repo',
        httpClient: client,
        versionProvider: () async => '1.0.0',
      );

      final info = await service.checkForUpdate();
      expect(info, isNotNull);
      expect(info!.currentVersion, '1.0.0');
      expect(info.latestVersion, '1.2.0');
      expect(info.tagName, 'v1.2.0');
      expect(info.releaseNotes, 'Bug fixes and improvements');
      expect(info.apkDownloadUrl, 'https://example.com/app-release.apk');
      expect(info.apkSizeBytes, 2048);
      expect(
        info.htmlUrl,
        'https://github.com/owner/repo/releases/tag/v1.2.0',
      );
    });

    test('returns null when already up to date', () async {
      final client = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.0.0',
            'body': 'Current',
            'html_url': 'https://github.com/owner/repo/releases/tag/v1.0.0',
            'assets': [
              {
                'name': 'app-release.apk',
                'browser_download_url': 'https://example.com/app-release.apk',
                'size': 2048,
              },
            ],
          }),
          200,
        );
      });

      final service = AppUpdateService(
        repo: 'owner/repo',
        httpClient: client,
        versionProvider: () async => '1.0.0',
      );

      expect(await service.checkForUpdate(), isNull);
    });

    test('returns null when release has no APK asset', () async {
      final client = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v2.0.0',
            'body': 'Source only',
            'html_url': 'https://github.com/owner/repo/releases/tag/v2.0.0',
            'assets': [
              {
                'name': 'release-notes.txt',
                'browser_download_url': 'https://example.com/notes.txt',
                'size': 64,
              },
            ],
          }),
          200,
        );
      });

      final service = AppUpdateService(
        repo: 'owner/repo',
        httpClient: client,
        versionProvider: () async => '1.0.0',
      );

      expect(await service.checkForUpdate(), isNull);
    });

    test('throws HttpException on non-200 response', () async {
      final client = MockClient((_) async => http.Response('Not Found', 404));

      final service = AppUpdateService(
        repo: 'owner/repo',
        httpClient: client,
        versionProvider: () async => '1.0.0',
      );

      expect(service.checkForUpdate(), throwsA(isA<HttpException>()));
    });
  });

  group('AppUpdateService.downloadApk', () {
    test('streams APK bytes to updates/app-release.apk and reports progress',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('app_update_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final payload = List<int>.generate(100, (i) => i % 256);
      final client = MockClient.streaming((request, bodyStream) async {
        final stream = Stream<List<int>>.fromIterable([
          payload.sublist(0, 40),
          payload.sublist(40, 100),
        ]);
        return http.StreamedResponse(
          stream,
          200,
          contentLength: payload.length,
        );
      });

      final service = AppUpdateService(
        httpClient: client,
        tempDirProvider: () async => tempDir,
      );

      const info = AppUpdateInfo(
        currentVersion: '1.0.0',
        latestVersion: '1.1.0',
        tagName: 'v1.1.0',
        releaseNotes: '',
        apkDownloadUrl: 'https://example.com/app-release.apk',
        apkSizeBytes: 100,
        htmlUrl: '',
      );

      final progressEvents = <double>[];
      final file = await service.downloadApk(
        info,
        onProgress: progressEvents.add,
      );

      expect(file.path, p.join(tempDir.path, 'updates', 'app-release.apk'));
      expect(await file.exists(), isTrue);
      expect(await file.readAsBytes(), payload);
      expect(progressEvents, [0.4, 1.0]);
    });
  });
}
