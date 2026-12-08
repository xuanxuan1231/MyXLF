import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 开发者选项开关。
///
/// 开发者选项在所有构建类型（包括 release）中都存在，但默认隐藏。用户在
/// 「关于」页连续点按版本号 [unlockTapCount] 次即可开启；开启状态保存在
/// 本机，重启应用后仍然有效。
///
/// 这里刻意不使用 [kDebugMode] 判断：发布版同样需要导入用户自己保存的
/// 星立方 HTML，用来调试只有部分学生才有的数据（例如赋分）的展示样式。
class DeveloperOptions extends ChangeNotifier {
  DeveloperOptions._();

  static final DeveloperOptions instance = DeveloperOptions._();

  static const String _enabledKey = 'xlf_developer_options_enabled';

  /// 连续点按版本号多少次后开启。
  static const int unlockTapCount = 7;

  /// 两次点按之间允许的最长间隔；超过后重新计数。
  static const Duration unlockWindow = Duration(seconds: 3);

  bool _enabled = false;
  bool _initialized = false;

  int _tapCount = 0;
  DateTime? _lastTapAt;

  /// 是否已开启开发者选项。
  bool get enabled => _enabled;

  /// 是否已经从本地读取过开关状态。
  bool get initialized => _initialized;

  /// 从本地读取开关状态。
  ///
  /// 读取失败时保持关闭，不影响应用启动。
  Future<void> init() async {
    if (_initialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      _enabled = prefs.getBool(_enabledKey) ?? false;
    } catch (_) {
      _enabled = false;
    }
    _initialized = true;
    notifyListeners();
  }

  /// 记录一次「关于」页版本号的点按。
  ///
  /// 返回 true 表示本次点按完成了隐藏解锁手势（无论此前是否已经开启）。
  Future<bool> registerUnlockTap() async {
    final now = DateTime.now();
    final lastTapAt = _lastTapAt;
    if (lastTapAt == null || now.difference(lastTapAt) > unlockWindow) {
      _tapCount = 0;
    }
    _lastTapAt = now;
    _tapCount++;
    if (_tapCount < unlockTapCount) return false;

    _lastTapAt = null;
    _tapCount = 0;
    if (!_enabled) await setEnabled(true);
    return true;
  }

  /// 开启 / 关闭开发者选项并持久化。
  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_enabledKey, value);
    } catch (_) {
      // 写入失败时至少保留当前会话内的状态。
    }
  }

  /// 仅用于测试：清空内存状态。
  @visibleForTesting
  void resetForTest() {
    _enabled = false;
    _initialized = false;
    _tapCount = 0;
    _lastTapAt = null;
  }
}
