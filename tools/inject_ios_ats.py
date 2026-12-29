#!/usr/bin/env python3
"""构建期向 ios/Runner/Info.plist 注入校内明文 HTTP 主机的 ATS 例外配置。

遵循项目净室红线：不向源码仓库写入任何明文校内域名或网段 IP，
而是直接解析 lib/core/config/campus_config.dart 中的 `_cleartextHostsHex`，
在 CI 构建阶段动态更新 Info.plist 的 NSAppTransportSecurity 字段。
"""

from __future__ import annotations

import argparse
import ipaddress
import pathlib
import plistlib
import re
import sys
import tempfile
from urllib.parse import urlparse

ROOT = pathlib.Path(__file__).resolve().parent.parent
CAMPUS_CONFIG_PATH = ROOT / "lib" / "core" / "config" / "campus_config.dart"


def decode_cleartext_hosts(config_path: pathlib.Path = CAMPUS_CONFIG_PATH) -> list[str]:
    text = config_path.read_text(encoding="utf-8")
    match = re.search(r"_cleartextHostsHex\s*=\s*'([^']*)'", text, re.DOTALL)
    if not match:
        raise RuntimeError(f"Missing _cleartextHostsHex in {config_path}")
    hex_str = match.group(1).strip()
    if len(hex_str) % 2 != 0:
        raise RuntimeError("Invalid hex length for _cleartextHostsHex")
    raw = bytes.fromhex(hex_str).decode("utf-8")
    hosts: list[str] = []
    seen: set[str] = set()
    for part in raw.split(","):
        item = part.strip()
        if not item:
            continue
        if "://" in item:
            parsed = urlparse(item)
            host = (parsed.hostname or "").strip().lower()
        else:
            host = item.split(":")[0].strip().lower()
        if host and host not in seen:
            seen.add(host)
            hosts.append(host)
    return hosts


def is_ip_address(host: str) -> bool:
    try:
        ipaddress.ip_address(host)
        return True
    except ValueError:
        return False


def inject_ats(plist_path: pathlib.Path, hosts: list[str]) -> tuple[int, int]:
    with plist_path.open("rb") as f:
        data = plistlib.load(f)

    ats = data.get("NSAppTransportSecurity")
    if not isinstance(ats, dict):
        ats = {}

    # 允许校园网私网 IP（如 172.16.x.x 体测系统）明文 HTTP 访问
    ats["NSAllowsLocalNetworking"] = True
    # 放宽 WKWebView 网页内容（校内公告/外链/学习通子资源）的 HTTP 加载，原生 URLSession 仍受 ATS 严格约束
    ats["NSAllowsArbitraryLoadsInWebContent"] = True

    exception_domains = ats.get("NSExceptionDomains")
    if not isinstance(exception_domains, dict):
        exception_domains = {}

    domain_count = 0
    ip_count = 0
    for host in hosts:
        if is_ip_address(host):
            addr = ipaddress.ip_address(host)
            if not (addr.is_private or addr.is_link_local or addr.is_loopback):
                raise RuntimeError(
                    f"Non-private raw IP {host} cannot be exempted by NSAllowsLocalNetworking under Apple ATS"
                )
            # Apple ATS 规范：私网 IPv4/IPv6 由 NSAllowsLocalNetworking 放行，不写入 NSExceptionDomains
            ip_count += 1
            continue
        exception_domains[host] = {
            "NSExceptionAllowsInsecureHTTPLoads": True,
            "NSIncludesSubdomains": True,
        }
        domain_count += 1

    ats["NSExceptionDomains"] = exception_domains
    data["NSAppTransportSecurity"] = ats

    with plist_path.open("wb") as f:
        plistlib.dump(data, f, fmt=plistlib.FMT_XML, sort_keys=True)

    return domain_count, ip_count


def run_self_test() -> int:
    hosts = decode_cleartext_hosts()
    if not hosts:
        print("FAIL: decoded cleartext host list is empty", file=sys.stderr)
        return 1

    with tempfile.TemporaryDirectory() as tmp:
        sample_plist = pathlib.Path(tmp) / "Info.plist"
        with sample_plist.open("wb") as f:
            plistlib.dump({"CFBundleIdentifier": "com.goesblank.ahpu-next"}, f)

        domain_count, ip_count = inject_ats(sample_plist, hosts)
        with sample_plist.open("rb") as f:
            result = plistlib.load(f)

        ats = result.get("NSAppTransportSecurity", {})
        domains = ats.get("NSExceptionDomains", {})
        assert ats.get("NSAllowsLocalNetworking") is True
        assert ats.get("NSAllowsArbitraryLoadsInWebContent") is True
        assert len(domains) == domain_count and domain_count >= 5
        assert ip_count >= 1
        for cfg in domains.values():
            assert cfg.get("NSExceptionAllowsInsecureHTTPLoads") is True
            assert cfg.get("NSIncludesSubdomains") is True

    print(
        f"OK: ATS self-test passed (domains={domain_count}, local_ips={ip_count}, "
        "NSAllowsLocalNetworking=True)"
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Inject iOS ATS exceptions from campus_config.dart")
    parser.add_argument("--plist", type=pathlib.Path, help="Path to ios/Runner/Info.plist")
    parser.add_argument("--self-test", action="store_true", help="Run self-test without touching repo files")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    if not args.plist:
        parser.error("Please provide --plist <path> or --self-test")

    plist_path = args.plist.resolve()
    if not plist_path.is_file():
        print(f"ERROR: plist not found: {plist_path}", file=sys.stderr)
        return 1

    hosts = decode_cleartext_hosts()
    domain_count, ip_count = inject_ats(plist_path, hosts)
    print(
        f"Injected iOS ATS into {plist_path.name}: "
        f"{domain_count} exception domains + {ip_count} local IP(s) via NSAllowsLocalNetworking."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
