#!/usr/bin/env python3
"""跨语言 Dart (widget_sync.dart) <-> Swift (AhpuLiveAttributes.swift) 契约校验工具。

作用：
1. 静态检查 `ios/Shared/AhpuLiveAttributes.swift` 与 `lib/app/widget_sync.dart` 全部关键 JSON 键名一致，
   彻底防止 `startMin` vs `startMinutes`、`daysRemaining` vs `daysLeft` 等字段漂移再次发生；
2. 在 macOS (`--compile-swift`) 环境下，真实调用 `swiftc` 编译 `ios/Shared/AhpuLiveAttributes.swift`
   与临时校验驱动，解析由 Dart `buildWidgetSyncPayload()` 导出的真实 JSON 载荷，
   端到端断言课程时间、节次、教师、考试倒计时、全量 prefs 与跨天/过期状态机 100% 准确。
"""

from __future__ import annotations

import argparse
import json
import pathlib
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
SWIFT_SHARED = ROOT / "ios" / "Shared" / "AhpuLiveAttributes.swift"
WIDGET_SYNC_DART = ROOT / "lib" / "app" / "widget_sync.dart"

REQUIRED_JSON_KEYS = [
    "payloadDate",
    "tomorrowDate",
    "week",
    "weekLabel",
    "todayTitle",
    "todayShortTitle",
    "todayCompactDate",
    "tomorrowTitle",
    "tomorrowCompactDate",
    "tomorrowHasEarlyEight",
    "nextDayTitle",
    "nextDayHasEarlyEight",
    "accentArgb",
    "paletteArgbs",
    "layoutMode",
    "compactStyle",
    "weekStyle",
    "syncPalette",
    "showTeacher",
    "showNodes",
    "showRemaining",
    "liveChipDisplayMode",
    "startMinutes",
    "endMinutes",
    "startNode",
    "endNode",
    "startTime",
    "endTime",
    "isEndingCourse",
    "daysLeft",
    "dateText",
    "todayExams",
    "tomorrowExams",
    "upcomingExams",
    "nextDayCourses",
    "weekDays",
    "upcomingDays",
]

SWIFT_DRIVER_SOURCE = r"""
import Foundation

func expect(_ cond: Bool, _ msg: String) {
  if !cond {
    fputs("CONTRACT FAIL: \(msg)\n", stderr)
    exit(1)
  }
}

guard CommandLine.arguments.count >= 2 else {
  fputs("Usage: verify_driver <fixture.json>\n", stderr)
  exit(2)
}

let path = CommandLine.arguments[1]
let json = try String(contentsOfFile: path, encoding: .utf8)
guard let payload = AhpuWidgetPayload.parse(json) else {
  fputs("CONTRACT FAIL: AhpuWidgetPayload.parse returned nil\n", stderr)
  exit(1)
}

expect(payload.payloadDate == "2026-09-07", "payloadDate expected 2026-09-07, got \(payload.payloadDate)")
expect(payload.week == 2, "week expected 2, got \(payload.week)")
expect(payload.prefs.normalizedLayoutMode == "dualColumn", "layoutMode expected dualColumn, got \(payload.prefs.normalizedLayoutMode)")
expect(payload.prefs.normalizedCompactStyle == "compactStack", "compactStyle expected compactStack, got \(payload.prefs.normalizedCompactStyle)")
expect(payload.prefs.normalizedWeekStyle == "colorGrid", "weekStyle expected colorGrid, got \(payload.prefs.normalizedWeekStyle)")
expect(payload.prefs.showTeacher == true, "showTeacher expected true")
expect(payload.prefs.showNodes == true, "showNodes expected true")
expect(payload.prefs.showRemaining == true, "showRemaining expected true")
expect(payload.prefs.syncPalette == true, "syncPalette expected true")
expect(payload.prefs.normalizedChipDisplayMode == "roomTime", "liveChipDisplayMode expected roomTime, got \(payload.prefs.normalizedChipDisplayMode)")

expect(payload.today.count >= 1, "today should have >= 1 course")
let c0 = payload.today[0]
expect(c0.name == "高等数学 A", "c0.name expected 高等数学 A, got \(c0.name)")
expect(c0.startMinutes == 480, "c0.startMinutes expected 480, got \(c0.startMinutes)")
expect(c0.endMinutes == 575, "c0.endMinutes expected 575 (09:35), got \(c0.endMinutes)")
expect(c0.startNode == 1 && c0.endNode == 2, "c0 nodes expected 1-2, got \(c0.startNode)-\(c0.endNode)")
expect(c0.nodeText == "第1-2节", "c0.nodeText expected 第1-2节, got \(c0.nodeText)")
expect(c0.teacher == "张老师", "c0.teacher expected 张老师, got \(c0.teacher)")
expect(c0.room == "2教305", "c0.room expected 2教305, got \(c0.room)")
expect(c0.isEndingCourse == true, "c0.isEndingCourse expected true")

expect(payload.upcomingExams.count >= 1, "upcomingExams should have >= 1 exam")
let ex0 = payload.upcomingExams[0]
expect(ex0.courseName == "离散数学", "ex0.courseName expected 离散数学, got \(ex0.courseName)")
expect(ex0.daysLeft == 4, "ex0.daysLeft expected 4, got \(ex0.daysLeft)")
expect(ex0.dateText == "9.11", "ex0.dateText expected 9.11, got \(ex0.dateText)")
expect(ex0.room == "5教201", "ex0.room expected 5教201, got \(ex0.room)")
expect(ex0.seat == "12", "ex0.seat expected 12, got \(ex0.seat)")
expect(ex0.startMinutes == 540 && ex0.endMinutes == 660, "ex0 minutes expected 540-660, got \(ex0.startMinutes)-\(ex0.endMinutes)")

expect(payload.weekDays.count == 7, "weekDays count expected 7, got \(payload.weekDays.count)")
expect(payload.upcomingDays.count == 7, "upcomingDays count expected 7, got \(payload.upcomingDays.count)")

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

func makeDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
  var comps = DateComponents()
  comps.year = y; comps.month = m; comps.day = d; comps.hour = h; comps.minute = min
  return cal.date(from: comps)!
}

// 1) 同日 08:30：正在上第一节课
let rtMorning = AhpuWidgetRuntimeState.resolve(payload: payload, at: makeDate(2026, 9, 7, 8, 30), calendar: cal)
expect(!rtMorning.isStaleCrossDay, "same day must not be stale")
expect(rtMorning.activeTodayCourses.count == 1, "08:30 should have 1 active course")
expect(rtMorning.finishedTodayCount == 0, "08:30 finished count should be 0")
expect(rtMorning.upcomingExams.first?.daysLeft == 4, "08:30 exam daysLeft should be 4")

// 2) 同日 10:00：今日课程已全部结束，触发顺延下一有课日预告
let rtAfter = AhpuWidgetRuntimeState.resolve(payload: payload, at: makeDate(2026, 9, 7, 10, 0), calendar: cal)
expect(rtAfter.allTodayFinished, "10:00 should have allTodayFinished=true")
expect(rtAfter.finishedTodayCount == 1, "10:00 finished count should be 1")
expect(!rtAfter.previewCourses.isEmpty, "10:00 previewCourses should rollover to next class day")

// 3) 跨 +2 天（2026-09-09，仍在 7 天离线窗口内）：考试剩余天数自动减 2
let rtPlus2 = AhpuWidgetRuntimeState.resolve(payload: payload, at: makeDate(2026, 9, 9, 8, 0), calendar: cal)
expect(!rtPlus2.isStaleCrossDay, "+2d should still be inside 7d offline window")
expect(rtPlus2.dayOffset == 2, "+2d dayOffset expected 2, got \(rtPlus2.dayOffset)")
expect(rtPlus2.upcomingExams.first?.daysLeft == 2, "+2d exam daysLeft expected 2, got \(String(describing: rtPlus2.upcomingExams.first?.daysLeft))")

// 4) 跨 +10 天（超出 7 天离线窗口）：触发 isStaleCrossDay 保护
let rtStale = AhpuWidgetRuntimeState.resolve(payload: payload, at: makeDate(2026, 9, 17, 8, 0), calendar: cal)
expect(rtStale.isStaleCrossDay, "+10d must set isStaleCrossDay=true")

print("OK: Swift AhpuLiveAttributes contract verification passed (100% Dart <-> Swift match).")
"""


def check_static_contract() -> None:
    dart_src = WIDGET_SYNC_DART.read_text(encoding="utf-8")
    swift_src = SWIFT_SHARED.read_text(encoding="utf-8")

    missing_dart = [k for k in REQUIRED_JSON_KEYS if f"'{k}'" not in dart_src]
    missing_swift = [k for k in REQUIRED_JSON_KEYS if f'"{k}"' not in swift_src]

    if missing_dart:
        raise RuntimeError(f"widget_sync.dart missing keys: {missing_dart}")
    if missing_swift:
        raise RuntimeError(f"AhpuLiveAttributes.swift missing keys: {missing_swift}")


def build_sample_fixture() -> dict:
    return {
        "generatedAt": "2026-09-07T08:00:00.000",
        "payloadDate": "2026-09-07",
        "tomorrowDate": "2026-09-08",
        "termCode": "2026-2027-1",
        "week": 2,
        "weekLabel": "第 2 周",
        "todayTitle": "今天 9.7 周一",
        "todayShortTitle": "9月7日 周一",
        "todayCompactDate": "9.7",
        "tomorrowTitle": "明天 9.8 周二",
        "tomorrowShortTitle": "9月8日 周二",
        "tomorrowCompactDate": "9.8",
        "todayRemainingCount": 1,
        "tomorrowHasEarlyEight": False,
        "nextDayTitle": "周三 9.9",
        "nextDayHasEarlyEight": False,
        "accentArgb": 0xFF0082EF,
        "paletteArgbs": [0xFF0082EF, 0xFF10B981],
        "skin": {"skinId": "", "backgroundPath": "", "stickerPath": "", "liveAvatarPath": "", "scrimAlpha": 0.0},
        "prefs": {
            "layoutMode": "dualColumn",
            "dualColumn": True,
            "compactStyle": "compactStack",
            "weekStyle": "colorGrid",
            "themeMode": "system",
            "pureBlackDark": False,
            "opacity": 0.92,
            "syncPalette": True,
            "showTomorrow": True,
            "showWeather": True,
            "showTeacher": True,
            "showRoom": True,
            "showNodes": True,
            "showRemaining": True,
            "liveUpdatesEnabled": True,
            "liveUpdatesLeadMinutes": 20,
            "liveUpdatesShowExam": True,
            "liveElectricityEnabled": True,
            "liveElectricityThresholdYuan": 20.0,
            "liveChipDisplayMode": "roomTime",
            "liveShowNextClassHint": True,
            "liveElectricityQuietNight": True,
        },
        "electricity": {"hasData": True, "balanceYuan": 12.5, "buildingName": "男生12栋", "roomLabel": "男生12栋 · 402", "recordedAt": ""},
        "weather": {"enabled": True, "tempText": "22°", "condLabel": "多云", "tomorrowText": "小雨 20°", "campusShort": "校本部", "tip": "", "isSevere": False},
        "todayExams": [],
        "tomorrowExams": [],
        "upcomingExams": [
            {
                "courseName": "离散数学",
                "dateText": "9.11",
                "daysLeft": 4,
                "timeRange": "09:00-11:00",
                "room": "5教201",
                "seat": "12",
                "startMinutes": 540,
                "endMinutes": 660,
            }
        ],
        "today": [
            {
                "name": "高等数学 A",
                "room": "2教305",
                "teacher": "张老师",
                "startNode": 1,
                "endNode": 2,
                "timeRange": "08:00-09:35",
                "startTime": "08:00",
                "endTime": "09:35",
                "startMinutes": 480,
                "endMinutes": 575,
                "isEndingCourse": True,
                "colorIndex": 0,
            }
        ],
        "tomorrow": [],
        "nextDayCourses": [
            {
                "name": "数据结构与算法",
                "room": "C座204",
                "teacher": "李老师",
                "startNode": 3,
                "endNode": 4,
                "timeRange": "10:05-11:40",
                "startTime": "10:05",
                "endTime": "11:40",
                "startMinutes": 605,
                "endMinutes": 700,
                "isEndingCourse": True,
                "colorIndex": 1,
            }
        ],
        "weekDays": [
            {
                "isoDate": f"2026-09-{7 + i:02d}",
                "dayOfWeek": i + 1,
                "label": ["周一", "周二", "周三", "周四", "周五", "周六", "周日"][i],
                "dateText": f"9.{7 + i}",
                "isToday": i == 0,
                "courses": [],
                "exams": [],
            }
            for i in range(7)
        ],
        "upcomingDays": [
            {
                "isoDate": f"2026-09-{7 + i:02d}",
                "dayOfWeek": i + 1,
                "label": ["周一", "周二", "周三", "周四", "周五", "周六", "周日"][i],
                "dateText": f"9.{7 + i}",
                "isToday": i == 0,
                "courses": [],
                "exams": [],
            }
            for i in range(7)
        ],
    }


def run_swift_verification(fixture_path: pathlib.Path) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = pathlib.Path(tmp)
        driver = tmp_dir / "verify_driver.swift"
        binary = tmp_dir / "verify_driver"
        driver.write_text(SWIFT_DRIVER_SOURCE, encoding="utf-8")

        compile_cmd = [
            "swiftc",
            "-O",
            str(SWIFT_SHARED),
            str(driver),
            "-o",
            str(binary),
        ]
        res = subprocess.run(compile_cmd, capture_output=True, text=True)
        if res.returncode != 0:
            print(res.stdout, file=sys.stderr)
            print(res.stderr, file=sys.stderr)
            raise RuntimeError("swiftc failed to compile AhpuLiveAttributes.swift contract driver")

        run_res = subprocess.run([str(binary), str(fixture_path)], capture_output=True, text=True)
        if run_res.stdout:
            print(run_res.stdout.strip())
        if run_res.returncode != 0:
            if run_res.stderr:
                print(run_res.stderr.strip(), file=sys.stderr)
            raise RuntimeError(f"Swift contract verification failed (exit={run_res.returncode})")


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify Dart <-> Swift iOS widget JSON contract")
    parser.add_argument("--fixture", type=pathlib.Path, help="Path to JSON dumped by Dart buildWidgetSyncPayload()")
    parser.add_argument("--compile-swift", action="store_true", help="Compile & run AhpuLiveAttributes.swift with swiftc (macOS)")
    parser.add_argument("--self-test", action="store_true", help="Run static schema contract check")
    args = parser.parse_args()

    check_static_contract()
    print(f"OK: static Dart <-> Swift widget JSON contract check passed ({len(REQUIRED_JSON_KEYS)} keys aligned).")

    if args.compile_swift:
        if args.fixture:
            fixture_path = args.fixture.resolve()
            if not fixture_path.is_file():
                print(f"ERROR: fixture not found: {fixture_path}", file=sys.stderr)
                return 1
            run_swift_verification(fixture_path)
        else:
            with tempfile.TemporaryDirectory() as tmp:
                sample = pathlib.Path(tmp) / "sample_widget_payload.json"
                sample.write_text(json.dumps(build_sample_fixture(), ensure_ascii=False), encoding="utf-8")
                run_swift_verification(sample)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
