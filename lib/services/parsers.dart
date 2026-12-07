import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../models/models.dart';

/// HTML 解析工具：将平台返回的服务端渲染页面解析为数据模型。
class Parsers {
  Parsers._();

  /// 解析首页筛选选项（学年 / 学期）。
  static HomeFilters parseFilters(String html) {
    final doc = html_parser.parse(html);
    return HomeFilters(
      schoolYears: _options(doc, '#schoolYearId'),
      semesters: _options(doc, '#testSemester'),
    );
  }

  static List<FilterOption> _options(Document doc, String selector) {
    final select = doc.querySelector(selector);
    if (select == null) return const [];
    return select
        .querySelectorAll('option')
        .map(
          (o) => FilterOption(
            label: o.text.trim(),
            value: o.attributes['value'] ?? '',
          ),
        )
        .toList();
  }

  /// 解析首页考试列表。
  static List<Exam> parseExamList(String html) {
    final doc = html_parser.parse(html);

    // 考试 ID（来自「查看报告」链接中的 viewTest(..., testId)）。
    final testIds = <String>[];
    for (final a in doc.querySelectorAll('a[href*="viewTest"]')) {
      final href = a.attributes['href'] ?? '';
      final m = RegExp(r'viewTest\([^,]+,\s*(\d+)').firstMatch(href);
      if (m != null) testIds.add(m.group(1)!);
    }

    final names = _texts(doc, '.text_15');
    final subjectLabels = _texts(doc, '.text_16');
    final versions = _texts(doc, '.text_17');
    final dates = _texts(doc, '.text_10');

    final exams = <Exam>[];
    for (var i = 0; i < testIds.length; i++) {
      final name = i < names.length ? names[i] : '';
      final subjectLabel = i < subjectLabels.length ? subjectLabels[i] : '';
      final version = i < versions.length ? versions[i] : '';
      final date = i < dates.length ? dates[i] : '';

      exams.add(
        Exam(
          testId: testIds[i],
          name: name,
          date: date.isEmpty ? null : date,
          subjects: _parseSubjects(subjectLabel),
          reportVersion: _after(version, '报告版本：'),
        ),
      );
    }
    return exams;
  }

  /// 从「科目：数学」「科目：语文、数学」这类文本中解析科目列表。
  static List<String> _parseSubjects(String label) {
    final v = _after(label, '科目：').trim();
    if (v.isEmpty) return const [];
    return v.split(RegExp(r'[、，,;；\s]+')).where((s) => s.isNotEmpty).toList();
  }

  /// 解析网页版登录历史（`DemoAction.a?doShowLoginList` 的 #logtable 表格）。
  static List<LoginLogEntry> parseLoginHistory(String html) {
    final doc = html_parser.parse(html);
    final table = doc.querySelector('#logtable');
    if (table == null) return const [];

    final entries = <LoginLogEntry>[];
    for (final tr in table.querySelectorAll('tr')) {
      final cells = tr
          .querySelectorAll('td')
          .map((td) => _clean(td.text))
          .toList();
      if (cells.length < 4) continue;
      if (cells[0] == '序号') continue; // 表头
      entries.add(
        LoginLogEntry(
          sequence: int.tryParse(cells[0]),
          time: cells[1],
          status: cells[2],
          ip: cells[3],
        ),
      );
    }
    return entries;
  }

  /// 解析总分分析报告（成绩单 + 综述 + 优势弱势科目 + 各科入口）。
  static TotalReport parseTotalReport(String html) {
    final doc = html_parser.parse(html);

    final examName = _firstText(doc, '.text_2') ?? '';
    // 标题形如「xxx同学成绩分析报告」。
    final titleText = _firstText(doc, '.text_13') ?? '';
    final studentName = _studentName(titleText);

    // ---- 各科入口（subjectReport2 参数） ----
    final subjectLinks = <SubjectLink>[];
    for (final a in doc.querySelectorAll('a[href*="subjectReport2"]')) {
      final href = a.attributes['href'] ?? '';
      final link = _parseSubjectLink(href);
      if (link != null) subjectLinks.add(link);
    }

    // ---- 成绩单（科目 / 满分 / 你的成绩 / 最高分 / 平均分 / 排名） ----
    final grid = _parseScoreGrid(doc);
    final headerCells = grid.header;
    final gridSubjectNames =
        (headerCells.length > 2 ? headerCells.sublist(2) : const <String>[])
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();

    // 科目入口携带单科得分/满分，可能比成绩单网格更完整。这里把两边
    // 合并成同一份科目全集：网格为主，网格缺失的字段用入口回填；网格
    // 没有列出的入口科目也追加进来，避免页面漏掉有成绩的科目。
    final linksByName = <String, SubjectLink>{};
    for (final link in subjectLinks) {
      final key = normalizeSubjectName(link.subjectName);
      if (key.isEmpty) continue;
      linksByName.putIfAbsent(key, () => link);
    }

    final allSubjectNames = <String>[...gridSubjectNames];
    final seenSubjects = gridSubjectNames.map(normalizeSubjectName).toSet();
    for (final link in subjectLinks) {
      final key = normalizeSubjectName(link.subjectName);
      if (key.isNotEmpty && seenSubjects.add(key)) {
        allSubjectNames.add(link.subjectName.trim());
      }
    }

    final gridIndexByName = <String, int>{};
    for (var i = 0; i < gridSubjectNames.length; i++) {
      gridIndexByName.putIfAbsent(
        normalizeSubjectName(gridSubjectNames[i]),
        () => i,
      );
    }

    final fullCells = grid.rows['满分'] ?? const <String>[];
    final scoreCells =
        grid.rows['你的成绩'] ?? grid.rows['我的成绩'] ?? const <String>[];
    final gradeCells = grid.rows['科目等级'] ?? const <String>[];
    final gradeScoreCells = grid.rows['等级分'] ?? const <String>[];
    final fullValues = fullCells.length > 1
        ? fullCells.sublist(1)
        : const <String>[];
    final scoreValues = scoreCells.length > 1
        ? scoreCells.sublist(1)
        : const <String>[];
    final gradeValues = gradeCells.length > 1
        ? gradeCells.sublist(1)
        : const <String>[];
    final gradeScoreValues = gradeScoreCells.length > 1
        ? gradeScoreCells.sublist(1)
        : const <String>[];

    // 教学班排名不在成绩单网格里，而是单独的「教学班排名」说明块。
    final teachingRanks = _parseTeachingClassRanks(doc, allSubjectNames);
    final teachingByKey = <String, _TeachingClassRank>{};
    for (final entry in teachingRanks.entries) {
      teachingByKey[normalizeSubjectName(entry.key)] = entry.value;
    }

    final subjects = <SubjectScore>[];
    for (final rawName in allSubjectNames) {
      final name = rawName.trim();
      final key = normalizeSubjectName(name);
      final link = linksByName[key];
      final gridIndex = gridIndexByName[key];
      final gridFullScore = gridIndex == null
          ? null
          : _numAtOrNull(fullValues, gridIndex + 1);
      final gridScore = gridIndex == null
          ? null
          : _numAtOrNull(scoreValues, gridIndex + 1);
      final linkFullScore = link?.scoreTotal;
      final fullScore = gridFullScore != null && gridFullScore > 0
          ? gridFullScore
          : (linkFullScore != null && linkFullScore > 0
                ? linkFullScore
                : (gridFullScore ?? 0));
      final score = gridScore ?? link?.score;
      final hasLink = link != null;
      // 没有成绩单元格视为缺考；平台补 0 分时，再用科目入口判断。
      final participated =
          score != null && (linksByName.isEmpty || hasLink || score > 0);
      final teaching = teachingByKey[key];
      subjects.add(
        SubjectScore(
          name: name,
          fullScore: fullScore,
          score: score ?? 0,
          participated: participated,
          grade: gridIndex == null
              ? null
              : _gradeAt(gradeValues, gridIndex + 1),
          gradeScore: gridIndex == null
              ? null
              : _numAtOrNull(gradeScoreValues, gridIndex + 1),
          teachingClassName: teaching?.className,
          teachingClassSize: teaching?.size,
          teachingClassRank: teaching?.rank,
        ),
      );
    }

    final subjectNames = allSubjectNames;

    final scoreReport = ScoreReport(
      examName: examName,
      studentName: studentName,
      totalFullScore: _numAtOrNull(fullValues, 0),
      totalScore: _numAtOrNull(scoreValues, 0),
      subjects: subjects,
      maxScores: _metricFromCells(
        grid.rows['最高分'] ?? grid.rows['年级最高分'],
        subjectNames,
      ),
      averageScores: _metricFromCells(
        grid.rows['年级平均分'] ?? grid.rows['平均分'],
        subjectNames,
      ),
      classRanks: _metricFromCells(
        grid.rows['班级排名'] ?? grid.rows['班级名次'],
        subjectNames,
      ),
      gradeRanks: _metricFromCells(
        grid.rows['年级排名'] ?? grid.rows['年级名次'],
        subjectNames,
      ),
    );

    // ---- 综述 ----
    String? positionText;
    for (final td in doc.querySelectorAll('td')) {
      if (td.text.contains('成绩在本年级中的位置')) {
        final t = _clean(td.text);
        positionText = _after(t, '成绩在本年级中的位置：');
        break;
      }
    }

    final linkSubjectNames = subjectLinks.map((l) => l.subjectName).toList();
    String? advantage;
    String? weak;
    String? balance;
    for (final tr in doc.querySelectorAll('tr')) {
      final labelTd = tr.querySelector('td.lt_tilte_2');
      if (labelTd == null) continue;
      final label = labelTd.text.trim();
      final tds = tr.querySelectorAll('td');
      final contentCell = tds.length > 1 ? tds[1] : null;
      final content = contentCell == null ? '' : _clean(contentCell.text);
      if (label.contains('优势科目')) {
        advantage = _subjectNames(contentCell, content, linkSubjectNames);
      } else if (label.contains('弱势科目')) {
        weak = _subjectNames(contentCell, content, linkSubjectNames);
      } else if (label.isEmpty) {
        balance = content;
      }
    }

    String? levelDescription;
    for (final span in doc.querySelectorAll('span.paragraph_1')) {
      final t = _clean(span.text);
      if (t.startsWith('层次说明')) {
        levelDescription = t;
      }
    }

    // 页面上有两段「从左图中可以看出」：前一段与同层次学生横向对比，
    // 后一段与自己的各科纵向对比（科目进退步）。两者都要保留。
    String? weakSubjectComment;
    String? progressComment;
    for (final span in doc.querySelectorAll('span.stu_rpt_content')) {
      final t = _clean(span.text);
      if (t.isEmpty) continue;
      if (weakSubjectComment == null &&
          (t.contains('同层次学生') || t.contains('明显优于') || t.contains('基本持平'))) {
        weakSubjectComment = t;
      } else if (progressComment == null &&
          (t.contains('相对于你自己的各科') ||
              t.contains('年级排名较高') ||
              t.contains('年级排名较低'))) {
        progressComment = t;
      }
    }

    String? rankText;
    for (final span in doc.querySelectorAll('span.stu_rpt_content')) {
      final t = _clean(span.text);
      if (t.contains('你在年级中的位置')) {
        rankText = t;
        break;
      }
    }

    String? rankDescription;
    for (final span in doc.querySelectorAll('span.paragraph_1')) {
      final t = _clean(span.text);
      if (t.startsWith('说明')) {
        rankDescription = t;
      }
    }

    String? peerNote;
    for (final span in doc.querySelectorAll('span.paragraph_1')) {
      final t = _clean(span.text);
      if (t.startsWith('注：') && t.contains('同层次学生')) {
        peerNote = t;
        break;
      }
    }

    // ---- 参加考试人数 / 历次考试对比 ----
    final classSize = _peopleCount(doc, '班级人数');
    final gradeSize = _peopleCount(doc, '年级人数');
    final examComparisons = _parseExamComparisons(doc);

    // ---- 图表图片（预留入口） ----
    final chartImages = <String>[];
    for (final img in doc.querySelectorAll('img')) {
      final src = img.attributes['src'] ?? '';
      if (src.contains('static_report') || src.contains('/image/char')) {
        chartImages.add(_absUrl(src));
      }
    }

    return TotalReport(
      examName: examName,
      studentName: studentName,
      scoreReport: scoreReport,
      positionText: positionText,
      advantageSubjects: advantage,
      weakSubjects: weak,
      balanceComment: balance,
      levelDescription: levelDescription,
      weakSubjectComment: weakSubjectComment,
      progressComment: progressComment,
      rankText: rankText,
      rankDescription: rankDescription,
      peerNote: peerNote,
      classSize: classSize,
      gradeSize: gradeSize,
      examComparisons: examComparisons,
      subjects: subjectLinks,
      chartImages: chartImages,
    );
  }

  /// 解析学科分析报告（卷面作答逐题 + 卷面得失分）。
  static SubjectReport parseSubjectReport(String html) {
    final doc = html_parser.parse(html);

    final examName = _firstText(doc, '.text_2') ?? '';
    // 标题「... 同学数学卷面分析报告」。
    final titleText =
        _firstText(doc, '.text_12') ?? _firstText(doc, '.text_13') ?? '';

    // 「数学试卷满分120分，你的卷面成绩是87分。」
    var summary = '';
    var subjectName = '';
    var fullScore = 0.0;
    var score = 0.0;
    for (final span in doc.querySelectorAll('.text_13')) {
      final t = _clean(span.text);
      if (t.contains('试卷满分') || t.contains('卷面成绩')) {
        summary = t;
        final mFull = RegExp(r'满分(\d+(?:\.\d+)?)').firstMatch(t);
        final mScore = RegExp(r'卷面成绩是(\d+(?:\.\d+)?)').firstMatch(t);
        fullScore = mFull != null ? double.parse(mFull.group(1)!) : 0;
        score = mScore != null ? double.parse(mScore.group(1)!) : 0;
        break;
      }
    }

    // 从标题提取学生姓名与科目。
    final studentName = _studentName(titleText);
    if (subjectName.isEmpty) {
      final m = RegExp(r'同学(.+?)卷面分析报告').firstMatch(titleText);
      if (m != null) subjectName = m.group(1)!;
    }

    // ---- 卷面作答表格 ----
    final questions = <QuestionScore>[];
    Element? questionTable;
    for (final t in doc.querySelectorAll('table')) {
      if (t.text.contains('题型') && t.text.contains('小题')) {
        questionTable = t;
        break;
      }
    }
    if (questionTable != null) {
      final rows = questionTable.querySelectorAll('tr');
      final headers = rows.isEmpty
          ? const <String>[]
          : rows.first
                .querySelectorAll('td,th')
                .map((cell) => _clean(cell.text).replaceAll(' ', ''))
                .toList();

      // 优先按表头定位列，避免不同报告的列数或顺序变化导致错位。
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
      final statusIndex = columnOf(const ['作答情况'], 4);
      final maxIndex = columnOf(const ['年级最高分', '最高分'], 5);
      final averageIndex = columnOf(const ['年级平均分', '平均分'], 6);
      final rateIndex = columnOf(const ['年级得分率', '得分率'], 7);
      final knowledgeIndex = columnOf(const ['知识点'], 8);
      final abilityIndex = columnOf(const ['能力'], 9);

      for (final tr in rows.skip(1)) {
        final cells = tr
            .querySelectorAll('td')
            .map((td) => _clean(td.text))
            .toList();
        String cellAt(int index) =>
            index >= 0 && index < cells.length ? cells[index] : '';
        if (cellAt(numberIndex).isEmpty) continue;

        questions.add(
          QuestionScore(
            number: cellAt(numberIndex),
            type: cellAt(typeIndex),
            fullScore: double.tryParse(cellAt(fullScoreIndex)) ?? 0,
            correctAnswer: cellAt(answerIndex).isEmpty
                ? null
                : cellAt(answerIndex),
            answerStatus: cellAt(statusIndex).isEmpty
                ? null
                : cellAt(statusIndex),
            gradeMaxScore: _numAtOrNull(cells, maxIndex),
            gradeAverageScore: _numAtOrNull(cells, averageIndex),
            gradeScoreRate: _rateAt(cells, rateIndex),
            knowledgePoint: cellAt(knowledgeIndex).isEmpty
                ? null
                : cellAt(knowledgeIndex),
            ability: cellAt(abilityIndex).isEmpty ? null : cellAt(abilityIndex),
          ),
        );
      }
    }

    // ---- 卷面得失分 / 题型掌握 ----
    String? gainLossText;
    String? typeComment;
    String? typeMasteryComment;
    for (final t in doc.querySelectorAll('table')) {
      final text = _clean(t.text);
      if (text.contains('失的') && text.contains('分') && text.contains('题目')) {
        gainLossText = text;
      } else if (text.contains('各题型得分情况')) {
        typeComment = text;
      }
    }
    for (final span in doc.querySelectorAll('span.stu_rpt_content')) {
      final t = _clean(span.text);
      if (t.contains('类型的试题')) {
        typeMasteryComment = t;
        break;
      }
    }

    // ---- 知识点掌握 / 学科能力水平 ----
    final knowledge = _masteryInsight(
      _masterySpan(doc, const ['考查的知识点', '知识的掌握']),
    );
    final ability = _masteryInsight(
      _masterySpan(doc, const ['考查的学科能力', '学科能力的分析', '如下能力']),
    );

    // ---- 图表（按平台 usemap 归类，供对应板块与文字排在一起） ----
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
      // 平台用 usemap 区分图表：#ttiip 题型、#tkiip 知识点、#taiip 能力，
      // #tiip / #siip 是得失分与逐题得分率图表，仍留在「平台图表」中。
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
      gainLossStats: parseGainLossStats(gainLossText),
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
      answerSheet: parseAnswerSheetForm(html),
    );
  }

  /// 从「失的33分中，8分属于较容易的题目，11分属于难度中等的，14分属于较难的」
  /// 中提取各难度档位的失分。
  static List<GainLossStat> parseGainLossStats(String? text) {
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

  /// 解析答卷表单字段（imgForm）。
  static AnswerSheetForm? parseAnswerSheetForm(String html) {
    final doc = html_parser.parse(html);
    for (final f in doc.querySelectorAll('form')) {
      if (f.attributes['name'] == 'imgForm') {
        final fields = <String, String>{};
        for (final i in f.querySelectorAll('input')) {
          fields[i.attributes['name'] ?? ''] = i.attributes['value'] ?? '';
        }
        return AnswerSheetForm(
          paperId: fields['paperId'] ?? '',
          classNo: fields['classNo'] ?? '',
          studentName: fields['studentName'] ?? '',
          schoolName: fields['schoolName'] ?? '',
          testId: fields['testId'] ?? '',
        );
      }
    }
    return null;
  }

  /// 解析页面中的所有图片地址。
  static List<String> parseImageUrls(String html) {
    final doc = html_parser.parse(html);
    return doc
        .querySelectorAll('img')
        .map((e) => e.attributes['src'] ?? '')
        .where((s) => s.isNotEmpty)
        .toList();
  }

  /// 解析「典型答卷」页面：题号导航 + 当前小题的答卷图片。
  ///
  /// 平台每次只返回当前选中小题的图片；顶部导航列出全部小题及
  /// 对应的 `itemId`，用于按题重新请求。
  static TypicalAnswerSheet parseTypicalAnswerSheet(String html) {
    final doc = html_parser.parse(html);
    final items = _parseTypicalItems(doc);
    final images = parseTypicalAnswerImages(html);
    if (images.isEmpty) {
      return TypicalAnswerSheet(items: items);
    }

    final byNumber = <String, List<TypicalAnswerImage>>{};
    for (final image in images) {
      if (image.number.isEmpty) continue;
      byNumber
          .putIfAbsent(normalizeQuestionNumber(image.number), () => [])
          .add(image);
    }

    if (items.isEmpty) {
      // 兼容没有题号导航的页面：直接按图片标签中的题号分组。
      final grouped = <String, List<TypicalAnswerImage>>{};
      for (final image in images) {
        grouped
            .putIfAbsent(normalizeQuestionNumber(image.number), () => [])
            .add(image);
      }
      return TypicalAnswerSheet(
        items: [
          for (final entry in grouped.entries)
            TypicalAnswerItem(
              itemId: '',
              number: entry.value.first.number.isEmpty
                  ? entry.key
                  : entry.value.first.number,
              images: entry.value,
            ),
        ],
      );
    }

    return TypicalAnswerSheet(
      items: [
        for (final item in items)
          item.copyWith(
            images: byNumber[normalizeQuestionNumber(item.number)] ?? const [],
          ),
      ],
    );
  }

  /// 解析当前页面中的典型答卷图片及其评价（优秀答卷 / 典型错误等）。
  static List<TypicalAnswerImage> parseTypicalAnswerImages(String html) {
    final doc = html_parser.parse(html);
    final images = <TypicalAnswerImage>[];
    for (final li in doc.querySelectorAll('#img_ul li')) {
      final img = li.querySelector('img');
      if (img == null) continue;
      final src = (img.attributes['src'] ?? '').trim();
      if (src.isEmpty) continue;

      var caption = '';
      for (final div in li.querySelectorAll('div')) {
        final style = div.attributes['style'] ?? '';
        if (!style.contains('font-size: 16px')) continue;
        caption = _clean(div.text);
        break;
      }
      final parsed = _parseTypicalCaption(caption);
      images.add(
        TypicalAnswerImage(
          url: _absUrl(src),
          number: parsed.$1,
          label: parsed.$2,
        ),
      );
    }
    return images;
  }

  static List<TypicalAnswerItem> _parseTypicalItems(Document doc) {
    final items = <TypicalAnswerItem>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a[onclick]')) {
      final onclick = a.attributes['onclick'] ?? '';
      final match = RegExp(
        r"showItemNoImgsJs\('([^']+)'\)",
      ).firstMatch(onclick);
      if (match == null) continue;
      final itemId = match.group(1) ?? '';
      final number = _clean(a.text);
      if (itemId.isEmpty || number.isEmpty || !seen.add(itemId)) continue;
      items.add(TypicalAnswerItem(itemId: itemId, number: number));
    }
    return items;
  }

  /// 把「第18.2题  优秀答卷  34分」拆成题号与评价。
  static (String, String) _parseTypicalCaption(String caption) {
    var text = _clean(caption.replaceAll('下载图片', ''));
    if (text.isEmpty) return ('', '');
    final match = RegExp(r'^第\s*([^\s]+?)\s*题\s*(.*)$').firstMatch(text);
    if (match == null) return ('', text);
    return (match.group(1) ?? '', (match.group(2) ?? '').trim());
  }

  /// 解析 subjectReport2(...) 调用中的参数。
  static SubjectLink? _parseSubjectLink(String href) {
    final start = href.indexOf('subjectReport2(');
    if (start == -1) return null;
    final open = start + 'subjectReport2('.length;
    final close = href.lastIndexOf(')');
    if (close <= open) return null;
    final inner = href.substring(open, close);
    final args = _splitArgs(inner);
    if (args.length < 15) return null;

    String dec(String s) {
      try {
        return s.contains('%') ? Uri.decodeComponent(s) : s;
      } catch (_) {
        return s;
      }
    }

    return SubjectLink(
      paperId: args[0],
      subjectName: dec(args[1]),
      score: double.tryParse(args[2]) ?? 0,
      scoreTotal: double.tryParse(args[3]) ?? 0,
      levelId: int.tryParse(args[4]) ?? 0,
      levelName: dec(args[5]),
      userId: args[6],
      userType: args[7],
      name: dec(args[8]),
      userName: dec(args[9]),
      schoolId: args[10],
      schoolName: dec(args[11]),
      testId: args[12],
      className: dec(args[13]),
      testScoreLevel: dec(args[14]),
    );
  }

  /// 解析账户信息页，返回用户名。
  static String? parseUsername(String html) {
    final doc = html_parser.parse(html);
    for (final td in doc.querySelectorAll('td, label, span, div')) {
      final t = td.text;
      if (t.contains('用户名')) {
        return _clean(t).replaceFirst('用户名', '').trim();
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 工具函数
  // ---------------------------------------------------------------------------

  static String _absUrl(String src) {
    if (src.startsWith('http')) return src;
    return 'https://test.k12media.cn:8000$src';
  }

  static List<String> _texts(Document doc, String selector) {
    return doc
        .querySelectorAll(selector)
        .map((e) => _clean(e.text))
        .where((t) => t.isNotEmpty)
        .toList();
  }

  static String? _firstText(Document doc, String selector) {
    final list = _texts(doc, selector);
    return list.isEmpty ? null : list.first;
  }

  /// 解析成绩单网格：表头 + 各指标行（保留空单元格，避免列错位）。
  static ({List<String> header, Map<String, List<String>> rows})
  _parseScoreGrid(Document doc) {
    var header = <String>[];
    final rows = <String, List<String>>{};

    void readRows(Iterable<Element> elements) {
      for (final row in elements) {
        final cells = _rowCellsRaw(row);
        if (cells.isEmpty) continue;
        final label = cells.first;
        if (label == '科目') {
          if (header.isEmpty) header = cells;
        } else if (label.isNotEmpty) {
          rows.putIfAbsent(label, () => cells);
        }
      }
    }

    final box =
        doc.querySelector('.section_7 .box_4') ?? doc.querySelector('.box_4');
    if (box != null) readRows(box.children);

    // 部分学校的成绩单使用标准 table，而不是 group_* 布局。
    if (header.isEmpty) {
      for (final table in doc.querySelectorAll('table')) {
        final text = _clean(table.text);
        if (text.contains('你的成绩') && text.contains('满分')) {
          readRows(table.querySelectorAll('tr'));
          break;
        }
      }
    }

    // 兼容旧版页面：成绩单行使用固定 class。
    if (header.isEmpty) {
      final legacy = <String, String>{
        '.group_13': '科目',
        '.group_28': '满分',
        '.group_29': '你的成绩',
      };
      legacy.forEach((selector, label) {
        final element = doc.querySelector(selector);
        if (element == null) return;
        final cells = _rowCellsRaw(element);
        if (cells.isEmpty) return;
        if (label == '科目') {
          header = cells;
        } else {
          rows[label] = cells;
        }
      });
    }

    return (header: header, rows: rows);
  }

  /// 取一行（.group_13 / <tr>）中每个单元格的文本，空单元格保留。
  static List<String> _rowCellsRaw(Element row) {
    return row.children.map((cell) => _clean(cell.text)).toList();
  }

  /// 读取成绩单某一行的文本值；「-」等占位符视为缺失。
  static String? _gradeAt(List<String> values, int index) {
    if (index < 0 || index >= values.length) return null;
    final text = _clean(values[index]);
    if (text.isEmpty || text == '-' || text == '—') return null;
    return text;
  }

  /// 读取「班级人数：39」「年级人数：820」这类说明中的数字。
  static int? _peopleCount(Document doc, String label) {
    final pattern = RegExp('${RegExp.escape(label)}[：:]\\s*(\\d+)');
    for (final span in doc.querySelectorAll('span.paragraph_1')) {
      final match = pattern.firstMatch(_clean(span.text));
      if (match != null) return int.tryParse(match.group(1)!);
    }
    for (final element in doc.querySelectorAll('div, td')) {
      final match = pattern.firstMatch(_clean(element.text));
      if (match != null) return int.tryParse(match.group(1)!);
    }
    return null;
  }

  /// 解析「教学班排名」说明块。
  ///
  /// 平台格式：
  /// `教学班排名 生物 物化生8班（39人）: 第11名 化学 ...`
  /// 这里只在已知科目名后匹配，避免把「教学班排名」本身当成科目。
  static Map<String, _TeachingClassRank> _parseTeachingClassRanks(
    Document doc,
    List<String> subjects,
  ) {
    var text = '';
    for (final span in doc.querySelectorAll('span.paragraph_1')) {
      final value = _clean(span.text);
      if (value.contains('教学班排名')) {
        text = value;
        break;
      }
    }
    if (text.isEmpty) return const {};

    final result = <String, _TeachingClassRank>{};
    for (final rawSubject in subjects) {
      final subject = rawSubject.trim();
      if (subject.isEmpty) continue;
      final escaped = RegExp.escape(subject);
      final withSize = RegExp(
        '$escaped\\s*(.+?)[（(](\\d+)人[）)]\\s*[:：]\\s*第\\s*(\\d+)\\s*名',
      ).firstMatch(text);
      if (withSize != null) {
        result[subject] = _TeachingClassRank(
          className: withSize.group(1)?.trim(),
          size: int.tryParse(withSize.group(2)!),
          rank: int.tryParse(withSize.group(3)!),
        );
        continue;
      }
      final withoutSize = RegExp(
        '$escaped\\s*(.+?)\\s*[:：]\\s*第\\s*(\\d+)\\s*名',
      ).firstMatch(text);
      if (withoutSize != null) {
        result[subject] = _TeachingClassRank(
          className: withoutSize.group(1)?.trim(),
          rank: int.tryParse(withoutSize.group(2)!),
        );
      }
    }
    return result;
  }

  /// 解析「历次考试对比」表格。
  static List<ExamComparison> _parseExamComparisons(Document doc) {
    Element? table;
    for (final candidate in doc.querySelectorAll('table')) {
      final text = _clean(candidate.text);
      if (text.contains('总分上线') &&
          text.contains('年级排名') &&
          text.contains('考试')) {
        table = candidate;
        break;
      }
    }
    if (table == null) return const [];

    final rows = table.querySelectorAll('tr');
    if (rows.length < 3) return const [];

    List<String> cellsOf(Element row) => row
        .querySelectorAll('td, th')
        .map((cell) => _clean(cell.text))
        .toList();

    // 表头分两行：第一行是「考试 / 总分上线 / 年级排名」，第二行才是
    // 「总分 / 语文 / 数学……」；不同模板的行数可能变化，按内容定位。
    var headerIndex = 1;
    for (var i = 0; i < rows.length - 1; i++) {
      final cells = cellsOf(rows[i]);
      if (cells.contains('总分') && cells.any((cell) => cell.contains('语文'))) {
        headerIndex = i;
        break;
      }
    }
    final headers = cellsOf(rows[headerIndex]);
    final comparisons = <ExamComparison>[];
    for (final row in rows.skip(headerIndex + 1)) {
      final cells = cellsOf(row);
      if (cells.length < 3) continue;
      final examName = cells[0].trim();
      if (examName.isEmpty || examName == '考试') continue;

      int? totalRank;
      final subjectRanks = <String, int>{};
      for (var i = 0; i < headers.length; i++) {
        final rank = _intAtOrNull(cells, i + 2);
        final subject = headers[i].trim();
        if (rank == null || subject.isEmpty) continue;
        if (subject == '总分') {
          totalRank = rank;
        } else {
          subjectRanks[subject] = rank;
        }
      }

      final line = cells.length > 1 ? cells[1].trim() : '';
      final totalLine = line.isEmpty || line == '-' || line == '—'
          ? null
          : line;
      if (totalRank == null && subjectRanks.isEmpty && totalLine == null) {
        continue;
      }
      comparisons.add(
        ExamComparison(
          examName: examName,
          totalLine: totalLine,
          totalRank: totalRank,
          subjectRanks: subjectRanks,
        ),
      );
    }
    return comparisons;
  }

  /// 将「最高分 / 平均分 / 排名」行转换为 [ScoreMetricRow]。
  static ScoreMetricRow? _metricFromCells(
    List<String>? cells,
    List<String> subjectNames,
  ) {
    if (cells == null || cells.length < 2) return null;
    final total = _numAtOrNull(cells, 1);
    final bySubject = <String, double>{};
    for (var i = 0; i < subjectNames.length; i++) {
      final value = _numAtOrNull(cells, i + 2);
      if (value != null) bySubject[subjectNames[i]] = value;
    }
    if (total == null && bySubject.isEmpty) return null;
    return ScoreMetricRow(total: total, bySubject: bySubject);
  }

  static String _studentName(String titleText) {
    final m = RegExp(r'[&nbsp;\s]*([^\s&]+?)\s*同学').firstMatch(titleText);
    if (m != null) return m.group(1)!;
    return '';
  }

  static double? _numAtOrNull(List<String> values, int index) {
    if (index < 0 || index >= values.length) return null;
    final text = values[index].replaceAll(',', '').trim();
    if (text.isEmpty) return null;
    return double.tryParse(text);
  }

  /// 读取排名等整数值；兼容「第 11 名」这类文本。
  static int? _intAtOrNull(List<String> values, int index) {
    if (index < 0 || index >= values.length) return null;
    final text = values[index].replaceAll(',', '').trim();
    if (text.isEmpty) return null;
    final match = RegExp(r'\d+').firstMatch(text);
    return match == null ? null : int.tryParse(match.group(0)!);
  }

  /// 解析「99.60%」这类得分率文本；兼容没有百分号的小数。
  static double? _rateAt(List<String> values, int index) {
    if (index < 0 || index >= values.length) return null;
    final text = values[index].replaceAll(',', '').trim();
    if (text.isEmpty) return null;
    final hasPercent = text.endsWith('%');
    final value = double.tryParse(
      hasPercent ? text.substring(0, text.length - 1).trim() : text,
    );
    if (value == null) return null;
    return hasPercent || value > 1 ? value / 100 : value;
  }

  static String _after(String text, String prefix) {
    final idx = text.indexOf(prefix);
    if (idx == -1) return text;
    return text.substring(idx + prefix.length);
  }

  static String _clean(String text) {
    return text
        .replaceAll('\u00a0', ' ') // &nbsp;
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// 找到包含指定关键词的 `stu_rpt_content` 说明块。
  static Element? _masterySpan(Document doc, List<String> markers) {
    for (final span in doc.querySelectorAll('span.stu_rpt_content')) {
      final text = _clean(span.text);
      if (markers.any(text.contains)) return span;
    }
    return null;
  }

  /// 解析「知识点掌握 / 学科能力水平」说明块。
  ///
  /// 平台用 `blue_txt2` 标记掌握较好的项、`red_txt2` 标记需要加强的项；
  /// 没有逐项列表时保留整段说明（如「没有为本试卷设置……」会被过滤）。
  static ({List<String> strengths, List<String> weaknesses, String? comment})
  _masteryInsight(Element? span) {
    if (span == null) {
      return (strengths: const [], weaknesses: const [], comment: null);
    }

    final strengths = <String>[];
    final weaknesses = <String>[];
    for (final item in span.querySelectorAll('li')) {
      final text = _clean(item.text);
      if (text.isEmpty) continue;
      if (_hasAncestorClass(item, 'red_txt2')) {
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

  /// 提取优势 / 弱势科目单元格中的科目名。
  ///
  /// 平台把科目名放在 blue_txt / red_txt 高亮里，叙述文字（如
  /// 「在本次考试中」「是优势科目，要保持」）不是科目；没有高亮时，
  /// 再从已知科目中匹配，避免把整段说明当成科目标签。
  static String _subjectNames(
    Element? cell,
    String fallback,
    List<String> knownSubjects,
  ) {
    if (cell != null) {
      final highlighted = <String>[];
      for (final span in cell.querySelectorAll('span.blue_txt, span.red_txt')) {
        highlighted.addAll(_splitSubjectNames(span.text));
      }
      if (highlighted.isNotEmpty) return highlighted.join('、');
    }

    final matched =
        knownSubjects.where((name) => fallback.contains(name)).toList()
          ..sort((a, b) => fallback.indexOf(a).compareTo(fallback.indexOf(b)));
    return matched.isEmpty ? fallback : matched.join('、');
  }

  static Iterable<String> _splitSubjectNames(String text) sync* {
    for (final part in _clean(text).split(RegExp(r'[、,，;；/。.\s]+'))) {
      final name = part.trim();
      if (name.isNotEmpty) yield name;
    }
  }

  /// 按逗号拆分参数（忽略引号内的逗号），并剥离引号。
  static List<String> _splitArgs(String inner) {
    final args = <String>[];
    final buf = StringBuffer();
    String? quote;
    for (var i = 0; i < inner.length; i++) {
      final c = inner[i];
      if (quote != null) {
        if (c == quote) {
          quote = null;
        } else {
          buf.write(c);
        }
      } else {
        if (c == "'" || c == '"') {
          quote = c;
        } else if (c == ',') {
          args.add(buf.toString().trim());
          buf.clear();
        } else {
          buf.write(c);
        }
      }
    }
    if (buf.isNotEmpty) args.add(buf.toString().trim());
    return args;
  }
}

/// 「教学班排名」说明块中的一条记录。
class _TeachingClassRank {
  const _TeachingClassRank({this.className, this.size, this.rank});

  final String? className;
  final int? size;
  final int? rank;
}
