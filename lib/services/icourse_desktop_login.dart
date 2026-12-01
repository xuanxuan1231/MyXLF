/// 桌面端（Windows / Linux）的未来学苑登录窗口。
///
/// 移动端与 macOS 使用 [IcourseWebLoginScreen] 内嵌的 `webview_flutter`
/// 页面；Windows / Linux 没有官方的内嵌 WebView 实现，因此改用系统 WebView
/// 打开一个独立窗口（Windows 为 WebView2，Linux 为 WebKitGTK）。
///
/// 通过条件导出把桌面实现与 Web 构建隔离开：Web 构建不会引入
/// `desktop_webview_window` 及其 `dart:io` / FFI 依赖。
library;

export 'icourse_desktop_login_stub.dart'
    if (dart.library.io) 'icourse_desktop_login_io.dart';
