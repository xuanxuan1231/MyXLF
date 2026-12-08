import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xlf/models/icourse_models.dart';
import 'package:xlf/models/models.dart';
import 'package:xlf/services/account_store.dart';
import 'package:xlf/services/profile_login.dart';
import 'package:xlf/services/xlf_client.dart';

void main() {
  group('档案展示', () {
    test('未来学苑只有数字用户名时使用通用名称，不直接展示 ID', () {
      final account = Account(
        username: 'icourse-23234',
        xlfUsername: '',
        icourseUsername: '23234',
        icourseFullName: '',
      );
      expect(account.hasXlfAccount, isFalse);
      expect(account.icourseDisplayName, '未来学苑账号');
      expect(account.displayName, '未来学苑账号');

      final named = account.copyWith(icourseFullName: '李四');
      expect(named.displayName, '李四');
      expect(named.sourceSummary, '未来学苑 · 李四');
    });

    test('登录结果卡片不为未来学苑数字用户名展示内部 ID', () {
      final login = PendingProfileLogin.icourse(
        icourseToken: 'token',
        icourseProfile: const IcourseProfile(
          userId: 42,
          username: '23234',
          fullName: '',
        ),
      );
      expect(login.identityLabel, '未来学苑账号');
      expect(login.providerIdentityLabel, '未来学苑 · 未来学苑账号');
    });

    test('未绑定星立方时回退到未来学苑姓名', () {
      final account = Account(
        username: 'icourse-1',
        xlfUsername: '',
        icourseUsername: 'student01',
        icourseFullName: '王五',
      );
      expect(account.displayName, '王五');
    });

    test('旧版账号没有 xlfUsername 时仍视为已绑定星立方', () {
      final legacy = Account.fromJson({'username': '张三'});
      expect(legacy.hasXlfAccount, isTrue);
      expect(legacy.xlfLoginUsername, '张三');
      expect(legacy.displayName, '张三');
    });

    test('学籍确认标记可持久化，旧数据默认未确认', () {
      final legacy = Account.fromJson({'username': '张三', 'userId': '7'});
      expect(legacy.xlfIdentityConfirmed, isFalse);

      final confirmed = Account(
        username: 'xlf-2-7',
        xlfUsername: '张三',
        userId: '7',
        xlfIdentityConfirmed: true,
      );
      expect(Account.fromJson(confirmed.toJson()).xlfIdentityConfirmed, isTrue);
    });

    test('新字段可持久化，未来学苑-only 档案不会回退成档案键', () {
      final account = Account(
        username: 'icourse-42',
        xlfUsername: '',
        icourseUsername: '23234',
        icourseFullName: '李四',
        icourseUserId: '42',
      );
      final restored = Account.fromJson(account.toJson());
      expect(restored.hasXlfAccount, isFalse);
      expect(restored.displayName, '李四');
    });
  });

  group('智能推荐档案', () {
    final accounts = [
      Account(
        username: '张三',
        xlfUsername: '张三',
        schoolName: '测试中学',
        className: '高一1班',
      ),
      Account(
        username: 'icourse-42',
        xlfUsername: '',
        icourseUsername: '23234',
        icourseFullName: '李四',
        icourseUserId: '42',
      ),
    ];

    test('未来学苑 userId 一致时优先推荐已绑定档案', () {
      final login = PendingProfileLogin.icourse(
        icourseToken: 'token',
        icourseProfile: const IcourseProfile(
          userId: 42,
          username: '23234',
          fullName: '李四',
        ),
      );
      final recommendation = recommendProfile(login, accounts);
      expect(recommendation.account?.username, 'icourse-42');
      expect(recommendation.score, greaterThanOrEqualTo(1000));
      expect(recommendation.reason, contains('未来学苑账号一致'));
    });

    test('星立方姓名与未来学苑姓名一致时推荐未绑定星立方的档案', () {
      final login = PendingProfileLogin.xlf(
        xlfUsername: '李四',
        xlfPassword: 'secret',
        xlfResult: LoginResult(
          schoolName: '测试中学',
          className: '高一1班',
          userId: '7',
          schoolId: '2',
          classId: '3',
        ),
      );
      final recommendation = recommendProfile(login, accounts);
      expect(recommendation.account?.username, 'icourse-42');
      expect(recommendation.reason, contains('姓名一致'));
      expect(recommendation.reason, contains('尚未绑定星立方'));
    });

    test('同数据源已绑定其他身份时不推荐覆盖', () {
      final login = PendingProfileLogin.xlf(
        xlfUsername: '王五',
        xlfPassword: 'secret',
        xlfResult: LoginResult(
          schoolName: '测试中学',
          className: '高一2班',
          userId: '8',
          schoolId: '2',
          classId: '3',
        ),
      );
      final recommendation = recommendProfile(login, [accounts.first]);
      expect(recommendation.hasSuggestion, isFalse);
    });
  });

  group('同名星立方学生', () {
    PendingProfileLogin login({
      required String userId,
      String username = '张三',
      String password = 'same-secret',
    }) {
      return PendingProfileLogin.xlf(
        xlfUsername: username,
        xlfPassword: password,
        xlfResult: LoginResult(
          schoolName: '测试中学',
          className: '高一$userId班',
          userId: userId,
          schoolId: '2',
          classId: '3',
        ),
      );
    }

    test('同名同密码、平台用户 ID 不同的学生可以同时保存为两个档案', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);

      final firstLogin = login(userId: '7');
      final secondLogin = login(userId: '8');
      final firstKey = xlfProfileKeyForLogin(firstLogin);
      final secondKey = xlfProfileKeyForLogin(secondLogin);
      expect(firstKey, isNot(secondKey));

      await store.addOrUpdate(
        Account(
          username: firstKey,
          xlfUsername: '张三',
          password: 'same-secret',
          userId: '7',
          schoolId: '2',
          className: '高一7班',
        ),
      );
      await store.addOrUpdate(
        Account(
          username: secondKey,
          xlfUsername: '张三',
          password: 'same-secret',
          userId: '8',
          schoolId: '2',
          className: '高一8班',
        ),
      );

      final accounts = await store.load();
      expect(accounts.length, 2);
      expect(accounts.map((a) => a.userId), containsAll(['7', '8']));
      expect(vault.data[firstKey], 'same-secret');
      expect(vault.data[secondKey], 'same-secret');

      // 删除其中一个不能影响另一个的密码与档案。
      await store.remove(firstKey);
      final remaining = await store.load();
      expect(remaining.single.userId, '8');
      expect(vault.data.containsKey(firstKey), isFalse);
      expect(vault.data[secondKey], 'same-secret');
    });

    test('旧版登录名主键升级后按平台用户 ID 复用原档案', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);

      // 旧版档案：主键是登录名，但已经保存了平台用户 ID。
      await store.addOrUpdate(
        Account(
          username: '张三',
          xlfUsername: '张三',
          password: 'same-secret',
          userId: '7',
          schoolId: '2',
        ),
      );
      // 新版登录生成稳定主键；应合并回旧档案，而不是新增第二个。
      await store.addOrUpdate(
        Account(
          username: 'xlf-2-7',
          xlfUsername: '张三',
          password: 'new-secret',
          userId: '7',
          schoolId: '2',
          className: '高一7班',
        ),
      );

      final accounts = await store.load();
      expect(accounts.length, 1);
      expect(accounts.single.username, '张三');
      expect(accounts.single.className, '高一7班');
      // 密码必须写回旧档案原本的安全存储键，否则下次启动会读不到。
      expect(vault.data['张三'], 'new-secret');
      expect(vault.data.containsKey('xlf-2-7'), isFalse);
    });

    test('绑定同名但平台用户 ID 不同的星立方账号不会被判为冲突', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);
      await store.addOrUpdate(
        Account(
          username: 'xlf-2-7',
          xlfUsername: '张三',
          password: 'same-secret',
          userId: '7',
          schoolId: '2',
        ),
      );
      await store.addOrUpdate(
        Account(
          username: 'icourse-42',
          xlfUsername: '',
          icourseUsername: '23234',
          icourseUserId: '42',
        ),
      );

      final bound = await store.bindXlfToProfile(
        'icourse-42',
        xlfUsername: '张三',
        password: 'same-secret',
        result: LoginResult(
          schoolName: '测试中学',
          className: '高一8班',
          userId: '8',
          schoolId: '2',
          classId: '3',
        ),
      );
      expect(bound, isNotNull);
      expect(bound!.userId, '8');
      expect(store.consumeBindingConflict(), isNull);
    });

    test('同名档案会话恢复时按平台用户 ID 更新正确密码', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);
      await store.addOrUpdate(
        Account(
          // 旧版档案主键恰好就是登录名，和新版同名档案并存。
          username: '张三',
          xlfUsername: '张三',
          password: 'password-7',
          userId: '7',
          schoolId: '2',
        ),
      );
      await store.addOrUpdate(
        Account(
          username: 'xlf-2-8',
          xlfUsername: '张三',
          password: 'password-8',
          userId: '8',
          schoolId: '2',
        ),
      );

      await store.updatePassword(
        '张三',
        'new-password-8',
        userId: '8',
        schoolId: '2',
      );

      expect(vault.data['张三'], 'password-7');
      expect(vault.data['xlf-2-8'], 'new-password-8');
    });

    test('同名档案无法用登录名唯一定位时不修改任何密码', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);
      await store.addOrUpdate(
        Account(
          username: 'xlf-2-7',
          xlfUsername: '张三',
          password: 'password-7',
          userId: '7',
          schoolId: '2',
        ),
      );
      await store.addOrUpdate(
        Account(
          username: 'xlf-2-8',
          xlfUsername: '张三',
          password: 'password-8',
          userId: '8',
          schoolId: '2',
        ),
      );

      await store.updatePassword('张三', 'ambiguous');
      expect(vault.data['xlf-2-7'], 'password-7');
      expect(vault.data['xlf-2-8'], 'password-8');
    });

    test('智能推荐按平台用户 ID 选中同名档案中的正确一个', () {
      final accounts = [
        Account(
          username: 'xlf-2-7',
          xlfUsername: '张三',
          userId: '7',
          schoolId: '2',
        ),
        Account(
          username: 'xlf-2-8',
          xlfUsername: '张三',
          userId: '8',
          schoolId: '2',
        ),
      ];

      final recommendation = recommendProfile(login(userId: '8'), accounts);
      expect(recommendation.account?.username, 'xlf-2-8');
      expect(recommendation.reason, contains('星立方账号一致'));

      // 第三个同名但 ID 不同的学生：不能误推荐到已有档案。
      final stranger = recommendProfile(login(userId: '9'), accounts);
      expect(stranger.hasSuggestion, isFalse);
    });

    test('旧档案没有平台用户 ID 时只作不精确推荐，不当作同一账号', () {
      final legacy = Account(
        username: 'xlf-张三',
        xlfUsername: '张三',
        password: 'same-secret',
      );
      final recommendation = recommendProfile(login(userId: '7'), [legacy]);
      expect(recommendation.account?.username, 'xlf-张三');
      expect(recommendation.reason, contains('缺少平台用户 ID'));

      expect(
        legacy.matchXlfIdentity(loginName: '张三', userId: '7', schoolId: '2'),
        XlfIdentityMatch.unknown,
      );
    });
    test('旧档案缺少平台 ID 时，用户选定学籍后写回原档案且密码键不变', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);

      // 旧版本档案：主键是登录名，没有平台用户 ID。
      await store.addOrUpdate(
        Account(username: '张三', xlfUsername: '张三', password: 'same-secret'),
      );
      expect((await store.load()).single.hasXlfIdentity, isFalse);

      // 升级迁移：用户在多个学籍中选择了高一，按原主键写回。
      await store.addOrUpdate(
        Account(
          username: '张三',
          xlfUsername: '张三',
          password: 'same-secret',
          userId: '4922347',
          schoolId: '3600',
          classId: '97671',
          className: '高一2993班',
        ),
      );

      final accounts = await store.load();
      expect(accounts.length, 1);
      expect(accounts.single.username, '张三');
      expect(accounts.single.userId, '4922347');
      expect(accounts.single.classId, '97671');
      expect(accounts.single.className, '高一2993班');
      // 主键没有变化，密码仍能从原来的安全存储键读到。
      expect(vault.data['张三'], 'same-secret');
    });
    test('新建星立方档案直接标记为学籍已确认', () async {
      final created = await createProfileFromLogin(login(userId: '7'));
      expect(created.userId, '7');
      expect(created.xlfIdentityConfirmed, isTrue);
    });

    test('迁移确认状态不会被后续未确认的登录结果重置', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);

      await store.addOrUpdate(
        Account(
          username: 'xlf-2-7',
          xlfUsername: '张三',
          password: 'same-secret',
          userId: '7',
          schoolId: '2',
          xlfIdentityConfirmed: true,
        ),
      );
      // 某些旧路径会构造出默认未确认的 Account，再走 addOrUpdate。
      await store.addOrUpdate(
        Account(
          username: 'xlf-2-7',
          xlfUsername: '张三',
          password: 'same-secret',
          userId: '7',
          schoolId: '2',
          className: '高一7班',
        ),
      );

      final account = (await store.load()).single;
      expect(account.xlfIdentityConfirmed, isTrue);
      expect(account.className, '高一7班');
    });
  });

  group('档案绑定存储', () {
    test('未来学苑-only 档案可补充星立方并保留未来学苑资料', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);
      await store.addOrUpdate(
        Account(
          username: 'icourse-42',
          xlfUsername: '',
          icourseUsername: '23234',
          icourseFullName: '李四',
          icourseUserId: '42',
        ),
      );

      final bound = await store.bindXlfToProfile(
        'icourse-42',
        xlfUsername: '张三',
        password: 'secret',
        result: LoginResult(
          schoolName: '测试中学',
          className: '高一1班',
          userId: '7',
          schoolId: '2',
          classId: '3',
        ),
      );
      expect(bound, isNotNull);
      expect(bound!.hasXlfAccount, isTrue);
      expect(bound.xlfLoginUsername, '张三');
      // 补充绑定星立方不应影响已有的未来学苑资料。
      expect(bound.icourseUsername, '23234');
      expect(bound.icourseFullName, '李四');
      expect(bound.displayName, '张三');
      expect(vault.data['icourse-42'], 'secret');

      final found = await store.findByXlfUsername('张三');
      expect(found?.username, 'icourse-42');
    });

    test('会话恢复按星立方登录名更新未来学苑档案的密码', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);
      await store.addOrUpdate(
        Account(
          username: 'icourse-42',
          xlfUsername: '张三',
          password: 'old-secret',
          icourseUsername: '23234',
          icourseFullName: '李四',
          icourseUserId: '42',
        ),
      );

      // 星立方会话恢复回调传入的是星立方登录名，不是档案主键。
      await store.updatePassword('张三', 'new-secret');
      expect(vault.data['icourse-42'], 'new-secret');
      expect(vault.data.containsKey('张三'), isFalse);

      final accounts = await store.load();
      final updated = accounts.firstWhere((a) => a.username == 'icourse-42');
      expect(updated.password, 'new-secret');
    });

    test('解绑星立方后保留未来学苑资料，并删除密码', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);
      await store.addOrUpdate(
        Account(
          username: 'icourse-42',
          xlfUsername: '张三',
          password: 'secret',
          schoolName: '测试中学',
          className: '高一1班',
          userId: '7',
          icourseUsername: '23234',
          icourseToken: 'token',
          icourseUserId: '42',
          icourseFullName: '李四',
          icourseConnected: true,
        ),
      );

      final updated = await store.unbindXlf('icourse-42');
      expect(updated, isNotNull);
      expect(updated!.hasXlfAccount, isFalse);
      expect(updated.schoolName, isNull);
      expect(updated.className, isNull);
      expect(updated.userId, isNull);
      expect(updated.hasIcourseAccount, isTrue);
      expect(updated.icourseFullName, '李四');
      expect(updated.displayName, '李四');
      expect(vault.data.containsKey('icourse-42'), isFalse);
      expect(vault.data['icourse-token:icourse-42'], 'token');
    });

    test('只剩一个数据源时不允许解绑', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);
      await store.addOrUpdate(
        Account(username: '张三', xlfUsername: '张三', password: 'secret'),
      );
      await store.addOrUpdate(
        Account(
          username: 'icourse-42',
          xlfUsername: '',
          icourseUsername: '23234',
          icourseUserId: '42',
        ),
      );

      expect(await store.unbindXlf('张三'), isNull);
      expect(await store.clearIcourse('icourse-42'), isNull);
    });

    test('星立方账号已属于其他档案时拒绝重复绑定', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);
      await store.addOrUpdate(
        Account(
          username: 'xlf-2-7',
          xlfUsername: '张三',
          password: 'a',
          userId: '7',
          schoolId: '2',
        ),
      );
      await store.addOrUpdate(
        Account(
          username: 'icourse-42',
          xlfUsername: '',
          icourseUsername: '23234',
          icourseUserId: '42',
        ),
      );

      final bound = await store.bindXlfToProfile(
        'icourse-42',
        xlfUsername: '张三',
        password: 'b',
        result: LoginResult(
          schoolName: '测试中学',
          className: '高一1班',
          userId: '7',
          schoolId: '2',
          classId: '3',
        ),
      );
      expect(bound, isNull);
      expect(store.consumeBindingConflict()?.username, 'xlf-2-7');

      final accounts = await store.load();
      final target = accounts.firstWhere((a) => a.username == 'icourse-42');
      expect(target.hasXlfAccount, isFalse);
    });

    test('未来学苑账号已属于其他档案时拒绝重复绑定', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = _MemoryVault();
      final store = AccountStore.withVault(vault);
      await store.addOrUpdate(
        Account(
          username: '张三',
          xlfUsername: '张三',
          password: 'a',
          icourseUsername: '23234',
          icourseUserId: '42',
        ),
      );
      await store.addOrUpdate(
        Account(
          username: 'icourse-99',
          xlfUsername: '',
          icourseUsername: '999',
          icourseUserId: '99',
        ),
      );

      final bound = await store.bindIcourseToken(
        'icourse-99',
        token: 't',
        icourseUsername: '23234',
        icourseUserId: '42',
        icourseFullName: '李四',
      );
      expect(bound, isNull);
      expect(store.consumeBindingConflict()?.username, '张三');
      expect(vault.data.containsKey('icourse-token:icourse-99'), isFalse);
    });
  });
}

/// 测试用内存密码存储。
class _MemoryVault implements PasswordVault {
  final Map<String, String> data = {};

  @override
  Future<String?> read(String username) async => data[username];

  @override
  Future<void> write(String username, String password) async {
    data[username] = password;
  }

  @override
  Future<void> delete(String username) async {
    data.remove(username);
  }
}
