import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../models/models.dart';
import '../services/app_log.dart';
import '../services/developer_options.dart';
import '../services/html_report_import.dart';
import '../services/offline_cache.dart';
import '../services/xlf_telemetry.dart';
import '../theme/responsive.dart';
import '../widgets/app_top_bar.dart';
import 'html_source_screen.dart';
import 'log_viewer_screen.dart';
import 'raw_data_screen.dart';
import 'subject_report_screen.dart';
import 'total_report_screen.dart';

/// 打开开发者选项页。
Future<void> openDeveloperOptions(BuildContext context) async {
  await Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => const DeveloperOptionsScreen(),
      settings: const RouteSettings(name: 'Developer Options'),
    ),
  );
}

/// 处理隐藏解锁手势：连续点按入口 7 次后开启并打开开发者选项。
///
/// 登录页图标与「关于」页版本号都使用同一个手势和计数状态。
Future<void> handleDeveloperUnlockTap(BuildContext context) async {
  final wasEnabled = DeveloperOptions.instance.enabled;
  final unlocked = await DeveloperOptions.instance.registerUnlockTap();
  if (!unlocked || !context.mounted) return;
  if (wasEnabled) {
    XlfTelemetry.developerOptionsOpened();
    await openDeveloperOptions(context);
    return;
  }
  XlfTelemetry.developerOptionsUnlocked();
  final open = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.developer_mode),
      title: const Text('开发者选项已启用'),
      content: const Text(
        '现在可以从「账户」页底部进入开发者选项；'
        '也可以在登录页点按图标、在「关于」页点按版本号 7 次打开。',
      ),
      actions: [
        M3ETextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('稍后'),
        ),
        M3EFilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('打开'),
        ),
      ],
    ),
  );
  if (open == true && context.mounted) await openDeveloperOptions(context);
}

/// 开发者选项：导入设备上的星立方 HTML 并直接预览解析后的页面。
///
/// 该入口在所有构建类型中都可用，但默认隐藏；在「关于」页连续点按版本号
/// 7 次即可开启。开启后可从「账户」页底部的「开发者」分组进入。
class DeveloperOptionsScreen extends StatefulWidget {
  const DeveloperOptionsScreen({super.key});

  @override
  State<DeveloperOptionsScreen> createState() => _DeveloperOptionsScreenState();
}

class _DeveloperOptionsScreenState extends State<DeveloperOptionsScreen> {
  final TextEditingController _gradeController = TextEditingController();
  final TextEditingController _gradeScoreController = TextEditingController();

  ImportedHtmlFile? _file;
  HtmlReportInspection? _inspection;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _gradeController.dispose();
    _gradeScoreController.dispose();
    super.dispose();
  }

  Future<void> _pickHtml() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final file = await HtmlReportImporter.pick();
      if (file == null) return;
      await _useFile(file, source: 'file');
    } catch (e) {
      XlfTelemetry.htmlReportImportFailed(
        source: 'file',
        errorType: XlfTelemetry.errorType(e),
      );
      if (!mounted) return;
      setState(() => _error = '读取文件失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importClipboard() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (text.trim().isEmpty) {
        if (!mounted) return;
        setState(() => _error = '剪贴板中没有文本内容');
        return;
      }
      await _useFile(
        ImportedHtmlFile(
          name: '剪贴板 HTML',
          html: text,
          byteLength: utf8.encode(text).length,
        ),
        source: 'clipboard',
      );
    } catch (e) {
      XlfTelemetry.htmlReportImportFailed(
        source: 'clipboard',
        errorType: XlfTelemetry.errorType(e),
      );
      if (!mounted) return;
      setState(() => _error = '读取剪贴板失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _useFile(ImportedHtmlFile file, {required String source}) async {
    final inspection = HtmlReportImporter.inspect(file.html);
    // 只记录大小与识别结果；文件名和 HTML 内容可能包含学生信息，不写入日志。
    AppLog.instance.info(
      '开发者选项导入 HTML',
      attributes: {'bytes': file.byteLength, 'kind': inspection.kind.name},
    );
    XlfTelemetry.htmlReportImported(
      source: source,
      kind: inspection.kind.name,
      bytes: file.byteLength,
      previewed: inspection.canPreview,
    );
    if (!mounted) return;
    setState(() {
      _file = file;
      _inspection = inspection;
      _error = inspection.error;
    });
    if (inspection.canPreview) {
      await _openPreview();
    } else if (mounted) {
      _showSnack('未识别为星立方报告，可查看原始 HTML');
    }
  }

  Future<void> _openPreview() async {
    final file = _file;
    final inspection = _inspection;
    if (file == null || inspection == null) return;

    final subject = inspection.subject;
    if (inspection.kind == HtmlReportKind.subjectReport && subject != null) {
      final form = subject.answerSheet;
      final link = SubjectLink(
        paperId: form?.paperId ?? 'developer-preview',
        subjectName: subject.subjectName,
        score: subject.score,
        scoreTotal: subject.fullScore,
        levelId: 0,
        levelName: '',
        userId: '',
        userType: '',
        name: subject.studentName,
        userName: '',
        schoolId: '',
        schoolName: '',
        testId: form?.testId ?? 'developer-preview',
        className: '',
        testScoreLevel: '',
      );
      final grade = _gradeController.text.trim();
      final gradeScore = double.tryParse(_gradeScoreController.text.trim());
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SubjectReportScreen(
            link: link,
            grade: grade.isEmpty ? null : grade,
            gradeScore: gradeScore,
            previewHtml: file.html,
          ),
          settings: const RouteSettings(name: 'Developer Subject Preview'),
        ),
      );
      return;
    }

    final total = inspection.total;
    if (total != null) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => TotalReportScreen(
            testId: 'developer-preview',
            examName: total.examName,
            previewHtml: file.html,
          ),
          settings: const RouteSettings(name: 'Developer Total Preview'),
        ),
      );
      return;
    }

    _showSnack('当前文件没有可预览的报告内容');
  }

  Future<void> _openSource() async {
    final file = _file;
    if (file == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => HtmlSourceScreen(title: file.name, html: file.html),
        settings: const RouteSettings(name: 'Developer HTML Source'),
      ),
    );
  }

  Future<void> _openLogs() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const LogViewerScreen(),
        settings: const RouteSettings(name: 'Developer Logs'),
      ),
    );
  }

  Future<void> _openRawData() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const RawDataScreen(),
        settings: const RouteSettings(name: 'Developer Raw Data'),
      ),
    );
  }

  Future<void> _clearOfflineCache() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除离线缓存？'),
        content: const Text('本机保存的首页、成绩单与学科报告缓存会被删除，下次打开时重新从平台加载。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await OfflineCache.instance.clear();
    if (!mounted) return;
    _showSnack('离线缓存已清除');
  }

  Future<void> _disableDeveloperOptions() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('关闭开发者选项？'),
        content: const Text('关闭后「账户」页将不再显示开发者入口。需要时可再次在「关于」页连续点按版本号 7 次开启。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await DeveloperOptions.instance.setEnabled(false);
    XlfTelemetry.developerOptionsDisabled();
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      body: NestedScrollView(
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          const AppTopBar(title: '开发者选项', subtitle: '调试工具', compact: true),
        ],
        body: LayoutBuilder(
          builder: (context, constraints) => ListView(
            padding: centeredPadding(
              constraints.maxWidth,
              maxWidth: AppLayout.contentMaxWidth,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            ),
            children: [
              M3ESegmentedList(
                itemCount: 1,
                outerRadius: 24,
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
                itemBuilder: (_, __) => Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: scheme.tertiaryContainer,
                      ),
                      child: Icon(
                        Icons.bug_report_outlined,
                        size: 24,
                        color: scheme.onTertiaryContainer,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('开发者选项', style: textTheme.titleMedium),
                          const SizedBox(height: 6),
                          Text(
                            '导入设备上保存的星立方 HTML，直接查看解析后的页面。'
                            '适合调试只有部分学生才有的数据（例如赋分）的显示样式。',
                            style: textTheme.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              const _SectionLabel('HTML 报告预览'),
              M3ESegmentedList(
                itemCount: 1,
                outerRadius: 24,
                padding: const EdgeInsets.all(16),
                itemBuilder: (_, __) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    M3EFilledButton.icon(
                      onPressed: _busy ? null : _pickHtml,
                      size: M3EButtonSize.md,
                      icon: _busy
                          ? const M3ECircularProgressIndicator(
                              size: 20,
                              strokeWidth: 2,
                            )
                          : const Icon(Icons.folder_open),
                      label: Text(_busy ? '正在读取…' : '选择设备上的 HTML 文件'),
                    ),
                    const SizedBox(height: 8),
                    M3ETextButton.icon(
                      onPressed: _busy ? null : _importClipboard,
                      icon: const Icon(Icons.content_paste),
                      label: const Text('从剪贴板导入 HTML'),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '文件只在本次预览中读取，不会上传到服务器。',
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
              if (_file != null) ...[
                const SizedBox(height: 16),
                _buildFileSummary(scheme, textTheme),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.error_outline,
                        size: 18,
                        color: scheme.onErrorContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error!,
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.onErrorContainer,
                            height: 1.45,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 24),
              const _SectionLabel('诊断工具'),
              M3ESegmentedList(
                itemCount: 3,
                outerRadius: 24,
                padding: EdgeInsets.zero,
                onTap: (i) {
                  switch (i) {
                    case 0:
                      _openLogs();
                    case 1:
                      _openRawData();
                    default:
                      _clearOfflineCache();
                  }
                },
                itemBuilder: (_, i) {
                  switch (i) {
                    case 0:
                      return _settingsTile(
                        scheme,
                        icon: Icons.article_outlined,
                        title: '诊断日志',
                        subtitle: '查看最近的本地运行日志',
                      );
                    case 1:
                      return _settingsTile(
                        scheme,
                        icon: Icons.data_object,
                        title: '原始响应数据',
                        subtitle: '查看当前会话保存的星立方 HTML',
                      );
                    default:
                      return _settingsTile(
                        scheme,
                        icon: Icons.cleaning_services_outlined,
                        title: '清除离线缓存',
                        subtitle: '删除本机保存的成绩页面缓存',
                      );
                  }
                },
              ),
              const SizedBox(height: 24),
              M3ESegmentedList(
                itemCount: 1,
                outerRadius: 24,
                padding: EdgeInsets.zero,
                onTap: (_) => _disableDeveloperOptions(),
                itemBuilder: (_, __) => _settingsTile(
                  scheme,
                  icon: Icons.developer_mode,
                  title: '关闭开发者选项',
                  subtitle: '隐藏「账户」页中的开发者入口',
                  destructive: true,
                  showChevron: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFileSummary(ColorScheme scheme, TextTheme textTheme) {
    final file = _file!;
    final inspection = _inspection;
    final subject = inspection?.subject;
    final total = inspection?.total;

    final details = <String>[
      '文件：${file.name}',
      '大小：${file.sizeLabel}',
      if (inspection != null) '识别结果：${inspection.kindLabel}',
      if (subject != null)
        '学科：${subject.subjectName.isEmpty ? '未知' : subject.subjectName}'
            ' · 逐题 ${subject.questions.length} 道',
      if (total != null)
        '考试：${total.examName.isEmpty ? '未知' : total.examName}'
            ' · 科目 ${total.scoreReport.subjects.length} 个',
      if (total != null)
        '含等级分科目：${total.scoreReport.subjects.where((s) => s.gradeScore != null).length} 个',
    ];

    return M3ESegmentedList(
      itemCount: 1,
      outerRadius: 24,
      padding: const EdgeInsets.all(16),
      itemBuilder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final detail in details)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                detail,
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
            ),
          // 学科报告本身不包含等级 / 等级分，这两项由总分报告传入。
          // 调试赋分样式时可以在这里手动补充，只影响本次预览。
          if (inspection?.kind == HtmlReportKind.subjectReport &&
              subject != null) ...[
            const SizedBox(height: 10),
            Text(
              '可选：补充等级 / 等级分，用于预览学科报告的赋分样式',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _gradeController,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: '科目等级',
                      hintText: '如 B1',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _gradeScoreController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: '等级分',
                      hintText: '如 85',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (inspection?.canPreview == true)
                M3EFilledButton.icon(
                  onPressed: _openPreview,
                  icon: const Icon(Icons.visibility_outlined),
                  label: const Text('打开预览'),
                ),
              M3ETextButton.icon(
                onPressed: _openSource,
                icon: const Icon(Icons.code),
                label: const Text('查看原始 HTML'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _settingsTile(
    ColorScheme scheme, {
    required IconData icon,
    required String title,
    required String subtitle,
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
      supportingText: Text(subtitle),
      trailing: showChevron
          ? Icon(Icons.chevron_right, size: 20, color: scheme.onSurfaceVariant)
          : null,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      leadingSpacing: 16,
    );
  }
}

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
