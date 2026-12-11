import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../screens/icourse_web_login_screen.dart';
import '../services/account_store.dart';
import '../services/icourse_client.dart';

/// 未来学苑「需要重新登录」提示。
///
/// 网页插件（评分复核）使用 `privatetoken` 静默换取网页会话。旧版本只保存
/// 了 wstoken，因此升级后需要用户重新登录一次未来学苑，之后即使网站自动
/// 退出也不会再要求登录。
class IcoursePrivateTokenNotice extends StatelessWidget {
  const IcoursePrivateTokenNotice({
    super.key,
    required this.onRelogin,
    this.busy = false,
  });

  final VoidCallback onRelogin;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.verified_user_outlined,
              size: 22,
              color: scheme.onSecondaryContainer,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '需要重新登录',
                  style: textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '我们近期推出的几项新功能要求重新登录未来学苑，'
                  '使 MyXLF 支持以网页会话形式与其通信。',
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSecondaryContainer.withValues(alpha: 0.82),
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          TextButton(
            onPressed: busy ? null : onRelogin,
            child: busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('重新登录'),
          ),
        ],
      ),
    );
  }
}

/// 从未来学苑页面重新登录并保存 privatetoken。
///
/// 返回 true 表示凭证已保存，可以继续加载评分复核；失败时已经在页面上
/// 给出提示。尽量定位到当前正在使用的未来学苑档案，避免绑定到默认档案。
Future<bool> reloginIcourseForDisputes(
  BuildContext context, {
  String? icourseUserId,
}) async {
  List<Account> accounts;
  try {
    accounts = await AccountStore.instance.load();
  } catch (_) {
    accounts = const [];
  }
  if (!context.mounted) return false;

  final targetId = icourseUserId?.trim() ?? '';
  Account? account;
  if (targetId.isNotEmpty) {
    for (final item in accounts) {
      if (item.icourseUserId?.trim() == targetId) {
        account = item;
        break;
      }
    }
  }
  account ??= () {
    for (final item in accounts) {
      if (item.isDefault) return item;
    }
    return null;
  }();
  account ??= accounts.isEmpty ? null : accounts.first;

  if (account == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('没有找到未来学苑档案，请先到账号页登录'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    return false;
  }

  final result = await Navigator.of(context).push<IcourseLoginResult>(
    MaterialPageRoute(
      builder: (_) => IcourseWebLoginScreen(account: account, forceLogin: true),
      settings: const RouteSettings(name: 'Icourse Login'),
    ),
  );
  if (!context.mounted) return false;
  if (result == null) return false;
  return IcourseClient.instance.canUseWebPlugin;
}
