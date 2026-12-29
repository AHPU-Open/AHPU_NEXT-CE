import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/auth/ahpu_auth_engine.dart';
import '../../core/auth/auth_exceptions.dart';
import '../../core/auth/campus_services.dart';
import '../../core/config/campus_config.dart';
import '../../core/design/prism.dart';
import '../../core/native/native_bridge.dart';
import '../../core/native/platform_helpers.dart';
import '../../core/net/campus_net.dart';

/// 统一身份认证双模式绑定页：
/// 1. 账密认证（AES-128-CBC 加密直连金智 CAS + 通行密钥导入/导出）；
/// 2. 网页认证 / 网页补签（官方统一身份认证 WebView，支持图形/滑块验证码与扫码登录，
///    登录完成后自动提取 HttpOnly `CASTGC` 与 Enlink WebVPN 票据同步全站）。
class PortalBindPage extends StatefulWidget {
  const PortalBindPage({
    super.key,
    required this.authEngine,
    this.initialWebTab = false,
  });

  final AhpuAuthEngine authEngine;
  final bool initialWebTab;

  static final String officialWebAuthUrl = AhpuAuthEngine.buildCasLoginUrl(
    'https://${CampusHosts.authserver}',
    CampusServiceUrl.webvpn,
  );

  @override
  State<PortalBindPage> createState() => _PortalBindPageState();
}

class _PortalBindPageState extends State<PortalBindPage> {
  static const String _sameWindowCompatJs = '''
(function() {
  if (window.__ahpuPortalCompatInstalled) return;
  window.__ahpuPortalCompatInstalled = true;
  window.open = function(url) {
    if (url && typeof url === 'string' && !url.startsWith('javascript:')) {
      window.location.href = url;
    }
    return window;
  };
})();
''';

  final TextEditingController _sidCtrl = TextEditingController();
  final TextEditingController _pwdCtrl = TextEditingController();

  late final PageController _pageCtrl;
  late int _modeIndex; // 0 账密认证, 1 网页认证
  late bool _useDesktopUa;
  bool _obscure = true;
  bool _submitting = false;
  bool _syncingWeb = false;
  bool _webCompleted = false;
  bool _disposed = false;
  double _webProgress = 0;
  String? _error;
  String _webHint =
      '支持图形/滑块验证码与官方扫码登录；登录完成后将自动同步全站统一认证与校外 WebVPN 会话。';
  WebViewController? _webCtrl;

  @override
  void initState() {
    super.initState();
    _modeIndex = widget.initialWebTab ? 1 : 0;
    // iOS 小屏默认使用移动端 Safari UA 便于操作滑块/输入框，顶栏支持一键切桌面版扫码
    _useDesktopUa = defaultTargetPlatform != TargetPlatform.iOS;
    _pageCtrl = PageController(initialPage: _modeIndex);
    final PortalCredential? cred = widget.authEngine.credential.value;
    if (cred != null && RegExp(r'^\d{6,20}$').hasMatch(cred.studentId)) {
      _sidCtrl.text = cred.studentId;
    }
    if (_modeIndex == 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureWebController();
      });
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pageCtrl.dispose();
    _sidCtrl.dispose();
    _pwdCtrl.dispose();
    super.dispose();
  }

  void _selectMode(int v) {
    setState(() {
      _modeIndex = v;
      _error = null;
    });
    if (v == 1) _ensureWebController();
    if (_pageCtrl.hasClients && _pageCtrl.page?.round() != v) {
      _pageCtrl.animateToPage(
        v,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    }
  }

  String get _effectiveWebUa => _useDesktopUa
      ? kCampusDesktopBrowserUserAgent
      : resolveCampusMobileUserAgent();

  WebViewController _ensureWebController() {
    final WebViewController? existing = _webCtrl;
    if (existing != null) return existing;
    late final WebViewController ctrl;
    ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(_effectiveWebUa)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (int p) {
            if (mounted) setState(() => _webProgress = p / 100.0);
          },
          onNavigationRequest: (NavigationRequest req) {
            final Uri? uri = Uri.tryParse(req.url);
            if (uri != null &&
                uri.scheme == 'http' &&
                uri.host.toLowerCase() ==
                    CampusHosts.authserver.toLowerCase()) {
              unawaited(ctrl.loadRequest(uri.replace(scheme: 'https')));
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
          onUrlChange: (UrlChange change) {
            if (!mounted || _disposed) return;
            _maybeAutoSyncWeb(change.url);
          },
          onPageFinished: (String url) {
            if (!mounted || _disposed) return;
            unawaited(ctrl.runJavaScript(_sameWindowCompatJs).catchError((_) {}));
            _maybeAutoSyncWeb(url);
          },
          onWebResourceError: (WebResourceError err) {
            // 忽略 iOS WKWebView 正常重定向取消 (-999) 与策略切换中断 (102)
            if (err.errorCode == -999 || err.errorCode == 102) return;
          },
        ),
      )
      ..loadRequest(Uri.parse(PortalBindPage.officialWebAuthUrl));
    setState(() => _webCtrl = ctrl);
    return ctrl;
  }

  Future<void> _toggleWebUserAgent() async {
    setState(() {
      _useDesktopUa = !_useDesktopUa;
      _error = null;
      _webHint = _useDesktopUa
          ? '已切换为桌面版视图（支持官方电脑端扫码登录）'
          : '已切换为移动版视图（更适合手机屏幕输入与滑块验证）';
    });
    final WebViewController ctrl = _ensureWebController();
    await ctrl.setUserAgent(_effectiveWebUa);
    await ctrl.loadRequest(Uri.parse(PortalBindPage.officialWebAuthUrl));
  }

  bool _isLoginLandedUrl(String url) {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return false;
    final String host = uri.host.toLowerCase();
    final String path = uri.path.toLowerCase();
    if (path.contains('/authserver/login')) return false;
    if (host == CampusHosts.webvpn.toLowerCase()) {
      if (url.contains('accessToken=') || uri.port == kWebVpnProxyPort) {
        return true;
      }
      if (path.contains('/enclient/start.html')) {
        final String frag = uri.fragment.toLowerCase();
        return frag.isNotEmpty && !frag.contains('/login');
      }
      return !path.contains('/enclient/') && path.isNotEmpty && path != '/';
    }
    if (host == CampusHosts.ehall.toLowerCase() ||
        host == CampusHosts.jwxt.toLowerCase()) {
      return !path.contains('/authserver/');
    }
    return false;
  }

  void _maybeAutoSyncWeb(String? url) {
    if (!mounted ||
        _disposed ||
        url == null ||
        _modeIndex != 1 ||
        _syncingWeb ||
        _webCompleted ||
        !_isLoginLandedUrl(url)) {
      return;
    }
    unawaited(_syncWebSession(manual: false));
  }

  Future<void> _syncWebSession({required bool manual}) async {
    if (!mounted || _disposed || _syncingWeb) return;
    setState(() {
      _syncingWeb = true;
      _error = null;
      _webHint = '正在提取官方登录票据并同步全站会话…';
    });
    try {
      final result = await widget.authEngine.bindWebSessionFromWebView(
        studentIdHint: _sidCtrl.text.trim(),
        passwordHint: _pwdCtrl.text,
      );
      if (!mounted) return;
      _webCompleted = true;
      setState(() {
        _webHint = '已成功同步 ${result.cookieCount} 项统一认证会话 Cookie';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('网页认证成功（已同步 ${result.cookieCount} 项全站会话）'),
        ),
      );
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop(true);
      }
    } on CampusException catch (e) {
      if (!mounted) return;
      setState(() {
        if (manual) _error = e.message;
        _webHint = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        if (manual) _error = '同步网页会话失败，请确认登录完成后重试';
        _webHint = '请先在下方网页完成统一身份认证登录，再点击「同步会话」。';
      });
    } finally {
      if (mounted) setState(() => _syncingWeb = false);
    }
  }

  Future<void> _switchWebAccount() async {
    await NativeBridge.instance.clearWebViewCookies();
    try {
      await WebViewCookieManager().clearCookies();
    } catch (_) {}
    if (!mounted || _disposed) return;
    _webCompleted = false;
    setState(() {
      _error = null;
      _webHint = '已清空网页登录态，请使用需要绑定的账号重新登录';
    });
    final WebViewController ctrl = _ensureWebController();
    await ctrl.loadRequest(Uri.parse(PortalBindPage.officialWebAuthUrl));
  }

  void _switchToWebAuthTab() {
    if (!mounted) return;
    setState(() => _modeIndex = 1);
    _ensureWebController();
    if (_pageCtrl.hasClients) {
      unawaited(
        _pageCtrl.animateToPage(
          1,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  Future<void> _showNativeCaptchaSheet(Uint8List initialBytes) async {
    Uint8List currentBytes = initialBytes;
    bool refreshing = false;
    final String? entered = await showPrismSheet<String>(
      context: context,
      title: '请输入图形验证码',
      builder: (BuildContext ctx) {
        final PrismPalette p = PrismPalette.of(ctx);
        return PrismDisposableScope<TextEditingController>(
          create: TextEditingController.new,
          onDispose: (TextEditingController c) => c.dispose(),
          builder: (BuildContext ctx, TextEditingController codeCtrl) {
            return StatefulBuilder(
              builder: (BuildContext ctx, StateSetter setSheetState) {
                Future<void> reloadCaptcha() async {
                  if (refreshing) return;
                  setSheetState(() => refreshing = true);
                  final Uint8List? next = await widget.authEngine
                      .fetchCasCaptchaImage();
                  if (!ctx.mounted) return;
                  setSheetState(() {
                    refreshing = false;
                    if (next != null) currentBytes = next;
                  });
                }

                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(
                        '学校统一认证中心触发了普通图形验证码，填写后可直接高速直连，无需跳转网页。',
                        style: PrismTypography.footnote.copyWith(
                          color: p.textSecondary,
                        ),
                      ),
                      const SizedBox(height: PrismSpacing.md),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: TextField(
                              controller: codeCtrl,
                              autofocus: true,
                              textInputAction: TextInputAction.done,
                              decoration: const InputDecoration(
                                hintText: '请输入右侧验证码',
                                border: OutlineInputBorder(),
                              ),
                              onSubmitted: (String v) {
                                if (v.trim().isNotEmpty) {
                                  Navigator.of(ctx).pop(v.trim());
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: reloadCaptcha,
                            child: Container(
                              width: 112,
                              height: 48,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: p.surfaceCard,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: p.divider),
                              ),
                              child: refreshing
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : ClipRRect(
                                      borderRadius: BorderRadius.circular(9),
                                      child: Image.memory(
                                        currentBytes,
                                        width: 110,
                                        height: 46,
                                        fit: BoxFit.contain,
                                      ),
                                    ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          '看不清？轻点验证码图片即可刷新',
                          style: PrismTypography.caption1.copyWith(
                            color: p.textTertiary,
                          ),
                        ),
                      ),
                      const SizedBox(height: PrismSpacing.md),
                      FilledButton(
                        onPressed: () {
                          final String code = codeCtrl.text.trim();
                          if (code.isEmpty) return;
                          Navigator.of(ctx).pop(code);
                        },
                        child: const Text('提交验证码并登录'),
                      ),
                      const SizedBox(height: 4),
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop('__WEB__'),
                        child: const Text('遇到滑块/短信验证？改用网页认证'),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );

    if (!mounted) return;
    if (entered == '__WEB__') {
      _switchToWebAuthTab();
      return;
    }
    if (entered != null && entered.isNotEmpty) {
      await _submit(verifyOnline: true, captchaCode: entered);
    }
  }

  Future<void> _submit({
    required bool verifyOnline,
    String? captchaCode,
  }) async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    Uint8List? captchaImageToPrompt;
    bool fallbackToWeb = false;
    try {
      await widget.authEngine.bindCredentials(
        studentId: _sidCtrl.text,
        password: _pwdCtrl.text,
        verifyOnline: verifyOnline,
        captchaCode: captchaCode,
      );
      if (!mounted) return;
      _pwdCtrl.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            verifyOnline ? '统一身份认证绑定成功' : '已离线保存凭据，首次同步数据时自动验证',
          ),
        ),
      );
    } on CampusException catch (e) {
      if (!mounted) return;
      if (e.code == 'captcha_required') {
        final Uint8List? bytes = await widget.authEngine.fetchCasCaptchaImage();
        if (!mounted) return;
        if (bytes != null) {
          captchaImageToPrompt = bytes;
          setState(() => _error = '请输入图形验证码继续直连登录');
        } else {
          fallbackToWeb = true;
          setState(() => _error = e.message);
        }
      } else {
        setState(() => _error = e.message);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = '登录校验失败，请检查学号密码及网络后重试');
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }

    if (!mounted) return;
    if (captchaImageToPrompt != null) {
      await _showNativeCaptchaSheet(captchaImageToPrompt);
    } else if (fallbackToWeb) {
      _switchToWebAuthTab();
    }
  }

  Future<void> _unbind() async {
    await widget.authEngine.unbind();
    if (!mounted) return;
    _sidCtrl.clear();
    _pwdCtrl.clear();
    _webCompleted = false;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已解除绑定并清理本机 Cookie 与凭据')),
    );
  }

  Future<void> _showExportPasskeySheet() async {
    try {
      final PortalCredential? cred = widget.authEngine.credential.value;
      bool includeSession = cred != null && !cred.hasPassword;
      String token = await widget.authEngine.exportPasskeyAsync(
        includeSession: includeSession,
      );
      if (!mounted) return;
      await showPrismSheet<void>(
        context: context,
        title: '导出 AHPU Next 通行密钥',
        builder: (BuildContext ctx) {
          final PrismPalette p = PrismPalette.of(ctx);
          bool loadingToken = false;
          return StatefulBuilder(
            builder: (BuildContext ctx, StateSetter setSheetState) {
              final Color qrBg = p.isDark ? p.textPrimary : p.surfaceCard;
              final Color qrFg = p.isDark ? p.surfacePage : p.textPrimary;
              return Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: qrBg,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: p.divider),
                      ),
                      child: loadingToken
                          ? const SizedBox(
                              width: 196,
                              height: 196,
                              child: Center(
                                child: CircularProgressIndicator(),
                              ),
                            )
                          : QrImageView(
                              data: token,
                              size: 196,
                              backgroundColor: qrBg,
                              eyeStyle: QrEyeStyle(
                                eyeShape: QrEyeShape.square,
                                color: qrFg,
                              ),
                              dataModuleStyle: QrDataModuleStyle(
                                dataModuleShape: QrDataModuleShape.square,
                                color: qrFg,
                              ),
                            ),
                    ),
                    const SizedBox(height: PrismSpacing.sm),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '附带当前登录会话票根（免风控）',
                        style: PrismTypography.subheadline.copyWith(
                          color: p.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        '开启后生成 ahpukey2，跨设备迁移至 iPhone / 新手机时优先复用已过风控的会话，仅限本人设备。',
                        style: PrismTypography.caption1.copyWith(
                          color: p.textSecondary,
                        ),
                      ),
                      value: includeSession,
                      onChanged: (cred != null && !cred.hasPassword)
                          ? null
                          : (bool v) async {
                              setSheetState(() {
                                includeSession = v;
                                loadingToken = true;
                              });
                              try {
                                final String updated = await widget.authEngine
                                    .exportPasskeyAsync(includeSession: v);
                                if (!ctx.mounted) return;
                                setSheetState(() {
                                  token = updated;
                                  loadingToken = false;
                                });
                              } catch (_) {
                                if (!ctx.mounted) return;
                                setSheetState(() => loadingToken = false);
                              }
                            },
                    ),
                    const SizedBox(height: PrismSpacing.xs),
                    Text(
                      '通行密钥采用 AES-128 加密，切勿分享给他人。',
                      textAlign: TextAlign.center,
                      style: PrismTypography.footnote.copyWith(
                        color: p.textSecondary,
                      ),
                    ),
                    const SizedBox(height: PrismSpacing.md),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: loadingToken
                            ? null
                            : () async {
                                await Clipboard.setData(
                                  ClipboardData(text: token),
                                );
                                if (ctx.mounted) Navigator.of(ctx).pop();
                                if (!mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      token.startsWith('ahpukey2:')
                                          ? '已复制含会话票根的通行密钥（ahpukey2）'
                                          : '已复制通行密钥到剪贴板',
                                    ),
                                  ),
                                );
                              },
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        label: const Text('复制加密密钥'),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    } on CampusException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  void _showImportPasskeySheet() {
    showPrismSheet<void>(
      context: context,
      title: '导入 AHPU Next 通行密钥',
      builder: (BuildContext ctx) {
        return PrismDisposableScope<TextEditingController>(
          create: TextEditingController.new,
          onDispose: (TextEditingController c) => c.dispose(),
          builder: (BuildContext ctx, TextEditingController ctrl) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  TextField(
                    controller: ctrl,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      hintText: '粘贴以 ahpukey1: 或 ahpukey2: 开头的加密密钥',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: PrismSpacing.md),
                  FilledButton(
                    onPressed: () async {
                      final String raw = ctrl.text;
                      Navigator.of(ctx).pop();
                      setState(() {
                        _submitting = true;
                        _error = null;
                      });
                      try {
                        await widget.authEngine.importPasskey(raw);
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('通行密钥导入并验证成功')),
                        );
                      } on CampusException catch (e) {
                        if (!mounted) return;
                        setState(() => _error = e.message);
                      } catch (e) {
                        if (!mounted) return;
                        setState(() => _error = '通行密钥格式无效或导入失败，请核对后重试');
                      } finally {
                        if (mounted) setState(() => _submitting = false);
                      }
                    },
                    child: const Text('导入并验证'),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final PrismPalette p = PrismPalette.of(context);
    return PrismPageScaffold(
      skinPage: PrismSkinPage.profile,
      appBar: AppBar(
        title: const Text('统一身份认证'),
        actions: <Widget>[
          if (_modeIndex == 1) ...<Widget>[
            TextButton(
              onPressed: _syncingWeb ? null : _toggleWebUserAgent,
              child: Text(_useDesktopUa ? '移动版' : '桌面版'),
            ),
            TextButton(
              onPressed: _syncingWeb ? null : _switchWebAccount,
              child: const Text('换账号'),
            ),
            IconButton(
              tooltip: '刷新网页',
              onPressed: () => _webCtrl?.reload(),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ],
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: PrismMorphingSegmentedControl<int>(
              selected: _modeIndex,
              unselectedColor: p.surfaceCard,
              onChanged: _selectMode,
              items: const <PrismSegmentItem<int>>[
                PrismSegmentItem<int>(value: 0, label: '账密认证'),
                PrismSegmentItem<int>(value: 1, label: '网页认证 / 补签'),
              ],
            ),
          ),
          Expanded(
            child: PageView(
              controller: _pageCtrl,
              onPageChanged: (int idx) {
                if (_modeIndex != idx) {
                  setState(() {
                    _modeIndex = idx;
                    _error = null;
                  });
                }
                if (idx == 1) _ensureWebController();
              },
              children: <Widget>[
                _buildPasswordTab(p),
                _modeIndex == 1 || _webCtrl != null
                    ? _buildWebAuthTab(p)
                    : const Center(child: CircularProgressIndicator()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPasswordTab(PrismPalette p) {
    return ValueListenableBuilder<PortalCredential?>(
      valueListenable: widget.authEngine.credential,
      builder: (BuildContext context, PortalCredential? cred, _) {
        return ListView(
          padding: const EdgeInsets.fromLTRB(
            PrismSpacing.pageHorizontal,
            PrismSpacing.xs,
            PrismSpacing.pageHorizontal,
            PrismSpacing.xxl,
          ),
          children: <Widget>[
            if (cred != null) ...<Widget>[
              PrismCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        PrismIconTile(
                          icon: Icons.verified_user_rounded,
                          tint: p.success,
                          size: 44,
                          iconSize: 22,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                cred.isWebSession ? '已通过网页认证绑定' : '已绑定统一门户',
                                style: PrismTypography.headline.copyWith(
                                  color: p.textPrimary,
                                ),
                              ),
                              Text(
                                '账号 ${cred.maskedStudentId}',
                                style: PrismTypography.footnote.copyWith(
                                  color: p.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: PrismSpacing.md),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _showExportPasskeySheet,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(44),
                            ),
                            icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                            label: const Text(
                              '导出密钥',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _unbind,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(44),
                              foregroundColor: p.danger,
                              side: BorderSide(
                                color: p.danger.withValues(alpha: 0.4),
                              ),
                            ),
                            child: const Text(
                              '解除绑定',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: PrismSpacing.cardGap),
            ],
            PrismCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    cred == null ? '绑定学号与密码' : '更新密码或切换账号',
                    style: PrismTypography.headline.copyWith(
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    defaultTargetPlatform == TargetPlatform.iOS
                        ? '凭据仅通过 iOS 钥匙串（Keychain）加密保存在本机，直连学校金智统一认证中心，自动打通教务、二课、微校园与 WebVPN 全站。'
                        : '凭据仅通过 Android Keystore 加密保存在本机，直连学校金智统一认证中心，自动打通教务、二课、微校园与 WebVPN 全站。',
                    style: PrismTypography.footnote.copyWith(
                      color: p.textSecondary,
                    ),
                  ),
                  const SizedBox(height: PrismSpacing.md),
                  Text(
                    '学号 / 工号',
                    style: PrismTypography.caption1.copyWith(
                      color: p.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _sidCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      hintText: '请输入学号或工号',
                    ),
                  ),
                  const SizedBox(height: PrismSpacing.sm),
                  Text(
                    '统一身份认证密码',
                    style: PrismTypography.caption1.copyWith(
                      color: p.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _pwdCtrl,
                    obscureText: _obscure,
                    decoration: InputDecoration(
                      hintText: '请输入门户密码',
                      suffixIcon: IconButton(
                        onPressed: () => setState(() => _obscure = !_obscure),
                        icon: Icon(
                          _obscure
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: PrismSpacing.sm),
                  ValueListenableBuilder<CampusNetMode>(
                    valueListenable: CampusNetDetector.instance.mode,
                    builder: (BuildContext context, CampusNetMode mode, _) {
                      return PrismMorphingSegmentedControl<CampusNetMode>(
                        height: 36,
                        selected: mode,
                        onChanged: (CampusNetMode next) =>
                            unawaited(CampusNetDetector.instance.setMode(next)),
                        items: const <PrismSegmentItem<CampusNetMode>>[
                          PrismSegmentItem<CampusNetMode>(
                            value: CampusNetMode.auto,
                            label: '自动选路',
                          ),
                          PrismSegmentItem<CampusNetMode>(
                            value: CampusNetMode.directOnly,
                            label: '校内直连',
                          ),
                          PrismSegmentItem<CampusNetMode>(
                            value: CampusNetMode.webVpnOnly,
                            label: 'WebVPN',
                          ),
                        ],
                      );
                    },
                  ),
                  if (_error != null) ...<Widget>[
                    const SizedBox(height: PrismSpacing.sm),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: ShapeDecoration(
                        color: p.dangerContainer,
                        shape: PrismShape.rounded(PrismRadius.sm),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            _error!,
                            style: PrismTypography.footnote.copyWith(
                              color: p.onDangerContainer,
                            ),
                          ),
                          const SizedBox(height: 6),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () {
                              setState(() => _modeIndex = 1);
                              _ensureWebController();
                              if (_pageCtrl.hasClients) {
                                unawaited(
                                  _pageCtrl.animateToPage(
                                    1,
                                    duration: const Duration(milliseconds: 240),
                                    curve: Curves.easeOutCubic,
                                  ),
                                );
                              }
                            },
                            icon: const Icon(Icons.public_rounded, size: 16),
                            label: const Text('改为网页认证 / 补签验证码 →'),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: PrismSpacing.md),
                  FilledButton(
                    onPressed: _submitting
                        ? null
                        : () => _submit(verifyOnline: true),
                    child: _submitting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('验证并保存'),
                  ),
                  const SizedBox(height: PrismSpacing.sm),
                  OutlinedButton.icon(
                    onPressed: _submitting ? null : _showImportPasskeySheet,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                    ),
                    icon: const Icon(Icons.key_rounded, size: 18),
                    label: const Text('导入通行密钥'),
                  ),
                  const SizedBox(height: 4),
                  TextButton(
                    onPressed: _submitting
                        ? null
                        : () => _submit(verifyOnline: false),
                    child: const Text('仅离线保存凭据（稍后同步时自动校验）'),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildWebAuthTab(PrismPalette p) {
    final WebViewController? ctrl = _webCtrl;
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: PrismCard(
            color: _error != null ? p.dangerContainer : p.accentContainer,
            elevated: false,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: <Widget>[
                Icon(
                  _error != null
                      ? Icons.error_outline_rounded
                      : Icons.verified_user_outlined,
                  size: 18,
                  color: _error != null
                      ? p.onDangerContainer
                      : p.onAccentContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _error ?? _webHint,
                    style: PrismTypography.caption1.copyWith(
                      color: _error != null
                          ? p.onDangerContainer
                          : p.onAccentContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_webProgress > 0 && _webProgress < 1.0)
          LinearProgressIndicator(
            value: _webProgress,
            minHeight: 2,
            color: p.accent,
          ),
        Expanded(
          child: ctrl == null
              ? const Center(child: CircularProgressIndicator())
              : WebViewWidget(controller: ctrl),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _syncingWeb
                    ? null
                    : () => _syncWebSession(manual: true),
                icon: _syncingWeb
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync_lock_rounded, size: 18),
                label: Text(_syncingWeb ? '正在同步全站会话…' : '我已完成网页登录 · 同步全站会话'),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
