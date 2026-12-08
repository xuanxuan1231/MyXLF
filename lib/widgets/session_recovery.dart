import 'dart:async';

import 'package:flutter/services.dart' show AutofillHints, TextInput;
import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../services/account_store.dart';
import '../services/xlf_client.dart';

/// 根导航与全局提示，供会话恢复对话框使用。
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<ScaffoldMessengerState> appScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// 安装全局会话恢复界面。
///
/// 会话过期且保存的密码失效时，原地弹出密码输入框；账号锁定时给出明确提示，
/// 不主动切换页面。显式退出 / 切换账号仍由账户页负责。
void installSessionRecovery() {
  XlfClient.instance.reauthPrompt = _promptReauth;
  XlfClient.instance.accountLockedNotice = (message) async {
    await showAccountLockedDialog(
      message,
      username: XlfClient.instance.currentUsername,
      source: LoginSource.sessionRecovery,
    );
  };
  XlfClient.instance.onCredentialsRefreshed = (username, password) async {
    await AccountStore.instance.updatePassword(
      username,
      password,
      userId: XlfClient.instance.currentUserId,
      schoolId: XlfClient.instance.currentSchoolId,
    );
  };
}

Future<bool> _promptReauth(String username, XlfReauthVerifier verify) async {
  final navigator = appNavigatorKey.currentState;
  if (navigator == null) return false;
  final succeeded = await showDialog<bool>(
    context: navigator.context,
    useRootNavigator: true,
    barrierDismissible: false,
    builder: (_) => _ReauthDialog(username: username, verify: verify),
  );
  return succeeded ?? false;
}

/// 账号锁定对话框的关闭结果。
enum AccountLockedAction {
  /// 用户只关闭了提示。
  dismissed,

  /// 用户提交了正确的解锁码。
  unlocked,

  /// 自动解锁时间已到，用户希望立即重试登录。
  retry,
}

Future<AccountLockedAction>? _lockedDialogFuture;

/// 展示账号锁定提示（并发调用只弹一次）。
///
/// [username] 非空时允许在对话框内输入解锁码立即解锁。解锁码只用于本次
/// 请求，不会写入账号档案或安全存储。若平台给出了 [autoUnlockAt]，对话框
/// 会显示实时倒计时，并在到点后允许直接重试登录。
Future<AccountLockedAction> showAccountLockedDialog(
  String message, {
  DateTime? autoUnlockAt,
  Duration? lockDuration,
  String? username,
  LoginSource source = LoginSource.manual,
}) {
  return _lockedDialogFuture ??= _showAccountLockedDialog(
    message,
    autoUnlockAt: autoUnlockAt,
    lockDuration: lockDuration,
    username: username,
    source: source,
  ).whenComplete(() => _lockedDialogFuture = null);
}

Future<AccountLockedAction> _showAccountLockedDialog(
  String message, {
  DateTime? autoUnlockAt,
  Duration? lockDuration,
  String? username,
  LoginSource source = LoginSource.manual,
}) async {
  final navigator = appNavigatorKey.currentState;
  if (navigator == null) return AccountLockedAction.dismissed;
  return await showDialog<AccountLockedAction>(
        context: navigator.context,
        useRootNavigator: true,
        builder: (_) => _AccountLockedDialog(
          message: message,
          autoUnlockAt: autoUnlockAt,
          lockDuration: lockDuration,
          username: username,
          source: source,
        ),
      ) ??
      AccountLockedAction.dismissed;
}

/// 账号锁定后的自动解锁倒计时（用于启动页等非对话框场景）。
class AutoUnlockCountdown extends StatefulWidget {
  const AutoUnlockCountdown({
    super.key,
    required this.autoUnlockAt,
    this.lockDuration,
  });

  final DateTime autoUnlockAt;
  final Duration? lockDuration;

  @override
  State<AutoUnlockCountdown> createState() => _AutoUnlockCountdownState();
}

class _AutoUnlockCountdownState extends State<AutoUnlockCountdown> {
  Timer? _ticker;
  late Duration _remaining = _calculate();

  Duration _calculate() {
    final remaining = widget.autoUnlockAt.difference(DateTime.now());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  @override
  void initState() {
    super.initState();
    if (_remaining.inSeconds > 0) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        final remaining = _calculate();
        setState(() => _remaining = remaining);
        if (remaining.inSeconds <= 0) _ticker?.cancel();
      });
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _lockCountdownCard(
      context,
      Theme.of(context).colorScheme,
      autoUnlockAt: widget.autoUnlockAt,
      lockDuration: widget.lockDuration,
      remaining: _remaining,
    );
  }
}

String _formatLockRemaining(Duration duration) {
  if (duration.inSeconds <= 0) return '0 秒';
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60);
  if (hours > 0) return '$hours 小时 $minutes 分 $seconds 秒';
  if (minutes > 0) return '$minutes 分 $seconds 秒';
  return '$seconds 秒';
}

String _formatLockClock(DateTime time) {
  final local = time.toLocal();
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  final clock = '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  if (local.year == now.year &&
      local.month == now.month &&
      local.day == now.day) {
    return clock;
  }
  return '${local.month} 月 ${local.day} 日 $clock';
}

Widget _lockCountdownCard(
  BuildContext context,
  ColorScheme scheme, {
  required DateTime autoUnlockAt,
  Duration? lockDuration,
  required Duration remaining,
}) {
  final unlocked = remaining.inSeconds <= 0;
  final progress =
      !unlocked && lockDuration != null && lockDuration > Duration.zero
      ? (remaining.inMilliseconds / lockDuration.inMilliseconds).clamp(0.0, 1.0)
      : null;
  return Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: scheme.secondaryContainer.withValues(alpha: 0.4),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              unlocked ? Icons.lock_open : Icons.timer_outlined,
              size: 18,
              color: scheme.onSecondaryContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                unlocked
                    ? '自动解锁时间已到，可以重试登录'
                    : '预计 ${_formatLockClock(autoUnlockAt)} 自动解锁',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: scheme.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        if (!unlocked) ...[
          const SizedBox(height: 6),
          Text(
            '还需要 ${_formatLockRemaining(remaining)}',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
          ),
          if (progress != null) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(value: progress),
            ),
          ],
        ],
      ],
    ),
  );
}

class _AccountLockedDialog extends StatefulWidget {
  const _AccountLockedDialog({
    required this.message,
    this.autoUnlockAt,
    this.lockDuration,
    this.username,
    this.source = LoginSource.manual,
  });

  final String message;
  final DateTime? autoUnlockAt;
  final Duration? lockDuration;
  final String? username;
  final LoginSource source;

  @override
  State<_AccountLockedDialog> createState() => _AccountLockedDialogState();
}

class _AccountLockedDialogState extends State<_AccountLockedDialog> {
  final _codeController = TextEditingController();
  Timer? _ticker;
  Duration? _remaining;
  bool _submitting = false;
  String? _error;

  bool get _canUnlock => (widget.username?.trim() ?? '').isNotEmpty;

  @override
  void initState() {
    super.initState();
    _updateRemaining();
    if ((_remaining?.inSeconds ?? 0) > 0) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(_updateRemaining);
        if ((_remaining?.inSeconds ?? 1) <= 0) _ticker?.cancel();
      });
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    // 解锁码只保留在对话框生命周期内，关闭后立即丢弃。
    _codeController
      ..clear()
      ..dispose();
    super.dispose();
  }

  void _updateRemaining() {
    final target = widget.autoUnlockAt;
    if (target == null) {
      _remaining = null;
      return;
    }
    final remaining = target.difference(DateTime.now());
    _remaining = remaining.isNegative ? Duration.zero : remaining;
  }

  Future<void> _unlock() async {
    final username = widget.username?.trim() ?? '';
    if (!_canUnlock) return;
    final code = _codeController.text.trim();
    if (code.isEmpty) {
      setState(() => _error = '请输入解锁码');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await XlfClient.instance.unlockAccount(
        username,
        code,
        source: widget.source,
      );
      if (!mounted) return;
      _codeController.clear();
      Navigator.of(context).pop(AccountLockedAction.unlocked);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is XlfException ? e.message : '解锁失败，请稍后重试';
        _submitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final unlockedByTime =
        widget.autoUnlockAt != null && (_remaining?.inSeconds ?? 1) <= 0;
    return AlertDialog(
      icon: const Icon(Icons.lock_clock_outlined),
      title: const Text('账号已被锁定'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.message),
            if (widget.autoUnlockAt != null) ...[
              const SizedBox(height: 12),
              _lockCountdownCard(
                context,
                scheme,
                autoUnlockAt: widget.autoUnlockAt!,
                lockDuration: widget.lockDuration,
                remaining: _remaining ?? Duration.zero,
              ),
            ],
            if (_canUnlock) ...[
              const SizedBox(height: 20),
              Text(
                '有解锁码？',
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(color: scheme.onSurface),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _codeController,
                autofocus: false,
                enabled: !_submitting,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                // 解锁码是一次性凭据：告诉系统自动填充它，但不要保存为密码。
                autofillHints: const [AutofillHints.oneTimeCode],
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _unlock(),
                decoration: InputDecoration(
                  labelText: '解锁码',
                  hintText: '输入平台提供的解锁码',
                  prefixIcon: const Icon(Icons.key_outlined),
                  border: const OutlineInputBorder(),
                  errorText: _error,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '解锁码只用于本次请求，不会保存在本机。',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
      actions: [
        M3ETextButton(
          onPressed: _submitting
              ? null
              : () => Navigator.of(context).pop(AccountLockedAction.dismissed),
          child: const Text('知道了'),
        ),
        if (unlockedByTime)
          M3ETextButton(
            onPressed: _submitting
                ? null
                : () => Navigator.of(context).pop(AccountLockedAction.retry),
            child: const Text('重试登录'),
          ),
        if (_canUnlock)
          M3EFilledButton(
            onPressed: _submitting ? null : _unlock,
            child: _submitting
                ? const M3ECircularProgressIndicator(size: 20, strokeWidth: 2)
                : const Text('解锁'),
          ),
      ],
    );
  }
}

class _ReauthDialog extends StatefulWidget {
  const _ReauthDialog({required this.username, required this.verify});

  final String username;
  final XlfReauthVerifier verify;

  @override
  State<_ReauthDialog> createState() => _ReauthDialogState();
}

class _ReauthDialogState extends State<_ReauthDialog> {
  final _passwordController = TextEditingController();
  bool _obscure = true;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final password = _passwordController.text;
    if (password.isEmpty) {
      setState(() => _error = '请输入密码');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });

    XlfReauthResult result;
    try {
      result = await widget.verify(password);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '登录失败：$e';
        _submitting = false;
      });
      return;
    }
    if (!mounted) return;

    if (result.success) {
      final storageError = AccountStore.instance.consumeLastError();
      TextInput.finishAutofillContext();
      Navigator.of(context).pop(true);
      if (storageError != null) {
        appScaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: Text('$storageError\n新密码未能安全保存'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }
    if (result.terminal) {
      Navigator.of(context).pop(false);
      return;
    }
    setState(() {
      _error = result.message ?? '登录失败，请重试';
      _submitting = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: const Icon(Icons.lock_reset),
      title: const Text('登录状态已失效'),
      content: SingleChildScrollView(
        child: AutofillGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('请输入「${widget.username}」的密码以继续。'),
              const SizedBox(height: 16),
              TextField(
                controller: _passwordController,
                autofocus: true,
                obscureText: _obscure,
                enabled: !_submitting,
                autofillHints: const [AutofillHints.password],
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: '密码',
                  prefixIcon: const Icon(Icons.lock_outline),
                  border: const OutlineInputBorder(),
                  errorText: _error,
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscure ? Icons.visibility_off : Icons.visibility,
                    ),
                    onPressed: _submitting
                        ? null
                        : () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        M3ETextButton(
          onPressed: _submitting
              ? null
              : () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        M3EFilledButton(
          onPressed: _submitting ? null : _submit,
          child: _submitting
              ? const M3ECircularProgressIndicator(size: 20, strokeWidth: 2)
              : const Text('重新登录'),
        ),
      ],
    );
  }
}
