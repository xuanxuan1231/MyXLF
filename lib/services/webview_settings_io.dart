import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

/// 应用 WebView 的平台相关设置。
///
/// `webview_flutter_android` 默认关闭 `useWideViewPort`，页面会按 WebView
/// 自身的宽度排版。门户登录页依赖移动浏览器的宽视口行为（没有 viewport
/// 时按约 980px 排版后整体缩放），关闭后会被按设备宽度排版，登录卡片
/// 因此显得过大且无法缩小。这里显式开启，让 Android 与 iOS 行为一致：
/// - 页面声明了 viewport 时按声明排版（Moodle 登录页）；
/// - 没有声明时使用宽视口并缩放到屏幕宽度（门户登录页）。
Future<void> configureWebViewSettings(WebViewController controller) async {
  final platform = controller.platform;
  if (platform is! AndroidWebViewController) return;
  try {
    await platform.setUseWideViewPort(true);
  } catch (_) {
    // 视口设置失败不应阻止登录页加载。
  }
}
