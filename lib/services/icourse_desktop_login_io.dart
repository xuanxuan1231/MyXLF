import 'dart:async';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../config.dart';
import 'icourse_launch.dart';

/// 当前平台是否支持桌面登录窗口。
///
/// macOS 已经有 `webview_flutter` 的内嵌实现，继续使用原来的登录页；
/// Windows / Linux 使用独立的系统 WebView 窗口。
bool get icourseDesktopLoginSupported => Platform.isWindows || Platform.isLinux;

/// 一次桌面登录窗口会话。
abstract class IcourseDesktopLoginSession {
  /// 关闭登录窗口。
  Future<void> close();
}

/// 打开桌面登录窗口。
///
/// [onToken] 在拦截到 `myxlf://token=...` 时调用，窗口随后自动关闭；
/// [onError] 在窗口创建失败或页面无法加载时调用；[onClosed] 只在用户手动
/// 关闭窗口时调用，拦截 token 后的自动关闭不会触发。
Future<IcourseDesktopLoginSession?> openIcourseDesktopLogin({
  required String launchUrl,
  required String loginFallbackUrl,
  required bool forceLogin,
  required void Function(IcourseLaunchToken token) onToken,
  required void Function(String message) onError,
  required void Function() onClosed,
}) async {
  if (!icourseDesktopLoginSupported) return null;

  if (Platform.isWindows) {
    final available = await WebviewWindow.isWebviewAvailable();
    if (!available) {
      onError('未检测到 WebView2 运行时，请先安装 Microsoft Edge WebView2 Runtime。');
      return null;
    }
  }

  final userDataFolder = await _userDataFolder();
  if (forceLogin) {
    // 重新登录时清掉旧 Cookie，否则 Moodle 可能直接用旧会话放行，
    // 用户会误以为「重新登录」没有生效。
    try {
      await WebviewWindow.clearAll(
        windows: WindowsWebviewOptions(userDataFolder: userDataFolder),
      );
      // WebKitGTK 的站点数据清理是异步的；等待一小段时间再创建登录窗口，
      // 避免新窗口仍然带着旧会话。
      await Future<void>.delayed(const Duration(milliseconds: 600));
    } catch (_) {
      // 清理失败不阻止打开登录窗口；用户仍可在窗口内退出旧会话。
    }
  }

  final Webview webview;
  try {
    webview = await WebviewWindow.create(
      configuration: CreateConfiguration(
        title: '登录未来学苑',
        windowWidth: 920,
        windowHeight: 720,
        windows: WindowsWebviewOptions(userDataFolder: userDataFolder),
      ),
    );
  } catch (e) {
    onError('无法打开未来学苑登录窗口：$e');
    return null;
  }

  final state = _LoginWindowState();
  final session = _DesktopLoginSession(webview, state);

  bool tryHandleToken(String url) {
    final launchToken = icourseLaunchTokenFromUrl(url);
    if (launchToken == null || state.handledToken) return false;
    state.handledToken = true;
    unawaited(session.close());
    onToken(launchToken);
    return true;
  }

  bool handleNavigation(String url) => !tryHandleToken(url);

  await webview.setOnUrlRequestCallback(handleNavigation);

  webview.onLoadError.listen((error) {
    if (state.handledToken || state.closing) return;
    final description = error.description.trim();
    onError(description.isEmpty ? '无法加载未来学苑登录页' : '无法加载未来学苑登录页：$description');
  });

  webview.navigationState.addListener(() {
    final navigation = webview.navigationState.value;
    final url = navigation.url;
    if (url == null || navigation.isLoading) return;
    if (state.handledToken || state.closing) return;

    // 少数情况下门户登录后会停在课程首页，而不是回到 launch.php。
    // 此时主动再访问一次 launch.php 取 token。
    if (_isIcoursePage(url) && !_shouldSkipAutoLaunch(url)) {
      if (!state.autoLaunchScheduled) {
        state.autoLaunchScheduled = true;
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 600), () async {
            state.autoLaunchScheduled = false;
            if (state.handledToken || state.closing) return;
            try {
              await webview.launch(launchUrl);
            } catch (_) {
              // 自动跳转失败时保留窗口，用户可以手动重试。
            }
          }),
        );
      }
    } else {
      state.autoLaunchScheduled = false;
    }

    if (url.contains('launch.php')) {
      unawaited(_checkMoodleFallback(webview, state, loginFallbackUrl));
      unawaited(_checkLaunchLink(webview, state, tryHandleToken));
    }
  });

  unawaited(
    webview.onClose.then((_) {
      if (!state.handledToken && !state.closing) onClosed();
    }),
  );

  try {
    await webview.launch(launchUrl);
  } catch (e) {
    await session.close();
    onError('无法加载未来学苑登录页：$e');
    return null;
  }
  return session;
}

bool _isIcoursePage(String url) => url.startsWith(kIcourseBaseUrl);

bool _shouldSkipAutoLaunch(String url) {
  return url.contains('/login/') ||
      url.contains('/auth/oidc/') ||
      url.contains('/logout') ||
      url.contains('launch.php');
}

/// 少数站点未开启浏览器 SSO 时，launch.php 会直接显示「移动应用插件未启用」
/// 配置错误。此时改走登录页，登录后通过 wantsurl 回到 launch.php。
Future<void> _checkMoodleFallback(
  Webview webview,
  _LoginWindowState state,
  String loginFallbackUrl,
) async {
  if (state.checkingFallback || state.handledToken || state.closing) return;
  state.checkingFallback = true;
  try {
    final result = await webview.evaluateJavaScript(
      'document.body ? document.body.innerText : ""',
    );
    final text = _cleanJavaScriptString(result).toLowerCase();
    if (text.isEmpty) return;
    final looksLikeSsoConfigError =
        text.contains('pluginnotenabledorconfigured') ||
        text.contains('plugin not enabled') ||
        text.contains('not enabled or configured') ||
        text.contains('移动应用插件未启用') ||
        text.contains('移动应用未启用') ||
        (text.contains('未启用') && text.contains('配置'));
    if (!looksLikeSsoConfigError) return;
    state.autoLaunchScheduled = false;
    await webview.launch(loginFallbackUrl);
  } catch (_) {
    // 页面没有可读取的文本时忽略。
  } finally {
    state.checkingFallback = false;
  }
}

/// 部分站点的 launch.php 会返回一个自动点击的链接页面，而不是直接重定向。
/// 这里同样检查页面里的 `myxlf://token=...` 链接。
Future<void> _checkLaunchLink(
  Webview webview,
  _LoginWindowState state,
  bool Function(String url) tryHandleToken,
) async {
  if (state.handledToken || state.closing) return;
  try {
    final result = await webview.evaluateJavaScript(
      "(() => { const a = document.querySelector("
      "'a[href*=\"://token=\"]'); return a ? a.href : ''; })()",
    );
    final href = _cleanJavaScriptString(result);
    if (href.isNotEmpty) tryHandleToken(href);
  } catch (_) {
    // 页面没有链接时忽略。
  }
}

String _cleanJavaScriptString(Object? value) {
  var text = value?.toString().trim() ?? '';
  if (text.length >= 2 &&
      ((text.startsWith('"') && text.endsWith('"')) ||
          (text.startsWith("'") && text.endsWith("'")))) {
    text = text.substring(1, text.length - 1);
  }
  return text.replaceAll(r'\"', '"');
}

Future<String> _userDataFolder() async {
  try {
    final directory = await getApplicationSupportDirectory();
    return p.join(directory.path, 'WebView2');
  } catch (_) {
    return 'webview_window_WebView2';
  }
}

class _LoginWindowState {
  bool handledToken = false;
  bool closing = false;
  bool autoLaunchScheduled = false;
  bool checkingFallback = false;
}

class _DesktopLoginSession implements IcourseDesktopLoginSession {
  _DesktopLoginSession(this._webview, this._state);

  final Webview _webview;
  final _LoginWindowState _state;

  @override
  Future<void> close() async {
    if (_state.closing) return;
    _state.closing = true;
    try {
      await _webview.close();
    } catch (_) {
      // 窗口可能已经被用户关闭。
    }
  }
}
