/// Web 构建下的桌面登录占位实现。
library;

/// 当前平台是否支持桌面登录窗口。
bool get icourseDesktopLoginSupported => false;

/// 一次桌面登录窗口会话。
abstract class IcourseDesktopLoginSession {
  /// 关闭登录窗口。
  Future<void> close();
}

/// 打开桌面登录窗口；Web 构建始终返回 null。
Future<IcourseDesktopLoginSession?> openIcourseDesktopLogin({
  required String launchUrl,
  required String loginFallbackUrl,
  required bool forceLogin,
  required void Function(String token) onToken,
  required void Function(String message) onError,
  required void Function() onClosed,
}) async {
  return null;
}
