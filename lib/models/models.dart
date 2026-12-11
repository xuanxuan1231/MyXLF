/// 数据模型定义。
library;

/// 首页筛选选项（学年 / 学期）。
class FilterOption {
  FilterOption({required this.label, required this.value});

  final String label;
  final String value;
}

/// 首页筛选项集合。
class HomeFilters {
  HomeFilters({required this.schoolYears, required this.semesters});

  final List<FilterOption> schoolYears;
  final List<FilterOption> semesters;
}

/// 星立方登录身份与某个档案的匹配结果。
///
/// 星立方的登录名（学生姓名 / 手机号）并不保证唯一：同名甚至同密码的
/// 两个学生是完全不同的账号。因此只要平台返回了用户 ID，就必须以
/// 「学校 + 用户 ID」判断身份，不能再用姓名或密码猜测。
enum XlfIdentityMatch {
  /// 平台用户 ID 一致，可以确定是同一个星立方账号。
  same,

  /// 平台用户 ID 明确不同，是两个不同的星立方账号。
  different,

  /// 至少一方缺少平台用户 ID，只能按登录名做不精确匹配。
  unknown,
}

/// 一个已保存的登录账号（用于多账户管理）。
///
/// [username] 只是档案在本机的稳定标识，不是登录名，也不要求唯一对应
/// 星立方姓名。星立方登录名单独保存在 [xlfUsername]，平台用户 ID 保存在
/// [userId]；同名学生的两个档案因此可以同时存在、分别保存密码。
class Account {
  Account({
    required this.username,
    this.xlfUsername,
    this.password = '',
    this.schoolName,
    this.className,
    this.userId,
    this.schoolId,
    this.classId,
    this.xlfIdentityConfirmed = false,
    this.isDefault = false,
    this.lastLoginAt,
    this.icourseUsername = '',
    this.icourseToken = '',
    this.icoursePrivateToken = '',
    this.icourseUserId,
    this.icourseFullName,
    this.icourseSiteUrl,
    this.icourseUserPictureUrl,
    this.icourseConnected = false,
  });

  /// 档案在本机的稳定标识（不是登录名）。
  ///
  /// 新版星立方档案使用 `xlf-<schoolId>-<userId>`，未来学苑档案使用
  /// `icourse-<userId>`；旧版账号仍可能是星立方登录名。界面展示请使用
  /// [displayName]，不要直接显示这个值，也不要把它当成唯一的星立方身份。
  final String username;

  /// 星立方登录名（学生姓名或手机号）。
  ///
  /// 为 null 表示旧版账号，此时回退到 [username]；为空字符串表示
  /// 该档案尚未绑定星立方。
  final String? xlfUsername;

  /// 登录密码（仅保存在内存中）。
  ///
  /// 密码由 `AccountStore` 写入系统安全存储（Android Keystore /
  /// iOS Keychain / Linux libsecret），不会通过 [toJson] 持久化。
  final String password;

  /// 学校名称。
  final String? schoolName;

  /// 班级名称。
  final String? className;

  /// 平台用户 ID。
  final String? userId;

  /// 学校 ID（登录时由 DWR 返回）。
  final String? schoolId;

  /// 班级 ID（登录时由 DWR 返回）。
  final String? classId;

  /// 星立方身份是否已经确认过。
  ///
  /// 旧版本可能把同名学生的档案写成了另一个学籍，仅凭已有的 [userId]
  /// 无法判断它是否仍然正确。升级后第一次使用该档案时会强制让用户在
  /// 平台返回的多个学籍中确认一次；确认后置为 true，之后按 [userId]
  /// 精确匹配，不再重复询问。新建 / 重新绑定的档案直接视为已确认。
  final bool xlfIdentityConfirmed;

  /// 是否为默认账号。
  bool isDefault;

  /// 最近一次登录时间（毫秒时间戳）。
  int? lastLoginAt;

  /// icourse 登录名。
  ///
  /// 一个学生档案可以同时持有星立方与 icourse 两套账号；icourse 可选，
  /// 未绑定时为空字符串。
  final String icourseUsername;

  /// icourse Web Service token（仅保存在内存中）。
  ///
  /// 由 `AccountStore` 写入系统安全存储，键名为
  /// `icourse-token:<档案主键>`，不会通过 [toJson] 持久化。
  ///
  /// 与密码不同，token 可以直接复用；只要服务端没有撤销，应用启动后
  /// 无需再次登录，这也是 Moodle App 的做法。
  final String icourseToken;

  /// 与 [icourseToken] 配对的私有 token（仅保存在内存中）。
  ///
  /// 由 `AccountStore` 写入系统安全存储，键名为
  /// `icourse-private-token:<档案主键>`。用于静默换取网页会话，调用
  /// `local_dispute` 等未开放 Web Service 的网页插件功能。
  final String icoursePrivateToken;

  /// icourse 用户 ID。
  final String? icourseUserId;

  /// icourse 显示的姓名。
  final String? icourseFullName;

  /// icourse 站点地址。
  final String? icourseSiteUrl;

  /// icourse 头像地址。
  final String? icourseUserPictureUrl;

  /// 最近一次 icourse 登录是否成功。
  bool icourseConnected;

  /// 是否已绑定星立方账号。
  ///
  /// 旧版账号没有 [xlfUsername] 字段，此时 [username] 就是星立方登录名。
  bool get hasXlfAccount {
    final value = xlfUsername;
    if (value == null) return username.trim().isNotEmpty;
    return value.trim().isNotEmpty;
  }

  /// 实际用于登录星立方的用户名；未绑定时为空字符串。
  String get xlfLoginUsername => (xlfUsername ?? username).trim();

  /// 是否已经拿到星立方平台用户 ID。
  ///
  /// 登录名可以重复，只有用户 ID 才能稳定地区分同名学生。
  bool get hasXlfIdentity =>
      hasXlfAccount && (userId?.trim().isNotEmpty ?? false);

  /// 星立方身份键：学校 ID + 用户 ID；缺少用户 ID 时返回 null。
  ///
  /// 用于离线缓存等需要稳定隔离、但不适合暴露给界面的场景。
  String? get xlfIdentityKey {
    if (!hasXlfIdentity) return null;
    final school = schoolId?.trim() ?? '';
    final id = userId!.trim();
    return school.isEmpty ? 'id:$id' : 'school:$school:$id';
  }

  /// 星立方侧的展示名；未绑定时为空字符串。
  String get xlfDisplayName => hasXlfAccount ? xlfLoginUsername : '';

  /// 判断一次星立方登录（登录名 + 平台用户 ID）是否属于本档案。
  ///
  /// 只有在双方都有用户 ID 时才可能返回 [XlfIdentityMatch.same]；只有
  /// 双方都没有用户 ID 的旧数据才退回登录名精确匹配。单方缺少 ID 时
  /// 返回 [XlfIdentityMatch.unknown]，由调用方决定是提示用户还是允许新建。
  XlfIdentityMatch matchXlfIdentity({
    required String loginName,
    String? userId,
    String? schoolId,
  }) {
    if (!hasXlfAccount) return XlfIdentityMatch.different;

    final targetName = loginName.trim().toLowerCase();
    final ownName = xlfLoginUsername.trim().toLowerCase();
    final sameName = targetName.isNotEmpty && targetName == ownName;
    final targetId = userId?.trim() ?? '';
    final ownId = this.userId?.trim() ?? '';

    if (targetId.isNotEmpty && ownId.isNotEmpty) {
      if (targetId != ownId) return XlfIdentityMatch.different;
      final targetSchool = schoolId?.trim() ?? '';
      final ownSchool = this.schoolId?.trim() ?? '';
      if (targetSchool.isNotEmpty &&
          ownSchool.isNotEmpty &&
          targetSchool != ownSchool) {
        return XlfIdentityMatch.different;
      }
      return XlfIdentityMatch.same;
    }

    if (targetId.isEmpty && ownId.isEmpty) {
      return sameName ? XlfIdentityMatch.same : XlfIdentityMatch.different;
    }

    // 一方来自旧数据、没有用户 ID：姓名只能作为线索，不能当作确定身份。
    return sameName ? XlfIdentityMatch.unknown : XlfIdentityMatch.different;
  }

  /// 两个档案是否确定绑定同一个星立方账号。
  bool sameXlfAccount(Account other) {
    if (!hasXlfAccount || !other.hasXlfAccount) return false;
    return matchXlfIdentity(
          loginName: other.xlfLoginUsername,
          userId: other.userId,
          schoolId: other.schoolId,
        ) ==
        XlfIdentityMatch.same;
  }

  /// 是否已绑定 icourse 账号。
  bool get hasIcourseAccount => icourseUsername.trim().isNotEmpty;

  /// 是否可以直接用已保存的 token 恢复 icourse 会话。
  bool get canRestoreIcourse => icourseToken.trim().isNotEmpty;

  /// 是否保存了网页插件所需的私有 token。
  bool get hasIcoursePrivateToken => icoursePrivateToken.trim().isNotEmpty;

  /// 未来学苑侧的展示名。
  ///
  /// Moodle 的 `username` 经常是一串数字（如 `23234`），直接展示没有意义；
  /// 优先使用姓名，其次使用非纯数字的用户名，最后回退为通用名称。
  String get icourseDisplayName {
    if (!hasIcourseAccount) return '';
    final fullName = icourseFullName?.trim() ?? '';
    if (fullName.isNotEmpty) return fullName;
    final username = icourseUsername.trim();
    if (username.isNotEmpty && !_looksLikeNumericId(username)) return username;
    return '未来学苑账号';
  }

  /// 账户页 / 账号列表使用的主展示名。
  ///
  /// 星立方姓名优先；没有绑定星立方时回退到未来学苑姓名，避免只登录
  /// 未来学苑时出现空白标题。
  String get displayName {
    final xlf = xlfDisplayName;
    if (xlf.isNotEmpty) return xlf;
    final icourse = icourseDisplayName;
    if (icourse.isNotEmpty) return icourse;
    return '未命名档案';
  }

  /// 两个数据源的绑定摘要，用于账号列表的副标题。
  String get sourceSummary {
    final parts = <String>[
      if (hasXlfAccount) '星立方 · $xlfLoginUsername',
      if (hasIcourseAccount) '未来学苑 · $icourseDisplayName',
    ];
    return parts.isEmpty ? '尚未绑定数据源' : parts.join('  /  ');
  }

  Account copyWith({
    String? username,
    String? xlfUsername,
    String? password,
    String? schoolName,
    String? className,
    String? userId,
    String? schoolId,
    String? classId,
    bool? xlfIdentityConfirmed,
    bool? isDefault,
    int? lastLoginAt,
    String? icourseUsername,
    String? icourseToken,
    String? icoursePrivateToken,
    String? icourseUserId,
    String? icourseFullName,
    String? icourseSiteUrl,
    String? icourseUserPictureUrl,
    bool? icourseConnected,
    bool clearIcourse = false,
    bool clearIcourseProfile = false,
    bool clearXlf = false,
  }) {
    return Account(
      username: username ?? this.username,
      xlfUsername: clearXlf ? '' : (xlfUsername ?? this.xlfUsername),
      password: clearXlf ? '' : (password ?? this.password),
      schoolName: clearXlf ? null : (schoolName ?? this.schoolName),
      className: clearXlf ? null : (className ?? this.className),
      userId: clearXlf ? null : (userId ?? this.userId),
      schoolId: clearXlf ? null : (schoolId ?? this.schoolId),
      classId: clearXlf ? null : (classId ?? this.classId),
      xlfIdentityConfirmed: clearXlf
          ? false
          : (xlfIdentityConfirmed ?? this.xlfIdentityConfirmed),
      isDefault: isDefault ?? this.isDefault,
      lastLoginAt: lastLoginAt ?? this.lastLoginAt,
      icourseUsername: clearIcourse
          ? ''
          : (icourseUsername ?? this.icourseUsername),
      icourseToken: clearIcourse ? '' : (icourseToken ?? this.icourseToken),
      icoursePrivateToken: clearIcourse || clearIcourseProfile
          ? ''
          : (icoursePrivateToken ?? this.icoursePrivateToken),
      icourseUserId: clearIcourse || clearIcourseProfile
          ? null
          : (icourseUserId ?? this.icourseUserId),
      icourseFullName: clearIcourse || clearIcourseProfile
          ? null
          : (icourseFullName ?? this.icourseFullName),
      icourseSiteUrl: clearIcourse || clearIcourseProfile
          ? null
          : (icourseSiteUrl ?? this.icourseSiteUrl),
      icourseUserPictureUrl: clearIcourse || clearIcourseProfile
          ? null
          : (icourseUserPictureUrl ?? this.icourseUserPictureUrl),
      icourseConnected: clearIcourse
          ? false
          : (icourseConnected ?? this.icourseConnected),
    );
  }

  /// 序列化账号资料（不含密码 / token，敏感信息单独存入系统安全存储）。
  Map<String, dynamic> toJson() => {
    'username': username,
    'xlfUsername': xlfUsername,
    'schoolName': schoolName,
    'className': className,
    'userId': userId,
    'schoolId': schoolId,
    'classId': classId,
    'xlfIdentityConfirmed': xlfIdentityConfirmed,
    'isDefault': isDefault,
    'lastLoginAt': lastLoginAt,
    'icourseUsername': icourseUsername,
    'icourseUserId': icourseUserId,
    'icourseFullName': icourseFullName,
    'icourseSiteUrl': icourseSiteUrl,
    'icourseUserPictureUrl': icourseUserPictureUrl,
    'icourseConnected': icourseConnected,
  };

  factory Account.fromJson(Map<String, dynamic> json) => Account(
    username: json['username'] as String? ?? '',
    // 旧版账号没有该字段；保留 null 以便回退到 username。
    xlfUsername: json.containsKey('xlfUsername')
        ? json['xlfUsername'] as String?
        : null,
    // 兼容旧版明文密码字段：AccountStore 读取后会迁移到安全存储，
    // 并重写账号 JSON 删除该字段。
    password: json['password'] as String? ?? '',
    schoolName: json['schoolName'] as String?,
    className: json['className'] as String?,
    userId: json['userId'] as String?,
    schoolId: json['schoolId'] as String?,
    classId: json['classId'] as String?,
    // 旧版本没有该字段：默认未确认，升级后首次使用时让用户确认学籍。
    xlfIdentityConfirmed: json['xlfIdentityConfirmed'] as bool? ?? false,
    isDefault: json['isDefault'] as bool? ?? false,
    lastLoginAt: json['lastLoginAt'] as int?,
    icourseUsername: json['icourseUsername'] as String? ?? '',
    icourseUserId: json['icourseUserId'] as String?,
    icourseFullName: json['icourseFullName'] as String?,
    icourseSiteUrl: json['icourseSiteUrl'] as String?,
    icourseUserPictureUrl: json['icourseUserPictureUrl'] as String?,
    icourseConnected: json['icourseConnected'] as bool? ?? false,
  );
}

/// 判断 Moodle 用户名是否只是内部数字 ID。
bool _looksLikeNumericId(String value) {
  final text = value.trim();
  return text.isNotEmpty && RegExp(r'^\d{3,}$').hasMatch(text);
}

/// 首页考试列表中的一项考试。
class Exam {
  Exam({
    required this.testId,
    required this.name,
    this.date,
    this.subjects = const [],
    this.reportVersion,
  });

  /// 考试 ID（查看报告时使用）。
  final String testId;

  /// 考试名称，例如「2026-2027学年第一学期高一元培数学统练-10.9」。
  final String name;

  /// 考试日期，例如「2026/10/09」。
  final String? date;

  /// 科目列表；单科目考试只有一个，多科目考试有多个。
  final List<String> subjects;

  /// 报告版本，例如「v1 2026-10-09 22:25:02」。
  final String? reportVersion;

  /// 用于列表展示的科目文本。
  String get subjectsText => subjects.isEmpty ? '' : subjects.join('、');
}

/// 某一科目的成绩。
class SubjectScore {
  SubjectScore({
    required this.name,
    required this.fullScore,
    required this.score,
    this.participated = true,
    this.grade,
    this.gradeScore,
    this.teachingClassName,
    this.teachingClassSize,
    this.teachingClassRank,
  });

  final String name;
  final double fullScore;
  final double score;

  /// 学生是否实际参加了该科目考试。
  ///
  /// 平台会在多科目考试中列出全部科目，但学生可能只参加了其中一部分。
  /// 未参加的科目通常没有成绩（或在平台仍有默认 0 分），因此不能把它的
  /// 满分计入「实际满分总分」。
  final bool participated;

  /// 科目等级（如「A4」「B1」）；平台未提供时为 null。
  ///
  /// 这与总分报告里「N层次科目」的层次不是同一套评价：等级来自成绩单的
  /// 「科目等级」行，层次来自综述里的年级百分位分组。
  final String? grade;

  /// 等级分（赋分成绩），平台未提供时为 null。
  final double? gradeScore;

  /// 教学班名称，例如「物化生8班」。
  final String? teachingClassName;

  /// 教学班人数，平台未提供时为 null。
  final int? teachingClassSize;

  /// 教学班排名，平台未提供时为 null。
  final int? teachingClassRank;

  /// 等级与等级分的展示文本，例如「B1 · 等级分 85」。
  ///
  /// 只有等级时显示「等级 B1」，只有等级分时显示「等级分 85」。
  String? get gradeLabel =>
      formatGradeLabel(grade: grade, gradeScore: gradeScore);

  /// 将科目等级与等级分组合成展示文本；两者都没有时返回 null。
  static String? formatGradeLabel({String? grade, double? gradeScore}) {
    if (grade == null && gradeScore == null) return null;
    if (grade == null) return '等级分 ${_formatGradeScore(gradeScore!)}';
    if (gradeScore == null) return '等级 $grade';
    return '$grade · 等级分 ${_formatGradeScore(gradeScore)}';
  }

  static String _formatGradeScore(double value) =>
      value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toString();

  /// 失分（满分 - 得分），负分按 0 计。
  double get lostScore =>
      fullScore > score && fullScore > 0 ? fullScore - score : 0;

  /// 得分率（0～1）；满分缺失时返回 null。
  double? get scoreRate =>
      fullScore > 0 ? (score / fullScore).clamp(0.0, 1.0).toDouble() : null;

  /// 失分率（0～1）；满分缺失时返回 null。
  double? get lostRate =>
      fullScore > 0 ? (lostScore / fullScore).clamp(0.0, 1.0).toDouble() : null;
}

/// 成绩单中的一行附加指标（如最高分、年级平均分、排名）。
class ScoreMetricRow {
  const ScoreMetricRow({this.total, this.bySubject = const {}});

  /// 总分列的值。
  final double? total;

  /// 各科目列的值，键为科目名。
  final Map<String, double> bySubject;

  bool get isEmpty => total == null && bySubject.isEmpty;

  double? valueFor(String subject) => bySubject[subject];
}

/// 成绩单（含总分与各科成绩）。
class ScoreReport {
  ScoreReport({
    required this.examName,
    required this.studentName,
    this.totalFullScore,
    this.totalScore,
    required this.subjects,
    this.maxScores,
    this.averageScores,
    this.classRanks,
    this.gradeRanks,
    this.testId,
  });

  final String examName;
  final String studentName;

  /// 总分满分（可能为空）。
  final double? totalFullScore;

  /// 总分（可能为空）。
  final double? totalScore;

  /// 各科成绩列表。
  final List<SubjectScore> subjects;

  /// 最高分（平台提供时才有）。
  final ScoreMetricRow? maxScores;

  /// 年级平均分（平台提供时才有）。
  final ScoreMetricRow? averageScores;

  /// 班级排名（平台提供时才有）。
  final ScoreMetricRow? classRanks;

  /// 年级排名（平台提供时才有）。
  final ScoreMetricRow? gradeRanks;

  /// 考试 ID。
  final String? testId;

  /// 是否包含最高分 / 平均分 / 排名等附加指标。
  bool get hasExtraMetrics =>
      maxScores != null ||
      averageScores != null ||
      classRanks != null ||
      gradeRanks != null;

  /// 实际参加考试的科目。
  Iterable<SubjectScore> get participatedSubjects =>
      subjects.where((subject) => subject.participated);

  /// 实际参加考试的科目数。
  int get participatedSubjectCount => participatedSubjects.length;

  /// 是否有科目提供了等级分（赋分）。
  bool get hasGradeScores =>
      participatedSubjects.any((subject) => subject.gradeScore != null);

  /// 按等级分口径计算的总分。
  ///
  /// 有等级分的科目使用等级分，其余科目使用卷面分。平台没有提供任何
  /// 等级分时返回 null，调用方应回退到 [totalScore]。
  double? get gradeScoreTotal {
    if (!hasGradeScores) return null;
    var total = 0.0;
    for (final subject in participatedSubjects) {
      total += subject.gradeScore ?? subject.score;
    }
    return total;
  }

  /// 各科卷面分之和。
  ///
  /// 平台总分可能已经包含等级分，无法直接反推卷面总分；需要展示卷面
  /// 口径时用这个值。没有科目成绩时返回 null。
  double? get rawSubjectScoreTotal {
    if (subjects.isEmpty) return null;
    var total = 0.0;
    var any = false;
    for (final subject in participatedSubjects) {
      total += subject.score;
      any = true;
    }
    return any ? total : null;
  }

  /// 按科目名查找成绩；忽略空白与全角括号差异。
  SubjectScore? subjectForName(String name) {
    final target = normalizeSubjectName(name);
    for (final subject in subjects) {
      if (normalizeSubjectName(subject.name) == target) return subject;
    }
    return null;
  }

  /// 实考科目中失分最多的科目；没有失分时为 null。
  SubjectScore? get maxLostSubject {
    SubjectScore? result;
    for (final subject in participatedSubjects) {
      if (subject.lostScore <= 0) continue;
      if (result == null || subject.lostScore > result.lostScore) {
        result = subject;
      }
    }
    return result;
  }

  /// 实考科目中失分率最高的科目；没有失分时为 null。
  SubjectScore? get maxLostRateSubject {
    SubjectScore? result;
    for (final subject in participatedSubjects) {
      final rate = subject.lostRate;
      if (rate == null || rate <= 0) continue;
      if (result == null || rate > result.lostRate!) result = subject;
    }
    return result;
  }

  /// 按实际参加科目计算的满分之和。
  ///
  /// 平台显示的总分满分可能包含学生没有参加的科目（例如列出 9 科，
  /// 实际只考了 7 科），这里只累加实际参加科目的满分。没有任何可用
  /// 科目时返回 null。
  double? get actualTotalFullScore {
    var sum = 0.0;
    var found = false;
    for (final subject in participatedSubjects) {
      if (subject.fullScore <= 0) continue;
      sum += subject.fullScore;
      found = true;
    }
    return found ? sum : null;
  }

  /// 平台显示的总分满分与实考科目满分之和是否不同。
  bool get hasTotalFullScoreMismatch {
    final actual = actualTotalFullScore;
    final displayed = totalFullScore;
    if (actual == null || displayed == null) return false;
    return (actual - displayed).abs() > 0.001;
  }
}

/// 总分分析报告中的某个科目入口（携带进入学科报告的完整参数）。
class SubjectLink {
  SubjectLink({
    required this.paperId,
    required this.subjectName,
    required this.score,
    required this.scoreTotal,
    required this.levelId,
    required this.levelName,
    required this.userId,
    required this.userType,
    required this.name,
    required this.userName,
    required this.schoolId,
    required this.schoolName,
    required this.testId,
    required this.className,
    required this.testScoreLevel,
  });

  final String paperId;
  final String subjectName;
  final double score;
  final double scoreTotal;
  final int levelId;
  final String levelName;
  final String userId;
  final String userType;
  final String name;
  final String userName;
  final String schoolId;
  final String schoolName;
  final String testId;
  final String className;
  final String testScoreLevel;

  Map<String, String> toForm() => {
    'paperId': paperId,
    'subjectName': subjectName,
    'score': score.toString(),
    'scoreTotal': scoreTotal.toString(),
    'levelId': levelId.toString(),
    'levelName': levelName,
    'userId': userId,
    'userType': userType,
    'name': name,
    'userName': userName,
    'schoolId': schoolId,
    'schoolName': schoolName,
    'testId': testId,
    'className': className,
    'testScoreLevel': testScoreLevel,
  };
}

/// 总分分析报告（成绩单 + 综述 + 优势弱势科目）。
class TotalReport {
  TotalReport({
    required this.examName,
    required this.studentName,
    required this.scoreReport,
    this.positionText,
    this.advantageSubjects,
    this.weakSubjects,
    this.balanceComment,
    this.levelDescription,
    this.weakSubjectComment,
    this.progressComment,
    this.rankText,
    this.rankDescription,
    this.peerNote,
    this.classSize,
    this.gradeSize,
    this.examComparisons = const [],
    required this.subjects,
    this.chartImages = const [],
  });

  final String examName;
  final String studentName;

  /// 内嵌成绩单。
  final ScoreReport scoreReport;

  /// 综述「成绩在本年级中的位置」文本，例如「你的数学位于3层次。」。
  final String? positionText;

  /// 优势科目。
  final String? advantageSubjects;

  /// 弱势科目。
  final String? weakSubjects;

  /// 均衡性评价，例如「在本次考试中，你的各科成绩比较均衡。」。
  final String? balanceComment;

  /// 层次说明。
  final String? levelDescription;

  /// 优势弱势科目区段文字（与同层次学生对比）。
  final String? weakSubjectComment;

  /// 「科目进退步」区段文字（与你自己的各科对比）。
  final String? progressComment;

  /// 「你在年级中的位置」文本。
  final String? rankText;

  /// 「关注成绩所处位置情况」说明文字。
  final String? rankDescription;

  /// 「同层次学生」口径说明。
  final String? peerNote;

  /// 参加本次考试的班级人数，平台未提供时为 null。
  final int? classSize;

  /// 参加本次考试的年级人数，平台未提供时为 null。
  final int? gradeSize;

  /// 报告页「历次考试对比」表格中的考试记录。
  final List<ExamComparison> examComparisons;

  /// 各科目入口。
  final List<SubjectLink> subjects;

  /// 图表图片地址（预留入口，暂不展示）。
  final List<String> chartImages;

  /// 总分所处层次（1～5），无法解析时为 null。
  int? get totalLevel {
    final byTotal = RegExp(r'总分处于\s*(\d+)\s*层次').firstMatch(rankText ?? '');
    if (byTotal != null) return int.tryParse(byTotal.group(1)!);

    final byPosition = RegExp(
      r'位于\s*(\d+)\s*层次',
    ).firstMatch(positionText ?? '');
    return byPosition == null ? null : int.tryParse(byPosition.group(1)!);
  }

  /// 「3 层次」样式的层次标签。
  String? get totalLevelLabel => totalLevel == null ? null : '$totalLevel 层次';

  /// 总分进入的下一层次临界区（例如「2层次，进入1层次临界区」时为 1）。
  ///
  /// 平台只在部分考试中给出临界信息；没有该信息时返回 null。
  int? get totalCriticalLevel {
    final match = RegExp(
      r'总分处于\s*\d+\s*层次[，,、\s]*进入\s*(\d+)\s*层次临界区',
    ).firstMatch(rankText ?? '');
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  /// 「进入 1 层次临界区」样式的总分临界提示。
  String? get totalCriticalLabel =>
      totalCriticalLevel == null ? null : '进入 $totalCriticalLevel 层次临界区';

  /// 各科目所处层次（科目名 → 层次），来自「3层次科目：英语」这样的分组文本。
  ///
  /// 平台科目入口参数里的 `levelName` 在多科目考试中可能统一为总分层次，
  /// 这里以报告中按层次分组的科目列表为准。
  ///
  /// 分组文本中可能夹带临界提示，例如：
  /// `2层次科目：物理、化学，其中化学进入1层次临界区，加油！`
  /// 这些说明不能当成科目名，否则后续分组会整体错位。
  Map<String, int> get subjectLevels {
    final levels = <String, int>{};
    for (final group in _subjectLevelGroups) {
      for (final name in group.subjects) {
        levels.putIfAbsent(name, () => group.level);
      }
    }
    return levels;
  }

  /// 各科目进入的下一层次临界区（科目名 → 临界层次）。
  ///
  /// 例如「其中化学进入1层次临界区」表示化学当前处于 2 层次，
  /// 但已经接近 1 层次。没有临界信息时返回空表。
  Map<String, int> get subjectCriticalLevels {
    final levels = <String, int>{};
    for (final group in _subjectLevelGroups) {
      final critical = group.criticalLevel;
      if (critical == null) continue;
      for (final name in group.criticalSubjects) {
        levels.putIfAbsent(name, () => critical);
      }
    }
    return levels;
  }

  /// 指定科目所处的层次，无法解析时为 null。
  int? subjectLevel(String subjectName) {
    final target = normalizeSubjectName(subjectName);
    for (final entry in subjectLevels.entries) {
      if (normalizeSubjectName(entry.key) == target) return entry.value;
    }
    return null;
  }

  /// 指定科目进入的临界层次，没有临界信息时为 null。
  int? subjectCriticalLevel(String subjectName) {
    final target = normalizeSubjectName(subjectName);
    for (final entry in subjectCriticalLevels.entries) {
      if (normalizeSubjectName(entry.key) == target) return entry.value;
    }
    return null;
  }

  /// 把「N层次科目：……，其中X进入M层次临界区」拆成结构化分组。
  Iterable<_SubjectLevelGroup> get _subjectLevelGroups sync* {
    final text = rankText ?? '';
    final matches = RegExp(r'(\d+)\s*层次科目[：:]').allMatches(text).toList();
    for (var i = 0; i < matches.length; i++) {
      final level = int.tryParse(matches[i].group(1)!);
      if (level == null) continue;

      final start = matches[i].end;
      final end = i + 1 < matches.length ? matches[i + 1].start : text.length;
      final segment = text.substring(start, end);

      // 临界提示以「其中」开头，和科目列表之间可能用逗号或句号分隔。
      final criticalIndex = segment.indexOf('其中');
      final subjectPart = criticalIndex < 0
          ? segment
          : segment.substring(0, criticalIndex);
      final criticalPart = criticalIndex < 0
          ? ''
          : segment.substring(criticalIndex + '其中'.length);

      final criticalMatch = RegExp(
        r'(.+?)进入\s*(\d+)\s*层次临界区',
      ).firstMatch(criticalPart);
      final criticalLevel = criticalMatch == null
          ? null
          : int.tryParse(criticalMatch.group(2)!);

      yield _SubjectLevelGroup(
        level: level,
        subjects: _splitLevelSubjectNames(subjectPart),
        criticalLevel: criticalLevel,
        criticalSubjects: criticalMatch == null
            ? const []
            : _splitLevelSubjectNames(criticalMatch.group(1)!),
      );
    }
  }

  /// 拆分层次分组里的科目名，去掉句号、逗号、「加油」等说明文字。
  List<String> _splitLevelSubjectNames(String text) {
    return text
        .split(RegExp(r'[、,，/；;。！!\s]+'))
        .map((name) => name.trim())
        .where((name) => name.isNotEmpty)
        .where((name) => !name.contains('层次') && !name.contains('临界'))
        .toList();
  }

  /// 按科目名查找可跳转的科目分析入口；忽略空白与全角括号差异。
  SubjectLink? linkForSubject(String subjectName) {
    final target = normalizeSubjectName(subjectName);
    for (final link in subjects) {
      if (normalizeSubjectName(link.subjectName) == target) return link;
    }
    return null;
  }

  /// 与总分同层次的科目列表。
  List<String> get levelSubjects {
    final level = totalLevel;
    if (level == null) return const [];
    return [
      for (final entry in subjectLevels.entries)
        if (entry.value == level) entry.key,
    ];
  }
}

/// 总分报告「历次考试对比」表格中的一行。
class ExamComparison {
  const ExamComparison({
    required this.examName,
    this.totalLine,
    this.totalRank,
    this.subjectRanks = const {},
  });

  /// 考试名称，例如「高三上期中」。
  final String examName;

  /// 总分上线情况；平台未提供或为空时为 null。
  final String? totalLine;

  /// 总分年级排名。
  final int? totalRank;

  /// 各科目年级排名（科目名 → 排名）。
  final Map<String, int> subjectRanks;
}

/// 「N层次科目」分组及其临界提示。
class _SubjectLevelGroup {
  const _SubjectLevelGroup({
    required this.level,
    required this.subjects,
    this.criticalLevel,
    this.criticalSubjects = const [],
  });

  final int level;
  final List<String> subjects;
  final int? criticalLevel;
  final List<String> criticalSubjects;
}

/// 卷面作答中某一道小题的得分情况。
class QuestionScore {
  QuestionScore({
    required this.number,
    required this.type,
    required this.fullScore,
    this.correctAnswer,
    this.answerStatus,
    this.gradeMaxScore,
    this.gradeAverageScore,
    this.gradeScoreRate,
    this.knowledgePoint,
    this.ability,
  });

  /// 小题编号，例如「1」「13.1」。
  final String number;

  /// 题型，例如「单选题」「主观题」。
  final String type;

  /// 满分。
  final double fullScore;

  /// 正确答案（主观题为空）。
  final String? correctAnswer;

  /// 作答情况：√（正确）、0/B 或 1/D（得分/所选选项）、0/1/3（主观题得分）等。
  final String? answerStatus;

  /// 年级最高分。
  final double? gradeMaxScore;

  /// 年级平均分。
  final double? gradeAverageScore;

  /// 年级得分率（0～1）。
  final double? gradeScoreRate;

  /// 考查的知识点（通常为空）。
  final String? knowledgePoint;

  /// 考查的能力（通常为空）。
  final String? ability;

  /// 根据作答情况推导「我的得分」。
  ///
  /// 平台格式：
  /// - `√`：客观题全对，记满分；
  /// - `0/B`、`1/D`：客观题「得分/所选选项」，多选题可部分得分；
  /// - `0`、`1`、`11`：主观题得分；
  /// - 空：未作答。
  double get myScore {
    final s = (answerStatus ?? '').trim();
    if (s.isEmpty) return 0;
    if (s == '√' || s == '✓') return fullScore;
    final slash = s.indexOf('/');
    final scoreText = (slash >= 0 ? s.substring(0, slash) : s).trim();
    return double.tryParse(scoreText) ?? 0;
  }

  /// 我的得分率（0～1）。
  double get myScoreRate => fullScore > 0 ? myScore / fullScore : 0;

  /// 是否得满分。
  bool get isFullMark => fullScore > 0 && myScore >= fullScore - 0.001;

  /// 是否为零分。
  bool get isZero => myScore <= 0.001;

  /// 是否为部分得分。
  bool get isPartial => !isFullMark && !isZero;

  /// 客观题中实际作答的选项。
  ///
  /// 「作答情况」形如 `0/B`、`1/D`，斜杠后是学生选择的选项；全对（`√`）
  /// 时没有该信息，由调用方回退到正确答案。
  String? get selectedAnswer {
    final s = (answerStatus ?? '').trim();
    final slash = s.indexOf('/');
    if (slash < 0) return null;
    final value = s.substring(slash + 1).trim();
    return value.isEmpty ? null : value;
  }
}

/// 答卷（答题卡原图）所需的表单字段。
class AnswerSheetForm {
  AnswerSheetForm({
    required this.paperId,
    required this.classNo,
    required this.studentName,
    required this.schoolName,
    required this.testId,
  });

  final String paperId;
  final String classNo;
  final String studentName;
  final String schoolName;
  final String testId;

  Map<String, String> toForm({String? itemId}) => {
    'paperId': paperId,
    'classNo': classNo,
    'studentName': studentName,
    'schoolName': schoolName,
    'testId': testId,
    if (itemId != null && itemId.isNotEmpty) 'itemId': itemId,
  };
}

/// 典型答卷中的一张图片。
class TypicalAnswerImage {
  const TypicalAnswerImage({
    required this.url,
    this.number = '',
    this.label = '',
  });

  /// 图片地址。
  final String url;

  /// 题号，例如「10」「18.2」；接口未提供时为空。
  final String number;

  /// 平台给出的评价，例如「优秀答卷」「典型错误」「满分答卷 6分」。
  final String label;

  /// 展示用评价；没有评价时回退为「典型答卷」。
  String get displayLabel => label.trim().isEmpty ? '典型答卷' : label.trim();
}

/// 典型答卷中某道小题的一组图片。
class TypicalAnswerItem {
  const TypicalAnswerItem({
    required this.itemId,
    required this.number,
    this.images = const [],
  });

  /// 平台的小题 ID，用于按题加载典型答卷。
  final String itemId;

  /// 题号，例如「10」「18.2」。
  final String number;

  /// 该题的全部典型答卷图片。
  final List<TypicalAnswerImage> images;

  bool get hasImages => images.isNotEmpty;

  TypicalAnswerItem copyWith({List<TypicalAnswerImage>? images}) {
    return TypicalAnswerItem(
      itemId: itemId,
      number: number,
      images: images ?? this.images,
    );
  }
}

/// 典型答卷（按题目分组）。
class TypicalAnswerSheet {
  const TypicalAnswerSheet({required this.items});

  /// 小题列表，顺序与平台页面上的题号导航一致。
  final List<TypicalAnswerItem> items;

  bool get isEmpty => items.isEmpty;

  /// 是否至少有一道题包含典型答卷图片。
  bool get hasImages => items.any((item) => item.hasImages);

  /// 根据题号查找小题，忽略空白与全角括号差异。
  TypicalAnswerItem? itemForNumber(String number) {
    final target = normalizeQuestionNumber(number);
    for (final item in items) {
      if (normalizeQuestionNumber(item.number) == target) return item;
    }
    return null;
  }

  /// 替换某道题的图片并返回新的答卷对象。
  TypicalAnswerSheet withItemImages(
    String itemId,
    List<TypicalAnswerImage> images,
  ) {
    return TypicalAnswerSheet(
      items: [
        for (final item in items)
          item.itemId == itemId ? item.copyWith(images: images) : item,
      ],
    );
  }
}

/// 规范化科目名，便于把「数学」「数学 」与「数学（A）」等写法对齐。
String normalizeSubjectName(String value) {
  return value
      .trim()
      .replaceAll(RegExp(r'\s+'), '')
      .replaceAll('（', '(')
      .replaceAll('）', ')');
}

/// 规范化题号，便于把「11（1）」「11(1)」「11.1」等写法对齐。
String normalizeQuestionNumber(String value) {
  return value
      .trim()
      .replaceAll('（', '(')
      .replaceAll('）', ')')
      .replaceAll('．', '.')
      .replaceAll(RegExp(r'\s+'), '');
}

/// 一个难度档位的失分统计（例如「较易 8 分」）。
class GainLossStat {
  const GainLossStat({required this.label, required this.score});

  /// 难度档位：较易 / 中等 / 较难。
  final String label;

  /// 该档位失分。
  final double score;
}

/// 学科分析报告。
class SubjectReport {
  SubjectReport({
    required this.examName,
    required this.subjectName,
    required this.studentName,
    required this.fullScore,
    required this.score,
    required this.summary,
    required this.questions,
    this.gainLossText,
    this.gainLossStats = const [],
    this.typeComment,
    this.typeMasteryComment,
    this.knowledgeStrengths = const [],
    this.knowledgeWeaknesses = const [],
    this.knowledgeComment,
    this.abilityStrengths = const [],
    this.abilityWeaknesses = const [],
    this.abilityComment,
    this.typeChartUrl,
    this.knowledgeChartUrl,
    this.abilityChartUrl,
    this.chartImages = const [],
    this.answerSheet,
  });

  final String examName;
  final String subjectName;
  final String studentName;
  final double fullScore;
  final double score;

  /// 卷面总述，例如「数学试卷满分120分，你的卷面成绩是87分。」。
  final String summary;

  /// 卷面作答逐题列表。
  final List<QuestionScore> questions;

  /// 卷面得失分文字说明。
  final String? gainLossText;

  /// 按难度拆分后的失分统计。
  final List<GainLossStat> gainLossStats;

  /// 各题型得分情况文字。
  final String? typeComment;

  /// 题型掌握情况说明，例如「你能很好地掌握……但在……还存在差距」。
  final String? typeMasteryComment;

  /// 掌握明显好于同层次学生的知识点。
  final List<String> knowledgeStrengths;

  /// 掌握不太扎实、需要加强的知识点。
  final List<String> knowledgeWeaknesses;

  /// 知识点掌握情况说明（没有逐项列表时展示）。
  final String? knowledgeComment;

  /// 表现较强的学科能力。
  final List<String> abilityStrengths;

  /// 需要加强的学科能力。
  final List<String> abilityWeaknesses;

  /// 学科能力水平说明（没有逐项列表时展示）。
  final String? abilityComment;

  /// 题型掌握对应的平台图表（平台把它与说明文字排在同一行）。
  final String? typeChartUrl;

  /// 知识点掌握对应的平台图表。
  final String? knowledgeChartUrl;

  /// 学科能力水平对应的平台图表。
  final String? abilityChartUrl;

  /// 题型掌握统一入口：优先使用「你能很好地掌握……」评语，
  /// 没有时回退到「各题型得分情况与年级基本持平」。
  String? get typeInsightComment {
    final mastery = (typeMasteryComment ?? '').trim();
    if (mastery.isNotEmpty) return mastery;
    final comment = (typeComment ?? '').trim();
    return comment.isEmpty ? null : comment;
  }

  /// 图表图片地址（未归类到具体板块的其余平台图表）。
  final List<String> chartImages;

  /// 答卷表单字段（用于查看答题卡原图）。
  final AnswerSheetForm? answerSheet;

  /// 是否有可展示的知识点掌握信息。
  bool get hasKnowledgeInsight =>
      knowledgeStrengths.isNotEmpty ||
      knowledgeWeaknesses.isNotEmpty ||
      (knowledgeComment ?? '').isNotEmpty;

  /// 是否有可展示的学科能力信息。
  bool get hasAbilityInsight =>
      abilityStrengths.isNotEmpty ||
      abilityWeaknesses.isNotEmpty ||
      (abilityComment ?? '').isNotEmpty;

  /// 失分（满分 - 得分）。
  double get lostScore => fullScore > score ? fullScore - score : 0;

  /// 得分率（0～1）。
  double get scoreRate => fullScore > 0 ? score / fullScore : 0;

  /// 得满分的小题数。
  int get fullMarkCount => questions
      .where((q) => q.fullScore > 0 && q.myScore >= q.fullScore - 0.001)
      .length;

  /// 零分的小题数。
  int get zeroCount => questions.where((q) => q.myScore <= 0.001).length;

  /// 部分得分的小题数。
  int get partialCount => questions.length - fullMarkCount - zeroCount;
}

/// 一条网页版登录历史记录。
class LoginLogEntry {
  const LoginLogEntry({
    this.sequence,
    required this.time,
    required this.status,
    required this.ip,
  });

  /// 序号。
  final int? sequence;

  /// 登录时间（平台原样字符串，如「2026年10月25日 23:46:14」）。
  final String time;

  /// 登录状态，如「成功」「失败」。
  final String status;

  /// 登录 IP。
  final String ip;

  /// 是否登录成功。
  bool get isSuccess => status.contains('成功');
}
