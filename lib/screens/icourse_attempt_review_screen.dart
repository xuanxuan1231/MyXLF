import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../models/icourse_models.dart';
import '../services/app_log.dart';
import '../services/icourse_client.dart';
import '../services/icourse_dispute_service.dart';
import '../services/icourse_links.dart';
import '../services/icourse_telemetry.dart';
import '../services/log_sanitizer.dart';
import '../services/raw_capture.dart';
import '../services/raw_capture_export.dart';
import '../theme/app_theme.dart';
import '../widgets/math_text.dart';
import '../theme/responsive.dart';
import '../widgets/beta_notice.dart';
import '../widgets/icourse_dispute_sheet.dart';
import '../widgets/icourse_private_token_notice.dart';
import '../widgets/icourse_score_style.dart';
import '../widgets/icourse_web_link_button.dart';
import '../widgets/report_page_scaffold.dart';

/// icourse 测验作答回顾：逐题内容、我的作答、正确答案与反馈。
class IcourseAttemptReviewScreen extends StatefulWidget {
  const IcourseAttemptReviewScreen({
    super.key,
    required this.quiz,
    required this.attempt,
    this.attempts = const [],
  });

  final IcourseQuiz quiz;
  final IcourseQuizAttempt attempt;

  /// 同一测验的全部已完成作答，用于在回顾页直接切换。
  final List<IcourseQuizAttempt> attempts;

  @override
  State<IcourseAttemptReviewScreen> createState() =>
      _IcourseAttemptReviewScreenState();
}

enum _QuestionFilter {
  all('全部'),
  full('满分'),
  partial('部分'),
  zero('零分');

  const _QuestionFilter(this.label);

  final String label;
}

class _IcourseAttemptReviewScreenState
    extends State<IcourseAttemptReviewScreen> {
  IcourseAttemptReview? _review;
  bool _loading = true;
  String? _error;
  _QuestionFilter _filter = _QuestionFilter.all;
  late IcourseQuizAttempt _attempt;
  late List<IcourseQuizAttempt> _attempts;

  /// 已处理的评分复核记录；未处理的异议网页端也不返回。
  List<IcourseDisputeRecord> _disputes = const [];
  bool _loadingDisputes = false;
  final Set<int> _submittedSlots = <int>{};
  bool _reloggingIn = false;

  @override
  void initState() {
    super.initState();
    _attempt = widget.attempt;
    _attempts = widget.attempts.isEmpty
        ? <IcourseQuizAttempt>[widget.attempt]
        : [...widget.attempts];
    if (!_attempts.any((attempt) => attempt.id == _attempt.id)) {
      _attempts.insert(0, _attempt);
    }
    _attempts.sort((a, b) => a.attempt.compareTo(b.attempt));
    _load();
  }

  void _switchAttempt(IcourseQuizAttempt attempt) {
    if (attempt.id == _attempt.id) return;
    setState(() {
      _attempt = attempt;
      _review = null;
      _filter = _QuestionFilter.all;
      _disputes = const [];
      _loadingDisputes = false;
      _submittedSlots.clear();
    });
    IcourseTelemetry.attemptReviewOpened(
      quizId: widget.quiz.id,
      attemptId: attempt.id,
    );
    _load();
  }

  Future<void> _exportRawReview() async {
    final review = _review;
    if (review == null || review.rawJson.isEmpty) return;
    final capture = RawCaptureStore.instance.add(
      kind: RawCaptureKind.icourseReview,
      title: widget.quiz.name,
      body: review.rawJson,
      meta: {
        'quiz_id': widget.quiz.id.toString(),
        'attempt_id': _attempt.id.toString(),
      },
    );
    IcourseTelemetry.rawReviewExported(
      quizId: widget.quiz.id,
      attemptId: _attempt.id,
    );
    try {
      final outcome = await RawCaptureActions.share(capture);
      if (!mounted) return;
      final message = switch (outcome.target) {
        FileActionTarget.shared => '已打开系统分享',
        FileActionTarget.saved => '已保存到 ${outcome.path}',
        FileActionTarget.download => '已开始下载原始数据',
      };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
    } catch (e) {
      AppLog.instance.error(
        '导出未来学苑作答数据失败',
        attributes: {'error': sanitizeExceptionText('$e')},
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出失败：$e'), behavior: SnackBarBehavior.floating),
      );
    }
  }

  Future<void> _load() async {
    final startedAt = DateTime.now();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final review = await IcourseClient.instance.fetchAttemptReview(
        _attempt.id,
      );
      IcourseTelemetry.attemptReviewLoaded(
        quizId: widget.quiz.id,
        attemptId: _attempt.id,
        questionCount: review.questions.length,
        durationMs: DateTime.now().difference(startedAt).inMilliseconds,
      );
      if (!mounted) return;
      setState(() {
        _review = review;
        if (review.attempt.id == _attempt.id) {
          _attempt = review.attempt;
        }
        _loading = false;
      });
      if (review.questions.any((question) => question.supportsScoreDispute)) {
        unawaited(_loadDisputes());
      }
    } catch (e) {
      IcourseTelemetry.attemptReviewFailed(
        quizId: widget.quiz.id,
        attemptId: _attempt.id,
        reason: IcourseTelemetry.failureReason(e),
        errorType: IcourseTelemetry.errorType(e),
      );
      AppLog.instance.warn(
        '未来学苑作答回顾加载失败',
        attributes: {'attempt_id': _attempt.id},
      );
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// 加载网页端注入的复核记录。
  ///
  /// 未处理的异议不会出现在网页记录里；这里静默失败，不阻断作答回顾。
  Future<void> _loadDisputes() async {
    final attemptId = _attempt.id;
    if (!IcourseClient.instance.canUseWebPlugin) {
      if (mounted) {
        setState(() {
          _disputes = const [];
          _loadingDisputes = false;
        });
      }
      return;
    }
    if (mounted) setState(() => _loadingDisputes = true);
    try {
      final records = await IcourseDisputeService.instance.fetchHistory(
        attemptId: attemptId,
        courseModule: widget.quiz.courseModule,
      );
      if (!mounted || _attempt.id != attemptId) return;
      setState(() {
        _disputes = records;
        _loadingDisputes = false;
      });
    } catch (e) {
      logDisputeError('加载记录', e);
      if (!mounted || _attempt.id != attemptId) return;
      setState(() => _loadingDisputes = false);
    }
  }

  Future<void> _reloginForDisputes() async {
    if (_reloggingIn) return;
    setState(() => _reloggingIn = true);
    final ok = await reloginIcourseForDisputes(
      context,
      icourseUserId: IcourseClient.instance.profile?.userId.toString(),
    );
    if (!mounted) return;
    setState(() => _reloggingIn = false);
    if (ok) await _load();
  }

  List<IcourseDisputeRecord> _disputesForSlot(int slot) => [
    for (final record in _disputes)
      if (record.slot == slot) record,
  ];

  IcourseDisputeRecord? _latestDisputeForSlot(int slot) {
    final records = _disputesForSlot(slot);
    return records.isEmpty ? null : records.last;
  }

  List<IcourseQuestion> get _questions {
    final all = _review?.questions ?? const <IcourseQuestion>[];
    return switch (_filter) {
      _QuestionFilter.all => all,
      _QuestionFilter.full => all.where((q) => q.isFullMark).toList(),
      _QuestionFilter.partial => all.where((q) => q.isPartial).toList(),
      _QuestionFilter.zero => all.where((q) => q.isZero).toList(),
    };
  }

  int _countOf(_QuestionFilter filter) {
    final all = _review?.questions ?? const <IcourseQuestion>[];
    return switch (filter) {
      _QuestionFilter.all => all.length,
      _QuestionFilter.full => all.where((q) => q.isFullMark).length,
      _QuestionFilter.partial => all.where((q) => q.isPartial).length,
      _QuestionFilter.zero => all.where((q) => q.isZero).length,
    };
  }

  @override
  Widget build(BuildContext context) {
    return ReportPageScaffold(
      title: widget.quiz.name,
      subtitle:
          '第 ${_attempt.attempt} 次作答'
          '${_attempts.length > 1 ? ' · 共 ${_attempts.length} 次' : ''}'
          ' · 未来学苑 (Beta)',
      actions: [
        if (_attempts.length > 1)
          PopupMenuButton<IcourseQuizAttempt>(
            tooltip: '切换作答（共 ${_attempts.length} 次）',
            icon: const Icon(Icons.swap_horiz_rounded),
            onSelected: _switchAttempt,
            itemBuilder: (context) => [
              for (final attempt in _attempts)
                PopupMenuItem<IcourseQuizAttempt>(
                  value: attempt,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        attempt.id == _attempt.id
                            ? Icons.check_circle_rounded
                            : Icons.history_edu_outlined,
                        size: 18,
                        color: attempt.id == _attempt.id
                            ? Theme.of(context).colorScheme.tertiary
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Text('第 ${attempt.attempt} 次作答'),
                      if (attempt.sumGrades != null) ...[
                        const SizedBox(width: 12),
                        Text(
                          formatScoreValue(attempt.sumGrades),
                          style: TextStyle(
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        if (context.isDesktopPlatform)
          IconButton(
            tooltip: '刷新作答回顾',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        if (_review?.rawJson.isNotEmpty == true)
          IconButton(
            tooltip: '导出 API 原始 JSON',
            onPressed: _exportRawReview,
            icon: const Icon(Icons.data_object),
          ),
        IcourseWebLinkButton(uri: IcourseLinks.quizReview(_attempt.id)),
      ],
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: M3ECircularProgressIndicator());
    }
    final error = _error;
    if (error != null) {
      return _ErrorState(message: error, onRetry: _load);
    }
    final review = _review;
    if (review == null) {
      return const Center(child: Text('暂无作答数据'));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final padding = centeredPadding(
          constraints.maxWidth,
          maxWidth: AppLayout.contentMaxWidth,
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            24 + context.floatingNavigationClearance,
          ),
        );
        final questions = _questions;
        return ListView(
          padding: padding,
          children: [
            const BetaNoticeBanner(message: '逐题回顾为 Beta 功能，公式、图片与题型展示可能调整。'),
            if (!IcourseClient.instance.canUseWebPlugin) ...[
              const SizedBox(height: 12),
              IcoursePrivateTokenNotice(
                busy: _reloggingIn,
                onRelogin: _reloginForDisputes,
              ),
            ],
            const SizedBox(height: 12),
            _buildSummaryCard(review),
            if (review.additionalData.isNotEmpty) ...[
              const SizedBox(height: 16),
              for (final data in review.additionalData)
                if (data.content.isNotEmpty) ...[
                  _InfoCard(title: data.title, content: data.content),
                  const SizedBox(height: 12),
                ],
            ],
            const SizedBox(height: 16),
            _buildFilterBar(),
            const SizedBox(height: 12),
            if (review.questions.isEmpty)
              const _EmptyCard(text: '这次作答没有可回顾的题目')
            else if (questions.isEmpty)
              const _EmptyCard(text: '没有符合条件的题目')
            else
              _buildQuestionList(questions),
          ],
        );
      },
    );
  }

  Widget _buildSummaryCard(IcourseAttemptReview review) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final date = _attempt.finishedAt ?? _attempt.startedAt;
    final scoreText = _scoreValueOf(review.grade);
    final numeric = double.tryParse(review.grade.trim());
    final maxGrade = widget.quiz.grade;
    final rate = numeric != null && maxGrade > 0 ? numeric / maxGrade : null;
    final questions = review.questions;
    final fullCount = questions.where((q) => q.isFullMark).length;
    final meta = <String>[
      '本次成绩',
      if (rate != null) '得分率 ${_pct(rate)}',
      if (date != null) _formatDateTime(date),
    ].join(' · ');

    // 与课程总评卡一致：大号分数 + 「/ 满分」，指标行放在下方。
    // 作答回顾的卡片更窄，字号略小，但字重与字体轴保持一致。
    return M3ESegmentedList(
      itemCount: 1,
      outerRadius: 24,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      itemBuilder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  scoreText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: icourseHeroScoreStyle(scheme, fontSize: 42),
                ),
              ),
              if (maxGrade > 0 && numeric != null)
                Text(
                  ' / ${formatScoreValue(maxGrade)}',
                  style: textTheme.titleMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            meta,
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (questions.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                _SummaryPill(
                  label: '题目',
                  value: '${questions.length}',
                  icon: Icons.list_alt,
                ),
                const SizedBox(width: 10),
                _SummaryPill(
                  label: '满分题',
                  value: '$fullCount',
                  icon: Icons.check_circle_outline,
                ),
                const SizedBox(width: 10),
                _SummaryPill(
                  label: '状态',
                  value: _attempt.isFinished ? '已完成' : '进行中',
                  icon: Icons.flag_outlined,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFilterBar() {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final filters = _QuestionFilter.values;

    return M3ESegmentedRow(
      outerRadius: 24,
      innerRadius: 4,
      gap: 2,
      padding: EdgeInsets.zero,
      selectedColor: scheme.primaryContainer,
      selectedRadius: 20,
      isSelected: (index) => filters[index] == _filter,
      onTap: (index) => setState(() => _filter = filters[index]),
      isEnabled: (index) => _countOf(filters[index]) > 0,
      semanticLabelBuilder: (index) {
        final filter = filters[index];
        return '${filter.label}，${_countOf(filter)} 题';
      },
      children: [
        for (final filter in filters)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  filter.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelMedium?.copyWith(
                    color: filter == _filter
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '${_countOf(filter)}',
                  style: textTheme.titleSmall?.copyWith(
                    color: filter == _filter
                        ? scheme.onPrimaryContainer
                        : scheme.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildQuestionList(List<IcourseQuestion> questions) {
    return M3ESegmentedList(
      itemCount: questions.length,
      outerRadius: 24,
      innerRadius: 4,
      gap: 2,
      padding: EdgeInsets.zero,
      onTap: (index) => _showQuestionDetails(questions[index]),
      itemBuilder: (_, index) {
        final question = questions[index];
        return _QuestionRow(
          question: question,
          dispute: _latestDisputeForSlot(question.slot),
          disputeSubmitted: _submittedSlots.contains(question.slot),
        );
      },
    );
  }

  void _showQuestionDetails(IcourseQuestion question) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final status = _statusOf(context, question);
    final feedback = _feedbackOf(question);
    final disputeRecords = _disputesForSlot(question.slot);

    showM3EModalBottomSheet<void>(
      context: context,
      constraints: context.useSideNavigation
          ? const BoxConstraints(maxWidth: 680)
          : null,
      builder: (_) => M3EBottomSheet(
        showDragHandle: true,
        title: Row(
          children: [
            Flexible(
              child: Text(
                '第 ${question.questionNumber} 题',
                style: textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 8),
            _Tag(
              text: question.typeLabel,
              background: scheme.secondaryContainer,
              foreground: scheme.onSecondaryContainer,
            ),
          ],
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _StatusBadge(status: status, size: 40, iconSize: 22),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      status.label,
                      style: textTheme.titleMedium?.copyWith(
                        color: status.color,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  _ScoreText(question: question, large: true),
                ],
              ),
              if (question.content.questionText.isNotEmpty) ...[
                const SizedBox(height: 16),
                _Block(
                  label: '题目',
                  child: _QuestionMathText(
                    question.content.questionText,
                    style: textTheme.bodyMedium,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              if (question.content.options.isNotEmpty)
                _OptionsBlock(options: question.content.options)
              else if (question.content.orderingItems.isNotEmpty)
                _OrderingBlock(
                  items: question.content.orderingItems,
                  correctOrder: question.content.correctOrder,
                )
              else if (question.content.myAnswer.isNotEmpty ||
                  question.content.correctAnswer.isNotEmpty)
                _AnswerBlock(question: question, status: status),
              if (question.content.markers.isNotEmpty) ...[
                const SizedBox(height: 12),
                _MarkersBlock(markers: question.content.markers),
              ],
              if (disputeRecords.isNotEmpty) ...[
                const SizedBox(height: 12),
                _DisputeHistoryPanel(
                  records: disputeRecords,
                  footer: _canRequestReview(question)
                      ? _DisputeActionButton(
                          submitted: _submittedSlots.contains(question.slot),
                          onPressed: () => _openDisputeDialog(question),
                        )
                      : null,
                ),
              ] else if (_canRequestReview(question)) ...[
                const SizedBox(height: 12),
                if (_loadingDisputes) ...[
                  Row(
                    children: [
                      M3ECircularProgressIndicator(
                        size: 16,
                        strokeWidth: 2,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '正在加载复核记录…',
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                ],
                _DisputeActionButton(
                  submitted: _submittedSlots.contains(question.slot),
                  onPressed: () => _openDisputeDialog(question),
                ),
              ],
              if (feedback.isNotEmpty) ...[
                const SizedBox(height: 12),
                _Block(
                  label: '反馈',
                  child: _QuestionMathText(
                    feedback,
                    style: textTheme.bodyMedium,
                  ),
                ),
              ],
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  bool _canRequestReview(IcourseQuestion question) =>
      _attempt.isFinished && question.supportsScoreDispute;

  int _questionIdOf(IcourseQuestion question) {
    if (_attempt.uniqueId > 0) return _attempt.uniqueId;
    final match =
        RegExp(r'id="question-(\d+)-').firstMatch(question.html) ??
        RegExp(r'q(\d+):').firstMatch(question.html);
    return int.tryParse(match?.group(1) ?? '') ?? 0;
  }

  Future<void> _openDisputeDialog(IcourseQuestion question) async {
    if (!mounted) return;
    if (!IcourseClient.instance.canUseWebPlugin) {
      await _showReloginRequired();
      return;
    }
    final questionId = _questionIdOf(question);
    final courseModule = widget.quiz.courseModule;
    if (courseModule <= 0 || questionId <= 0) {
      _showSnackBar('无法确定该题的课程信息，请稍后重试');
      return;
    }
    final submitted = await showM3EModalBottomSheet<bool>(
      context: context,
      constraints: context.useSideNavigation
          ? const BoxConstraints(maxWidth: 680)
          : null,
      // buildIcourseDisputeSheet 直接返回 M3EBottomSheet，避免
      // showM3EModalBottomSheet 再包一层、导致内边距翻倍。
      builder: (_) => buildIcourseDisputeSheet(
        question: question,
        onSubmit: (grade, comment) =>
            IcourseDisputeService.instance.submitDispute(
              courseModule: courseModule,
              attemptId: _attempt.id,
              slot: question.slot,
              questionId: questionId,
              selfGrade: grade,
              selfComment: comment,
            ),
      ),
    );
    if (!mounted || submitted != true) return;
    setState(() => _submittedSlots.add(question.slot));
    _showSnackBar('异议通知已成功发送，等待课程教师处理');
    unawaited(_loadDisputes());
  }

  Future<void> _showReloginRequired() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('需要重新登录'),
        content: const Text(
          'MyXLF 需要以网页会话形式提交评分复核。这需要你重新登录一次'
          '未来学苑，获取用于自动登录网页会话的凭证。通常只需要执行一次'
          '重登录操作。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('重新登录'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _reloginForDisputes();
    }
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }
}

class _DisputeActionButton extends StatelessWidget {
  const _DisputeActionButton({
    required this.submitted,
    required this.onPressed,
  });

  final bool submitted;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.tonalIcon(
        onPressed: submitted ? null : onPressed,
        icon: Icon(
          submitted
              ? Icons.check_circle_outline_rounded
              : Icons.rate_review_outlined,
          size: 20,
        ),
        label: Text(submitted ? '已提交，等待老师处理' : '评分复核'),
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
    );
  }
}

class _DisputeHistoryPanel extends StatefulWidget {
  const _DisputeHistoryPanel({required this.records, this.footer});

  final List<IcourseDisputeRecord> records;
  final Widget? footer;

  @override
  State<_DisputeHistoryPanel> createState() => _DisputeHistoryPanelState();
}

class _DisputeHistoryPanelState extends State<_DisputeHistoryPanel> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final appColors = AppColors.of(context);
    final textTheme = Theme.of(context).textTheme;
    final latest = widget.records.last;
    final color = switch (latest.status) {
      IcourseDisputeStatus.processed => appColors.success,
      IcourseDisputeStatus.rejected => scheme.error,
      IcourseDisputeStatus.pending => appColors.warning,
    };
    final summary =
        '${formatScoreValue(latest.originalGrade)} → '
        '${formatScoreValue(latest.teacherGrade)}';

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
                child: Row(
                  children: [
                    Icon(
                      Icons.history_rounded,
                      size: 18,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '评分复核记录',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _Tag(
                      text: latest.status.label,
                      background: color.withValues(alpha: 0.14),
                      foreground: color,
                    ),
                    const Spacer(),
                    Text(
                      summary,
                      style: textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 2),
                    AnimatedRotation(
                      turns: _expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: Icon(
                        Icons.expand_more_rounded,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Divider(height: 1, color: scheme.outlineVariant),
                  for (var i = 0; i < widget.records.length; i++) ...[
                    const SizedBox(height: 10),
                    _DisputeRecordView(record: widget.records[i]),
                    if (i < widget.records.length - 1) ...[
                      const SizedBox(height: 12),
                      Divider(height: 1, color: scheme.outlineVariant),
                    ],
                  ],
                ],
              ),
            ),
          if (widget.footer != null) ...[
            Divider(height: 1, color: scheme.outlineVariant),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: widget.footer!,
            ),
          ],
        ],
      ),
    );
  }
}

class _DisputeRecordView extends StatelessWidget {
  const _DisputeRecordView({required this.record});

  final IcourseDisputeRecord record;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _DisputeScore(
                label: '原始分',
                value: formatScoreValue(record.originalGrade),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Icon(
                Icons.arrow_forward_rounded,
                size: 15,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            ),
            Expanded(
              child: _DisputeScore(
                label: '自评分',
                value: formatScoreValue(record.selfGrade),
                placeholder: '未填写',
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Icon(
                Icons.arrow_forward_rounded,
                size: 15,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            ),
            Expanded(
              child: _DisputeScore(
                label: '处理分',
                value: formatScoreValue(record.teacherGrade),
                placeholder: '待处理',
                highlight: true,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _DisputeField(label: '原始评语', text: record.originalComment),
        const SizedBox(height: 8),
        _DisputeField(label: '学生说明', text: record.selfComment),
        const SizedBox(height: 8),
        _DisputeField(label: '教师评语', text: record.teacherComment),
      ],
    );
  }
}

class _DisputeScore extends StatelessWidget {
  const _DisputeScore({
    required this.label,
    required this.value,
    this.placeholder,
    this.highlight = false,
  });

  final String label;
  final String value;
  final String? placeholder;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final isEmpty = value == '—' && placeholder != null;
    return Column(
      children: [
        Text(
          label,
          style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 2),
        Text(
          isEmpty ? placeholder! : value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w800,
            color: highlight ? scheme.primary : scheme.onSurface,
          ),
        ),
      ],
    );
  }
}

class _DisputeField extends StatelessWidget {
  const _DisputeField({required this.label, required this.text});

  final String label;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final value = text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 2),
        if (value.isEmpty)
          Text(
            '无',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          )
        else
          _QuestionMathText(value, style: textTheme.bodySmall),
      ],
    );
  }
}

class _QuestionRow extends StatelessWidget {
  const _QuestionRow({
    required this.question,
    this.dispute,
    this.disputeSubmitted = false,
  });

  final IcourseQuestion question;
  final IcourseDisputeRecord? dispute;
  final bool disputeSubmitted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final status = _statusOf(context, question);
    final content = question.content;
    final optionLabels = content.options
        .where((option) => option.label.isNotEmpty)
        .toList();
    final disputeTag = _disputeTagStyle(context, dispute, disputeSubmitted);
    final supportingText = optionLabels.isEmpty
        ? null
        : SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < optionLabels.length; i++) ...[
                  if (i > 0) const SizedBox(width: 4),
                  _OptionLetterChip(option: optionLabels[i]),
                ],
              ],
            ),
          );

    return M3EListItem(
      contentPadding: const EdgeInsets.fromLTRB(14, 9, 12, 9),
      leading: _StatusBadge(status: status, size: 32, iconSize: 18),
      headline: Wrap(
        spacing: 6,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '第 ${question.questionNumber} 题',
            style: textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
          ),
          _Tag(
            text: question.typeLabel,
            background: scheme.secondaryContainer,
            foreground: scheme.onSecondaryContainer,
          ),
          if (disputeTag != null)
            _Tag(
              text: disputeTag.label,
              background: disputeTag.background,
              foreground: disputeTag.foreground,
            ),
        ],
      ),
      supportingText: supportingText,
      trailing: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          _ScoreText(question: question),
          const SizedBox(height: 1),
          Icon(
            Icons.chevron_right_rounded,
            size: 16,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ],
      ),
    );
  }
}

class _DisputeTag {
  const _DisputeTag({
    required this.label,
    required this.background,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color foreground;
}

_DisputeTag? _disputeTagStyle(
  BuildContext context,
  IcourseDisputeRecord? dispute,
  bool submitted,
) {
  if (dispute == null && !submitted) return null;
  final scheme = Theme.of(context).colorScheme;
  final appColors = AppColors.of(context);
  if (dispute == null) {
    return _DisputeTag(
      label: '待处理',
      background: appColors.warning.withValues(alpha: 0.16),
      foreground: appColors.warning,
    );
  }
  final (label, color) = switch (dispute.status) {
    IcourseDisputeStatus.processed => ('已复核', appColors.success),
    IcourseDisputeStatus.rejected => ('已驳回', scheme.error),
    IcourseDisputeStatus.pending => ('待处理', appColors.warning),
  };
  return _DisputeTag(
    label: label,
    background: color.withValues(alpha: 0.14),
    foreground: color,
  );
}

/// 选择题的选项行已经标出正确答案时，去掉解析开头重复的「【答案】」行。
String _feedbackOf(IcourseQuestion question) {
  final feedback = question.content.feedback.trim();
  if (question.content.options.isEmpty) return feedback;
  // 只删纯选项字母的答案行；含公式或文字时保留，避免误删解析。
  return feedback.replaceFirst(RegExp(r'^【答案】[A-Ha-h、,，\s]*\n+'), '').trim();
}

class _AnswerBlock extends StatelessWidget {
  const _AnswerBlock({required this.question, required this.status});

  final IcourseQuestion question;
  final _QuestionStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = question.content;
    final hasCorrect = content.correctAnswer.isNotEmpty;
    final myAnswer = content.myAnswer.isEmpty ? '未作答' : content.myAnswer;

    // 简答题的答案（通常是图片）直接放在「我的作答」卡片里，
    // 不再外套一层 M3ESegmentedList，避免出现两层卡片。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _AnswerBox(
          label: '我的作答',
          value: myAnswer,
          valueColor: status.color,
          background: status.background,
        ),
        if (hasCorrect) ...[
          const SizedBox(height: 10),
          _AnswerBox(
            label: '正确答案',
            value: content.correctAnswer,
            valueColor: scheme.onSurface,
            background: scheme.surfaceContainerHighest,
          ),
        ],
      ],
    );
  }
}

class _OptionsBlock extends StatelessWidget {
  const _OptionsBlock({required this.options});

  final List<IcourseAnswerOption> options;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '选项',
          style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        for (var i = 0; i < options.length; i++)
          _OptionRow(
            option: options[i],
            isFirst: i == 0,
            isLast: i == options.length - 1,
          ),
      ],
    );
  }
}

/// 单个选项：左侧字母徽标，中间正文，右侧状态文字。
///
/// 状态约定：
/// - 未选中的正确项：绿色描边 + 「正确答案」；
/// - 选中的正确项：绿色描边 + 绿色浅底 + 「选择正确」；
/// - 选中的错误项：红色描边 + 红色浅底 + 「选择错误」；
/// - 其余选项：普通底色，无描边、无状态文字。
class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.option,
    required this.isFirst,
    required this.isLast,
  });

  final IcourseAnswerOption option;
  final bool isFirst;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final isCorrect = option.correct;
    final isWrong = option.isSelectedWrong;
    final visual = _optionVisual(context, option);
    final accent = visual.accent;
    final fill = visual.fill;
    final border = visual.border;
    final statusLabel = visual.statusLabel;

    // 首尾项使用大圆角，中间项保持小圆角，与列表的分段样式一致。
    const outer = Radius.circular(18);
    const inner = Radius.circular(4);
    final radius = BorderRadius.only(
      topLeft: isFirst ? outer : inner,
      topRight: isFirst ? outer : inner,
      bottomLeft: isLast ? outer : inner,
      bottomRight: isLast ? outer : inner,
    );

    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 2),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 9, 12, 9),
        decoration: BoxDecoration(
          color: fill,
          border: border == null ? null : Border.all(color: border),
          borderRadius: radius,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _OptionLabel(label: option.label, color: accent),
            const SizedBox(width: 10),
            Expanded(
              child: _QuestionMathText(
                option.body,
                imageAlignment: Alignment.centerLeft,
                style: textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurface,
                  fontWeight: isCorrect || isWrong
                      ? FontWeight.w500
                      : FontWeight.w400,
                ),
              ),
            ),
            if (statusLabel != null) ...[
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Text(
                  statusLabel,
                  style: textTheme.labelMedium?.copyWith(
                    color: accent,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _OptionVisual {
  const _OptionVisual({
    required this.accent,
    required this.fill,
    required this.border,
    required this.statusLabel,
  });

  final Color accent;
  final Color fill;
  final Color? border;
  final String? statusLabel;
}

_OptionVisual _optionVisual(BuildContext context, IcourseAnswerOption option) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  final appColors = AppColors.of(context);
  final isDark = theme.brightness == Brightness.dark;

  final isCorrect = option.correct;
  final isWrong = option.isSelectedWrong;
  final isSelected = option.selected;

  // 浅色主题下把绿色压深一档，保证小字号状态文字的对比度。
  final successColor = isDark
      ? appColors.success
      : Color.alphaBlend(
          Colors.black.withValues(alpha: 0.24),
          appColors.success,
        );
  final accent = isWrong
      ? scheme.error
      : (isCorrect ? successColor : scheme.onSurfaceVariant);
  final fill = isWrong
      ? scheme.errorContainer
      : (isCorrect && isSelected
            ? Color.alphaBlend(
                appColors.success.withValues(alpha: isDark ? 0.22 : 0.14),
                scheme.surfaceContainerLowest,
              )
            : scheme.surfaceContainer);
  final border = isWrong
      ? scheme.error.withValues(alpha: 0.7)
      : (isCorrect ? successColor.withValues(alpha: 0.8) : null);
  final statusLabel = isWrong
      ? '选择错误'
      : (isCorrect ? (isSelected ? '选择正确' : '正确答案') : null);
  return _OptionVisual(
    accent: accent,
    fill: fill,
    border: border,
    statusLabel: statusLabel,
  );
}

/// 列表项内的选项字母：沿用 Sheet 中选项行的颜色、描边与填充。
class _OptionLetterChip extends StatelessWidget {
  const _OptionLetterChip({required this.option});

  final IcourseAnswerOption option;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final visual = _optionVisual(context, option);
    final border = visual.border;
    return Container(
      width: 24,
      height: 24,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: visual.fill,
        border: border == null ? null : Border.all(color: border),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        option.label,
        style: textTheme.labelMedium?.copyWith(
          color: visual.accent,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// 选项字母徽标：统一使用同色浅底，颜色表示作答状态。
class _OptionLabel extends StatelessWidget {
  const _OptionLabel({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (label.isEmpty) return const SizedBox.shrink();
    final textTheme = Theme.of(context).textTheme;
    return Container(
      width: 24,
      height: 24,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        label,
        style: textTheme.labelMedium?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _OrderingBlock extends StatelessWidget {
  const _OrderingBlock({required this.items, required this.correctOrder});

  final List<IcourseOrderingItem> items;
  final List<String> correctOrder;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final appColors = AppColors.of(context);

    (IconData, Color, String?) itemState(IcourseOrderingItem item) {
      return switch (item.state) {
        IcourseOrderingState.correct => (
          Icons.check_circle_rounded,
          appColors.success,
          null,
        ),
        IcourseOrderingState.partial => (
          Icons.remove_circle_outline_rounded,
          appColors.warning,
          item.fraction == null ? null : '${(item.fraction! * 100).round()}%',
        ),
        IcourseOrderingState.incorrect => (
          Icons.cancel_rounded,
          scheme.error,
          null,
        ),
        IcourseOrderingState.neutral => (
          Icons.radio_button_unchecked_rounded,
          scheme.onSurfaceVariant,
          null,
        ),
      };
    }

    return M3ESegmentedList(
      itemCount: 1,
      outerRadius: 18,
      padding: const EdgeInsets.all(14),
      itemBuilder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '我的顺序',
            style: textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          for (var i = 0; i < items.length; i++) ...[
            Builder(
              builder: (context) {
                final item = items[i];
                final (icon, color, suffix) = itemState(item);
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 22,
                        child: Text(
                          '${i + 1}.',
                          style: textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Icon(icon, size: 17, color: color),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _QuestionMathText(
                          item.text,
                          style: textTheme.bodyMedium,
                        ),
                      ),
                      if (suffix != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          suffix,
                          style: textTheme.labelSmall?.copyWith(
                            color: color,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
          if (correctOrder.isNotEmpty) ...[
            const SizedBox(height: 10),
            Divider(height: 1, color: scheme.outlineVariant),
            const SizedBox(height: 10),
            Text(
              '正确顺序',
              style: textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            for (var i = 0; i < correctOrder.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 22,
                      child: Text(
                        '${i + 1}.',
                        style: textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Expanded(
                      child: _QuestionMathText(
                        correctOrder[i],
                        style: textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _MarkersBlock extends StatelessWidget {
  const _MarkersBlock({required this.markers});

  final List<String> markers;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return M3ESegmentedList(
      itemCount: 1,
      outerRadius: 18,
      padding: const EdgeInsets.all(14),
      itemBuilder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '本题标记',
            style: textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final marker in markers)
                _Tag(
                  text: marker,
                  background: scheme.surfaceContainerHighest,
                  foreground: scheme.onSurfaceVariant,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AnswerBox extends StatelessWidget {
  const _AnswerBox({
    required this.label,
    required this.value,
    required this.valueColor,
    required this.background,
  });

  final String label;
  final String value;
  final Color valueColor;
  final Color background;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          _QuestionMathText(
            value,
            style: textTheme.titleMedium?.copyWith(
              color: valueColor,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _Block extends StatelessWidget {
  const _Block({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return M3ESegmentedList(
      itemCount: 1,
      outerRadius: 18,
      padding: const EdgeInsets.all(14),
      itemBuilder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          child,
        ],
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.title, required this.content});

  final String title;
  final String content;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return M3ESegmentedList(
      itemCount: 1,
      outerRadius: 18,
      padding: const EdgeInsets.all(14),
      itemBuilder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title.isEmpty ? '说明' : title,
            style: textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          _QuestionMathText(content, style: textTheme.bodyMedium),
        ],
      ),
    );
  }
}

class _QuestionMathText extends StatelessWidget {
  const _QuestionMathText(
    this.text, {
    this.style,
    this.imageAlignment = Alignment.center,
  });

  final String text;
  final TextStyle? style;
  final Alignment imageAlignment;

  @override
  Widget build(BuildContext context) {
    return MathText(
      text,
      style: style,
      resolveImageUrl: IcourseClient.instance.authenticatedFileUrl,
      imageAlignment: imageAlignment,
    );
  }
}

class _SummaryPill extends StatelessWidget {
  const _SummaryPill({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

_QuestionStatus _statusOf(BuildContext context, IcourseQuestion question) {
  final scheme = Theme.of(context).colorScheme;
  final appColors = AppColors.of(context);
  if (question.isFullMark) {
    return _QuestionStatus(
      label: question.statusLabel,
      icon: Icons.check_rounded,
      color: appColors.success,
      background: appColors.success.withValues(alpha: 0.14),
    );
  }
  final stateClass = question.stateClass.toLowerCase();
  if (stateClass.contains('notanswered') || question.state == 'gaveup') {
    return _QuestionStatus(
      label: question.statusLabel,
      icon: Icons.remove_rounded,
      color: scheme.onSurfaceVariant,
      background: scheme.surfaceContainerHighest,
    );
  }
  if (question.isZero) {
    return _QuestionStatus(
      label: question.statusLabel,
      icon: Icons.close_rounded,
      color: scheme.error,
      background: scheme.errorContainer,
    );
  }
  return _QuestionStatus(
    label: question.statusLabel,
    icon: Icons.remove_rounded,
    color: appColors.warning,
    background: appColors.warning.withValues(alpha: 0.16),
  );
}

class _QuestionStatus {
  const _QuestionStatus({
    required this.label,
    required this.icon,
    required this.color,
    required this.background,
  });

  final String label;
  final IconData icon;
  final Color color;
  final Color background;
}

class _ScoreText extends StatelessWidget {
  const _ScoreText({required this.question, this.large = false});

  final IcourseQuestion question;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final status = _statusOf(context, question);

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          formatScoreValue(question.displayMark),
          style: large
              ? icourseScoreNumberStyle(
                  scheme,
                  textTheme,
                  fontSize: 28,
                  color: status.color,
                )
              : textTheme.titleMedium?.copyWith(
                  color: status.color,
                  fontWeight: FontWeight.w800,
                  height: 1,
                ),
        ),
        Text(
          '/${formatScoreValue(question.maxMark)}',
          style: (large ? textTheme.bodyMedium : textTheme.labelSmall)
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({
    required this.status,
    required this.size,
    required this.iconSize,
  });

  final _QuestionStatus status;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: status.background,
        shape: BoxShape.circle,
      ),
      child: Icon(status.icon, size: iconSize, color: status.color),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({
    required this.text,
    required this.background,
    required this.foreground,
  });

  final String text;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: textTheme.labelSmall?.copyWith(
          color: foreground,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return M3ESegmentedList(
      itemCount: 1,
      outerRadius: 24,
      padding: const EdgeInsets.all(18),
      itemBuilder: (_, __) => Row(
        children: [
          Icon(Icons.inbox_outlined, size: 20, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Text(text, style: TextStyle(color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 48,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(message, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              M3EFilledButton(onPressed: onRetry, child: const Text('重试')),
            ],
          ),
        ),
      ),
    );
  }
}

String _scoreValueOf(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return '—';
  if (text.toLowerCase() == 'notyetgraded') return '未评分';
  final value = double.tryParse(text);
  return value == null ? text : formatScoreValue(value);
}

String _pct(double rate) {
  final value = rate * 100;
  final text = value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toStringAsFixed(1);
  return '$text%';
}

String _formatDateTime(DateTime date) {
  final local = date.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}/${two(local.month)}/${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
