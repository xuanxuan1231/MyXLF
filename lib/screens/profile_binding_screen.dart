import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../models/models.dart';
import '../services/account_store.dart';
import '../services/profile_login.dart';
import '../theme/responsive.dart';
import '../widgets/account_conflict_dialog.dart';
import '../widgets/app_top_bar.dart';

/// 登录成功后选择档案：绑定到已有档案，或新建一个档案。
///
/// 已有档案会展示姓名、学校 / 班级、两个数据源的绑定情况与最近登录时间，
/// 并把智能推荐的结果放在最前面。
class ProfileBindingScreen extends StatefulWidget {
  const ProfileBindingScreen({
    super.key,
    required this.login,
    required this.accounts,
  });

  final PendingProfileLogin login;
  final List<Account> accounts;

  @override
  State<ProfileBindingScreen> createState() => _ProfileBindingScreenState();
}

class _ProfileBindingScreenState extends State<ProfileBindingScreen> {
  late final ProfileRecommendation _recommendation = recommendProfile(
    widget.login,
    widget.accounts,
  );
  String? _selectedUsername;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final recommended = _recommendation.account;
    if (recommended != null) {
      _selectedUsername = recommended.username;
    } else if (widget.accounts.length == 1) {
      _selectedUsername = widget.accounts.first.username;
    }
  }

  Account? get _selected {
    final username = _selectedUsername;
    if (username == null) return null;
    for (final account in widget.accounts) {
      if (account.username == username) return account;
    }
    return null;
  }

  Future<void> _bindSelected() async {
    final profile = _selected;
    if (profile == null || _submitting) return;
    if (_hasDifferentBinding(profile)) {
      final confirmed = await _confirmReplace(profile);
      if (confirmed != true) return;
    }
    await _run(() => bindLoginToProfile(widget.login, profile));
  }

  Future<void> _createNew() async {
    if (_submitting) return;
    final conflict = _exactExistingProfile();
    if (conflict != null) {
      await _handleConflict(conflict);
      return;
    }
    await _run(() => createProfileFromLogin(widget.login));
  }

  Future<void> _run(Future<Account?> Function() action) async {
    setState(() => _submitting = true);
    final scaffold = ScaffoldMessenger.of(context);
    try {
      final account = await action();
      if (account == null) {
        final conflict = AccountStore.instance.consumeBindingConflict();
        if (!mounted) return;
        setState(() => _submitting = false);
        if (conflict != null) {
          await _handleConflict(conflict);
          return;
        }
        scaffold.showSnackBar(
          SnackBar(
            content: Text('保存档案失败，请稍后重试'),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }
      final activated = await activateProfileSessions(account);
      if (!mounted) return;
      Navigator.of(context).pop(activated);
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      scaffold.showSnackBar(
        SnackBar(
          content: Text('保存档案失败：$e'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  /// 账号已属于其他档案：展示档案详情，让用户选择进入或重新登录。
  Future<void> _handleConflict(Account existing) async {
    final action = await showAccountConflictDialog(
      context,
      existing: existing,
      providerLabel: widget.login.provider.label,
    );
    if (!mounted || action == null) return;
    if (action == AccountConflictAction.reloginOther) {
      // 返回登录页；LoginScreen 会清理本次试登录的会话。
      Navigator.of(context).pop();
      return;
    }

    setState(() => _submitting = true);
    final bound = await bindLoginToProfile(widget.login, existing);
    if (bound == null) {
      if (!mounted) return;
      setState(() => _submitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AccountStore.instance.consumeLastError() ?? '进入档案失败，请稍后重试',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    final activated = await activateProfileSessions(bound);
    if (!mounted) return;
    Navigator.of(context).pop(activated);
  }

  /// 选中的档案是否已经绑定了同数据源但不同身份。
  bool _hasDifferentBinding(Account profile) {
    final login = widget.login;
    if (login.isXlf) {
      if (!profile.hasXlfAccount) return false;
      return profile.matchXlfIdentity(
            loginName: login.xlfUsername!.trim(),
            userId: login.xlfUserId,
            schoolId: login.xlfSchoolId,
          ) !=
          XlfIdentityMatch.same;
    }
    final icourse = login.icourseProfile!;
    return profile.hasIcourseAccount &&
        profile.icourseUserId != null &&
        profile.icourseUserId != icourse.userId.toString();
  }

  Future<bool?> _confirmReplace(Account profile) {
    final login = widget.login;
    final existing = login.isXlf
        ? _xlfSourceLabel(profile)
        : profile.icourseDisplayName;
    final incoming = login.isXlf
        ? [
            login.xlfUsername!.trim(),
            if (login.xlfUserId.isNotEmpty) 'ID ${login.xlfUserId}',
          ].join(' · ')
        : login.icourseProfile!.fullName;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('替换已绑定的${login.provider.label}账号？'),
        content: Text(
          '档案「${profile.displayName}」当前绑定的是「$existing」，'
          '继续将替换为「$incoming」。',
        ),
        actions: [
          M3ETextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          M3EFilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('继续绑定'),
          ),
        ],
      ),
    );
  }

  /// 查找本次登录身份已经存在的档案，避免创建重复档案。
  ///
  /// 星立方必须按平台用户 ID 判断；同名但 ID 不同的学生是两个档案。
  Account? _exactExistingProfile() {
    final login = widget.login;
    for (final account in widget.accounts) {
      if (login.isXlf) {
        if (account.hasXlfAccount &&
            account.matchXlfIdentity(
                  loginName: login.xlfUsername!.trim(),
                  userId: login.xlfUserId,
                  schoolId: login.xlfSchoolId,
                ) ==
                XlfIdentityMatch.same) {
          return account;
        }
      } else {
        final profile = login.icourseProfile!;
        if (account.icourseUserId == profile.userId.toString()) {
          return account;
        }
        if (account.icourseUsername.trim().isNotEmpty &&
            account.icourseUsername.trim() == profile.username.trim()) {
          return account;
        }
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final accounts = widget.accounts;

    return Scaffold(
      body: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          AppTopBar(
            title: '选择档案',
            compact: true,
            leading: Navigator.of(context).canPop() ? const BackButton() : null,
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: centeredPadding(
                MediaQuery.sizeOf(context).width,
                maxWidth: AppLayout.contentMaxWidth,
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildLoginCard(context, scheme, textTheme),
                  const SizedBox(height: 12),
                  if (_recommendation.hasSuggestion)
                    _buildRecommendation(context, scheme, textTheme),
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    child: Text(
                      '已有档案',
                      style: textTheme.labelLarge?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: centeredPadding(
              MediaQuery.sizeOf(context).width,
              maxWidth: AppLayout.contentMaxWidth,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            ),
            sliver: SliverM3ESegmentedList(
              itemCount: accounts.length,
              padding: EdgeInsets.zero,
              gap: 2,
              outerRadius: 24,
              selectedColor: scheme.primaryContainer.withValues(alpha: 0.5),
              selectedRadius: 20,
              isSelected: (index) =>
                  accounts[index].username == _selectedUsername,
              onTap: (index) =>
                  setState(() => _selectedUsername = accounts[index].username),
              itemBuilder: (_, index) => _buildAccountItem(
                context,
                accounts[index],
                recommended:
                    accounts[index].username ==
                    _recommendation.account?.username,
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                M3EFilledButton(
                  onPressed: _submitting || _selected == null
                      ? null
                      : _bindSelected,
                  child: _submitting
                      ? const M3ECircularProgressIndicator(
                          size: 20,
                          strokeWidth: 2,
                        )
                      : Text(
                          _selected == null
                              ? '请选择一个档案'
                              : '绑定到「${_selected!.displayName}」',
                        ),
                ),
                const SizedBox(height: 8),
                M3EOutlinedButton(
                  onPressed: _submitting ? null : _createNew,
                  child: const Text('新建档案'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoginCard(
    BuildContext context,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        children: [
          Icon(
            widget.login.isXlf
                ? Icons.school_outlined
                : Icons.auto_stories_outlined,
            color: scheme.onSecondaryContainer,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '已登录 ${widget.login.provider.label}',
                  style: textTheme.titleSmall,
                ),
                const SizedBox(height: 2),
                Text(
                  widget.login.identityLabel,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '选择要绑定到的档案，或新建一个档案。绑定不会删除另一数据源的连接。',
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecommendation(
    BuildContext context,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    final account = _recommendation.account!;
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(Icons.auto_awesome, color: scheme.onTertiaryContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '推荐绑定「${account.displayName}」',
                  style: textTheme.titleSmall?.copyWith(
                    color: scheme.onTertiaryContainer,
                  ),
                ),
                if (_recommendation.reason.isNotEmpty)
                  Text(
                    '${_recommendation.confidence} · ${_recommendation.reason}',
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onTertiaryContainer,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 同名档案必须能区分：有用户 ID 时附在标签里，避免选错学生。
  String _xlfSourceLabel(Account account) {
    final id = account.userId?.trim() ?? '';
    final base = '星立方 · ${account.xlfLoginUsername}';
    return id.isEmpty ? base : '$base · ID $id';
  }

  Widget _buildAccountItem(
    BuildContext context,
    Account account, {
    required bool recommended,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final selected = account.username == _selectedUsername;
    final schoolLine = [
      account.schoolName ?? '',
      account.className ?? '',
    ].where((value) => value.trim().isNotEmpty).join(' · ');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          CircleAvatar(
            radius: 22,
            backgroundColor: selected
                ? scheme.primary
                : scheme.primaryContainer,
            foregroundColor: selected
                ? scheme.onPrimary
                : scheme.onPrimaryContainer,
            child: Text(
              account.displayName.isNotEmpty ? account.displayName[0] : '?',
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        account.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleSmall,
                      ),
                    ),
                    if (recommended) ...[
                      const SizedBox(width: 6),
                      _Tag(
                        label: '推荐',
                        background: scheme.tertiaryContainer,
                        foreground: scheme.onTertiaryContainer,
                      ),
                    ],
                    if (account.isDefault) ...[
                      const SizedBox(width: 6),
                      _Tag(
                        label: '默认',
                        background: scheme.primaryContainer,
                        foreground: scheme.primary,
                      ),
                    ],
                  ],
                ),
                if (schoolLine.isNotEmpty)
                  Text(
                    schoolLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  children: [
                    _Tag(
                      label: account.hasXlfAccount
                          ? _xlfSourceLabel(account)
                          : '星立方 · 未绑定',
                      background: account.hasXlfAccount
                          ? scheme.secondaryContainer
                          : scheme.surfaceContainerHighest,
                      foreground: account.hasXlfAccount
                          ? scheme.onSecondaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                    _Tag(
                      label: account.hasIcourseAccount
                          ? '未来学苑 · ${account.icourseDisplayName}'
                          : '未来学苑 · 未绑定',
                      background: account.hasIcourseAccount
                          ? scheme.tertiaryContainer
                          : scheme.surfaceContainerHighest,
                      foreground: account.hasIcourseAccount
                          ? scheme.onTertiaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                  ],
                ),
                if (account.lastLoginAt != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    '最近登录 '
                    '${DateFormat('yyyy/MM/dd HH:mm').format(DateTime.fromMillisecondsSinceEpoch(account.lastLoginAt!))}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            selected
                ? Icons.radio_button_checked
                : Icons.radio_button_unchecked,
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({
    required this.label,
    required this.background,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: foreground,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
