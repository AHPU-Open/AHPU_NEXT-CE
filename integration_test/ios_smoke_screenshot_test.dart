import 'package:ahpu_next/app/app.dart';
import 'package:ahpu_next/core/auth/ahpu_auth_engine.dart';
import 'package:ahpu_next/core/logging/app_log.dart';
import 'package:ahpu_next/core/net/campus_net.dart';
import 'package:ahpu_next/core/net/http_pool.dart';
import 'package:ahpu_next/core/storage/hot_cache.dart';
import 'package:ahpu_next/core/storage/secure_vault.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

Future<void> _pumpFrames(WidgetTester tester, {int count = 6}) async {
  for (int i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

void main() {
  final IntegrationTestWidgetsFlutterBinding binding =
      IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('iOS Simulator smoke walkthrough and screenshots', (
    WidgetTester tester,
  ) async {
    await Future.wait<void>(<Future<void>>[
      HotCache.instance.preload(),
      SecureVault.instance.warmUp(),
    ]);
    AppLog.instance.loadEnabledState(false);
    await Future.wait<void>(<Future<void>>[
      AhpuAuthEngine.instance.warmUp(),
      CampusNetDetector.instance.init(
        onNetworkChanged: HttpPool.instance.onNetworkChanged,
      ),
    ]);

    await tester.pumpWidget(const AhpuNextApp());
    await _pumpFrames(tester, count: 10);

    expect(tester.takeException(), isNull);
    await binding.takeScreenshot('01_home');

    // 切换至「学习」Tab
    final Finder studyTab = find.text('学习');
    if (studyTab.evaluate().isNotEmpty) {
      await tester.tap(studyTab.last);
      await _pumpFrames(tester, count: 8);
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('02_study');
    }

    // 切换至「我的」Tab
    final Finder profileTab = find.text('我的');
    if (profileTab.evaluate().isNotEmpty) {
      await tester.tap(profileTab.last);
      await _pumpFrames(tester, count: 8);
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('03_profile');
    }

    // 进入「外观、主题色与图标」页
    final Finder appearanceEntry = find.text('外观、主题色与图标');
    if (appearanceEntry.evaluate().isNotEmpty) {
      await tester.tap(appearanceEntry.first);
      await _pumpFrames(tester, count: 8);
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('04_appearance');

      // 返回「我的」Tab
      final Finder backBtn = find.byTooltip('Back');
      if (backBtn.evaluate().isNotEmpty) {
        await tester.tap(backBtn.first);
        await _pumpFrames(tester, count: 6);
      } else {
        final NavigatorState nav = tester.state<NavigatorState>(
          find.byType(Navigator).first,
        );
        if (nav.canPop()) {
          nav.pop();
          await _pumpFrames(tester, count: 6);
        }
      }
    }

    // 进入「灵动岛与课表实况」页
    final Finder liveEntry = find.text('灵动岛与课表实况');
    if (liveEntry.evaluate().isNotEmpty) {
      await tester.tap(liveEntry.first);
      await _pumpFrames(tester, count: 8);
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('06_live_island');

      final Finder backBtn2 = find.byTooltip('Back');
      if (backBtn2.evaluate().isNotEmpty) {
        await tester.tap(backBtn2.first);
        await _pumpFrames(tester, count: 6);
      } else {
        final NavigatorState nav = tester.state<NavigatorState>(
          find.byType(Navigator).first,
        );
        if (nav.canPop()) {
          nav.pop();
          await _pumpFrames(tester, count: 6);
        }
      }
    }

    // 滚动并进入「关于 AHPU Next」页
    final Finder scrollables = find.byType(Scrollable);
    if (scrollables.evaluate().isNotEmpty) {
      await tester.drag(scrollables.first, const Offset(0, -360));
      await _pumpFrames(tester, count: 6);
    }
    final Finder aboutEntry = find.text('关于 AHPU Next');
    if (aboutEntry.evaluate().isNotEmpty) {
      await tester.tap(aboutEntry.first);
      await _pumpFrames(tester, count: 8);
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('05_about');
    }
  });
}
