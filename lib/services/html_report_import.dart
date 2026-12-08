import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

import '../models/models.dart';
import 'mobile_subject_report_parser.dart';
import 'parsers.dart';
import 'subject_report_parser.dart';

/// 用户从设备中选择的 HTML 文件。
class ImportedHtmlFile {
  const ImportedHtmlFile({
    required this.name,
    required this.html,
    required this.byteLength,
  });

  final String name;
  final String html;
  final int byteLength;

  /// 适合在界面上展示的文件大小。
  String get sizeLabel {
    if (byteLength < 1024) return '$byteLength B';
    if (byteLength < 1024 * 1024) {
      return '${(byteLength / 1024).toStringAsFixed(1)} KB';
    }
    return '${(byteLength / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// 星立方页面类型。
enum HtmlReportKind { subjectReport, totalReport, unknown }

/// 对导入 HTML 的识别与解析结果。
class HtmlReportInspection {
  const HtmlReportInspection({
    required this.kind,
    this.subject,
    this.total,
    this.error,
  });

  final HtmlReportKind kind;

  /// 识别为学科分析报告时解析出的数据。
  final SubjectReport? subject;

  /// 识别为总分分析报告时解析出的数据。
  final TotalReport? total;

  /// 解析失败时的错误说明；页面只是无法识别时可能为空。
  final String? error;

  bool get canPreview => subject != null || total != null;

  String get kindLabel => switch (kind) {
    HtmlReportKind.subjectReport => '学科分析报告',
    HtmlReportKind.totalReport => '总分分析报告',
    HtmlReportKind.unknown => '未识别的页面',
  };
}

/// 读取用户选择的 HTML 文件并识别星立方报告类型。
class HtmlReportImporter {
  HtmlReportImporter._();

  static const XTypeGroup _htmlTypeGroup = XTypeGroup(
    label: 'HTML',
    extensions: ['html', 'htm'],
    mimeTypes: ['text/html'],
    uniformTypeIdentifiers: ['public.html'],
    webWildCards: ['text/html'],
  );

  /// 打开系统文件选择器。
  ///
  /// 用户取消时返回 null。文件读取或解码失败时抛出异常，由调用方展示
  /// 具体错误。
  static Future<ImportedHtmlFile?> pick() async {
    final file = await openFile(acceptedTypeGroups: const [_htmlTypeGroup]);
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    return ImportedHtmlFile(
      name: file.name,
      html: decodeHtmlBytes(bytes),
      byteLength: bytes.length,
    );
  }

  /// 把 HTML 文件字节解码为文本。
  ///
  /// 星立方页面通常是 UTF-8；这里兼容 UTF-8 BOM，并对损坏字节使用替换字符，
  /// 避免因为个别非法字节导致整个文件无法预览。
  static String decodeHtmlBytes(Uint8List bytes) {
    var data = bytes;
    if (data.length >= 3 &&
        data[0] == 0xEF &&
        data[1] == 0xBB &&
        data[2] == 0xBF) {
      data = data.sublist(3);
    }
    return utf8.decode(data, allowMalformed: true);
  }

  /// 根据页面特征识别并解析报告。
  ///
  /// 解析器对错误页面比较宽容，因此不能只看「有没有抛异常」，还要检查
  /// 关键字段是否真的被解析出来，避免把任意 HTML 误判为报告。
  static HtmlReportInspection inspect(String html) {
    SubjectReport? subject;
    TotalReport? total;
    String? error;

    final mobileSubject = MobileSubjectReportParser.matches(html);
    try {
      final parsed = SubjectReportParser.parse(html);
      // 移动版总分报告也可能带 report_mobile / topic，不能只凭模板特征判断；
      // 必须真的解析出学科名、卷面总述或逐题数据才算学科报告。
      if (parsed.questions.isNotEmpty ||
          parsed.summary.isNotEmpty ||
          parsed.subjectName.isNotEmpty) {
        subject = parsed;
      }
    } catch (e) {
      error = '学科报告解析失败：$e';
    }

    try {
      final parsed = Parsers.parseTotalReport(html);
      if (parsed.subjects.isNotEmpty ||
          parsed.scoreReport.subjects.isNotEmpty) {
        total = parsed;
      }
    } catch (e) {
      error ??= '总分报告解析失败：$e';
    }

    if (subject != null && (mobileSubject || total == null)) {
      return HtmlReportInspection(
        kind: HtmlReportKind.subjectReport,
        subject: subject,
        total: total,
      );
    }
    if (total != null) {
      return HtmlReportInspection(
        kind: HtmlReportKind.totalReport,
        subject: subject,
        total: total,
      );
    }
    if (subject != null) {
      return HtmlReportInspection(
        kind: HtmlReportKind.subjectReport,
        subject: subject,
      );
    }
    return HtmlReportInspection(kind: HtmlReportKind.unknown, error: error);
  }
}
