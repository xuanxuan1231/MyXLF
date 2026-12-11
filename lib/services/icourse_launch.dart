import 'dart:convert';
import 'dart:math';

/// 生成与官方 Moodle App 相同格式的 passport。
///
/// `launch.php` 会把这个值写进 `tool_mobile_launch` Cookie，登录成功后原样
/// 返回；它只用于串联一次登录，不包含账号信息。
String randomIcoursePassport() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return base64Url.encode(bytes).replaceAll('=', '');
}

/// 一次登录从 `myxlf://token=...` 中解析出的凭证。
///
/// 本站点的 payload 格式是 `siteid:::wstoken`；只有在刚刚完成登录时，
/// Moodle 才会追加第三段 `privatetoken`，即
/// `siteid:::wstoken:::privatetoken`。`privatetoken` 用于以后静默换取
/// 网页会话（评分复核等网页插件功能），不会随网页会话过期而失效。
class IcourseLaunchToken {
  const IcourseLaunchToken({required this.token, this.privateToken});

  final String token;
  final String? privateToken;

  bool get hasPrivateToken => (privateToken ?? '').trim().isNotEmpty;
}

/// 从 `myxlf://token=...`（或站点强制的其他 scheme）中解析登录凭证。
IcourseLaunchToken? icourseLaunchTokenFromUrl(String url) {
  final match = RegExp(r'token=([^&#]+)').firstMatch(url);
  if (match == null) return null;
  return _decodeLaunchToken(match.group(1)!);
}

/// 从 `myxlf://token=...` 中取出 wstoken。
String? icourseTokenFromLaunchUrl(String url) =>
    icourseLaunchTokenFromUrl(url)?.token;

IcourseLaunchToken? _decodeLaunchToken(String encoded) {
  var value = Uri.decodeComponent(encoded).trim();
  if (value.isEmpty) return null;
  value = value.replaceAll('-', '+').replaceAll('_', '/');
  final padding = (4 - value.length % 4) % 4;
  if (padding > 0) value = value + ('=' * padding);
  try {
    final decoded = utf8.decode(base64.decode(value));
    final parts = decoded.split(':::');
    String? token;
    String? privateToken;
    if (parts.length >= 2 && parts[1].trim().isNotEmpty) {
      token = parts[1].trim();
      if (parts.length >= 3 && parts[2].trim().isNotEmpty) {
        privateToken = parts[2].trim();
      }
    } else if (!decoded.contains(':::') && decoded.isNotEmpty) {
      token = decoded.trim();
    } else if (parts.isNotEmpty && parts[0].trim().isNotEmpty) {
      token = parts[0].trim();
    }
    if (token == null || token.isEmpty) return null;
    return IcourseLaunchToken(token: token, privateToken: privateToken);
  } catch (_) {
    // 不是合法的 base64 / token 时返回 null。
  }
  return null;
}
