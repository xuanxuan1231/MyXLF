import '../models/models.dart';
import 'mobile_subject_report_parser.dart';
import 'parsers.dart';

/// 学科报告解析调度。
///
/// 移动版与桌面版的模板差异较大，两个解析器各自独立；
/// 这里只根据页面特征做一次无业务逻辑的路由。
class SubjectReportParser {
  SubjectReportParser._();

  static SubjectReport parse(String html) {
    if (MobileSubjectReportParser.matches(html)) {
      return MobileSubjectReportParser.parse(html);
    }
    return Parsers.parseSubjectReport(html);
  }
}
