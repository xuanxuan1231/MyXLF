import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../models/models.dart';
import '../services/account_store.dart';
import '../services/developer_options.dart';
import '../services/icourse_client.dart';
import '../services/icourse_telemetry.dart';
import '../services/raw_capture.dart';
import '../services/xlf_client.dart';
import '../theme/responsive.dart';
import '../widgets/app_top_bar.dart';
import '../widgets/beta_notice.dart';
import 'about_screen.dart';
import 'account_management_screen.dart';
import 'developer_options_screen.dart';
import 'enhancement_settings_screen.dart';
import 'icourse_web_login_screen.dart';
import 'login_history_screen.dart';
import 'login_screen.dart';
import 'privacy_settings_screen.dart';
import 'support_screen.dart';

/// 账户页（底部导航第二个 Tab）。
class AccountScreen extends StatelessWidget {
  const AccountScreen({
    super.key,
    required this.account,
    required this.loginResult,
    required this.onSwitchAccount,
    required this.onDefaultChanged,
    this.onAccountUpdated,
  });

  final Account account;
  final LoginResult loginResult;
  final void Function(Account, LoginResult) onSwitchAccount;
  final void Function(String username) onDefaultChanged;

  /// 绑定 / 解绑 icourse 后把最新账号同步给主界面。
  final void Function(Account account)? onAccountUpdated;

  /// 账户卡片内的操作按钮使用紧凑高度，避免撑高整张卡片。
  static const M3EButtonDecoration _compactActionDecoration =
      M3EButtonDecoration(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: Size(0, 30),
        padding: EdgeInsets.symmetric(horizontal: 10),
      );

  Future<void> _openManagement(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AccountManagementScreen(
          onSwitchAccount: onSwitchAccount,
          onDefaultChanged: onDefaultChanged,
          onAccountUpdated: onAccountUpdated,
          currentUsername: account.username,
        ),
        settings: const RouteSettings(name: 'Account Management'),
      ),
    );
  }

  Future<void> _openIcourse(BuildContext context) async {
    IcourseTelemetry.bindScreenOpened('account');
    final wasBound = account.hasIcourseAccount;
    final result = await Navigator.of(context).push<IcourseLoginResult>(
      MaterialPageRoute(
        builder: (_) =>
            IcourseWebLoginScreen(account: account, forceLogin: wasBound),
        settings: const RouteSettings(name: 'Icourse Login'),
      ),
    );
    if (!context.mounted) return;
    final updated = result?.account;
    if (updated == null) return;
    if (updated.username != account.username) {
      // 登录的是另一个已绑定未来学苑的档案：直接进入那个档案。
      onSwitchAccount(updated, LoginResult.fromAccount(updated));
      return;
    }
    onAccountUpdated?.call(updated);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(wasBound ? '未来学苑登录状态已更新' : '未来学苑账号已绑定'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _openXlfLogin(BuildContext context) async {
    if (account.hasXlfAccount) return;
    final updated = await Navigator.of(context).push<Account>(
      MaterialPageRoute(
        builder: (_) => LoginScreen(bindToAccount: account),
        settings: const RouteSettings(name: 'Bind Xlf'),
      ),
    );
    if (!context.mounted) return;
    if (updated != null) {
      onAccountUpdated?.call(updated);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('星立方账号已绑定'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } else {
      // 用户取消补充绑定：清掉本次试登录的星立方会话，避免当前档案
      // 在刷新时误用这份未绑定到档案的登录状态。
      await XlfClient.instance.clearSession();
    }
  }

  Future<void> _unbindXlf(BuildContext context) async {
    if (!account.hasXlfAccount) return;
    if (!account.hasIcourseAccount) {
      _showLastSourceHint(context);
      return;
    }
    final confirmed = await _confirmUnbind(
      context,
      provider: '星立方',
      identity: account.xlfLoginUsername,
    );
    if (confirmed != true || !context.mounted) return;
    final updated = await AccountStore.instance.unbindXlf(account.username);
    if (!context.mounted) return;
    if (updated == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AccountStore.instance.consumeLastError() ?? '解绑失败，请稍后重试',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    await XlfClient.instance.clearSession();
    RawCaptureStore.instance.clear();
    onAccountUpdated?.call(updated);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('已解绑星立方账号'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _unbindIcourse(BuildContext context) async {
    if (!account.hasIcourseAccount) return;
    if (!account.hasXlfAccount) {
      _showLastSourceHint(context);
      return;
    }
    final confirmed = await _confirmUnbind(
      context,
      provider: '未来学苑',
      identity: account.icourseDisplayName,
    );
    if (confirmed != true || !context.mounted) return;
    final updated = await AccountStore.instance.clearIcourse(account.username);
    if (!context.mounted) return;
    if (updated == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AccountStore.instance.consumeLastError() ?? '解绑失败，请稍后重试',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    IcourseClient.instance.clearSession();
    onAccountUpdated?.call(updated);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('已解绑未来学苑账号'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _showLastSourceHint(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('每个档案至少需要保留一个账号，请先绑定另一个数据源'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<bool?> _confirmUnbind(
    BuildContext context, {
    required String provider,
    required String identity,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.link_off),
        title: Text('解绑$provider账号？'),
        content: Text(
          '档案「${account.displayName}」将解除与「$identity」的绑定，'
          '已保存的登录凭据会被删除。',
        ),
        actions: [
          M3ETextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          M3EFilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('解绑'),
          ),
        ],
      ),
    );
  }

  Future<void> _openAbout(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const AboutScreen(),
        settings: const RouteSettings(name: 'About'),
      ),
    );
  }

  Future<void> _openDeveloperOptions(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const DeveloperOptionsScreen(),
        settings: const RouteSettings(name: 'Developer Options'),
      ),
    );
  }

  Future<void> _openPrivacy(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const PrivacySettingsScreen(),
        settings: const RouteSettings(name: 'Privacy Settings'),
      ),
    );
  }

  Future<void> _openEnhancements(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const EnhancementSettingsScreen(),
        settings: const RouteSettings(name: 'Enhancement Settings'),
      ),
    );
  }

  Future<void> _openHistory(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const LoginHistoryScreen(),
        settings: const RouteSettings(name: 'Login History'),
      ),
    );
  }

  Future<void> _openSupport(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const SupportScreen(),
        settings: const RouteSettings(name: 'Support'),
      ),
    );
  }

  Future<void> _logout(BuildContext context) async {
    await XlfClient.instance.clearSession();
    IcourseClient.instance.clearSession();
    // 原始响应可能包含上一账号的成绩与个人信息，退出时立即清空。
    RawCaptureStore.instance.clear();
    if (!context.mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => const LoginScreen(),
        settings: const RouteSettings(name: 'Login'),
      ),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final schoolName = account.schoolName ?? '';
    final className = account.className ?? '';
    final xlfUserId = account.userId ?? '';
    final xlfSchoolLine = [
      schoolName,
      className,
    ].where((value) => value.trim().isNotEmpty).join(' · ');

    // 星立方与未来学苑各自使用当前的主展示样式：
    // 头像 + 名称 + 资料行，绑定按钮直接放在对应卡片里。
    final xlfCard = _sourceCardContent(
      context,
      scheme,
      name: account.hasXlfAccount ? account.xlfLoginUsername : '星立方',
      subtitle: account.hasXlfAccount ? xlfSchoolLine : '绑定后可查看考试、成绩与趋势分析',
      avatar: _sourceAvatar(
        context,
        scheme,
        icon: Icons.school_outlined,
        name: account.hasXlfAccount ? account.xlfLoginUsername : null,
      ),
      status: _SourceStatus(
        label: account.hasXlfAccount ? '已连接星立方' : '未绑定',
        ok: account.hasXlfAccount,
      ),
      details: account.hasXlfAccount
          ? [
              _infoRow(context, '用户 ID', xlfUserId),
              if (account.lastLoginAt != null)
                _infoRow(
                  context,
                  '上次登录',
                  DateFormat('yyyy/MM/dd HH:mm').format(
                    DateTime.fromMillisecondsSinceEpoch(account.lastLoginAt!),
                  ),
                ),
            ]
          : const <Widget>[],
      action: account.hasXlfAccount
          ? Wrap(
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                M3ETextButton.icon(
                  onPressed: () => _openHistory(context),
                  size: M3EButtonSize.xs,
                  decoration: _compactActionDecoration,
                  icon: const Icon(Icons.history, size: 18),
                  label: const Text('登录历史'),
                ),
                M3ETextButton(
                  onPressed: () => _unbindXlf(context),
                  size: M3EButtonSize.xs,
                  decoration: _compactActionDecoration,
                  child: Text('解绑', style: TextStyle(color: scheme.error)),
                ),
              ],
            )
          : M3EFilledButton.tonal(
              onPressed: () => _openXlfLogin(context),
              size: M3EButtonSize.xs,
              decoration: _compactActionDecoration,
              child: const Text('绑定星立方'),
            ),
    );

    final icourseCard = _sourceCardContent(
      context,
      scheme,
      name: account.hasIcourseAccount ? account.icourseDisplayName : '未来学苑',
      subtitle: !account.hasIcourseAccount
          ? '绑定后可查看课程成绩、测验与逐题作答'
          : account.icourseConnected
          ? ''
          : '登录状态已失效，需要重新登录',
      avatar: _sourceAvatar(
        context,
        scheme,
        icon: Icons.auto_stories_outlined,
        name: account.hasIcourseAccount ? account.icourseDisplayName : null,
        background: scheme.tertiaryContainer,
        foreground: scheme.onTertiaryContainer,
      ),
      beta: true,
      status: _SourceStatus(
        label: !account.hasIcourseAccount
            ? '未绑定'
            : account.icourseConnected
            ? '已连接未来学苑'
            : '需重新登录',
        ok: account.hasIcourseAccount && account.icourseConnected,
        activeBackground: scheme.tertiaryContainer,
        activeForeground: scheme.onTertiaryContainer,
      ),
      details: account.hasIcourseAccount
          ? [_infoRow(context, '用户 ID', account.icourseUserId ?? '')]
          : const <Widget>[],
      action: account.hasIcourseAccount
          ? Wrap(
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                M3ETextButton(
                  onPressed: () => _openIcourse(context),
                  size: M3EButtonSize.xs,
                  decoration: _compactActionDecoration,
                  child: const Text('重新登录'),
                ),
                M3ETextButton(
                  onPressed: () => _unbindIcourse(context),
                  size: M3EButtonSize.xs,
                  decoration: _compactActionDecoration,
                  child: Text('解绑', style: TextStyle(color: scheme.error)),
                ),
              ],
            )
          : M3EFilledButton.tonal(
              onPressed: () => _openIcourse(context),
              size: M3EButtonSize.xs,
              decoration: _compactActionDecoration,
              child: const Text('绑定未来学苑'),
            ),
    );

    // 一个学生档案同时展示星立方与未来学苑两套账号，
    // 两者各自独立成卡片，避免绑定状态互相混淆。
    final sourceSection = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [xlfCard, const SizedBox(height: 8), icourseCard],
    );

    final accountSection = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionLabel('账号'),
        M3ESegmentedList(
          itemCount: 1,
          outerRadius: 24,
          padding: EdgeInsets.zero,
          onTap: (_) => _openManagement(context),
          itemBuilder: (_, __) => _settingsTile(
            scheme,
            icon: Icons.manage_accounts_outlined,
            title: '账户管理',
            subtitle: '管理已保存的账号与默认账号',
          ),
        ),
      ],
    );

    final appSection = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionLabel('应用'),
        M3ESegmentedList(
          itemCount: 4,
          outerRadius: 24,
          padding: EdgeInsets.zero,
          onTap: (i) {
            switch (i) {
              case 0:
                _openEnhancements(context);
              case 1:
                _openSupport(context);
              case 2:
                _openAbout(context);
              default:
                _openPrivacy(context);
            }
          },
          itemBuilder: (_, i) {
            switch (i) {
              case 0:
                return _settingsTile(
                  scheme,
                  icon: Icons.auto_awesome,
                  title: '增强功能',
                  subtitle: '管理默认开启的数据修正功能',
                );
              case 1:
                return _settingsTile(
                  scheme,
                  icon: Icons.support_agent,
                  title: '帮助与反馈',
                  subtitle: '提交工单、查看回复与诊断日志',
                );
              case 2:
                return _settingsTile(
                  scheme,
                  icon: Icons.info_outline,
                  title: '关于',
                  subtitle: '版本信息、项目主页与更新检查',
                );
              default:
                return _settingsTile(
                  scheme,
                  icon: Icons.privacy_tip_outlined,
                  title: '隐私与遥测',
                  subtitle: '匿名使用数据与隐私选项',
                );
            }
          },
        ),
      ],
    );

    // 开发者选项默认隐藏，只有在「关于」页完成隐藏手势后才显示。
    final developerSection = ListenableBuilder(
      listenable: DeveloperOptions.instance,
      builder: (context, _) {
        if (!DeveloperOptions.instance.enabled) {
          return const SizedBox.shrink();
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 24),
            const _SectionLabel('开发者'),
            M3ESegmentedList(
              itemCount: 1,
              outerRadius: 24,
              padding: EdgeInsets.zero,
              onTap: (_) => _openDeveloperOptions(context),
              itemBuilder: (_, __) => _settingsTile(
                scheme,
                icon: Icons.developer_mode,
                title: '开发者选项',
                subtitle: '导入 HTML 报告预览与诊断工具',
              ),
            ),
          ],
        );
      },
    );

    // 退出登录：破坏性操作单独成组，避免误触。
    final logoutSection = M3ESegmentedList(
      itemCount: 1,
      outerRadius: 24,
      padding: EdgeInsets.zero,
      onTap: (_) => _logout(context),
      itemBuilder: (_, __) => _settingsTile(
        scheme,
        icon: Icons.logout,
        title: '退出登录',
        subtitle: '退出当前账号并返回登录页',
        destructive: true,
        showChevron: false,
      ),
    );

    final settings = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        accountSection,
        const SizedBox(height: 24),
        appSection,
        developerSection,
        const SizedBox(height: 24),
        logoutSection,
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        // 宽屏：左侧固定展示两个数据源，右侧设置分组纵向排列。
        final twoPane = constraints.maxWidth >= AppBreakpoints.twoPane;
        final content = twoPane
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 5, child: sourceSection),
                  const SizedBox(width: 24),
                  Expanded(flex: 6, child: settings),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [sourceSection, const SizedBox(height: 24), settings],
              );

        return Scaffold(
          body: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              const AppTopBar(title: '账户'),
              SliverPadding(
                padding: centeredPadding(
                  constraints.maxWidth,
                  maxWidth: twoPane
                      ? AppLayout.twoPaneMaxWidth
                      : AppLayout.contentMaxWidth,
                  padding: EdgeInsets.fromLTRB(
                    16,
                    12,
                    16,
                    32 + context.floatingNavigationClearance,
                  ),
                ),
                sliver: SliverToBoxAdapter(child: content),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 新版 Android 设置样式的分组条目：圆形图标底色 + 标题 + 说明 + 箭头。
  Widget _settingsTile(
    ColorScheme scheme, {
    required IconData icon,
    required String title,
    String? subtitle,
    bool destructive = false,
    bool showChevron = true,
  }) {
    final background = destructive
        ? scheme.errorContainer
        : scheme.secondaryContainer;
    final foreground = destructive
        ? scheme.onErrorContainer
        : scheme.onSecondaryContainer;
    return M3EListItem(
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(shape: BoxShape.circle, color: background),
        child: Icon(icon, size: 20, color: foreground),
      ),
      headline: Text(
        title,
        style: destructive ? TextStyle(color: scheme.error) : null,
      ),
      supportingText: subtitle == null ? null : Text(subtitle),
      trailing: showChevron
          ? Icon(Icons.chevron_right, size: 20, color: scheme.onSurfaceVariant)
          : null,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      leadingSpacing: 16,
    );
  }

  /// 数据源卡片内容：与账户页其他分组保持一致的紧凑样式。
  Widget _sourceCardContent(
    BuildContext context,
    ColorScheme scheme, {
    required String name,
    required String subtitle,
    required Widget avatar,
    required Widget status,
    required List<Widget> details,
    Widget? action,
    bool beta = false,
  }) {
    final textTheme = Theme.of(context).textTheme;
    return M3ESegmentedList(
      itemCount: 1,
      outerRadius: 20,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      itemBuilder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              avatar,
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleMedium,
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  status,
                  if (beta) ...[
                    const SizedBox(height: 2),
                    const BetaTag(compact: true),
                  ],
                ],
              ),
            ],
          ),
          if (details.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 14,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: details,
            ),
          ],
          if (action != null) ...[
            const SizedBox(height: 4),
            // 操作按钮统一靠右，与右上角的状态标签对齐。
            Align(alignment: Alignment.centerRight, child: action),
          ],
        ],
      ),
    );
  }

  /// 数据源头像：已绑定时显示姓名首字，未绑定时显示数据源图标。
  Widget _sourceAvatar(
    BuildContext context,
    ColorScheme scheme, {
    required IconData icon,
    required String? name,
    Color? background,
    Color? foreground,
  }) {
    final bound = name != null && name.trim().isNotEmpty;
    return CircleAvatar(
      radius: 22,
      backgroundColor: bound
          ? (background ?? scheme.primaryContainer)
          : scheme.surfaceContainerHighest,
      foregroundColor: bound
          ? (foreground ?? scheme.onPrimaryContainer)
          : scheme.onSurfaceVariant,
      child: bound
          ? Text(name[0], style: Theme.of(context).textTheme.titleMedium)
          : Icon(icon, size: 20),
    );
  }

  Widget _infoRow(BuildContext context, String label, String value) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label ',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          TextSpan(
            text: value.isEmpty ? '—' : value,
            style: textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// 设置分组标题：与新版 Android 设置的 section header 对齐。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: scheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 数据源连接状态标签。
class _SourceStatus extends StatelessWidget {
  const _SourceStatus({
    required this.label,
    required this.ok,
    this.activeBackground,
    this.activeForeground,
  });

  final String label;
  final bool ok;
  final Color? activeBackground;
  final Color? activeForeground;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final background = ok
        ? (activeBackground ?? scheme.secondaryContainer)
        : scheme.surfaceContainerHighest;
    final foreground = ok
        ? (activeForeground ?? scheme.onSecondaryContainer)
        : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: textTheme.labelSmall?.copyWith(
          color: foreground,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
