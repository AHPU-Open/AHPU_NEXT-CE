import 'package:ahpu_next/app/widgets/update_dialog.dart';
import 'package:ahpu_next/core/config/app_meta.dart';
import 'package:ahpu_next/core/design/prism.dart';
import 'package:ahpu_next/core/update/app_update_service.dart';
import 'package:ahpu_next/features/services/campus_webview_page.dart';
import 'package:ahpu_next/features/timetable/timetable_controller.dart';
import 'package:ahpu_next/features/timetable/timetable_settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart';

void main() {
  group('AppReleaseInfo iOS IPA & SideInstaller metadata', () {
    test('parses IPA fields from latest.json and builds official SideInstaller URL', () {
      const String sha =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      final AppReleaseInfo? info = AppReleaseInfo.fromManifestJson(
        <String, Object?>{
          'tag': 'v0.3.0',
          'name': 'AHPU Next v0.3.0',
          'body': '新增 iOS 支持',
          'htmlUrl': '$kRepoUrl/releases/tag/v0.3.0',
          'apkUrl': '$kRepoUrl/releases/download/v0.3.0/app-release.apk',
          'sha256': sha,
          'sizeBytes': 36000000,
          'ipaUrl':
              '$kRepoUrl/releases/download/v0.3.0/ahpu-next-ios-unsigned.ipa',
          'ipaSha256': sha,
          'ipaSizeBytes': 24000000,
          'altStoreSourceUrl': kDefaultAltStoreSourceUrl,
          'altStoreSourceCnUrl': kDefaultAltStoreSourceCnUrl,
          'mirrors': <String>['https://gh-proxy.com/'],
        },
      );

      expect(info, isNotNull);
      expect(info!.hasValidIpaSha256, isTrue);
      expect(info.ipaSizeBytes, 24000000);
      expect(
        info.mirroredIpaUrl,
        'https://gh-proxy.com/$kRepoUrl/releases/download/v0.3.0/ahpu-next-ios-unsigned.ipa',
      );
      final String sideUrl = info.buildSideInstallerUrl(useMirror: true);
      expect(sideUrl, startsWith('https://sideinstaller.net/open.html?url='));
      expect(sideUrl.contains('sideinstaller.com'), isFalse);
      expect(
        Uri.decodeComponent(sideUrl.split('url=').last),
        info.mirroredIpaUrl,
      );
    });

    test('extracts .ipa asset from GitHub Release JSON alongside .apk', () {
      final AppReleaseInfo? info = AppReleaseInfo.fromGitHubReleaseJson(
        <String, Object?>{
          'tag_name': 'v0.3.0',
          'name': 'v0.3.0',
          'body': 'Release notes',
          'html_url': '$kRepoUrl/releases/tag/v0.3.0',
          'assets': <Map<String, Object?>>[
            <String, Object?>{
              'name': 'app-release.apk',
              'browser_download_url':
                  '$kRepoUrl/releases/download/v0.3.0/app-release.apk',
              'size': 36000000,
            },
            <String, Object?>{
              'name': 'ahpu-next-ios-unsigned.ipa',
              'browser_download_url':
                  '$kRepoUrl/releases/download/v0.3.0/ahpu-next-ios-unsigned.ipa',
              'size': 22000000,
            },
          ],
        },
      );

      expect(info, isNotNull);
      expect(info!.apkUrl, endsWith('app-release.apk'));
      expect(info.ipaUrl, endsWith('ahpu-next-ios-unsigned.ipa'));
      expect(info.ipaSizeBytes, 22000000);
    });
  });

  group('CampusWebViewPage iOS compatibility', () {
    test('uses iPhone Safari UA on iOS and Android Chrome UA on Android', () {
      expect(
        CampusWebViewPage.resolveMobileUserAgent(platform: TargetPlatform.iOS),
        contains('iPhone'),
      );
      expect(
        CampusWebViewPage.resolveMobileUserAgent(
          platform: TargetPlatform.android,
        ),
        contains('Android'),
      );
    });

    test('treats WKWebView -999 and 102 redirect cancellations as benign', () {
      expect(
        CampusWebViewPage.isBenignNavigationError(
          WebResourceError(errorCode: -999, description: 'cancelled'),
        ),
        isTrue,
      );
      expect(
        CampusWebViewPage.isBenignNavigationError(
          WebResourceError(
            errorCode: 102,
            description: 'Frame load interrupted',
          ),
        ),
        isTrue,
      );
    });
  });

  group('iOS widget presentation', () {
    testWidgets(
      'showAppUpdateSheet renders SideInstaller & SideStore actions on iOS',
      (WidgetTester tester) async {
        const AppReleaseInfo rel = AppReleaseInfo(
        tag: 'v0.3.0',
        name: 'AHPU Next v0.3.0',
        body: '首次推出 iOS 测试版',
        htmlUrl: '$kRepoUrl/releases/tag/v0.3.0',
        apkUrl: '$kRepoUrl/releases/download/v0.3.0/app-release.apk',
        ipaUrl: '$kRepoUrl/releases/download/v0.3.0/ahpu-next-ios-unsigned.ipa',
        ipaSizeBytes: 24 * 1024 * 1024,
        mirrors: <String>['https://gh-proxy.com/'],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: PrismTheme.build(brightness: Brightness.light),
          home: Builder(
            builder: (BuildContext context) {
              return Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () => showAppUpdateSheet(
                      context,
                      release: rel,
                      currentVersion: '0.2.1',
                      isNewer: true,
                    ),
                    child: const Text('打开更新'),
                  ),
                ),
              );
            },
          ),
        ),
      );

      await tester.tap(find.text('打开更新'));
      await tester.pumpAndSettle();

      expect(find.text('通过 SideInstaller 一键安装'), findsOneWidget);
      expect(find.text('复制 SideStore 源'), findsOneWidget);
      expect(find.text('下载 IPA'), findsOneWidget);
      expect(find.text('国内加速下载并安装'), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'TimetableSettingsPage exposes iOS widgets/Dynamic Island and iOS notification guide',
      (WidgetTester tester) async {
        final TimetableController ctrl = TimetableController();
        await tester.pumpWidget(
          MaterialApp(
            theme: PrismTheme.build(brightness: Brightness.light),
            home: TimetableSettingsPage(controller: ctrl),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('桌面小组件'), findsOneWidget);
        expect(find.text('灵动岛与课表实况'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('通知权限设置'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('通知权限设置'), findsOneWidget);
        expect(find.text('后台运行设置'), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'TimetableLiveUpdateSettingsPage renders iOS Dynamic Island labels without exact-alarm pill',
      (WidgetTester tester) async {
        final TimetableController ctrl = TimetableController();
        await tester.pumpWidget(
          MaterialApp(
            theme: PrismTheme.build(brightness: Brightness.light),
            home: TimetableLiveUpdateSettingsPage(controller: ctrl),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('灵动岛与实时活动'), findsOneWidget);
        expect(find.text('iOS 实时活动权限'), findsOneWidget);
        expect(find.text('准时闹钟权限'), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  });
}
