import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../models/icourse_models.dart';
import '../models/models.dart';
import '../services/account_store.dart';
import '../services/app_log.dart';
import '../services/icourse_client.dart';
import '../services/icourse_telemetry.dart';
import '../services/profile_login.dart';
import '../services/telemetry.dart';
import '../services/xlf_client.dart';
import '../widgets/session_recovery.dart';
import 'login_screen.dart';
import 'main_shell.dart';
import 'privacy_consent_screen.dart';

/// 启动引导页：决定进入登录页还是自动登录默认账号。
class BootstrapScreen extends StatefulWidget {
  const BootstrapScreen({super.key});

  @override
  State<BootstrapScreen> createState() => _BootstrapScreenState();
}

class _BootstrapScreenState extends State<BootstrapScreen> {
  /// 临时网络 / 服务器错误：留在本页重试，不把用户送回登录页。
  String? _connectionError;

  /// 默认账号被锁定：停留在本页，避免反复自动尝试登录。
  String? _lockMessage;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    if (mounted) {
      setState(() {
        _connectionError = null;
        _lockMessage = null;
      });
    }

    // 首次启动先展示「可选访问信息收集」说明页（在登录页之前），
    // 用户确认后再进入登录页或主界面。
    if (await TelemetryService.instance.needsConsent()) {
      if (!mounted) return;
      _goto(const PrivacyConsentScreen(), 'Privacy Consent');
      return;
    }
    final List<Account> accounts;
    try {
      accounts = await AccountStore.instance.load();
    } catch (e) {
      AppLog.instance.error(
        '读取账号失败',
        attributes: {'type': e.runtimeType.toString()},
      );
      if (!mounted) return;
      _goto(LoginScreen(initialError: '读取账号失败：$e'), 'Login');
      return;
    }
    if (!mounted) return;
    if (accounts.isEmpty) {
      _goto(const LoginScreen(), 'Login');
      return;
    }
    final defaultAccount = await AccountStore.instance.getDefault();
    if (!mounted) return;
    if (defaultAccount == null) {
      _goto(const LoginScreen(), 'Login');
      return;
    }
    if (!defaultAccount.hasXlfAccount) {
      // 只登录了未来学苑的档案：不需要星立方密码，直接用 token 恢复。
      if (!defaultAccount.canRestoreIcourse) {
        _goto(
          const LoginScreen(
            initialProvider: LoginProvider.icourse,
            initialError: '未来学苑登录已过期，请重新登录',
          ),
          'Login',
        );
        return;
      }
      try {
        final icourse = await _restoreIcourse(defaultAccount);
        final authFailure =
            icourse == null && IcourseClient.instance.lastErrorIsAuth;
        if (authFailure) {
          await AccountStore.instance.clearIcourseToken(
            defaultAccount.username,
          );
        }
        if (!mounted) return;
        final enriched = defaultAccount.copyWith(
          icourseToken: authFailure ? '' : defaultAccount.icourseToken,
          icourseUserId: icourse?.userId.toString(),
          icourseFullName: icourse?.fullName,
          icourseSiteUrl: icourse?.siteUrl,
          icourseUserPictureUrl: icourse?.userPictureUrl,
          icourseConnected: authFailure
              ? false
              : (icourse != null || defaultAccount.icourseConnected),
        );
        await AccountStore.instance.addOrUpdate(enriched);
        if (!mounted) return;
        await enterShell(context, enriched, LoginResult.fromAccount(enriched));
        if (icourse == null) {
          appScaffoldMessengerKey.currentState?.showSnackBar(
            SnackBar(
              content: Text(
                IcourseClient.instance.lastError ?? '未来学苑自动登录失败，请重新登录',
              ),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } on XlfException catch (e) {
        if (!mounted) return;
        _goto(LoginScreen(initialError: e.message), 'Login');
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _connectionError = e.toString();
        });
      }
      return;
    }
    if (defaultAccount.password.isEmpty) {
      // 安全存储不可用或数据被清理，无法自动登录；明确告知用户而不是
      // 用空密码去请求服务器（那样只会得到误导性的「密码错误」）。
      final storageError = AccountStore.instance.consumeLastError();
      _goto(
        LoginScreen(
          initialUsername: defaultAccount.xlfLoginUsername,
          initialError: storageError ?? '无法读取已保存的密码，请重新登录',
        ),
        'Login',
      );
      return;
    }
    try {
      AppLog.instance.debug('使用保存的账号自动登录');
      final result = await XlfClient.instance.login(
        defaultAccount.xlfLoginUsername,
        defaultAccount.password,
        source: LoginSource.auto,
      );
      final icourse = await _restoreIcourse(defaultAccount);
      final hadIcourseToken = defaultAccount.canRestoreIcourse;
      final icourseAuthFailure =
          icourse == null &&
          hadIcourseToken &&
          IcourseClient.instance.lastErrorIsAuth;
      if (icourseAuthFailure) {
        // token 已失效：从安全存储删除，避免每次启动都重试。
        await AccountStore.instance.clearIcourseToken(defaultAccount.username);
      }
      if (!mounted) return;
      final enriched = defaultAccount.copyWith(
        icourseToken: icourseAuthFailure ? '' : defaultAccount.icourseToken,
        icourseUserId: icourse?.userId.toString(),
        icourseFullName: icourse?.fullName,
        icourseSiteUrl: icourse?.siteUrl,
        icourseUserPictureUrl: icourse?.userPictureUrl,
        icourseConnected: icourseAuthFailure
            ? false
            : (icourse != null || defaultAccount.icourseConnected),
      );
      await enterShell(context, enriched, result);
      if (hadIcourseToken && icourse == null) {
        appScaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: Text(
              IcourseClient.instance.lastError ?? '未来学苑自动登录失败，可在账户页重新登录',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } on XlfAccountLockedException catch (e) {
      if (!mounted) return;
      setState(() {
        _lockMessage = e.message;
      });
    } on XlfAuthException catch (e) {
      if (!mounted) return;
      _goto(
        LoginScreen(
          initialUsername: defaultAccount.xlfLoginUsername,
          initialError: e.message,
        ),
        'Login',
      );
    } on XlfException catch (e) {
      if (!mounted) return;
      setState(() {
        _connectionError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _connectionError = e.toString();
      });
    }
  }

  /// 自动恢复 icourse 会话；未绑定或 token 失效时返回 null，不影响星立方登录。
  Future<IcourseProfile?> _restoreIcourse(Account account) async {
    if (!account.canRestoreIcourse) {
      IcourseClient.instance.clearSession();
      return null;
    }
    final startedAt = DateTime.now();
    final profile = await IcourseClient.instance.restoreFromToken(
      account.icourseToken,
    );
    if (profile != null) {
      IcourseTelemetry.sessionRestored(
        durationMs: DateTime.now().difference(startedAt).inMilliseconds,
      );
    } else {
      IcourseTelemetry.sessionRestoreFailed(
        reason: IcourseClient.instance.lastErrorIsAuth ? 'auth' : 'network',
      );
    }
    return profile;
  }

  void _goto(Widget screen, String routeName) {
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => screen,
        settings: RouteSettings(name: routeName),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          // 宽屏下限制提示文字的宽度，保持居中且易读。
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: _buildBody(context, scheme),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, ColorScheme scheme) {
    if (_lockMessage != null) {
      return _status(
        context,
        scheme,
        icon: Icons.lock_outline,
        title: '账号已被锁定',
        message: _lockMessage!,
        action: M3EFilledButton(onPressed: _init, child: const Text('重试')),
        secondary: M3ETextButton(
          onPressed: () => _goto(const LoginScreen(), 'Login'),
          child: const Text('使用其他账号'),
        ),
      );
    }
    if (_connectionError != null) {
      return _status(
        context,
        scheme,
        icon: Icons.cloud_off,
        title: '无法连接服务器',
        message: _connectionError!,
        action: M3EFilledButton(onPressed: _init, child: const Text('重试')),
        secondary: M3ETextButton(
          onPressed: () => _goto(const LoginScreen(), 'Login'),
          child: const Text('使用其他账号'),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.school_outlined, size: 56, color: scheme.primary),
        const SizedBox(height: 24),
        const M3ELoadingIndicator(),
        const SizedBox(height: 16),
        Text(
          'MyXLF',
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _status(
    BuildContext context,
    ColorScheme scheme, {
    required IconData icon,
    required String title,
    required String message,
    required Widget action,
    Widget? secondary,
  }) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 56, color: scheme.onSurfaceVariant),
        const SizedBox(height: 16),
        Text(title, style: textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(
          message,
          textAlign: TextAlign.center,
          style: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 24),
        action,
        if (secondary != null) ...[const SizedBox(height: 8), secondary],
      ],
    );
  }
}
