import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xlf/services/developer_options.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    DeveloperOptions.instance.resetForTest();
    await DeveloperOptions.instance.init();
  });

  tearDown(() {
    DeveloperOptions.instance.resetForTest();
  });

  test('开发者选项默认关闭，连续点按 7 次后开启并持久化', () async {
    expect(DeveloperOptions.instance.enabled, isFalse);

    for (var i = 0; i < DeveloperOptions.unlockTapCount - 1; i++) {
      expect(await DeveloperOptions.instance.registerUnlockTap(), isFalse);
    }
    expect(DeveloperOptions.instance.enabled, isFalse);

    expect(await DeveloperOptions.instance.registerUnlockTap(), isTrue);
    expect(DeveloperOptions.instance.enabled, isTrue);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('xlf_developer_options_enabled'), isTrue);
  });

  test('已开启时再次完成手势会返回 true，但保持开启', () async {
    await DeveloperOptions.instance.setEnabled(true);

    var unlocked = false;
    for (var i = 0; i < DeveloperOptions.unlockTapCount; i++) {
      unlocked = await DeveloperOptions.instance.registerUnlockTap();
    }

    expect(unlocked, isTrue);
    expect(DeveloperOptions.instance.enabled, isTrue);
  });

  test('关闭开发者选项会持久化', () async {
    await DeveloperOptions.instance.setEnabled(true);
    await DeveloperOptions.instance.setEnabled(false);

    final prefs = await SharedPreferences.getInstance();
    expect(DeveloperOptions.instance.enabled, isFalse);
    expect(prefs.getBool('xlf_developer_options_enabled'), isFalse);
  });
}
