import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../models/models.dart';
import '../services/app_log.dart';
import '../services/enhancement_settings.dart';
import '../services/log_sanitizer.dart';
import '../services/offline_cache.dart';
import '../services/raw_capture.dart';
import '../services/raw_capture_export.dart';
import '../services/subject_report_parser.dart';
import '../services/xlf_client.dart';
import '../theme/app_theme.dart';
import '../theme/responsive.dart';
import '../widgets/chart_image.dart';
import '../widgets/enhancement_hint.dart';
import '../widgets/level_tag.dart';
import '../widgets/offline_notice.dart';
import '../widgets/question_answers_section.dart';
import '../widgets/report_insights_card.dart';
import '../widgets/report_page_scaffold.dart';
import '../widgets/report_split_layout.dart';
import '../widgets/score_level_badge.dart';
import '../widgets/score_rate_chart.dart';
import 'answer_sheet_screen.dart';

/// 学科分析报告（成绩概况 + 答卷 + 卷面作答 + 得失分分析 + 知识点 / 能力掌握）。
class SubjectReportScreen extends StatefulWidget {
  const SubjectReportScreen({
    super.key,
    required this.link,
    this.level,
    this.criticalLevel,
    this.grade,
    this.gradeScore,
    this.previewHtml,
  });

  final SubjectLink link;

  /// 学科所处层次（来自总分分析报告，平台入口参数可能不准确）。
  final int? level;

  /// 学科进入的更高层次临界区。
  final int? criticalLevel;

  /// 科目等级与等级分（来自总分分析报告的成绩单）。
  final String? grade;
  final double? gradeScore;

  /// 开发者选项：直接从这段 HTML 解析并展示，不请求网络。
  final String? previewHtml;

  @override
  State<SubjectReportScreen> createState() => _SubjectReportScreenState();
}

class _SubjectReportScreenState extends State<SubjectReportScreen> {
  SubjectReport? _report;
  bool _loading = true;
  String? _error;
  bool _fromCache = false;
  DateTime? _cachedAt;

  /// 当前展示内容对应的原始响应，供「导出原始数据」使用。
  String? _rawHtml;
  bool _rawFromCache = false;

  @override
  void initState() {
    super.initState();
    EnhancementSettings.instance.addListener(_onEnhancementChanged);
    _load();
  }

  @override
  void dispose() {
    EnhancementSettings.instance.removeListener(_onEnhancementChanged);
    super.dispose();
  }

  void _onEnhancementChanged() {
    if (mounted) setState(() {});
  }

  /// 开发者预览：本地 HTML 不写入离线缓存，也不保存到原始响应列表。
  void _loadPreview(String html) {
    try {
      final report = SubjectReportParser.parse(html);
      if (!mounted) return;
      setState(() {
        _report = report;
        _rawHtml = html;
        _rawFromCache = false;
        _loading = false;
        _fromCache = false;
        _cachedAt = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '预览解析失败：$e';
        _loading = false;
      });
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final previewHtml = widget.previewHtml;
    if (previewHtml != null) {
      _loadPreview(previewHtml);
      return;
    }
    final preferMobile = EnhancementSettings.instance.isEnabled(
      EnhancementSettings.mobileGradeStats,
    );
    // 手机版与桌面版分开缓存：关闭增强功能后不会误读带年级统计的手机版缓存。
    final cacheKey = OfflineCache.instance.subjectReportKey(
      // 同名学生的登录名相同，必须用平台用户 ID 隔离缓存。
      username: XlfClient.instance.currentCacheIdentity,
      testId: widget.link.testId,
      paperId: widget.link.paperId,
      variant: preferMobile ? 'mobile' : 'desktop',
    );
    try {
      final html = await XlfClient.instance.fetchSubjectReportHtml(
        widget.link,
        preferMobile: preferMobile,
      );
      // 先保存原始响应再解析：解析失败时也要能导出这次响应用于排查。
      RawCaptureStore.instance.add(
        kind: RawCaptureKind.subjectReport,
        title: widget.link.subjectName,
        body: html,
        meta: {'test_id': widget.link.testId, 'paper_id': widget.link.paperId},
      );
      final report = SubjectReportParser.parse(html);
      // 解析成功后才覆盖离线缓存，避免坏响应把上一份可用缓存冲掉。
      await OfflineCache.instance.write(cacheKey, html);
      AppLog.instance.info(
        '已加载学科报告',
        attributes: {
          'test_id': widget.link.testId,
          'paper_id': widget.link.paperId,
          'questions': report.questions.length,
          'bytes': utf8.encode(html).length,
        },
      );
      if (!mounted) return;
      setState(() {
        _report = report;
        _rawHtml = html;
        _rawFromCache = false;
        _loading = false;
        _fromCache = false;
        _cachedAt = null;
      });
    } catch (e) {
      final cached = await OfflineCache.instance.read(cacheKey);
      if (cached != null) {
        try {
          final report = SubjectReportParser.parse(cached.html);
          AppLog.instance.warn(
            '学科报告加载失败，已使用离线缓存',
            attributes: {
              'test_id': widget.link.testId,
              'paper_id': widget.link.paperId,
              'error': sanitizeExceptionText('$e'),
            },
          );
          if (!mounted) return;
          setState(() {
            _report = report;
            _rawHtml = cached.html;
            _rawFromCache = true;
            _loading = false;
            _error = null;
            _fromCache = true;
            _cachedAt = cached.savedAt;
          });
          return;
        } catch (_) {
          // 缓存损坏时按真实网络错误处理。
        }
      }
      AppLog.instance.error(
        '学科报告加载失败',
        attributes: {
          'test_id': widget.link.testId,
          'paper_id': widget.link.paperId,
          'error': sanitizeExceptionText('$e'),
        },
      );
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// 把当前展示的原始 HTML 保存 / 分享给用户，便于反馈解析问题。
  Future<void> _exportRawData() async {
    final html = _rawHtml;
    if (html == null) return;
    final capture = RawCaptureStore.instance.add(
      kind: RawCaptureKind.subjectReport,
      title: widget.link.subjectName,
      body: html,
      meta: {'test_id': widget.link.testId, 'paper_id': widget.link.paperId},
      fromCache: _rawFromCache,
    );
    try {
      final outcome = await RawCaptureActions.share(capture);
      if (!mounted) return;
      _showSnack(switch (outcome.target) {
        FileActionTarget.shared => '已打开系统分享',
        FileActionTarget.saved => '当前平台不支持直接分享，已保存到 ${outcome.path}',
        FileActionTarget.download => '已开始下载原始数据',
      });
    } catch (e) {
      AppLog.instance.error(
        '导出学科报告原始数据失败',
        attributes: {'error': sanitizeExceptionText('$e')},
      );
      if (!mounted) return;
      _showSnack('导出失败：$e');
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  /// 逐题年级统计增强功能的提示范围：同一场考试的不同科目分开记忆。
  String get _gradeStatsScope => '${widget.link.testId}|${widget.link.paperId}';

  bool _hasGradeStats(SubjectReport report) => report.questions.any(
    (q) =>
        q.gradeMaxScore != null ||
        q.gradeAverageScore != null ||
        q.gradeScoreRate != null,
  );

  bool _shouldShowGradeStatsHint(SubjectReport report) {
    return EnhancementSettings.instance.shouldShowNotice(
      EnhancementSettings.mobileGradeStats,
      hasEffect: _hasGradeStats(report),
      scope: _gradeStatsScope,
    );
  }

  Widget _buildGradeStatsHint() {
    final settings = EnhancementSettings.instance;
    final feature = EnhancementSettings.mobileGradeStats;
    return EnhancementHint(
      message: '已补充逐题年级统计，点按关闭提示',
      onTap: () => settings.dismissNoticeOnce(feature, scope: _gradeStatsScope),
    );
  }

  @override
  Widget build(BuildContext context) {
    final subjectName = widget.link.subjectName.isNotEmpty
        ? widget.link.subjectName
        : (_report?.subjectName ?? '');
    final hasSubject = subjectName.isNotEmpty;

    return ReportPageScaffold(
      title: hasSubject ? subjectName : '学科分析',
      subtitle: hasSubject ? '学科分析' : null,
      actions: [
        // 桌面端没有下拉刷新手势，提供显式刷新入口。
        if (context.isDesktopPlatform)
          IconButton(
            tooltip: widget.previewHtml == null ? '刷新学科分析' : '重新解析预览',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        if (_rawHtml != null && _error == null)
          IconButton(
            tooltip: '导出原始数据',
            onPressed: _exportRawData,
            icon: const Icon(Icons.data_object),
          ),
      ],
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: M3ECircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                M3EFilledButton(onPressed: _load, child: const Text('重试')),
                if (_rawHtml != null) ...[
                  const SizedBox(height: 4),
                  M3ETextButton(
                    onPressed: _exportRawData,
                    child: const Text('导出上次成功加载的原始数据'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }
    final report = _report!;
    final showGradeStatsHint = _shouldShowGradeStatsHint(report);
    final leftSections = <Widget>[
      if (_fromCache && _cachedAt != null)
        OfflineNotice(savedAt: _cachedAt!, onRetry: _load),
      _buildHero(report),
      // 预览模式没有登录会话，答卷图片无法请求，因此不展示答卷入口。
      if (widget.previewHtml == null && report.answerSheet != null)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [_sectionTitle('答卷'), _buildAnswerSheetSection(report)],
        ),
      // 题型 / 知识点 / 能力属于成绩概况，放在左栏并默认折叠，
      // 避免长文本把成绩概况挤到屏幕外。
      if (report.typeInsightComment != null ||
          report.typeChartUrl != null ||
          report.hasKnowledgeInsight ||
          report.knowledgeChartUrl != null ||
          report.hasAbilityInsight ||
          report.abilityChartUrl != null)
        ReportInsightsCard(
          typeComment: report.typeInsightComment,
          knowledgeStrengths: report.knowledgeStrengths,
          knowledgeWeaknesses: report.knowledgeWeaknesses,
          knowledgeComment: report.knowledgeComment,
          abilityStrengths: report.abilityStrengths,
          abilityWeaknesses: report.abilityWeaknesses,
          abilityComment: report.abilityComment,
          typeChartUrl: report.typeChartUrl,
          knowledgeChartUrl: report.knowledgeChartUrl,
          abilityChartUrl: report.abilityChartUrl,
        ),
    ];
    final rightSections = <Widget>[
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionTitle('卷面作答'),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: showGradeStatsHint
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _buildGradeStatsHint(),
                  )
                : const SizedBox(width: double.infinity),
          ),
          QuestionAnswersSection(
            questions: report.questions,
            answerSheetForm: report.answerSheet,
          ),
        ],
      ),
      if (_hasGainLoss(report))
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [_sectionTitle('得失分分析'), _card(_buildGainLoss(report))],
        ),
      if (report.chartImages.isNotEmpty)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [_sectionTitle('平台图表'), ..._buildChartImages(report)],
        ),
    ];

    // 宽屏：左栏固定显示成绩概况、答卷入口与默认折叠的题型 / 知识点 / 能力，
    // 右栏独立滚动逐题作答、得失分分析与平台图表；左栏过高时可以单独滚动。
    return ReportSplitLayout(
      leftSections: leftSections,
      rightSections: rightSections,
      leftWidth: 380,
      onRefresh: _load,
    );
  }

  Widget _sectionTitle(String title) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(title, style: textTheme.titleMedium),
    );
  }

  Widget _card(Widget child) {
    return M3ESegmentedList(
      itemCount: 1,
      outerRadius: 24,
      padding: const EdgeInsets.all(16),
      itemBuilder: (_, __) => child,
    );
  }

  // ---- 成绩概况 ----

  Widget _buildHero(SubjectReport report) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final useGradeScore =
        EnhancementSettings.instance.isEnabled(
          EnhancementSettings.gradeScorePrimary,
        ) &&
        widget.gradeScore != null;
    final displayScore = useGradeScore ? widget.gradeScore! : report.score;
    final gradeLabel = SubjectScore.formatGradeLabel(
      grade: widget.grade,
      gradeScore: useGradeScore ? null : widget.gradeScore,
    );
    return M3ESegmentedList(
      itemCount: 1,
      outerRadius: 24,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      itemBuilder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          _fmt(displayScore),
                          style: _heroScoreStyle(scheme),
                        ),
                        Text(
                          ' / ${_fmt(report.fullScore)}',
                          style: textTheme.titleMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (useGradeScore)
                          Padding(
                            padding: const EdgeInsets.only(left: 4),
                            child: Text(
                              '等级分',
                              style: textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      useGradeScore
                          ? '卷面 ${_fmt(report.score)} / ${_fmt(report.fullScore)}'
                                ' · 卷面得分率 ${_pct(report.scoreRate)}'
                                ' · 失分 ${_fmt(report.lostScore)}'
                          : '得分率 ${_pct(report.scoreRate)}'
                                ' · 失分 ${_fmt(report.lostScore)}',
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    if (gradeLabel != null || widget.criticalLevel != null) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (gradeLabel != null)
                            LevelTag(
                              label: gradeLabel,
                              background: scheme.tertiaryContainer,
                              foreground: scheme.onTertiaryContainer,
                              icon: Icons.workspace_premium_outlined,
                            ),
                          if (widget.criticalLevel != null)
                            CriticalLevelHint(level: widget.criticalLevel!),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.level != null) ScoreLevelBadge(level: widget.level!),
            ],
          ),
        ],
      ),
    );
  }

  TextStyle _heroScoreStyle(ColorScheme scheme) {
    return const TextStyle().copyWith(
      fontSize: 48,
      height: 1,
      fontWeight: FontWeight.w800,
      color: scheme.onSurface,
      fontVariations: const [
        FontVariation('wght', 800),
        FontVariation('ROND', 100),
        FontVariation('opsz', 48),
      ],
    );
  }

  // ---- 答卷 ----

  void _openAnswerSheet(SubjectReport report) {
    final form = report.answerSheet;
    if (form == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AnswerSheetScreen(title: '我的答卷', form: form),
        settings: const RouteSettings(name: 'Answer Sheet'),
      ),
    );
  }

  Widget _buildAnswerSheetSection(SubjectReport report) {
    return M3ESegmentedList(
      itemCount: 1,
      gap: 2,
      outerRadius: 24,
      onTap: (_) => _openAnswerSheet(report),
      itemBuilder: (_, __) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            const Icon(Icons.assignment_outlined),
            const SizedBox(width: 12),
            const Expanded(child: Text('我的答卷')),
            Text(
              '查看',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right, size: 20),
          ],
        ),
      ),
    );
  }

  // ---- 得失分分析 ----

  bool _hasGainLoss(SubjectReport report) {
    return report.gainLossStats.isNotEmpty ||
        (report.gainLossText ?? '').isNotEmpty;
  }

  Widget _buildGainLoss(SubjectReport report) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final stats = report.gainLossStats;

    String trimComment(String? value) =>
        (value ?? '').trim().replaceAll(RegExp(r'[。；;]+$'), '');
    final typeComment = trimComment(report.typeComment);
    final commentLines = <({IconData icon, String text})>[
      if (typeComment.isNotEmpty)
        (icon: Icons.insights_outlined, text: typeComment),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (stats.isNotEmpty) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < stats.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(child: _gainLossTile(stats[i])),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '共失 ${_fmt(report.lostScore)} 分 · 得分率 ${_pct(report.scoreRate)}',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ] else if ((report.gainLossText ?? '').isNotEmpty)
          Text(report.gainLossText!),
        if (report.questions.isNotEmpty) ...[
          const SizedBox(height: 18),
          Row(
            children: [
              Text('各题得分率', style: textTheme.titleSmall),
              const Spacer(),
              Text(
                '满分 100%',
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ScoreRateChart(questions: report.questions),
        ],
        if (commentLines.isNotEmpty) ...[
          const SizedBox(height: 12),
          Divider(height: 1, color: scheme.outlineVariant),
          const SizedBox(height: 10),
          for (var i = 0; i < commentLines.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(commentLines[i].icon, size: 16, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    commentLines[i].text,
                    style: textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ],
        ],
      ],
    );
  }

  Widget _gainLossTile(GainLossStat stat) {
    final scheme = Theme.of(context).colorScheme;
    final appColors = AppColors.of(context);
    final textTheme = Theme.of(context).textTheme;
    final dotColor = switch (stat.label) {
      '较易' => appColors.success,
      '较难' => scheme.error,
      _ => appColors.warning,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                stat.label,
                style: textTheme.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${_fmt(stat.score)} 分',
            style: textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w800,
              fontVariations: const [FontVariation('wght', 800)],
            ),
          ),
        ],
      ),
    );
  }

  // ---- 图表 ----

  List<Widget> _buildChartImages(SubjectReport report) {
    return [ChartImageGrid(urls: report.chartImages)];
  }

  String _fmt(double v) {
    if (v == v.roundToDouble()) return v.toInt().toString();
    return v.toString();
  }

  String _pct(double rate) {
    final value = rate * 100;
    final text = value == value.roundToDouble()
        ? value.toInt().toString()
        : value.toStringAsFixed(1);
    return '$text%';
  }
}
