/// Py / PHP 代码源兼容层（B 组任务 2）。
///
/// iOS 上没有 Python/PHP 运行时，这里是纯 Dart 实现的常用模板子集
/// 解释器：只执行源文件里的数据抓取逻辑，网络全部走 [CodeHttpBridge]，
/// 没有文件系统/系统权限。超出子集的语法/库会明确报错（带行号），
/// 不会静默假装成功。
///
/// Py 子集（TVBox Spider 模板）：
/// - `class Spider(Spider)` + init/homeContent/categoryContent/
///   searchContent/detailContent/playerContent，返回 dict；
///   也支持模块级同名函数。
/// - 语句：赋值/多重赋值/增广赋值、if/elif/else、for、while、
///   try/except/finally、with（无上下文管理器语义）、return/break/continue。
/// - 表达式：字面量、f-string、list/dict/set/tuple、切片、推导式、
///   lambda、三元、in/is、算术与字符串 % 格式化、方法调用。
/// - 库：requests.get/post（桥）、self.fetch/post（桥）、re
///   （findall/search/match/sub/split/compile）、json、base64、
///   hashlib.md5、urllib.parse、time、random、math、sys（占位）。
/// - 不支持：BeautifulSoup/lxml/pyquery 等 HTML 库、async/yield、
///   装饰器（staticmethod/classmethod 除外）、文件读写、eval/exec、
///   多继承与元类。命中时报「不支持 …（第 N 行）」。
///
/// PHP 子集（$api/echo json 模板 + Spider 类模板）：
/// - 顶层脚本：按操作注入 $_GET（home: 无参；category: ac=videolist
///   &t&pg；search: ac=videolist&wd&pg；detail: ac=detail&ids；
///   play: ac=play&flag&id），捕获 echo 输出解析 JSON。
/// - 类模板：class Spider extends … 的 homeContent/categoryContent/
///   searchContent/detailContent/playerContent 方法，$this 属性/方法。
/// - 语法：变量/数组（=>）、字符串拼接与双引号插值、if/elseif/else、
///   foreach/for/while、function、try/catch、isset/empty、??、三元。
/// - 函数：json_encode/decode、file_get_contents（桥）、curl_* 子集
///   （桥）、preg_match/preg_match_all/preg_replace、str_replace、
///   strpos/substr/explode/implode、urlencode、base64、md5、sprintf、
///   count/array_merge/in_array 等常用函数；header() 记录后忽略。
/// - 不支持：namespace/trait/interface、heredoc、引用、eval、
///   include 其他文件（spider 基类 include 会忽略）、闭包 use。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'code_source.dart';
import 'play_request.dart';

// ---------------- 共享值工具 ----------------

bool _truthy(Object? v) {
  if (v == null || v == false) return false;
  if (v is num) return v != 0;
  if (v is String) return v.isNotEmpty && v != '0';
  if (v is List) return v.isNotEmpty;
  if (v is Map) return v.isNotEmpty;
  if (v is Set) return v.isNotEmpty;
  return true;
}

String _pyStr(Object? v) {
  if (v == null) return 'None';
  if (v == true) return 'True';
  if (v == false) return 'False';
  if (v is double && v == v.roundToDouble() && v.abs() < 1e15) {
    return v.toStringAsFixed(1);
  }
  if (v is List) return '[${v.map(_pyRepr).join(', ')}]';
  if (v is Map) {
    return '{${v.entries.map((e) => '${_pyRepr(e.key)}: ${_pyRepr(e.value)}').join(', ')}}';
  }
  return '$v';
}

String _pyRepr(Object? v) {
  if (v is String) return "'${v.replaceAll("'", r"\'")}'";
  return _pyStr(v);
}

String _phpStr(Object? v) {
  if (v == null || v == false) return '';
  if (v == true) return '1';
  if (v is List || v is Map) return 'Array';
  if (v is double && v == v.roundToDouble()) return '${v.toInt()}';
  return '$v';
}

num _toNum(Object? v, {bool php = false}) {
  if (v is num) return v;
  if (v == true) return 1;
  if (v == false || v == null) return 0;
  if (v is String) {
    final t = v.trim();
    return num.tryParse(t) ??
        (php
            ? (num.tryParse(
                    RegExp(r'^-?\d+(\.\d+)?').firstMatch(t)?.group(0) ?? '',
                  ) ??
                  0)
            : throw CodeSourceException('无法把 "$v" 转成数字'));
  }
  throw CodeSourceException('无法把 ${v.runtimeType} 转成数字');
}

bool _looseEquals(Object? a, Object? b) {
  if (a == b) return true;
  if (a is num && b is num) return a == b;
  if ((a is num && b is String) || (a is String && b is num)) {
    return _toNum(a, php: true) == _toNum(b, php: true);
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_looseEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !_looseEquals(a[k], b[k])) return false;
    }
    return true;
  }
  return false;
}

/// PHP 数组（int 键连续）转 List，其余保持 Map；递归处理。
Object? _phpArrayToDart(Object? v) {
  if (v is Map) {
    final keys = v.keys.toList();
    final isList =
        keys.isNotEmpty &&
        keys.every((k) => k is int) &&
        List.generate(keys.length, (i) => i).every(keys.contains);
    if (isList) {
      return [for (var i = 0; i < keys.length; i++) _phpArrayToDart(v[i])];
    }
    return {for (final e in v.entries) '${e.key}': _phpArrayToDart(e.value)};
  }
  if (v is List) return [for (final e in v) _phpArrayToDart(e)];
  return v;
}

/// 纯 Dart MD5（py hashlib.md5 / php md5 共用，crypto 包离线不可得）。
String md5Hex(List<int> input) {
  const s = [
    7,
    12,
    17,
    22,
    7,
    12,
    17,
    22,
    7,
    12,
    17,
    22,
    7,
    12,
    17,
    22,
    5,
    9,
    14,
    20,
    5,
    9,
    14,
    20,
    5,
    9,
    14,
    20,
    5,
    9,
    14,
    20,
    4,
    11,
    16,
    23,
    4,
    11,
    16,
    23,
    4,
    11,
    16,
    23,
    4,
    11,
    16,
    23,
    6,
    10,
    15,
    21,
    6,
    10,
    15,
    21,
    6,
    10,
    15,
    21,
    6,
    10,
    15,
    21,
  ];
  const k = [
    0xd76aa478,
    0xe8c7b756,
    0x242070db,
    0xc1bdceee,
    0xf57c0faf,
    0x4787c62a,
    0xa8304613,
    0xfd469501,
    0x698098d8,
    0x8b44f7af,
    0xffff5bb1,
    0x895cd7be,
    0x6b901122,
    0xfd987193,
    0xa679438e,
    0x49b40821,
    0xf61e2562,
    0xc040b340,
    0x265e5a51,
    0xe9b6c7aa,
    0xd62f105d,
    0x02441453,
    0xd8a1e681,
    0xe7d3fbc8,
    0x21e1cde6,
    0xc33707d6,
    0xf4d50d87,
    0x455a14ed,
    0xa9e3e905,
    0xfcefa3f8,
    0x676f02d9,
    0x8d2a4c8a,
    0xfffa3942,
    0x8771f681,
    0x6d9d6122,
    0xfde5380c,
    0xa4beea44,
    0x4bdecfa9,
    0xf6bb4b60,
    0xbebfbc70,
    0x289b7ec6,
    0xeaa127fa,
    0xd4ef3085,
    0x04881d05,
    0xd9d4d039,
    0xe6db99e5,
    0x1fa27cf8,
    0xc4ac5665,
    0xf4292244,
    0x432aff97,
    0xab9423a7,
    0xfc93a039,
    0x655b59c3,
    0x8f0ccc92,
    0xffeff47d,
    0x85845dd1,
    0x6fa87e4f,
    0xfe2ce6e0,
    0xa3014314,
    0x4e0811a1,
    0xf7537e82,
    0xbd3af235,
    0x2ad7d2bb,
    0xeb86d391,
  ];
  int rotl(int x, int c) => ((x << c) | (x >> (32 - c))) & 0xffffffff;
  final msg = List<int>.of(input);
  final bitLen = input.length * 8;
  msg.add(0x80);
  while (msg.length % 64 != 56) {
    msg.add(0);
  }
  for (var i = 0; i < 8; i++) {
    msg.add((bitLen >> (8 * i)) & 0xff);
  }
  var a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
  for (var chunk = 0; chunk < msg.length; chunk += 64) {
    final m = List<int>.generate(16, (i) {
      final o = chunk + i * 4;
      return msg[o] |
          (msg[o + 1] << 8) |
          (msg[o + 2] << 16) |
          (msg[o + 3] << 24);
    });
    var a = a0, b = b0, c = c0, d = d0;
    for (var i = 0; i < 64; i++) {
      int f, g;
      if (i < 16) {
        f = (b & c) | (~b & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | (~d & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | ~d);
        g = (7 * i) % 16;
      }
      f = (f + a + k[i] + m[g]) & 0xffffffff;
      a = d;
      d = c;
      c = b;
      b = (b + rotl(f, s[i])) & 0xffffffff;
    }
    a0 = (a0 + a) & 0xffffffff;
    b0 = (b0 + b) & 0xffffffff;
    c0 = (c0 + c) & 0xffffffff;
    d0 = (d0 + d) & 0xffffffff;
  }
  String hex(int v) => [
    0,
    8,
    16,
    24,
  ].map((sh) => ((v >> sh) & 0xff).toRadixString(16).padLeft(2, '0')).join();
  return hex(a0) + hex(b0) + hex(c0) + hex(d0);
}

// ---------------- AST / 环境 ----------------

class _N {
  _N(this.kind, this.line, {this.value, this.kids = const [], this.extra});
  final String kind;
  final int line;
  final Object? value;
  final List<_N> kids;
  final Object? extra;
}

class _Env {
  _Env([this.parent]);
  final _Env? parent;
  final Map<String, Object?> vars = {};

  Object? lookup(String name) {
    if (vars.containsKey(name)) return vars[name];
    return parent?.lookup(name);
  }

  bool has(String name) =>
      vars.containsKey(name) || (parent?.has(name) ?? false);

  void set(String name, Object? value) {
    // 函数内赋值写本地；顶层/类作用域同样写当前层。
    vars[name] = value;
  }
}

class _ReturnSignal {
  _ReturnSignal(this.value);
  final Object? value;
}

class _BreakSignal {}

class _ContinueSignal {}

class _ScriptThrow {
  _ScriptThrow(this.type, this.message);
  final String type;
  final String message;
  @override
  String toString() => '$type: $message';
}

CodeSourceException _unsupported(String lang, String what, int line) =>
    CodeSourceException('$lang 子集不支持$what（第 $line 行）');

typedef _BuiltinFn = Future<Object?> Function(
  List<Object?> args,
  Map<String, Object?> kwargs,
);

class _Builtin {
  _Builtin(this.name, this.fn);
  final String name;
  final _BuiltinFn fn;
}

class _Module {
  _Module(this.name, this.members, {this.unsupported = false});
  final String name;
  final Map<String, Object?> members;
  final bool unsupported;
}

class _PyClass {
  _PyClass(this.name, this.methods, this.classVars);
  final String name;
  final Map<String, _Function> methods;
  final Map<String, Object?> classVars;
}

class _PyObject {
  _PyObject(this.cls);
  final _PyClass cls;
  final Map<String, Object?> fields = {};
}

class _Function {
  _Function({
    required this.name,
    required this.params,
    required this.defaults,
    required this.body,
    required this.env,
    this.isStatic = false,
    this.isClassMethod = false,
  });
  final String name;
  final List<String> params;
  final Map<String, _N> defaults;
  final List<_N> body;
  final _Env env;
  final bool isStatic;
  final bool isClassMethod;
}

class _BoundMethod {
  _BoundMethod(this.self, this.fn);
  final Object? self;
  final _Function fn;
}

// ---------------- Py 词法 ----------------

class _Tok {
  _Tok(this.kind, this.value, this.line);
  final String kind; // name/num/str/op/newline/indent/dedent/eof
  final Object? value;
  final int line;
  @override
  String toString() => '$kind($value)@$line';
}

List<_Tok> _pyLex(String src) {
  final toks = <_Tok>[];
  final lines = src.replaceAll('\r\n', '\n').split('\n');
  final indentStack = [0];
  var bracketDepth = 0;
  var i = 0; // char index in joined source handled per-line below
  // 逐行处理缩进，括号内与三引号字符串跨行由状态机合并。
  var pending = '';
  var pendingLine = 1;
  for (var ln = 0; ln < lines.length; ln++) {
    var line = lines[ln];
    if (pending.isNotEmpty) {
      pending += '\n$line';
      // 检查三引号是否闭合 / 括号是否配平由扫描决定
      final scan = _pyScanLine(pending, pendingLine, toks, emit: false);
      if (scan.open) continue;
      line = pending;
      final startLine = pendingLine;
      pending = '';
      _pyEmitLine(line, startLine, toks, indentStack);
      continue;
    }
    final stripped = line.trim();
    if (stripped.isEmpty || stripped.startsWith('#')) continue;
    final scan = _pyScanLine(line, ln + 1, toks, emit: false);
    if (scan.open) {
      pending = line;
      pendingLine = ln + 1;
      continue;
    }
    _pyEmitLine(line, ln + 1, toks, indentStack);
  }
  if (pending.isNotEmpty) {
    throw CodeSourceException('Py 语法错误：字符串或括号未闭合（第 $pendingLine 行）');
  }
  while (indentStack.length > 1) {
    indentStack.removeLast();
    toks.add(_Tok('dedent', null, lines.length));
  }
  toks.add(_Tok('eof', null, lines.length));
  i = bracketDepth; // silence unused style; bracketDepth tracked in scan
  assert(i == 0 || true);
  return toks;
}

class _ScanResult {
  _ScanResult(this.open);
  final bool open;
}

/// 扫描一行（或合并后的多行）判断是否未闭合（括号/三引号/续行符）。
_ScanResult _pyScanLine(
  String text,
  int line,
  List<_Tok> toks, {
  required bool emit,
}) {
  var depth = 0;
  var idx = 0;
  while (idx < text.length) {
    final ch = text[idx];
    if (ch == '#') {
      final nl = text.indexOf('\n', idx);
      if (nl < 0) break;
      idx = nl + 1;
      continue;
    }
    if (ch == '"' || ch == "'") {
      final triple = text.startsWith(ch * 3, idx);
      if (triple) {
        final end = text.indexOf(ch * 3, idx + 3);
        if (end < 0) return _ScanResult(true);
        idx = end + 3;
        continue;
      }
      idx++;
      while (idx < text.length && text[idx] != ch && text[idx] != '\n') {
        if (text[idx] == r'\') idx++;
        idx++;
      }
      idx++;
      continue;
    }
    if (ch == '(' || ch == '[' || ch == '{') depth++;
    if (ch == ')' || ch == ']' || ch == '}') depth--;
    idx++;
  }
  if (text.trimRight().endsWith(r'\')) return _ScanResult(true);
  return _ScanResult(depth > 0);
}

void _pyEmitLine(
  String text,
  int lineNo,
  List<_Tok> toks,
  List<int> indentStack,
) {
  // 缩进（tab 按 4）
  var indent = 0;
  var p = 0;
  while (p < text.length && (text[p] == ' ' || text[p] == '\t')) {
    indent += text[p] == '\t' ? 4 : 1;
    p++;
  }
  if (p >= text.length || text[p] == '#') return;
  if (indent > indentStack.last) {
    indentStack.add(indent);
    toks.add(_Tok('indent', null, lineNo));
  } else {
    while (indent < indentStack.last) {
      indentStack.removeLast();
      toks.add(_Tok('dedent', null, lineNo));
    }
  }
  var idx = p;
  var curLine = lineNo;
  while (idx < text.length) {
    final ch = text[idx];
    if (ch == '\n') {
      curLine++;
      idx++;
      continue;
    }
    if (ch == ' ' || ch == '\t' || ch == '\r') {
      idx++;
      continue;
    }
    if (ch == '#') {
      final nl = text.indexOf('\n', idx);
      if (nl < 0) break;
      idx = nl;
      continue;
    }
    if (ch == r'\' && idx + 1 < text.length && text[idx + 1] == '\n') {
      idx += 2;
      curLine++;
      continue;
    }
    // 字符串（含前缀 r/b/f 组合）
    final prefixMatch = RegExp(
      r'^([rRbBfF]{0,2})("""|'
      "'''"
      r'|"|'
      r"')",
    ).firstMatch(text.substring(idx));
    if (prefixMatch != null &&
        (ch == '"' || ch == "'" || 'rRbBfF'.contains(ch))) {
      final prefix = prefixMatch.group(1)!.toLowerCase();
      final quote = prefixMatch.group(2)!;
      final start = idx + prefixMatch.end;
      final end = text.indexOf(quote, start);
      if (end < 0) {
        throw CodeSourceException('Py 语法错误：字符串未闭合（第 $curLine 行）');
      }
      var raw = text.substring(start, end);
      curLine += '\n'.allMatches(raw).length;
      idx = end + quote.length;
      if (!prefix.contains('r')) raw = _pyUnescape(raw);
      if (prefix.contains('f')) {
        toks.add(_Tok('fstr', raw, curLine));
      } else {
        toks.add(_Tok('str', raw, curLine));
      }
      continue;
    }
    if (RegExp(r'[0-9]').hasMatch(ch) ||
        (ch == '.' &&
            idx + 1 < text.length &&
            RegExp(r'[0-9]').hasMatch(text[idx + 1]))) {
      final m = RegExp(
        r'^(0[xX][0-9a-fA-F_]+|\d[\d_]*(\.\d*)?([eE][+-]?\d+)?|\.\d+([eE][+-]?\d+)?)',
      ).firstMatch(text.substring(idx))!;
      final rawNum = m.group(0)!.replaceAll('_', '');
      final value = rawNum.toLowerCase().startsWith('0x')
          ? int.parse(rawNum.substring(2), radix: 16)
          : (rawNum.contains('.') || rawNum.toLowerCase().contains('e')
                ? double.parse(rawNum)
                : int.parse(rawNum));
      toks.add(_Tok('num', value, curLine));
      idx += m.end;
      continue;
    }
    if (RegExp(r'[A-Za-z_\u0080-\uFFFF]').hasMatch(ch)) {
      final m = RegExp(r'^[A-Za-z0-9_\u0080-\uFFFF]+')
          .firstMatch(text.substring(idx))!;
      toks.add(_Tok('name', m.group(0), curLine));
      idx += m.end;
      continue;
    }
    const ops = [
      '**=',
      '//=',
      '==',
      '!=',
      '<=',
      '>=',
      '+=',
      '-=',
      '*=',
      '/=',
      '%=',
      '**',
      '//',
      '->',
      ':=',
      '<<',
      '>>',
    ];
    var matched = false;
    for (final op in ops) {
      if (text.startsWith(op, idx)) {
        toks.add(_Tok('op', op, curLine));
        idx += op.length;
        matched = true;
        break;
      }
    }
    if (matched) continue;
    if ('+-*/%<>=()[]{},:.;@&|^~'.contains(ch)) {
      toks.add(_Tok('op', ch, curLine));
      idx++;
      continue;
    }
    throw CodeSourceException('Py 语法错误：无法识别的字符 "$ch"（第 $curLine 行）');
  }
  toks.add(_Tok('newline', null, curLine));
}

String _pyUnescape(String s) {
  final buf = StringBuffer();
  var i = 0;
  while (i < s.length) {
    if (s[i] == r'\' && i + 1 < s.length) {
      final n = s[i + 1];
      switch (n) {
        case 'n':
          buf.write('\n');
          i += 2;
        case 't':
          buf.write('\t');
          i += 2;
        case 'r':
          buf.write('\r');
          i += 2;
        case r'\':
          buf.write(r'\');
          i += 2;
        case "'":
          buf.write("'");
          i += 2;
        case '"':
          buf.write('"');
          i += 2;
        case 'u':
          if (i + 5 < s.length) {
            final code = int.tryParse(s.substring(i + 2, i + 6), radix: 16);
            if (code != null) {
              buf.writeCharCode(code);
              i += 6;
              break;
            }
          }
          buf.write(n);
          i += 2;
        default:
          buf.write(r'\');
          buf.write(n);
          i += 2;
      }
    } else {
      buf.write(s[i]);
      i++;
    }
  }
  return buf.toString();
}

// ---------------- Py 语法 ----------------

class _PyParser {
  _PyParser(this.toks);
  final List<_Tok> toks;
  var pos = 0;

  _Tok get peek => toks[pos];
  _Tok next() => toks[pos++];
  bool get atEof => peek.kind == 'eof';
  bool isOp(String op) => peek.kind == 'op' && peek.value == op;
  bool isName(String n) => peek.kind == 'name' && peek.value == n;
  bool eatOp(String op) {
    if (isOp(op)) {
      pos++;
      return true;
    }
    return false;
  }

  bool eatName(String n) {
    if (isName(n)) {
      pos++;
      return true;
    }
    return false;
  }

  void expectOp(String op) {
    if (!eatOp(op)) {
      throw CodeSourceException(
        'Py 语法错误：期望 "$op"，实际 "${peek.value}"（第 ${peek.line} 行）',
      );
    }
  }

  String expectName() {
    if (peek.kind != 'name') {
      throw CodeSourceException('Py 语法错误：期望名称（第 ${peek.line} 行）');
    }
    return next().value as String;
  }

  List<_N> parseProgram() {
    final body = <_N>[];
    while (!atEof) {
      if (peek.kind == 'newline') {
        pos++;
        continue;
      }
      body.addAll(parseStatement());
    }
    return body;
  }

  /// 套件：冒号后同行简单语句，或换行+缩进块。
  List<_N> parseSuite() {
    expectOp(':');
    if (peek.kind != 'newline') {
      final stmts = parseSimpleStatements();
      if (peek.kind == 'newline') pos++;
      return stmts;
    }
    pos++; // newline
    if (peek.kind != 'indent') {
      throw CodeSourceException('Py 语法错误：期望缩进块（第 ${peek.line} 行）');
    }
    pos++;
    final body = <_N>[];
    while (peek.kind != 'dedent' && !atEof) {
      if (peek.kind == 'newline') {
        pos++;
        continue;
      }
      body.addAll(parseStatement());
    }
    if (peek.kind == 'dedent') pos++;
    return body;
  }

  List<_N> parseStatement() {
    final decorators = <String>[];
    while (isOp('@')) {
      final line = next().line;
      final name = expectName();
      while (eatOp('.')) {
        expectName();
      }
      if (eatOp('(')) {
        // 跳过装饰器参数（平衡括号）
        var depth = 1;
        while (depth > 0 && !atEof) {
          final t = next();
          if (t.kind == 'op' && t.value == '(') depth++;
          if (t.kind == 'op' && t.value == ')') depth--;
        }
      }
      if (name != 'staticmethod' &&
          name != 'classmethod' &&
          name != 'property') {
        throw _unsupported('Py', '装饰器 @$name', line);
      }
      decorators.add(name);
      if (peek.kind == 'newline') pos++;
    }
    if (isName('def')) return [_parseDef(decorators)];
    if (isName('class')) return [_parseClass()];
    if (isName('async')) {
      throw _unsupported('Py', 'async/await', peek.line);
    }
    if (isName('if')) return [_parseIf()];
    if (isName('for')) return [_parseFor()];
    if (isName('while')) {
      final line = next().line;
      final cond = parseExpr();
      final body = parseSuite();
      if (eatName('else')) parseSuite();
      return [
        _N('while', line, kids: [cond, ...body]),
      ];
    }
    if (isName('try')) return [_parseTry()];
    if (isName('with')) {
      final line = next().line;
      final items = <_N>[];
      while (true) {
        final expr = parseExpr();
        String? alias;
        if (eatName('as')) alias = expectName();
        items.add(_N('withItem', line, value: alias, kids: [expr]));
        if (!eatOp(',')) break;
      }
      final body = parseSuite();
      return [
        _N(
          'with',
          line,
          kids: [
            ...items,
            _N('block', line, kids: body),
          ],
        ),
      ];
    }
    if (isName('import') || isName('from')) return [_parseImport()];
    final stmts = parseSimpleStatements();
    if (peek.kind == 'newline') pos++;
    return stmts;
  }

  List<_N> parseSimpleStatements() {
    final out = <_N>[_parseSimple()];
    while (eatOp(';')) {
      if (peek.kind == 'newline' || atEof) break;
      out.add(_parseSimple());
    }
    return out;
  }

  _N _parseSimple() {
    final line = peek.line;
    if (eatName('return')) {
      if (peek.kind == 'newline' || isOp(';') || atEof) {
        return _N('return', line);
      }
      final values = [parseExpr()];
      while (eatOp(',')) {
        if (peek.kind == 'newline') break;
        values.add(parseExpr());
      }
      return _N('return', line, kids: values);
    }
    if (eatName('pass')) return _N('pass', line);
    if (eatName('break')) return _N('break', line);
    if (eatName('continue')) return _N('continue', line);
    if (isName('global') ||
        isName('nonlocal') ||
        isName('del') ||
        isName('assert')) {
      throw _unsupported('Py', '语句 ${peek.value}', line);
    }
    if (eatName('raise')) {
      if (peek.kind == 'newline' || isOp(';')) return _N('raise', line);
      return _N('raise', line, kids: [parseExpr()]);
    }
    // 赋值 / 增广赋值 / 表达式语句
    final first = parseExpr();
    if (isOp('=') || _isAugOp()) {
      final op = next().value as String;
      var targets = [first];
      // a = b = value 链式
      var value = parseExpr();
      while (isOp('=')) {
        pos++;
        targets.add(value);
        value = parseExpr();
      }
      // 右侧元组 a, b
      if (eatOp(',')) {
        final elems = [value];
        while (peek.kind != 'newline' && !isOp(';') && !atEof) {
          elems.add(parseExpr());
          if (!eatOp(',')) break;
        }
        value = _N('tuple', line, kids: elems);
      }
      return _N(
        op == '=' ? 'assign' : 'augassign',
        line,
        value: op,
        kids: [...targets, value],
      );
    }
    if (eatOp(',')) {
      // 元组赋值左侧 a, b = ...
      final elems = [first];
      while (!isOp('=') && peek.kind != 'newline') {
        elems.add(parseExpr());
        if (!eatOp(',')) break;
      }
      if (eatOp('=')) {
        var value = parseExpr();
        if (eatOp(',')) {
          final rhs = [value];
          while (peek.kind != 'newline' && !isOp(';')) {
            rhs.add(parseExpr());
            if (!eatOp(',')) break;
          }
          value = _N('tuple', line, kids: rhs);
        }
        return _N(
          'assign',
          line,
          value: '=',
          kids: [
            _N('tuple', line, kids: elems),
            value,
          ],
        );
      }
      return _N('expr', line, kids: [_N('tuple', line, kids: elems)]);
    }
    return _N('expr', line, kids: [first]);
  }

  bool _isAugOp() =>
      peek.kind == 'op' &&
      ['+=', '-=', '*=', '/=', '//=', '%=', '**='].contains(peek.value);

  _N _parseDef(List<String> decorators) {
    final line = next().line; // def
    final name = expectName();
    expectOp('(');
    final params = <String>[];
    final defaults = <String, _N>{};
    var sawStar = false;
    while (!isOp(')')) {
      if (eatOp('*')) {
        sawStar = true;
        if (peek.kind == 'name') params.add('*${expectName()}');
        if (!eatOp(',')) break;
        continue;
      }
      if (eatOp('**')) {
        params.add('**${expectName()}');
        break;
      }
      final param = expectName();
      params.add(param);
      if (eatOp(':')) {
        // 类型标注跳过
        parseExpr();
      }
      if (eatOp('=')) defaults[param] = parseExpr();
      if (!eatOp(',')) break;
    }
    expectOp(')');
    if (eatOp('->')) parseExpr(); // 返回标注
    final body = parseSuite();
    return _N(
      'def',
      line,
      value: name,
      kids: body,
      extra: (params, defaults, decorators, sawStar),
    );
  }

  _N _parseClass() {
    final line = next().line;
    final name = expectName();
    final bases = <String>[];
    if (eatOp('(')) {
      while (!isOp(')')) {
        if (peek.kind == 'name') {
          bases.add(expectName());
          while (eatOp('.')) {
            bases.add(expectName());
          }
        } else {
          parseExpr();
        }
        if (!eatOp(',')) break;
      }
      expectOp(')');
    }
    final body = parseSuite();
    return _N('class', line, value: name, kids: body, extra: bases);
  }

  _N _parseIf() {
    final line = next().line;
    final branches = <_N>[];
    final cond = parseExpr();
    branches.add(
      _N(
        'branch',
        line,
        kids: [
          cond,
          _N('block', line, kids: parseSuite()),
        ],
      ),
    );
    while (isName('elif')) {
      final l = next().line;
      final c = parseExpr();
      branches.add(
        _N(
          'branch',
          l,
          kids: [
            c,
            _N('block', l, kids: parseSuite()),
          ],
        ),
      );
    }
    List<_N> elseBody = const [];
    if (eatName('else')) elseBody = parseSuite();
    return _N(
      'if',
      line,
      kids: [
        ...branches,
        _N('block', line, kids: elseBody),
      ],
    );
  }

  _N _parseFor() {
    final line = next().line;
    final targets = [_parseTarget()];
    while (eatOp(',')) {
      if (isName('in')) break;
      targets.add(_parseTarget());
    }
    if (!eatName('in')) {
      throw CodeSourceException('Py 语法错误：for 缺少 in（第 $line 行）');
    }
    final iterable = parseExpr();
    final body = parseSuite();
    if (eatName('else')) parseSuite();
    final target = targets.length == 1
        ? targets.first
        : _N('tuple', line, kids: targets);
    return _N(
      'for',
      line,
      kids: [
        target,
        iterable,
        _N('block', line, kids: body),
      ],
    );
  }

  _N _parseTry() {
    final line = next().line;
    final body = parseSuite();
    final handlers = <_N>[];
    while (isName('except')) {
      final l = next().line;
      String? typeName;
      String? alias;
      if (!isOp(':')) {
        // except (A, B) as e / except A as e
        if (eatOp('(')) {
          typeName = expectName();
          while (eatOp(',')) {
            if (peek.kind == 'name') expectName();
          }
          expectOp(')');
        } else {
          typeName = expectName();
          while (eatOp('.')) {
            typeName = expectName();
          }
        }
        if (eatName('as')) alias = expectName();
      }
      handlers.add(
        _N('except', l, value: (typeName, alias), kids: parseSuite()),
      );
    }
    List<_N> finallyBody = const [];
    if (eatName('finally')) finallyBody = parseSuite();
    if (eatName('else')) parseSuite();
    return _N(
      'try',
      line,
      kids: [
        _N('block', line, kids: body),
        ...handlers,
        _N('block', line, kids: finallyBody),
      ],
    );
  }

  _N _parseImport() {
    final line = peek.line;
    if (eatName('import')) {
      final mods = <(String, String?)>[];
      while (true) {
        var mod = expectName();
        while (eatOp('.')) {
          mod += '.${expectName()}';
        }
        String? alias;
        if (eatName('as')) alias = expectName();
        mods.add((mod, alias));
        if (!eatOp(',')) break;
      }
      if (peek.kind == 'newline') pos++;
      return _N('import', line, extra: mods);
    }
    next(); // from
    var mod = '';
    while (eatOp('.')) {
      mod += '.';
    }
    if (peek.kind == 'name') {
      mod += expectName();
      while (eatOp('.')) {
        mod += '.${expectName()}';
      }
    }
    if (!eatName('import')) {
      throw CodeSourceException('Py 语法错误：from 缺少 import（第 $line 行）');
    }
    final names = <(String, String?)>[];
    final paren = eatOp('(');
    while (true) {
      if (eatOp('*')) {
        names.add(('*', null));
      } else {
        final n = expectName();
        String? alias;
        if (eatName('as')) alias = expectName();
        names.add((n, alias));
      }
      if (!eatOp(',')) break;
      if (paren && isOp(')')) break;
    }
    if (paren) expectOp(')');
    if (peek.kind == 'newline') pos++;
    return _N('fromImport', line, value: mod, extra: names);
  }

  // ---- 表达式 ----
  _N parseExpr() {
    if (isName('lambda')) {
      final line = next().line;
      final params = <String>[];
      final defaults = <String, _N>{};
      while (!isOp(':')) {
        final p = expectName();
        params.add(p);
        if (eatOp('=')) defaults[p] = parseExpr();
        if (!eatOp(',')) break;
      }
      expectOp(':');
      final bodyExpr = parseExpr();
      return _N(
        'lambda',
        line,
        kids: [
          _N('return', line, kids: [bodyExpr]),
        ],
        extra: (params, defaults),
      );
    }
    final value = _parseOr();
    if (eatName('if')) {
      final cond = _parseOr();
      if (!eatName('else')) {
        throw CodeSourceException('Py 语法错误：三元缺少 else（第 ${peek.line} 行）');
      }
      final elseValue = parseExpr();
      return _N('ternary', value.line, kids: [cond, value, elseValue]);
    }
    return value;
  }

  _N _parseOr() {
    var left = _parseAnd();
    while (isName('or')) {
      final line = next().line;
      left = _N('or', line, kids: [left, _parseAnd()]);
    }
    return left;
  }

  _N _parseAnd() {
    var left = _parseNot();
    while (isName('and')) {
      final line = next().line;
      left = _N('and', line, kids: [left, _parseNot()]);
    }
    return left;
  }

  _N _parseNot() {
    if (isName('not')) {
      final line = next().line;
      return _N('not', line, kids: [_parseNot()]);
    }
    return _parseComparison();
  }

  _N _parseComparison() {
    var left = _parseAdd();
    while (true) {
      String? op;
      if (peek.kind == 'op' &&
          ['==', '!=', '<', '>', '<=', '>='].contains(peek.value)) {
        op = next().value as String;
      } else if (isName('in')) {
        next();
        op = 'in';
      } else if (isName('not') &&
          pos + 1 < toks.length &&
          toks[pos + 1].kind == 'name' &&
          toks[pos + 1].value == 'in') {
        pos += 2;
        op = 'not in';
      } else if (isName('is')) {
        next();
        op = eatName('not') ? 'is not' : 'is';
      }
      if (op == null) break;
      left = _N('compare', left.line, value: op, kids: [left, _parseAdd()]);
    }
    return left;
  }

  _N _parseAdd() {
    var left = _parseMul();
    while (isOp('+') || isOp('-')) {
      final op = next();
      left = _N('binop', op.line, value: op.value, kids: [left, _parseMul()]);
    }
    return left;
  }

  _N _parseMul() {
    var left = _parseUnary();
    while (peek.kind == 'op' &&
        ['*', '/', '//', '%', '@'].contains(peek.value)) {
      final op = next();
      if (op.value == '@') throw _unsupported('Py', '矩阵乘法 @', op.line);
      left = _N('binop', op.line, value: op.value, kids: [left, _parseUnary()]);
    }
    return left;
  }

  _N _parseUnary() {
    if (isOp('-') || isOp('+') || isOp('~')) {
      final op = next();
      return _N('unary', op.line, value: op.value, kids: [_parseUnary()]);
    }
    return _parsePower();
  }

  _N _parsePower() {
    final base = _parsePostfix();
    if (isOp('**')) {
      final line = next().line;
      return _N('binop', line, value: '**', kids: [base, _parseUnary()]);
    }
    return base;
  }

  _N _parsePostfix() {
    var expr = _parseAtom();
    while (true) {
      if (eatOp('.')) {
        final name = expectName();
        expr = _N('attr', expr.line, value: name, kids: [expr]);
      } else if (isOp('(')) {
        final line = next().line;
        final args = <_N>[];
        final kwargs = <String, _N>{};
        while (!isOp(')')) {
          if (eatOp('**')) {
            kwargs['**'] = parseExpr();
          } else if (eatOp('*')) {
            args.add(_N('star', line, kids: [parseExpr()]));
          } else if (peek.kind == 'name' &&
              pos + 1 < toks.length &&
              toks[pos + 1].kind == 'op' &&
              toks[pos + 1].value == '=') {
            final key = expectName();
            pos++; // =
            kwargs[key] = parseExpr();
          } else {
            args.add(parseExpr());
          }
          if (!eatOp(',')) break;
        }
        expectOp(')');
        expr = _N('call', line, kids: [expr, ...args], extra: kwargs);
      } else if (isOp('[')) {
        final line = next().line;
        // 切片或下标
        _N? lower;
        _N? upper;
        _N? step;
        var isSlice = false;
        if (!isOp(':')) lower = parseExpr();
        if (eatOp(':')) {
          isSlice = true;
          if (!isOp(':') && !isOp(']')) upper = parseExpr();
          if (eatOp(':')) {
            if (!isOp(']')) step = parseExpr();
          }
        }
        expectOp(']');
        if (isSlice) {
          expr = _N(
            'slice',
            line,
            kids: [
              expr,
              lower ?? _N('const', line),
              upper ?? _N('const', line),
              step ?? _N('const', line),
            ],
          );
        } else {
          expr = _N('index', line, kids: [expr, lower!]);
        }
      } else {
        break;
      }
    }
    return expr;
  }

  _N _parseAtom() {
    final tok = peek;
    if (tok.kind == 'num') {
      next();
      return _N('const', tok.line, value: tok.value);
    }
    if (tok.kind == 'str') {
      next();
      var value = tok.value as String;
      // 相邻字符串拼接
      while (peek.kind == 'str') {
        value += next().value as String;
      }
      return _N('const', tok.line, value: value);
    }
    if (tok.kind == 'fstr') {
      next();
      return _N('fstr', tok.line, value: tok.value);
    }
    if (tok.kind == 'name') {
      final name = next().value as String;
      switch (name) {
        case 'True':
          return _N('const', tok.line, value: true);
        case 'False':
          return _N('const', tok.line, value: false);
        case 'None':
          return _N('const', tok.line);
        case 'yield':
          throw _unsupported('Py', 'yield 生成器', tok.line);
        case 'await':
          throw _unsupported('Py', 'await', tok.line);
        default:
          return _N('name', tok.line, value: name);
      }
    }
    if (eatOp('(')) {
      if (eatOp(')')) return _N('tuple', tok.line);
      final first = parseExpr();
      if (isName('for')) {
        final comp = _parseComprehension(first, tok.line);
        expectOp(')');
        return comp;
      }
      if (eatOp(',')) {
        final elems = [first];
        while (!isOp(')')) {
          elems.add(parseExpr());
          if (!eatOp(',')) break;
        }
        expectOp(')');
        return _N('tuple', tok.line, kids: elems);
      }
      expectOp(')');
      return first;
    }
    if (eatOp('[')) {
      if (eatOp(']')) return _N('list', tok.line);
      final first = _parseStarOrExpr();
      if (isName('for')) {
        final comp = _parseComprehension(first, tok.line);
        expectOp(']');
        return comp;
      }
      final elems = [first];
      while (eatOp(',')) {
        if (isOp(']')) break;
        elems.add(_parseStarOrExpr());
      }
      expectOp(']');
      return _N('list', tok.line, kids: elems);
    }
    if (eatOp('{')) {
      if (eatOp('}')) return _N('dict', tok.line);
      final first = parseExpr();
      if (eatOp(':')) {
        final firstValue = parseExpr();
        if (isName('for')) {
          // dict 推导式：{k: v for ...}
          final comp = _parseComprehension(
            _N('pair', tok.line, kids: [first, firstValue]),
            tok.line,
            isDict: true,
          );
          expectOp('}');
          return comp;
        }
        final pairs = [
          _N('pair', tok.line, kids: [first, firstValue]),
        ];
        while (eatOp(',')) {
          if (isOp('}')) break;
          if (eatOp('**')) {
            pairs.add(_N('dictStar', tok.line, kids: [parseExpr()]));
            continue;
          }
          final k = parseExpr();
          expectOp(':');
          pairs.add(_N('pair', tok.line, kids: [k, parseExpr()]));
        }
        expectOp('}');
        return _N('dict', tok.line, kids: pairs);
      }
      if (isName('for')) {
        final comp = _parseComprehension(first, tok.line, isSet: true);
        expectOp('}');
        return comp;
      }
      final elems = [first];
      while (eatOp(',')) {
        if (isOp('}')) break;
        elems.add(parseExpr());
      }
      expectOp('}');
      return _N('set', tok.line, kids: elems);
    }
    if (eatOp('*')) {
      return _N('star', tok.line, kids: [parseExpr()]);
    }
    throw CodeSourceException('Py 语法错误：无法解析 "${tok.value}"（第 ${tok.line} 行）');
  }

  _N _parseStarOrExpr() {
    if (isOp('*')) {
      final line = next().line;
      return _N('star', line, kids: [parseExpr()]);
    }
    return parseExpr();
  }

  /// for/推导式目标：名字、元组、属性/下标，不能用完整表达式
  /// （否则会把 `x in y` 的 in 当比较运算符吞掉）。
  _N _parseTarget() {
    if (eatOp('(') || eatOp('[')) {
      final line = peek.line;
      final targets = [_parseTarget()];
      while (eatOp(',')) {
        if (isOp(')') || isOp(']')) break;
        targets.add(_parseTarget());
      }
      if (!eatOp(')') && !eatOp(']')) {
        throw CodeSourceException('Py 语法错误：目标括号未闭合（第 $line 行）');
      }
      return targets.length == 1
          ? targets.first
          : _N('tuple', line, kids: targets);
    }
    if (isOp('*')) {
      final line = next().line;
      return _N('star', line, kids: [_parseTarget()]);
    }
    // 名字 + 属性/下标链
    var expr = _parseAtom();
    while (true) {
      if (eatOp('.')) {
        expr = _N('attr', expr.line, value: expectName(), kids: [expr]);
      } else if (eatOp('[')) {
        final key = parseExpr();
        expectOp(']');
        expr = _N('index', expr.line, kids: [expr, key]);
      } else {
        break;
      }
    }
    return expr;
  }

  _N _parseComprehension(
    _N element,
    int line, {
    bool isDict = false,
    bool isSet = false,
  }) {
    // for target in iterable (if cond)* (for ...)*
    final clauses = <_N>[];
    while (isName('for') || isName('if')) {
      if (eatName('for')) {
        final targets = [_parseTarget()];
        while (eatOp(',')) {
          if (isName('in')) break;
          targets.add(_parseTarget());
        }
        if (!eatName('in')) {
          throw CodeSourceException('Py 语法错误：推导式缺少 in（第 $line 行）');
        }
        // iterable 不能吞掉后续 for/if：用 or 级解析
        final iterable = _parseOr();
        final target = targets.length == 1
            ? targets.first
            : _N('tuple', line, kids: targets);
        clauses.add(_N('compFor', line, kids: [target, iterable]));
      } else {
        next(); // if
        clauses.add(_N('compIf', line, kids: [_parseOr()]));
      }
    }
    return _N(
      'comprehension',
      line,
      value: isDict ? 'dict' : (isSet ? 'set' : 'list'),
      kids: [element, ...clauses],
    );
  }
}

// ---------------- Py 求值 ----------------

class _PyResponse {
  _PyResponse(this.resp);
  final CodeHttpResponse resp;
}

class _PyMatch {
  _PyMatch(this.match, this.groupNames);
  final RegExpMatch match;
  final List<String> groupNames;
}

class _PyRegex {
  _PyRegex(this.pattern, this.regex, this.groupNames);
  final String pattern;
  final RegExp regex;
  final List<String> groupNames;
}

class _PyRuntime {
  _PyRuntime(this.bridge, {this.logSink});
  final CodeHttpBridge bridge;
  final void Function(String message)? logSink;
  final _Env globals = _Env();
  int _steps = 0;

  static const maxSteps = 2000000;

  void _tick(int line) {
    if (++_steps > maxSteps) {
      throw CodeSourceException('Py 源执行步数超限（疑似死循环，第 $line 行附近）');
    }
  }

  Future<void> execProgram(List<_N> body) async {
    _installBuiltins();
    await _execBlock(body, globals);
  }

  Future<void> _execBlock(List<_N> body, _Env env) async {
    for (final stmt in body) {
      await _exec(stmt, env);
    }
  }

  Future<void> _exec(_N node, _Env env) async {
    _tick(node.line);
    switch (node.kind) {
      case 'pass':
        return;
      case 'expr':
        await _eval(node.kids.first, env);
        return;
      case 'return':
        Object? value;
        if (node.kids.length == 1) {
          value = await _eval(node.kids.first, env);
        } else if (node.kids.length > 1) {
          value = [for (final k in node.kids) await _eval(k, env)];
        }
        throw _ReturnSignal(value);
      case 'break':
        throw _BreakSignal();
      case 'continue':
        throw _ContinueSignal();
      case 'raise':
        if (node.kids.isEmpty) throw _ScriptThrow('Exception', 'raise');
        final v = await _eval(node.kids.first, env);
        throw _ScriptThrow('Exception', _pyStr(v));
      case 'assign':
        final value = await _eval(node.kids.last, env);
        for (final target in node.kids.sublist(0, node.kids.length - 1)) {
          await _assign(target, value, env);
        }
        return;
      case 'augassign':
        final target = node.kids.first;
        final current = await _eval(target, env);
        final rhs = await _eval(node.kids.last, env);
        final op = (node.value as String).replaceAll('=', '');
        await _assign(target, _binop(op, current, rhs, node.line), env);
        return;
      case 'if':
        for (final branch in node.kids.sublist(0, node.kids.length - 1)) {
          if (_truthy(await _eval(branch.kids.first, env))) {
            await _execBlock(branch.kids[1].kids, env);
            return;
          }
        }
        await _execBlock(node.kids.last.kids, env);
        return;
      case 'for':
        final iterable = await _eval(node.kids[1], env);
        for (final item in _iterate(iterable, node.line)) {
          _tick(node.line);
          await _assign(node.kids.first, item, env);
          try {
            await _execBlock(node.kids[2].kids, env);
          } on _ContinueSignal {
            continue;
          } on _BreakSignal {
            break;
          }
        }
        return;
      case 'while':
        while (_truthy(await _eval(node.kids.first, env))) {
          _tick(node.line);
          try {
            await _execBlock(node.kids.sublist(1), env);
          } on _ContinueSignal {
            continue;
          } on _BreakSignal {
            break;
          }
        }
        return;
      case 'try':
        final handlers = node.kids.sublist(1, node.kids.length - 1);
        try {
          try {
            await _execBlock(node.kids.first.kids, env);
          } on _ScriptThrow catch (e) {
            await _handleExcept(handlers, e.type, e.message, env, node.line);
          } on CodeSourceException catch (e) {
            // 桥/运行时错误也让 except Exception 能接住；
            // 但「不支持」类错误不吞，直接抛出让用户看到。
            if (e.message.contains('子集不支持')) rethrow;
            await _handleExcept(
              handlers,
              'Exception',
              e.message,
              env,
              node.line,
            );
          }
        } finally {
          await _execBlock(node.kids.last.kids, env);
        }
        return;
      case 'with':
        for (final item in node.kids.sublist(0, node.kids.length - 1)) {
          final value = await _eval(item.kids.first, env);
          final alias = item.value as String?;
          if (alias != null) env.set(alias, value);
        }
        await _execBlock(node.kids.last.kids, env);
        return;
      case 'def':
        final (params, defaults, decorators, _) =
            node.extra as (List<String>, Map<String, _N>, List<String>, bool);
        env.set(
          node.value as String,
          _Function(
            name: node.value as String,
            params: params,
            defaults: defaults,
            body: node.kids,
            env: env,
            isStatic: decorators.contains('staticmethod'),
            isClassMethod: decorators.contains('classmethod'),
          ),
        );
        return;
      case 'class':
        await _execClass(node, env);
        return;
      case 'import':
        for (final (mod, alias) in node.extra as List<(String, String?)>) {
          final module = _loadModule(mod);
          env.set(alias ?? mod.split('.').first, module);
        }
        return;
      case 'fromImport':
        final modName = node.value as String;
        final module = _loadModule(modName);
        for (final (name, alias) in node.extra as List<(String, String?)>) {
          if (name == '*') {
            module.members.forEach((k, v) => env.set(k, v));
          } else if (module.members.containsKey(name)) {
            env.set(alias ?? name, module.members[name]);
          } else if (module.unsupported) {
            env.set(
              alias ?? name,
              _Builtin(name, (args, kwargs) async {
                throw _unsupported('Py', '库 $modName.$name', node.line);
              }),
            );
          } else {
            throw CodeSourceException(
              'Py 源从 $modName 导入了不存在的 $name（第 ${node.line} 行）',
            );
          }
        }
        return;
      default:
        throw _unsupported('Py', '语句 ${node.kind}', node.line);
    }
  }

  Future<void> _handleExcept(
    List<_N> handlers,
    String type,
    String message,
    _Env env,
    int line,
  ) async {
    for (final handler in handlers) {
      final (typeName, alias) = handler.value as (String?, String?);
      if (typeName == null ||
          typeName == 'Exception' ||
          typeName == type ||
          typeName == 'BaseException') {
        if (alias != null) env.set(alias, '$type: $message');
        await _execBlock(handler.kids, env);
        return;
      }
    }
    throw _ScriptThrow(type, message);
  }

  Future<void> _execClass(_N node, _Env env) async {
    final classEnv = _Env(env);
    final methods = <String, _Function>{};
    final classVars = <String, Object?>{};
    for (final stmt in node.kids) {
      if (stmt.kind == 'def') {
        await _exec(stmt, classEnv);
        methods[stmt.value as String] =
            classEnv.vars[stmt.value as String] as _Function;
      } else if (stmt.kind == 'assign') {
        await _exec(stmt, classEnv);
        classEnv.vars.forEach((k, v) => classVars[k] = v);
      } else if (stmt.kind == 'pass' || stmt.kind == 'expr') {
        // 类体里的 docstring 等忽略
      } else {
        await _exec(stmt, classEnv);
      }
    }
    env.set(
      node.value as String,
      _PyClass(node.value as String, methods, classVars),
    );
  }

  List<Object?> _iterate(Object? value, int line) {
    if (value is List) return List.of(value);
    if (value is Set) return value.toList();
    if (value is Map) return value.keys.toList();
    if (value is String) return value.split('');
    throw _ScriptThrow('TypeError', '不可迭代：${value.runtimeType}（第 $line 行）');
  }

  Future<void> _assign(_N target, Object? value, _Env env) async {
    switch (target.kind) {
      case 'name':
        env.set(target.value as String, value);
        return;
      case 'tuple':
      case 'list':
        final items = _iterate(value, target.line);
        final targets = target.kids;
        final starIndex = targets.indexWhere((t) => t.kind == 'star');
        if (starIndex >= 0) {
          final before = starIndex;
          final after = targets.length - starIndex - 1;
          for (var i = 0; i < before; i++) {
            await _assign(targets[i], items[i], env);
          }
          await _assign(
            targets[starIndex].kids.first,
            items.sublist(before, items.length - after),
            env,
          );
          for (var i = 0; i < after; i++) {
            await _assign(
              targets[starIndex + 1 + i],
              items[items.length - after + i],
              env,
            );
          }
          return;
        }
        if (items.length != targets.length) {
          throw _ScriptThrow(
            'ValueError',
            '解包数量不匹配：${items.length} != ${targets.length}（第 ${target.line} 行）',
          );
        }
        for (var i = 0; i < targets.length; i++) {
          await _assign(targets[i], items[i], env);
        }
        return;
      case 'attr':
        final obj = await _eval(target.kids.first, env);
        final name = target.value as String;
        if (obj is _PyObject) {
          obj.fields[name] = value;
          return;
        }
        throw _unsupported('Py', '给 ${obj.runtimeType} 设置属性', target.line);
      case 'index':
        final obj = await _eval(target.kids.first, env);
        final key = await _eval(target.kids[1], env);
        if (obj is List) {
          var idx = _toNum(key).toInt();
          if (idx < 0) idx += obj.length;
          if (idx < 0 || idx >= obj.length) {
            throw _ScriptThrow('IndexError', '列表下标越界（第 ${target.line} 行）');
          }
          obj[idx] = value;
          return;
        }
        if (obj is Map) {
          obj[key] = value;
          return;
        }
        throw _unsupported('Py', '给 ${obj.runtimeType} 按下标赋值', target.line);
      default:
        throw _unsupported('Py', '赋值目标 ${target.kind}', target.line);
    }
  }

  Future<Object?> _eval(_N node, _Env env) async {
    _tick(node.line);
    switch (node.kind) {
      case 'const':
        return node.value;
      case 'name':
        final name = node.value as String;
        if (env.has(name)) return env.lookup(name);
        throw _ScriptThrow('NameError', '未定义的名字 $name（第 ${node.line} 行）');
      case 'fstr':
        return _evalFString(node.value as String, env, node.line);
      case 'list':
      case 'tuple':
        final out = <Object?>[];
        for (final kid in node.kids) {
          if (kid.kind == 'star') {
            out.addAll(_iterate(await _eval(kid.kids.first, env), node.line));
          } else {
            out.add(await _eval(kid, env));
          }
        }
        return out;
      case 'set':
        return {for (final kid in node.kids) await _eval(kid, env)};
      case 'dict':
        final out = <Object?, Object?>{};
        for (final pair in node.kids) {
          if (pair.kind == 'dictStar') {
            final other = await _eval(pair.kids.first, env);
            if (other is Map) out.addAll(other.cast<Object?, Object?>());
          } else {
            out[await _eval(pair.kids.first, env)] = await _eval(
              pair.kids[1],
              env,
            );
          }
        }
        return out;
      case 'comprehension':
        return _evalComprehension(node, env);
      case 'lambda':
        final (params, defaults) =
            node.extra as (List<String>, Map<String, _N>);
        return _Function(
          name: '<lambda>',
          params: params,
          defaults: defaults,
          body: node.kids,
          env: env,
        );
      case 'ternary':
        return _truthy(await _eval(node.kids.first, env))
            ? await _eval(node.kids[1], env)
            : await _eval(node.kids[2], env);
      case 'or':
        final left = await _eval(node.kids.first, env);
        return _truthy(left) ? left : await _eval(node.kids[1], env);
      case 'and':
        final left = await _eval(node.kids.first, env);
        return _truthy(left) ? await _eval(node.kids[1], env) : left;
      case 'not':
        return !_truthy(await _eval(node.kids.first, env));
      case 'unary':
        final v = await _eval(node.kids.first, env);
        return switch (node.value) {
          '-' => -_toNum(v),
          '+' => _toNum(v),
          '~' => ~_toNum(v).toInt(),
          _ => v,
        };
      case 'binop':
        final left = await _eval(node.kids.first, env);
        final right = await _eval(node.kids[1], env);
        return _binop(node.value as String, left, right, node.line);
      case 'compare':
        final left = await _eval(node.kids.first, env);
        final right = await _eval(node.kids[1], env);
        return _compare(node.value as String, left, right);
      case 'attr':
        final obj = await _eval(node.kids.first, env);
        return _getAttr(obj, node.value as String, node.line);
      case 'index':
        final obj = await _eval(node.kids.first, env);
        final key = await _eval(node.kids[1], env);
        return _index(obj, key, node.line);
      case 'slice':
        final obj = await _eval(node.kids.first, env);
        final lower = await _eval(node.kids[1], env);
        final upper = await _eval(node.kids[2], env);
        final step = await _eval(node.kids[3], env);
        return _slice(obj, lower, upper, step, node.line);
      case 'call':
        return _evalCall(node, env);
      case 'star':
        return _eval(node.kids.first, env);
      default:
        throw _unsupported('Py', '表达式 ${node.kind}', node.line);
    }
  }

  Future<Object?> _evalComprehension(_N node, _Env env) async {
    final kind = node.value as String;
    final listOut = <Object?>[];
    final mapOut = <Object?, Object?>{};
    final setOut = <Object?>{};
    Future<void> runClause(int index, _Env scope) async {
      if (index >= node.kids.length) {
        final element = node.kids.first;
        if (kind == 'dict') {
          mapOut[await _eval(element.kids.first, scope)] = await _eval(
            element.kids[1],
            scope,
          );
        } else if (kind == 'set') {
          setOut.add(await _eval(element, scope));
        } else {
          listOut.add(await _eval(element, scope));
        }
        return;
      }
      final clause = node.kids[index];
      if (clause.kind == 'compFor') {
        final iterable = await _eval(clause.kids[1], scope);
        for (final item in _iterate(iterable, clause.line)) {
          _tick(clause.line);
          final child = _Env(scope);
          await _assign(clause.kids.first, item, child);
          await runClause(index + 1, child);
        }
      } else {
        if (_truthy(await _eval(clause.kids.first, scope))) {
          await runClause(index + 1, scope);
        }
      }
    }

    await runClause(1, env);
    return switch (kind) {
      'dict' => mapOut,
      'set' => setOut,
      _ => listOut,
    };
  }

  Future<String> _evalFString(String raw, _Env env, int line) async {
    final buf = StringBuffer();
    var i = 0;
    while (i < raw.length) {
      if (raw.startsWith('{{', i)) {
        buf.write('{');
        i += 2;
      } else if (raw.startsWith('}}', i)) {
        buf.write('}');
        i += 2;
      } else if (raw[i] == '{') {
        var depth = 1;
        var j = i + 1;
        while (j < raw.length && depth > 0) {
          if (raw[j] == '{') depth++;
          if (raw[j] == '}') depth--;
          j++;
        }
        var exprText = raw.substring(i + 1, j - 1);
        // 去掉格式说明 {x:.2f} / {x!r} 的简单处理
        var repr = false;
        final bang = exprText.indexOf('!');
        if (bang > 0 && exprText.length > bang + 1) {
          repr = exprText[bang + 1] == 'r';
          exprText = exprText.substring(0, bang);
        }
        final colon = exprText.indexOf(':');
        if (colon > 0) exprText = exprText.substring(0, colon);
        final parser = _PyParser(_pyLex(exprText.trim()));
        final value = await _eval(parser.parseExpr(), env);
        buf.write(repr ? _pyRepr(value) : _pyStr(value));
        i = j;
      } else {
        buf.write(raw[i]);
        i++;
      }
    }
    return buf.toString();
  }

  Object? _binop(String op, Object? a, Object? b, int line) {
    switch (op) {
      case '+':
        if (a is String && b is String) return a + b;
        if (a is List && b is List) return [...a, ...b];
        return _toNum(a) + _toNum(b);
      case '-':
        if (a is Set && b is Set) return a.difference(b);
        return _toNum(a) - _toNum(b);
      case '*':
        if (a is String && b is num) return a * b.toInt().clamp(0, 100000);
        if (b is String && a is num) return b * a.toInt().clamp(0, 100000);
        if (a is List && b is num) {
          return [for (var i = 0; i < b.toInt().clamp(0, 10000); i++) ...a];
        }
        return _toNum(a) * _toNum(b);
      case '/':
        return _toNum(a) / _toNum(b);
      case '//':
        return (_toNum(a) / _toNum(b)).floor();
      case '%':
        if (a is String) return _pyPercentFormat(a, b);
        final r = _toNum(a) % _toNum(b);
        return r;
      case '**':
        return math.pow(_toNum(a), _toNum(b));
      default:
        throw _unsupported('Py', '运算符 $op', line);
    }
  }

  String _pyPercentFormat(String format, Object? values) {
    final args = values is List ? values : [values];
    var argIndex = 0;
    return format.replaceAllMapped(
      RegExp(r'%(\((\w+)\))?[-+ 0#]*\d*(\.\d+)?[sdifrx%]'),
      (m) {
        final spec = m.group(0)!;
        if (spec == '%%') return '%';
        Object? value;
        final key = m.group(2);
        if (key != null && values is Map) {
          value = values[key];
        } else {
          value = argIndex < args.length ? args[argIndex++] : null;
        }
        if (spec.endsWith('d') || spec.endsWith('i')) {
          return '${_toNum(value).toInt()}';
        }
        if (spec.endsWith('f')) {
          final precision =
              int.tryParse(
                RegExp(r'\.(\d+)f').firstMatch(spec)?.group(1) ?? '',
              ) ??
              6;
          return _toNum(value).toStringAsFixed(precision);
        }
        if (spec.endsWith('x')) return _toNum(value).toInt().toRadixString(16);
        if (spec.endsWith('r')) return _pyRepr(value);
        return _pyStr(value);
      },
    );
  }

  bool _compare(String op, Object? a, Object? b) {
    switch (op) {
      case '==':
        return _looseEquals(a, b);
      case '!=':
        return !_looseEquals(a, b);
      case 'is':
        return identical(a, b) || a == b;
      case 'is not':
        return !(identical(a, b) || a == b);
      case 'in':
        return _contains(b, a);
      case 'not in':
        return !_contains(b, a);
      case '<':
        return _compareOrder(a, b) < 0;
      case '>':
        return _compareOrder(a, b) > 0;
      case '<=':
        return _compareOrder(a, b) <= 0;
      case '>=':
        return _compareOrder(a, b) >= 0;
      default:
        return false;
    }
  }

  bool _contains(Object? container, Object? item) {
    if (container is String && item is String) return container.contains(item);
    if (container is List) return container.any((e) => _looseEquals(e, item));
    if (container is Set) return container.contains(item);
    if (container is Map) return container.containsKey(item);
    return false;
  }

  int _compareOrder(Object? a, Object? b) {
    if (a is num && b is num) return a.compareTo(b);
    return _pyStr(a).compareTo(_pyStr(b));
  }

  Object? _index(Object? obj, Object? key, int line) {
    if (obj is List || obj is String) {
      final seq = obj is List ? obj : (obj as String).split('');
      var idx = _toNum(key).toInt();
      if (idx < 0) idx += seq.length;
      if (idx < 0 || idx >= seq.length) {
        throw _ScriptThrow('IndexError', '下标越界（第 $line 行）');
      }
      return seq[idx];
    }
    if (obj is Map) {
      if (obj.containsKey(key)) return obj[key];
      throw _ScriptThrow('KeyError', '键不存在：$key（第 $line 行）');
    }
    throw _ScriptThrow('TypeError', '${obj.runtimeType} 不支持下标（第 $line 行）');
  }

  Object? _slice(
    Object? obj,
    Object? lower,
    Object? upper,
    Object? step,
    int line,
  ) {
    final isString = obj is String;
    final seq = obj is List
        ? obj
        : isString
        ? obj.split('')
        : throw _ScriptThrow('TypeError', '不支持切片（第 $line 行）');
    final stepInt = step == null ? 1 : _toNum(step).toInt();
    if (stepInt == 0) throw _ScriptThrow('ValueError', '切片步长不能为 0');
    int norm(Object? v, int fallback) {
      if (v == null) return fallback;
      var idx = _toNum(v).toInt();
      if (idx < 0) idx += seq.length;
      return idx.clamp(0, seq.length);
    }

    final start = norm(lower, stepInt > 0 ? 0 : seq.length - 1);
    final end = norm(upper, stepInt > 0 ? seq.length : -1);
    final out = <Object?>[];
    if (stepInt > 0) {
      for (var i = start; i < end; i += stepInt) {
        out.add(seq[i]);
      }
    } else {
      for (var i = start; i > end && i >= 0; i += stepInt) {
        if (i < seq.length) out.add(seq[i]);
      }
    }
    return isString ? out.join() : out;
  }

  Object? _getAttr(Object? obj, String name, int line) {
    if (obj is _Module) {
      if (obj.members.containsKey(name)) return obj.members[name];
      if (obj.unsupported) {
        return _Builtin(name, (args, kwargs) async {
          throw _unsupported('Py', '库 ${obj.name}.$name', line);
        });
      }
      throw _ScriptThrow('AttributeError', '${obj.name} 没有 $name（第 $line 行）');
    }
    if (obj is _PyObject) {
      if (obj.fields.containsKey(name)) return obj.fields[name];
      final method = obj.cls.methods[name];
      if (method != null) {
        return method.isStatic ? method : _BoundMethod(obj, method);
      }
      if (obj.cls.classVars.containsKey(name)) return obj.cls.classVars[name];
      // Spider 基类常用成员
      final base = _spiderBaseAttr(obj, name);
      if (base != null) return base;
      throw _ScriptThrow(
        'AttributeError',
        '${obj.cls.name} 没有属性 $name（第 $line 行）',
      );
    }
    if (obj is _PyClass) {
      final method = obj.methods[name];
      if (method != null) return method;
      if (obj.classVars.containsKey(name)) return obj.classVars[name];
      throw _ScriptThrow('AttributeError', '${obj.name} 没有 $name（第 $line 行）');
    }
    if (obj is _PyResponse) {
      return switch (name) {
        'text' => obj.resp.body,
        'content' => obj.resp.body,
        'status_code' => obj.resp.statusCode,
        'headers' => obj.resp.headers,
        'url' => obj.resp.finalUrl,
        'json' => _Builtin('json', (args, kwargs) async {
          try {
            return jsonDecode(obj.resp.body);
          } on FormatException {
            throw _ScriptThrow('ValueError', '响应不是 JSON');
          }
        }),
        'raise_for_status' => _Builtin('raise_for_status', (
          args,
          kwargs,
        ) async {
          if (obj.resp.statusCode >= 400) {
            throw _ScriptThrow('HTTPError', 'HTTP ${obj.resp.statusCode}');
          }
          return null;
        }),
        _ => throw _ScriptThrow('AttributeError', 'Response 没有 $name'),
      };
    }
    if (obj is _PyMatch) {
      return switch (name) {
        'group' => _Builtin('group', (args, kwargs) async {
          if (args.isEmpty) return obj.match.group(0);
          final key = args.first;
          if (key is String) {
            final idx = obj.groupNames.indexOf(key);
            return idx >= 0 ? obj.match.group(idx + 1) : null;
          }
          final idx = _toNum(key).toInt();
          return idx <= obj.match.groupCount ? obj.match.group(idx) : null;
        }),
        'groups' => _Builtin('groups', (args, kwargs) async {
          return [
            for (var i = 1; i <= obj.match.groupCount; i++) obj.match.group(i),
          ];
        }),
        'groupdict' => _Builtin('groupdict', (args, kwargs) async {
          return {
            for (var i = 0; i < obj.groupNames.length; i++)
              obj.groupNames[i]: obj.match.group(i + 1),
          };
        }),
        _ => throw _ScriptThrow('AttributeError', 'Match 没有 $name'),
      };
    }
    if (obj is _PyRegex) {
      return _reMethod(obj, name, line);
    }
    if (obj is String) return _strMethod(obj, name, line);
    if (obj is List) return _listMethod(obj, name, line);
    if (obj is Map) return _dictMethod(obj, name, line);
    if (obj is Set) return _setMethod(obj, name, line);
    if (obj is num) {
      if (name == 'real') return obj;
      throw _ScriptThrow('AttributeError', '数字没有 $name');
    }
    throw _ScriptThrow(
      'AttributeError',
      '${obj.runtimeType} 没有属性 $name（第 $line 行）',
    );
  }

  Object? _spiderBaseAttr(_PyObject obj, String name) {
    switch (name) {
      case 'fetch':
        return _Builtin('fetch', (args, kwargs) async {
          final url = _pyStr(args.firstOrNull);
          final headers = _headersFrom(
            kwargs['headers'] ?? (args.length > 1 ? args[1] : null),
          );
          final params = kwargs['params'] ?? (args.length > 2 ? args[2] : null);
          final resp = await bridge.request(
            url: _withParams(url, params),
            headers: headers,
          );
          return _PyResponse(resp);
        });
      case 'post':
        return _Builtin('post', (args, kwargs) async {
          final url = _pyStr(args.firstOrNull);
          final data = kwargs['data'] ?? (args.length > 1 ? args[1] : null);
          final headers = _headersFrom(kwargs['headers']);
          final resp = await _bridgePost(url, data, headers, kwargs['json']);
          return _PyResponse(resp);
        });
      case 'getProxyUrl':
        return _Builtin('getProxyUrl', (args, kwargs) async => '');
      case 'log':
        return _Builtin('log', (args, kwargs) async {
          logSink?.call(args.map(_pyStr).join(' '));
          return null;
        });
      case 'extend':
        return obj.fields['extend'] ?? '';
      case 'siteKey':
        return obj.fields['siteKey'] ?? '';
      case 'siteType':
        return obj.fields['siteType'] ?? 0;
      case 'getName':
        return _Builtin('getName', (args, kwargs) async => obj.cls.name);
      case 'isVideoFormat':
        return _Builtin('isVideoFormat', (args, kwargs) async {
          final url = _pyStr(args.firstOrNull).toLowerCase();
          return [
            '.m3u8',
            '.mp4',
            '.mkv',
            '.flv',
            '.ts',
            '.mov',
          ].any(url.contains);
        });
      case 'manualVideoCheck':
        return _Builtin('manualVideoCheck', (args, kwargs) async => false);
      case 'destroy':
        return _Builtin('destroy', (args, kwargs) async => null);
      default:
        return null;
    }
  }

  Map<String, String> _headersFrom(Object? raw) {
    if (raw is Map) {
      return {for (final e in raw.entries) '${e.key}': _pyStr(e.value)};
    }
    return const {};
  }

  String _withParams(String url, Object? params) {
    if (params is Map && params.isNotEmpty) {
      final uri = Uri.parse(url);
      return uri
          .replace(
            queryParameters: {
              ...uri.queryParameters,
              for (final e in params.entries) '${e.key}': _pyStr(e.value),
            },
          )
          .toString();
    }
    return url;
  }

  Future<CodeHttpResponse> _bridgePost(
    String url,
    Object? data,
    Map<String, String> headers,
    Object? jsonBody,
  ) {
    if (jsonBody != null) {
      return bridge.request(
        url: url,
        method: 'POST',
        headers: {'Content-Type': 'application/json', ...headers},
        body: jsonEncode(_jsonSafe(jsonBody)),
      );
    }
    if (data is Map) {
      return bridge.request(
        url: url,
        method: 'POST',
        headers: headers,
        formData: {for (final e in data.entries) '${e.key}': _pyStr(e.value)},
      );
    }
    return bridge.request(
      url: url,
      method: 'POST',
      headers: headers,
      body: data == null ? null : _pyStr(data),
    );
  }

  Object? _jsonSafe(Object? v) {
    if (v is Map) {
      return {for (final e in v.entries) '${e.key}': _jsonSafe(e.value)};
    }
    if (v is List) return [for (final e in v) _jsonSafe(e)];
    if (v is Set) return [for (final e in v) _jsonSafe(e)];
    return v;
  }

  Future<Object?> _evalCall(_N node, _Env env) async {
    final callee = await _eval(node.kids.first, env);
    final args = <Object?>[];
    for (final argNode in node.kids.sublist(1)) {
      if (argNode.kind == 'star') {
        args.addAll(_iterate(await _eval(argNode.kids.first, env), node.line));
      } else {
        args.add(await _eval(argNode, env));
      }
    }
    final kwargs = <String, Object?>{};
    final rawKwargs = node.extra as Map<String, _N>;
    for (final entry in rawKwargs.entries) {
      final value = await _eval(entry.value, env);
      if (entry.key == '**' && value is Map) {
        value.forEach((k, v) => kwargs['$k'] = v);
      } else {
        kwargs[entry.key] = value;
      }
    }
    return callValue(callee, args, kwargs, node.line);
  }

  Future<Object?> callValue(
    Object? callee,
    List<Object?> args,
    Map<String, Object?> kwargs,
    int line,
  ) async {
    _tick(line);
    if (callee is _Builtin) return callee.fn(args, kwargs);
    if (callee is _BoundMethod) {
      return _callFunction(callee.fn, [callee.self, ...args], kwargs, line);
    }
    if (callee is _Function) return _callFunction(callee, args, kwargs, line);
    if (callee is _PyClass) {
      final obj = _PyObject(callee);
      final init = callee.methods['__init__'];
      if (init != null) {
        await _callFunction(init, [obj, ...args], kwargs, line);
      }
      return obj;
    }
    throw _ScriptThrow('TypeError', '${callee.runtimeType} 不可调用（第 $line 行）');
  }

  Future<Object?> _callFunction(
    _Function fn,
    List<Object?> args,
    Map<String, Object?> kwargs,
    int line,
  ) async {
    final scope = _Env(fn.env);
    final positional = <String>[];
    String? starParam;
    String? kwargsParam;
    for (final param in fn.params) {
      if (param.startsWith('**')) {
        kwargsParam = param.substring(2);
      } else if (param.startsWith('*')) {
        starParam = param.substring(1);
      } else {
        positional.add(param);
      }
    }
    for (var i = 0; i < positional.length; i++) {
      final param = positional[i];
      if (i < args.length) {
        scope.set(param, args[i]);
      } else if (kwargs.containsKey(param)) {
        scope.set(param, kwargs.remove(param));
      } else if (fn.defaults.containsKey(param)) {
        scope.set(param, await _eval(fn.defaults[param]!, fn.env));
      } else {
        throw _ScriptThrow('TypeError', '${fn.name} 缺少参数 $param（第 $line 行）');
      }
    }
    if (args.length > positional.length) {
      if (starParam != null) {
        scope.set(starParam, args.sublist(positional.length));
      } else {
        throw _ScriptThrow('TypeError', '${fn.name} 参数过多（第 $line 行）');
      }
    } else if (starParam != null) {
      scope.set(starParam, const []);
    }
    if (kwargsParam != null) {
      scope.set(kwargsParam, Map<String, Object?>.of(kwargs));
    }
    try {
      await _execBlock(fn.body, scope);
    } on _ReturnSignal catch (r) {
      return r.value;
    }
    return null;
  }

  // ---- 字符串/列表/字典/集合方法 ----
  Object? _strMethod(String s, String name, int line) {
    _Builtin b(
      Future<Object?> Function(List<Object?>, Map<String, Object?>) fn,
    ) => _Builtin(name, fn);
    switch (name) {
      case 'strip':
        return b(
          (a, k) async =>
              a.isEmpty ? s.trim() : _stripChars(s, _pyStr(a.first)),
        );
      case 'lstrip':
        return b(
          (a, k) async => a.isEmpty
              ? s.trimLeft()
              : s.replaceFirst(
                  RegExp('^[${RegExp.escape(_pyStr(a.first))}]+'),
                  '',
                ),
        );
      case 'rstrip':
        return b(
          (a, k) async => a.isEmpty
              ? s.trimRight()
              : s.replaceFirst(
                  RegExp('[${RegExp.escape(_pyStr(a.first))}]+\$'),
                  '',
                ),
        );
      case 'split':
        return b((a, k) async {
          if (a.isEmpty || a.first == null) {
            return s.trim().isEmpty
                ? <String>[]
                : s.trim().split(RegExp(r'\s+'));
          }
          final sep = _pyStr(a.first);
          if (a.length > 1) {
            final maxSplit = _toNum(a[1]).toInt();
            final parts = s.split(sep);
            if (parts.length <= maxSplit + 1) return parts;
            return [
              ...parts.sublist(0, maxSplit),
              parts.sublist(maxSplit).join(sep),
            ];
          }
          return s.split(sep);
        });
      case 'rsplit':
        return b((a, k) async {
          final sep = a.isEmpty ? ' ' : _pyStr(a.first);
          final maxSplit = a.length > 1 ? _toNum(a[1]).toInt() : -1;
          final parts = s.split(sep);
          if (maxSplit < 0 || parts.length <= maxSplit + 1) return parts;
          return [
            parts.sublist(0, parts.length - maxSplit).join(sep),
            ...parts.sublist(parts.length - maxSplit),
          ];
        });
      case 'join':
        return b(
          (a, k) async => _iterate(a.firstOrNull, line).map(_pyStr).join(s),
        );
      case 'replace':
        return b((a, k) async => s.replaceAll(_pyStr(a[0]), _pyStr(a[1])));
      case 'startswith':
        return b(
          (a, k) async => a.first is List
              ? (a.first as List).any((e) => s.startsWith(_pyStr(e)))
              : s.startsWith(_pyStr(a.first)),
        );
      case 'endswith':
        return b(
          (a, k) async => a.first is List
              ? (a.first as List).any((e) => s.endsWith(_pyStr(e)))
              : s.endsWith(_pyStr(a.first)),
        );
      case 'find':
        return b((a, k) async => s.indexOf(_pyStr(a.first)));
      case 'rfind':
        return b((a, k) async => s.lastIndexOf(_pyStr(a.first)));
      case 'index':
        return b((a, k) async {
          final idx = s.indexOf(_pyStr(a.first));
          if (idx < 0) throw _ScriptThrow('ValueError', '子串不存在');
          return idx;
        });
      case 'count':
        return b((a, k) async => _pyStr(a.first).allMatches(s).length);
      case 'upper':
        return b((a, k) async => s.toUpperCase());
      case 'lower':
        return b((a, k) async => s.toLowerCase());
      case 'title':
        return b(
          (a, k) async => s.replaceAllMapped(
            RegExp(r'\b\w'),
            (m) => m.group(0)!.toUpperCase(),
          ),
        );
      case 'capitalize':
        return b(
          (a, k) async =>
              s.isEmpty ? s : s[0].toUpperCase() + s.substring(1).toLowerCase(),
        );
      case 'format':
        return b((a, k) async => _pyFormat(s, a, k));
      case 'encode':
        return b((a, k) async => s);
      case 'decode':
        return b((a, k) async => s);
      case 'isdigit':
        return b((a, k) async => RegExp(r'^\d+$').hasMatch(s));
      case 'isalpha':
        return b((a, k) async => RegExp(r'^[A-Za-z]+$').hasMatch(s));
      case 'zfill':
        return b((a, k) async => s.padLeft(_toNum(a.first).toInt(), '0'));
      case 'center':
        return b((a, k) async {
          final width = _toNum(a.first).toInt();
          if (s.length >= width) return s;
          final pad = width - s.length;
          return '${' ' * (pad ~/ 2)}$s${' ' * (pad - pad ~/ 2)}';
        });
      case 'partition':
        return b((a, k) async {
          final sep = _pyStr(a.first);
          final idx = s.indexOf(sep);
          if (idx < 0) return [s, '', ''];
          return [s.substring(0, idx), sep, s.substring(idx + sep.length)];
        });
      case 'splitlines':
        return b((a, k) async => s.split('\n'));
      default:
        throw _unsupported('Py', '字符串方法 .$name()', line);
    }
  }

  String _stripChars(String s, String chars) {
    final escaped = RegExp.escape(chars);
    return s
        .replaceFirst(RegExp('^[$escaped]+'), '')
        .replaceFirst(RegExp('[$escaped]+\$'), '');
  }

  String _pyFormat(
    String format,
    List<Object?> args,
    Map<String, Object?> kwargs,
  ) {
    var autoIndex = 0;
    return format.replaceAllMapped(RegExp(r'\{([^{}]*)\}'), (m) {
      final inner = m.group(1)!;
      if (inner.isEmpty) {
        return autoIndex < args.length ? _pyStr(args[autoIndex++]) : '';
      }
      final parts = inner.split(':');
      final key = parts.first;
      final index = int.tryParse(key);
      Object? value;
      if (index != null) {
        value = index < args.length ? args[index] : null;
      } else {
        value = kwargs[key];
      }
      if (parts.length > 1 && value is num) {
        final spec = parts[1];
        final precision = int.tryParse(
          RegExp(r'\.(\d+)f').firstMatch(spec)?.group(1) ?? '',
        );
        if (precision != null) return value.toStringAsFixed(precision);
      }
      return _pyStr(value);
    });
  }

  Object? _listMethod(List<dynamic> list, String name, int line) {
    _Builtin b(
      Future<Object?> Function(List<Object?>, Map<String, Object?>) fn,
    ) => _Builtin(name, fn);
    switch (name) {
      case 'append':
        return b((a, k) async {
          list.add(a.firstOrNull);
          return null;
        });
      case 'extend':
        return b((a, k) async {
          list.addAll(_iterate(a.firstOrNull, line));
          return null;
        });
      case 'insert':
        return b((a, k) async {
          var idx = _toNum(a[0]).toInt();
          if (idx < 0) idx += list.length;
          list.insert(idx.clamp(0, list.length), a[1]);
          return null;
        });
      case 'pop':
        return b((a, k) async {
          if (list.isEmpty) throw _ScriptThrow('IndexError', 'pop 空列表');
          var idx = a.isEmpty ? list.length - 1 : _toNum(a.first).toInt();
          if (idx < 0) idx += list.length;
          return list.removeAt(idx);
        });
      case 'remove':
        return b((a, k) async {
          final idx = list.indexWhere((e) => _looseEquals(e, a.firstOrNull));
          if (idx < 0) throw _ScriptThrow('ValueError', '元素不存在');
          list.removeAt(idx);
          return null;
        });
      case 'index':
        return b((a, k) async {
          final idx = list.indexWhere((e) => _looseEquals(e, a.firstOrNull));
          if (idx < 0) throw _ScriptThrow('ValueError', '元素不存在');
          return idx;
        });
      case 'count':
        return b(
          (a, k) async =>
              list.where((e) => _looseEquals(e, a.firstOrNull)).length,
        );
      case 'sort':
        return b((a, k) async {
          await _sortList(list, k['key'], _truthy(k['reverse']), line);
          return null;
        });
      case 'reverse':
        return b((a, k) async {
          final reversed = list.reversed.toList();
          list
            ..clear()
            ..addAll(reversed);
          return null;
        });
      case 'copy':
        return b((a, k) async => List.of(list));
      case 'clear':
        return b((a, k) async {
          list.clear();
          return null;
        });
      default:
        throw _unsupported('Py', '列表方法 .$name()', line);
    }
  }

  Future<void> _sortList(
    List<dynamic> list,
    Object? keyFn,
    bool reverse,
    int line,
  ) async {
    final decorated = <(Object?, Object?)>[];
    for (final item in list) {
      final key = keyFn == null
          ? item
          : await callValue(keyFn, [item], const {}, line);
      decorated.add((key, item));
    }
    decorated.sort((a, b) => _compareOrder(a.$1, b.$1));
    final sorted = decorated.map((e) => e.$2).toList();
    list
      ..clear()
      ..addAll(reverse ? sorted.reversed : sorted);
  }

  Object? _dictMethod(Map<dynamic, dynamic> dict, String name, int line) {
    _Builtin b(
      Future<Object?> Function(List<Object?>, Map<String, Object?>) fn,
    ) => _Builtin(name, fn);
    switch (name) {
      case 'get':
        return b(
          (a, k) async => dict.containsKey(a.firstOrNull)
              ? dict[a.firstOrNull]
              : (a.length > 1 ? a[1] : null),
        );
      case 'keys':
        return b((a, k) async => dict.keys.toList());
      case 'values':
        return b((a, k) async => dict.values.toList());
      case 'items':
        return b(
          (a, k) async => [
            for (final e in dict.entries) [e.key, e.value],
          ],
        );
      case 'update':
        return b((a, k) async {
          if (a.firstOrNull is Map) dict.addAll(a.first as Map);
          dict.addAll(k);
          return null;
        });
      case 'setdefault':
        return b(
          (a, k) async =>
              dict.putIfAbsent(a.firstOrNull, () => a.length > 1 ? a[1] : null),
        );
      case 'pop':
        return b((a, k) async {
          if (dict.containsKey(a.firstOrNull)) {
            return dict.remove(a.firstOrNull);
          }
          if (a.length > 1) return a[1];
          throw _ScriptThrow('KeyError', '键不存在');
        });
      case 'copy':
        return b((a, k) async => Map.of(dict));
      case 'clear':
        return b((a, k) async {
          dict.clear();
          return null;
        });
      default:
        throw _unsupported('Py', '字典方法 .$name()', line);
    }
  }

  Object? _setMethod(Set<dynamic> set, String name, int line) {
    _Builtin b(
      Future<Object?> Function(List<Object?>, Map<String, Object?>) fn,
    ) => _Builtin(name, fn);
    switch (name) {
      case 'add':
        return b((a, k) async {
          set.add(a.firstOrNull);
          return null;
        });
      case 'discard':
      case 'remove':
        return b((a, k) async {
          set.remove(a.firstOrNull);
          return null;
        });
      case 'union':
        return b(
          (a, k) async => set.union(_iterate(a.firstOrNull, line).toSet()),
        );
      case 'intersection':
        return b(
          (a, k) async =>
              set.intersection(_iterate(a.firstOrNull, line).toSet()),
        );
      default:
        throw _unsupported('Py', '集合方法 .$name()', line);
    }
  }

  // ---- re ----
  _PyRegex _compileRe(String pattern, int flags) {
    final groupNames = <String>[];
    var translated = pattern.replaceAllMapped(RegExp(r'\(\?P<(\w+)>'), (m) {
      groupNames.add(m.group(1)!);
      return '(?<${m.group(1)}>';
    });
    translated = translated.replaceAll(r'\Z', r'$');
    try {
      return _PyRegex(
        pattern,
        RegExp(
          translated,
          caseSensitive: flags & 2 == 0, // re.I = 2
          multiLine: flags & 8 != 0, // re.M = 8
          dotAll: flags & 16 != 0, // re.S = 16
        ),
        groupNames,
      );
    } on FormatException catch (e) {
      throw _ScriptThrow('error', '正则编译失败：${e.message}');
    }
  }

  Object? _reMethod(_PyRegex re, String name, int line) {
    _Builtin b(
      Future<Object?> Function(List<Object?>, Map<String, Object?>) fn,
    ) => _Builtin(name, fn);
    switch (name) {
      case 'findall':
        return b((a, k) async => _reFindall(re, _pyStr(a.firstOrNull)));
      case 'search':
        return b((a, k) async {
          final m = re.regex.firstMatch(_pyStr(a.firstOrNull));
          return m == null ? null : _PyMatch(m, re.groupNames);
        });
      case 'match':
        return b((a, k) async {
          final text = _pyStr(a.firstOrNull);
          final m = re.regex.matchAsPrefix(text);
          return m == null ? null : _PyMatch(m as RegExpMatch, re.groupNames);
        });
      case 'sub':
        return b((a, k) async => _reSub(re, a));
      case 'split':
        return b((a, k) async => _pyStr(a.firstOrNull).split(re.regex));
      case 'finditer':
        return b(
          (a, k) async => [
            for (final m in re.regex.allMatches(_pyStr(a.firstOrNull)))
              _PyMatch(m, re.groupNames),
          ],
        );
      default:
        throw _unsupported('Py', 're 方法 .$name()', line);
    }
  }

  List<Object?> _reFindall(_PyRegex re, String text) {
    final out = <Object?>[];
    for (final m in re.regex.allMatches(text)) {
      if (m.groupCount == 0) {
        out.add(m.group(0) ?? '');
      } else if (m.groupCount == 1) {
        out.add(m.group(1) ?? '');
      } else {
        out.add([for (var i = 1; i <= m.groupCount; i++) m.group(i) ?? '']);
      }
    }
    return out;
  }

  Future<Object?> _reSub(_PyRegex re, List<Object?> args) async {
    final repl = args.firstOrNull;
    final text = _pyStr(args.length > 1 ? args[1] : '');
    if (repl is String) {
      final dartRepl = repl
          .replaceAllMapped(RegExp(r'\\(\d+)'), (m) => '\$${m.group(1)}')
          .replaceAll(r'\g<0>', r'$0');
      return text.replaceAllMapped(re.regex, (m) {
        return dartRepl.replaceAllMapped(RegExp(r'\$(\d+)'), (g) {
          final idx = int.parse(g.group(1)!);
          return idx <= m.groupCount ? (m.group(idx) ?? '') : '';
        });
      });
    }
    // repl 是函数：逐个匹配调用
    final buf = StringBuffer();
    var last = 0;
    for (final m in re.regex.allMatches(text)) {
      buf.write(text.substring(last, m.start));
      final replaced = await callValue(
        repl,
        [_PyMatch(m, re.groupNames)],
        const {},
        0,
      );
      buf.write(_pyStr(replaced));
      last = m.end;
    }
    buf.write(text.substring(last));
    return buf.toString();
  }

  // ---- 内置与模块 ----
  void _installBuiltins() {
    if (globals.vars.containsKey('__builtins_installed')) return;
    globals.set('__builtins_installed', true);
    _Builtin b(String name, _BuiltinFn fn) => _Builtin(name, fn);
    final builtins = <String, Object?>{
      'len': b('len', (a, k) async {
        final v = a.firstOrNull;
        if (v is String) return v.length;
        if (v is List) return v.length;
        if (v is Map) return v.length;
        if (v is Set) return v.length;
        throw _ScriptThrow('TypeError', 'len() 不支持 ${v.runtimeType}');
      }),
      'str': b('str', (a, k) async => a.isEmpty ? '' : _pyStr(a.first)),
      'repr': b('repr', (a, k) async => _pyRepr(a.firstOrNull)),
      'int': b('int', (a, k) async {
        final v = a.firstOrNull;
        if (v is bool) return v ? 1 : 0;
        if (v is num) return v.toInt();
        final base = a.length > 1 ? _toNum(a[1]).toInt() : 10;
        final parsed = int.tryParse(_pyStr(v).trim(), radix: base);
        if (parsed == null) {
          throw _ScriptThrow('ValueError', 'int() 无法转换 ${_pyStr(v)}');
        }
        return parsed;
      }),
      'float': b('float', (a, k) async => _toNum(a.firstOrNull).toDouble()),
      'bool': b('bool', (a, k) async => _truthy(a.firstOrNull)),
      'list': b(
        'list',
        (a, k) async => a.isEmpty ? <Object?>[] : _iterate(a.first, 0),
      ),
      'tuple': b(
        'tuple',
        (a, k) async => a.isEmpty ? <Object?>[] : _iterate(a.first, 0),
      ),
      'set': b(
        'set',
        (a, k) async => a.isEmpty ? <Object?>{} : _iterate(a.first, 0).toSet(),
      ),
      'dict': b('dict', (a, k) async {
        final out = <Object?, Object?>{};
        if (a.firstOrNull is Map) out.addAll(a.first as Map);
        out.addAll(k);
        return out;
      }),
      'range': b('range', (a, k) async {
        final nums = [for (final e in a) _toNum(e).toInt()];
        final start = nums.length == 1 ? 0 : nums[0];
        final end = nums.length == 1 ? nums[0] : nums[1];
        final step = nums.length > 2 ? nums[2] : 1;
        if (step == 0) throw _ScriptThrow('ValueError', 'range 步长不能为 0');
        final out = <int>[];
        if (step > 0) {
          for (var i = start; i < end; i += step) {
            out.add(i);
          }
        } else {
          for (var i = start; i > end; i += step) {
            out.add(i);
          }
        }
        return out;
      }),
      'enumerate': b('enumerate', (a, k) async {
        final start = a.length > 1 ? _toNum(a[1]).toInt() : 0;
        final items = _iterate(a.firstOrNull, 0);
        return [
          for (var i = 0; i < items.length; i++) [start + i, items[i]],
        ];
      }),
      'zip': b('zip', (a, k) async {
        final lists = [for (final e in a) _iterate(e, 0)];
        if (lists.isEmpty) return <Object?>[];
        final length = lists.map((e) => e.length).reduce(math.min);
        return [
          for (var i = 0; i < length; i++) [for (final l in lists) l[i]],
        ];
      }),
      'sorted': b('sorted', (a, k) async {
        final list = List<dynamic>.of(_iterate(a.firstOrNull, 0));
        await _sortList(list, k['key'], _truthy(k['reverse']), 0);
        return list;
      }),
      'reversed': b(
        'reversed',
        (a, k) async => _iterate(a.firstOrNull, 0).reversed.toList(),
      ),
      'min': b('min', (a, k) async {
        final items = a.length == 1 ? _iterate(a.first, 0) : a;
        return items.reduce((x, y) => _compareOrder(x, y) <= 0 ? x : y);
      }),
      'max': b('max', (a, k) async {
        final items = a.length == 1 ? _iterate(a.first, 0) : a;
        return items.reduce((x, y) => _compareOrder(x, y) >= 0 ? x : y);
      }),
      'sum': b('sum', (a, k) async {
        num total = a.length > 1 ? _toNum(a[1]) : 0;
        for (final e in _iterate(a.firstOrNull, 0)) {
          total += _toNum(e);
        }
        return total;
      }),
      'abs': b('abs', (a, k) async => _toNum(a.firstOrNull).abs()),
      'round': b('round', (a, k) async {
        final digits = a.length > 1 ? _toNum(a[1]).toInt() : 0;
        final factor = math.pow(10, digits);
        return (_toNum(a.firstOrNull) * factor).round() / factor;
      }),
      'print': b('print', (a, k) async {
        logSink?.call(a.map(_pyStr).join(' '));
        return null;
      }),
      'isinstance': b('isinstance', (a, k) async {
        final v = a.firstOrNull;
        final types = a.length > 1 ? a[1] : null;
        bool check(Object? t) {
          if (t is _Builtin) {
            return switch (t.name) {
              'str' => v is String,
              'int' => v is int,
              'float' => v is double || v is int,
              'list' || 'tuple' => v is List,
              'dict' => v is Map,
              'set' => v is Set,
              'bool' => v is bool,
              _ => false,
            };
          }
          if (t is _PyClass) return v is _PyObject && v.cls == t;
          return false;
        }

        if (types is List) return types.any(check);
        return check(types);
      }),
      'type': b('type', (a, k) async => '${a.firstOrNull.runtimeType}'),
      'any': b('any', (a, k) async => _iterate(a.firstOrNull, 0).any(_truthy)),
      'all': b(
        'all',
        (a, k) async => _iterate(a.firstOrNull, 0).every(_truthy),
      ),
      'map': b('map', (a, k) async {
        final fn = a.firstOrNull;
        final items = _iterate(a.length > 1 ? a[1] : null, 0);
        return [
          for (final item in items) await callValue(fn, [item], const {}, 0),
        ];
      }),
      'filter': b('filter', (a, k) async {
        final fn = a.firstOrNull;
        final items = _iterate(a.length > 1 ? a[1] : null, 0);
        final out = <Object?>[];
        for (final item in items) {
          final keep = fn == null
              ? _truthy(item)
              : _truthy(await callValue(fn, [item], const {}, 0));
          if (keep) out.add(item);
        }
        return out;
      }),
      'open': b('open', (a, k) async {
        throw _unsupported('Py', '文件读写 open()', 0);
      }),
      'eval': b('eval', (a, k) async {
        throw _unsupported('Py', 'eval()', 0);
      }),
      'exec': b('exec', (a, k) async {
        throw _unsupported('Py', 'exec()', 0);
      }),
      'Exception': b(
        'Exception',
        (a, k) async => 'Exception: ${a.map(_pyStr).join(' ')}',
      ),
      'ValueError': b(
        'ValueError',
        (a, k) async => 'ValueError: ${a.map(_pyStr).join(' ')}',
      ),
      'KeyError': b(
        'KeyError',
        (a, k) async => 'KeyError: ${a.map(_pyStr).join(' ')}',
      ),
    };
    builtins.forEach(globals.set);
  }

  _Module _loadModule(String name) {
    _Builtin b(String n, _BuiltinFn fn) => _Builtin(n, fn);
    switch (name) {
      case 're':
        return _Module('re', {
          'I': 2,
          'IGNORECASE': 2,
          'M': 8,
          'MULTILINE': 8,
          'S': 16,
          'DOTALL': 16,
          'compile': b(
            'compile',
            (a, k) async => _compileRe(
              _pyStr(a.firstOrNull),
              a.length > 1 ? _toNum(a[1]).toInt() : 0,
            ),
          ),
          'findall': b('findall', (a, k) async {
            final re = _compileRe(
              _pyStr(a[0]),
              a.length > 2 ? _toNum(a[2]).toInt() : 0,
            );
            return _reFindall(re, _pyStr(a[1]));
          }),
          'search': b('search', (a, k) async {
            final re = _compileRe(
              _pyStr(a[0]),
              a.length > 2 ? _toNum(a[2]).toInt() : 0,
            );
            final m = re.regex.firstMatch(_pyStr(a[1]));
            return m == null ? null : _PyMatch(m, re.groupNames);
          }),
          'match': b('match', (a, k) async {
            final re = _compileRe(
              _pyStr(a[0]),
              a.length > 2 ? _toNum(a[2]).toInt() : 0,
            );
            final m = re.regex.matchAsPrefix(_pyStr(a[1]));
            return m == null ? null : _PyMatch(m as RegExpMatch, re.groupNames);
          }),
          'sub': b('sub', (a, k) async {
            final re = _compileRe(
              _pyStr(a[0]),
              a.length > 3 ? _toNum(a[3]).toInt() : 0,
            );
            return _reSub(re, [a[1], a[2]]);
          }),
          'split': b('split', (a, k) async {
            final re = _compileRe(_pyStr(a[0]), 0);
            return _pyStr(a[1]).split(re.regex);
          }),
          'escape': b(
            'escape',
            (a, k) async => RegExp.escape(_pyStr(a.firstOrNull)),
          ),
          'finditer': b('finditer', (a, k) async {
            final re = _compileRe(
              _pyStr(a[0]),
              a.length > 2 ? _toNum(a[2]).toInt() : 0,
            );
            return [
              for (final m in re.regex.allMatches(_pyStr(a[1])))
                _PyMatch(m, re.groupNames),
            ];
          }),
        });
      case 'json':
        return _Module('json', {
          'loads': b('loads', (a, k) async {
            try {
              return jsonDecode(_pyStr(a.firstOrNull));
            } on FormatException catch (e) {
              throw _ScriptThrow('JSONDecodeError', e.message);
            }
          }),
          'dumps': b(
            'dumps',
            (a, k) async => jsonEncode(_jsonSafe(a.firstOrNull)),
          ),
        });
      case 'requests':
        Future<Object?> doRequest(
          String method,
          List<Object?> a,
          Map<String, Object?> k,
        ) async {
          final url = _withParams(_pyStr(a.firstOrNull), k['params']);
          final headers = _headersFrom(k['headers']);
          final CodeHttpResponse resp;
          if (method == 'GET' || method == 'HEAD') {
            resp = await bridge.request(
              url: url,
              method: method,
              headers: headers,
            );
          } else {
            resp = await _bridgePost(url, k['data'], headers, k['json']);
          }
          return _PyResponse(resp);
        }

        return _Module('requests', {
          'get': b('get', (a, k) => doRequest('GET', a, k)),
          'post': b('post', (a, k) => doRequest('POST', a, k)),
          'head': b('head', (a, k) => doRequest('HEAD', a, k)),
          'request': b('request', (a, k) async {
            final method = _pyStr(a.firstOrNull).toUpperCase();
            return doRequest(method, a.sublist(1), k);
          }),
          'Session': b('Session', (a, k) async {
            throw _unsupported('Py', 'requests.Session', 0);
          }),
        });
      case 'base64':
        return _Module('base64', {
          'b64encode': b(
            'b64encode',
            (a, k) async => base64Encode(utf8.encode(_pyStr(a.firstOrNull))),
          ),
          'b64decode': b(
            'b64decode',
            (a, k) async => utf8.decode(
              base64Decode(_pyStr(a.firstOrNull)),
              allowMalformed: true,
            ),
          ),
        });
      case 'hashlib':
        return _Module('hashlib', {
          'md5': b('md5', (a, k) async {
            final text = a.isEmpty ? '' : _pyStr(a.first);
            return _Module('md5', {
              'hexdigest': b(
                'hexdigest',
                (aa, kk) async => md5Hex(utf8.encode(text)),
              ),
              'digest': b(
                'digest',
                (aa, kk) async => md5Hex(utf8.encode(text)),
              ),
            });
          }),
          'sha1': b('sha1', (a, k) async {
            throw _unsupported('Py', 'hashlib.sha1（子集只支持 md5）', 0);
          }),
          'sha256': b('sha256', (a, k) async {
            throw _unsupported('Py', 'hashlib.sha256（子集只支持 md5）', 0);
          }),
        });
      case 'urllib':
      case 'urllib.parse':
        final parseModule = _Module('urllib.parse', {
          'quote': b(
            'quote',
            (a, k) async => Uri.encodeComponent(_pyStr(a.firstOrNull)),
          ),
          'unquote': b(
            'unquote',
            (a, k) async => Uri.decodeComponent(_pyStr(a.firstOrNull)),
          ),
          'quote_plus': b(
            'quote_plus',
            (a, k) async => Uri.encodeQueryComponent(_pyStr(a.firstOrNull)),
          ),
          'unquote_plus': b(
            'unquote_plus',
            (a, k) async => Uri.decodeQueryComponent(_pyStr(a.firstOrNull)),
          ),
          'urljoin': b(
            'urljoin',
            (a, k) async =>
                Uri.parse(_pyStr(a[0])).resolve(_pyStr(a[1])).toString(),
          ),
          'urlencode': b('urlencode', (a, k) async {
            final data = a.firstOrNull;
            if (data is Map) {
              return data.entries
                  .map(
                    (e) =>
                        '${Uri.encodeQueryComponent('${e.key}')}=${Uri.encodeQueryComponent(_pyStr(e.value))}',
                  )
                  .join('&');
            }
            return '';
          }),
          'parse_qs': b('parse_qs', (a, k) async {
            final uri = Uri.parse('http://x/?${_pyStr(a.firstOrNull)}');
            return {
              for (final e in uri.queryParametersAll.entries) e.key: e.value,
            };
          }),
          'urlparse': b('urlparse', (a, k) async {
            final uri = Uri.parse(_pyStr(a.firstOrNull));
            return _Module('ParseResult', {
              'scheme': uri.scheme,
              'netloc': uri.host,
              'path': uri.path,
              'query': uri.query,
              'hostname': uri.host,
            });
          }),
        });
        if (name == 'urllib') {
          return _Module('urllib', {'parse': parseModule});
        }
        return parseModule;
      case 'time':
        return _Module('time', {
          'time': b(
            'time',
            (a, k) async => DateTime.now().millisecondsSinceEpoch / 1000,
          ),
          'sleep': b('sleep', (a, k) async => null),
          'strftime': b('strftime', (a, k) async {
            final now = DateTime.now();
            return _pyStr(a.firstOrNull)
                .replaceAll('%Y', '${now.year}')
                .replaceAll('%m', '${now.month}'.padLeft(2, '0'))
                .replaceAll('%d', '${now.day}'.padLeft(2, '0'))
                .replaceAll('%H', '${now.hour}'.padLeft(2, '0'))
                .replaceAll('%M', '${now.minute}'.padLeft(2, '0'))
                .replaceAll('%S', '${now.second}'.padLeft(2, '0'));
          }),
        });
      case 'random':
        final rng = math.Random();
        return _Module('random', {
          'randint': b('randint', (a, k) async {
            final lo = _toNum(a[0]).toInt();
            final hi = _toNum(a[1]).toInt();
            return lo + rng.nextInt(hi - lo + 1);
          }),
          'random': b('random', (a, k) async => rng.nextDouble()),
          'choice': b('choice', (a, k) async {
            final items = _iterate(a.firstOrNull, 0);
            return items[rng.nextInt(items.length)];
          }),
        });
      case 'math':
        return _Module('math', {
          'ceil': b('ceil', (a, k) async => _toNum(a.firstOrNull).ceil()),
          'floor': b('floor', (a, k) async => _toNum(a.firstOrNull).floor()),
          'sqrt': b('sqrt', (a, k) async => math.sqrt(_toNum(a.firstOrNull))),
          'pi': math.pi,
        });
      case 'sys':
        return _Module('sys', {
          'path': <Object?>[],
          'argv': <Object?>[],
          'version': '3.11 (subset)',
        });
      case 'base.spider':
      case 'base':
        final spiderClass = _PyClass('Spider', const {}, const {});
        return _Module(name, {'Spider': spiderClass});
      default:
        return _Module(name, const {}, unsupported: true);
    }
  }
}

/// Py 代码源引擎：Spider 类或模块级函数。
class PySourceEngine implements CodeSourceEngine {
  PySourceEngine({
    required this.sourceId,
    required this.displayName,
    required this.code,
    this.ext = '',
    CodeHttpBridge? httpBridge,
    this.logSink,
  }) : _bridge = httpBridge ?? CodeHttpBridge();

  @override
  final String sourceId;
  @override
  final String displayName;
  final String code;
  final String ext;
  final CodeHttpBridge _bridge;
  final void Function(String message)? logSink;

  _PyRuntime? _runtime;
  _PyObject? _spider;
  Future<void>? _starting;
  List<String> logs = [];

  @override
  String get subsetNote =>
      'Py 子集解释器：Spider 模板 + requests/re/json 等常用库；'
      'BeautifulSoup/lxml/async 不支持，命中明确报错。';

  Future<void> _ensureStarted() {
    return _starting ??= () async {
      final runtime = _PyRuntime(
        _bridge,
        logSink: (m) {
          logs.add(m);
          logSink?.call(m);
        },
      );
      _runtime = runtime;
      final List<_N> program;
      try {
        program = _PyParser(_pyLex(code)).parseProgram();
      } on CodeSourceException {
        rethrow;
      }
      try {
        await runtime.execProgram(program);
      } on _ScriptThrow catch (e) {
        throw CodeSourceException('Py 源加载失败：$e');
      }
      // 找 Spider 类（任意带 homeContent 的类优先，名为 Spider 次之）
      _PyClass? spiderClass;
      for (final value in runtime.globals.vars.values) {
        if (value is _PyClass && value.methods.containsKey('homeContent')) {
          spiderClass = value;
          if (value.name == 'Spider') break;
        }
      }
      if (spiderClass != null) {
        _spider = _PyObject(spiderClass);
        _spider!.fields['extend'] = ext;
        final init = spiderClass.methods['init'];
        if (init != null) {
          // 不能走 _callSpider：它会等正在执行的 _starting，死锁。
          await _callSpiderInternal('init', [ext]);
        }
      } else if (!runtime.globals.has('homeContent')) {
        throw const CodeSourceException(
          'Py 源没有定义 Spider 类（homeContent 等方法），也不是模块级函数模板',
        );
      }
    }();
  }

  Future<Object?> _callSpider(String method, List<Object?> args) async {
    await _ensureStarted();
    return _callSpiderInternal(method, args);
  }

  Future<Object?> _callSpiderInternal(String method, List<Object?> args) async {
    final runtime = _runtime!;
    try {
      final spider = _spider;
      if (spider != null) {
        final fn = spider.cls.methods[method];
        if (fn == null) {
          // 基类默认行为
          if (method == 'init' || method == 'destroy') return null;
          throw CodeSourceException('Py 源没有实现 $method 方法');
        }
        return await runtime.callValue(
          _BoundMethod(spider, fn),
          args,
          const {},
          0,
        );
      }
      final fn = runtime.globals.lookup(method);
      if (fn == null) {
        throw CodeSourceException('Py 源没有实现 $method 函数');
      }
      return await runtime.callValue(fn, args, const {}, 0);
    } on _ScriptThrow catch (e) {
      throw CodeSourceException('Py 源 $method 失败：$e');
    }
  }

  @override
  Future<CodeHome> home() async => normalizeHome(
    await _callSpider('homeContent', [false]),
    sourceId: sourceId,
  );

  @override
  Future<CodePage> category(String categoryId, {int page = 1}) async =>
      normalizePage(
        await _callSpider('categoryContent', [categoryId, '$page', false, {}]),
        sourceId: sourceId,
        page: page,
      );

  @override
  Future<CodePage> search(String keyword, {int page = 1}) async =>
      normalizePage(
        await _callSpider('searchContent', [keyword, false, '$page']),
        sourceId: sourceId,
        page: page,
      );

  @override
  Future<CodeDetail> detail(String vodId) async => normalizeDetail(
    await _callSpider('detailContent', [
      [vodId],
    ]),
    sourceId: sourceId,
    fallbackId: vodId,
  );

  @override
  Future<PlayRequest> play({
    required String flag,
    required String episodeUrl,
    required String title,
    required String episodeName,
    required String vodId,
    String poster = '',
  }) async {
    final raw = await _callSpider('playerContent', [flag, episodeUrl, []]);
    return normalizePlay(
      _runtime?._jsonSafe(raw) ?? raw,
      sourceId: sourceId,
      title: title,
      episodeName: episodeName,
      vodId: vodId,
      poster: poster,
      fallbackUrl: episodeUrl,
    );
  }

  @override
  Future<void> dispose() async {}
}

/// 仅做语法检查（导入时用）：解析通过返回 null，失败返回错误信息。
String? checkPySyntax(String code) {
  try {
    _PyParser(_pyLex(code)).parseProgram();
    return null;
  } on CodeSourceException catch (e) {
    return e.message;
  }
}

// ---------------- PHP 词法 ----------------

class _PhpTok {
  _PhpTok(this.kind, this.value, this.line);
  final String kind; // var/name/num/str/dstr/op/eof
  final Object? value;
  final int line;
  @override
  String toString() => '$kind($value)@$line';
}

List<_PhpTok> _phpLex(String src) {
  final toks = <_PhpTok>[];
  var i = 0;
  var line = 1;
  // 跳过 <?php 之前的内容（模板文件通常以它开头）
  final phpStart = src.indexOf('<?php');
  if (phpStart >= 0) {
    line += '\n'.allMatches(src.substring(0, phpStart)).length;
    i = phpStart + 5;
  }
  while (i < src.length) {
    final ch = src[i];
    if (ch == '\n') {
      line++;
      i++;
      continue;
    }
    if (ch == ' ' || ch == '\t' || ch == '\r') {
      i++;
      continue;
    }
    if (src.startsWith('?>', i)) break;
    if (src.startsWith('//', i) || ch == '#') {
      final nl = src.indexOf('\n', i);
      i = nl < 0 ? src.length : nl;
      continue;
    }
    if (src.startsWith('/*', i)) {
      final end = src.indexOf('*/', i + 2);
      final stop = end < 0 ? src.length : end + 2;
      line += '\n'.allMatches(src.substring(i, stop)).length;
      i = stop;
      continue;
    }
    if (src.startsWith('<<<', i)) {
      throw _unsupported('PHP', 'heredoc', line);
    }
    if (ch == r'$') {
      final m = RegExp(r'^\$([A-Za-z_][A-Za-z0-9_]*)')
          .firstMatch(src.substring(i));
      if (m == null) {
        throw CodeSourceException('PHP 语法错误：\$ 后缺少变量名（第 $line 行）');
      }
      toks.add(_PhpTok('var', m.group(1), line));
      i += m.end;
      continue;
    }
    if (ch == "'") {
      final buf = StringBuffer();
      i++;
      while (i < src.length && src[i] != "'") {
        if (src[i] == r'\' &&
            i + 1 < src.length &&
            (src[i + 1] == "'" || src[i + 1] == r'\')) {
          buf.write(src[i + 1]);
          i += 2;
        } else {
          if (src[i] == '\n') line++;
          buf.write(src[i]);
          i++;
        }
      }
      i++;
      toks.add(_PhpTok('str', buf.toString(), line));
      continue;
    }
    if (ch == '"') {
      final buf = StringBuffer();
      i++;
      while (i < src.length && src[i] != '"') {
        if (src[i] == r'\' && i + 1 < src.length) {
          final n = src[i + 1];
          buf.write(switch (n) {
            'n' => '\n',
            't' => '\t',
            'r' => '\r',
            r'$' => r'$',
            '"' => '"',
            r'\' => r'\',
            _ => '\\$n',
          });
          i += 2;
        } else {
          if (src[i] == '\n') line++;
          buf.write(src[i]);
          i++;
        }
      }
      i++;
      toks.add(_PhpTok('dstr', buf.toString(), line));
      continue;
    }
    if (RegExp(r'[0-9]').hasMatch(ch)) {
      final m = RegExp(r'^(0[xX][0-9a-fA-F]+|\d+(\.\d+)?([eE][+-]?\d+)?)')
          .firstMatch(src.substring(i))!;
      final raw = m.group(0)!;
      final value = raw.toLowerCase().startsWith('0x')
          ? int.parse(raw.substring(2), radix: 16)
          : (raw.contains('.') || raw.toLowerCase().contains('e')
                ? double.parse(raw)
                : int.parse(raw));
      toks.add(_PhpTok('num', value, line));
      i += m.end;
      continue;
    }
    if (RegExp(r'[A-Za-z_\u0080-\uFFFF]').hasMatch(ch)) {
      final m = RegExp(r'^[A-Za-z0-9_\u0080-\uFFFF]+')
          .firstMatch(src.substring(i))!;
      toks.add(_PhpTok('name', m.group(0), line));
      i += m.end;
      continue;
    }
    const ops = [
      '===',
      '!==',
      '==',
      '!=',
      '<>',
      '<=',
      '>=',
      '&&',
      '||',
      '=>',
      '->',
      '::',
      '??',
      '+=',
      '-=',
      '*=',
      '/=',
      '%=',
      '.=',
      '++',
      '--',
      '**',
    ];
    var matched = false;
    for (final op in ops) {
      if (src.startsWith(op, i)) {
        toks.add(_PhpTok('op', op, line));
        i += op.length;
        matched = true;
        break;
      }
    }
    if (matched) continue;
    if ('+-*/%.<>=!()[]{},;:?@&|^~'.contains(ch)) {
      toks.add(_PhpTok('op', ch, line));
      i++;
      continue;
    }
    throw CodeSourceException('PHP 语法错误：无法识别的字符 "$ch"（第 $line 行）');
  }
  toks.add(_PhpTok('eof', null, line));
  return toks;
}

// ---------------- PHP 语法 ----------------

class _PhpParser {
  _PhpParser(this.toks);
  final List<_PhpTok> toks;
  var pos = 0;

  _PhpTok get peek => toks[pos];
  _PhpTok next() => toks[pos++];
  bool get atEof => peek.kind == 'eof';
  bool isOp(String op) => peek.kind == 'op' && peek.value == op;
  bool isName(String n) =>
      peek.kind == 'name' && (peek.value as String).toLowerCase() == n;
  bool eatOp(String op) {
    if (isOp(op)) {
      pos++;
      return true;
    }
    return false;
  }

  bool eatName(String n) {
    if (isName(n)) {
      pos++;
      return true;
    }
    return false;
  }

  void expectOp(String op) {
    if (!eatOp(op)) {
      throw CodeSourceException(
        'PHP 语法错误：期望 "$op"，实际 "${peek.value}"（第 ${peek.line} 行）',
      );
    }
  }

  String expectName() {
    if (peek.kind != 'name') {
      throw CodeSourceException('PHP 语法错误：期望名称（第 ${peek.line} 行）');
    }
    return next().value as String;
  }

  List<_N> parseProgram() {
    final body = <_N>[];
    while (!atEof) {
      body.addAll(parseStatement());
    }
    return body;
  }

  List<_N> parseBlock() {
    if (eatOp('{')) {
      final body = <_N>[];
      while (!isOp('}') && !atEof) {
        body.addAll(parseStatement());
      }
      expectOp('}');
      return body;
    }
    return parseStatement();
  }

  List<_N> parseStatement() {
    final line = peek.line;
    if (eatOp(';')) return const [];
    if (isName('namespace') ||
        isName('use') ||
        isName('trait') ||
        isName('interface') ||
        isName('goto')) {
      throw _unsupported('PHP', peek.value as String, line);
    }
    if (eatName('echo')) {
      final exprs = [parseExpr()];
      while (eatOp(',')) {
        exprs.add(parseExpr());
      }
      expectOp(';');
      return [_N('echo', line, kids: exprs)];
    }
    if (eatName('return')) {
      if (eatOp(';')) return [_N('return', line)];
      final value = parseExpr();
      expectOp(';');
      return [
        _N('return', line, kids: [value]),
      ];
    }
    if (isName('if')) return [_parseIf()];
    if (isName('foreach')) return [_parseForeach()];
    if (isName('for')) return [_parseFor()];
    if (isName('while')) {
      next();
      expectOp('(');
      final cond = parseExpr();
      expectOp(')');
      return [
        _N(
          'while',
          line,
          kids: [
            cond,
            _N('block', line, kids: parseBlock()),
          ],
        ),
      ];
    }
    if (isName('do')) {
      next();
      final body = parseBlock();
      if (!eatName('while')) {
        throw CodeSourceException('PHP 语法错误：do 缺少 while（第 $line 行）');
      }
      expectOp('(');
      final cond = parseExpr();
      expectOp(')');
      expectOp(';');
      return [
        _N('block', line, kids: body),
        _N(
          'while',
          line,
          kids: [
            cond,
            _N('block', line, kids: body),
          ],
        ),
      ];
    }
    if (isName('function')) return [_parseFunction()];
    if (isName('class') || isName('abstract') || isName('final')) {
      return [_parseClass()];
    }
    if (isName('try')) return [_parseTry()];
    if (eatName('break')) {
      if (peek.kind == 'num') next();
      expectOp(';');
      return [_N('break', line)];
    }
    if (eatName('continue')) {
      if (peek.kind == 'num') next();
      expectOp(';');
      return [_N('continue', line)];
    }
    if (eatName('global')) {
      final names = <String>[];
      while (peek.kind == 'var') {
        names.add(next().value as String);
        if (!eatOp(',')) break;
      }
      expectOp(';');
      return [_N('global', line, extra: names)];
    }
    if (eatName('unset')) {
      expectOp('(');
      final targets = [parseExpr()];
      while (eatOp(',')) {
        targets.add(parseExpr());
      }
      expectOp(')');
      expectOp(';');
      return [_N('unset', line, kids: targets)];
    }
    if (isName('include') ||
        isName('include_once') ||
        isName('require') ||
        isName('require_once')) {
      next();
      final expr = parseExpr();
      expectOp(';');
      return [
        _N('include', line, kids: [expr]),
      ];
    }
    if (eatName('throw')) {
      final expr = parseExpr();
      expectOp(';');
      return [
        _N('throw', line, kids: [expr]),
      ];
    }
    if (eatName('switch')) {
      throw _unsupported('PHP', 'switch', line);
    }
    final expr = parseExpr();
    expectOp(';');
    return [
      _N('expr', line, kids: [expr]),
    ];
  }

  _N _parseIf() {
    final line = next().line;
    expectOp('(');
    final cond = parseExpr();
    expectOp(')');
    final branches = [
      _N(
        'branch',
        line,
        kids: [
          cond,
          _N('block', line, kids: parseBlock()),
        ],
      ),
    ];
    while (isName('elseif')) {
      final l = next().line;
      expectOp('(');
      final c = parseExpr();
      expectOp(')');
      branches.add(
        _N(
          'branch',
          l,
          kids: [
            c,
            _N('block', l, kids: parseBlock()),
          ],
        ),
      );
    }
    var elseBody = <_N>[];
    if (eatName('else')) {
      if (isName('if')) {
        elseBody = [_parseIf()];
      } else {
        elseBody = parseBlock();
      }
    }
    return _N(
      'if',
      line,
      kids: [
        ...branches,
        _N('block', line, kids: elseBody),
      ],
    );
  }

  _N _parseForeach() {
    final line = next().line;
    expectOp('(');
    final iterable = parseExpr();
    if (!eatName('as')) {
      throw CodeSourceException('PHP 语法错误：foreach 缺少 as（第 $line 行）');
    }
    if (isOp('&')) throw _unsupported('PHP', '引用 &', line);
    final first = parseExpr();
    _N? keyTarget;
    var valueTarget = first;
    if (eatOp('=>')) {
      keyTarget = first;
      if (isOp('&')) throw _unsupported('PHP', '引用 &', line);
      valueTarget = parseExpr();
    }
    expectOp(')');
    final body = parseBlock();
    return _N(
      'foreach',
      line,
      kids: [
        iterable,
        valueTarget,
        _N('block', line, kids: body),
      ],
      extra: keyTarget,
    );
  }

  _N _parseFor() {
    final line = next().line;
    expectOp('(');
    final init = <_N>[];
    if (!isOp(';')) {
      init.add(parseExpr());
      while (eatOp(',')) {
        init.add(parseExpr());
      }
    }
    expectOp(';');
    _N? cond;
    if (!isOp(';')) cond = parseExpr();
    expectOp(';');
    final step = <_N>[];
    if (!isOp(')')) {
      step.add(parseExpr());
      while (eatOp(',')) {
        step.add(parseExpr());
      }
    }
    expectOp(')');
    final body = parseBlock();
    return _N(
      'for',
      line,
      kids: [
        _N(
          'block',
          line,
          kids: [
            for (final e in init) _N('expr', line, kids: [e]),
          ],
        ),
        cond ?? _N('const', line, value: true),
        _N(
          'block',
          line,
          kids: [
            for (final e in step) _N('expr', line, kids: [e]),
          ],
        ),
        _N('block', line, kids: body),
      ],
    );
  }

  (List<String>, Map<String, _N>) _parseParams() {
    expectOp('(');
    final params = <String>[];
    final defaults = <String, _N>{};
    while (!isOp(')')) {
      // 类型声明跳过（string $x / ?array $x / array $x = []）
      while (peek.kind == 'name' || isOp('?')) {
        next();
      }
      if (isOp('&')) throw _unsupported('PHP', '引用参数 &', peek.line);
      if (eatOp('.')) {
        // 可变参数 ...$args（词法是三个点）
        eatOp('.');
        eatOp('.');
      }
      if (peek.kind != 'var') {
        throw CodeSourceException('PHP 语法错误：参数缺少变量（第 ${peek.line} 行）');
      }
      final name = next().value as String;
      params.add(name);
      if (eatOp('=')) defaults[name] = parseExpr();
      if (!eatOp(',')) break;
    }
    expectOp(')');
    return (params, defaults);
  }

  _N _parseFunction() {
    final line = next().line;
    if (isOp('&')) next();
    if (peek.kind != 'name') {
      throw _unsupported('PHP', '匿名函数/闭包', line);
    }
    final name = expectName();
    final (params, defaults) = _parseParams();
    // 返回类型 : type
    if (eatOp(':')) {
      while (peek.kind == 'name' || isOp('?')) {
        next();
      }
    }
    final body = parseBlock();
    return _N(
      'def',
      line,
      value: name,
      kids: body,
      extra: (params, defaults, <String>[], false),
    );
  }

  _N _parseClass() {
    final line = peek.line;
    eatName('abstract');
    eatName('final');
    if (!eatName('class')) {
      throw CodeSourceException('PHP 语法错误：期望 class（第 $line 行）');
    }
    final name = expectName();
    String? base;
    if (eatName('extends')) base = expectName();
    if (eatName('implements')) {
      expectName();
      while (eatOp(',')) {
        expectName();
      }
    }
    expectOp('{');
    final members = <_N>[];
    while (!isOp('}') && !atEof) {
      final memberLine = peek.line;
      final modifiers = <String>[];
      while (peek.kind == 'name' &&
          [
            'public',
            'private',
            'protected',
            'static',
            'abstract',
            'final',
            'var',
            'readonly',
          ].contains((peek.value as String).toLowerCase())) {
        modifiers.add((next().value as String).toLowerCase());
      }
      if (eatName('const')) {
        final constName = expectName();
        expectOp('=');
        final value = parseExpr();
        expectOp(';');
        members.add(
          _N('classConst', memberLine, value: constName, kids: [value]),
        );
        continue;
      }
      if (isName('function')) {
        next();
        if (isOp('&')) next();
        final methodName = expectName();
        final (params, defaults) = _parseParams();
        if (eatOp(':')) {
          while (peek.kind == 'name' || isOp('?')) {
            next();
          }
        }
        final body = isOp(';') ? (next(), <_N>[]).$2 : parseBlock();
        members.add(
          _N(
            'def',
            memberLine,
            value: methodName,
            kids: body,
            extra: (params, defaults, modifiers, false),
          ),
        );
        continue;
      }
      if (peek.kind == 'var') {
        final propName = next().value as String;
        _N? defaultValue;
        if (eatOp('=')) defaultValue = parseExpr();
        expectOp(';');
        members.add(
          _N(
            'classProp',
            memberLine,
            value: propName,
            kids: defaultValue == null ? const [] : [defaultValue],
            extra: modifiers,
          ),
        );
        continue;
      }
      throw CodeSourceException(
        'PHP 语法错误：类成员无法解析 "${peek.value}"（第 ${peek.line} 行）',
      );
    }
    expectOp('}');
    return _N('class', line, value: name, kids: members, extra: [?base]);
  }

  _N _parseTry() {
    final line = next().line;
    final body = parseBlock();
    final handlers = <_N>[];
    while (isName('catch')) {
      final l = next().line;
      expectOp('(');
      final typeName = expectName();
      while (eatOp('|')) {
        expectName();
      }
      String? alias;
      if (peek.kind == 'var') alias = next().value as String;
      expectOp(')');
      handlers.add(
        _N('except', l, value: (typeName, alias), kids: parseBlock()),
      );
    }
    var finallyBody = <_N>[];
    if (eatName('finally')) finallyBody = parseBlock();
    return _N(
      'try',
      line,
      kids: [
        _N('block', line, kids: body),
        ...handlers,
        _N('block', line, kids: finallyBody),
      ],
    );
  }

  // ---- 表达式 ----
  _N parseExpr() => _parseAssign();

  _N _parseAssign() {
    final left = _parseTernary();
    if (peek.kind == 'op' &&
        ['=', '+=', '-=', '*=', '/=', '%=', '.='].contains(peek.value)) {
      final op = next();
      final value = _parseAssign();
      return _N(
        op.value == '=' ? 'assignExpr' : 'augassignExpr',
        op.line,
        value: op.value,
        kids: [left, value],
      );
    }
    return left;
  }

  _N _parseTernary() {
    final cond = _parseCoalesce();
    if (eatOp('?')) {
      if (eatOp(':')) {
        final elseValue = _parseTernary();
        return _N('ternary', cond.line, kids: [cond, cond, elseValue]);
      }
      final thenValue = parseExpr();
      expectOp(':');
      final elseValue = _parseTernary();
      return _N('ternary', cond.line, kids: [cond, thenValue, elseValue]);
    }
    return cond;
  }

  _N _parseCoalesce() {
    final left = _parseOr();
    if (eatOp('??')) {
      return _N('coalesce', left.line, kids: [left, _parseCoalesce()]);
    }
    return left;
  }

  _N _parseOr() {
    var left = _parseAnd();
    while (eatOp('||') || isName('or')) {
      if (isName('or')) next();
      left = _N('or', left.line, kids: [left, _parseAnd()]);
    }
    return left;
  }

  _N _parseAnd() {
    var left = _parseEquality();
    while (eatOp('&&') || isName('and')) {
      if (isName('and')) next();
      left = _N('and', left.line, kids: [left, _parseEquality()]);
    }
    return left;
  }

  _N _parseEquality() {
    var left = _parseComparison();
    while (peek.kind == 'op' &&
        ['==', '!=', '<>', '===', '!=='].contains(peek.value)) {
      final op = next();
      left = _N(
        'compare',
        op.line,
        value: op.value,
        kids: [left, _parseComparison()],
      );
    }
    return left;
  }

  _N _parseComparison() {
    var left = _parseConcat();
    while (peek.kind == 'op' && ['<', '>', '<=', '>='].contains(peek.value)) {
      final op = next();
      left = _N(
        'compare',
        op.line,
        value: op.value,
        kids: [left, _parseConcat()],
      );
    }
    return left;
  }

  _N _parseConcat() {
    var left = _parseAdd();
    while (isOp('.')) {
      final line = next().line;
      left = _N('concat', line, kids: [left, _parseAdd()]);
    }
    return left;
  }

  _N _parseAdd() {
    var left = _parseMul();
    while (isOp('+') || isOp('-')) {
      final op = next();
      left = _N('binop', op.line, value: op.value, kids: [left, _parseMul()]);
    }
    return left;
  }

  _N _parseMul() {
    var left = _parseUnary();
    while (peek.kind == 'op' && ['*', '/', '%'].contains(peek.value)) {
      final op = next();
      left = _N('binop', op.line, value: op.value, kids: [left, _parseUnary()]);
    }
    return left;
  }

  _N _parseUnary() {
    if (isOp('!') || isOp('-') || isOp('+') || isOp('~') || isOp('@')) {
      final op = next();
      if (op.value == '@') return _parseUnary(); // 错误抑制符忽略
      return _N('unary', op.line, value: op.value, kids: [_parseUnary()]);
    }
    if (isOp('++') || isOp('--')) {
      final op = next();
      return _N('preInc', op.line, value: op.value, kids: [_parseUnary()]);
    }
    // 类型转换 (int)$x / (string)$x
    if (isOp('(') &&
        pos + 2 < toks.length &&
        toks[pos + 1].kind == 'name' &&
        [
          'int',
          'integer',
          'float',
          'double',
          'string',
          'bool',
          'boolean',
          'array',
        ].contains((toks[pos + 1].value as String).toLowerCase()) &&
        toks[pos + 2].kind == 'op' &&
        toks[pos + 2].value == ')') {
      final line = next().line;
      final type = (next().value as String).toLowerCase();
      next(); // )
      return _N('cast', line, value: type, kids: [_parseUnary()]);
    }
    return _parsePostfix();
  }

  _N _parsePostfix() {
    var expr = _parseAtom();
    while (true) {
      if (eatOp('[')) {
        final line = expr.line;
        if (eatOp(']')) {
          expr = _N('appendIndex', line, kids: [expr]);
        } else {
          final key = parseExpr();
          expectOp(']');
          expr = _N('index', line, kids: [expr, key]);
        }
      } else if (eatOp('->')) {
        final name = expectName();
        if (isOp('(')) {
          final args = _parseCallArgs();
          expr = _N(
            'methodCall',
            expr.line,
            value: name,
            kids: [expr, ...args],
          );
        } else {
          expr = _N('attr', expr.line, value: name, kids: [expr]);
        }
      } else if (eatOp('::')) {
        final name = peek.kind == 'var' ? next().value as String : expectName();
        if (isOp('(')) {
          final args = _parseCallArgs();
          expr = _N(
            'staticCall',
            expr.line,
            value: name,
            kids: [expr, ...args],
          );
        } else {
          expr = _N('classConstAccess', expr.line, value: name, kids: [expr]);
        }
      } else if (isOp('++') || isOp('--')) {
        final op = next();
        expr = _N('postInc', op.line, value: op.value, kids: [expr]);
      } else if (isOp('(') && expr.kind == 'var') {
        final args = _parseCallArgs();
        expr = _N('call', expr.line, kids: [expr, ...args]);
      } else {
        break;
      }
    }
    return expr;
  }

  List<_N> _parseCallArgs() {
    expectOp('(');
    final args = <_N>[];
    while (!isOp(')')) {
      args.add(parseExpr());
      if (!eatOp(',')) break;
    }
    expectOp(')');
    return args;
  }

  _N _parseAtom() {
    final tok = peek;
    if (tok.kind == 'num') {
      next();
      return _N('const', tok.line, value: tok.value);
    }
    if (tok.kind == 'str') {
      next();
      return _N('const', tok.line, value: tok.value);
    }
    if (tok.kind == 'dstr') {
      next();
      return _N('dstr', tok.line, value: tok.value);
    }
    if (tok.kind == 'var') {
      next();
      return _N('var', tok.line, value: tok.value);
    }
    if (eatOp('(')) {
      final expr = parseExpr();
      expectOp(')');
      return expr;
    }
    if (eatOp('[')) {
      return _parseArrayLiteral(tok.line, ']');
    }
    if (tok.kind == 'name') {
      final name = next().value as String;
      final lower = name.toLowerCase();
      switch (lower) {
        case 'true':
          return _N('const', tok.line, value: true);
        case 'false':
          return _N('const', tok.line, value: false);
        case 'null':
          return _N('const', tok.line);
        case 'array':
          expectOp('(');
          return _parseArrayLiteral(tok.line, ')');
        case 'isset':
          expectOp('(');
          final targets = [parseExpr()];
          while (eatOp(',')) {
            targets.add(parseExpr());
          }
          expectOp(')');
          return _N('isset', tok.line, kids: targets);
        case 'empty':
          expectOp('(');
          final target = parseExpr();
          expectOp(')');
          return _N('empty', tok.line, kids: [target]);
        case 'new':
          final className = expectName();
          final args = isOp('(') ? _parseCallArgs() : <_N>[];
          return _N('new', tok.line, value: className, kids: args);
        case 'function':
          throw _unsupported('PHP', '匿名函数/闭包', tok.line);
        case 'fn':
          throw _unsupported('PHP', '箭头函数 fn', tok.line);
        case 'eval':
          throw _unsupported('PHP', 'eval', tok.line);
        case 'list':
          throw _unsupported('PHP', 'list() 解构', tok.line);
        case 'die':
        case 'exit':
          _N? arg;
          if (eatOp('(')) {
            if (!isOp(')')) arg = parseExpr();
            expectOp(')');
          }
          return _N('die', tok.line, kids: arg == null ? const [] : [arg]);
        case 'print':
          return _N('printExpr', tok.line, kids: [_parseUnary()]);
        default:
          if (isOp('(')) {
            final args = _parseCallArgs();
            return _N('funcCall', tok.line, value: name, kids: args);
          }
          return _N('constName', tok.line, value: name);
      }
    }
    throw CodeSourceException('PHP 语法错误：无法解析 "${tok.value}"（第 ${tok.line} 行）');
  }

  _N _parseArrayLiteral(int line, String closer) {
    final pairs = <_N>[];
    while (!isOp(closer)) {
      final first = parseExpr();
      if (eatOp('=>')) {
        pairs.add(_N('pair', line, kids: [first, parseExpr()]));
      } else {
        pairs.add(_N('pair', line, kids: [_N('autoKey', line), first]));
      }
      if (!eatOp(',')) break;
    }
    expectOp(closer);
    return _N('phpArray', line, kids: pairs);
  }
}

// ---------------- PHP 求值 ----------------

class _PhpExit {
  _PhpExit(this.value);
  final Object? value;
}

class _PhpObject {
  _PhpObject(this.cls);
  final _PhpClass cls;
  final Map<String, Object?> fields = {};
}

class _PhpClass {
  _PhpClass(this.name, this.methods, this.props, this.consts);
  final String name;
  final Map<String, _Function> methods;
  final Map<String, Object?> props;
  final Map<String, Object?> consts;
}

class _CurlHandle {
  String url = '';
  String method = 'GET';
  Map<String, String> headers = {};
  String? body;
  bool returnTransfer = false;
  int statusCode = 0;
}

class _PhpRuntime {
  _PhpRuntime(this.bridge, {this.logSink});
  final CodeHttpBridge bridge;
  final void Function(String message)? logSink;
  final _Env globals = _Env();
  final Map<String, _Function> functions = {};
  final Map<String, _PhpClass> classes = {};
  final Map<String, Object?> constants = {};
  final StringBuffer output = StringBuffer();
  int _steps = 0;

  void _tick(int line) {
    if (++_steps > 2000000) {
      throw CodeSourceException('PHP 源执行步数超限（疑似死循环，第 $line 行附近）');
    }
  }

  void setSuperglobals(Map<String, String> get) {
    globals.set('_GET', Map<String, Object?>.of(get));
    globals.set('_POST', <String, Object?>{});
    globals.set('_REQUEST', Map<String, Object?>.of(get));
    globals.set('_COOKIE', <String, Object?>{});
    globals.set('_SERVER', <String, Object?>{
      'REQUEST_METHOD': 'GET',
      'HTTP_USER_AGENT': CodeHttpBridge.defaultUa,
    });
  }

  Future<void> execProgram(List<_N> body, _Env env) async {
    for (final stmt in body) {
      await _exec(stmt, env);
    }
  }

  Future<void> _execBlock(List<_N> body, _Env env) async {
    for (final stmt in body) {
      await _exec(stmt, env);
    }
  }

  Future<void> _exec(_N node, _Env env) async {
    _tick(node.line);
    switch (node.kind) {
      case 'echo':
        for (final kid in node.kids) {
          output.write(_phpStr(await _eval(kid, env)));
        }
        return;
      case 'expr':
        await _eval(node.kids.first, env);
        return;
      case 'return':
        throw _ReturnSignal(
          node.kids.isEmpty ? null : await _eval(node.kids.first, env),
        );
      case 'break':
        throw _BreakSignal();
      case 'continue':
        throw _ContinueSignal();
      case 'throw':
        throw _ScriptThrow(
          'Exception',
          _phpStr(await _eval(node.kids.first, env)),
        );
      case 'if':
        for (final branch in node.kids.sublist(0, node.kids.length - 1)) {
          if (_truthy(await _eval(branch.kids.first, env))) {
            await _execBlock(branch.kids[1].kids, env);
            return;
          }
        }
        await _execBlock(node.kids.last.kids, env);
        return;
      case 'foreach':
        final iterable = await _eval(node.kids.first, env);
        final entries = _phpEntries(iterable, node.line);
        final keyTarget = node.extra as _N?;
        for (final (key, value) in entries) {
          _tick(node.line);
          if (keyTarget != null) await _assign(keyTarget, key, env);
          await _assign(node.kids[1], value, env);
          try {
            await _execBlock(node.kids[2].kids, env);
          } on _ContinueSignal {
            continue;
          } on _BreakSignal {
            break;
          }
        }
        return;
      case 'for':
        await _execBlock(node.kids[0].kids, env);
        while (_truthy(await _eval(node.kids[1], env))) {
          _tick(node.line);
          try {
            await _execBlock(node.kids[3].kids, env);
          } on _ContinueSignal {
            // fallthrough to step
          } on _BreakSignal {
            break;
          }
          await _execBlock(node.kids[2].kids, env);
        }
        return;
      case 'while':
        while (_truthy(await _eval(node.kids.first, env))) {
          _tick(node.line);
          try {
            await _execBlock(node.kids[1].kids, env);
          } on _ContinueSignal {
            continue;
          } on _BreakSignal {
            break;
          }
        }
        return;
      case 'try':
        final handlers = node.kids.sublist(1, node.kids.length - 1);
        try {
          try {
            await _execBlock(node.kids.first.kids, env);
          } on _ScriptThrow catch (e) {
            await _handleExcept(handlers, e, env);
          } on CodeSourceException catch (e) {
            if (e.message.contains('子集不支持')) rethrow;
            await _handleExcept(
              handlers,
              _ScriptThrow('Exception', e.message),
              env,
            );
          }
        } finally {
          await _execBlock(node.kids.last.kids, env);
        }
        return;
      case 'def':
        final (params, defaults, modifiers, _) =
            node.extra as (List<String>, Map<String, _N>, List<String>, bool);
        functions[(node.value as String).toLowerCase()] = _Function(
          name: node.value as String,
          params: params,
          defaults: defaults,
          body: node.kids,
          env: globals,
          isStatic: modifiers.contains('static'),
        );
        return;
      case 'class':
        await _execClass(node, env);
        return;
      case 'global':
        for (final name in node.extra as List<String>) {
          env.set(name, globals.lookup(name));
          // 简化：global 变量读写不回写全局，模板里多为只读配置
        }
        return;
      case 'unset':
        for (final target in node.kids) {
          if (target.kind == 'var') env.vars.remove(target.value);
          if (target.kind == 'index') {
            final obj = await _eval(target.kids.first, env);
            final key = await _eval(target.kids[1], env);
            if (obj is Map) obj.remove(key);
          }
        }
        return;
      case 'include':
        final path = _phpStr(await _eval(node.kids.first, env));
        final lower = path.toLowerCase();
        if (lower.contains('spider') ||
            lower.contains('base') ||
            lower.endsWith('lib.php')) {
          return; // 基类 include 忽略，基类成员由运行时提供
        }
        throw _unsupported('PHP', 'include 外部文件 $path', node.line);
      default:
        throw _unsupported('PHP', '语句 ${node.kind}', node.line);
    }
  }

  Future<void> _handleExcept(
    List<_N> handlers,
    _ScriptThrow error,
    _Env env,
  ) async {
    for (final handler in handlers) {
      final (typeName, alias) = handler.value as (String?, String?);
      if (typeName == null ||
          typeName == 'Exception' ||
          typeName == 'Throwable' ||
          typeName == error.type) {
        if (alias != null) env.set(alias, error.message);
        await _execBlock(handler.kids, env);
        return;
      }
    }
    throw error;
  }

  Future<void> _execClass(_N node, _Env env) async {
    final methods = <String, _Function>{};
    final props = <String, Object?>{};
    final consts = <String, Object?>{};
    for (final member in node.kids) {
      switch (member.kind) {
        case 'def':
          final (params, defaults, modifiers, _) =
              member.extra
                  as (List<String>, Map<String, _N>, List<String>, bool);
          methods[(member.value as String).toLowerCase()] = _Function(
            name: member.value as String,
            params: params,
            defaults: defaults,
            body: member.kids,
            env: globals,
            isStatic: modifiers.contains('static'),
          );
        case 'classProp':
          props[member.value as String] = member.kids.isEmpty
              ? null
              : await _eval(member.kids.first, globals);
        case 'classConst':
          consts[member.value as String] = await _eval(
            member.kids.first,
            globals,
          );
      }
    }
    classes[(node.value as String).toLowerCase()] = _PhpClass(
      node.value as String,
      methods,
      props,
      consts,
    );
  }

  List<(Object?, Object?)> _phpEntries(Object? value, int line) {
    if (value is Map) {
      return [for (final e in value.entries) (e.key, e.value)];
    }
    if (value is List) {
      return [for (var i = 0; i < value.length; i++) (i, value[i])];
    }
    if (value == null) return const [];
    throw _ScriptThrow('TypeError', 'foreach 不可迭代（第 $line 行）');
  }

  Future<void> _assign(_N target, Object? value, _Env env) async {
    switch (target.kind) {
      case 'var':
        env.set(target.value as String, value);
        return;
      case 'index':
        final containerNode = target.kids.first;
        var container = await _evalSafe(containerNode, env);
        final key = await _eval(target.kids[1], env);
        if (container is! Map) {
          container = <Object?, Object?>{};
        }
        container[key] = value;
        await _assign(containerNode, container, env);
        return;
      case 'appendIndex':
        final containerNode = target.kids.first;
        var container = await _evalSafe(containerNode, env);
        if (container is! Map) container = <Object?, Object?>{};
        var maxKey = -1;
        for (final k in container.keys) {
          if (k is int && k > maxKey) maxKey = k;
        }
        container[maxKey + 1] = value;
        await _assign(containerNode, container, env);
        return;
      case 'attr':
        final obj = await _eval(target.kids.first, env);
        if (obj is _PhpObject) {
          obj.fields[target.value as String] = value;
          return;
        }
        throw _unsupported('PHP', '给 ${obj.runtimeType} 设置属性', target.line);
      default:
        throw _unsupported('PHP', '赋值目标 ${target.kind}', target.line);
    }
  }

  /// 求值但未定义变量/下标返回 null（PHP 宽松语义）。
  Future<Object?> _evalSafe(_N node, _Env env) async {
    try {
      return await _eval(node, env);
    } on _ScriptThrow {
      return null;
    }
  }

  Future<Object?> _eval(_N node, _Env env) async {
    _tick(node.line);
    switch (node.kind) {
      case 'const':
        return node.value;
      case 'dstr':
        return _evalDString(node.value as String, env);
      case 'var':
        final name = node.value as String;
        if (env.has(name)) return env.lookup(name);
        if (globals.has(name)) return globals.lookup(name);
        return null; // PHP 未定义变量为 null
      case 'constName':
        final name = node.value as String;
        if (constants.containsKey(name)) return constants[name];
        if (name.startsWith('CURLOPT_') || name.startsWith('CURLINFO_')) {
          return name;
        }
        return name; // 未定义常量按字符串处理（PHP 旧行为）
      case 'phpArray':
        final out = <Object?, Object?>{};
        var autoKey = 0;
        for (final pair in node.kids) {
          final value = await _eval(pair.kids[1], env);
          if (pair.kids.first.kind == 'autoKey') {
            out[autoKey++] = value;
          } else {
            final key = await _eval(pair.kids.first, env);
            out[key is num ? key.toInt() : key] = value;
            if (key is num && key.toInt() >= autoKey) {
              autoKey = key.toInt() + 1;
            }
          }
        }
        return out;
      case 'assignExpr':
        final value = await _eval(node.kids[1], env);
        await _assign(node.kids.first, value, env);
        return value;
      case 'augassignExpr':
        final current = await _evalSafe(node.kids.first, env);
        final rhs = await _eval(node.kids[1], env);
        final op = (node.value as String).replaceAll('=', '');
        final value = op == '.'
            ? _phpStr(current) + _phpStr(rhs)
            : _phpBinop(op, current, rhs, node.line);
        await _assign(node.kids.first, value, env);
        return value;
      case 'ternary':
        return _truthy(await _eval(node.kids.first, env))
            ? await _eval(node.kids[1], env)
            : await _eval(node.kids[2], env);
      case 'coalesce':
        final left = await _evalSafe(node.kids.first, env);
        return left ?? await _eval(node.kids[1], env);
      case 'or':
        final left = await _eval(node.kids.first, env);
        return _truthy(left) ? true : _truthy(await _eval(node.kids[1], env));
      case 'and':
        final left = await _eval(node.kids.first, env);
        return _truthy(left) ? _truthy(await _eval(node.kids[1], env)) : false;
      case 'unary':
        final v = await _eval(node.kids.first, env);
        return switch (node.value) {
          '!' => !_truthy(v),
          '-' => -_toNum(v, php: true),
          '+' => _toNum(v, php: true),
          '~' => ~_toNum(v, php: true).toInt(),
          _ => v,
        };
      case 'cast':
        final v = await _eval(node.kids.first, env);
        return switch (node.value) {
          'int' || 'integer' => _toNum(v, php: true).toInt(),
          'float' || 'double' => _toNum(v, php: true).toDouble(),
          'string' => _phpStr(v),
          'bool' || 'boolean' => _truthy(v),
          'array' => v is Map ? v : <Object?, Object?>{0: v},
          _ => v,
        };
      case 'concat':
        final left = await _eval(node.kids.first, env);
        final right = await _eval(node.kids[1], env);
        return _phpStr(left) + _phpStr(right);
      case 'binop':
        final left = await _eval(node.kids.first, env);
        final right = await _eval(node.kids[1], env);
        return _phpBinop(node.value as String, left, right, node.line);
      case 'compare':
        final left = await _eval(node.kids.first, env);
        final right = await _eval(node.kids[1], env);
        return _phpCompare(node.value as String, left, right);
      case 'index':
        final obj = await _eval(node.kids.first, env);
        final key = await _eval(node.kids[1], env);
        if (obj is Map) return obj[key] ?? obj[_phpStr(key)];
        if (obj is List) {
          final idx = _toNum(key, php: true).toInt();
          return idx >= 0 && idx < obj.length ? obj[idx] : null;
        }
        if (obj is String) {
          final idx = _toNum(key, php: true).toInt();
          return idx >= 0 && idx < obj.length ? obj[idx] : null;
        }
        return null;
      case 'appendIndex':
        return null;
      case 'attr':
        final obj = await _eval(node.kids.first, env);
        if (obj is _PhpObject) {
          final name = node.value as String;
          return obj.fields[name] ?? obj.cls.props[name];
        }
        return null;
      case 'isset':
        for (final target in node.kids) {
          if (await _evalSafe(target, env) == null) return false;
        }
        return true;
      case 'empty':
        return !_truthy(await _evalSafe(node.kids.first, env));
      case 'preInc':
      case 'postInc':
        final current = _toNum(
          await _evalSafe(node.kids.first, env),
          php: true,
        );
        final updated = node.value == '++' ? current + 1 : current - 1;
        await _assign(node.kids.first, updated, env);
        return node.kind == 'preInc' ? updated : current;
      case 'die':
        throw _PhpExit(
          node.kids.isEmpty ? null : await _eval(node.kids.first, env),
        );
      case 'printExpr':
        final value = await _eval(node.kids.first, env);
        output.write(_phpStr(value));
        return 1;
      case 'new':
        final className = (node.value as String).toLowerCase();
        final cls = classes[className];
        if (cls == null) {
          throw _unsupported('PHP', '类 ${node.value}', node.line);
        }
        final obj = _PhpObject(cls);
        obj.fields.addAll(cls.props);
        final construct = cls.methods['__construct'];
        if (construct != null) {
          final args = [for (final kid in node.kids) await _eval(kid, env)];
          await _callFunction(construct, args, env, thisObj: obj);
        }
        return obj;
      case 'funcCall':
        return _evalFuncCall(node, env);
      case 'methodCall':
        final obj = await _eval(node.kids.first, env);
        final args = [
          for (final kid in node.kids.sublist(1)) await _eval(kid, env),
        ];
        return _callMethod(obj, node.value as String, args, env, node.line);
      case 'staticCall':
        final classNode = node.kids.first;
        final className = classNode.kind == 'constName'
            ? (classNode.value as String).toLowerCase()
            : '';
        final args = [
          for (final kid in node.kids.sublist(1)) await _eval(kid, env),
        ];
        final cls = classes[className];
        final method = cls?.methods[(node.value as String).toLowerCase()];
        if (method == null) {
          throw _unsupported(
            'PHP',
            '静态调用 $className::${node.value}',
            node.line,
          );
        }
        final thisObj = env.lookup('this');
        return _callFunction(
          method,
          args,
          env,
          thisObj: thisObj is _PhpObject ? thisObj : null,
        );
      case 'classConstAccess':
        final classNode = node.kids.first;
        final className = classNode.kind == 'constName'
            ? (classNode.value as String).toLowerCase()
            : '';
        return classes[className]?.consts[node.value as String];
      case 'call':
        final callee = await _eval(node.kids.first, env);
        final args = [
          for (final kid in node.kids.sublist(1)) await _eval(kid, env),
        ];
        if (callee is String && functions.containsKey(callee.toLowerCase())) {
          return _callFunction(functions[callee.toLowerCase()]!, args, env);
        }
        throw _unsupported('PHP', '变量函数调用', node.line);
      default:
        throw _unsupported('PHP', '表达式 ${node.kind}', node.line);
    }
  }

  Future<String> _evalDString(String raw, _Env env) async {
    var result = raw;
    // {$var} / {$arr['k']} 简单插值
    result = await _replaceAsync(
      result,
      RegExp(r'\{\$(\w+)(\[([^\]]+)\])?\}'),
      (m) async {
        Object? value = env.lookup(m.group(1)!) ?? globals.lookup(m.group(1)!);
        final index = m.group(3);
        if (index != null && value is Map) {
          final key = index.replaceAll("'", '').replaceAll('"', '');
          value = value[key] ?? value[int.tryParse(key)];
        }
        return _phpStr(value);
      },
    );
    result = await _replaceAsync(result, RegExp(r'\$(\w+)(\[(\w+)\])?'), (
      m,
    ) async {
      Object? value = env.lookup(m.group(1)!) ?? globals.lookup(m.group(1)!);
      final index = m.group(3);
      if (index != null && value is Map) {
        value = value[index] ?? value[int.tryParse(index)];
      }
      return _phpStr(value);
    });
    return result;
  }

  Future<String> _replaceAsync(
    String input,
    RegExp pattern,
    Future<String> Function(RegExpMatch) replace,
  ) async {
    final buf = StringBuffer();
    var last = 0;
    for (final m in pattern.allMatches(input)) {
      buf.write(input.substring(last, m.start));
      buf.write(await replace(m));
      last = m.end;
    }
    buf.write(input.substring(last));
    return buf.toString();
  }

  Object? _phpBinop(String op, Object? a, Object? b, int line) {
    switch (op) {
      case '+':
        if (a is Map && b is Map) return {...b, ...a};
        return _toNum(a, php: true) + _toNum(b, php: true);
      case '-':
        return _toNum(a, php: true) - _toNum(b, php: true);
      case '*':
        return _toNum(a, php: true) * _toNum(b, php: true);
      case '/':
        final divisor = _toNum(b, php: true);
        if (divisor == 0) throw _ScriptThrow('DivisionByZeroError', '除以零');
        return _toNum(a, php: true) / divisor;
      case '%':
        final divisor = _toNum(b, php: true).toInt();
        if (divisor == 0) throw _ScriptThrow('DivisionByZeroError', '除以零');
        return _toNum(a, php: true).toInt() % divisor;
      default:
        throw _unsupported('PHP', '运算符 $op', line);
    }
  }

  bool _phpCompare(String op, Object? a, Object? b) {
    switch (op) {
      case '==':
        return _looseEquals(a, b) ||
            (_truthy(a) == _truthy(b) && (a == null || b == null));
      case '!=':
      case '<>':
        return !_phpCompare('==', a, b);
      case '===':
        return a == b && a.runtimeType == b.runtimeType ||
            (a is num && b is num && a == b && (a is int) == (b is int));
      case '!==':
        return !_phpCompare('===', a, b);
      case '<':
        return _phpOrder(a, b) < 0;
      case '>':
        return _phpOrder(a, b) > 0;
      case '<=':
        return _phpOrder(a, b) <= 0;
      case '>=':
        return _phpOrder(a, b) >= 0;
      default:
        return false;
    }
  }

  int _phpOrder(Object? a, Object? b) {
    if (a is num || b is num) {
      return _toNum(a, php: true).compareTo(_toNum(b, php: true));
    }
    return _phpStr(a).compareTo(_phpStr(b));
  }

  Future<Object?> _callFunction(
    _Function fn,
    List<Object?> args,
    _Env callerEnv, {
    _PhpObject? thisObj,
  }) async {
    final scope = _Env(globals);
    if (thisObj != null) scope.set('this', thisObj);
    for (var i = 0; i < fn.params.length; i++) {
      final param = fn.params[i];
      if (i < args.length) {
        scope.set(param, args[i]);
      } else if (fn.defaults.containsKey(param)) {
        scope.set(param, await _eval(fn.defaults[param]!, globals));
      } else {
        scope.set(param, null);
      }
    }
    try {
      await _execBlock(fn.body, scope);
    } on _ReturnSignal catch (r) {
      return r.value;
    }
    return null;
  }

  Future<Object?> _callMethod(
    Object? obj,
    String name,
    List<Object?> args,
    _Env env,
    int line,
  ) async {
    if (obj is _PhpObject) {
      final method = obj.cls.methods[name.toLowerCase()];
      if (method != null) {
        return _callFunction(method, args, env, thisObj: obj);
      }
      // Spider 基类常用方法
      switch (name.toLowerCase()) {
        case 'fetch':
          final url = _phpStr(args.firstOrNull);
          final resp = await bridge.request(url: url);
          return resp.body;
        case 'log':
          logSink?.call(args.map(_phpStr).join(' '));
          return null;
        case 'getproxyurl':
          return '';
        default:
          throw _unsupported('PHP', '方法 $name()', line);
      }
    }
    throw _unsupported('PHP', '在 ${obj.runtimeType} 上调用方法 $name()', line);
  }

  Future<Object?> _evalFuncCall(_N node, _Env env) async {
    final name = (node.value as String).toLowerCase();
    // 用户定义函数优先
    final userFn = functions[name];
    if (userFn != null) {
      final args = [for (final kid in node.kids) await _eval(kid, env)];
      final thisObj = env.lookup('this');
      return _callFunction(
        userFn,
        args,
        env,
        thisObj: thisObj is _PhpObject ? thisObj : null,
      );
    }
    // 引用参数的内置函数：preg_match($p,$s,$m) / parse_str / sort 等
    switch (name) {
      case 'preg_match':
      case 'preg_match_all':
        final pattern = _phpStr(await _eval(node.kids[0], env));
        final subject = _phpStr(await _eval(node.kids[1], env));
        final regex = _phpRegex(pattern, node.line);
        if (name == 'preg_match') {
          final m = regex.firstMatch(subject);
          if (node.kids.length > 2) {
            final matches = <Object?, Object?>{};
            if (m != null) {
              for (var i = 0; i <= m.groupCount; i++) {
                matches[i] = m.group(i) ?? '';
              }
            }
            await _assign(node.kids[2], matches, env);
          }
          return m == null ? 0 : 1;
        }
        final all = regex.allMatches(subject).toList();
        if (node.kids.length > 2) {
          final matches = <Object?, Object?>{};
          final groupCount = all.isEmpty ? 0 : all.first.groupCount;
          for (var g = 0; g <= groupCount; g++) {
            matches[g] = <Object?, Object?>{
              for (var i = 0; i < all.length; i++) i: all[i].group(g) ?? '',
            };
          }
          await _assign(node.kids[2], matches, env);
        }
        return all.length;
      case 'parse_str':
        final query = _phpStr(await _eval(node.kids[0], env));
        final parsed = Uri.parse('http://x/?$query').queryParameters;
        if (node.kids.length > 1) {
          await _assign(node.kids[1], Map<Object?, Object?>.of(parsed), env);
        }
        return null;
      case 'sort':
      case 'rsort':
      case 'asort':
      case 'arsort':
      case 'ksort':
      case 'krsort':
        final target = await _evalSafe(node.kids.first, env);
        if (target is Map) {
          final entries = target.entries.toList();
          final byKey = name.startsWith('k');
          final descending = name.contains('r');
          entries.sort((a, b) {
            final cmp = _phpOrder(
              byKey ? a.key : a.value,
              byKey ? b.key : b.value,
            );
            return descending ? -cmp : cmp;
          });
          final Map<Object?, Object?> sorted;
          if (name == 'sort' || name == 'rsort') {
            sorted = {
              for (var i = 0; i < entries.length; i++) i: entries[i].value,
            };
          } else {
            sorted = {for (final e in entries) e.key: e.value};
          }
          await _assign(node.kids.first, sorted, env);
        }
        return true;
    }

    final args = [for (final kid in node.kids) await _eval(kid, env)];
    Object? arg(int i) => i < args.length ? args[i] : null;
    switch (name) {
      case 'json_encode':
        return jsonEncode(_phpArrayToDart(arg(0)));
      case 'json_decode':
        final text = _phpStr(arg(0));
        try {
          final decoded = jsonDecode(text);
          return _dartToPhp(decoded);
        } on FormatException {
          return null;
        }
      case 'file_get_contents':
        final url = _phpStr(arg(0));
        if (url.startsWith('php://')) return '';
        if (!url.startsWith('http')) {
          throw _unsupported(
            'PHP',
            '读取本地文件 file_get_contents($url)',
            node.line,
          );
        }
        final resp = await bridge.request(url: url);
        return resp.statusCode >= 400 ? false : resp.body;
      case 'file_put_contents':
        throw _unsupported('PHP', '写文件 file_put_contents', node.line);
      case 'curl_init':
        final handle = _CurlHandle();
        if (arg(0) != null) handle.url = _phpStr(arg(0));
        return handle;
      case 'curl_setopt':
        final handle = arg(0);
        if (handle is _CurlHandle) {
          final option = _phpStr(arg(1));
          final value = arg(2);
          switch (option) {
            case 'CURLOPT_URL':
              handle.url = _phpStr(value);
            case 'CURLOPT_RETURNTRANSFER':
              handle.returnTransfer = _truthy(value);
            case 'CURLOPT_POST':
              if (_truthy(value)) handle.method = 'POST';
            case 'CURLOPT_POSTFIELDS':
              handle.method = 'POST';
              handle.body = value is Map
                  ? value.entries
                        .map(
                          (e) =>
                              '${Uri.encodeQueryComponent('${e.key}')}=${Uri.encodeQueryComponent(_phpStr(e.value))}',
                        )
                        .join('&')
                  : _phpStr(value);
              if (value is Map) {
                handle.headers['Content-Type'] =
                    'application/x-www-form-urlencoded';
              }
            case 'CURLOPT_HTTPHEADER':
              if (value is Map) {
                for (final header in value.values) {
                  final text = _phpStr(header);
                  final colon = text.indexOf(':');
                  if (colon > 0) {
                    handle.headers[text.substring(0, colon).trim()] = text
                        .substring(colon + 1)
                        .trim();
                  }
                }
              }
            case 'CURLOPT_USERAGENT':
              handle.headers['User-Agent'] = _phpStr(value);
            case 'CURLOPT_REFERER':
              handle.headers['Referer'] = _phpStr(value);
            case 'CURLOPT_COOKIE':
              handle.headers['Cookie'] = _phpStr(value);
            case 'CURLOPT_CUSTOMREQUEST':
              handle.method = _phpStr(value).toUpperCase();
            default:
              // 超时/SSL 等选项忽略（桥统一处理）
              break;
          }
        }
        return true;
      case 'curl_setopt_array':
        return true;
      case 'curl_exec':
        final handle = arg(0);
        if (handle is! _CurlHandle) return false;
        final resp = await bridge.request(
          url: handle.url,
          method: handle.method,
          headers: handle.headers,
          body: handle.body,
        );
        handle.statusCode = resp.statusCode;
        if (handle.returnTransfer) return resp.body;
        output.write(resp.body);
        return true;
      case 'curl_getinfo':
        final handle = arg(0);
        if (handle is _CurlHandle) {
          if (_phpStr(arg(1)) == 'CURLINFO_HTTP_CODE') {
            return handle.statusCode;
          }
          return <Object?, Object?>{
            'http_code': handle.statusCode,
            'url': handle.url,
          };
        }
        return null;
      case 'curl_close':
      case 'curl_error':
        return name == 'curl_error' ? '' : null;
      case 'preg_replace':
        final pattern = _phpStr(arg(0));
        final replacement = _phpStr(arg(1))
            .replaceAllMapped(RegExp(r'\$(\d+)'), (m) => '\$${m.group(1)}');
        final subject = _phpStr(arg(2));
        return subject.replaceAllMapped(_phpRegex(pattern, node.line), (m) {
          return replacement.replaceAllMapped(RegExp(r'\$(\d+)'), (g) {
            final idx = int.parse(g.group(1)!);
            return idx <= m.groupCount ? (m.group(idx) ?? '') : '';
          });
        });
      case 'preg_split':
        return _phpStr(arg(1))
            .split(_phpRegex(_phpStr(arg(0)), node.line))
            .asMap()
            .cast<Object?, Object?>();
      case 'str_replace':
        final search = arg(0);
        final replace = arg(1);
        var subject = _phpStr(arg(2));
        if (search is Map) {
          final replaces = replace is Map ? replace.values.toList() : const [];
          var i = 0;
          for (final s in search.values) {
            subject = subject.replaceAll(
              _phpStr(s),
              i < replaces.length ? _phpStr(replaces[i]) : '',
            );
            i++;
          }
          return subject;
        }
        return subject.replaceAll(_phpStr(search), _phpStr(replace));
      case 'str_ireplace':
        return _phpStr(arg(2)).replaceAll(
          RegExp(RegExp.escape(_phpStr(arg(0))), caseSensitive: false),
          _phpStr(arg(1)),
        );
      case 'strpos':
        final idx = _phpStr(arg(0)).indexOf(_phpStr(arg(1)));
        return idx < 0 ? false : idx;
      case 'stripos':
        final idx = _phpStr(arg(0))
            .toLowerCase()
            .indexOf(_phpStr(arg(1)).toLowerCase());
        return idx < 0 ? false : idx;
      case 'strrpos':
        final idx = _phpStr(arg(0)).lastIndexOf(_phpStr(arg(1)));
        return idx < 0 ? false : idx;
      case 'substr':
        final text = _phpStr(arg(0));
        var start = _toNum(arg(1), php: true).toInt();
        if (start < 0) start = math.max(0, text.length + start);
        if (start >= text.length) return '';
        if (arg(2) == null) return text.substring(start);
        final length = _toNum(arg(2), php: true).toInt();
        final end = length < 0
            ? text.length + length
            : math.min(text.length, start + length);
        return end <= start ? '' : text.substring(start, end);
      case 'strlen':
        return _phpStr(arg(0)).length;
      case 'mb_strlen':
        return _phpStr(arg(0)).length;
      case 'explode':
        final sep = _phpStr(arg(0));
        final text = _phpStr(arg(1));
        final parts = sep.isEmpty ? text.split('') : text.split(sep);
        return parts.asMap().cast<Object?, Object?>();
      case 'implode':
      case 'join':
        final glue = arg(1) == null ? '' : _phpStr(arg(0));
        final pieces = arg(1) ?? arg(0);
        if (pieces is Map) {
          return pieces.values.map(_phpStr).join(glue);
        }
        return '';
      case 'trim':
        return _phpStr(arg(0)).trim();
      case 'ltrim':
        return _phpStr(arg(0)).trimLeft();
      case 'rtrim':
        return _phpStr(arg(0)).trimRight();
      case 'strtolower':
        return _phpStr(arg(0)).toLowerCase();
      case 'strtoupper':
        return _phpStr(arg(0)).toUpperCase();
      case 'ucfirst':
        final text = _phpStr(arg(0));
        return text.isEmpty ? text : text[0].toUpperCase() + text.substring(1);
      case 'urlencode':
        return Uri.encodeQueryComponent(_phpStr(arg(0)));
      case 'urldecode':
        return Uri.decodeQueryComponent(_phpStr(arg(0)));
      case 'rawurlencode':
        return Uri.encodeComponent(_phpStr(arg(0)));
      case 'rawurldecode':
        return Uri.decodeComponent(_phpStr(arg(0)));
      case 'base64_encode':
        return base64Encode(utf8.encode(_phpStr(arg(0))));
      case 'base64_decode':
        try {
          return utf8.decode(
            base64Decode(_phpStr(arg(0))),
            allowMalformed: true,
          );
        } on FormatException {
          return false;
        }
      case 'md5':
        return md5Hex(utf8.encode(_phpStr(arg(0))));
      case 'sha1':
        throw _unsupported('PHP', 'sha1（子集只支持 md5）', node.line);
      case 'hash':
        if (_phpStr(arg(0)).toLowerCase() == 'md5') {
          return md5Hex(utf8.encode(_phpStr(arg(1))));
        }
        throw _unsupported('PHP', 'hash(${arg(0)})', node.line);
      case 'time':
        return DateTime.now().millisecondsSinceEpoch ~/ 1000;
      case 'date':
        final now = DateTime.now();
        return _phpStr(arg(0))
            .replaceAll('Y', '${now.year}')
            .replaceAll('m', '${now.month}'.padLeft(2, '0'))
            .replaceAll('d', '${now.day}'.padLeft(2, '0'))
            .replaceAll('H', '${now.hour}'.padLeft(2, '0'))
            .replaceAll('i', '${now.minute}'.padLeft(2, '0'))
            .replaceAll('s', '${now.second}'.padLeft(2, '0'));
      case 'count':
        final v = arg(0);
        if (v is Map) return v.length;
        if (v is List) return v.length;
        return v == null ? 0 : 1;
      case 'is_array':
        return arg(0) is Map;
      case 'is_string':
        return arg(0) is String;
      case 'is_numeric':
        return num.tryParse(_phpStr(arg(0)).trim()) != null;
      case 'is_int':
        return arg(0) is int;
      case 'intval':
        return _toNum(arg(0), php: true).toInt();
      case 'floatval':
      case 'doubleval':
        return _toNum(arg(0), php: true).toDouble();
      case 'strval':
        return _phpStr(arg(0));
      case 'array_merge':
        final out = <Object?, Object?>{};
        var autoKey = 0;
        for (final a in args) {
          if (a is Map) {
            for (final e in a.entries) {
              if (e.key is int) {
                out[autoKey++] = e.value;
              } else {
                out[e.key] = e.value;
              }
            }
          }
        }
        return out;
      case 'array_keys':
        final v = arg(0);
        return v is Map
            ? v.keys.toList().asMap().cast<Object?, Object?>()
            : <Object?, Object?>{};
      case 'array_values':
        final v = arg(0);
        return v is Map
            ? v.values.toList().asMap().cast<Object?, Object?>()
            : <Object?, Object?>{};
      case 'in_array':
        final v = arg(1);
        return v is Map && v.values.any((e) => _looseEquals(e, arg(0)));
      case 'array_key_exists':
      case 'key_exists':
        final v = arg(1);
        return v is Map &&
            (v.containsKey(arg(0)) || v.containsKey(_phpStr(arg(0))));
      case 'array_search':
        final v = arg(1);
        if (v is Map) {
          for (final e in v.entries) {
            if (_looseEquals(e.value, arg(0))) return e.key;
          }
        }
        return false;
      case 'array_push':
        // 无引用语义时无法回写，明确报错
        throw _unsupported('PHP', 'array_push（请用 \$arr[] = …）', node.line);
      case 'sprintf':
        return _phpSprintf(_phpStr(arg(0)), args.sublist(1));
      case 'printf':
        output.write(_phpSprintf(_phpStr(arg(0)), args.sublist(1)));
        return null;
      case 'header':
        return null; // 响应头在 App 内无意义，记录后忽略
      case 'define':
        constants[_phpStr(arg(0))] = arg(1);
        return true;
      case 'defined':
        return constants.containsKey(_phpStr(arg(0)));
      case 'htmlspecialchars':
        return _phpStr(arg(0))
            .replaceAll('&', '&amp;')
            .replaceAll('<', '&lt;')
            .replaceAll('>', '&gt;')
            .replaceAll('"', '&quot;');
      case 'htmlspecialchars_decode':
      case 'html_entity_decode':
        return _phpStr(arg(0))
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>')
            .replaceAll('&quot;', '"')
            .replaceAll('&#39;', "'")
            .replaceAll('&amp;', '&');
      case 'strip_tags':
        return _phpStr(arg(0)).replaceAll(RegExp(r'<[^>]*>'), '');
      case 'str_repeat':
        return _phpStr(arg(0)) *
            _toNum(arg(1), php: true).toInt().clamp(0, 10000);
      case 'number_format':
        return _toNum(arg(0), php: true).toStringAsFixed(
          arg(1) == null ? 0 : _toNum(arg(1), php: true).toInt(),
        );
      case 'rand':
      case 'mt_rand':
        final lo = arg(0) == null ? 0 : _toNum(arg(0), php: true).toInt();
        final hi = arg(1) == null
            ? 2147483647
            : _toNum(arg(1), php: true).toInt();
        return lo + math.Random().nextInt(math.max(1, hi - lo + 1));
      case 'sleep':
      case 'usleep':
        return null;
      case 'getenv':
        return false;
      case 'phpversion':
        return '8.0-subset';
      default:
        throw _unsupported('PHP', '函数 $name()', node.line);
    }
  }

  RegExp _phpRegex(String pattern, int line) {
    // /pattern/ims 形式
    final match = RegExp(
      r'^([/#~|])(.*)\1([a-z]*)$',
      dotAll: true,
    ).firstMatch(pattern);
    var body = pattern;
    var flags = '';
    if (match != null) {
      body = match.group(2)!;
      flags = match.group(3)!;
    }
    body = body.replaceAllMapped(
      RegExp(r'\(\?P<(\w+)>'),
      (m) => '(?<${m.group(1)}>',
    );
    try {
      return RegExp(
        body,
        caseSensitive: !flags.contains('i'),
        multiLine: flags.contains('m'),
        dotAll: flags.contains('s'),
      );
    } on FormatException catch (e) {
      throw _ScriptThrow('error', '正则编译失败（第 $line 行）：${e.message}');
    }
  }

  Object? _dartToPhp(Object? v) {
    if (v is Map) {
      return {for (final e in v.entries) '${e.key}': _dartToPhp(e.value)};
    }
    if (v is List) {
      return {for (var i = 0; i < v.length; i++) i: _dartToPhp(v[i])};
    }
    return v;
  }

  String _phpSprintf(String format, List<Object?> args) {
    var index = 0;
    return format.replaceAllMapped(
      RegExp(r'%(\d+\$)?[-+ 0#]*\d*(\.\d+)?[sdifx%]'),
      (m) {
        final spec = m.group(0)!;
        if (spec == '%%') return '%';
        final positional = m.group(1);
        final value = positional != null
            ? args[int.parse(positional.replaceAll(r'$', '')) - 1]
            : (index < args.length ? args[index++] : null);
        if (spec.endsWith('d') || spec.endsWith('i')) {
          return '${_toNum(value, php: true).toInt()}';
        }
        if (spec.endsWith('f')) {
          final precision =
              int.tryParse(
                RegExp(r'\.(\d+)f').firstMatch(spec)?.group(1) ?? '',
              ) ??
              6;
          return _toNum(value, php: true).toStringAsFixed(precision);
        }
        if (spec.endsWith('x')) {
          return _toNum(value, php: true).toInt().toRadixString(16);
        }
        return _phpStr(value);
      },
    );
  }
}

/// PHP 代码源引擎：Spider 类 / 模块函数 / 顶层 echo json 模板。
class PhpSourceEngine implements CodeSourceEngine {
  PhpSourceEngine({
    required this.sourceId,
    required this.displayName,
    required this.code,
    this.ext = '',
    CodeHttpBridge? httpBridge,
    this.logSink,
  }) : _bridge = httpBridge ?? CodeHttpBridge();

  @override
  final String sourceId;
  @override
  final String displayName;
  final String code;
  final String ext;
  final CodeHttpBridge _bridge;
  final void Function(String message)? logSink;

  List<_N>? _program;
  _PhpRuntime? _runtime;
  _PhpObject? _spider;
  bool _scriptMode = false;
  Future<void>? _starting;

  @override
  String get subsetNote =>
      'PHP 子集解释器：Spider 类与 \$api/echo json 模板；'
      'namespace/heredoc/include 外部文件不支持，命中明确报错。';

  Future<void> _ensureStarted() {
    return _starting ??= () async {
      final program = _PhpParser(_phpLex(code)).parseProgram();
      _program = program;
      final runtime = _PhpRuntime(_bridge, logSink: logSink);
      _runtime = runtime;
      runtime.setSuperglobals(const {});
      // 先执行一遍顶层：注册类/函数；若顶层直接 echo 出 JSON，
      // 说明是脚本模板，后续每次操作重跑顶层并注入 $_GET。
      try {
        await runtime.execProgram(program, runtime.globals);
      } on _PhpExit {
        // die 在注册阶段出现：按脚本模板处理
        _scriptMode = true;
      } on _ReturnSignal {
        // 顶层 return 忽略
      } on _ScriptThrow catch (e) {
        throw CodeSourceException('PHP 源加载失败：$e');
      }
      _PhpClass? spiderClass;
      for (final cls in runtime.classes.values) {
        if (cls.methods.containsKey('homecontent')) {
          spiderClass = cls;
          if (cls.name.toLowerCase() == 'spider') break;
        }
      }
      if (spiderClass != null) {
        _spider = _PhpObject(spiderClass);
        _spider!.fields.addAll(spiderClass.props);
        _scriptMode = false;
        if (spiderClass.methods.containsKey('init')) {
          await _callMethod('init', [ext]);
        }
      } else if (runtime.functions.containsKey('homecontent')) {
        _scriptMode = false;
      } else {
        _scriptMode = true;
      }
      runtime.output.clear();
    }();
  }

  Future<Object?> _callMethod(String method, List<Object?> args) async {
    await _ensureStarted();
    final runtime = _runtime!;
    try {
      final spider = _spider;
      if (spider != null) {
        final fn = spider.cls.methods[method.toLowerCase()];
        if (fn == null) {
          if (method == 'init') return null;
          throw CodeSourceException('PHP 源没有实现 $method 方法');
        }
        return await runtime._callFunction(
          fn,
          args,
          runtime.globals,
          thisObj: spider,
        );
      }
      final fn = runtime.functions[method.toLowerCase()];
      if (fn == null) {
        throw CodeSourceException('PHP 源没有实现 $method 函数');
      }
      return await runtime._callFunction(fn, args, runtime.globals);
    } on _ScriptThrow catch (e) {
      throw CodeSourceException('PHP 源 $method 失败：$e');
    }
  }

  /// 脚本模板：注入 $_GET 后重跑顶层，解析 echo 的 JSON。
  Future<Object?> _runScript(Map<String, String> get) async {
    await _ensureStarted();
    final runtime = _PhpRuntime(_bridge, logSink: logSink);
    _runtime = runtime;
    runtime.setSuperglobals(get);
    Object? exitValue;
    try {
      await runtime.execProgram(_program!, runtime.globals);
    } on _PhpExit catch (e) {
      exitValue = e.value;
    } on _ReturnSignal {
      // 顶层 return 结束
    } on _ScriptThrow catch (e) {
      throw CodeSourceException('PHP 源执行失败：$e');
    }
    final text = runtime.output.toString().trim();
    if (text.isNotEmpty) {
      try {
        return jsonDecode(text);
      } on FormatException {
        throw CodeSourceException(
          'PHP 源输出的不是 JSON：${text.length > 80 ? '${text.substring(0, 80)}…' : text}',
        );
      }
    }
    if (exitValue is String && exitValue.trim().isNotEmpty) {
      try {
        return jsonDecode(exitValue);
      } on FormatException {
        return exitValue;
      }
    }
    return const {};
  }

  Future<Object?> _dispatch(
    String method,
    List<Object?> args,
    Map<String, String> scriptGet,
  ) async {
    await _ensureStarted();
    if (_scriptMode) return _runScript(scriptGet);
    final raw = await _callMethod(method, args);
    return _phpArrayToDart(raw);
  }

  @override
  Future<CodeHome> home() async => normalizeHome(
    await _dispatch('homeContent', [false], const {}),
    sourceId: sourceId,
  );

  @override
  Future<CodePage> category(String categoryId, {int page = 1}) async =>
      normalizePage(
        await _dispatch(
          'categoryContent',
          [categoryId, '$page', false, <Object?, Object?>{}],
          {'ac': 'videolist', 't': categoryId, 'pg': '$page'},
        ),
        sourceId: sourceId,
        page: page,
      );

  @override
  Future<CodePage> search(String keyword, {int page = 1}) async =>
      normalizePage(
        await _dispatch(
          'searchContent',
          [keyword, false, '$page'],
          {'ac': 'videolist', 'wd': keyword, 'pg': '$page'},
        ),
        sourceId: sourceId,
        page: page,
      );

  @override
  Future<CodeDetail> detail(String vodId) async => normalizeDetail(
    await _dispatch(
      'detailContent',
      [
        <Object?, Object?>{0: vodId},
      ],
      {'ac': 'detail', 'ids': vodId},
    ),
    sourceId: sourceId,
    fallbackId: vodId,
  );

  @override
  Future<PlayRequest> play({
    required String flag,
    required String episodeUrl,
    required String title,
    required String episodeName,
    required String vodId,
    String poster = '',
  }) async {
    final raw = await _dispatch(
      'playerContent',
      [flag, episodeUrl, <Object?, Object?>{}],
      {'ac': 'play', 'flag': flag, 'id': episodeUrl},
    );
    return normalizePlay(
      raw,
      sourceId: sourceId,
      title: title,
      episodeName: episodeName,
      vodId: vodId,
      poster: poster,
      fallbackUrl: episodeUrl,
    );
  }

  @override
  Future<void> dispose() async {}
}

/// 仅做语法检查（导入时用）。
String? checkPhpSyntax(String code) {
  try {
    _PhpParser(_phpLex(code)).parseProgram();
    return null;
  } on CodeSourceException catch (e) {
    return e.message;
  }
}
