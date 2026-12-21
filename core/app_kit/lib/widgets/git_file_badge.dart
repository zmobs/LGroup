import 'package:flutter/material.dart';

import '../core/git_colors.dart';
import '../models/git_status.dart';
import '../core/design_tokens.dart';

class GitFileBadge extends StatelessWidget {
  const GitFileBadge({super.key, required this.status});

  final GitFileStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = gitStateColor(scheme, status.state);
    return Tooltip(
      message: status.label,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          status.badge,
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ),
    );
  }
}
