import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../models/models.dart';

/// 账号已被其他档案绑定时的处理方式。
enum AccountConflictAction {
  /// 进入已经绑定该账号的档案。
  enterExisting,

  /// 放弃本次登录，重新登录其他账号。
  reloginOther,
}

/// 提示「该账号已被绑定」，并展示已绑定档案的详细信息。
///
/// 返回 null 表示用户直接关闭了对话框，不做任何跳转。
Future<AccountConflictAction?> showAccountConflictDialog(
  BuildContext context, {
  required Account existing,
  required String providerLabel,
}) {
  final scheme = Theme.of(context).colorScheme;
  final textTheme = Theme.of(context).textTheme;
  final schoolLine = [
    existing.schoolName ?? '',
    existing.className ?? '',
  ].where((value) => value.trim().isNotEmpty).join(' · ');

  Widget sourceLine(String label, String value, {bool active = true}) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: textTheme.bodySmall?.copyWith(
                color: active ? scheme.onSurface : scheme.onSurfaceVariant,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }

  return showDialog<AccountConflictAction>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.link),
      title: const Text('该账号已被绑定'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('这个$providerLabel账号已属于以下档案：'),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          existing.displayName,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleMedium,
                        ),
                      ),
                      if (existing.isDefault) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '默认档案',
                            style: textTheme.labelSmall?.copyWith(
                              color: scheme.onPrimaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (schoolLine.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      schoolLine,
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  sourceLine(
                    '星立方',
                    existing.hasXlfAccount
                        ? [
                            existing.xlfLoginUsername,
                            if ((existing.userId ?? '').trim().isNotEmpty)
                              'ID ${existing.userId!.trim()}',
                          ].join(' · ')
                        : '未绑定',
                    active: existing.hasXlfAccount,
                  ),
                  sourceLine(
                    '未来学苑',
                    existing.hasIcourseAccount
                        ? existing.icourseDisplayName
                        : '未绑定',
                    active: existing.hasIcourseAccount,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '每个账号只能属于一个档案。你可以进入该档案，或重新登录其他账号。',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        M3ETextButton(
          onPressed: () =>
              Navigator.pop(ctx, AccountConflictAction.reloginOther),
          child: const Text('重新登录其他账号'),
        ),
        M3EFilledButton(
          onPressed: () =>
              Navigator.pop(ctx, AccountConflictAction.enterExisting),
          child: const Text('进入该档案'),
        ),
      ],
    ),
  );
}
