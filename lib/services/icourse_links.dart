import '../config.dart';

/// 未来学苑 Web 端页面地址。
///
/// 应用内页面只用 Web Service 展示数据，需要查看网站原页面时由用户主动
/// 在系统浏览器打开。这里统一拼接地址，避免各页面重复处理基础路径。
class IcourseLinks {
  const IcourseLinks._();

  /// 课程总成绩（成绩册概览）。
  static Uri get courseOverviewGrades =>
      _uri('/grade/report/overview/index.php');

  /// 课程主页（课程总评、成绩册与测验入口）。
  static Uri course(int courseId) =>
      _uri('/course/view.php', {'id': '$courseId'});

  /// 一次测验作答的回顾页。
  static Uri quizReview(int attemptId) =>
      _uri('/mod/quiz/review.php', {'attempt': '$attemptId'});

  static Uri _uri(String path, [Map<String, String>? query]) {
    final base = Uri.parse(kIcourseBaseUrl);
    return base.replace(
      path: '${base.path}$path',
      queryParameters: query == null || query.isEmpty ? null : query,
    );
  }
}
