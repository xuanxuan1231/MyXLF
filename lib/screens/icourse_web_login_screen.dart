import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../config.dart';
import '../models/icourse_models.dart';
import '../models/models.dart';
import '../services/account_store.dart';
import '../services/app_log.dart';
import '../services/icourse_client.dart';
import '../services/icourse_desktop_login.dart';
import '../services/icourse_launch.dart';
import '../services/icourse_telemetry.dart';
import '../services/profile_login.dart';
import '../services/webview_settings.dart';
import '../widgets/account_conflict_dialog.dart';
import '../widgets/beta_notice.dart';

/// 未来学苑 WebView 登录结果。
///
/// [account] 只在从已有档案进入登录页并完成绑定时有值；初始化阶段单独
/// 登录未来学苑时，由上层使用 [token] 与 [profile] 选择档案后再保存。
class IcourseLoginResult {
  const IcourseLoginResult({
    required this.token,
    required this.profile,
    this.privateToken,
    this.account,
  });

  final String token;

  /// 与 [token] 配对的私有 token；刚完成登录时由 launch.php 返回。
  final String? privateToken;
  final IcourseProfile profile;
  final Account? account;
}

/// 登录 icourse。
///
/// 移动端与 macOS 直接打开 Moodle 的 `admin/tool/mobile/launch.php`：
/// - 未登录时会跳到 icourse 登录页，可任选门户登录（账号 / 手机号等）
///   或 Moodle 本地账号；
/// - 登录成功后 Moodle 会重定向到 `myxlf://token=...`，应用在这里拦截并
///   保存 token，后续启动直接复用，不需要再保存门户密码。
///
/// Windows / Linux 没有官方的内嵌 WebView 实现，改为打开独立的系统
/// WebView 窗口（WebView2 / WebKitGTK），拦截逻辑与移动端一致。
class IcourseWebLoginScreen extends StatefulWidget {
  const IcourseWebLoginScreen({
    super.key,
    this.account,
    this.forceLogin = false,
  });

  /// 绑定目标档案；为 null 时只完成登录，由调用方决定绑定或新建档案。
  final Account? account;

  /// 是否强制重新登录。
  ///
  /// 为 true 时会清除 WebView 中已保存的登录 Cookie，并直接打开登录页，
  /// 避免「重新登录」被 Moodle 的旧会话直接放行、看起来没有作用。
  final bool forceLogin;

  @override
  State<IcourseWebLoginScreen> createState() => _IcourseWebLoginScreenState();
}

class _IcourseWebLoginScreenState extends State<IcourseWebLoginScreen> {
  WebViewController? _controller;
  IcourseDesktopLoginSession? _desktopSession;
  double _progress = 0;
  bool _loading = true;
  bool _completing = false;
  bool _handledToken = false;
  bool _handledFallback = false;
  bool _autoLaunchScheduled = false;
  bool _desktopWindowOpen = false;
  bool _desktopStarting = false;
  String? _error;
  late DateTime _startedAt;

  /// 同一次登录流程复用同一个 passport，避免登录回跳与自动重试使用不同值。
  late final String _passport = randomIcoursePassport();

  /// Windows / Linux 没有内嵌 WebView，使用独立的系统登录窗口。
  bool get _useDesktopWindow => icourseDesktopLoginSupported;

  /// Web 构建暂不支持应用内登录；其余平台由内嵌 WebView 或桌面窗口处理。
  bool get _supported => !kIsWeb;

  String get _launchUrl {
    return Uri.parse(kIcourseLaunchUrl)
        .replace(
          queryParameters: {
            'service': kIcourseService,
            'passport': _passport,
            'urlscheme': kIcourseUrlScheme,
          },
        )
        .toString();
  }

  /// 少数站点未开启 SSO 浏览器登录时，直接访问 launch.php 会报配置错误；
  /// 此时退回登录页，登录后再由 wantsurl 回到 launch.php。
  String get _loginFallbackUrl {
    return Uri.parse(
      '$kIcourseBaseUrl/login/index.php',
    ).replace(queryParameters: {'wantsurl': _launchUrl}).toString();
  }

  @override
  void initState() {
    super.initState();
    _startedAt = DateTime.now();
    if (!_supported) {
      _loading = false;
      return;
    }
    if (_useDesktopWindow) {
      IcourseTelemetry.loginStarted();
      unawaited(_startDesktopLogin());
      return;
    }
    IcourseTelemetry.loginStarted();
    unawaited(_initializeWebView());
  }

  /// 打开 Windows / Linux 的系统登录窗口。
  ///
  /// [clearCookies] 为 true 时先清空登录窗口的 Cookie，用于「重新登录」。
  Future<void> _startDesktopLogin({bool clearCookies = false}) async {
    if (_desktopStarting) return;
    _desktopStarting = true;
    if (mounted) {
      setState(() {
        _error = null;
        _loading = true;
      });
    }
    var windowClosed = false;
    try {
      final session = await openIcourseDesktopLogin(
        launchUrl: _launchUrl,
        loginFallbackUrl: _loginFallbackUrl,
        forceLogin: widget.forceLogin || clearCookies,
        onToken: (launchToken) {
          if (!mounted) return;
          unawaited(_complete(launchToken));
        },
        onError: (message) {
          if (!mounted) return;
          setState(() {
            _error = message;
            _loading = false;
          });
        },
        onClosed: () {
          windowClosed = true;
          if (!mounted) return;
          setState(() {
            _loading = false;
            _desktopWindowOpen = false;
          });
        },
      );
      if (!mounted || _completing) {
        await session?.close();
        return;
      }
      _desktopSession = session;
      setState(() {
        _loading = false;
        _desktopWindowOpen = session != null && !windowClosed;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '无法打开未来学苑登录窗口：$e';
        _loading = false;
        _desktopWindowOpen = false;
      });
    } finally {
      _desktopStarting = false;
    }
  }

  Future<void> _restartDesktopLogin() async {
    final session = _desktopSession;
    _desktopSession = null;
    await session?.close();
    if (!mounted) return;
    _startedAt = DateTime.now();
    IcourseTelemetry.loginStarted();
    setState(() {
      _error = null;
      _loading = true;
      _desktopWindowOpen = false;
      _handledToken = false;
      _completing = false;
    });
    await _startDesktopLogin(clearCookies: true);
  }

  @override
  void dispose() {
    final session = _desktopSession;
    _desktopSession = null;
    if (session != null) unawaited(session.close());
    super.dispose();
  }

  Future<void> _initializeWebView() async {
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFFFFFFFF))
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (value) {
            if (!mounted) return;
            setState(() {
              _progress = value / 100;
              if (value >= 100) _loading = false;
            });
          },
          onPageStarted: (url) {
            _maybeHandleToken(url);
          },
          onPageFinished: (url) async {
            if (!mounted) return;
            setState(() => _loading = false);
            if (url.contains('/login/')) {
              _autoLaunchScheduled = false;
            }
            _maybeHandleToken(url);
            // iOS 的 launch.php 会返回一个自动点击的链接页面，
            // 这里再把链接取出来兜底。
            if (!_handledToken) {
              await _handleHtmlLaunchLink();
            }
            if (!_handledToken) {
              await _handleMoodleFallbackPage();
            }
            if (!_handledToken) {
              await _maybeNavigateToLaunch(url);
            }
          },
          onNavigationRequest: (request) {
            if (_maybeHandleToken(request.url)) {
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
          onWebResourceError: (error) {
            if (!mounted) return;
            // 子资源加载失败不打断登录页；只有主文档失败才展示错误。
            if (error.isForMainFrame != true) return;
            IcourseTelemetry.loginFailed(
              durationMs: DateTime.now().difference(_startedAt).inMilliseconds,
              reason: 'page_load',
              errorType: 'WebResourceError',
            );
            setState(() {
              _loading = false;
              _error = error.description.isEmpty
                  ? '无法加载未来学苑登录页'
                  : error.description;
            });
          },
        ),
      );
    _controller = controller;
    await configureWebViewSettings(controller);
    if (!mounted) return;
    if (widget.forceLogin) {
      await _clearWebCookies();
      if (!mounted) return;
      // WebView 清理 Cookie 后立即加载 launch.php，确保走完 Moodle 的
      // 重新登录流程，而不是复用旧会话直接拿到没有 privatetoken 的 token。
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;
    }
    controller.loadRequest(Uri.parse(_launchUrl));
  }

  Future<void> _clearWebCookies() async {
    try {
      await WebViewCookieManager().clearCookies();
    } catch (_) {
      // 某些平台不支持清理 Cookie；此时仍然继续打开登录页。
    }
  }

  /// 清除当前登录会话与 WebView Cookie，让用户重新输入其他账号。
  Future<void> _restartLogin() async {
    IcourseClient.instance.clearSession();
    await _clearWebCookies();
    if (!mounted) return;
    if (_useDesktopWindow) {
      await _restartDesktopLogin();
      return;
    }
    _startedAt = DateTime.now();
    IcourseTelemetry.loginStarted();
    setState(() {
      _error = null;
      _loading = true;
      _progress = 0;
      _handledToken = false;
      _handledFallback = false;
      _autoLaunchScheduled = false;
      _completing = false;
    });
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted) return;
    _controller?.loadRequest(Uri.parse(_launchUrl));
  }

  bool _maybeHandleToken(String url) {
    if (_handledToken || _completing) return false;
    if (!url.contains('://token=')) return false;
    final launchToken = icourseLaunchTokenFromUrl(url);
    if (launchToken == null) return false;
    _handledToken = true;
    _complete(launchToken);
    return true;
  }

  Future<void> _handleHtmlLaunchLink() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      final result = await controller.runJavaScriptReturningResult(
        "(() => { const a = document.querySelector("
        "'a[href*=\"://token=\"]'); return a ? a.href : ''; })()",
      );
      final href = _cleanJsString(result);
      if (href.isNotEmpty) _maybeHandleToken(href);
    } catch (_) {
      // 页面没有链接时忽略。
    }
  }

  String _cleanJsString(Object? value) {
    var text = value?.toString().trim() ?? '';
    if (text.length >= 2 &&
        ((text.startsWith('"') && text.endsWith('"')) ||
            (text.startsWith("'") && text.endsWith("'")))) {
      text = text.substring(1, text.length - 1);
    }
    return text.replaceAll(r'\"', '"');
  }

  /// 少数站点未开启浏览器 SSO 时，launch.php 会直接显示「移动应用插件未启用」
  /// 配置错误。此时改走登录页，登录后通过 wantsurl 回到 launch.php。
  Future<void> _handleMoodleFallbackPage() async {
    if (_handledFallback) return;
    final controller = _controller;
    if (controller == null) return;
    try {
      final result = await controller.runJavaScriptReturningResult(
        'document.body ? document.body.innerText : ""',
      );
      final text = _cleanJsString(result).toLowerCase();
      if (text.isEmpty) return;
      final looksLikeSsoConfigError =
          text.contains('pluginnotenabledorconfigured') ||
          text.contains('plugin not enabled') ||
          text.contains('not enabled or configured') ||
          text.contains('移动应用插件未启用') ||
          text.contains('移动应用未启用') ||
          (text.contains('未启用') && text.contains('配置'));
      if (!looksLikeSsoConfigError) return;
      _handledFallback = true;
      controller.loadRequest(Uri.parse(_loginFallbackUrl));
    } catch (_) {
      // 页面没有可读取的文本时忽略。
    }
  }

  /// 如果门户登录后没有回到 launch.php，而是停在课程首页，则主动再访问一次
  /// launch.php 取 token。仅对 icourse 内部、且不是登录 / 授权 / 登出页生效。
  Future<void> _maybeNavigateToLaunch(String url) async {
    if (_handledToken || _autoLaunchScheduled) return;
    final uri = Uri.tryParse(url);
    if (uri == null || !url.startsWith(kIcourseBaseUrl)) return;
    final path = uri.path;
    if (path.contains('/login/') ||
        path.contains('/auth/oidc/') ||
        path.contains('/logout') ||
        path.contains('launch.php')) {
      return;
    }
    _autoLaunchScheduled = true;
    // 等页面稳定后再跳转，避免和门户登录的最后一次重定向抢时序。
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted || _handledToken) return;
    final controller = _controller;
    if (controller == null) return;
    controller.loadRequest(Uri.parse(_launchUrl));
  }

  Future<void> _complete(IcourseLaunchToken launchToken) async {
    if (!mounted) return;
    final token = launchToken.token;
    final privateToken = launchToken.privateToken;
    final desktopSession = _desktopSession;
    _desktopSession = null;
    if (desktopSession != null) unawaited(desktopSession.close());
    setState(() {
      _completing = true;
      _error = null;
      _desktopWindowOpen = false;
    });
    try {
      final profile = await IcourseClient.instance.adoptToken(
        token,
        privateToken: privateToken,
      );
      Account? updated;
      final target = widget.account;
      if (target != null) {
        updated = await AccountStore.instance.bindIcourseToken(
          target.username,
          token: token,
          privateToken: privateToken,
          icourseUsername: profile.username,
          icourseUserId: profile.userId.toString(),
          icourseFullName: profile.fullName,
          icourseSiteUrl: profile.siteUrl,
          icourseUserPictureUrl: profile.userPictureUrl,
        );
        if (!mounted) return;
        if (updated == null) {
          final conflict = AccountStore.instance.consumeBindingConflict();
          if (conflict != null) {
            setState(() => _completing = false);
            final action = await showAccountConflictDialog(
              context,
              existing: conflict,
              providerLabel: '未来学苑',
            );
            if (!mounted) return;
            if (action == AccountConflictAction.enterExisting) {
              setState(() => _completing = true);
              final rebound = await AccountStore.instance.bindIcourseToken(
                conflict.username,
                token: token,
                privateToken: privateToken,
                icourseUsername: profile.username,
                icourseUserId: profile.userId.toString(),
                icourseFullName: profile.fullName,
                icourseSiteUrl: profile.siteUrl,
                icourseUserPictureUrl: profile.userPictureUrl,
              );
              if (!mounted) return;
              if (rebound == null) {
                IcourseClient.instance.clearSession();
                setState(() {
                  _completing = false;
                  _error =
                      AccountStore.instance.consumeLastError() ??
                      '进入档案失败，请稍后重试';
                });
                return;
              }
              final activated = await activateProfileSessions(rebound);
              if (!mounted) return;
              AppLog.instance.info(
                '未来学苑账号已属于其他档案，进入原档案',
                attributes: {'user_id': profile.userId},
              );
              Navigator.of(context).pop(
                IcourseLoginResult(
                  token: token,
                  privateToken: privateToken,
                  profile: profile,
                  account: activated,
                ),
              );
              return;
            }
            if (action == AccountConflictAction.reloginOther) {
              await _restartLogin();
              return;
            }
            // 用户关闭对话框：留在当前登录页，可点刷新后重试。
            IcourseClient.instance.clearSession();
            setState(() => _completing = false);
            return;
          }
          IcourseClient.instance.clearSession();
          IcourseTelemetry.loginFailed(
            durationMs: DateTime.now().difference(_startedAt).inMilliseconds,
            reason: 'storage',
            errorType: 'AccountStore',
          );
          setState(() {
            _completing = false;
            _error = AccountStore.instance.consumeLastError() ?? '找不到该档案，请重试';
          });
          return;
        }
      }
      if (widget.forceLogin && !launchToken.hasPrivateToken) {
        // 站点复用了旧 token 且未返回 privatetoken；提示用户重新走一次
        // 完整的登录流程，而不是静默回到「需要重新登录」状态。
        IcourseTelemetry.loginFailed(
          durationMs: DateTime.now().difference(_startedAt).inMilliseconds,
          reason: 'missing_private_token',
          errorType: 'IcourseLaunchToken',
        );
        AppLog.instance.warn(
          '未来学苑登录未返回 privatetoken',
          attributes: {'user_id': profile.userId},
        );
        if (!mounted) return;
        setState(() {
          _completing = false;
          _error =
              '登录成功，但没有获得网页会话凭证。请点击「重新登录」再试一次；'
              '如果仍然失败，请先在未来学苑退出登录。';
        });
        return;
      }
      AppLog.instance.info(
        '未来学苑 WebView 登录成功',
        attributes: {'user_id': profile.userId},
      );
      IcourseTelemetry.loginSucceeded(
        durationMs: DateTime.now().difference(_startedAt).inMilliseconds,
      );
      if (!mounted) return;
      Navigator.of(context).pop(
        IcourseLoginResult(
          token: token,
          privateToken: privateToken,
          profile: profile,
          account: updated,
        ),
      );
    } on IcourseException catch (e) {
      IcourseClient.instance.clearSession();
      IcourseTelemetry.loginFailed(
        durationMs: DateTime.now().difference(_startedAt).inMilliseconds,
        reason: IcourseTelemetry.failureReason(e),
        errorType: IcourseTelemetry.errorType(e),
      );
      if (!mounted) return;
      setState(() {
        _completing = false;
        _error = e.message;
      });
    } catch (e) {
      IcourseClient.instance.clearSession();
      IcourseTelemetry.loginFailed(
        durationMs: DateTime.now().difference(_startedAt).inMilliseconds,
        reason: 'unknown',
        errorType: e.runtimeType.toString(),
      );
      if (!mounted) return;
      setState(() {
        _completing = false;
        _error = '保存未来学苑登录状态失败：$e';
      });
    }
  }

  void _reload() {
    if (_useDesktopWindow) {
      unawaited(_restartDesktopLogin());
      return;
    }
    final controller = _controller;
    if (controller == null) return;
    if (widget.forceLogin) {
      // 重新登录时先清掉 WebView Cookie，避免旧会话直接放行。
      unawaited(_restartLogin());
      return;
    }
    _startedAt = DateTime.now();
    IcourseTelemetry.loginStarted();
    setState(() {
      _error = null;
      _loading = true;
      _progress = 0;
      _handledToken = false;
      _handledFallback = false;
      _autoLaunchScheduled = false;
      _completing = false;
    });
    controller.loadRequest(Uri.parse(_launchUrl));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          _buildTopBar(context),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: const BetaNoticeBanner(message: '未来学苑登录为 Beta 功能，登录流程可能调整。'),
          ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: scheme.surface,
      child: Container(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: 72,
            child: Row(
              children: [
                const SizedBox(width: 4),
                if (Navigator.of(context).canPop())
                  IconButton(
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back),
                  )
                else
                  const SizedBox(width: 12),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          '登录未来学苑',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleLarge,
                        ),
                      ),
                      const SizedBox(width: 6),
                      const BetaTag(compact: true),
                    ],
                  ),
                ),
                if ((_useDesktopWindow || _controller != null) && !_completing)
                  IconButton(
                    tooltip: '刷新',
                    onPressed: _useDesktopWindow && _desktopStarting
                        ? null
                        : _reload,
                    icon: const Icon(Icons.refresh),
                  ),
                const SizedBox(width: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (!_supported) return _buildUnsupported();
    if (_useDesktopWindow) return _buildDesktopBody();
    final controller = _controller;
    if (controller == null) {
      return const Center(child: M3ECircularProgressIndicator());
    }

    return Stack(
      children: [
        Positioned.fill(child: WebViewWidget(controller: controller)),
        if (_loading && _error == null)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(
              minHeight: 2,
              value: _progress > 0 && _progress < 1 ? _progress : null,
            ),
          ),
        if (_completing) Positioned.fill(child: _buildCompletingOverlay()),
        if (_error != null) Positioned.fill(child: _buildErrorOverlay()),
      ],
    );
  }

  Widget _buildDesktopBody() {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Stack(
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _loading || _desktopWindowOpen
                        ? Icons.open_in_new
                        : Icons.web_asset_off_outlined,
                    size: 48,
                    color: _loading || _desktopWindowOpen
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _loading
                        ? '正在打开未来学苑登录窗口…'
                        : _desktopWindowOpen
                        ? '已打开未来学苑登录窗口'
                        : '登录窗口已关闭',
                    textAlign: TextAlign.center,
                    style: textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _loading
                        ? '请稍候，登录窗口会自动弹出。'
                        : _desktopWindowOpen
                        ? '请在弹出的窗口中完成登录。登录成功后，本页会自动继续。'
                        : '请重新打开登录窗口完成登录；登录成功后会自动返回。',
                    textAlign: TextAlign.center,
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (_loading) ...[
                    const SizedBox(height: 20),
                    const M3ECircularProgressIndicator(size: 28),
                  ],
                  const SizedBox(height: 20),
                  M3EFilledButton(
                    onPressed: _loading
                        ? null
                        : () => unawaited(_restartDesktopLogin()),
                    child: Text(_desktopWindowOpen ? '重新打开登录窗口' : '打开登录窗口'),
                  ),
                  const SizedBox(height: 8),
                  M3EOutlinedButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('返回'),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_completing) Positioned.fill(child: _buildCompletingOverlay()),
        if (_error != null) Positioned.fill(child: _buildErrorOverlay()),
      ],
    );
  }

  Widget _buildCompletingOverlay() {
    return ColoredBox(
      color: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.32),
      child: Center(
        child: M3ESegmentedList(
          itemCount: 1,
          outerRadius: 20,
          padding: const EdgeInsets.all(24),
          itemBuilder: (_, __) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const M3ECircularProgressIndicator(),
              const SizedBox(height: 14),
              Text(
                '正在保存未来学苑登录状态…',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorOverlay() {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: scheme.surface.withValues(alpha: 0.96),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline, size: 48, color: scheme.error),
                const SizedBox(height: 12),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    M3EOutlinedButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      child: const Text('返回'),
                    ),
                    const SizedBox(width: 12),
                    M3EFilledButton(
                      onPressed: _reload,
                      child: const Text('重新登录'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildUnsupported() {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.phonelink_lock_outlined,
                size: 48,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              const Text('当前平台暂不支持应用内登录'),
              const SizedBox(height: 6),
              Text(
                '未来学苑登录需要在应用内完成。网页版暂不支持应用内登录，'
                '请使用桌面端或手机端。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              M3EOutlinedButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: const Text('返回'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
