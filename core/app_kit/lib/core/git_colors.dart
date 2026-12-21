import 'package:flutter/material.dart';

import '../models/git_status.dart';

Color gitStateColor(ColorScheme scheme, GitFileState state) {
  return switch (state) {
    GitFileState.modified => scheme.tertiary,
    GitFileState.added => scheme.primary,
    GitFileState.renamed => scheme.primary,
    GitFileState.untracked => scheme.onSurfaceVariant,
    GitFileState.deleted => scheme.error,
    GitFileState.conflicted => scheme.error,
    GitFileState.typeChanged => scheme.tertiary,
  };
}
