import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:motor/motor.dart';

import '../models/models.dart';
import '../services/account_store.dart';
import '../services/raw_capture.dart';
import '../services/telemetry.dart';
import '../services/xlf_client.dart';
import '../theme/responsive.dart';
import 'account_screen.dart';
import 'home_screen.dart';
import 'trend_screen.dart';

/// 登录成功后：保存账号信息并进入主界面（底部导航：首页 / 趋势 / 账户）。
Future<void> enterShell(
  BuildContext context,
  Account account,
  LoginResult result,
) async {
  final fresh = account.copyWith(
    schoolName: result.schoolName.isNotEmpty
        ? result.schoolName
        : account.schoolName,
    className: result.className.isNotEmpty
        ? result.className
        : account.className,
    userId: result.userId.isNotEmpty ? result.userId : account.userId,
    schoolId: result.schoolId.isNotEmpty ? result.schoolId : account.schoolId,
    classId: result.classId.isNotEmpty ? result.classId : account.classId,
    lastLoginAt: DateTime.now().millisecondsSinceEpoch,
  );
  // 登录 / 恢复会话前清空上一账号的原始响应，避免跨账号查看或导出。
  RawCaptureStore.instance.clear();
  // 清除上一轮遗留的错误，再保存账号；安全存储失败不应阻断本次登录。
  AccountStore.instance.consumeLastError();
  Account saved;
  String? saveError;
  try {
    saved = await AccountStore.instance.addOrUpdate(fresh);
  } catch (e) {
    saved = fresh;
    saveError = '账号信息保存失败：$e';
  }
  saveError ??= AccountStore.instance.consumeLastError();
  if (!context.mounted) return;
  if (saveError != null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$saveError\n密码未能安全保存，下次启动可能需要重新登录'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
  Navigator.of(context).pushAndRemoveUntil(
    MaterialPageRoute(
      builder: (_) => MainShell(account: saved, loginResult: result),
      settings: const RouteSettings(name: 'Main Shell'),
    ),
    (route) => false,
  );
}

/// 主界面：底部导航栏（首页 + 趋势 + 账户）。
class MainShell extends StatefulWidget {
  const MainShell({
    super.key,
    required this.account,
    required this.loginResult,
  });

  final Account account;
  final LoginResult loginResult;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  /// 与导航顺序一致；Tab 切换时用于页面浏览上报。
  static const List<String> _tabScreens = ['Home', 'Trend', 'Account'];

  int _index = 0;
  int _icourseRevision = 0;
  late Account _account = widget.account;
  late LoginResult _loginResult = widget.loginResult;

  @override
  void initState() {
    super.initState();
    // 初始 Tab 也要计入页面浏览，不能只在用户点击 Tab 时上报。
    unawaited(TelemetryService.instance.captureScreen('Home'));
  }

  /// 切换账号（由账户管理页调用）。
  void _switchAccount(Account account, LoginResult result) {
    // 原始响应可能包含上一账号的成绩与个人信息，切换成功后立即清空。
    RawCaptureStore.instance.clear();
    setState(() {
      _account = account;
      _loginResult = result;
      _index = 0; // 切回首页
    });
  }

  /// 默认账号变更后，刷新当前账号上的「默认」标记。
  void _changeDefault(String username) {
    setState(() {
      _account.isDefault = _account.username == username;
    });
  }

  /// 账户页绑定 / 解绑数据源后同步当前账号，让首页立即重新加载。
  void _updateAccount(Account account) {
    setState(() {
      _account = account;
      // 绑定或解绑后星立方资料可能变化，登录结果也要同步，避免首页标题、
      // 学校信息继续使用旧数据。
      _loginResult = LoginResult.fromAccount(account);
      _icourseRevision++;
    });
  }

  /// 切换 Tab 并上报页面浏览。
  void _selectTab(int index) {
    if (index == _index) return;
    setState(() => _index = index);
    // Tab 切换也计入页面浏览（$screen 事件）。
    unawaited(
      TelemetryService.instance.captureScreen(
        _tabScreens[index.clamp(0, _tabScreens.length - 1)],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _AdaptiveShell(
      index: _index,
      onSelected: _selectTab,
      body: IndexedStack(
        index: _index,
        children: [
          HomeScreen(
            key: ValueKey(
              'home_${_account.username}_${_account.icourseUsername}_'
              '${_account.icourseConnected}_$_icourseRevision',
            ),
            account: _account,
            loginResult: _loginResult,
            onAccountUpdated: _updateAccount,
            onSwitchAccount: _switchAccount,
          ),
          // 趋势页只在首次选中时请求数据，避免启动时额外加载十几份报告。
          // 账号绑定状态变化时重建，避免未来学苑-only 档案补充星立方后
          // 仍停留在「需要星立方」的空状态。
          TrendScreen(
            key: ValueKey(
              'trend_${_account.username}_${_account.hasXlfAccount}_'
              '$_icourseRevision',
            ),
            account: _account,
            active: _index == 1,
          ),
          AccountScreen(
            account: _account,
            loginResult: _loginResult,
            onSwitchAccount: _switchAccount,
            onDefaultChanged: _changeDefault,
            onAccountUpdated: _updateAccount,
          ),
        ],
      ),
    );
  }
}

/// 根据可用宽度在侧边导航与底部导航之间切换。
///
/// 宽度通过 [LayoutBuilder] 读取：拖动窗口时只重建这一层轻量布局，
/// [body] 仍是同一个组件实例，页面内容不会跟着每帧重建。
///
/// 导航切换只使用一条宽度动画：侧边栏收起后底部导航才会出现，展开时则
/// 立即隐藏底部导航再展开侧边栏，因此任何时刻最多只有一种导航。
class _AdaptiveShell extends StatelessWidget {
  const _AdaptiveShell({
    required this.body,
    required this.index,
    required this.onSelected,
  });

  /// 侧边栏展开 / 收起的时长。
  static const Duration _railDuration = Duration(milliseconds: 200);

  /// 底部导航出现时的淡入时长。
  static const Duration _bottomBarFadeIn = Duration(milliseconds: 140);

  final Widget body;
  final int index;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= AppBreakpoints.expanded;
        final extended = constraints.maxWidth >= AppBreakpoints.large;
        final railWidth = extended ? 216.0 : 72.0;

        // 侧边栏的宽度同时决定内容区宽度。用 [TweenAnimationBuilder] 而不是
        // 把动画控件包在 `TickerMode` 里：后者会在断点切换时停掉自己的
        // ticker，导致侧栏宽度停在中间、与底部导航同时可见。
        return TweenAnimationBuilder<double>(
          tween: Tween<double>(end: wide ? railWidth : 0),
          duration: _railDuration,
          curve: Curves.easeOutCubic,
          child: body,
          builder: (context, animatedWidth, child) {
            final railVisible = animatedWidth > 0.5;
            // 侧栏完全收起后才显示底栏：两种导航不会同时出现。
            final showBottomBar = !wide && animatedWidth <= 0.5;
            final railBackground = Theme.of(
              context,
            ).colorScheme.surfaceContainerLow;

            return Scaffold(
              // 底栏悬浮在内容之上，列表可以滚动到导航栏后方，而不是被压缩出空白。
              extendBody: true,
              body: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (railVisible)
                    ExcludeSemantics(
                      excluding: !wide,
                      child: ExcludeFocus(
                        excluding: !wide,
                        child: IgnorePointer(
                          ignoring: !wide,
                          child: SizedBox(
                            width: animatedWidth,
                            // 宽度动画期间补上侧栏底色，避免内容宽度
                            // 先切到目标值时在侧栏与正文之间露出空隙。
                            child: ColoredBox(
                              color: railBackground,
                              child: ClipRect(
                                child: OverflowBox(
                                  alignment: Alignment.centerLeft,
                                  minWidth: railWidth,
                                  maxWidth: railWidth,
                                  // 宽度变窄时同步淡出侧栏内容，避免图标只在
                                  // 裁剪边缘被硬生生切掉。
                                  child: Opacity(
                                    opacity: (animatedWidth / railWidth).clamp(
                                      0.0,
                                      1.0,
                                    ),
                                    child: SafeArea(
                                      right: false,
                                      bottom: false,
                                      // 侧栏是当前导航时才运行其内部动画；
                                      // 收起过程中只做裁剪，避免和宽度动画抢帧。
                                      child: TickerMode(
                                        enabled: wide,
                                        child: _SideNavigationRail(
                                          index: index,
                                          extended: extended,
                                          onSelected: onSelected,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    key: const ValueKey('shell-body'),
                    child: SafeArea(
                      top: false,
                      left: false,
                      right: false,
                      // 显示悬浮底栏时不要把底栏高度消费成 body 的 Padding：
                      // 否则内容会被压到底栏上方，底栏也就失去了「悬浮」效果。
                      // 底栏高度仍保留在 MediaQuery 底部 padding 中，页面里的
                      // `floatingNavigationClearance` 会把它算进滚动留白。
                      bottom: !showBottomBar,
                      child: child!,
                    ),
                  ),
                ],
              ),
              bottomNavigationBar: showBottomBar
                  ? _BottomBarFadeIn(
                      duration: _bottomBarFadeIn,
                      child: _FloatingNavigationBar(
                        index: index,
                        onSelected: onSelected,
                      ),
                    )
                  : null,
            );
          },
        );
      },
    );
  }
}

/// 底部导航首次出现时淡入；移除时直接消失，避免和侧边栏同时显示。
class _BottomBarFadeIn extends StatelessWidget {
  const _BottomBarFadeIn({required this.child, required this.duration});

  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: duration,
      curve: Curves.easeOut,
      child: child,
      builder: (context, opacity, child) {
        return Opacity(opacity: opacity, child: child);
      },
    );
  }
}

/// 桌面侧边导航：宽屏时展开显示文字，窄一些的平板横屏只显示图标。
class _SideNavigationRail extends StatelessWidget {
  const _SideNavigationRail({
    required this.index,
    required this.extended,
    required this.onSelected,
  });

  final int index;
  final bool extended;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final logo = Image.asset(
      isDark ? 'assets/images/logo_dark.png' : 'assets/images/logo_light.png',
      width: 32,
      height: 32,
      semanticLabel: 'MyXLF',
    );

    return NavigationRail(
      selectedIndex: index,
      onDestinationSelected: onSelected,
      extended: extended,
      minExtendedWidth: 216,
      // extended 为 true 时由组件自行展示文字标签。
      labelType: extended ? null : NavigationRailLabelType.all,
      backgroundColor: scheme.surfaceContainerLow,
      indicatorColor: scheme.primaryContainer,
      selectedIconTheme: IconThemeData(color: scheme.onPrimaryContainer),
      unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
      leading: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(borderRadius: BorderRadius.circular(10), child: logo),
            if (extended) ...[
              const SizedBox(height: 8),
              Text(
                'MyXLF',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ],
        ),
      ),
      destinations: const [
        NavigationRailDestination(
          icon: Icon(Icons.home_outlined),
          selectedIcon: Icon(Icons.home_rounded),
          label: Text('首页'),
        ),
        NavigationRailDestination(
          icon: Icon(Icons.show_chart_outlined),
          selectedIcon: Icon(Icons.show_chart_rounded),
          label: Text('趋势'),
        ),
        NavigationRailDestination(
          icon: Icon(Icons.person_outline_rounded),
          selectedIcon: Icon(Icons.person_rounded),
          label: Text('账户'),
        ),
      ],
    );
  }
}

/// M3E 悬浮工具栏样式底栏：悬浮于页面底部，选中项使用胶囊高亮。
class _FloatingNavigationBar extends StatelessWidget {
  const _FloatingNavigationBar({required this.index, required this.onSelected});

  final int index;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Center(
        heightFactor: 1,
        child: M3EHorizontalFloatingToolbar(
          expanded: true,
          decoration: const M3EFloatingToolbarDecoration(
            contentPadding: EdgeInsets.all(8),
            expandedShadowElevation: 3,
          ),
          content: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _FloatingNavDestination(
                icon: Icons.home_outlined,
                selectedIcon: Icons.home_rounded,
                label: '首页',
                selected: index == 0,
                onTap: () => onSelected(0),
              ),
              const SizedBox(width: 4),
              _FloatingNavDestination(
                icon: Icons.show_chart_outlined,
                selectedIcon: Icons.show_chart_rounded,
                label: '趋势',
                selected: index == 1,
                onTap: () => onSelected(1),
              ),
              const SizedBox(width: 4),
              _FloatingNavDestination(
                icon: Icons.person_outline_rounded,
                selectedIcon: Icons.person_rounded,
                label: '账户',
                selected: index == 2,
                onTap: () => onSelected(2),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FloatingNavDestination extends StatefulWidget {
  const _FloatingNavDestination({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_FloatingNavDestination> createState() =>
      _FloatingNavDestinationState();
}

/// 与 m3e_core demo 的 ExpressiveNavBarTab 一致：选中项用弹簧动画展开，
/// 图标保持居中，文字随宽度增长淡入。
class _FloatingNavDestinationState extends State<_FloatingNavDestination>
    with SingleTickerProviderStateMixin {
  static const _motion = M3EMotion.expressiveSpatialFast;

  late final SingleMotionController _controller = SingleMotionController(
    motion: _motion.toMotion(),
    vsync: this,
    initialValue: widget.selected ? 1.0 : 0.0,
  );

  @override
  void didUpdateWidget(covariant _FloatingNavDestination oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected) {
      _controller.animateTo(widget.selected ? 1.0 : 0.0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.label,
      excludeSemantics: true,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final progress = _controller.value.clamp(0.0, 1.0);
          final width = lerpDouble(48, 110, progress)!;
          final selectedBg = scheme.primaryContainer.withValues(alpha: 0.6);
          final selectedFg = scheme.primary;
          final unselectedFg = scheme.onSurfaceVariant;
          final contentColor = widget.selected ? selectedFg : unselectedFg;

          return Container(
            width: width,
            height: 48,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(
              color: widget.selected ? selectedBg : Colors.transparent,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(24),
                onTap: () {
                  M3EHapticFeedback.light.apply();
                  widget.onTap();
                },
                overlayColor: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.pressed) ||
                      states.contains(WidgetState.focused)) {
                    return contentColor.withValues(alpha: 0.12);
                  }
                  if (states.contains(WidgetState.hovered)) {
                    return contentColor.withValues(alpha: 0.08);
                  }
                  return null;
                }),
                child: ClipRect(
                  child: Center(
                    child: OverflowBox(
                      minWidth: 0,
                      maxWidth: 140,
                      minHeight: 0,
                      maxHeight: 48,
                      alignment: Alignment.center,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            widget.selected ? widget.selectedIcon : widget.icon,
                            color: contentColor,
                            size: 24,
                          ),
                          if (progress > 0.01)
                            ClipRect(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                widthFactor: progress,
                                child: Opacity(
                                  opacity: progress,
                                  child: Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: Text(
                                      widget.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.clip,
                                      style: textTheme.bodyMedium?.copyWith(
                                        color: contentColor,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
