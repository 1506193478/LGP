/// JS 代码源引擎（B 组任务 1）。
///
/// iOS 原生 JavaScriptCore 沙盒（ios/Runner/JsSandbox.swift）执行 JS，
/// Dart 负责网络桥与存储桥：
/// - JS `request(url, options)` 同步返回正文（drpy 风格），
///   options: {method, headers, body/data, withHeaders}；
///   withHeaders=true 时返回 JSON 字符串 {body, headers, status}。
/// - JS `req(url, options)` 返回 Promise<{content, code, headers}>
///   （catvod/TVBox JS spider 风格）。
/// - JS `getStorage(key)/setStorage(key,value)/deleteStorage(key)`
///   同步存储桥，落盘到源 config，源更新不丢。
/// - `console.log/info/warn/error` 与 `log()` 收集回 Dart。
/// - 每次调用带超时；JS 异常被隔离成 [CodeSourceException]，
///   不会拖垮 App。注意：JavaScriptCore 没有公开的执行中断 API，
///   超时后 Dart 侧返回错误并废弃该会话，死循环的 JS 线程
///   无法被强制杀死（见 README 说明），重开该源会建新会话。
///
/// 支持的源形态：
/// 1. drpy 规则：`var rule = {title, host, url, searchUrl, headers,
///    class_name/class_url 或 class_parse, 一级, 二级, 搜索, 推荐, lazy}`。
///    一级/搜索为 `列表;标题;图片;描述;链接` 五段选择器，
///    二级为 {title,img,desc,content,tabs,lists,list_text,list_url}，
///    选择器子集见预置脚本注释；lazy 支持 `js:` 代码与函数。
///    不支持：filter 筛选、预处理/hostJs 动态 host、二级为 js: 字符串、
///    推荐为 js:、class_parse 的动态分类脚本 —— 命中时明确报错。
/// 2. TVBox JS spider：`__jsEvalReturn()` 返回
///    {init,home,homeVod,category,detail,play,search}（可 async），
///    或全局 homeContent/categoryContent/searchContent/detailContent/
///    playerContent 函数。返回 TVBox dict 或 JSON 字符串均可。
/// 3. ESM `import` 不支持（明确报错）；`export function __jsEvalReturn`
///    与 `export default` 会做简单转换后执行。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'code_source.dart';
import 'play_request.dart';

class JsEvalResult {
  const JsEvalResult({
    required this.ok,
    this.value,
    this.error,
    this.logs = const [],
    this.timedOut = false,
  });
  final bool ok;

  /// JS 返回值转成的字符串（对象会被 JSON.stringify）。
  final String? value;
  final String? error;
  final List<String> logs;
  final bool timedOut;
}

/// Swift -> Dart 桥调用：method 为 request/storageGet/storageSet/
/// storageDelete/tmdb，args 带 sessionId。
typedef JsBridgeHandler = Future<Object?> Function(
  String method,
  Map<String, dynamic> args,
);

/// JS 运行时抽象。真机走 MethodChannel + JavaScriptCore，
/// 单测注入 fake 实现验证 Dart 协议。
abstract class JsRuntime {
  Future<void> createSession(
    String sessionId, {
    required JsBridgeHandler handler,
  });
  Future<JsEvalResult> evaluate(
    String sessionId,
    String script, {
    Duration timeout = const Duration(seconds: 30),
  });
  Future<void> disposeSession(String sessionId);
}

class MethodChannelJsRuntime implements JsRuntime {
  MethodChannelJsRuntime([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel('lgp/js_sandbox') {
    _channel.setMethodCallHandler(_onBridgeCall);
  }

  final MethodChannel _channel;
  final Map<String, JsBridgeHandler> _handlers = {};

  Future<Object?> _onBridgeCall(MethodCall call) async {
    final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
    final handler = _handlers[args['sessionId']];
    if (handler == null) {
      throw PlatformException(code: 'no_session', message: 'JS 会话不存在');
    }
    try {
      return await handler(call.method, args);
    } on CodeSourceException catch (e) {
      throw PlatformException(code: 'bridge_error', message: e.message);
    }
  }

  @override
  Future<void> createSession(
    String sessionId, {
    required JsBridgeHandler handler,
  }) async {
    _handlers[sessionId] = handler;
    try {
      await _channel.invokeMethod('createSession', {'sessionId': sessionId});
    } on MissingPluginException {
      _handlers.remove(sessionId);
      throw const CodeSourceException(
        'JS 沙盒只在 iOS 真机可用（JavaScriptCore），当前环境没有原生实现',
      );
    }
  }

  @override
  Future<JsEvalResult> evaluate(
    String sessionId,
    String script, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    try {
      final raw = await _channel
          .invokeMethod('evaluate', {
            'sessionId': sessionId,
            'script': script,
            'timeoutMs': timeout.inMilliseconds,
          })
          .timeout(timeout + const Duration(seconds: 5));
      final map = (raw as Map?)?.cast<String, dynamic>() ?? const {};
      return JsEvalResult(
        ok: map['ok'] == true,
        value: map['value'] as String?,
        error: map['error'] as String?,
        logs: [for (final e in (map['logs'] as List? ?? const [])) '$e'],
        timedOut: map['timedOut'] == true,
      );
    } on TimeoutException {
      return const JsEvalResult(
        ok: false,
        error: 'JS 执行超时（会话已废弃，重开该源会新建会话）',
        timedOut: true,
      );
    } on MissingPluginException {
      throw const CodeSourceException(
        'JS 沙盒只在 iOS 真机可用（JavaScriptCore），当前环境没有原生实现',
      );
    }
  }

  @override
  Future<void> disposeSession(String sessionId) async {
    _handlers.remove(sessionId);
    try {
      await _channel.invokeMethod('disposeSession', {'sessionId': sessionId});
    } catch (_) {}
  }
}

/// 网络 + 存储桥的 Dart 实现，JS 源与组件共用。
class JsBridge {
  JsBridge({
    CodeHttpBridge? httpBridge,
    Map<String, String>? storage,
    this.onStorageChanged,
    this.extraHandler,
  }) : httpBridge = httpBridge ?? CodeHttpBridge(),
       storage = storage ?? {};

  final CodeHttpBridge httpBridge;
  final Map<String, String> storage;
  final void Function(Map<String, String> storage)? onStorageChanged;

  /// 额外桥方法（如组件的 tmdb），返回 null 表示未处理。
  final Future<Object?> Function(String method, Map<String, dynamic> args)?
  extraHandler;

  Future<Object?> handle(String method, Map<String, dynamic> args) async {
    switch (method) {
      case 'request':
        final headers = <String, String>{};
        final rawHeaders = args['headers'];
        if (rawHeaders is Map) {
          rawHeaders.forEach((k, v) => headers['$k'] = '$v');
        }
        Map<String, String>? formData;
        final rawForm = args['formData'];
        if (rawForm is Map) {
          formData = {
            for (final e in rawForm.entries) '${e.key}': '${e.value}',
          };
        }
        final resp = await httpBridge.request(
          url: '${args['url'] ?? ''}',
          method: '${args['method'] ?? 'GET'}',
          headers: headers,
          body: args['body'] as String?,
          formData: formData,
        );
        return resp.toJson();
      case 'storageGet':
        return storage['${args['key'] ?? ''}'] ?? '';
      case 'storageSet':
        storage['${args['key'] ?? ''}'] = '${args['value'] ?? ''}';
        onStorageChanged?.call(Map.of(storage));
        return true;
      case 'storageDelete':
        storage.remove('${args['key'] ?? ''}');
        onStorageChanged?.call(Map.of(storage));
        return true;
      default:
        final extra = extraHandler;
        if (extra != null) {
          final result = await extra(method, args);
          if (result != null) return result;
        }
        throw CodeSourceException('JS 请求了不支持的桥方法：$method');
    }
  }
}

enum JsSourceKind { drpy, spider, unknown }

JsSourceKind detectJsSourceKind(String code) {
  if (RegExp(r'\bvar\s+rule\s*=').hasMatch(code) ||
      RegExp(r'\brule\s*=\s*\{').hasMatch(code)) {
    return JsSourceKind.drpy;
  }
  if (code.contains('__jsEvalReturn') ||
      code.contains('homeContent') ||
      code.contains('categoryContent')) {
    return JsSourceKind.spider;
  }
  return JsSourceKind.unknown;
}

/// ESM 简单转换：export function/const/default 转普通声明；
/// import 语句无法在 JSC 沙盒执行，明确报错而不是假装。
String transformJsModule(String code) {
  if (RegExp(r'^\s*import\s+[\w{*]', multiLine: true).hasMatch(code)) {
    throw const CodeSourceException(
      '该 JS 源使用了 ESM import，沙盒不支持模块导入；请换单文件版（drpy rule 或 __jsEvalReturn）',
    );
  }
  return code
      .replaceAll(RegExp(r'\bexport\s+default\s+'), 'var __defaultExport = ')
      .replaceAllMapped(
        RegExp(r'\bexport\s+(function|const|let|var|class)\s+'),
        (m) => '${m.group(1)} ',
      )
      .replaceAll(RegExp(r'\bexport\s*\{[^}]*\};?'), '');
}

class JsSourceEngine implements CodeSourceEngine {
  JsSourceEngine({
    required this.sourceId,
    required this.displayName,
    required this.code,
    this.ext = '',
    JsRuntime? runtime,
    JsBridge? bridge,
  }) : _runtime = runtime ?? MethodChannelJsRuntime(),
       _bridge = bridge ?? JsBridge();

  @override
  final String sourceId;
  @override
  final String displayName;
  final String code;

  /// TVBox site ext，传给 spider init(ext)。
  final String ext;
  final JsRuntime _runtime;
  final JsBridge _bridge;
  String? _sessionId;
  Future<void>? _starting;
  List<String> lastLogs = const [];

  @override
  String get subsetNote =>
      'JS 沙盒（JavaScriptCore）：支持 drpy rule 与 TVBox JS spider；'
      'ESM import、drpy filter/预处理不支持，命中会明确报错。';

  Future<void> _ensureStarted() {
    return _starting ??= () async {
      final sessionId =
          'js_${sourceId}_${DateTime.now().microsecondsSinceEpoch}';
      _sessionId = sessionId;
      await _runtime.createSession(sessionId, handler: _bridge.handle);
      final script = '$jsPrelude\n${transformJsModule(code)}\n$jsDispatch';
      final result = await _runtime.evaluate(sessionId, script);
      lastLogs = result.logs;
      if (!result.ok) {
        await _runtime.disposeSession(sessionId);
        _sessionId = null;
        _starting = null;
        throw CodeSourceException(
          'JS 源加载失败：${result.error ?? '未知错误'}'
          '${result.logs.isEmpty ? '' : '\n${result.logs.last}'}',
        );
      }
    }();
  }

  Future<Object?> _call(String action, Map<String, dynamic> args) async {
    await _ensureStarted();
    final script =
        '__dispatch(${jsonEncode(action)}, ${jsonEncode({...args, 'ext': ext})})';
    final result = await _runtime.evaluate(_sessionId!, script);
    lastLogs = result.logs;
    if (!result.ok) {
      if (result.timedOut) {
        // 超时会话已废弃，下次调用重建。
        await dispose();
      }
      throw CodeSourceException('JS 源 $action 失败：${result.error ?? '未知错误'}');
    }
    final value = result.value ?? '';
    if (value.isEmpty) return const {};
    try {
      return jsonDecode(value);
    } on FormatException {
      return value;
    }
  }

  @override
  Future<CodeHome> home() async =>
      normalizeHome(await _call('home', {}), sourceId: sourceId);

  @override
  Future<CodePage> category(String categoryId, {int page = 1}) async =>
      normalizePage(
        await _call('category', {'tid': categoryId, 'page': page}),
        sourceId: sourceId,
        page: page,
      );

  @override
  Future<CodePage> search(String keyword, {int page = 1}) async =>
      normalizePage(
        await _call('search', {'keyword': keyword, 'page': page}),
        sourceId: sourceId,
        page: page,
      );

  @override
  Future<CodeDetail> detail(String vodId) async => normalizeDetail(
    await _call('detail', {'id': vodId}),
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
    final raw = await _call('play', {'flag': flag, 'id': episodeUrl});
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
  Future<void> dispose() async {
    final id = _sessionId;
    _sessionId = null;
    _starting = null;
    if (id != null) await _runtime.disposeSession(id);
  }
}

/// 组件（CapyPlayer/Forward）JS 执行器：复用同一沙盒与桥协议，
/// 额外注入 Widget.http / Widget.storage / Widget.tmdb 全局。
class JsComponentExecutor {
  JsComponentExecutor({
    required this.code,
    JsRuntime? runtime,
    JsBridge? bridge,
  }) : _runtime = runtime ?? MethodChannelJsRuntime(),
       _bridge = bridge ?? JsBridge();

  final String code;
  final JsRuntime _runtime;
  final JsBridge _bridge;
  String? _sessionId;
  Future<void>? _starting;
  List<String> lastLogs = const [];

  Future<void> _ensureStarted() {
    return _starting ??= () async {
      final sessionId = 'widget_${DateTime.now().microsecondsSinceEpoch}';
      _sessionId = sessionId;
      await _runtime.createSession(sessionId, handler: _bridge.handle);
      final script = '$jsPrelude\n$jsWidgetPrelude\n${transformJsModule(code)}';
      final result = await _runtime.evaluate(sessionId, script);
      lastLogs = result.logs;
      if (!result.ok) {
        await _runtime.disposeSession(sessionId);
        _sessionId = null;
        _starting = null;
        throw CodeSourceException('组件加载失败：${result.error ?? '未知错误'}');
      }
    }();
  }

  /// 调用组件数据源函数 functionName(params)，返回归一后的原始值。
  Future<Object?> callFunction(
    String functionName,
    Map<String, dynamic> params,
  ) async {
    await _ensureStarted();
    final script =
        '(async function(){ var fn = (typeof $functionName !== "undefined") '
        '? $functionName : null; '
        'if (typeof fn !== "function") throw new Error("组件没有导出函数 $functionName"); '
        'var r = await fn(${jsonEncode(params)}); '
        'return typeof r === "string" ? r : JSON.stringify(r == null ? [] : r); })()';
    final result = await _runtime.evaluate(_sessionId!, script);
    lastLogs = result.logs;
    if (!result.ok) {
      if (result.timedOut) await dispose();
      throw CodeSourceException(
        '组件函数 $functionName 失败：${result.error ?? '未知错误'}',
      );
    }
    final value = result.value ?? '';
    if (value.isEmpty) return const [];
    try {
      return jsonDecode(value);
    } on FormatException {
      return value;
    }
  }

  Future<void> dispose() async {
    final id = _sessionId;
    _sessionId = null;
    _starting = null;
    if (id != null) await _runtime.disposeSession(id);
  }
}

/// 注入 JS 沙盒的预置脚本：HTML 解析 + 选择器子集 + drpy 适配。
/// 选择器子集：tag / .class / #id / [attr] / [attr=v] / [attr*=v] /
/// 后代（空格或 &&）/ 子代 > / :eq(n) :lt(n) :gt(n) :first :last；
/// 提取：&&Text / &&Html / &&href / &&src / &&任意属性名。
const jsPrelude = r'''
var module = { exports: {} };
var exports = module.exports;
function __decodeEntities(s) {
  return String(s == null ? '' : s)
    .replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'")
    .replace(/&nbsp;/g, ' ')
    .replace(/&#(\d+);/g, function (m, n) { return String.fromCharCode(+n); });
}
var __voidTags = {img:1,br:1,hr:1,input:1,meta:1,link:1,source:1,area:1,base:1,col:1,embed:1,track:1,wbr:1};
function __parseHtml(html) {
  var root = {tag:'#root', attrs:{}, children:[], parent:null, text:''};
  var stack = [root];
  var re = /<!--[\s\S]*?-->|<![^>]*>|<\/?[a-zA-Z][^>]*>|[^<]+/g;
  var m;
  while ((m = re.exec(String(html || ''))) !== null) {
    var tok = m[0];
    var top = stack[stack.length - 1];
    if (tok.charAt(0) !== '<') {
      top.children.push({tag:'#text', attrs:{}, children:[], parent:top, text:__decodeEntities(tok)});
      continue;
    }
    if (tok.indexOf('<!--') === 0 || tok.indexOf('<!') === 0) continue;
    var close = /^<\/\s*([a-zA-Z][\w-]*)/.exec(tok);
    if (close) {
      var name = close[1].toLowerCase();
      for (var i = stack.length - 1; i > 0; i--) {
        if (stack[i].tag === name) { stack.length = i; break; }
      }
      continue;
    }
    var open = /^<\s*([a-zA-Z][\w-]*)([\s\S]*?)\/?>$/.exec(tok);
    if (!open) continue;
    var node = {tag: open[1].toLowerCase(), attrs:{}, children:[], parent:top, text:''};
    var attrRe = /([\w:-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'`=<>]+)))?/g;
    var am;
    while ((am = attrRe.exec(open[2])) !== null) {
      node.attrs[am[1].toLowerCase()] = __decodeEntities(am[2] != null ? am[2] : (am[3] != null ? am[3] : (am[4] != null ? am[4] : '')));
    }
    top.children.push(node);
    if (!__voidTags[node.tag] && !/\/>$/.test(tok)) stack.push(node);
  }
  return root;
}
function __textOf(node) {
  if (node.tag === '#text') return node.text;
  var out = '';
  for (var i = 0; i < node.children.length; i++) out += __textOf(node.children[i]);
  return out;
}
function __serialize(node) {
  if (node.tag === '#text') return node.text;
  if (node.tag === '#root') return node.children.map(__serialize).join('');
  var attrs = '';
  for (var k in node.attrs) attrs += ' ' + k + '="' + String(node.attrs[k]).replace(/"/g, '&quot;') + '"';
  if (__voidTags[node.tag]) return '<' + node.tag + attrs + '>';
  return '<' + node.tag + attrs + '>' + node.children.map(__serialize).join('') + '</' + node.tag + '>';
}
function __descendants(node, out) {
  for (var i = 0; i < node.children.length; i++) {
    var c = node.children[i];
    if (c.tag !== '#text') { out.push(c); __descendants(c, out); }
  }
  return out;
}
function __matchSimple(node, simple) {
  if (node.tag === '#text' || node.tag === '#root') return false;
  var rest = simple;
  var tagM = /^([a-zA-Z][\w-]*|\*)/.exec(rest);
  if (tagM) {
    if (tagM[1] !== '*' && node.tag !== tagM[1].toLowerCase()) return false;
    rest = rest.substring(tagM[0].length);
  }
  var partRe = /([.#])([\w-]+)|\[([\w:-]+)(?:([*^$]?=)"?([^"\]]*)"?)?\]|:([\w-]+)(?:\(([^)]*)\))?/g;
  var pm;
  while ((pm = partRe.exec(rest)) !== null) {
    if (pm[1] === '.') {
      var cls = ' ' + (node.attrs['class'] || '') + ' ';
      if (cls.indexOf(' ' + pm[2] + ' ') < 0) return false;
    } else if (pm[1] === '#') {
      if (node.attrs['id'] !== pm[2]) return false;
    } else if (pm[3]) {
      var v = node.attrs[pm[3].toLowerCase()];
      if (v == null) return false;
      if (pm[4] === '=' && v !== pm[5]) return false;
      if (pm[4] === '*=' && v.indexOf(pm[5]) < 0) return false;
      if (pm[4] === '^=' && v.indexOf(pm[5]) !== 0) return false;
      if (pm[4] === '$=' && v.substring(v.length - pm[5].length) !== pm[5]) return false;
    }
    // :eq/:lt/:gt/:first/:last 在 query 层处理，这里忽略
  }
  return true;
}
function __applyPseudo(nodes, simple) {
  var m = /:(eq|lt|gt)\((-?\d+)\)/.exec(simple);
  if (m) {
    var n = parseInt(m[2], 10);
    if (n < 0) n = nodes.length + n;
    if (m[1] === 'eq') return nodes[n] ? [nodes[n]] : [];
    if (m[1] === 'lt') return nodes.slice(0, n);
    return nodes.slice(n + 1);
  }
  if (/:first\b/.test(simple)) return nodes.slice(0, 1);
  if (/:last\b/.test(simple)) return nodes.slice(-1);
  return nodes;
}
function __queryAll(root, selector) {
  var tokens = [];
  var buf = '', depth = 0;
  var sel = String(selector || '').trim();
  for (var i = 0; i < sel.length; i++) {
    var ch = sel.charAt(i);
    if (ch === '[' || ch === '(') depth++;
    if (ch === ']' || ch === ')') depth--;
    if (depth === 0 && (ch === ' ' || ch === '\t' || ch === '>')) {
      if (buf) { tokens.push(buf); buf = ''; }
      if (ch === '>') tokens.push('>');
    } else buf += ch;
  }
  if (buf) tokens.push(buf);
  var current = [root];
  var childOnly = false;
  for (var t = 0; t < tokens.length; t++) {
    if (tokens[t] === '>') { childOnly = true; continue; }
    var next = [];
    for (var c = 0; c < current.length; c++) {
      var pool = childOnly
        ? current[c].children.filter(function (n) { return n.tag !== '#text'; })
        : __descendants(current[c], []);
      var matched = pool.filter(function (n) { return __matchSimple(n, tokens[t]); });
      next = next.concat(__applyPseudo(matched, tokens[t]));
    }
    current = next;
    childOnly = false;
  }
  return current;
}
var __knownTags = {a:1,img:1,li:1,ul:1,ol:1,div:1,span:1,p:1,h1:1,h2:1,h3:1,h4:1,table:1,tr:1,td:1,th:1,body:1,html:1,section:1,article:1,header:1,footer:1,nav:1,main:1,figure:1,figcaption:1,video:1,source:1,button:1,input:1,form:1,dl:1,dt:1,dd:1,em:1,strong:1,i:1,b:1};
function __splitRule(ruleText) {
  var parts = String(ruleText || '').split('&&').map(function (s) { return s.trim(); }).filter(function (s) { return s.length > 0; });
  if (parts.length === 0) return {selector:'', extract:'Text'};
  var last = parts[parts.length - 1];
  var isSelector = /[.#\[:>\s]/.test(last) || __knownTags[last.toLowerCase()] === 1;
  if (parts.length > 1 && !isSelector) {
    return {selector: parts.slice(0, -1).join(' '), extract: last};
  }
  if (parts.length === 1 && !isSelector && /^[A-Za-z][\w-]*$/.test(last) && last !== '*') {
    return {selector: '', extract: last};
  }
  return {selector: parts.join(' '), extract: 'Text'};
}
function __extract(node, extract) {
  if (!node) return '';
  var key = String(extract || 'Text');
  if (key === 'Text' || key === 'text') return __textOf(node).replace(/\s+/g, ' ').trim();
  if (key === 'Html' || key === 'html') return node.children.map(__serialize).join('');
  var v = node.attrs[key.toLowerCase()];
  if (v == null && key === 'src') v = node.attrs['data-src'] || node.attrs['data-original'] || node.attrs['data-lazy-src'];
  if (v == null && key === 'href') v = node.attrs['data-href'] || node.attrs['data-url'];
  return v == null ? '' : String(v).trim();
}
function pdfh(html, ruleText) {
  var r = __splitRule(ruleText);
  var root = __parseHtml(html);
  if (!r.selector) {
    var first = __descendants(root, [])[0] || root;
    return __extract(first, r.extract);
  }
  var nodes = __queryAll(root, r.selector);
  return nodes.length ? __extract(nodes[0], r.extract) : '';
}
function pdfa(html, ruleText) {
  var r = __splitRule(ruleText);
  var root = __parseHtml(html);
  var nodes = r.selector ? __queryAll(root, r.selector) : [root];
  return nodes.map(__serialize);
}
function __joinUrl(base, url) {
  url = String(url || '').trim();
  if (!url) return '';
  if (/^https?:\/\//i.test(url)) return url;
  if (url.indexOf('//') === 0) return 'https:' + url;
  base = String(base || '');
  var m = /^(https?:\/\/[^\/]+)(\/[^?#]*)?/.exec(base);
  if (!m) return url;
  if (url.charAt(0) === '/') return m[1] + url;
  var dir = (m[2] || '/').replace(/[^\/]*$/, '');
  return m[1] + dir + url;
}
function pd(html, ruleText, baseUrl) {
  return __joinUrl(baseUrl || '', pdfh(html, ruleText));
}
function __trim(s) { return String(s == null ? '' : s).trim(); }
''';

/// drpy / spider 分发脚本（在源代码之后执行）。
const jsDispatch = r'''
function __isDrpy() {
  return typeof rule !== 'undefined' && rule && typeof rule === 'object' &&
    (rule.host || rule['一级'] || rule.url || rule.searchUrl);
}
function __drpyHost() { return String(rule.host || '').replace(/\/$/, ''); }
function __drpyHeaders() {
  var h = {};
  if (rule.headers) for (var k in rule.headers) h[k] = rule.headers[k];
  return h;
}
function __drpyFetch(url) {
  return request(url, {headers: __drpyHeaders()});
}
function __drpyParseList(html, spec, baseUrl) {
  if (!spec) return [];
  if (typeof spec !== 'string') throw new Error('drpy 一级/搜索不是字符串选择器，当前子集不支持');
  if (spec.indexOf('js:') === 0) throw new Error('drpy 一级/搜索为 js: 代码，当前子集不支持');
  var parts = spec.split(';');
  var listSel = __trim(parts[0]);
  var nodes = listSel && listSel !== '*' ? pdfa(html, listSel) : [html];
  var out = [];
  for (var i = 0; i < nodes.length; i++) {
    var nodeHtml = nodes[i];
    var item = {
      vod_name: parts[1] ? pdfh(nodeHtml, parts[1]) : '',
      vod_pic: parts[2] ? pd(nodeHtml, parts[2], baseUrl) : '',
      vod_remarks: parts[3] ? pdfh(nodeHtml, parts[3]) : '',
      vod_id: parts[4] ? pd(nodeHtml, parts[4], baseUrl) : ''
    };
    if (item.vod_name || item.vod_id) out.push(item);
  }
  return out;
}
function __drpyHome() {
  var classes = [];
  var host = __drpyHost();
  var homeHtml = null;
  if (rule.class_name && rule.class_url) {
    var names = String(rule.class_name).split('&');
    var urls = String(rule.class_url).split('&');
    for (var i = 0; i < names.length; i++) {
      classes.push({type_id: __trim(urls[i] || names[i]), type_name: __trim(names[i])});
    }
  } else if (rule.class_parse) {
    homeHtml = __drpyFetch(host + (rule.homeUrl || '/'));
    var spec = String(rule.class_parse).split(';');
    var nodes = pdfa(homeHtml, spec[0]);
    for (var j = 0; j < nodes.length; j++) {
      var name = spec[1] ? pdfh(nodes[j], spec[1]) : '';
      var href = spec[2] ? pd(nodes[j], spec[2], host) : '';
      var id = href;
      if (spec[3]) {
        var mm = new RegExp(spec[3]).exec(href);
        if (mm && mm[1]) id = mm[1];
      }
      if (name) classes.push({type_id: id, type_name: name});
    }
  }
  var items = [];
  var recommend = rule['推荐'];
  if (recommend === '*') {
    if (homeHtml == null) homeHtml = __drpyFetch(host + (rule.homeUrl || '/'));
    items = __drpyParseList(homeHtml, rule['一级'], host);
  } else if (typeof recommend === 'string' && recommend) {
    if (recommend.indexOf('js:') === 0) throw new Error('drpy 推荐为 js: 代码，当前子集不支持');
    if (homeHtml == null) homeHtml = __drpyFetch(host + (rule.homeUrl || '/'));
    items = __drpyParseList(homeHtml, recommend, host);
  } else if (rule['一级']) {
    if (homeHtml == null) homeHtml = __drpyFetch(host + (rule.homeUrl || '/'));
    items = __drpyParseList(homeHtml, rule['一级'], host);
  }
  return {class: classes, list: items};
}
function __drpyCategory(tid, pg) {
  if (!rule.url) throw new Error('drpy rule 没有 url 分类模板');
  var url = String(rule.url)
    .replace(/fyclass/g, tid)
    .replace(/fypage/g, String(pg))
    .replace(/fyfilter/g, '');
  url = __joinUrl(__drpyHost() + '/', url);
  var html = __drpyFetch(url);
  var items = __drpyParseList(html, rule['一级'], url);
  return {list: items, page: pg, pagecount: items.length ? pg + 1 : pg, total: items.length};
}
function __drpySearch(wd, pg) {
  if (rule.searchable === 0 || rule.searchable === false) {
    throw new Error('该 drpy 源声明不可搜索（searchable=0）');
  }
  if (!rule.searchUrl) throw new Error('drpy rule 没有 searchUrl');
  var url = String(rule.searchUrl)
    .replace(/\*\*/g, encodeURIComponent(wd))
    .replace(/fypage/g, String(pg));
  if (url.indexOf('js:') === 0) throw new Error('drpy searchUrl 为 js: 代码，当前子集不支持');
  url = __joinUrl(__drpyHost() + '/', url);
  var html = __drpyFetch(url);
  var spec = rule['搜索'] || '*';
  if (spec === '*') spec = rule['一级'];
  else if (String(spec).indexOf('*;') === 0) {
    var first = String(rule['一级'] || '').split(';')[0];
    spec = first + String(spec).substring(1);
  }
  var items = __drpyParseList(html, spec, url);
  return {list: items, page: pg, pagecount: items.length ? pg + 1 : pg, total: items.length};
}
function __drpyDetail(id) {
  var host = __drpyHost();
  var url = /^https?:\/\//i.test(id) ? id : __joinUrl(host + '/', id);
  if (rule.detailUrl && !/^https?:\/\//i.test(id)) {
    url = __joinUrl(host + '/', String(rule.detailUrl).replace(/fyid/g, id));
  }
  var second = rule['二级'];
  if (!second) {
    return {list: [{vod_id: id, vod_name: '', vod_play_from: rule.title || '默认线路',
      vod_play_url: '正片$' + url}]};
  }
  if (typeof second !== 'object') {
    throw new Error('drpy 二级不是对象（js: 字符串/函数），当前子集不支持');
  }
  var html = __drpyFetch(url);
  var titleParts = String(second.title || '').split(';');
  var name = titleParts[0] ? pdfh(html, titleParts[0]) : '';
  var typeName = titleParts[1] ? pdfh(html, titleParts[1]) : '';
  var pic = second.img ? pd(html, second.img, url) : '';
  var content = '';
  if (second.content) content = pdfh(html, second.content);
  else if (second.desc) {
    var descParts = String(second.desc).split(';');
    var texts = [];
    for (var d = 0; d < descParts.length; d++) {
      var t = pdfh(html, descParts[d]);
      if (t) texts.push(t);
    }
    content = texts.join('\n');
  }
  var yearM = /(19|20)\d{2}/.exec(content);
  var tabNames = [];
  if (second.tabs) {
    var tabNodes = pdfa(html, second.tabs);
    for (var i = 0; i < tabNodes.length; i++) {
      var tabText = pdfh(tabNodes[i], 'Text') || ('线路' + (i + 1));
      tabNames.push(tabText);
    }
  }
  if (tabNames.length === 0) tabNames = [rule.title || '默认线路'];
  var lines = [];
  for (var t2 = 0; t2 < tabNames.length; t2++) {
    var listSel = String(second.lists || '').replace(/#id/g, String(t2));
    var epNodes = listSel ? pdfa(html, listSel) : [];
    var eps = [];
    for (var e = 0; e < epNodes.length; e++) {
      var epName = second.list_text ? pdfh(epNodes[e], second.list_text) : ('第' + (e + 1) + '集');
      var epUrl = second.list_url ? pd(epNodes[e], second.list_url, url) : '';
      if (epUrl) eps.push((epName || ('第' + (e + 1) + '集')) + '$' + epUrl);
    }
    if (eps.length) lines.push({name: tabNames[t2], eps: eps});
  }
  if (lines.length === 0) lines = [{name: tabNames[0], eps: ['正片$' + url]}];
  return {list: [{
    vod_id: id,
    vod_name: name,
    vod_pic: pic,
    type_name: typeName,
    vod_year: yearM ? yearM[0] : '',
    vod_content: content,
    vod_play_from: lines.map(function (l) { return l.name; }).join('$$$'),
    vod_play_url: lines.map(function (l) { return l.eps.join('#'); }).join('$$$')
  }]};
}
function __drpyPlay(flag, id) {
  var lazy = rule.lazy;
  if (typeof lazy === 'function') {
    var r = lazy(flag, id);
    return typeof r === 'string' ? {parse: 0, url: r} : r;
  }
  if (typeof lazy === 'string' && lazy.indexOf('js:') === 0) {
    var input = id;
    var MY_URL = id;
    eval(lazy.substring(3));
    if (typeof input === 'string') return {parse: 0, url: input};
    return input;
  }
  if (rule.parse_url) return {parse: 1, url: String(rule.parse_url) + id};
  return {parse: rule.play_parse ? 1 : 0, url: id, header: __drpyHeaders()};
}
var __spiderCache = null;
function __getSpider() {
  if (__spiderCache) return __spiderCache;
  if (typeof __jsEvalReturn === 'function') __spiderCache = __jsEvalReturn();
  else if (typeof __defaultExport !== 'undefined' && __defaultExport) __spiderCache = __defaultExport;
  else if (module.exports && (module.exports.home || module.exports.__jsEvalReturn)) {
    __spiderCache = module.exports.__jsEvalReturn ? module.exports.__jsEvalReturn() : module.exports;
  } else if (typeof homeContent === 'function') {
    __spiderCache = {
      init: typeof init === 'function' ? init : null,
      home: function (f) { return homeContent(f); },
      category: function (t, p, f, e) { return categoryContent(t, p, f, e); },
      search: function (k, q, p) { return searchContent(k, q, p); },
      detail: function (ids) { return detailContent(ids); },
      play: function (flag, id, flags) { return playerContent(flag, id, flags); }
    };
  }
  return __spiderCache;
}
async function __dispatch(action, args) {
  args = args || {};
  var result;
  if (__isDrpy()) {
    if (rule['预处理'] || rule.hostJs) {
      throw new Error('该 drpy 源用了预处理/hostJs 动态逻辑，当前子集不支持');
    }
    if (action === 'home') result = __drpyHome();
    else if (action === 'category') result = __drpyCategory(args.tid, args.page || 1);
    else if (action === 'search') result = __drpySearch(args.keyword, args.page || 1);
    else if (action === 'detail') result = __drpyDetail(args.id);
    else if (action === 'play') result = __drpyPlay(args.flag, args.id);
    else throw new Error('未知动作 ' + action);
    return JSON.stringify(result || {});
  }
  var sp = __getSpider();
  if (!sp) throw new Error('JS 源没有定义 drpy rule，也没有导出 spider（__jsEvalReturn/homeContent）');
  if (!sp.__inited) {
    if (sp.init) await sp.init(args.ext || '');
    sp.__inited = true;
  }
  if (action === 'home') {
    result = await sp.home(false);
    if (sp.homeVod) {
      var vod = await sp.homeVod();
      var homeObj = typeof result === 'string' ? JSON.parse(result || '{}') : (result || {});
      var vodObj = typeof vod === 'string' ? JSON.parse(vod || '{}') : (vod || {});
      if (vodObj.list && !homeObj.list) homeObj.list = vodObj.list;
      result = homeObj;
    }
  } else if (action === 'category') {
    result = await sp.category(args.tid, String(args.page || 1), false, {});
  } else if (action === 'search') {
    result = await sp.search(args.keyword, false, String(args.page || 1));
  } else if (action === 'detail') {
    result = await sp.detail([args.id]);
  } else if (action === 'play') {
    result = await sp.play(args.flag, args.id, []);
  } else throw new Error('未知动作 ' + action);
  return typeof result === 'string' ? result : JSON.stringify(result || {});
}
''';

/// Forward/CapyPlayer 组件全局：Widget.http / storage / tmdb。
const jsWidgetPrelude = r'''
function __widgetParseData(content) {
  try { return JSON.parse(content); } catch (e) { return content; }
}
var Widget = {
  http: {
    get: function (url, options) {
      options = options || {};
      var full = url;
      if (options.params) {
        var qs = [];
        for (var k in options.params) qs.push(encodeURIComponent(k) + '=' + encodeURIComponent(options.params[k]));
        if (qs.length) full += (url.indexOf('?') >= 0 ? '&' : '?') + qs.join('&');
      }
      return req(full, {headers: options.headers || {}}).then(function (r) {
        return {data: __widgetParseData(r.content), headers: r.headers, statusCode: r.code};
      });
    },
    post: function (url, body, options) {
      options = options || {};
      var headers = options.headers || {};
      var payload = typeof body === 'string' ? body : JSON.stringify(body || {});
      if (!headers['Content-Type'] && !headers['content-type']) headers['Content-Type'] = 'application/json';
      return req(url, {method: 'POST', headers: headers, body: payload}).then(function (r) {
        return {data: __widgetParseData(r.content), headers: r.headers, statusCode: r.code};
      });
    }
  },
  storage: {
    get: function (key) { var v = getStorage(key); return v ? __widgetParseData(v) : null; },
    set: function (key, value) { setStorage(key, typeof value === 'string' ? value : JSON.stringify(value)); }
  },
  tmdb: {
    get: function (path, params) {
      return __bridgeCall('tmdb', {path: path, params: params || {}});
    }
  }
};
''';
