#!/usr/bin/env python3
"""生成并严格校验 AltStore / SideStore 双份订阅源（直连源 + 国内镜像源）。

强制校验规则：
1. 必须包含顶层 `identifier` 与新版 `apps[].versions[]` 完整字段（version、buildVersion、
   date、downloadURL、size、sha256、minOSVersion、localizedDescription）；
2. 直接解析目标 `.ipa` 中的 `Payload/Runner.app/Info.plist`，强制校验
   `version == CFBundleShortVersionString` 且 `buildVersion == CFBundleVersion`，
   避免 SideStore 解析报错或陷入无限提示更新循环。
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import pathlib
import plistlib
import sys
import tempfile
import zipfile
from typing import Any


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest().lower()


def read_ipa_info_plist(ipa_path: pathlib.Path) -> dict[str, Any]:
    if not ipa_path.is_file():
        raise FileNotFoundError(f"IPA not found: {ipa_path}")
    with zipfile.ZipFile(ipa_path, "r") as zf:
        candidates = [
            name
            for name in zf.namelist()
            if name.startswith("Payload/")
            and name.endswith(".app/Info.plist")
            and name.count("/") == 2
        ]
        if not candidates:
            raise RuntimeError(f"No Payload/*.app/Info.plist found inside {ipa_path}")
        raw = zf.read(candidates[0])
    data = plistlib.loads(raw)
    if not isinstance(data, dict):
        raise RuntimeError("Parsed Info.plist is not a dictionary")
    return data


def build_source_payload(
    *,
    repo: str,
    tag: str,
    ipa_filename: str,
    bundle_id: str,
    version: str,
    build_version: str,
    min_os_version: str,
    size_bytes: int,
    sha256: str,
    published_at: str,
    release_notes: str,
    cn_mirror_prefix: str | None = None,
    app_name: str = "AHPU Next",
    developer_name: str = "GoesBlank",
) -> dict[str, Any]:
    is_cn = bool(cn_mirror_prefix)
    direct_url = f"https://github.com/{repo}/releases/download/{tag}/{ipa_filename}"
    if cn_mirror_prefix:
        prefix = cn_mirror_prefix if cn_mirror_prefix.endswith("/") else f"{cn_mirror_prefix}/"
        download_url = f"{prefix}{direct_url}"
    else:
        download_url = direct_url

    icon_host = "fastly.jsdelivr.net" if is_cn else "cdn.jsdelivr.net"
    icon_url = f"https://{icon_host}/gh/{repo}@main/assets/icons/app_icon.png"
    notes_clean = release_notes.strip() or f"{app_name} {tag} iOS 未签名侧载版"

    return {
        "name": f"{app_name}（国内加速源）" if is_cn else app_name,
        "identifier": f"{bundle_id}.source.cn" if is_cn else f"{bundle_id}.source",
        "subtitle": "安徽工程大学第三方开源原生校园客户端",
        "description": (
            f"{app_name} SideStore / AltStore 国内加速订阅源（适配 WireGuard Loopback 下免代理直拉）。"
            if is_cn
            else f"{app_name} SideStore / AltStore 订阅源（GitHub Releases 直连）。"
        ),
        "iconURL": icon_url,
        "website": f"https://github.com/{repo}",
        "tintColor": "#0082EF",
        "apps": [
            {
                "name": app_name,
                "bundleIdentifier": bundle_id,
                "developerName": developer_name,
                "subtitle": "课表 · 成绩 · 二课 · 电费 · 全站皮肤",
                "localizedDescription": (
                    "安徽工程大学第三方开源校园客户端（GNU GPL v3.0），零中转服务器、凭据仅存本机 iOS 钥匙串，"
                    "支持校内外 WebVPN 自动切换、课前/考前/次日系统通知提醒与 .ahputheme 全站皮肤引擎。"
                ),
                "iconURL": icon_url,
                "tintColor": "#0082EF",
                "category": "education",
                "versions": [
                    {
                        "version": version,
                        "buildVersion": build_version,
                        "date": published_at,
                        "downloadURL": download_url,
                        "size": size_bytes,
                        "sha256": sha256,
                        "minOSVersion": min_os_version,
                        "localizedDescription": notes_clean,
                    }
                ],
            }
        ],
        "news": [],
    }


def verify_source_against_ipa(source_path: pathlib.Path, ipa_path: pathlib.Path) -> None:
    payload = json.loads(source_path.read_text(encoding="utf-8"))
    info = read_ipa_info_plist(ipa_path)

    expected_bundle = str(info.get("CFBundleIdentifier", "")).strip()
    expected_ver = str(info.get("CFBundleShortVersionString", "")).strip()
    expected_build = str(info.get("CFBundleVersion", "")).strip()
    expected_min_os = str(info.get("MinimumOSVersion") or "15.0").strip()
    expected_size = ipa_path.stat().st_size
    expected_sha = sha256_file(ipa_path)

    top_id = str(payload.get("identifier", "")).strip()
    if not top_id:
        raise ValueError(f"{source_path.name}: missing top-level 'identifier'")

    apps = payload.get("apps")
    if not isinstance(apps, list) or not apps:
        raise ValueError(f"{source_path.name}: missing non-empty 'apps' list")

    app = apps[0]
    if app.get("bundleIdentifier") != expected_bundle:
        raise ValueError(
            f"{source_path.name}: bundleIdentifier mismatch "
            f"({app.get('bundleIdentifier')} != {expected_bundle})"
        )

    versions = app.get("versions")
    if not isinstance(versions, list) or not versions:
        raise ValueError(f"{source_path.name}: missing non-empty 'versions' list")

    v0 = versions[0]
    required_keys = (
        "version",
        "buildVersion",
        "date",
        "downloadURL",
        "size",
        "sha256",
        "minOSVersion",
        "localizedDescription",
    )
    for key in required_keys:
        if key not in v0 or v0[key] in (None, ""):
            raise ValueError(f"{source_path.name}: missing required version field '{key}'")

    if str(v0["version"]) != expected_ver:
        raise ValueError(
            f"{source_path.name}: version mismatch ({v0['version']} != Info.plist {expected_ver})"
        )
    if str(v0["buildVersion"]) != expected_build:
        raise ValueError(
            f"{source_path.name}: buildVersion mismatch "
            f"({v0['buildVersion']} != Info.plist {expected_build})"
        )
    if str(v0["minOSVersion"]) != expected_min_os:
        raise ValueError(
            f"{source_path.name}: minOSVersion mismatch "
            f"({v0['minOSVersion']} != Info.plist {expected_min_os})"
        )
    if int(v0["size"]) != expected_size:
        raise ValueError(
            f"{source_path.name}: size mismatch ({v0['size']} != actual {expected_size})"
        )
    if str(v0["sha256"]).lower() != expected_sha:
        raise ValueError(
            f"{source_path.name}: sha256 mismatch ({v0['sha256']} != actual {expected_sha})"
        )
    if not str(v0["downloadURL"]).startswith("https://"):
        raise ValueError(f"{source_path.name}: downloadURL must use https://")


def run_self_test() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = pathlib.Path(tmp)
        ipa_path = tmp_dir / "ahpu-next-ios-unsigned.ipa"
        sample_plist = plistlib.dumps(
            {
                "CFBundleIdentifier": "com.goesblank.ahpu-next",
                "CFBundleShortVersionString": "0.2.1",
                "CFBundleVersion": "10201",
                "MinimumOSVersion": "15.0",
            },
            fmt=plistlib.FMT_BINARY,
        )
        with zipfile.ZipFile(ipa_path, "w") as zf:
            zf.writestr("Payload/Runner.app/Info.plist", sample_plist)

        direct_out = tmp_dir / "altstore-source.json"
        cn_out = tmp_dir / "altstore-source-cn.json"
        info = read_ipa_info_plist(ipa_path)
        size = ipa_path.stat().st_size
        digest = sha256_file(ipa_path)

        for out_path, mirror in ((direct_out, None), (cn_out, "https://gh-proxy.com/")):
            doc = build_source_payload(
                repo="goesblank/AHPU_NEXT",
                tag="v0.2.1",
                ipa_filename=ipa_path.name,
                bundle_id=str(info["CFBundleIdentifier"]),
                version=str(info["CFBundleShortVersionString"]),
                build_version=str(info["CFBundleVersion"]),
                min_os_version=str(info["MinimumOSVersion"]),
                size_bytes=size,
                sha256=digest,
                published_at="2026-12-27T00:00:00Z",
                release_notes="自检测试更新说明",
                cn_mirror_prefix=mirror,
            )
            out_path.write_text(json.dumps(doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
            verify_source_against_ipa(out_path, ipa_path)

        # 验证版本不一致时必须报错拦截
        broken = json.loads(direct_out.read_text(encoding="utf-8"))
        broken["apps"][0]["versions"][0]["buildVersion"] = "99999"
        broken_out = tmp_dir / "broken.json"
        broken_out.write_text(json.dumps(broken), encoding="utf-8")
        try:
            verify_source_against_ipa(broken_out, ipa_path)
        except ValueError:
            pass
        else:
            print("FAIL: expected buildVersion mismatch to fail verification", file=sys.stderr)
            return 1

    print("OK: AltStore/SideStore dual-source self-test passed.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate & verify AltStore/SideStore dual source JSONs")
    parser.add_argument("--tag", help="Release tag, e.g. v0.3.0")
    parser.add_argument("--repo", default="goesblank/AHPU_NEXT", help="GitHub repo slug")
    parser.add_argument("--ipa", type=pathlib.Path, help="Path to built unsigned .ipa")
    parser.add_argument("--ipa-filename", default="ahpu-next-ios-unsigned.ipa")
    parser.add_argument("--app-name", default="AHPU Next", help="App display name for AltStore source")
    parser.add_argument("--developer", default="GoesBlank", help="Developer/team name for AltStore source")
    parser.add_argument("--notes-file", type=pathlib.Path, help="Optional release notes markdown file")
    parser.add_argument("--published-at", help="ISO-8601 UTC timestamp")
    parser.add_argument("--out-direct", type=pathlib.Path, default=pathlib.Path("altstore-source.json"))
    parser.add_argument("--out-cn", type=pathlib.Path, default=pathlib.Path("altstore-source-cn.json"))
    parser.add_argument("--cn-mirror", default="https://gh-proxy.com/")
    parser.add_argument("--allow-tag-mismatch", action="store_true", help="Allow CI snapshot tags to differ from plist version")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    if not args.tag or not args.ipa:
        parser.error("Please provide --tag and --ipa (or --self-test)")

    ipa_path = args.ipa.resolve()
    info = read_ipa_info_plist(ipa_path)
    bundle_id = str(info.get("CFBundleIdentifier", "")).strip()
    version = str(info.get("CFBundleShortVersionString", "")).strip()
    build_version = str(info.get("CFBundleVersion", "")).strip()
    min_os = str(info.get("MinimumOSVersion") or "15.0").strip()

    tag_ver = args.tag.lstrip("vV")
    tag_core = tag_ver.split("-", 1)[0]
    if not args.allow_tag_mismatch and version != tag_ver and version != tag_core:
        print(
            f"ERROR: Info.plist CFBundleShortVersionString ({version}) != tag ({tag_ver}). "
            "Sync pubspec.yaml before tagging!",
            file=sys.stderr,
        )
        return 1

    notes = ""
    if args.notes_file and args.notes_file.is_file():
        notes = args.notes_file.read_text(encoding="utf-8").strip()

    published_at = args.published_at or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    size_bytes = ipa_path.stat().st_size
    digest = sha256_file(ipa_path)

    direct_doc = build_source_payload(
        repo=args.repo,
        tag=args.tag,
        ipa_filename=args.ipa_filename,
        bundle_id=bundle_id,
        version=version,
        build_version=build_version,
        min_os_version=min_os,
        size_bytes=size_bytes,
        sha256=digest,
        published_at=published_at,
        release_notes=notes,
        cn_mirror_prefix=None,
        app_name=args.app_name,
        developer_name=args.developer,
    )
    cn_doc = build_source_payload(
        repo=args.repo,
        tag=args.tag,
        ipa_filename=args.ipa_filename,
        bundle_id=bundle_id,
        version=version,
        build_version=build_version,
        min_os_version=min_os,
        size_bytes=size_bytes,
        sha256=digest,
        published_at=published_at,
        release_notes=notes,
        cn_mirror_prefix=args.cn_mirror,
        app_name=args.app_name,
        developer_name=args.developer,
    )

    args.out_direct.parent.mkdir(parents=True, exist_ok=True)
    args.out_cn.parent.mkdir(parents=True, exist_ok=True)
    args.out_direct.write_text(json.dumps(direct_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    args.out_cn.write_text(json.dumps(cn_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    verify_source_against_ipa(args.out_direct, ipa_path)
    verify_source_against_ipa(args.out_cn, ipa_path)

    print(
        f"OK: Generated & verified {args.out_direct.name} & {args.out_cn.name} "
        f"(bundle={bundle_id}, version={version}, buildVersion={build_version}, minOS={min_os}, size={size_bytes})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
