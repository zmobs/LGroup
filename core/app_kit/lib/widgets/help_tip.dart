import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

class HelpNote {
  const HelpNote({required this.icon, required this.text});

  final IconData icon;
  final String text;
}

class HelpTip extends StatelessWidget {
  const HelpTip({
    super.key,
    required this.tooltip,
    required this.onTap,
    this.icon = Icons.help_outline_rounded,
    this.size = 18,
  });

  final String tooltip;
  final VoidCallback onTap;
  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: IconButton(
        onPressed: onTap,
        icon: Icon(icon, size: size),
        color: scheme.onSurfaceVariant,
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
        padding: const EdgeInsets.all(4),
      ),
    );
  }
}

Future<void> showHelpNotesDialog(
  BuildContext context, {
  required String title,
  required IconData titleIcon,
  required List<HelpNote> notes,
  String? footer,
}) {
  final scheme = Theme.of(context).colorScheme;
  return showDialog<void>(
    context: context,
    builder: (context) {
      return AlertDialog(
        title: Row(
          children: [
            Icon(titleIcon, size: 20, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(child: Text(title)),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final note in notes) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      note.icon,
                      size: 16,
                      color: scheme.primary.withValues(alpha: 0.8),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        note.text,
                        style: TextStyle(
                          fontSize: AppTextSizes.body,
                          height: 1.6,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (footer != null)
                Text(
                  footer,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    height: 1.55,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      );
    },
  );
}
