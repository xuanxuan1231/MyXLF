import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:xlf/theme/app_theme.dart';
import 'package:xlf/widgets/icourse_private_token_notice.dart';

void main() {
  testWidgets('评分复核登录提示可以触发重新登录', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: IcoursePrivateTokenNotice(onRelogin: () => tapped = true),
        ),
      ),
    );

    expect(find.text('需要重新登录'), findsOneWidget);
    expect(find.textContaining('使 MyXLF 支持以网页会话形式与其通信'), findsOneWidget);

    await tester.tap(find.text('重新登录'));
    expect(tapped, isTrue);
  });

  testWidgets('登录进行中时重新登录按钮禁用', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: IcoursePrivateTokenNotice(
            onRelogin: () => tapped = true,
            busy: true,
          ),
        ),
      ),
    );

    final button = tester.widget<TextButton>(find.byType(TextButton));
    expect(button.onPressed, isNull);
    expect(tapped, isFalse);
  });
}
