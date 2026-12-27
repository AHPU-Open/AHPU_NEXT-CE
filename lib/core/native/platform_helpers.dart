import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'native_bridge.dart';

/// 标准 Android 移动端 Chrome UA（不含 `; wv)`，防止外部站点误判为桌面或拉起 App Scheme）。
const String kCampusAndroidMobileUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

/// 标准 iOS 移动端 Safari UA。
const String kCampusIosMobileUserAgent =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 '
    'Mobile/15E148 Safari/604.1';

/// 标准桌面浏览器 UA（供统一身份认证切换 PC 扫码视图等场景使用）。
const String kCampusDesktopBrowserUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

/// 按目标平台返回最匹配的移动端 WebView User-Agent。
String resolveCampusMobileUserAgent({TargetPlatform? platform}) {
  final TargetPlatform effective = platform ?? defaultTargetPlatform;
  if (effective == TargetPlatform.iOS) {
    return kCampusIosMobileUserAgent;
  }
  return kCampusAndroidMobileUserAgent;
}

/// 为 iPad `SharePlus` (`UIPopoverPresentationController`) 解析安全的分享弹窗锚点矩形。
///
/// 在 iPad 上若未传 `sharePositionOrigin` 或矩形宽高为 0，`share_plus` 会抛出
/// `PlatformException`。本函数优先取当前 `BuildContext` 渲染框，异常或不可用时
/// 回退至视口中心 1×1 区域，确保 iPhone / iPad / Android 全平台稳定不崩溃。
Rect resolveSharePositionOrigin(BuildContext context) {
  try {
    final RenderObject? ro = context.findRenderObject();
    if (ro is RenderBox && ro.hasSize && ro.size.width > 0 && ro.size.height > 0) {
      final Offset topLeft = ro.localToGlobal(Offset.zero);
      if (topLeft.dx.isFinite && topLeft.dy.isFinite) {
        return topLeft & ro.size;
      }
    }
  } catch (_) {}

  final Size? mediaSize = MediaQuery.maybeSizeOf(context);
  if (mediaSize != null && mediaSize.width > 0 && mediaSize.height > 0) {
    return Rect.fromCenter(
      center: Offset(mediaSize.width / 2, mediaSize.height / 2),
      width: 1,
      height: 1,
    );
  }
  return const Rect.fromLTWH(0, 0, 1, 1);
}

/// 在 iOS `WKWebView` 跨进程同步 `HttpOnly` Cookie 存在 150–400ms 延迟时，
/// 按退避间隔多次读取直到满足条件或轮询结束（Android 单次直出不额外等待）。
Future<String> readWebViewCookiesWithRetry(
  String url, {
  required bool Function(String cookie) isSatisfied,
  Future<String> Function(String url)? reader,
  TargetPlatform? platform,
  List<Duration> retryDelays = const <Duration>[
    Duration(milliseconds: 200),
    Duration(milliseconds: 350),
    Duration(milliseconds: 500),
    Duration(milliseconds: 800),
  ],
}) async {
  final Future<String> Function(String) read =
      reader ?? NativeBridge.instance.getWebViewCookies;
  String latest = await read(url);
  if (isSatisfied(latest)) return latest;

  final TargetPlatform effective = platform ?? defaultTargetPlatform;
  if (effective != TargetPlatform.iOS) {
    return latest;
  }

  for (final Duration delay in retryDelays) {
    await Future<void>.delayed(delay);
    final String next = await read(url);
    if (next.isNotEmpty) {
      latest = next;
    }
    if (isSatisfied(latest)) {
      return latest;
    }
  }
  return latest;
}
