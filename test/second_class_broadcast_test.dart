import 'package:ahpu_next/app/tabs/profile_tab.dart';
import 'package:ahpu_next/core/auth/ahpu_auth_engine.dart';
import 'package:ahpu_next/core/design/prism.dart';
import 'package:ahpu_next/core/net/campus_net.dart';
import 'package:ahpu_next/core/storage/hot_cache.dart';
import 'package:ahpu_next/core/storage/secure_vault.dart';
import 'package:ahpu_next/features/second_class/second_class_broadcast_sheet.dart';
import 'package:ahpu_next/features/second_class/second_class_controller.dart';
import 'package:ahpu_next/features/second_class/second_class_models.dart';
import 'package:ahpu_next/features/second_class/second_class_page.dart';
import 'package:ahpu_next/features/timetable/timetable_controller.dart';
import 'package:ahpu_next/features/weather/weather_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSecondClassController extends SecondClassController {
  _FakeSecondClassController({
    super.auth,
    super.cache,
  });

  final List<String> enrolledIds = <String>[];

  @override
  Future<String> enrolActivity(String acid) async {
    enrolledIds.add(acid);
    return '报名成功';
  }

  @override
  Future<void> refreshOverview() async {}

  @override
  Future<void> loadTopics() async {}

  @override
  Future<void> loadSquare({
    SecondClassChannel channel = SecondClassChannel.latest,
    String keyword = '',
    String topicValue = '',
    int pageIndex = 0,
  }) async {}
}

SecondClassActivity _makeAct({
  required String id,
  required String title,
  String startTime = '2026-12-29 18:30:00',
  String endTime = '2026-12-29 20:30:00',
  String enrolStart = '2026-12-27 08:00:00',
  String enrolEnd = '2026-12-28 22:00:00',
  String categoryName = '智育',
  String hoursText = '2',
  int enrolledCount = 12,
  int capacity = 60,
  bool isEnrolled = false,
  bool requiresMaterial = false,
  bool? serverShowEligible = true,
  String canEnrollMessage = '',
  String organizer = '人工智能学院团委',
  String location = '图书馆学术报告厅',
}) {
  return SecondClassActivity(
    id: id,
    title: title,
    categoryName: categoryName,
    startTime: startTime,
    endTime: endTime,
    enrolStart: enrolStart,
    enrolEnd: enrolEnd,
    hoursText: hoursText,
    enrolledCount: enrolledCount,
    capacity: capacity,
    isEnrolled: isEnrolled,
    requiresMaterial: requiresMaterial,
    serverShowEligible: serverShowEligible,
    canEnrollMessage: canEnrollMessage,
    organizer: organizer,
    location: location,
    statusCode: 5,
    statusText: '报名中',
  );
}

void main() {
  final DateTime now = DateTime(2026, 12, 27, 22, 0);

  group('SecondClassActivity.isEnrollableNowAt & selection', () {
    test('filters only immediately enrollable activities and sorts newest first', () {
      final List<SecondClassActivity> pool = <SecondClassActivity>[
        _makeAct(
          id: 'ACT_OLD',
          title: '较早可报名活动',
          startTime: '2026-12-28 14:00:00',
        ),
        _makeAct(
          id: 'ACT_NEW',
          title: '最新可报名活动',
          startTime: '2026-12-30 19:00:00',
        ),
        _makeAct(
          id: 'ACT_NOT_STARTED',
          title: '报名尚未开始',
          enrolStart: '2026-12-28 08:00:00',
        ),
        _makeAct(
          id: 'ACT_ENDED',
          title: '报名已截止',
          enrolEnd: '2026-12-27 12:00:00',
        ),
        _makeAct(
          id: 'ACT_FULL',
          title: '人数已满',
          enrolledCount: 60,
          capacity: 60,
        ),
        _makeAct(
          id: 'ACT_ENROLLED',
          title: '已报名活动',
          isEnrolled: true,
        ),
        _makeAct(
          id: 'ACT_INELIGIBLE',
          title: '不符合面向范围',
          serverShowEligible: false,
        ),
        _makeAct(
          id: 'ACT_SEEN',
          title: '已播报过的新活动',
          startTime: '2026-12-31 10:00:00',
        ),
      ];

      final List<SecondClassActivity> selected =
          SecondClassController.selectBroadcastActivities(
            pool,
            seenIds: const <String>{'ACT_SEEN'},
            now: now,
          );
      expect(
        selected.map((SecondClassActivity a) => a.id).toList(),
        <String>['ACT_NEW', 'ACT_OLD', 'ACT_NOT_STARTED'],
      );

      final List<SecondClassActivity> forced =
          SecondClassController.selectBroadcastActivities(
            pool,
            seenIds: const <String>{'ACT_SEEN'},
            now: now,
            includeSeen: true,
            maxItems: 2,
          );
      expect(
        forced.map((SecondClassActivity a) => a.id).toList(),
        <String>['ACT_SEEN', 'ACT_NEW'],
      );
    });

    test('builds single and multi-item notification payloads accurately', () {
      final single = SecondClassController.buildBroadcastNotificationPayload(
        <SecondClassActivity>[
          _makeAct(id: 'N1', title: '开源社区宣讲会', hoursText: '2'),
        ],
        now: now,
      );
      expect(single.title, '二课新活动可报名');
      expect(single.body, contains('开源社区宣讲会'));
      expect(single.body, contains('智育'));

      final multi = SecondClassController.buildBroadcastNotificationPayload(
        <SecondClassActivity>[
          _makeAct(id: 'N1', title: '开源社区宣讲会', hoursText: '2'),
          _makeAct(
            id: 'N2',
            title: '志愿服务实践',
            categoryName: '劳育',
            hoursText: '3',
          ),
        ],
        now: now,
      );
      expect(multi.title, '发现 2 项二课可报名新活动');
      expect(multi.lines.length, 2);
      expect(multi.lines.first, contains('开源社区宣讲会'));
      expect(multi.lines.last, contains('志愿服务实践'));
    });

    test('checkAndNotifyBroadcastActivities marks seen only when notification succeeds', () async {
      final HotCache cache = HotCache.inMemory();
      final AhpuAuthEngine auth = AhpuAuthEngine(vault: SecureVault.inMemory());
      auth.credential.value = const PortalCredential(
        studentId: '202512340001',
        password: 'demo',
      );
      bool allowNotify = false;
      final List<String> sentTitles = <String>[];

      final SecondClassController ctrl = SecondClassController(
        auth: auth,
        cache: cache,
        broadcastFetcher: () async => <SecondClassActivity>[
          _makeAct(id: 'NOTIF_1', title: '智能机器人沙龙'),
        ],
        broadcastNotifier: ({
          required String title,
          required String body,
          List<String> lines = const <String>[],
          String summary = '',
        }) async {
          sentTitles.add(title);
          return allowNotify;
        },
      );

      // 通知权限未开（返回 false）时不吞掉未读状态
      final failedRes = await ctrl.checkAndNotifyBroadcastActivities(now: now);
      expect(failedRes.activities.length, 1);
      expect(failedRes.notified, isFalse);
      expect(ctrl.broadcastState.seenActivityIds, isEmpty);

      // 通知发送成功后再记为已读
      allowNotify = true;
      final okRes = await ctrl.checkAndNotifyBroadcastActivities(
        now: now.add(const Duration(minutes: 40)),
      );
      expect(okRes.activities.length, 1);
      expect(okRes.notified, isTrue);
      expect(sentTitles.last, '二课新活动可报名');
      expect(ctrl.broadcastState.seenActivityIds, <String>['NOTIF_1']);
    });
  });

  group('SecondClassController broadcast throttling, dedup & mute', () {
    test('enforces cooldown, dedup, mute-today, account isolation & error safety', () async {
      final HotCache cache = HotCache.inMemory();
      final AhpuAuthEngine auth = AhpuAuthEngine(vault: SecureVault.inMemory());
      int fetchCalls = 0;
      bool shouldThrow = false;
      List<SecondClassActivity> serverActs = <SecondClassActivity>[
        _makeAct(id: 'A1', title: '开源社区宣讲会'),
      ];

      final SecondClassController ctrl = SecondClassController(
        auth: auth,
        cache: cache,
        broadcastFetcher: () async {
          fetchCalls++;
          if (shouldThrow) throw StateError('network down');
          return serverActs;
        },
      );

      // 1. 未绑定账号时静默跳过
      expect(await ctrl.checkNewEligibleActivitiesForBroadcast(now: now), isEmpty);
      expect(fetchCalls, 0);

      // 2. 绑定占位学号后，网络异常不消耗冷却期
      auth.credential.value = const PortalCredential(
        studentId: '202512340001',
        password: 'demo',
      );
      shouldThrow = true;
      expect(await ctrl.checkNewEligibleActivitiesForBroadcast(now: now), isEmpty);
      expect(fetchCalls, 1);

      shouldThrow = false;
      final List<SecondClassActivity> first = await ctrl
          .checkNewEligibleActivitiesForBroadcast(
            now: now.add(const Duration(minutes: 1)),
          );
      expect(first.map((SecondClassActivity a) => a.id), <String>['A1']);
      expect(fetchCalls, 2);

      // 3. 冷却期内（默认 30 分钟）不再重复请求
      expect(
        await ctrl.checkNewEligibleActivitiesForBroadcast(
          now: now.add(const Duration(minutes: 10)),
        ),
        isEmpty,
      );
      expect(fetchCalls, 2);

      // 4. 标记已播报且过冷却期后，旧活动不重复播报，仅播报新活动
      await ctrl.markBroadcastSeen(const <String>['A1']);
      serverActs = <SecondClassActivity>[
        _makeAct(id: 'A1', title: '开源社区宣讲会'),
        _makeAct(id: 'A2', title: '机器人创新实践营'),
      ];
      final List<SecondClassActivity> second = await ctrl
          .checkNewEligibleActivitiesForBroadcast(
            now: now.add(const Duration(minutes: 40)),
          );
      expect(second.map((SecondClassActivity a) => a.id), <String>['A2']);
      expect(fetchCalls, 3);

      // 5. 今日不再提示阻止当天自动弹窗，次日自动恢复
      await ctrl.muteBroadcastForToday(now);
      expect(ctrl.broadcastState.isMutedAt(now), isTrue);
      expect(
        await ctrl.checkNewEligibleActivitiesForBroadcast(
          now: now.add(const Duration(hours: 1)),
        ),
        isEmpty,
      );
      expect(fetchCalls, 3);

      // force=true 可手动预览
      final List<SecondClassActivity> manual = await ctrl
          .checkNewEligibleActivitiesForBroadcast(
            force: true,
            now: now.add(const Duration(hours: 1)),
          );
      expect(manual.length, 2);
      expect(fetchCalls, 4);

      // 次日自动恢复
      final DateTime nextDay = DateTime(2026, 12, 28, 9, 0);
      final List<SecondClassActivity> resumed = await ctrl
          .checkNewEligibleActivitiesForBroadcast(now: nextDay);
      expect(resumed.map((SecondClassActivity a) => a.id), <String>['A2']);
      expect(fetchCalls, 5);

      // 6. 关闭开关后自动探测返回空
      await ctrl.updateBroadcastSettings(
        ctrl.broadcastSettings.copyWith(enabled: false),
      );
      expect(
        await ctrl.checkNewEligibleActivitiesForBroadcast(
          now: nextDay.add(const Duration(hours: 2)),
        ),
        isEmpty,
      );
      expect(fetchCalls, 5);

      // 重新开启并切账号后，已读记录隔离重置
      await ctrl.updateBroadcastSettings(
        ctrl.broadcastSettings.copyWith(enabled: true),
      );
      auth.credential.value = const PortalCredential(
        studentId: 'test_student_b',
        password: 'demo',
      );
      final List<SecondClassActivity> otherAccount = await ctrl
          .checkNewEligibleActivitiesForBroadcast(
            now: nextDay.add(const Duration(hours: 3)),
          );
      expect(otherAccount.map((SecondClassActivity a) => a.id), containsAll(<String>['A1', 'A2']));
    });

    test('bounds seenActivityIds history to 200 items', () async {
      final HotCache cache = HotCache.inMemory();
      final AhpuAuthEngine auth = AhpuAuthEngine(vault: SecureVault.inMemory());
      auth.credential.value = const PortalCredential(
        studentId: '202512340001',
        password: 'demo',
      );
      final SecondClassController ctrl = SecondClassController(
        auth: auth,
        cache: cache,
      );
      await ctrl.markBroadcastSeen(
        List<String>.generate(240, (int i) => 'ACT_$i'),
      );
      expect(
        ctrl.broadcastState.seenActivityIds.length,
        SecondClassBroadcastState.maxSeenHistory,
      );
      expect(ctrl.broadcastState.seenActivityIds.first, 'ACT_40');
      expect(ctrl.broadcastState.seenActivityIds.last, 'ACT_239');
    });
  });

  group('SecondClass broadcast UI & settings integration', () {
    testWidgets('broadcast sheet supports one-tap enroll, material badge, mute & view all', (
      WidgetTester tester,
    ) async {
      final HotCache cache = HotCache.inMemory();
      final AhpuAuthEngine auth = AhpuAuthEngine(vault: SecureVault.inMemory());
      auth.credential.value = const PortalCredential(
        studentId: '202512340001',
        password: 'demo',
      );
      final _FakeSecondClassController ctrl = _FakeSecondClassController(
        auth: auth,
        cache: cache,
      );
      final List<SecondClassActivity> acts = <SecondClassActivity>[
        _makeAct(id: 'B1', title: '智能车竞赛宣讲'),
        _makeAct(
          id: 'B2',
          title: '志愿服务材料申报',
          categoryName: '劳育',
          requiresMaterial: true,
        ),
      ];
      bool viewedAll = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: PrismTheme.build(brightness: Brightness.light),
          home: Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () {
                    showSecondClassBroadcastSheet(
                      context,
                      controller: ctrl,
                      activities: acts,
                      onViewAllEligible: () => viewedAll = true,
                    );
                  },
                  child: const Text('打开播报'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开播报'));
      await tester.pumpAndSettle();

      expect(find.text('二课最新可报名活动'), findsOneWidget);
      expect(find.text('发现 2 项最新可报名活动'), findsOneWidget);
      expect(find.text('智能车竞赛宣讲'), findsOneWidget);
      expect(find.text('志愿服务材料申报'), findsOneWidget);
      expect(find.text('一键报名'), findsOneWidget);
      expect(find.text('去提交材料'), findsOneWidget);
      expect(ctrl.broadcastState.seenActivityIds, containsAll(<String>['B1', 'B2']));

      // 一键报名
      await tester.tap(find.text('一键报名'));
      await tester.pumpAndSettle();
      expect(ctrl.enrolledIds, <String>['B1']);
      expect(find.text('已报名'), findsOneWidget);

      // 查看全部可报名
      await tester.tap(find.text('查看全部可报名'));
      await tester.pumpAndSettle();
      expect(viewedAll, isTrue);

      // 再次打开并点击今日不再提示
      await tester.tap(find.text('打开播报'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('今日不再提示'));
      await tester.pumpAndSettle();
      expect(ctrl.isBroadcastMutedToday, isTrue);
    });

    testWidgets('ProfileTab toggles second-class broadcast setting', (
      WidgetTester tester,
    ) async {
      final HotCache cache = HotCache.inMemory();
      final AhpuAuthEngine auth = AhpuAuthEngine(vault: SecureVault.inMemory());
      final _FakeSecondClassController scCtrl = _FakeSecondClassController(
        auth: auth,
        cache: cache,
      );
      final PrismThemeController themeCtrl = PrismThemeController(
        const PrismThemeConfig(),
      );
      final WeatherController weatherCtrl = WeatherController(cache: cache);
      final TimetableController ttCtrl = TimetableController(
        auth: auth,
        cache: cache,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: PrismTheme.build(brightness: Brightness.light),
          home: Scaffold(
            body: ProfileTab(
              themeController: themeCtrl,
              authEngine: auth,
              netDetector: CampusNetDetector.instance,
              weatherController: weatherCtrl,
              timetableController: ttCtrl,
              secondClassController: scCtrl,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Finder tile = find.text('二课可报名活动通知提醒');
      expect(tile, findsOneWidget);
      expect(scCtrl.broadcastSettings.enabled, isTrue);

      final Finder switchFinder = find.descendant(
        of: find.ancestor(of: tile, matching: find.byType(PrismListTile)),
        matching: find.byType(Switch),
      );
      await tester.ensureVisible(switchFinder);
      await tester.pumpAndSettle();
      await tester.tap(switchFinder);
      await tester.pumpAndSettle();
      expect(scCtrl.broadcastSettings.enabled, isFalse);
      expect(find.text('已关闭，可在第二课堂页手动查看'), findsOneWidget);
    });

    testWidgets('SecondClassPage supports initialTab and initialChannel', (
      WidgetTester tester,
    ) async {
      final HotCache cache = HotCache.inMemory();
      final AhpuAuthEngine auth = AhpuAuthEngine(vault: SecureVault.inMemory());
      final _FakeSecondClassController ctrl = _FakeSecondClassController(
        auth: auth,
        cache: cache,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: PrismTheme.build(brightness: Brightness.light),
          home: SecondClassPage(
            controller: ctrl,
            initialTab: 1,
            initialChannel: SecondClassChannel.eligible,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('可报名活动播报'), findsOneWidget);
      expect(find.text('可报名'), findsWidgets);
    });
  });
}
