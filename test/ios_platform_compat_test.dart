import 'dart:convert';
import 'dart:io';

import 'package:ahpu_next/app/widget_sync.dart';
import 'package:ahpu_next/app/widgets/update_dialog.dart';
import 'package:ahpu_next/core/auth/ahpu_auth_engine.dart';
import 'package:ahpu_next/core/auth/auth_exceptions.dart';
import 'package:ahpu_next/core/auth/wisedu_crypto.dart';
import 'package:ahpu_next/core/calendar/ahpu_calendar.dart';
import 'package:ahpu_next/core/config/app_meta.dart';
import 'package:ahpu_next/core/config/campus_config.dart';
import 'package:ahpu_next/core/design/prism.dart';
import 'package:ahpu_next/core/logging/app_log.dart';
import 'package:ahpu_next/core/native/platform_helpers.dart';
import 'package:ahpu_next/core/net/campus_net.dart';
import 'package:ahpu_next/core/net/http_pool.dart';
import 'package:ahpu_next/core/storage/hot_cache.dart';
import 'package:ahpu_next/core/storage/secure_vault.dart';
import 'package:ahpu_next/core/update/app_update_service.dart';
import 'package:ahpu_next/features/academic/academic_controller.dart';
import 'package:ahpu_next/features/academic/academic_models.dart';
import 'package:ahpu_next/features/services/campus_webview_page.dart';
import 'package:ahpu_next/features/timetable/timetable_controller.dart';
import 'package:ahpu_next/features/timetable/timetable_models.dart';
import 'package:ahpu_next/features/timetable/timetable_settings_page.dart';
import 'package:ahpu_next/features/weather/weather_controller.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart';

class _MockCampusAdapter implements HttpClientAdapter {
  _MockCampusAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _plainBody(
  String text, {
  int statusCode = 200,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    text,
    statusCode,
    headers: <String, List<String>>{
      Headers.contentTypeHeader: <String>['text/html; charset=utf-8'],
      ...?headers,
    },
  );
}

void main() {
  group('Dual-edition (Official vs CE) metadata defaults', () {
    test('defaults to official edition pointing at goesblank/AHPU_NEXT', () {
      expect(kAppEdition, 'official');
      expect(kIsCommunityEdition, isFalse);
      expect(kAppName, 'AHPU Next');
      expect(kRepoOwner, 'goesblank');
      expect(kRepoName, 'AHPU_NEXT');
      expect(kUpstreamRepoUrl, 'https://github.com/goesblank/AHPU_NEXT');
      expect(
        kCommunityEditionRepoUrl,
        'https://github.com/AHPU-Open/AHPU_NEXT-CE',
      );
    });
  });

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

    test('extracts Full .ipa over Lite .ipa in either asset order and falls back to default mirrors', () {
      final List<Map<String, Object?>> assetsFullFirst = <Map<String, Object?>>[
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
        <String, Object?>{
          'name': 'ahpu-next-ios-lite-unsigned.ipa',
          'browser_download_url':
              '$kRepoUrl/releases/download/v0.3.0/ahpu-next-ios-lite-unsigned.ipa',
          'size': 16000000,
        },
      ];
      for (final List<Map<String, Object?>> assets in <List<Map<String, Object?>>>[
        assetsFullFirst,
        assetsFullFirst.reversed.toList(),
      ]) {
        final AppReleaseInfo? info = AppReleaseInfo.fromGitHubReleaseJson(
          <String, Object?>{
            'tag_name': 'v0.3.0',
            'name': 'v0.3.0',
            'body': 'Release notes',
            'html_url': '$kRepoUrl/releases/tag/v0.3.0',
            'assets': assets,
          },
        );
        expect(info, isNotNull);
        expect(info!.apkUrl, endsWith('app-release.apk'));
        expect(info.ipaUrl, endsWith('ahpu-next-ios-unsigned.ipa'));
        expect(info.ipaSizeBytes, 22000000);
        expect(
          info.mirroredIpaUrl,
          startsWith(AppUpdateService.defaultMirrorPrefixes.first),
        );
      }
    });
  });

  group('Wave 1-4 audit regressions', () {
    test('kAppVersion stays synced with pubspec.yaml version', () {
      final String pubspec = File('pubspec.yaml').readAsStringSync();
      final RegExpMatch? m = RegExp(
        r'^version:\s*([^+\s]+)',
        multiLine: true,
      ).firstMatch(pubspec);
      expect(m, isNotNull);
      expect(kAppVersion, m!.group(1));
    });

    test('AhpuCalendar supports 2026-2027-2 spring semester and future termCode derivation', () {
      final AhpuSemesterCalendar spring = AhpuCalendar.semesterForDate(
        DateTime(2027, 2, 22),
      );
      expect(spring.termCode, '2026-2027-2');
      expect(spring.weekOf(DateTime(2027, 2, 22)), 1);
      expect(spring.statusLabelAt(DateTime(2027, 7, 15)), '暑假中');

      final AhpuSemesterCalendar future = AhpuCalendar.semesterForTermCode(
        '2027-2028-1',
      );
      expect(future.termCode, '2027-2028-1');
      expect(future.start.weekday, DateTime.monday);
      expect(future.maxWeeks, 20);
    });

    test('AHPU 4.0 5-level scores align with official tier midpoints and retakes deduplicate', () {
      expect(parseScoreNumber('优'), 95.0);
      expect(parseScoreNumber('良'), 79.0);
      expect(parseScoreNumber('中'), 70.0);
      expect(parseScoreNumber('及格'), 61.0);
      expect(GpaCalculator.gradePointForScore(parseScoreNumber('良')!), 3.0);
      expect(GpaCalculator.gradePointForScore(parseScoreNumber('中')!), 2.0);
      expect(GpaCalculator.gradePointForScore(parseScoreNumber('及格')!), 1.0);

      const String retakeHtml = '''
      <table>
        <tr><th>学年学期</th><th>课程代码</th><th>课程名称</th><th>学分</th><th>考试性质</th><th>最终成绩</th><th>绩点</th></tr>
        <tr><td>2026-2027 1</td><td>MATH101</td><td>高等数学</td><td>4</td><td>正考</td><td>45</td><td>0.0</td></tr>
        <tr><td>2026-2027 1</td><td>MATH101</td><td>高等数学</td><td>4</td><td>补考</td><td>65</td><td>1.3</td></tr>
      </table>
      ''';
      final AcademicSnapshot snap = AcademicController.parseAcademicBundle(
        planHtml: '',
        gradeHistoryHtml: retakeHtml,
      );
      expect(snap.scores.length, 2);
      expect(snap.scores[0].stableKey, isNot(snap.scores[1].stableKey));
      expect(snap.courseCount, 1);
      expect(snap.passedCount, 1);
      expect(snap.gradedCredits, '4');
    });

    test('CAS HTTP 401 with captcha body classifies as captcha_required without locking auth', () async {
      final CampusNetDetector detector = CampusNetDetector(
        cache: HotCache.inMemory(),
        probe: () async => true,
      );
      final HttpPool pool = HttpPool.forTesting(
        detector: detector,
        campusAdapter: _MockCampusAdapter((RequestOptions opt) async {
          if (opt.uri.path.contains('/authserver/checkNeedCaptcha.htl')) {
            return _plainBody('false');
          }
          if (opt.method == 'GET') {
            return _plainBody(
              '<form id="pwdFromId"><input name="execution" value="e1s1"/>'
              '<input id="pwdEncryptSalt" value="1234567890abcdef"/></form>',
            );
          }
          return _plainBody(
            '<div id="msg">验证码错误，请重新输入验证码</div>',
            statusCode: 401,
          );
        }),
      );
      final AhpuAuthEngine auth = AhpuAuthEngine(
        pool: pool,
        vault: SecureVault.inMemory(),
      );
      await expectLater(
        auth.bindCredentials(studentId: '202512340001', password: 'demo'),
        throwsA(
          isA<CampusAuthError>().having(
            (CampusAuthError e) => e.code,
            'code',
            'captcha_required',
          ),
        ),
      );
      expect(auth.status.value, isNot(AuthStatus.credentialError));
    });

    test('TimetableController.clearUserData clears snapshot while preserving settings', () async {
      final HotCache cache = HotCache.inMemory();
      final TimetableController tt = TimetableController(
        auth: AhpuAuthEngine(vault: SecureVault.inMemory()),
        cache: cache,
      );
      await tt.updateSettings(tt.settings.copyWith(showWeekend: false));
      await tt.addManualCourse(
        const CourseItem(
          id: 'manual_1',
          name: '测试课程',
          isManual: true,
          slots: <CourseSlot>[
            CourseSlot(dayOfWeek: 1, startNode: 1, endNode: 2, weeks: <int>[1]),
          ],
        ),
      );
      expect(tt.snapshot, isNotNull);
      await tt.clearUserData();
      expect(tt.snapshot, isNull);
      expect(tt.settings.showWeekend, isFalse);
    });

    test('DiagnosticRedactor masks 18-digit ID card, email, numeric JSON PII, and MOD_AUTH_CAS', () {
      const String sample =
          'id=34020220050101123X email=alice@example.com '
          '{"xh": 3220701001} MOD_AUTH_CAS=ST-SECRET-99';
      final String masked = DiagnosticRedactor.redactText(sample);
      expect(masked.contains('34020220050101123X'), isFalse);
      expect(masked.contains('alice@example.com'), isFalse);
      expect(masked.contains('3220701001'), isFalse);
      expect(masked.contains('ST-SECRET-99'), isFalse);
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

  group('iOS platform helpers, auth hardening & passkey v2', () {
    testWidgets('resolveSharePositionOrigin returns non-empty Rect on iPad viewport', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 1366);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      Rect? captured;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext context) {
              captured = resolveSharePositionOrigin(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(captured, isNotNull);
      expect(captured!.width, greaterThan(0));
      expect(captured!.height, greaterThan(0));
    });

    test('readWebViewCookiesWithRetry polls on iOS until satisfied and stops immediately on Android', () async {
      int iosCalls = 0;
      final String iosResult = await readWebViewCookiesWithRetry(
        'https://${CampusHosts.authserver}/authserver/login',
        platform: TargetPlatform.iOS,
        retryDelays: const <Duration>[
          Duration(milliseconds: 1),
          Duration(milliseconds: 1),
          Duration(milliseconds: 1),
        ],
        isSatisfied: (String c) => c.contains('CASTGC='),
        reader: (String _) async {
          iosCalls++;
          return iosCalls < 3 ? '' : 'CASTGC=TGT-IOS-OK; SESSION=1';
        },
      );
      expect(iosCalls, 3);
      expect(iosResult, contains('CASTGC=TGT-IOS-OK'));

      int androidCalls = 0;
      final String androidResult = await readWebViewCookiesWithRetry(
        'https://${CampusHosts.authserver}/authserver/login',
        platform: TargetPlatform.android,
        isSatisfied: (String c) => c.contains('CASTGC='),
        reader: (String _) async {
          androidCalls++;
          return '';
        },
      );
      expect(androidCalls, 1);
      expect(androidResult, isEmpty);
    });

    test('AhpuPasskeyVault supports ahpukey2 with CASTGC and stays backward-compatible with ahpukey1', () {
      final String v1 = AhpuPasskeyVault.encode(
        studentId: '202512340001',
        password: 'demo-password',
      );
      expect(v1, startsWith(AhpuPasskeyVault.prefix));
      final d1 = AhpuPasskeyVault.decode(v1);
      expect(d1, isNotNull);
      expect(d1!.studentId, '202512340001');
      expect(d1.password, 'demo-password');
      expect(d1.castgc, isNull);

      final String v2 = AhpuPasskeyVault.encode(
        studentId: '202512340001',
        password: 'demo-password',
        castgc: 'TGT-999-AHPU',
      );
      expect(v2, startsWith(AhpuPasskeyVault.prefixV2));
      final d2 = AhpuPasskeyVault.decode(v2);
      expect(d2, isNotNull);
      expect(d2!.studentId, '202512340001');
      expect(d2.castgc, 'TGT-999-AHPU');

      final String v2WebOnly = AhpuPasskeyVault.encode(
        studentId: '202512340001',
        password: '',
        castgc: 'TGT-WEB-ONLY',
      );
      final dWeb = AhpuPasskeyVault.decode(v2WebOnly);
      expect(dWeb, isNotNull);
      expect(dWeb!.password, isEmpty);
      expect(dWeb.castgc, 'TGT-WEB-ONLY');
    });

    test('isLikelyCaptchaImageBytes distinguishes PNG/JPEG from HTML/JSON', () {
      final Uint8List fakePng = Uint8List.fromList(<int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        ...List<int>.filled(40, 0x01),
      ]);
      final Uint8List fakeHtml = Uint8List.fromList(
        utf8.encode('<html><body>slider captcha required</body></html>'),
      );
      expect(AhpuAuthEngine.isLikelyCaptchaImageBytes(fakePng), isTrue);
      expect(AhpuAuthEngine.isLikelyCaptchaImageBytes(fakeHtml), isFalse);
    });

    test('CAS native captcha fetch + bindCredentials(captchaCode) + ahpukey2 import reuses CASTGC', () async {
      final List<String> postedCaptchas = <String>[];
      int casPostCount = 0;

      final CampusNetDetector detector = CampusNetDetector(
        cache: HotCache.inMemory(),
        probe: () async => true,
      );
      final _MockCampusAdapter adapter = _MockCampusAdapter((RequestOptions opt) async {
        final String path = opt.uri.path;
        if (path.contains('/authserver/checkNeedCaptcha.htl')) {
          return _plainBody('true');
        }
        if (path.contains('/authserver/getCaptcha.htl')) {
          final Uint8List png = Uint8List.fromList(<int>[
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            ...List<int>.filled(48, 0x22),
          ]);
          return ResponseBody.fromBytes(
            png,
            200,
            headers: <String, List<String>>{
              Headers.contentTypeHeader: <String>['image/png'],
            },
          );
        }
        if (path.contains('/authserver/login')) {
          if (opt.method == 'GET') {
            final String cookieHdr = '${opt.headers['cookie'] ?? opt.headers['Cookie'] ?? ''}';
            if (cookieHdr.contains('CASTGC=TGT-CARRIED-V2')) {
              return _plainBody(
                '',
                statusCode: 302,
                headers: <String, List<String>>{
                  'location': <String>['https://${CampusHosts.ehall}/login?ticket=ST-V2'],
                },
              );
            }
            return _plainBody(
              '<form id="pwdFromId">'
              '<input name="execution" value="e1s1"/>'
              '<input id="pwdEncryptSalt" value="1234567890abcdef"/>'
              '</form>',
              headers: <String, List<String>>{
                'set-cookie': <String>['SESSION=cap-sess; Path=/authserver'],
              },
            );
          }
          if (opt.method == 'POST') {
            casPostCount++;
            final Object? data = opt.data;
            if (data is Map) {
              postedCaptchas.add('${data['captcha'] ?? ''}');
            }
            return _plainBody(
              '',
              statusCode: 302,
              headers: <String, List<String>>{
                'set-cookie': <String>['CASTGC=TGT-CARRIED-V2; Path=/authserver; HttpOnly; Secure'],
                'location': <String>['https://${CampusHosts.ehall}/login?ticket=ST-CAP'],
              },
            );
          }
        }
        return _plainBody('ok');
      });

      final HttpPool pool = HttpPool.forTesting(
        detector: detector,
        campusAdapter: adapter,
      );
      final AhpuAuthEngine auth = AhpuAuthEngine(
        pool: pool,
        vault: SecureVault.inMemory(),
      );

      final Uint8List? img = await auth.fetchCasCaptchaImage();
      expect(img, isNotNull);
      expect(img!.length, greaterThanOrEqualTo(32));

      await auth.bindCredentials(
        studentId: '202512340001',
        password: 'secret',
        captchaCode: 'AB12',
      );
      expect(postedCaptchas, <String>['AB12']);
      expect(casPostCount, 1);

      final String passkeyV2 = await auth.exportPasskeyAsync(includeSession: true);
      expect(passkeyV2, startsWith(AhpuPasskeyVault.prefixV2));

      // 在新引擎导入 ahpukey2：应直接复用 CASTGC 302 放行，不再触发二次 POST 登录
      final HttpPool pool2 = HttpPool.forTesting(
        detector: detector,
        campusAdapter: adapter,
      );
      final AhpuAuthEngine auth2 = AhpuAuthEngine(
        pool: pool2,
        vault: SecureVault.inMemory(),
      );
      await auth2.importPasskey(passkeyV2, verifyOnline: true);
      expect(auth2.isBound, isTrue);
      expect(casPostCount, 1);
    });

    test('bindWebSessionFromWebView polls on iOS and syncCookiesToWebView uses native setWebViewCookies', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const MethodChannel nativeChannel = MethodChannel('com.goesblank.ahpu_next/native');
      int getCookieRounds = 0;
      List<Object?>? writtenCookies;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (MethodCall call) async {
            if (call.method == 'getWebViewCookies') {
              getCookieRounds++;
              // 前 2 轮（共 8 次 URL 查询）返回空模拟 WKHTTPCookieStore 同步延迟，第 3 轮返回 CASTGC
              if (getCookieRounds <= 8) return '';
              final String url = '${(call.arguments as Map?)?['url'] ?? ''}';
              if (url.contains('/authserver/')) {
                return 'CASTGC=TGT-IOS-POLL; SESSION=xyz';
              }
              return '';
            }
            if (call.method == 'setWebViewCookies') {
              writtenCookies = ((call.arguments as Map?)?['cookies']) as List<Object?>?;
              return true;
            }
            if (call.method == 'flushWebViewCookies') return true;
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativeChannel, null);
      });

      final CampusNetDetector detector = CampusNetDetector(
        cache: HotCache.inMemory(),
        probe: () async => true,
      );
      final HttpPool pool = HttpPool.forTesting(
        detector: detector,
        campusAdapter: _MockCampusAdapter((_) async => _plainBody('ok')),
      );
      final AhpuAuthEngine auth = AhpuAuthEngine(
        pool: pool,
        vault: SecureVault.inMemory(),
      );

      final result = await auth.bindWebSessionFromWebView(
        studentIdHint: '202512340001',
        platformOverride: TargetPlatform.iOS,
        iosRetryDelaysOverride: const <Duration>[
          Duration.zero,
          Duration(milliseconds: 1),
          Duration(milliseconds: 1),
        ],
      );
      expect(result.cookieCount, greaterThanOrEqualTo(2));
      expect(result.studentId, '202512340001');
      expect(getCookieRounds, greaterThan(8));

      await auth.syncCookiesToWebView(ensureWebVpn: false);
      expect(writtenCookies, isNotNull);
      expect(
        writtenCookies!.any(
          (Object? item) =>
              item is Map && item['name'] == 'CASTGC' && item['secure'] == true,
        ),
        isTrue,
      );
    });

    test('widget sync payload contract matches Swift AhpuLiveAttributes schema', () async {
      final HotCache cache = HotCache.inMemory();
      // 2026-09-07 为 2026-2027-1 第 2 周周一
      final TimetableSnapshot snapshot = TimetableSnapshot(
        termCode: '2026-2027-1',
        courses: const <CourseItem>[
          CourseItem(
            id: 'c_mon',
            name: '高等数学 A',
            slots: <CourseSlot>[
              CourseSlot(
                dayOfWeek: 1,
                startNode: 1,
                endNode: 2,
                weeks: <int>[2],
                teacher: '张老师',
                room: '2教305',
              ),
            ],
          ),
          CourseItem(
            id: 'c_wed',
            name: '数据结构与算法',
            slots: <CourseSlot>[
              CourseSlot(
                dayOfWeek: 3,
                startNode: 3,
                endNode: 4,
                weeks: <int>[2],
                teacher: '李老师',
                room: 'C座204',
              ),
            ],
          ),
        ],
        exams: <ExamItem>[
          ExamItem(
            id: 'ex_fri',
            courseName: '离散数学',
            date: DateTime(2026, 9, 11),
            timeRange: '09:00-11:00',
            room: '5教201',
            seat: '12',
          ),
        ],
        unscheduledExams: const <UnscheduledExam>[],
        fetchedAt: DateTime(2026, 9, 7, 7, 30),
      );
      await cache.put('timetable', 'snapshot', snapshot.toJson());

      final TimetableController tt = TimetableController(
        auth: AhpuAuthEngine(vault: SecureVault.inMemory()),
        cache: cache,
      )..hydrateSync();
      await tt.updateSettings(
        tt.settings.copyWith(
          widgetLayoutMode: TimetableSettings.layoutDualColumn,
          widgetCompactStyle: TimetableSettings.compactDualStack,
          widgetWeekStyle: TimetableSettings.weekColorGrid,
          widgetShowTeacher: true,
          widgetShowNodes: true,
          widgetShowRemaining: true,
          widgetSyncPalette: true,
          liveUpdatesEnabled: true,
          liveChipDisplayMode: TimetableSettings.liveChipRoomTime,
        ),
      );

      final WeatherController weather = WeatherController(cache: cache);
      final Map<String, dynamic> payload = buildWidgetSyncPayload(
        timetable: tt,
        weather: weather,
        themeConfig: const PrismThemeConfig(),
        now: DateTime(2026, 9, 7, 8, 0),
      );

      final Map<String, dynamic> c0 =
          (payload['today'] as List<dynamic>).first as Map<String, dynamic>;
      expect(c0['startMinutes'], 480);
      expect(c0['endMinutes'], 575);
      expect(c0['startNode'], 1);
      expect(c0['endNode'], 2);
      expect(c0['isEndingCourse'], isTrue);

      final Map<String, dynamic> ex0 =
          (payload['upcomingExams'] as List<dynamic>).first as Map<String, dynamic>;
      expect(ex0['daysLeft'], 4);
      expect(ex0['dateText'], '9.11');
      expect(ex0['startMinutes'], 540);
      expect(ex0['endMinutes'], 660);

      final String? dumpPath = Platform.environment['AHPU_DUMP_WIDGET_FIXTURE_PATH'];
      if (dumpPath != null && dumpPath.trim().isNotEmpty) {
        final File out = File(dumpPath.trim());
        await out.writeAsString(jsonEncode(payload), flush: true);
      }
    });
  });
}
