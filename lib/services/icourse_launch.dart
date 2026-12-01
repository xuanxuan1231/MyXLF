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

/// 从 `myxlf://token=...`（或站点强制的其他 scheme）中取出 wstoken。
String? icourseTokenFromLaunchUrl(String url) {
  final match = RegExp(r'token=([^&#]+)').firstMatch(url);
  if (match == null) return null;
  return _decodeLaunchToken(match.group(1)!);
}

String? _decodeLaunchToken(String encoded) {
  var value = Uri.decodeComponent(encoded).trim();
  if (value.isEmpty) return null;
  value = value.replaceAll('-', '+').replaceAll('_', '/');
  final padding = (4 - value.length % 4) % 4;
  if (padding > 0) value = value + ('=' * padding);
  try {
    final decoded = utf8.decode(base64.decode(value));
    final parts = decoded.split(':::');
    if (parts.length >= 2 && parts[1].isNotEmpty) return parts[1];
    if (!decoded.contains(':::') && decoded.isNotEmpty) return decoded;
  } catch (_) {
    // 不是合法的 base64 / token 时返回 null。
  }
  return null;
}
