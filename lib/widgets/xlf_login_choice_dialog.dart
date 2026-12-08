import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../services/xlf_client.dart';
import '../services/xlf_telemetry.dart';

/// 同一星立方账号命中了多个学籍时，让用户选择本次要登录的一个。
///
/// 返回 null 表示用户取消。调用方应放弃本次登录，而不是默认取第一个，
/// 否则账号会在用户不知情的情况下切到另一个学部。
Future<XlfLoginCandidate?> showXlfLoginChoiceDialog(
  BuildContext context, {
  required List<XlfLoginCandidate> candidates,
  String title = '选择要登录的账号',
  String message = '这个用户名和密码对应多个学籍，请选择要使用的一个：',
}) {
  final scheme = Theme.of(context).colorScheme;
  final textTheme = Theme.of(context).textTheme;

  return showDialog<XlfLoginCandidate>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.school_outlined),
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(message, style: textTheme.bodyMedium),
            const SizedBox(height: 12),
            for (final candidate in candidates)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => Navigator.pop(ctx, candidate),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.account_circle_outlined,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                candidate.className.isEmpty
                                    ? '未命名班级'
                                    : candidate.className,
                                style: textTheme.titleSmall,
                              ),
                              if (candidate.schoolName.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  candidate.schoolName,
                                  style: textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        M3ETextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ],
    ),
  );
}

/// 展示学籍选择框，并统一上报「已选择 / 已取消」遥测。
///
/// 所有需要处理 [XlfAccountSelectionRequiredException] 的入口都应使用它，
/// 避免新增入口时只上报了 client 的 `identitySelectionRequired`、却漏掉结果。
Future<XlfLoginCandidate?> showXlfIdentitySelection(
  BuildContext context,
  XlfAccountSelectionRequiredException error, {
  required String source,
  required bool forced,
  String? title,
  String? message,
}) async {
  final chosen = await showXlfLoginChoiceDialog(
    context,
    candidates: error.candidates,
    title: title ?? '选择要登录的账号',
    message: message ?? '这个用户名和密码对应多个学籍，请选择要使用的一个：',
  );
  if (chosen == null) {
    XlfTelemetry.identitySelectionCancelled(
      source: source,
      candidateCount: error.candidates.length,
      preferredMissing: error.preferredUserIdMissing,
      forced: forced,
    );
  } else {
    XlfTelemetry.identitySelected(
      source: source,
      candidateCount: error.candidates.length,
      preferredMissing: error.preferredUserIdMissing,
      forced: forced,
    );
  }
  return chosen;
}
