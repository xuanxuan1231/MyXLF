import 'package:flutter/services.dart' show TextInput;
import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../models/models.dart';
import '../services/account_store.dart';
import '../services/icourse_client.dart';
import '../services/profile_login.dart';
import '../services/xlf_client.dart';
import '../services/xlf_telemetry.dart';
import '../theme/responsive.dart';
import '../widgets/account_conflict_dialog.dart';
import '../widgets/app_top_bar.dart';
import '../widgets/beta_notice.dart';
import '../widgets/session_recovery.dart';
import '../widgets/xlf_login_choice_dialog.dart';
import 'developer_options_screen.dart';
import 'icourse_web_login_screen.dart';
import 'main_shell.dart';
import 'profile_binding_screen.dart';

/// 登录页（添加新账号或首次进入）。
///
/// 初始化阶段可以只登录星立方或未来学苑之一；登录成功后再选择把凭据
/// 绑定到已有档案，或创建一个新档案。
class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    this.initialError,
    this.initialUsername,
    this.initialProvider = LoginProvider.xlf,
    this.bindToAccount,
  });

  /// 进入登录页时展示的错误信息（如自动登录失败）。
  final String? initialError;

  /// 预填的用户名（自动登录失败后方便直接重试）。
  final String? initialUsername;

  /// 默认选中的数据源。
  final LoginProvider initialProvider;

  /// 指定档案时，登录成功后直接绑定到该档案，不再弹出档案选择页。
  ///
  /// 用于「只登录未来学苑」的档案在账户页补充绑定星立方。
  final Account? bindToAccount;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscure = true;
  bool _submitting = false;
  late LoginProvider _provider = widget.bindToAccount == null
      ? widget.initialProvider
      : LoginProvider.xlf;

  @override
  void initState() {
    super.initState();
    final initialUsername = widget.initialUsername?.trim() ?? '';
    if (initialUsername.isNotEmpty) {
      _usernameController.text = initialUsername;
    }
    if (widget.initialError != null && widget.initialError!.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(widget.initialError!),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submitXlf() async {
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    if (username.isEmpty || password.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请输入用户名和密码')));
      return;
    }

    setState(() => _submitting = true);
    try {
      final result = await _loginXlf(username, password);
      if (result == null || !mounted) return;
      // 通知系统本次输入已完成，允许密码管理器（如 HyperOS 密码管家）弹出“保存密码”提示。
      TextInput.finishAutofillContext();
      await _resolve(
        PendingProfileLogin.xlf(
          xlfUsername: username,
          xlfPassword: password,
          xlfResult: result,
        ),
        result,
      );
    } on XlfUnlockSucceededException catch (e) {
      if (!mounted) return;
      // 用户按平台提示把解锁码填进了密码框：锁定已解除，但不能把它当密码
      // 继续登录，也不能让密码管理器把它保存下来。
      _passwordController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), behavior: SnackBarBehavior.floating),
      );
    } on XlfAccountLockedException catch (e) {
      if (!mounted) return;
      final action = await showAccountLockedDialog(
        e.message,
        autoUnlockAt: e.autoUnlockAt,
        lockDuration: e.lockDuration,
        username: username,
        source: LoginSource.manual,
      );
      if (!mounted) return;
      if (action != AccountLockedAction.dismissed) {
        if (action == AccountLockedAction.retry) {
          XlfTelemetry.lockRetry(source: LoginSource.manual.value);
        }
        // 解锁 / 到点后直接用刚才输入的密码重试，用户不需要再点一次登录。
        _submitting = false;
        await _submitXlf();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e is XlfException ? e.message : e.toString()),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// 登录星立方；同名账号对应多个学籍时让用户选择后再继续。
  ///
  /// 返回 null 表示用户取消了学籍选择。
  Future<LoginResult?> _loginXlf(String username, String password) async {
    try {
      return await XlfClient.instance.login(username, password);
    } on XlfAccountSelectionRequiredException catch (e) {
      if (!mounted) return null;
      final chosen = await showXlfIdentitySelection(
        context,
        e,
        source: LoginSource.manual.value,
        forced: false,
      );
      if (chosen == null || !mounted) return null;
      return XlfClient.instance.login(username, password, selection: chosen);
    }
  }

  Future<void> _loginIcourse() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final result = await Navigator.of(context).push<IcourseLoginResult>(
        MaterialPageRoute(
          builder: (_) => const IcourseWebLoginScreen(),
          settings: const RouteSettings(name: 'Icourse Login'),
        ),
      );
      if (result == null || !mounted) return;
      await _resolve(
        PendingProfileLogin.icourse(
          icourseToken: result.token,
          icoursePrivateToken: result.privateToken,
          icourseProfile: result.profile,
        ),
        null,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('登录未来学苑失败：$e'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// 把一次登录结果落到档案上，然后进入主界面。
  Future<void> _resolve(
    PendingProfileLogin login,
    LoginResult? xlfResult,
  ) async {
    final target = widget.bindToAccount;
    if (target != null) {
      final updated = await bindLoginToProfile(login, target);
      if (!mounted) return;
      if (updated == null) {
        final conflict = AccountStore.instance.consumeBindingConflict();
        if (conflict != null) {
          final action = await showAccountConflictDialog(
            context,
            existing: conflict,
            providerLabel: login.provider.label,
          );
          if (!mounted) return;
          if (action == AccountConflictAction.enterExisting) {
            final rebound = await bindLoginToProfile(login, conflict);
            if (rebound == null) {
              throw Exception(
                AccountStore.instance.consumeLastError() ?? '保存登录信息失败',
              );
            }
            final activated = await activateProfileSessions(rebound);
            if (!mounted) return;
            await enterShell(
              context,
              activated,
              LoginResult.fromAccount(activated),
            );
            return;
          }
          if (action == AccountConflictAction.reloginOther) {
            await XlfClient.instance.clearSession();
            _usernameController.clear();
            _passwordController.clear();
            return;
          }
          return;
        }
        throw Exception(AccountStore.instance.consumeLastError() ?? '保存登录信息失败');
      }
      final activated = await activateProfileSessions(updated);
      if (!mounted) return;
      // 从账户页补充绑定数据源时，返回更新后的档案让调用方原地刷新，
      // 不重建整个主界面。
      Navigator.of(context).pop(activated);
      return;
    }

    final accounts = await AccountStore.instance.load();
    if (!mounted) return;

    Account? account;
    if (accounts.isEmpty) {
      account = await createProfileFromLogin(login);
      account = await activateProfileSessions(account);
    } else {
      account = await Navigator.of(context).push<Account>(
        MaterialPageRoute(
          builder: (_) =>
              ProfileBindingScreen(login: login, accounts: accounts),
          settings: const RouteSettings(name: 'Profile Binding'),
        ),
      );
      if (account == null) {
        // 用户在档案选择页返回：本次登录没有落到任何档案上。
        // 清掉刚建立的会话，避免主界面上的旧档案沿用另一个账号的会话。
        await XlfClient.instance.clearSession();
        IcourseClient.instance.clearSession();
        return;
      }
      if (!mounted) return;
    }
    if (!mounted) return;
    await enterShell(
      context,
      account,
      xlfResult ?? LoginResult.fromAccount(account),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          AppTopBar(
            title: widget.bindToAccount == null ? '登录' : '绑定星立方',
            compact: true,
            leading: Navigator.of(context).canPop() ? const BackButton() : null,
          ),
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: centeredPadding(
                MediaQuery.sizeOf(context).width,
                maxWidth: AppLayout.contentMaxWidth,
                padding: EdgeInsets.fromLTRB(
                  24,
                  24,
                  24,
                  24 + context.floatingNavigationClearance,
                ),
              ),
              child: Center(
                // AutofillGroup 是 Android / iOS 自动填充的前提，缺少它时系统
                // 不会把这两个输入框视为同一组账号密码，也不会触发填充与保存提示。
                child: ConstrainedBox(
                  // 桌面端表单保持在可读宽度内，避免输入框被拉满整个窗口。
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: AutofillGroup(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            // 隐藏的开发者选项入口：连续点按图标 7 次。
                            onTap: () => handleDeveloperUnlockTap(context),
                            child: Image.asset(
                              Theme.of(context).brightness == Brightness.dark
                                  ? 'assets/images/logo_dark.png'
                                  : 'assets/images/logo_light.png',
                              width: 96,
                              height: 96,
                              semanticLabel: 'MyXLF',
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'MyXLF',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '学生成绩分析报告',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 24),
                        if (widget.bindToAccount != null)
                          _buildBindingHint(context, scheme)
                        else
                          _buildProviderSelector(context, scheme),
                        const SizedBox(height: 20),
                        if (_provider == LoginProvider.xlf) ...[
                          TextField(
                            controller: _usernameController,
                            autofillHints: const [AutofillHints.username],
                            textInputAction: TextInputAction.next,
                            // 桌面端进入登录页后直接聚焦用户名，省去一次点击。
                            autofocus: context.isDesktopPlatform,
                            decoration: const InputDecoration(
                              labelText: '用户名',
                              hintText: '学生姓名或手机号',
                              prefixIcon: Icon(Icons.person_outline),
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _passwordController,
                            obscureText: _obscure,
                            autofillHints: const [AutofillHints.password],
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => _submitXlf(),
                            decoration: InputDecoration(
                              labelText: '密码',
                              prefixIcon: const Icon(Icons.lock_outline),
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                icon: Icon(
                                  _obscure
                                      ? Icons.visibility_off
                                      : Icons.visibility,
                                ),
                                onPressed: () =>
                                    setState(() => _obscure = !_obscure),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '登录后可以选择绑定到已有档案，或新建档案。',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 24),
                          M3EFilledButton(
                            onPressed: _submitting ? null : _submitXlf,
                            size: M3EButtonSize.md,
                            child: _submitting
                                ? const M3ECircularProgressIndicator(
                                    size: 20,
                                    strokeWidth: 2,
                                  )
                                : const Text('登录星立方'),
                          ),
                        ] else ...[
                          _buildIcoursePanel(context, scheme),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProviderSelector(BuildContext context, ColorScheme scheme) {
    const providers = LoginProvider.values;
    return M3ESegmentedRow(
      outerRadius: 20,
      innerRadius: 4,
      gap: 2,
      padding: EdgeInsets.zero,
      selectedColor: scheme.primaryContainer,
      selectedRadius: 16,
      isSelected: (index) => providers[index] == _provider,
      onTap: (index) {
        if (_submitting) return;
        setState(() => _provider = providers[index]);
      },
      children: [
        for (final provider in providers)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  provider == LoginProvider.xlf
                      ? Icons.school_outlined
                      : Icons.auto_stories_outlined,
                  size: 18,
                  color: provider == _provider
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  provider.label,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: provider == _provider
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (provider == LoginProvider.icourse) ...[
                  const SizedBox(width: 4),
                  const BetaTag(compact: true),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildBindingHint(BuildContext context, ColorScheme scheme) {
    final account = widget.bindToAccount!;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(Icons.link, color: scheme.onSecondaryContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '登录成功后会把星立方账号绑定到档案「${account.displayName}」。',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIcoursePanel(BuildContext context, ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: scheme.tertiaryContainer.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.auto_stories_outlined,
                    color: scheme.onTertiaryContainer,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '未来学苑',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: scheme.onTertiaryContainer,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '使用门户账号或 Moodle 账号登录未来学苑，查看课程成绩、测验与逐题作答。'
                '登录后可以选择绑定到已有档案，或新建一个只包含未来学苑的档案。',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onTertiaryContainer,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const BetaNoticeBanner(message: '未来学苑为 Beta 功能，登录流程、课程成绩与逐题回顾可能调整。'),
        const SizedBox(height: 20),
        M3EFilledButton(
          onPressed: _submitting ? null : _loginIcourse,
          size: M3EButtonSize.md,
          child: _submitting
              ? const M3ECircularProgressIndicator(size: 20, strokeWidth: 2)
              : const Text('登录未来学苑'),
        ),
        const SizedBox(height: 8),
        Text(
          '桌面端会打开独立的登录窗口；网页版暂不支持应用内登录。',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
