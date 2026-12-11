import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../models/icourse_models.dart';
import '../services/icourse_client.dart';
import '../services/icourse_dispute_service.dart';
import 'icourse_score_style.dart';

/// 构建「提交成绩异议」的底部 Sheet。
///
/// 这里必须直接返回 [M3EBottomSheet]。`showM3EModalBottomSheet` 只会在
/// builder 的返回值本身是 [M3EBottomSheet] 时跳过自动包裹；如果返回的是
/// 普通 Widget，它会再包一层带 24dp 内边距的 [M3EBottomSheet]，使表单
/// 比题目详情 Sheet 明显更窄、更靠内。
Widget buildIcourseDisputeSheet({
  required IcourseQuestion question,
  required Future<IcourseDisputeSubmitResult> Function(
    double? grade,
    String comment,
  )
  onSubmit,
}) {
  return M3EBottomSheet(
    showDragHandle: true,
    title: const Text('提交成绩异议'),
    child: IcourseDisputeForm(question: question, onSubmit: onSubmit),
  );
}

/// 提交成绩异议的表单内容。
///
/// 只负责内容本身，不创建 [M3EBottomSheet]，以便外层 Sheet 由
/// [buildIcourseDisputeSheet] 直接构建。
class IcourseDisputeForm extends StatefulWidget {
  const IcourseDisputeForm({
    super.key,
    required this.question,
    required this.onSubmit,
  });

  final IcourseQuestion question;
  final Future<IcourseDisputeSubmitResult> Function(
    double? grade,
    String comment,
  )
  onSubmit;

  @override
  State<IcourseDisputeForm> createState() => _IcourseDisputeFormState();
}

class _IcourseDisputeFormState extends State<IcourseDisputeForm> {
  final TextEditingController _gradeController = TextEditingController();
  final TextEditingController _commentController = TextEditingController();
  bool _submitting = false;
  String? _error;
  late final double _maxGrade;
  late double _sliderValue;

  @override
  void initState() {
    super.initState();
    _maxGrade = widget.question.maxMark ?? 0;
    if (_maxGrade > 0) {
      final initial = (widget.question.displayMark ?? 0)
          .clamp(0.0, _maxGrade)
          .toDouble();
      _sliderValue = initial;
      _gradeController.text = formatScoreValue(initial);
    } else {
      _sliderValue = 0;
    }
  }

  @override
  void dispose() {
    _gradeController.dispose();
    _commentController.dispose();
    super.dispose();
  }

  void _onSliderChanged(double value) {
    final rounded = (value * 10).round() / 10;
    setState(() {
      _sliderValue = rounded;
      _gradeController.text = formatScoreValue(rounded);
      _error = null;
    });
  }

  void _onGradeChanged(String text) {
    final value = double.tryParse(text.trim());
    if (value != null && value >= 0 && value <= _maxGrade) {
      setState(() => _sliderValue = value);
    } else if (_error != null) {
      setState(() => _error = null);
    }
  }

  Future<void> _submit() async {
    final text = _gradeController.text.trim();
    double? grade;
    if (text.isNotEmpty) {
      grade = double.tryParse(text);
      if (grade == null) {
        setState(() => _error = '请输入有效的数字。');
        return;
      }
      if (grade < 0) {
        setState(() => _error = '自评分不能小于 0。');
        return;
      }
      if (_maxGrade > 0 && grade > _maxGrade) {
        setState(() => _error = '自评分不能超过该题满分 ${formatScoreValue(_maxGrade)}。');
        return;
      }
    } else if (_maxGrade > 0) {
      grade = _sliderValue;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final result = await widget.onSubmit(
        grade,
        _commentController.text.trim(),
      );
      if (!mounted) return;
      if (result.success) {
        Navigator.of(context).pop(true);
      } else {
        setState(() {
          _submitting = false;
          _error = result.message;
        });
      }
    } on IcourseException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '提交失败，请稍后重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final hasSlider = _maxGrade > 0;
    return SingleChildScrollView(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '自评分',
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (hasSlider)
                      Text(
                        '满分 ${formatScoreValue(_maxGrade)}',
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 104,
                child: TextField(
                  controller: _gradeController,
                  enabled: !_submitting,
                  textAlign: TextAlign.end,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                  ),
                  onChanged: _onGradeChanged,
                ),
              ),
            ],
          ),
          if (hasSlider) ...[
            const SizedBox(height: 8),
            M3ESlider(
              value: _sliderValue,
              max: _maxGrade,
              label: formatScoreValue(_sliderValue),
              onChanged: _submitting ? null : _onSliderChanged,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
          const SizedBox(height: 20),
          TextField(
            controller: _commentController,
            enabled: !_submitting,
            minLines: 3,
            maxLines: 5,
            textInputAction: TextInputAction.newline,
            decoration: const InputDecoration(
              labelText: '说明',
              hintText: '补充说明（可选）',
              alignLabelWithHint: true,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _submitting ? null : _submit,
            child: _submitting
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: scheme.onPrimary,
                    ),
                  )
                : const Text('确认提交'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
