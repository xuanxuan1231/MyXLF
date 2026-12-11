import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'xlf_client.dart';

/// 密码存储接口（便于测试替换，也可接入其他安全存储实现）。
abstract class PasswordVault {
  Future<String?> read(String username);

  Future<void> write(String username, String password);

  Future<void> delete(String username);
}

/// 基于系统安全存储的密码实现。
///
/// Android 使用 Keystore，iOS/macOS 使用 Keychain，
/// Linux 使用 libsecret（GNOME Keyring / KWallet）。
class SystemPasswordVault implements PasswordVault {
  const SystemPasswordVault();

  static const String _keyPrefix = 'xlf.account.password.v1.';
  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  /// 用户名可能包含中文，使用 base64url 规避特殊字符。
  String _key(String username) =>
      '$_keyPrefix${base64Url.encode(utf8.encode(username))}';

  @override
  Future<String?> read(String username) => _storage.read(key: _key(username));

  @override
  Future<void> write(String username, String password) =>
      _storage.write(key: _key(username), value: password);

  @override
  Future<void> delete(String username) => _storage.delete(key: _key(username));
}

/// 多账户本地存储。
///
/// 账号资料（用户名、学校、班级等）保存在 `shared_preferences`；
/// 密码单独保存在系统安全存储（Android Keystore / iOS Keychain /
/// Linux libsecret），不会写入 `shared_preferences`。
///
/// 旧版本曾把密码明文写入 `shared_preferences`。首次读取时会自动迁移：
/// 成功写入安全存储后立即重写账号 JSON 删除密码字段；若安全存储不可用，
/// 则保留原有数据并通过 [consumeLastError] 向界面报告，
/// 不会把新密码降级为明文保存。
class AccountStore {
  AccountStore._(this._vault);

  static final AccountStore instance = AccountStore._(
    const SystemPasswordVault(),
  );

  /// 创建使用指定密码存储的实例（仅用于测试）。
  @visibleForTesting
  factory AccountStore.withVault(PasswordVault vault) => AccountStore._(vault);

  static const String _accountsKey = 'xlf_accounts';

  /// icourse token 按「档案主键」隔离，避免与其他账号串用。
  static String _icourseTokenKey(String username) => 'icourse-token:$username';

  /// 网页插件（评分复核）使用的私有 token，同样只写入安全存储。
  static String _icoursePrivateTokenKey(String username) =>
      'icourse-private-token:$username';

  final PasswordVault _vault;

  List<Account> _accounts = [];
  bool _loaded = false;
  Future<List<Account>>? _loading;

  /// 尚未成功迁移到安全存储的旧版明文密码（用户名 → 密码）。
  final Map<String, String> _legacyPasswords = {};

  String? _lastError;

  /// 最近一次绑定失败时命中的已有档案（账号已属于其他档案）。
  Account? _lastBindingConflict;

  /// 取出并清除最近一次绑定冲突；无冲突时返回 null。
  Account? consumeBindingConflict() {
    final conflict = _lastBindingConflict;
    _lastBindingConflict = null;
    return conflict;
  }

  /// 取出并清除最近一次安全存储错误；无错误时返回 null。
  String? consumeLastError() {
    final error = _lastError;
    _lastError = null;
    return error;
  }

  /// 读取全部账号。
  ///
  /// 同一个实例的并发调用会共享同一次读取；出错不会抛出，
  /// 而是记录到 [consumeLastError]。
  Future<List<Account>> load() {
    if (_loaded) return Future.value(List.unmodifiable(_accounts));
    return _loading ??= _doLoad().whenComplete(() => _loading = null);
  }

  Future<List<Account>> _doLoad() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_accountsKey);
    _accounts = [];
    _legacyPasswords.clear();
    _lastError = null;

    if (raw == null || raw.isEmpty) {
      _loaded = true;
      return List.unmodifiable(_accounts);
    }

    final List<Map<String, dynamic>> rawList;
    try {
      rawList = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    } catch (_) {
      _loaded = true;
      return List.unmodifiable(_accounts);
    }

    final resolvedPasswords = <String, String>{};
    var migrated = false;

    for (final json in rawList) {
      final account = Account.fromJson(json);
      // fromJson 会读取旧版 JSON 中的 password 字段。
      final legacy = account.password;
      if (legacy.isNotEmpty) {
        _legacyPasswords[account.username] = legacy;
      }

      String? stored;
      try {
        stored = await _vault.read(account.username);
      } catch (e) {
        _recordStorageError(e, '读取');
      }

      // icourse token 使用独立键名；和密码一样只保存在安全存储中。
      String? icourseToken;
      String? icoursePrivateToken;
      if (account.icourseUsername.isNotEmpty || account.icourseConnected) {
        try {
          icourseToken = await _vault.read(_icourseTokenKey(account.username));
          icoursePrivateToken = await _vault.read(
            _icoursePrivateTokenKey(account.username),
          );
        } catch (e) {
          _recordStorageError(e, '读取');
        }
      }

      if (stored != null && stored.isNotEmpty) {
        resolvedPasswords[account.username] = stored;
        if (legacy.isNotEmpty) {
          // 安全存储里已有密码，旧版明文可以安全删除。
          _legacyPasswords.remove(account.username);
          migrated = true;
        }
      } else if (legacy.isNotEmpty) {
        // 旧版明文密码迁移到安全存储。
        try {
          await _vault.write(account.username, legacy);
          resolvedPasswords[account.username] = legacy;
          _legacyPasswords.remove(account.username);
          migrated = true;
        } catch (e) {
          _recordStorageError(e, '保存');
          // 安全存储不可用时密码只保留在内存中；原明文数据暂不删除，
          // 避免用户密码丢失，但绝不会把新密码写入明文。
          resolvedPasswords[account.username] = legacy;
        }
      }

      _accounts.add(
        account.copyWith(
          password: resolvedPasswords[account.username] ?? '',
          icourseToken: icourseToken ?? '',
          icoursePrivateToken: icoursePrivateToken ?? '',
        ),
      );
    }

    if (migrated) await _save();
    _loaded = true;
    return List.unmodifiable(_accounts);
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    final list = _accounts.map((account) {
      final json = account.toJson();
      final legacy = _legacyPasswords[account.username];
      // 仅当旧版密码尚未成功迁移时才保留原字段，避免数据丢失。
      // 新密码永远只写入安全存储。
      if (legacy != null && legacy.isNotEmpty) {
        json['password'] = legacy;
      }
      return json;
    }).toList();
    await prefs.setString(_accountsKey, jsonEncode(list));
  }

  /// 新增账号（若档案主键已存在则更新信息）。
  ///
  /// 如果档案主键不同、但星立方平台用户 ID 能确认是同一个学生（例如旧版
  /// 直接拿登录名当主键，升级后第一次登录才拿到用户 ID），则复用旧档案，
  /// 避免产生重复档案。仅凭姓名相同绝不合并：同名同密码可能是两个学生。
  ///
  /// 第一个账号自动设为默认。返回保存后的账号。
  Future<Account> addOrUpdate(Account account) async {
    await load();

    var idx = _accounts.indexWhere((a) => a.username == account.username);
    if (idx < 0 && account.hasXlfIdentity) {
      idx = _accounts.indexWhere(
        (a) =>
            a.hasXlfAccount &&
            a.matchXlfIdentity(
                  loginName: account.xlfLoginUsername,
                  userId: account.userId,
                  schoolId: account.schoolId,
                ) ==
                XlfIdentityMatch.same,
      );
    }

    // 更新已有档案时必须写回它原本的安全存储键，不能使用调用方新生成的键，
    // 否则下次启动会读不到刚保存的密码 / token。
    final profileKey = idx >= 0 ? _accounts[idx].username : account.username;

    if (account.password.isNotEmpty) {
      try {
        await _vault.write(profileKey, account.password);
        _legacyPasswords.remove(profileKey);
      } catch (e) {
        _recordStorageError(e, '保存');
        // 不把新密码写入 shared_preferences；当前会话仍可使用内存中的密码。
      }
    }
    if (account.icourseToken.isNotEmpty) {
      try {
        await _vault.write(_icourseTokenKey(profileKey), account.icourseToken);
      } catch (e) {
        _recordStorageError(e, '保存');
      }
    }
    if (account.icoursePrivateToken.isNotEmpty) {
      try {
        await _vault.write(
          _icoursePrivateTokenKey(profileKey),
          account.icoursePrivateToken,
        );
      } catch (e) {
        _recordStorageError(e, '保存');
      }
    }

    // 首次添加视为默认账号；更新已有账号时保留其默认标记，
    // 避免重新登录已保存账号后默认账号被意外取消。
    final saved = account.copyWith(
      isDefault: _accounts.isEmpty
          ? true
          : (account.isDefault || (idx >= 0 && _accounts[idx].isDefault)),
    );
    if (idx >= 0) {
      final old = _accounts[idx];
      // icourse 换绑到另一个用户时，旧的头像 / 姓名不能继续沿用。
      final rebind =
          saved.icourseUserId != null &&
          old.icourseUserId != null &&
          saved.icourseUserId != old.icourseUserId;
      final tokenChangedWithoutPrivate =
          saved.icoursePrivateToken.isEmpty &&
          saved.icourseToken.isNotEmpty &&
          old.icourseToken.isNotEmpty &&
          saved.icourseToken != old.icourseToken;
      if (rebind || tokenChangedWithoutPrivate) {
        try {
          await _vault.delete(_icoursePrivateTokenKey(profileKey));
        } catch (e) {
          _recordStorageError(e, '删除');
        }
      }
      var updated = old.copyWith(
        xlfUsername: saved.xlfUsername,
        password: saved.password.isEmpty ? old.password : saved.password,
        icourseToken: saved.icourseToken.isEmpty
            ? old.icourseToken
            : saved.icourseToken,
        icoursePrivateToken: tokenChangedWithoutPrivate
            ? ''
            : (saved.icoursePrivateToken.isEmpty
                  ? old.icoursePrivateToken
                  : saved.icoursePrivateToken),
        icourseUsername: saved.icourseUsername.isEmpty
            ? old.icourseUsername
            : saved.icourseUsername,
        // 只带星立方信息的更新不应该把已有未来学苑连接状态改掉。
        icourseConnected: saved.icourseUsername.isEmpty
            ? old.icourseConnected
            : saved.icourseConnected,
        clearIcourseProfile: rebind,
        schoolName: saved.schoolName,
        className: saved.className,
        userId: saved.userId,
        schoolId: saved.schoolId,
        classId: saved.classId,
        // 确认状态只会从「未确认」变成「已确认」，不会被登录结果重置。
        xlfIdentityConfirmed:
            saved.xlfIdentityConfirmed || old.xlfIdentityConfirmed,
        isDefault: saved.isDefault,
        lastLoginAt: saved.lastLoginAt,
      );
      updated = updated.copyWith(
        icourseUserId: saved.icourseUserId ?? old.icourseUserId,
        icourseFullName: saved.icourseFullName ?? old.icourseFullName,
        icourseSiteUrl: saved.icourseSiteUrl ?? old.icourseSiteUrl,
        icourseUserPictureUrl:
            saved.icourseUserPictureUrl ?? old.icourseUserPictureUrl,
      );
      _accounts[idx] = updated;
      await _save();
      return updated;
    } else {
      _accounts.add(saved);
    }
    await _save();
    return saved;
  }

  /// 删除账号。若删除的是默认账号，则把剩余第一个账号设为默认。
  /// 至少保留一个账号：当只剩一个时抛出 [StateError]。
  Future<void> remove(String username) async {
    await load();
    if (_accounts.length <= 1) {
      throw StateError('至少保留一个账号');
    }
    final removing = _accounts.firstWhere((a) => a.username == username);
    final wasDefault = removing.isDefault;
    _accounts.removeWhere((a) => a.username == username);
    _legacyPasswords.remove(username);
    try {
      await _vault.delete(username);
      await _vault.delete(_icourseTokenKey(username));
      await _vault.delete(_icoursePrivateTokenKey(username));
    } catch (e) {
      _recordStorageError(e, '删除');
    }
    if (wasDefault && _accounts.isNotEmpty) {
      _accounts[0].isDefault = true;
    }
    await _save();
  }

  /// 设置默认账号。
  Future<void> setDefault(String username) async {
    await load();
    for (final a in _accounts) {
      a.isDefault = a.username == username;
    }
    await _save();
  }

  /// 获取默认账号（无默认时返回第一个）。
  Future<Account?> getDefault() async {
    await load();
    if (_accounts.isEmpty) return null;
    return _accounts.firstWhere(
      (a) => a.isDefault,
      orElse: () => _accounts.first,
    );
  }

  /// 会话过期后用户重新登录成功时，更新安全存储中的密码。
  ///
  /// [username] 通常是星立方登录名；档案主键可能不同（例如只登录过
  /// 未来学苑、之后才绑定星立方的档案）。有平台用户 ID 时必须用它定位
  /// 档案，否则同名学生的密码会被写到错误的档案里。只有在没有 ID、且
  /// 登录名恰好唯一命中一个档案时才按姓名回退。
  Future<void> updatePassword(
    String username,
    String password, {
    String? userId,
    String? schoolId,
  }) async {
    await load();
    final targetId = userId?.trim() ?? '';
    var idx = -1;

    // 有平台 ID 时优先按身份定位；即使登录名恰好等于另一个旧档案的主键，
    // 也不能把密码写到同名学生的档案里。
    if (targetId.isNotEmpty) {
      final matches = <int>[
        for (var i = 0; i < _accounts.length; i++)
          if (_accounts[i].hasXlfAccount &&
              _accounts[i].matchXlfIdentity(
                    loginName: username,
                    userId: targetId,
                    schoolId: schoolId,
                  ) ==
                  XlfIdentityMatch.same)
            i,
      ];
      if (matches.length == 1) idx = matches.single;
    }
    if (idx < 0) {
      final keyIdx = _accounts.indexWhere((a) => a.username == username);
      // 已知平台 ID 时只允许回退到尚无 ID 的旧档案。
      if (keyIdx >= 0 &&
          (targetId.isEmpty || !_accounts[keyIdx].hasXlfIdentity)) {
        idx = keyIdx;
      }
    }
    if (idx < 0 && targetId.isEmpty) {
      final target = username.trim().toLowerCase();
      final matches = <int>[
        for (var i = 0; i < _accounts.length; i++)
          if (_accounts[i].hasXlfAccount &&
              _accounts[i].xlfLoginUsername.trim().toLowerCase() == target)
            i,
      ];
      // 同名档案不止一个时无法判断密码属于谁，宁可不动也不能写错。
      if (matches.length == 1) idx = matches.single;
    }
    if (idx < 0) return;
    final profileKey = _accounts[idx].username;
    try {
      await _vault.write(profileKey, password);
      _legacyPasswords.remove(profileKey);
    } catch (e) {
      _recordStorageError(e, '保存');
      return;
    }
    _accounts[idx] = _accounts[idx].copyWith(
      password: password,
      lastLoginAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _save();
  }

  /// 查找已占用某个星立方账号的其他档案。
  ///
  /// 优先按平台用户 ID 判断；只有双方都没有 ID 的旧数据才按登录名回退。
  /// 同名但用户 ID 不同的两个学生不算冲突。
  Account? _xlfConflict(
    String loginName, {
    String? userId,
    String? schoolId,
    String? excluding,
  }) {
    if (loginName.trim().isEmpty) return null;
    for (final account in _accounts) {
      if (account.username == excluding) continue;
      if (!account.hasXlfAccount) continue;
      final match = account.matchXlfIdentity(
        loginName: loginName,
        userId: userId,
        schoolId: schoolId,
      );
      if (match == XlfIdentityMatch.same) return account;
    }
    return null;
  }

  /// 查找已占用某个未来学苑身份的其他档案。
  ///
  /// 优先使用稳定的 userId；旧数据没有 userId 时回退到登录名。
  Account? _icourseConflict({
    String? userId,
    String? loginName,
    String? excluding,
  }) {
    final id = userId?.trim() ?? '';
    final name = loginName?.trim().toLowerCase() ?? '';
    if (id.isEmpty && name.isEmpty) return null;
    for (final account in _accounts) {
      if (account.username == excluding) continue;
      final accountId = account.icourseUserId?.trim() ?? '';
      if (id.isNotEmpty && accountId.isNotEmpty) {
        // 双方都有稳定 ID 时只认 ID；登录名相同也可能是两个 Moodle 用户。
        if (id == accountId) return account;
        continue;
      }
      if (id.isNotEmpty && accountId.isEmpty) {
        // 旧数据没有 ID，用登录名作为兜底线索。
        if (name.isNotEmpty &&
            account.icourseUsername.trim().toLowerCase() == name) {
          return account;
        }
        continue;
      }
      if (id.isEmpty && accountId.isNotEmpty) {
        if (name.isNotEmpty &&
            account.icourseUsername.trim().toLowerCase() == name) {
          return account;
        }
        continue;
      }
      if (name.isNotEmpty &&
          account.icourseUsername.trim().toLowerCase() == name) {
        return account;
      }
    }
    return null;
  }

  /// 绑定 icourse：保存 Web Service token 和站点资料。
  ///
  /// token 直接写入安全存储，后续启动无需再次输入门户密码。
  /// 返回更新后的账号；找不到该档案或该 icourse 账号已属于其他档案时
  /// 返回 null，后者可通过 [consumeBindingConflict] 取出冲突档案。
  Future<Account?> bindIcourseToken(
    String username, {
    required String token,
    String? privateToken,
    required String icourseUsername,
    String? icourseUserId,
    String? icourseFullName,
    String? icourseSiteUrl,
    String? icourseUserPictureUrl,
  }) async {
    await load();
    _lastBindingConflict = null;
    final idx = _accounts.indexWhere((a) => a.username == username);
    if (idx < 0) return null;
    final conflict = _icourseConflict(
      userId: icourseUserId,
      loginName: icourseUsername,
      excluding: username,
    );
    if (conflict != null) {
      _lastBindingConflict = conflict;
      return null;
    }
    final providedPrivateToken = (privateToken ?? '').trim();
    final previous = _accounts[idx];
    // 同一个 wstoken 的重新登录可能没有返回 privatetoken（站点复用旧 token），
    // 此时旧配对仍然有效；换成新 token 时旧 privatetoken 必须失效。
    final keepPreviousPrivate =
        providedPrivateToken.isEmpty && previous.icourseToken == token;
    try {
      await _vault.write(_icourseTokenKey(username), token);
      if (providedPrivateToken.isNotEmpty) {
        await _vault.write(
          _icoursePrivateTokenKey(username),
          providedPrivateToken,
        );
      } else if (!keepPreviousPrivate) {
        await _vault.delete(_icoursePrivateTokenKey(username));
      }
    } catch (e) {
      _recordStorageError(e, '保存');
      return null;
    }
    final updated = _accounts[idx].copyWith(
      icourseUsername: icourseUsername,
      icourseToken: token,
      icoursePrivateToken: keepPreviousPrivate
          ? previous.icoursePrivateToken
          : providedPrivateToken,
      icourseUserId: icourseUserId,
      icourseFullName: icourseFullName,
      icourseSiteUrl: icourseSiteUrl,
      icourseUserPictureUrl: icourseUserPictureUrl,
      icourseConnected: true,
    );
    _accounts[idx] = updated;
    await _save();
    return updated;
  }

  /// 按星立方登录名查找档案（忽略首尾空白）。
  ///
  /// 有平台用户 ID 时应优先传 [userId]/[schoolId]；只有旧数据才按姓名回退。
  /// 同名档案不止一个且无法用 ID 区分时返回 null，避免误更新其他人的密码。
  Future<Account?> findByXlfUsername(
    String xlfUsername, {
    String? userId,
    String? schoolId,
  }) async {
    await load();
    final target = xlfUsername.trim();
    if (target.isEmpty) return null;

    final id = userId?.trim() ?? '';
    if (id.isNotEmpty) {
      for (final account in _accounts) {
        if (account.hasXlfAccount &&
            account.matchXlfIdentity(
                  loginName: target,
                  userId: id,
                  schoolId: schoolId,
                ) ==
                XlfIdentityMatch.same) {
          return account;
        }
      }
      // 已知平台 ID 时绝不回退到同名但 ID 不同的档案；旧档案没有 ID 时
      // 只有同名档案唯一才敢回退，否则宁可返回 null 也不写错密码。
      final legacyMatches = <Account>[
        for (final account in _accounts)
          if (account.hasXlfAccount &&
              !account.hasXlfIdentity &&
              account.xlfLoginUsername.trim().toLowerCase() ==
                  target.toLowerCase())
            account,
      ];
      return legacyMatches.length == 1 ? legacyMatches.single : null;
    }

    final matches = <Account>[
      for (final account in _accounts)
        if (account.hasXlfAccount &&
            account.xlfLoginUsername.trim().toLowerCase() ==
                target.toLowerCase())
          account,
    ];
    return matches.length == 1 ? matches.single : null;
  }

  /// 把星立方登录信息绑定到已有档案。
  ///
  /// 密码写入系统安全存储，键名使用档案标识 [profileUsername] 而不是
  /// 星立方用户名，保证未来学苑-only 档案绑定星立方后仍可稳定读取。
  /// 如果该星立方账号已属于其他档案则返回 null，并记录冲突档案。
  Future<Account?> bindXlfToProfile(
    String profileUsername, {
    required String xlfUsername,
    required String password,
    required LoginResult result,
  }) async {
    await load();
    _lastBindingConflict = null;
    final idx = _accounts.indexWhere((a) => a.username == profileUsername);
    if (idx < 0) return null;
    final conflict = _xlfConflict(
      xlfUsername,
      userId: result.userId,
      schoolId: result.schoolId,
      excluding: profileUsername,
    );
    if (conflict != null) {
      _lastBindingConflict = conflict;
      return null;
    }
    try {
      await _vault.write(profileUsername, password);
      _legacyPasswords.remove(profileUsername);
    } catch (e) {
      _recordStorageError(e, '保存');
      return null;
    }
    final updated = _accounts[idx].copyWith(
      xlfUsername: xlfUsername,
      password: password,
      schoolName: result.schoolName,
      className: result.className,
      userId: result.userId,
      schoolId: result.schoolId,
      classId: result.classId,
      // 绑定使用的是刚刚拿到的平台身份，视为已确认。
      xlfIdentityConfirmed: true,
      lastLoginAt: DateTime.now().millisecondsSinceEpoch,
    );
    _accounts[idx] = updated;
    await _save();
    return updated;
  }

  /// 解绑档案的星立方账号。
  ///
  /// 每个档案至少保留一个数据源：如果该档案没有未来学苑账号则返回 null。
  Future<Account?> unbindXlf(String profileUsername) async {
    await load();
    final idx = _accounts.indexWhere((a) => a.username == profileUsername);
    if (idx < 0) return null;
    if (!_accounts[idx].hasIcourseAccount) return null;
    try {
      await _vault.delete(profileUsername);
      _legacyPasswords.remove(profileUsername);
    } catch (e) {
      _recordStorageError(e, '删除');
      return null;
    }
    final updated = _accounts[idx].copyWith(clearXlf: true);
    _accounts[idx] = updated;
    await _save();
    return updated;
  }

  /// 清除已失效的 icourse token，但保留用户名和头像等资料。
  ///
  /// 用于服务端撤销 token 后展示「需重新登录」，同时避免每次启动都拿
  /// 失效 token 重试。返回更新后的账号；找不到该账号时返回 null。
  Future<Account?> clearIcourseToken(String username) async {
    await load();
    final idx = _accounts.indexWhere((a) => a.username == username);
    if (idx < 0) return null;
    try {
      await _vault.delete(_icourseTokenKey(username));
      await _vault.delete(_icoursePrivateTokenKey(username));
    } catch (e) {
      _recordStorageError(e, '删除');
    }
    final updated = _accounts[idx].copyWith(
      icourseToken: '',
      icoursePrivateToken: '',
      icourseConnected: false,
    );
    _accounts[idx] = updated;
    await _save();
    return updated;
  }

  /// 解绑某账号的 icourse：删除安全存储中的 token 并清空绑定信息。
  ///
  /// 每个档案至少保留一个数据源：如果该档案没有星立方账号则返回 null。
  Future<Account?> clearIcourse(String username) async {
    await load();
    final idx = _accounts.indexWhere((a) => a.username == username);
    if (idx < 0) return null;
    if (!_accounts[idx].hasXlfAccount) return null;
    try {
      await _vault.delete(_icourseTokenKey(username));
      await _vault.delete(_icoursePrivateTokenKey(username));
    } catch (e) {
      _recordStorageError(e, '删除');
    }
    final updated = _accounts[idx].copyWith(clearIcourse: true);
    _accounts[idx] = updated;
    await _save();
    return updated;
  }

  /// 更新某账号的最近登录时间。
  Future<void> touch(String username) async {
    await load();
    final idx = _accounts.indexWhere((a) => a.username == username);
    if (idx >= 0) {
      _accounts[idx].lastLoginAt = DateTime.now().millisecondsSinceEpoch;
      await _save();
    }
  }

  void _recordStorageError(Object error, String action) {
    debugPrint('AccountStore: 安全存储$action失败: $error');
    // 保留第一个错误，避免后续重复错误覆盖更有价值的信息。
    if (_lastError != null) return;

    String detail;
    if (error is MissingPluginException) {
      detail = '当前平台未提供安全存储插件';
    } else if (error is PlatformException) {
      final message = error.message?.trim();
      detail = (message == null || message.isEmpty) ? error.code : message;
    } else {
      detail = error.toString();
    }
    if (detail.length > 160) {
      detail = '${detail.substring(0, 160)}…';
    }
    _lastError = '系统安全存储$action失败：$detail';
  }
}
