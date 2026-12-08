import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:xlf/services/html_report_import.dart';

const _mobileSubjectHtml = '''
<html>
<body>
<form id="report_mobile"></form>
<div class="topic">2026-2027学年第一学期高一期中考试-测试</div>
<div class="subtitle">
  <p>高一测试班&nbsp;测试同学&nbsp;<label class="high">数学</label>&nbsp;分析报告</p>
</div>
<span class="stu_rpt_content">数学试卷满分150分，你的卷面成绩是108分。</span>
<table id="chartTable">
  <tr>
    <td>小题编号</td><td>题型</td><td>满分</td><td>正确答案</td><td>你的作答</td>
    <td>年级最高分</td><td>年级平均分</td><td>年级得分率</td>
    <td>考察的知识点</td><td>考察的能力</td>
  </tr>
  <tr>
    <td>1</td><td>单选题</td><td>4</td><td>B</td><td>√</td>
    <td>4</td><td>3.95</td><td>98.68%</td><td>集合</td><td>运算</td>
  </tr>
</table>
</body>
</html>
''';

const _mobileTotalReportHtml = '''
<html>
<body>
<form id="report_mobile"></form>
<div class="topic">2026-2027学年第一学期高一期中考试-测试</div>
<div class="section_7">
  <div class="box_4">
    <div class="group_13">
      <div><span>科目</span></div><div><span>总分</span></div><div><span>数学</span></div>
    </div>
    <div class="group_28">
      <div><span>满分</span></div><div><span>150</span></div><div><span>150</span></div>
    </div>
    <div class="group_29">
      <div><span>你的成绩</span></div><div><span>120</span></div><div><span>120</span></div>
    </div>
  </div>
</div>
<a href="javascript:subjectReport2(1002,&quot;数学&quot;,120,150,1,&quot;1层次&quot;,1,100030,&quot;测试同学&quot;,&quot;测试同学&quot;,3600,&quot;测试中学&quot;,999,&quot;高一1班&quot;,&quot;优秀&quot;)"></a>
</body>
</html>
''';

const _totalReportHtml = '''
<html>
<body>
<div class="section_7">
  <div class="box_4">
    <div class="group_13">
      <div><span>科目</span></div><div><span>总分</span></div><div><span>数学</span></div>
    </div>
    <div class="group_28">
      <div><span>满分</span></div><div><span>150</span></div><div><span>150</span></div>
    </div>
    <div class="group_29">
      <div><span>你的成绩</span></div><div><span>120</span></div><div><span>120</span></div>
    </div>
  </div>
</div>
<a href="javascript:subjectReport2(1002,&quot;数学&quot;,120,150,1,&quot;1层次&quot;,1,100030,&quot;测试同学&quot;,&quot;测试同学&quot;,3600,&quot;测试中学&quot;,999,&quot;高一1班&quot;,&quot;优秀&quot;)"></a>
</body>
</html>
''';

void main() {
  test('识别移动版学科分析报告', () {
    final inspection = HtmlReportImporter.inspect(_mobileSubjectHtml);

    expect(inspection.kind, HtmlReportKind.subjectReport);
    expect(inspection.canPreview, isTrue);
    expect(inspection.subject?.subjectName, '数学');
    expect(inspection.subject?.questions, hasLength(1));
    expect(inspection.total, isNull);
  });

  test('识别总分分析报告', () {
    final inspection = HtmlReportImporter.inspect(_totalReportHtml);

    expect(inspection.kind, HtmlReportKind.totalReport);
    expect(inspection.canPreview, isTrue);
    expect(inspection.total?.scoreReport.subjects, hasLength(1));
    expect(inspection.total?.scoreReport.subjects.single.name, '数学');
    expect(inspection.subject, isNull);
  });

  test('带移动版模板特征的总分报告不会被误判为学科报告', () {
    final inspection = HtmlReportImporter.inspect(_mobileTotalReportHtml);

    expect(inspection.kind, HtmlReportKind.totalReport);
    expect(inspection.subject, isNull);
    expect(inspection.total?.scoreReport.subjects, hasLength(1));
  });

  test('无法识别的 HTML 不会误判为报告', () {
    final inspection = HtmlReportImporter.inspect(
      '<html><body><h1>不是成绩报告</h1></body></html>',
    );

    expect(inspection.kind, HtmlReportKind.unknown);
    expect(inspection.canPreview, isFalse);
  });

  test('解码 HTML 时兼容 UTF-8 BOM', () {
    final bytes = Uint8List.fromList([
      0xEF,
      0xBB,
      0xBF,
      ...utf8.encode('<html>测试</html>'),
    ]);

    expect(HtmlReportImporter.decodeHtmlBytes(bytes), '<html>测试</html>');
  });
}
