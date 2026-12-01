import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

/// 紧凑的增强功能提示。
///
/// 与 [EnhancementNotice] 不同：这里不提供操作按钮，整条提示可点击。
/// 点击后先淡出，再通知调用方关闭，避免提示突然消失。
class EnhancementHint extends StatefulWidget {
  const EnhancementHint({
    super.key,
    required this.message,
    required this.onTap,
    this.icon = Icons.auto_awesome,
  });

  /// 提示正文，建议保持单行，并把「点按关闭提示」写进文案。
  final String message;

  /// 淡出结束后触发（通常用于关闭本次提示）。
  final VoidCallback onTap;

  final IconData icon;

  @override
  State<EnhancementHint> createState() => _EnhancementHintState();
}

class _EnhancementHintState extends State<EnhancementHint> {
  bool _closing = false;

  void _handleTap() {
    if (_closing) return;
    setState(() => _closing = true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final foreground = scheme.onSecondaryContainer;

    return IgnorePointer(
      ignoring: _closing,
      child: AnimatedOpacity(
        opacity: _closing ? 0 : 1,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        onEnd: () {
          if (_closing) widget.onTap();
        },
        child: AnimatedScale(
          scale: _closing ? 0.98 : 1,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          child: M3ESegmentedList(
            itemCount: 1,
            outerRadius: 24,
            color: scheme.secondaryContainer,
            // 与设置项一致的紧凑边距（16 / 10），比普通列表行更矮。
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            onTap: (_) => _handleTap(),
            semanticLabelBuilder: (_) => widget.message,
            itemBuilder: (_, __) => Row(
              children: [
                Icon(widget.icon, size: 18, color: foreground),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.message,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium?.copyWith(color: foreground),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
