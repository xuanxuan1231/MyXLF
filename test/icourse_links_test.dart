import 'package:flutter_test/flutter_test.dart';
import 'package:xlf/config.dart';
import 'package:xlf/services/icourse_links.dart';

void main() {
  final base = Uri.parse(kIcourseBaseUrl);

  group('未来学苑网页地址', () {
    test('课程总成绩指向成绩册概览', () {
      final uri = IcourseLinks.courseOverviewGrades;
      expect(uri.origin, base.origin);
      expect(uri.path, '${base.path}/grade/report/overview/index.php');
    });

    test('课程主页带上课程 ID', () {
      final uri = IcourseLinks.course(42);
      expect(uri.origin, base.origin);
      expect(uri.path, '${base.path}/course/view.php');
      expect(uri.queryParameters, {'id': '42'});
    });

    test('测验回顾带上作答 ID', () {
      final uri = IcourseLinks.quizReview(7);
      expect(uri.origin, base.origin);
      expect(uri.path, '${base.path}/mod/quiz/review.php');
      expect(uri.queryParameters, {'attempt': '7'});
    });
  });
}
