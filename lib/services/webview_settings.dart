/// WebView 的平台差异设置。
///
/// 通过条件导出把 Android 专用实现与 Web 构建隔离开，Web 构建不会引入
/// `webview_flutter_android`（它依赖 `dart:io`）。调用方只依赖本文件的 API。
library;

export 'webview_settings_io.dart'
    if (dart.library.js_interop) 'webview_settings_stub.dart';
