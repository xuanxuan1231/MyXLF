import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../config.dart';
import '../models/models.dart';

/// 微信端（移动版）学科分析报告解析器。
///
/// 与桌面版解析器（[Parsers]）相互独立，因为两套模板差异较大：
/// - 考试名在 `.topic`，学生 / 科目在 `.subtitle`；
/// - 卷面作答表 `table#chartTable` 比桌面版多
///   「年级最高分 / 年级平均分 / 年级得分率」三列；
/// - 得失分与题型评语在 `.desc`。
///
/// 只有页面确实是微信端模板时才应调用本解析器，可用 [matches] 判断。
class MobileSubjectReportParser {
  MobileSubjectReportParser._();

  static final RegExp _chartTablePattern = RegExp('''id=["']chartTable["']''');
  static final RegExp _topicPattern = RegExp('''class=["'][^"']*\\btopic\\b''');

  /// 是否为移动版学科报告页面。
  static bool matches(String html) =>
      _chartTablePattern.hasMatch(html) ||
      (html.contains('report_mobile') && _topicPattern.hasMatch(html));

  static SubjectReport parse(String html) {
    final doc = html_parser.parse(html);

    final examName = _firstText(doc, '.topic') ?? '';
    final subtitle = _firstText(doc, '.subtitle') ?? '';
    final subjectName = _firstText(doc, '.subtitle label.high') ?? '';
    final studentName = _studentName(subtitle, subjectName);

    // 「数学试卷满分150分，你的卷面成绩是108分。」
    var summary = '';
    var fullScore = 0.0;
    var score = 0.0;
    String? summaryText;
    for (final selector in const [
      '.text_13',
      'span.stu_rpt_content',
      '.desc',
    ]) {
      for (final element in doc.querySelectorAll(selector)) {
        final text = _clean(element.text);
        if (text.contains('试卷满分') && text.contains('卷面成绩')) {
          summaryText = text;
          break;
        }
      }
      if (summaryText != null) break;
    }
    if (summaryText != null) {
      summary = summaryText;
      final fullMatch = RegExp(r'满分\s*(\d+(?:\.\d+)?)').firstMatch(summary);
      final scoreMatch = RegExp(
        r'卷面成绩是?\s*(\d+(?:\.\d+)?)',
      ).firstMatch(summary);
      fullScore = fullMatch == null ? 0 : double.parse(fullMatch.group(1)!);
      score = scoreMatch == null ? 0 : double.parse(scoreMatch.group(1)!);
    }

    // ---- 移动版卷面作答表（含年级统计列） ----
    final questions = _parseQuestions(doc);

    // ---- 卷面得失分 / 题型评语 ----
    String? gainLossText;
    String? typeComment;
    String? typeMasteryComment;
    for (final element in doc.querySelectorAll(
      'div.desc, span.stu_rpt_content, table',
    )) {
      final text = _clean(element.text);
      if (text.isEmpty) continue;
      if (gainLossText == null &&
          text.contains('失的') &&
          text.contains('分') &&
          text.contains('题目')) {
        gainLossText = text;
      }
      if (typeComment == null && text.contains('各题型得分情况')) {
        typeComment = text;
      }
      if (typeMasteryComment == null && text.contains('类型的试题')) {
        typeMasteryComment = text;
      }
    }

    // ---- 知识点掌握 / 学科能力水平 ----
    final knowledge = _insight(
      _masterySpan(doc, const ['考查的知识点', '考察的知识点', '知识的掌握']),
    );
    final ability = _insight(
      _masterySpan(doc, const ['考查的学科能力', '考察的学科能力', '学科能力的分析', '如下能力']),
    );

    // ---- 图表 ----
    String? typeChartUrl;
    String? knowledgeChartUrl;
    String? abilityChartUrl;
    final chartImages = <String>[];
    for (final img in doc.querySelectorAll('img')) {
      final src = img.attributes['src'] ?? '';
      if (!src.contains('static_report') && !src.contains('/image/char')) {
        continue;
      }
      final url = _absUrl(src);
      final usemap = (img.attributes['usemap'] ?? '').toLowerCase();
      if (usemap.endsWith('ttiip')) {
        typeChartUrl ??= url;
      } else if (usemap.endsWith('tkiip')) {
        knowledgeChartUrl ??= url;
      } else if (usemap.endsWith('taiip')) {
        abilityChartUrl ??= url;
      } else {
        chartImages.add(url);
      }
    }

    return SubjectReport(
      examName: examName,
      subjectName: subjectName,
      studentName: studentName,
      fullScore: fullScore,
      score: score,
      summary: summary,
      questions: questions,
      gainLossText: gainLossText,
      gainLossStats: _gainLossStats(gainLossText),
      typeComment: typeComment,
      typeMasteryComment: typeMasteryComment,
      knowledgeStrengths: knowledge.strengths,
      knowledgeWeaknesses: knowledge.weaknesses,
      knowledgeComment: knowledge.comment,
      abilityStrengths: ability.strengths,
      abilityWeaknesses: ability.weaknesses,
      abilityComment: ability.comment,
      typeChartUrl: typeChartUrl,
      knowledgeChartUrl: knowledgeChartUrl,
      abilityChartUrl: abilityChartUrl,
      chartImages: chartImages,
      answerSheet: _answerSheet(doc),
    );
  }

  /// 解析移动版 10 列卷面作答表。
  static List<QuestionScore> _parseQuestions(Document doc) {
    Element? table;
    for (final candidate in doc.querySelectorAll('table')) {
      if (candidate.text.contains('题型') && candidate.text.contains('小题')) {
        table = candidate;
        break;
      }
    }
    if (table == null) return const [];

    final rows = table.querySelectorAll('tr');
    if (rows.isEmpty) return const [];
    final headers = rows.first
        .querySelectorAll('td,th')
        .map((cell) => _clean(cell.text).replaceAll(' ', ''))
        .toList();

    int columnOf(List<String> keys, int fallback) {
      for (var i = 0; i < headers.length; i++) {
        if (keys.any(headers[i].contains)) return i;
      }
      return fallback;
    }

    final numberIndex = columnOf(const ['小题编号', '题号'], 0);
    final typeIndex = columnOf(const ['题型'], 1);
    final fullScoreIndex = columnOf(const ['满分'], 2);
    final answerIndex = columnOf(const ['正确答案'], 3);
    // 移动版表头是「你的作答」，桌面版是「作答情况」。
    final statusIndex = columnOf(const ['你的作答', '作答情况'], 4);
    final maxIndex = columnOf(const ['年级最高分'], 5);
    final averageIndex = columnOf(const ['年级平均分'], 6);
    final rateIndex = columnOf(const ['年级得分率'], 7);
    final knowledgeIndex = columnOf(const ['知识点'], 8);
    final abilityIndex = columnOf(const ['能力'], 9);

    final questions = <QuestionScore>[];
    for (final row in rows.skip(1)) {
      final cells = row
          .querySelectorAll('td')
          .map((cell) => _clean(cell.text))
          .toList();
      String cellAt(int index) =>
          index >= 0 && index < cells.length ? cells[index] : '';
      if (cellAt(numberIndex).isEmpty) continue;

      questions.add(
        QuestionScore(
          number: cellAt(numberIndex),
          type: cellAt(typeIndex),
          fullScore: _num(cellAt(fullScoreIndex)) ?? 0,
          correctAnswer: cellAt(answerIndex).isEmpty
              ? null
              : cellAt(answerIndex),
          answerStatus: cellAt(statusIndex).isEmpty
              ? null
              : cellAt(statusIndex),
          gradeMaxScore: _num(cellAt(maxIndex)),
          gradeAverageScore: _num(cellAt(averageIndex)),
          gradeScoreRate: _rate(cellAt(rateIndex)),
          knowledgePoint: cellAt(knowledgeIndex).isEmpty
              ? null
              : cellAt(knowledgeIndex),
          ability: cellAt(abilityIndex).isEmpty ? null : cellAt(abilityIndex),
        ),
      );
    }
    return questions;
  }

  /// 从 `.subtitle`（如「高一示例班 张三 数学 分析报告」）取学生姓名。
  static String _studentName(String subtitle, String subjectName) {
    if (subtitle.isEmpty) return '';
    var text = subtitle;
    final subjectIndex = subjectName.isEmpty ? -1 : text.indexOf(subjectName);
    if (subjectIndex > 0) text = text.substring(0, subjectIndex);
    text = text.replaceAll('分析报告', '').trim();
    final parts = text
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '';
    return parts.last;
  }

  static Element? _masterySpan(Document doc, List<String> markers) {
    for (final span in doc.querySelectorAll('span.stu_rpt_content')) {
      final text = _clean(span.text);
      if (markers.any(text.contains)) return span;
    }
    return null;
  }

  static ({List<String> strengths, List<String> weaknesses, String? comment})
  _insight(Element? span) {
    if (span == null) {
      return (strengths: const [], weaknesses: const [], comment: null);
    }

    final strengths = <String>[];
    final weaknesses = <String>[];
    for (final item in span.querySelectorAll('li')) {
      final text = _clean(item.text);
      if (text.isEmpty) continue;
      if (_hasAncestorClass(item, 'red_txt2') ||
          _hasAncestorClass(item, 'red_txt')) {
        weaknesses.add(text);
      } else {
        strengths.add(text);
      }
    }

    String? comment;
    if (strengths.isEmpty && weaknesses.isEmpty) {
      final text = _clean(span.text);
      if (text.isNotEmpty && !text.contains('没有为本试卷设置')) {
        comment = text;
      }
    }
    return (strengths: strengths, weaknesses: weaknesses, comment: comment);
  }

  static bool _hasAncestorClass(Element element, String className) {
    Element? current = element.parent;
    while (current != null) {
      if (current.classes.contains(className)) return true;
      current = current.parent;
    }
    return false;
  }

  static List<GainLossStat> _gainLossStats(String? text) {
    if (text == null || text.isEmpty) return const [];
    final regex = RegExp(r'([\d.]+)\s*分属于\s*(较容易|难度中等|中等|难度较难|较难)');
    final stats = <GainLossStat>[];
    for (final match in regex.allMatches(text)) {
      final score = double.tryParse(match.group(1)!);
      if (score == null) continue;
      final raw = match.group(2)!;
      final label = raw.contains('容易')
          ? '较易'
          : raw.contains('中等')
          ? '中等'
          : '较难';
      stats.add(GainLossStat(label: label, score: score));
    }
    return stats;
  }

  /// 解析答卷表单 `imgForm`。
  static AnswerSheetForm? _answerSheet(Document doc) {
    for (final form in doc.querySelectorAll('form')) {
      if (form.attributes['name'] != 'imgForm') continue;
      String? value(String name) {
        final input = form.querySelector('input[name="$name"]');
        final raw = input?.attributes['value'];
        return raw == null ? null : _clean(raw);
      }

      // 移动版模板会给班级等数字 ID 加千分位（如「2,993」），
      // 直接回传会导致答卷图片接口找不到该班级，必须还原成纯数字。
      String id(String name) => (value(name) ?? '').replaceAll(
        RegExp(r'[,\s]+'),
        '',
      );

      final paperId = id('paperId');
      if (paperId.isEmpty) continue;
      return AnswerSheetForm(
        paperId: paperId,
        classNo: id('classNo'),
        studentName: value('studentName') ?? '',
        schoolName: value('schoolName') ?? '',
        testId: id('testId'),
      );
    }
    return null;
  }

  static String _absUrl(String src) {
    if (src.startsWith('http')) return src;
    return '${Uri.parse(kBaseUrl).origin}$src';
  }

  static String? _firstText(Document doc, String selector) {
    for (final element in doc.querySelectorAll(selector)) {
      final text = _clean(element.text);
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  static double? _num(String value) {
    final text = value.replaceAll(',', '').trim();
    if (text.isEmpty) return null;
    return double.tryParse(text);
  }

  /// 解析「98.68%」这类得分率；没有百分号时按小数处理。
  static double? _rate(String value) {
    final text = value.replaceAll(',', '').trim();
    if (text.isEmpty) return null;
    final hasPercent = text.endsWith('%');
    final number = double.tryParse(
      hasPercent ? text.substring(0, text.length - 1).trim() : text,
    );
    if (number == null) return null;
    return hasPercent || number > 1 ? number / 100 : number;
  }

  static String _clean(String text) {
    return text
        .replaceAll('\u00a0', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
