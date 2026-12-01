import 'package:flutter_test/flutter_test.dart';

import 'package:xlf/services/mobile_subject_report_parser.dart';
import 'package:xlf/services/subject_report_parser.dart';

const _mobileHtml = '''
<html>
<body>
<form method="post" id="report_mobile">
  <input type="hidden" id="testId" name="testId" value="999001"/>
  <input type="hidden" id="param" name="param" value="TESTPARAM"/>
</form>
<div class="topic" id="reportDetail_topic">
  <b>2026-2027学年第一学期高一期中考试-测试</b>
</div>
<div class="subtitle" id="reportDetail_subtitle">
  <p><b>高一测试班&nbsp;测试同学&nbsp;<label class="high">数学</label>&nbsp;分析报告</b></p>
</div>
<div id="reportDetail_allDesc">
  <span class="stu_rpt_content">数学试卷满分150分，你的卷面成绩是108分。</span>
</div>
<table id="chartTable">
  <tr>
    <td>小题编号</td><td>题型</td><td>满分</td><td>正确答案</td><td>你的作答</td>
    <td>年级最高分</td><td>年级平均分</td><td>年级得分率</td>
    <td>考察的知识点</td><td>考察的能力</td>
  </tr>
  <tr>
    <td>1</td><td>单选题</td><td>4</td><td>B</td><td>√</td>
    <td>4</td><td>3.95</td><td>98.68%</td><td></td><td></td>
  </tr>
  <tr>
    <td>4</td><td>单选题</td><td>4</td><td>A</td><td>0/C</td>
    <td>4</td><td>1.85</td><td>61.66%</td><td>集合</td><td>运算</td>
  </tr>
</table>
<div class="desc">
  通过上图我们发现在你失的42分中，19分属于较容易的题目，13分属于难度中等的，10分属于较难的。
</div>
<div class="desc">
  在“单选题”类型的试题上，你还存在一定的差距，需要加强对这类题型的训练。
</div>
<div class="reportDiv">
  <span class="stu_rpt_content">没有为本试卷设置试题考查的知识点信息。</span>
</div>
<div class="reportDiv">
  <span class="stu_rpt_content">没有为本试卷设置试题考查的学科能力信息。</span>
</div>
<form action="/tqweb/report/ShowStudentImgsAction.a" name="imgForm" method="post">
  <input type="hidden" name="paperId" value="123456"/>
  <input type="hidden" name="classNo" value="2,993"/>
  <input type="hidden" name="studentName" value="测试同学"/>
  <input type="hidden" name="schoolName" value="测试中学"/>
  <input type="hidden" name="testId" value="999001"/>
</form>
</body>
</html>
''';

const _desktopHtml = '''
<html>
<body>
<div class="text_2">桌面版考试</div>
<div class="text_12">测试 同学数学卷面分析报告</div>
</body>
</html>
''';

void main() {
  test('移动版解析器读取标题、学生、科目与总分', () {
    final report = MobileSubjectReportParser.parse(_mobileHtml);

    expect(report.examName, '2026-2027学年第一学期高一期中考试-测试');
    expect(report.studentName, '测试同学');
    expect(report.subjectName, '数学');
    expect(report.fullScore, 150);
    expect(report.score, 108);
    expect(report.summary, contains('试卷满分150分'));
  });

  test('移动版解析器读取逐题年级最高/平均/得分率', () {
    final report = MobileSubjectReportParser.parse(_mobileHtml);

    expect(report.questions, hasLength(2));
    final first = report.questions[0];
    expect(first.number, '1');
    expect(first.answerStatus, '√');
    expect(first.gradeMaxScore, 4);
    expect(first.gradeAverageScore, 3.95);
    expect(first.gradeScoreRate, closeTo(0.9868, 1e-6));

    final second = report.questions[1];
    expect(second.answerStatus, '0/C');
    expect(second.gradeAverageScore, 1.85);
    expect(second.gradeScoreRate, closeTo(0.6166, 1e-6));
    expect(second.knowledgePoint, '集合');
    expect(second.ability, '运算');
  });

  test('移动版解析器读取得失分、题型评语与答卷表单', () {
    final report = MobileSubjectReportParser.parse(_mobileHtml);

    expect(report.gainLossStats.map((e) => e.label), ['较易', '中等', '较难']);
    expect(report.gainLossStats.map((e) => e.score), [19, 13, 10]);
    expect(report.typeMasteryComment, contains('单选题'));
    expect(report.answerSheet?.paperId, '123456');
    expect(report.answerSheet?.classNo, '2993');
    expect(report.answerSheet?.studentName, '测试同学');
    expect(report.answerSheet?.testId, '999001');
  });

  test('调度器按页面特征分流移动版 / 桌面版解析器', () {
    expect(MobileSubjectReportParser.matches(_mobileHtml), isTrue);
    expect(MobileSubjectReportParser.matches(_desktopHtml), isFalse);

    expect(SubjectReportParser.parse(_mobileHtml).subjectName, '数学');
    expect(SubjectReportParser.parse(_desktopHtml).examName, '桌面版考试');
  });
}
