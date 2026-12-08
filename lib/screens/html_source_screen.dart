import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/responsive.dart';
import '../widgets/app_top_bar.dart';

/// 开发者选项：查看导入文件的原始 HTML。
class HtmlSourceScreen extends StatelessWidget {
  const HtmlSourceScreen({super.key, required this.title, required this.html});

  final String title;
  final String html;

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: html));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('原始 HTML 已复制'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) => CustomScrollView(
          slivers: [
            AppTopBar(
              title: title.isEmpty ? '原始 HTML' : title,
              subtitle: '${html.length} 个字符',
              compact: true,
              actions: [
                IconButton(
                  onPressed: () => _copy(context),
                  icon: const Icon(Icons.copy_all_outlined),
                  tooltip: '复制全部',
                ),
              ],
            ),
            SliverPadding(
              padding: centeredPadding(
                constraints.maxWidth,
                maxWidth: AppLayout.contentMaxWidth,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              ),
              sliver: SliverToBoxAdapter(
                child: SafeArea(
                  top: false,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: SelectableText(
                      html,
                      style: textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                        height: 1.45,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
