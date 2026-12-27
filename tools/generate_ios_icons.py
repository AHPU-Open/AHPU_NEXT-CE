#!/usr/bin/env python3
"""从 assets/icons/ 生成 iOS 主应用图标集 (AppIcon.appiconset) 及 7 套原生备用图标。

用法：
    python3 tools/generate_ios_icons.py
"""

from __future__ import annotations

import json
import pathlib
import sys
from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parent.parent
ASSETS_DIR = ROOT / "assets" / "icons"
IOS_RUNNER_DIR = ROOT / "ios" / "Runner"
APPICONSET_DIR = IOS_RUNNER_DIR / "Assets.xcassets" / "AppIcon.appiconset"
ALT_ICONS_DIR = IOS_RUNNER_DIR / "AlternateIcons"

PRIMARY_SOURCE = ASSETS_DIR / "app_icon.png"

# 与 lib/core/native/native_bridge.dart 中 AppIconPreset.key 一一对应（除 default 外）
ALTERNATE_ICON_SOURCES: list[tuple[str, str]] = [
    ("alt", "app_icon_alt.png"),
    ("mascot", "app_icon_mascot.png"),
    ("mascot_color", "app_icon_mascot_color.png"),
    ("starry", "app_icon_starry.png"),
    ("crest_ivory", "app_icon_crest_ivory.png"),
    ("crest_crimson", "app_icon_crest_crimson.png"),
    ("crest_minimal", "app_icon_crest_minimal.png"),
]

# 标准 iOS / iPadOS / App Store AppIcon 尺寸清单
APPICON_SPECS: list[tuple[str, str, str, int]] = [
    ("iphone", "20x20", "2x", 40),
    ("iphone", "20x20", "3x", 60),
    ("iphone", "29x29", "1x", 29),
    ("iphone", "29x29", "2x", 58),
    ("iphone", "29x29", "3x", 87),
    ("iphone", "40x40", "2x", 80),
    ("iphone", "40x40", "3x", 120),
    ("iphone", "60x60", "2x", 120),
    ("iphone", "60x60", "3x", 180),
    ("ipad", "20x20", "1x", 20),
    ("ipad", "20x20", "2x", 40),
    ("ipad", "29x29", "1x", 29),
    ("ipad", "29x29", "2x", 58),
    ("ipad", "40x40", "1x", 40),
    ("ipad", "40x40", "2x", 80),
    ("ipad", "76x76", "1x", 76),
    ("ipad", "76x76", "2x", 152),
    ("ipad", "83.5x83.5", "2x", 167),
    ("ios-marketing", "1024x1024", "1x", 1024),
]


def load_opaque_square(path: pathlib.Path) -> Image.Image:
    """加载图标并转为无透明通道的 RGB 正方形（符合 Apple AppIcon 规范）。"""
    img = Image.open(path).convert("RGBA")
    side = max(img.size)
    # 使用四角边缘主色/纯白兜底铺底，消除 Alpha 透明通道
    bg = Image.new("RGBA", (side, side), (255, 255, 255, 255))
    offset = ((side - img.width) // 2, (side - img.height) // 2)
    bg.alpha_composite(img, dest=offset)
    return bg.convert("RGB")


def generate_primary_appiconset() -> int:
    if not PRIMARY_SOURCE.is_file():
        raise FileNotFoundError(f"Primary icon missing: {PRIMARY_SOURCE}")

    APPICONSET_DIR.mkdir(parents=True, exist_ok=True)
    # 清理旧 png，防止残留孤立文件
    for old in APPICONSET_DIR.glob("*.png"):
        old.unlink()

    base = load_opaque_square(PRIMARY_SOURCE)
    entries = []
    for idiom, size_label, scale, px in APPICON_SPECS:
        filename = f"Icon-App-{size_label}@{scale}.png"
        out_path = APPICONSET_DIR / filename
        resized = base.resize((px, px), Image.Resampling.LANCZOS)
        resized.save(out_path, format="PNG", optimize=True)
        entries.append(
            {
                "idiom": idiom,
                "size": size_label,
                "scale": scale,
                "filename": filename,
            }
        )

    contents = {
        "images": entries,
        "info": {"version": 1, "author": "xcode"},
    }
    (APPICONSET_DIR / "Contents.json").write_text(
        json.dumps(contents, indent=2) + "\n", encoding="utf-8"
    )
    return len(entries)


def generate_alternate_icons() -> int:
    ALT_ICONS_DIR.mkdir(parents=True, exist_ok=True)
    for old in ALT_ICONS_DIR.glob("*.png"):
        old.unlink()

    count = 0
    for key, src_name in ALTERNATE_ICON_SOURCES:
        src_path = ASSETS_DIR / src_name
        if not src_path.is_file():
            raise FileNotFoundError(f"Alternate icon source missing: {src_path}")
        base = load_opaque_square(src_path)
        for suffix, px in (("@2x", 120), ("@3x", 180)):
            out_path = ALT_ICONS_DIR / f"app_icon_{key}{suffix}.png"
            base.resize((px, px), Image.Resampling.LANCZOS).save(
                out_path, format="PNG", optimize=True
            )
            count += 1
    return count


def main() -> int:
    if not IOS_RUNNER_DIR.is_dir():
        print(
            f"ERROR: {IOS_RUNNER_DIR} does not exist. Bootstrap ios/ first.",
            file=sys.stderr,
        )
        return 1

    primary_cnt = generate_primary_appiconset()
    alt_cnt = generate_alternate_icons()
    print(
        f"OK: Generated {primary_cnt} primary AppIcon PNGs and "
        f"{alt_cnt} alternate icon PNGs (7 presets x @2x/@3x)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
