import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import 'package:xlf/models/icourse_models.dart';
import 'package:xlf/services/icourse_dispute_service.dart';
import 'package:xlf/theme/app_theme.dart';
import 'package:xlf/widgets/icourse_dispute_sheet.dart';

void main() {
  final question = IcourseQuestion(
    slot: 1,
    type: 'essay',
    questionNumber: '1',
    html: '<div class="qtext">请简述你的观点。</div>',
    mark: 6,
    maxMark: 10,
  );

  Future<void> openSheet(
    WidgetTester tester, {
    Future<IcourseDisputeSubmitResult> Function(double?, String)? onSubmit,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () {
                  showM3EModalBottomSheet<void>(
                    context: context,
                    constraints: const BoxConstraints(maxWidth: 680),
                    builder: (ctx) => buildIcourseDisputeSheet(
                      question: question,
                      onSubmit:
                          onSubmit ??
                          (grade, comment) async =>
                              const IcourseDisputeSubmitResult(
                                success: true,
                                message: '',
                              ),
                    ),
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  testWidgets('提交成绩异议 Sheet 只嵌套一层，内容与题目 Sheet 对齐', (tester) async {
    await openSheet(tester);

    // showM3EModalBottomSheet 没再套一层，否则这里会找到两个。
    expect(find.byType(M3EBottomSheet), findsOneWidget);
    expect(find.text('提交成绩异议'), findsOneWidget);
    expect(find.textContaining('第 1 题 ·'), findsNothing);

    final sheet = tester.getRect(find.byType(M3EBottomSheet));
    final gradeLabel = tester.getRect(find.text('自评分'));
    final gradeField = tester.getRect(find.byType(TextField).first);
    final commentField = tester.getRect(find.byType(TextField).last);
    final submitButton = tester.getRect(
      find.widgetWithText(FilledButton, '确认提交'),
    );

    // M3EBottomSheet 默认左右内边距为 24dp。
    expect(gradeLabel.left, closeTo(sheet.left + 24, 0.01));
    expect(gradeField.right, closeTo(sheet.right - 24, 0.01));
    expect(commentField.left, closeTo(sheet.left + 24, 0.01));
    expect(commentField.right, closeTo(sheet.right - 24, 0.01));
    expect(submitButton.left, closeTo(sheet.left + 24, 0.01));
    expect(submitButton.right, closeTo(sheet.right - 24, 0.01));
  });

  testWidgets('自评分超出满分时阻止提交', (tester) async {
    double? submittedGrade;
    await openSheet(
      tester,
      onSubmit: (grade, comment) async {
        submittedGrade = grade;
        return const IcourseDisputeSubmitResult(success: true, message: '');
      },
    );

    await tester.enterText(find.byType(TextField).first, '11');
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();

    expect(find.textContaining('不能超过该题满分'), findsOneWidget);
    expect(submittedGrade, isNull);
  });

  testWidgets('提交时带上自评分与说明', (tester) async {
    double? submittedGrade;
    String? submittedComment;
    await openSheet(
      tester,
      onSubmit: (grade, comment) async {
        submittedGrade = grade;
        submittedComment = comment;
        return const IcourseDisputeSubmitResult(success: true, message: '');
      },
    );

    await tester.enterText(find.byType(TextField).first, '7.5');
    await tester.enterText(find.byType(TextField).last, '步骤分应更高');
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();

    expect(submittedGrade, 7.5);
    expect(submittedComment, '步骤分应更高');
  });
}
