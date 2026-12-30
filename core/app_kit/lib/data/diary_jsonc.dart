import 'dart:convert';

import '../core/app_logger.dart';

/// JSONC 校验错误：[line] 为 1 起的行号，[message] 为解析器原始信息。
class DiaryJsoncError {
  const DiaryJsoncError({required this.line, required this.message});

  final int line;
  final String message;
}

/// 校验 JSONC 文本（允许 `//`、`/* */` 注释与尾逗号）。
///
/// 合法或全空白时返回 null。实现上把注释和尾逗号替换为等长空白后再用
/// dart:convert 严格解析，因此报错偏移能直接映射回原始文本的行号。
DiaryJsoncError? validateDiaryJsonc(String source) {
  if (source.trim().isEmpty) {
    return null;
  }
  final stripped = _stripTrailingCommas(_stripComments(source));
  try {
    jsonDecode(stripped);
    return null;
  } on FormatException catch (error, stackTrace) {
    AppLogger.instance.warn(
      'DiaryJsonc',
      'JSONC 校验失败：${error.message}',
      error: error,
      stackTrace: stackTrace,
    );
    final offset = (error.offset ?? stripped.length).clamp(0, source.length);
    var line = 1;
    for (var i = 0; i < offset; i++) {
      if (source.codeUnitAt(i) == 0x0A) {
        line++;
      }
    }
    return DiaryJsoncError(line: line, message: error.message);
  }
}

/// 注释替换为等长空白（保留换行），字符串字面量内的 `//`、`/*` 不受影响。
String _stripComments(String source) {
  final buffer = StringBuffer();
  var inString = false;
  var i = 0;
  while (i < source.length) {
    final char = source[i];
    if (inString) {
      buffer.write(char);
      if (char == '\\' && i + 1 < source.length) {
        buffer.write(source[i + 1]);
        i += 2;
        continue;
      }
      if (char == '"') {
        inString = false;
      }
      i++;
      continue;
    }
    if (char == '"') {
      inString = true;
      buffer.write(char);
      i++;
      continue;
    }
    if (char == '/' && i + 1 < source.length && source[i + 1] == '/') {
      while (i < source.length && source[i] != '\n') {
        buffer.write(' ');
        i++;
      }
      continue;
    }
    if (char == '/' && i + 1 < source.length && source[i + 1] == '*') {
      buffer.write('  ');
      i += 2;
      while (i < source.length) {
        if (source[i] == '*' && i + 1 < source.length && source[i + 1] == '/') {
          buffer.write('  ');
          i += 2;
          break;
        }
        buffer.write(source[i] == '\n' ? '\n' : ' ');
        i++;
      }
      continue;
    }
    buffer.write(char);
    i++;
  }
  return buffer.toString();
}

/// 尾逗号（`,` 后只有空白就跟着 `}` 或 `]`）替换为空格。
String _stripTrailingCommas(String source) {
  final buffer = StringBuffer();
  var inString = false;
  for (var i = 0; i < source.length; i++) {
    final char = source[i];
    if (inString) {
      buffer.write(char);
      if (char == '\\' && i + 1 < source.length) {
        buffer.write(source[++i]);
        continue;
      }
      if (char == '"') {
        inString = false;
      }
      continue;
    }
    if (char == '"') {
      inString = true;
      buffer.write(char);
      continue;
    }
    if (char == ',') {
      var j = i + 1;
      while (j < source.length && _isJsonWhitespace(source[j])) {
        j++;
      }
      if (j < source.length && (source[j] == '}' || source[j] == ']')) {
        buffer.write(' ');
        continue;
      }
    }
    buffer.write(char);
  }
  return buffer.toString();
}

bool _isJsonWhitespace(String char) =>
    char == ' ' || char == '\t' || char == '\n' || char == '\r';

enum _JsoncTokenKind {
  open,
  close,
  comma,
  colon,
  value,
  lineComment,
  blockComment,
}

class _JsoncToken {
  const _JsoncToken(this.text, this.kind);

  final String text;
  final _JsoncTokenKind kind;
}

/// 把 JSONC 按两空格缩进重新排版。
///
/// 不走 jsonDecode：逐词法单元重写空白，因此注释、尾逗号、字符串里的转义
/// 内容都会原样保留，写坏的中间状态也能先排版、再由 [validateDiaryJsonc]
/// 报错。对同一段文本重复调用结果不变（幂等）。
String formatDiaryJsonc(String source) {
  final tokens = _tokenizeJsonc(source);
  if (tokens.isEmpty) {
    return '';
  }

  final out = StringBuffer();
  var indent = 0;
  var lineHasContent = false;
  var previousWasValue = false;

  void ensureIndent() {
    if (!lineHasContent) {
      out.write('  ' * indent);
      lineHasContent = true;
    }
  }

  void newLine() {
    out.writeln();
    lineHasContent = false;
  }

  for (var i = 0; i < tokens.length; i++) {
    final token = tokens[i];
    switch (token.kind) {
      case _JsoncTokenKind.open:
        ensureIndent();
        out.write(token.text);
        final next = i + 1 < tokens.length ? tokens[i + 1] : null;
        if (next != null &&
            ((token.text == '{' && next.text == '}') ||
                (token.text == '[' && next.text == ']'))) {
          // 空容器保持在一行。
          out.write(next.text);
          i++;
          previousWasValue = true;
          break;
        }
        indent++;
        newLine();
        previousWasValue = false;

      case _JsoncTokenKind.close:
        if (lineHasContent) {
          newLine();
        }
        if (indent > 0) {
          indent--;
        }
        ensureIndent();
        out.write(token.text);
        previousWasValue = true;

      case _JsoncTokenKind.comma:
        ensureIndent();
        out.write(',');
        newLine();
        previousWasValue = false;

      case _JsoncTokenKind.colon:
        ensureIndent();
        out.write(': ');
        previousWasValue = false;

      case _JsoncTokenKind.value:
        if (lineHasContent && previousWasValue) {
          out.write(' ');
        }
        ensureIndent();
        out.write(token.text);
        previousWasValue = true;

      case _JsoncTokenKind.lineComment:
        if (lineHasContent) {
          out.write(' ');
        } else {
          ensureIndent();
        }
        out.write(token.text);
        newLine();
        previousWasValue = false;

      case _JsoncTokenKind.blockComment:
        if (!lineHasContent || token.text.contains('\n')) {
          // 独占一行的注释：写完后换行，避免和下一条内容挤在同一行。
          if (lineHasContent) {
            newLine();
          }
          final lines = token.text.split('\n');
          for (var lineIndex = 0; lineIndex < lines.length; lineIndex++) {
            ensureIndent();
            out.write(lines[lineIndex].trimLeft());
            if (lineIndex < lines.length - 1) {
              newLine();
            }
          }
          newLine();
          previousWasValue = false;
        } else {
          out.write(' ');
          out.write(token.text);
          previousWasValue = true;
        }
    }
  }
  return out.toString().trimRight();
}

List<_JsoncToken> _tokenizeJsonc(String source) {
  final tokens = <_JsoncToken>[];
  var i = 0;
  while (i < source.length) {
    final char = source[i];
    if (_isJsonWhitespace(char)) {
      i++;
      continue;
    }
    if (char == '/' && i + 1 < source.length) {
      final next = source[i + 1];
      if (next == '/') {
        final start = i;
        i += 2;
        while (i < source.length && source[i] != '\n' && source[i] != '\r') {
          i++;
        }
        tokens.add(
          _JsoncToken(source.substring(start, i), _JsoncTokenKind.lineComment),
        );
        continue;
      }
      if (next == '*') {
        final start = i;
        i += 2;
        while (i + 1 < source.length &&
            !(source[i] == '*' && source[i + 1] == '/')) {
          i++;
        }
        i = i + 1 < source.length ? i + 2 : source.length;
        tokens.add(
          _JsoncToken(source.substring(start, i), _JsoncTokenKind.blockComment),
        );
        continue;
      }
    }
    if (char == '"') {
      final start = i++;
      while (i < source.length) {
        final current = source[i++];
        if (current == '\\' && i < source.length) {
          i++;
          continue;
        }
        if (current == '"') {
          break;
        }
      }
      tokens.add(
        _JsoncToken(source.substring(start, i), _JsoncTokenKind.value),
      );
      continue;
    }
    final punctuation = switch (char) {
      '{' || '[' => _JsoncTokenKind.open,
      '}' || ']' => _JsoncTokenKind.close,
      ',' => _JsoncTokenKind.comma,
      ':' => _JsoncTokenKind.colon,
      _ => null,
    };
    if (punctuation != null) {
      tokens.add(_JsoncToken(char, punctuation));
      i++;
      continue;
    }
    final start = i;
    while (i < source.length) {
      final current = source[i];
      if (_isJsonWhitespace(current) ||
          current == '"' ||
          current == '{' ||
          current == '}' ||
          current == '[' ||
          current == ']' ||
          current == ',' ||
          current == ':' ||
          (current == '/' &&
              i + 1 < source.length &&
              (source[i + 1] == '/' || source[i + 1] == '*'))) {
        break;
      }
      i++;
    }
    tokens.add(_JsoncToken(source.substring(start, i), _JsoncTokenKind.value));
  }
  return tokens;
}
