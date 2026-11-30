import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:xlf/models/icourse_models.dart';
import 'package:xlf/screens/icourse_attempt_review_screen.dart';
import 'package:xlf/theme/app_theme.dart';

void main() {
  testWidgets('回顾页可以在多次作答之间切换', (tester) async {
    const quiz = IcourseQuiz(id: 10, course: 1, name: '小测', grade: 10);
    const first = IcourseQuizAttempt(
      id: 101,
      quiz: 10,
      userId: 1,
      attempt: 1,
      state: 'finished',
      sumGrades: 8,
    );
    const second = IcourseQuizAttempt(
      id: 102,
      quiz: 10,
      userId: 1,
      attempt: 2,
      state: 'finished',
      sumGrades: 9,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: const IcourseAttemptReviewScreen(
          quiz: quiz,
          attempt: second,
          attempts: [first, second],
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 当前是第 2 次作答，顶栏提供切换入口。
    expect(find.byIcon(Icons.swap_horiz_rounded), findsOneWidget);
    expect(find.textContaining('第 2 次作答'), findsWidgets);

    await tester.tap(find.byIcon(Icons.swap_horiz_rounded));
    await tester.pumpAndSettle();
    expect(find.text('第 1 次作答'), findsOneWidget);

    await tester.tap(find.text('第 1 次作答'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('第 1 次作答'), findsWidgets);
  });
}
