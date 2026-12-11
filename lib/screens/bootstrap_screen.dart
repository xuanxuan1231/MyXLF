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
import '../services/xlf_telemetry.dart';
import '../widgets/session_recovery.dart';
import '../widgets/xlf_login_choice_dialog.dart';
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
  XlfAccountLockedException? _lockError;
  String? _lockedUsername;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    if (mounted) {
      setState(() {
        _connectionError = null;
        _lockError = null;
        _lockedUsername = null;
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
          icoursePrivateToken: authFailure
              ? ''
              : defaultAccount.icoursePrivateToken,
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
      final needsIdentityConfirmation = !defaultAccount.xlfIdentityConfirmed;
      LoginResult result;
      try {
        result = await XlfClient.instance.login(
          defaultAccount.xlfLoginUsername,
          defaultAccount.password,
          source: LoginSource.auto,
          // 同名账号可能对应多个学籍，必须回到档案保存的那一个。
          preferredUserId: defaultAccount.userId,
          preferredSchoolId: defaultAccount.schoolId,
          // 旧版本档案升级后第一次使用：即使存有 userId，也要求用户从平台
          // 返回的多个学籍中确认一次，修复可能被旧 bug 写错的学籍。
          forceIdentitySelection: needsIdentityConfirmation,
          // 强制确认学籍时，本次登录结果本来就要被用户覆盖，不做身份校验。
          expectedUserId: needsIdentityConfirmation
              ? null
              : defaultAccount.userId,
        );
      } on XlfAccountSelectionRequiredException catch (e) {
        // 从旧版本升级：档案没有稳定的用户 ID，或保存的 ID 已不在平台
        // 返回结果中。用已保存的密码取出全部学籍，让用户确认一次，
        // 选择会通过 enterShell 写回档案，下次启动不再询问。
        if (!mounted) return;
        final chosen = await showXlfIdentitySelection(
          context,
          e,
          source: LoginSource.auto.value,
          forced: needsIdentityConfirmation,
          title: e.preferredUserIdMissing ? '确认要使用的账号' : '选择要登录的账号',
          message: e.preferredUserIdMissing
              ? '档案原来的学籍已不在平台返回结果中，请确认要使用哪一个：'
              : '这个账号对应多个学籍，请选择要使用的一个：',
        );
        if (chosen == null || !mounted) {
          _goto(
            LoginScreen(
              initialUsername: defaultAccount.xlfLoginUsername,
              initialError: '请选择要使用的学籍后再登录',
            ),
            'Login',
          );
          return;
        }
        result = await XlfClient.instance.login(
          defaultAccount.xlfLoginUsername,
          defaultAccount.password,
          source: LoginSource.auto,
          selection: chosen,
        );
      }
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
        icoursePrivateToken: icourseAuthFailure
            ? ''
            : defaultAccount.icoursePrivateToken,
        icourseUserId: icourse?.userId.toString(),
        icourseFullName: icourse?.fullName,
        icourseSiteUrl: icourse?.siteUrl,
        icourseUserPictureUrl: icourse?.userPictureUrl,
        icourseConnected: icourseAuthFailure
            ? false
            : (icourse != null || defaultAccount.icourseConnected),
        // 本次登录已经确定了唯一学籍（用户选过或平台只返回一个），
        // 之后启动不再重复迁移确认。
        xlfIdentityConfirmed: true,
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
        _lockError = e;
        _lockedUsername = defaultAccount.xlfLoginUsername;
      });
      await _showLockDialog(e);
    } on XlfUnlockSucceededException catch (e) {
      if (!mounted) return;
      _goto(
        LoginScreen(
          initialUsername: defaultAccount.xlfLoginUsername,
          initialError: e.message,
        ),
        'Login',
      );
    } on XlfAuthException catch (e) {
      if (!mounted) return;
      _goto(
        LoginScreen(
          initialUsername: defaultAccount.xlfLoginUsername,
          initialError: e.message,
        ),
        'Login',
      );
    } on XlfIdentityMismatchException catch (e) {
      await XlfClient.instance.clearSession();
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

  /// 展示锁定提示；用户解锁或到点后自动重试默认账号登录。
  Future<void> _showLockDialog(XlfAccountLockedException error) async {
    final action = await showAccountLockedDialog(
      error.message,
      autoUnlockAt: error.autoUnlockAt,
      lockDuration: error.lockDuration,
      username: _lockedUsername,
      source: LoginSource.auto,
    );
    if (!mounted || action == AccountLockedAction.dismissed) return;
    if (action == AccountLockedAction.retry) {
      XlfTelemetry.lockRetry(source: LoginSource.auto.value);
    }
    await _init();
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
      privateToken: account.icoursePrivateToken,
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
    final lockError = _lockError;
    if (lockError != null) {
      return _status(
        context,
        scheme,
        icon: Icons.lock_outline,
        title: '账号已被锁定',
        message: lockError.message,
        extra: lockError.autoUnlockAt == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: 16),
                child: AutoUnlockCountdown(
                  autoUnlockAt: lockError.autoUnlockAt!,
                  lockDuration: lockError.lockDuration,
                ),
              ),
        action: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            M3EFilledButton(onPressed: _init, child: const Text('重试')),
            if ((_lockedUsername?.trim() ?? '').isNotEmpty) ...[
              const SizedBox(height: 8),
              M3EOutlinedButton(
                onPressed: () => _showLockDialog(lockError),
                child: const Text('输入解锁码'),
              ),
            ],
          ],
        ),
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
    Widget? extra,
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
        if (extra != null) extra,
        const SizedBox(height: 24),
        action,
        if (secondary != null) ...[const SizedBox(height: 8), secondary],
      ],
    );
  }
}
