import '../models/icourse_models.dart';
import '../models/models.dart';
import 'account_store.dart';
import 'icourse_client.dart';
import 'xlf_client.dart';

/// 登录入口对应的数据源。
enum LoginProvider {
  xlf('星立方'),
  icourse('未来学苑');

  const LoginProvider(this.label);

  final String label;
}

/// 一次尚未落到档案上的登录结果。
///
/// 初始化阶段允许只登录其中一个数据源，因此登录成功后先保留凭据，
/// 由用户选择「绑定到现有档案」还是「新建档案」，再统一保存。
class PendingProfileLogin {
  const PendingProfileLogin.xlf({
    required this.xlfUsername,
    required this.xlfPassword,
    required this.xlfResult,
  }) : provider = LoginProvider.xlf,
       icourseToken = null,
       icoursePrivateToken = null,
       icourseProfile = null;

  const PendingProfileLogin.icourse({
    required String this.icourseToken,
    required IcourseProfile this.icourseProfile,
    this.icoursePrivateToken,
  }) : provider = LoginProvider.icourse,
       xlfUsername = null,
       xlfPassword = null,
       xlfResult = null;

  final LoginProvider provider;

  /// 星立方登录名 / 密码 / 返回资料（仅 [LoginProvider.xlf]）。
  final String? xlfUsername;
  final String? xlfPassword;
  final LoginResult? xlfResult;

  /// 未来学苑 token 与站点资料（仅 [LoginProvider.icourse]）。
  final String? icourseToken;
  final IcourseProfile? icourseProfile;

  /// 与 token 配对的私有 token；仅刚完成登录时才会返回。
  final String? icoursePrivateToken;

  bool get isXlf => provider == LoginProvider.xlf;

  /// 星立方平台用户 ID / 学校 ID（仅 [LoginProvider.xlf]）；缺少时为空。
  String get xlfUserId => xlfResult?.userId.trim() ?? '';
  String get xlfSchoolId => xlfResult?.schoolId.trim() ?? '';

  /// 本次登录在对应数据源中的身份展示名。
  String get identityLabel {
    if (isXlf) return xlfUsername?.trim() ?? '';
    final profile = icourseProfile;
    if (profile == null) return '';
    final fullName = profile.fullName.trim();
    if (fullName.isNotEmpty) return fullName;
    final username = profile.username.trim();
    // Moodle 的内部用户名可能只是数字 ID，直接展示没有意义。
    if (username.isEmpty || RegExp(r'^\d{3,}$').hasMatch(username)) {
      return '未来学苑账号';
    }
    return username;
  }

  /// 用于列表标题，例如「星立方 · 张三」。
  String get providerIdentityLabel => '${provider.label} · $identityLabel';
}

/// 对已有档案的匹配建议。
class ProfileRecommendation {
  const ProfileRecommendation({
    this.account,
    this.score = 0,
    this.reason = '',
    this.confidence = '',
  });

  final Account? account;
  final int score;
  final String reason;
  final String confidence;

  bool get hasSuggestion => account != null;
}

/// 智能推荐最可能对应的已有档案。
///
/// 匹配优先级：
/// 1. 同一数据源的账号 ID / 登录名完全一致（几乎可以确定是同一人）；
/// 2. 姓名与档案展示名一致；
/// 3. 档案尚未绑定该数据源（绑定不会覆盖原有连接）。
///
/// 如果档案已经绑定了同一个数据源、但身份不同，则明确降低分数，
/// 避免把另一个学生的登录信息误绑到该档案。
ProfileRecommendation recommendProfile(
  PendingProfileLogin login,
  List<Account> accounts,
) {
  Account? best;
  var bestScore = 0;
  var bestReason = '';
  var bestConfidence = '';

  for (final account in accounts) {
    var score = 0;
    final reasons = <String>[];

    if (login.isXlf) {
      final username = login.xlfUsername?.trim() ?? '';
      if (!account.hasXlfAccount) {
        score += 20;
        reasons.add('尚未绑定星立方');
      } else {
        final match = account.matchXlfIdentity(
          loginName: username,
          userId: login.xlfUserId,
          schoolId: login.xlfSchoolId,
        );
        if (match == XlfIdentityMatch.same) {
          score += 1000;
          reasons.add('星立方账号一致');
        } else if (match == XlfIdentityMatch.unknown) {
          // 旧档案没有平台 ID，只能按姓名提示；不能当成确定是同一人。
          score += 200;
          reasons.add('登录名一致，但缺少平台用户 ID');
        } else {
          // 同一档案已经绑定了另一个星立方账号，默认不建议覆盖。
          score -= 600;
          reasons.add('已绑定其他星立方账号');
        }
      }
      if (_namesMatch(username, account.displayName) ||
          _namesMatch(username, account.icourseFullName ?? '')) {
        score += 300;
        reasons.add('姓名一致');
      }
    } else {
      final profile = login.icourseProfile;
      if (profile == null) continue;
      final sameId =
          account.icourseUserId != null &&
          account.icourseUserId == profile.userId.toString();
      final sameUsername =
          account.icourseUsername.trim().isNotEmpty &&
          _sameText(account.icourseUsername, profile.username);
      if (sameId || sameUsername) {
        score += 1000;
        reasons.add('未来学苑账号一致');
      } else if (account.hasIcourseAccount) {
        score -= 600;
        reasons.add('已绑定其他未来学苑账号');
      } else {
        score += 20;
        reasons.add('尚未绑定未来学苑');
      }
      if (_namesMatch(profile.fullName, account.displayName) ||
          _namesMatch(profile.fullName, account.xlfLoginUsername)) {
        score += 300;
        reasons.add('姓名一致');
      }
    }

    if (score > bestScore) {
      best = account;
      bestScore = score;
      bestReason = reasons.join('、');
      bestConfidence = score >= 1000
          ? '已绑定，建议直接使用'
          : score >= 300
          ? '姓名匹配'
          : '可能匹配';
    }
  }

  if (best == null || bestScore <= 0) {
    return const ProfileRecommendation();
  }
  return ProfileRecommendation(
    account: best,
    score: bestScore,
    reason: bestReason,
    confidence: bestConfidence,
  );
}

/// 为一次星立方登录生成稳定的本机档案主键。
///
/// 登录名（学生姓名 / 手机号）可能对应多个学生，不能直接作为主键。优先使用
/// 平台返回的「学校 ID + 用户 ID」；旧接口没有用户 ID 时才退回登录名。
String xlfProfileKeyForLogin(PendingProfileLogin login) {
  final username = login.xlfUsername?.trim() ?? '';
  final id = login.xlfUserId;
  if (id.isEmpty) return 'xlf-$username';
  final school = login.xlfSchoolId;
  return school.isEmpty ? 'xlf-$id' : 'xlf-$school-$id';
}

/// 按本次登录新建档案。
Future<Account> createProfileFromLogin(PendingProfileLogin login) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  final account = switch (login.provider) {
    LoginProvider.xlf => Account(
      // 档案主键使用平台用户 ID，同名学生的两个档案才能同时存在。
      username: xlfProfileKeyForLogin(login),
      xlfUsername: login.xlfUsername!.trim(),
      password: login.xlfPassword ?? '',
      schoolName: login.xlfResult?.schoolName,
      className: login.xlfResult?.className,
      userId: login.xlfResult?.userId,
      schoolId: login.xlfResult?.schoolId,
      classId: login.xlfResult?.classId,
      // 本次登录已由平台返回 / 用户选择确定了学籍，不需要再迁移确认。
      xlfIdentityConfirmed: true,
      lastLoginAt: now,
    ),
    LoginProvider.icourse => Account(
      // 未来学苑的 userId 是稳定数字 ID，用它做档案主键；展示时使用姓名。
      username: 'icourse-${login.icourseProfile!.userId}',
      xlfUsername: '',
      lastLoginAt: now,
      icourseUsername: login.icourseProfile!.username,
      icourseToken: login.icourseToken ?? '',
      icoursePrivateToken: login.icoursePrivateToken ?? '',
      icourseUserId: login.icourseProfile!.userId.toString(),
      icourseFullName: login.icourseProfile!.fullName,
      icourseSiteUrl: login.icourseProfile!.siteUrl,
      icourseUserPictureUrl: login.icourseProfile!.userPictureUrl,
      icourseConnected: true,
    ),
  };
  return AccountStore.instance.addOrUpdate(account);
}

/// 把本次登录绑定到已有档案。
Future<Account?> bindLoginToProfile(
  PendingProfileLogin login,
  Account profile,
) async {
  switch (login.provider) {
    case LoginProvider.xlf:
      return AccountStore.instance.bindXlfToProfile(
        profile.username,
        xlfUsername: login.xlfUsername!.trim(),
        password: login.xlfPassword ?? '',
        result: login.xlfResult!,
      );
    case LoginProvider.icourse:
      final icourse = login.icourseProfile!;
      return AccountStore.instance.bindIcourseToken(
        profile.username,
        token: login.icourseToken ?? '',
        privateToken: login.icoursePrivateToken,
        icourseUsername: icourse.username,
        icourseUserId: icourse.userId.toString(),
        icourseFullName: icourse.fullName,
        icourseSiteUrl: icourse.siteUrl,
        icourseUserPictureUrl: icourse.userPictureUrl,
      );
  }
}

/// 确保档案对应的两个数据源会话都尽量可用。
///
/// - 通过未来学苑登录并绑定到已有档案时，如果档案保存了星立方密码，
///   自动恢复星立方会话；
/// - 通过星立方登录并绑定到已有档案时，恢复未来学苑 token；
/// - 任一来源失败都不阻断进入主界面，首页会分别展示对应错误。
Future<Account> activateProfileSessions(Account account) async {
  var current = account;

  if (current.hasXlfAccount && current.password.isNotEmpty) {
    final alreadySignedIn =
        XlfClient.instance.currentUsername == current.xlfLoginUsername &&
        XlfClient.instance.matchesCurrentXlfUser(
          userId: current.userId,
          schoolId: current.schoolId,
        );
    if (!alreadySignedIn) {
      try {
        final result = await XlfClient.instance.login(
          current.xlfLoginUsername,
          current.password,
          source: LoginSource.auto,
          // 同名账号可能对应多个学籍，必须回到档案保存的那一个。
          preferredUserId: current.userId,
          preferredSchoolId: current.schoolId,
          expectedUserId: current.userId,
        );
        current = current.copyWith(
          schoolName: result.schoolName,
          className: result.className,
          userId: result.userId,
          schoolId: result.schoolId,
          classId: result.classId,
          xlfIdentityConfirmed: true,
          lastLoginAt: DateTime.now().millisecondsSinceEpoch,
        );
        current = await AccountStore.instance.addOrUpdate(current);
      } on XlfIdentityMismatchException {
        // 凭据登录到了另一个同名账号：清掉会话，避免展示对方的数据。
        await XlfClient.instance.clearSession();
      } catch (_) {
        // 星立方暂时不可用不影响未来学苑；首页会展示星立方错误。
      }
    }
  }

  if (current.hasIcourseAccount) {
    final needsRestore =
        !IcourseClient.instance.hasSession ||
        (current.icourseUserId != null &&
            IcourseClient.instance.profile?.userId.toString() !=
                current.icourseUserId);
    if (needsRestore && current.canRestoreIcourse) {
      final profile = await IcourseClient.instance.restoreFromToken(
        current.icourseToken,
        privateToken: current.icoursePrivateToken,
      );
      if (profile != null) {
        current = current.copyWith(
          icourseUserId: profile.userId.toString(),
          icourseFullName: profile.fullName,
          icourseSiteUrl: profile.siteUrl,
          icourseUserPictureUrl: profile.userPictureUrl,
          icourseConnected: true,
        );
        current = await AccountStore.instance.addOrUpdate(current);
      } else if (IcourseClient.instance.lastErrorIsAuth) {
        final cleared = await AccountStore.instance.clearIcourseToken(
          current.username,
        );
        if (cleared != null) current = cleared;
      }
    }
  } else {
    IcourseClient.instance.clearSession();
  }

  return current;
}

bool _sameText(String a, String b) {
  return a.trim().isNotEmpty &&
      b.trim().isNotEmpty &&
      a.trim().toLowerCase() == b.trim().toLowerCase();
}

String _normalizeName(String value) {
  return value
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), '')
      .replaceAll(RegExp(r'[()（）·.,，。]'), '');
}

bool _namesMatch(String a, String b) {
  final left = _normalizeName(a);
  final right = _normalizeName(b);
  if (left.isEmpty || right.isEmpty) return false;
  if (left == right) return true;
  // 只对足够长的名字做包含匹配，避免「张三」误配「张三丰」。
  return left.length >= 3 &&
      right.length >= 3 &&
      (left.contains(right) || right.contains(left));
}
