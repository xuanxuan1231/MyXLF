import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// 顶栏按钮：在系统默认浏览器打开对应的未来学苑网页。
class IcourseWebLinkButton extends StatelessWidget {
  const IcourseWebLinkButton({super.key, required this.uri});

  final Uri uri;

  Future<void> _open(BuildContext context) async {
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) throw Exception('无法打开链接');
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('无法打开浏览器：$uri'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: '在浏览器中打开未来学苑网页',
      onPressed: () => _open(context),
      icon: const Icon(Icons.open_in_new),
    );
  }
}
