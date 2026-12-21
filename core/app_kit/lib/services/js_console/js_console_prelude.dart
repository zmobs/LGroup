/// 注入到 QuickJS 会话里的 REPL 前置脚本。
///
/// 只做三件事：
/// 1. `__inspect` 把值格式化成终端里好读的文本；
/// 2. `__isExpression` 判断一行输入是不是表达式（只编译、不执行），
///    决定执行后要不要回显结果；
/// 3. 把 `console.*` 转发给 Dart 面板。
const String jsConsolePrelude = r'''
(function () {
  var send = function (level, args) {
    var parts = [];
    for (var i = 0; i < args.length; i++) {
      var value = args[i];
      parts.push(typeof value === 'string' ? value : __inspect(value));
    }
    sendMessage('console', JSON.stringify({ level: level, text: parts.join(' ') }));
  };

  globalThis.__inspect = function (value) {
    var type = typeof value;
    if (type === 'string') return JSON.stringify(value);
    if (type === 'number') {
      if (value !== value) return 'NaN';
      if (value === Infinity) return 'Infinity';
      if (value === -Infinity) return '-Infinity';
      if (Object.is(value, -0)) return '-0';
      return String(value);
    }
    if (type === 'boolean' || type === 'bigint') return String(value);
    if (type === 'undefined') return 'undefined';
    if (type === 'function') return '[Function: ' + (value.name || 'anonymous') + ']';
    if (type === 'symbol') return String(value);
    if (value === null) return 'null';
    if (value instanceof Error) return String(value);
    if (value instanceof Date) return value.toISOString();
    try {
      var text = JSON.stringify(value);
      if (typeof text === 'string') return text;
    } catch (error) {
      // 循环引用等情况退化成 String()。
    }
    try {
      return String(value);
    } catch (error) {
      return '[object]';
    }
  };

  // 只编译不执行：用来判断输入是不是一个表达式。
  globalThis.__isExpression = function (source) {
    try {
      new Function('return (' + source + '\n);');
      return true;
    } catch (error) {
      return false;
    }
  };

  globalThis.console = {
    log: function () { send('log', arguments); },
    info: function () { send('info', arguments); },
    warn: function () { send('warn', arguments); },
    error: function () { send('error', arguments); },
    debug: function () { send('debug', arguments); },
  };
})();
''';
