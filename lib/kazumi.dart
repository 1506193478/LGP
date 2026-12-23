/// Kazumi 规则引擎：规则仓库 index.json / 单条规则导入、XPath 与
/// 正则/JSONPath 提取、搜索 → 详情选集 → 播放地址提取。
///
/// 规则字段按 Kazumi 常见格式兼容解析：name / version / baseURL /
/// searchURL（@keyword 占位）/ searchList / searchName / searchResult /
/// chapterRoads / chapterResult / userAgent / referer / muliSources /
/// useWebview。选择器以 XPath 为主（xpath_selector_html_parser）；
/// 以美元符开头按 JSONPath 子集处理（API 型规则）；其余按正则处理
/// （取第一个捕获组）。播放页从 HTML 里提取 m3u8/mp4 等直链
/// （含 iframe 跟随一层）；提取不到明确报错，不假装能播。
/// 需要 WebView 嗅探的规则（useWebview 且页面无直链）本批说明原因。
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import 'models.dart';
import 'play_request.dart';
import 'store.dart';

class KazumiRule {
  const KazumiRule({
    required this.name,
    this.version = '',
    this.baseUrl = '',
    this.searchUrl = '',
    this.searchList = '',
    this.searchName = '',
    this.searchResult = '',
    this.chapterRoads = '',
    this.chapterResult = '',
    this.userAgent = '',
    this.referer = '',
    this.multiSources = true,
    this.useWebview = false,
    this.raw = const {},
  });

  final String name;
  final String version;
  final String baseUrl;

  /// 搜索地址模板，@keyword（或 {keyword}）为关键词占位。
  final String searchUrl;
  final String searchList;
  final String searchName;
  final String searchResult;
  final String chapterRoads;
  final String chapterResult;
  final String userAgent;
  final String referer;
  final bool multiSources;
  final bool useWebview;

  /// 原始 JSON（未知字段原样保留，更新/导出不丢）。
  final Map<String, dynamic> raw;

  bool get isUsable =>
      name.isNotEmpty && searchUrl.isNotEmpty && searchList.isNotEmpty;

  Map<String, dynamic> toJson() => {
    ...raw,
    'name': name,
    if (version.isNotEmpty) 'version': version,
    'baseURL': baseUrl,
    'searchURL': searchUrl,
    'searchList': searchList,
    'searchName': searchName,
    'searchResult': searchResult,
    'chapterRoads': chapterRoads,
    'chapterResult': chapterResult,
    if (userAgent.isNotEmpty) 'userAgent': userAgent,
    if (referer.isNotEmpty) 'referer': referer,
    'muliSources': multiSources,
    'useWebview': useWebview,
  };

  factory KazumiRule.fromJson(Map<String, dynamic> j) {
    String s(List<String> keys) {
      for (final k in keys) {
        final v = '${j[k] ?? ''}'.trim();
        if (v.isNotEmpty && v != 'null') return v;
      }
      return '';
    }

    bool b(List<String> keys, bool fallback) {
      for (final k in keys) {
        final v = j[k];
        if (v is bool) return v;
        if (v is num) return v != 0;
        if (v is String && v.isNotEmpty) return v == 'true' || v == '1';
      }
      return fallback;
    }

    return KazumiRule(
      name: s(['name', 'title']),
      version: s(['version']),
      baseUrl: s(['baseURL', 'baseUrl', 'base_url']),
      searchUrl: s(['searchURL', 'searchUrl', 'search_url']),
      searchList: s(['searchList', 'search_list']),
      searchName: s(['searchName', 'search_name']),
      searchResult: s(['searchResult', 'search_result']),
      chapterRoads: s(['chapterRoads', 'chapter_roads']),
      chapterResult: s(['chapterResult', 'chapter_result']),
      userAgent: s(['userAgent', 'user_agent', 'ua']),
      referer: s(['referer', 'referrer']),
      multiSources: b(['muliSources', 'multiSources'], true),
      useWebview: b(['useWebview', 'use_webview'], false),
      raw: j,
    );
  }
}

/// 已导入的一条规则：规则本体 + 启停 + 来源（更新时重新拉取）。
class KazumiRuleEntry {
  const KazumiRuleEntry({
    required this.rule,
    this.enabled = true,
    this.originUrl = '',
    this.updatedAt,
  });

  final KazumiRule rule;
  final bool enabled;

  /// 单条规则的拉取地址；仓库导入时为规则文件地址。空 = 粘贴导入，
  /// 无法自动更新（UI 说明）。
  final String originUrl;
  final DateTime? updatedAt;

  KazumiRuleEntry copyWith({
    KazumiRule? rule,
    bool? enabled,
    String? originUrl,
    DateTime? updatedAt,
  }) => KazumiRuleEntry(
    rule: rule ?? this.rule,
    enabled: enabled ?? this.enabled,
    originUrl: originUrl ?? this.originUrl,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toJson() => {
    'rule': rule.toJson(),
    'enabled': enabled,
    'originUrl': originUrl,
    'updatedAt': updatedAt?.toIso8601String(),
  };

  factory KazumiRuleEntry.fromJson(Map<String, dynamic> j) {
    // 兼容直接存规则本体的旧/外部格式。
    final ruleJson = j['rule'] is Map
        ? (j['rule'] as Map).cast<String, dynamic>()
        : j;
    return KazumiRuleEntry(
      rule: KazumiRule.fromJson(ruleJson),
      enabled: (j['enabled'] ?? true) as bool,
      originUrl: '${j['originUrl'] ?? ''}',
      updatedAt: DateTime.tryParse('${j['updatedAt'] ?? ''}'),
    );
  }
}

class KazumiException implements Exception {
  const KazumiException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 仓库 index.json 的一条索引（规则本体另行拉取）。
class KazumiIndexEntry {
  const KazumiIndexEntry(this.name, this.version, this.ruleUrl);
  final String name;
  final String version;

  /// 规则文件地址（由索引 url/file 字段或同目录 name.json 推导）。
  final String ruleUrl;
}

/// 解析导入文本：单条规则 / 规则数组 / 仓库 index。
/// 返回 (规则列表, 索引列表)；两者至少一个非空，否则抛错。
({List<KazumiRule> rules, List<KazumiIndexEntry> index}) parseKazumiImport(
  String text, {
  String baseUrl = '',
}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) throw const KazumiException('内容是空的');
  Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (_) {
    throw const KazumiException('不是 JSON，检查粘贴内容是否完整');
  }
  final rules = <KazumiRule>[];
  final index = <KazumiIndexEntry>[];

  void addEntry(Object? e) {
    if (e is String) {
      // 索引里只有名字的条目：规则文件在同目录 <name>.json。
      index.add(KazumiIndexEntry(e, '', _resolveUrl(baseUrl, '$e.json')));
      return;
    }
    if (e is! Map) return;
    final j = e.cast<String, dynamic>();
    final rule = KazumiRule.fromJson(j);
    if (rule.searchUrl.isNotEmpty || rule.searchList.isNotEmpty) {
      if (rule.name.isNotEmpty) rules.add(rule);
      return;
    }
    // 没有搜索字段的是仓库索引条目。
    final name = '${j['name'] ?? ''}'.trim();
    if (name.isEmpty) return;
    final file = '${j['url'] ?? j['file'] ?? j['path'] ?? ''}'.trim();
    index.add(
      KazumiIndexEntry(
        name,
        '${j['version'] ?? ''}',
        _resolveUrl(baseUrl, file.isEmpty ? '$name.json' : file),
      ),
    );
  }

  if (decoded is Map) {
    final j = decoded.cast<String, dynamic>();
    final list = j['plugins'] ?? j['rules'] ?? j['list'] ?? j['data'];
    if (list is List) {
      list.forEach(addEntry);
    } else {
      addEntry(j);
    }
  } else if (decoded is List) {
    decoded.forEach(addEntry);
  }
  if (rules.isEmpty && index.isEmpty) {
    throw const KazumiException(
      '没识别出 Kazumi 规则：需要含 name/searchURL/searchList 的规则 JSON，'
      '或规则仓库 index.json',
    );
  }
  return (rules: rules, index: index);
}

String _resolveUrl(String base, String ref) {
  if (ref.startsWith('http')) return ref;
  if (base.isEmpty) return ref;
  return Uri.parse(base).resolve(ref).toString();
}

// ---------------- 选择器提取（XPath / JSONPath / 正则） ----------------

bool _isXPath(String selector) {
  final s = selector.trim();
  return s.startsWith('/') || s.startsWith('.') || s.startsWith('(');
}

/// 在 HTML 里按选择器取节点列表，返回 (文本, 属性表)。
List<({String text, Map<String, String> attrs})> _queryHtml(
  String html,
  String selector,
) {
  final s = selector.trim();
  if (s.isEmpty) return const [];
  if (_isXPath(s)) {
    try {
      final result = HtmlXPath.html(html).query(s);
      return [
        for (final node in result.nodes)
          (text: (node.text ?? '').trim(), attrs: node.attributes),
      ];
    } catch (_) {
      return const [];
    }
  }
  // 正则：每个匹配取第一捕获组（无组取整段）。
  try {
    return [
      for (final m in RegExp(s, dotAll: true).allMatches(html))
        (
          text: (m.groupCount >= 1 ? m.group(1) : m.group(0)) ?? '',
          attrs: const {},
        ),
    ];
  } catch (_) {
    return const [];
  }
}

/// 在单个节点 HTML 片段内取一个值：XPath 命中节点时优先取
/// href/src/title 属性（searchResult 常见写法是选到 <a> 本身），
/// 选择器以 /@attr 结尾时取该属性；正则取捕获组。
String _extractOne(
  String fragmentHtml,
  String selector, {
  bool preferHref = false,
}) {
  final s = selector.trim();
  if (s.isEmpty) return '';
  if (_isXPath(s)) {
    final attrMatch = RegExp(r'/@([\w-]+)$').firstMatch(s);
    try {
      final result = HtmlXPath.html(fragmentHtml).query(s);
      if (attrMatch != null) {
        return (result.attr ?? '').trim();
      }
      final node = result.node;
      if (node == null) return '';
      if (preferHref) {
        final href = node.attributes['href'] ?? node.attributes['src'] ?? '';
        if (href.trim().isNotEmpty) return href.trim();
      }
      final text = (node.text ?? '').trim();
      if (text.isNotEmpty) return text;
      return (node.attributes['title'] ?? '').trim();
    } catch (_) {
      return '';
    }
  }
  try {
    final m = RegExp(s, dotAll: true).firstMatch(fragmentHtml);
    if (m == null) return '';
    return ((m.groupCount >= 1 ? m.group(1) : m.group(0)) ?? '').trim();
  } catch (_) {
    return '';
  }
}

/// 按 searchList/chapterRoads 取节点片段列表。
/// 用 html 包拿到 outerHtml，子选择器在片段内执行，
/// Kazumi 规则里写 //div/... 也是相对当前节点理解。
List<String> _queryFragments(String html, String selector) {
  final s = selector.trim();
  if (s.isEmpty) return const [];
  if (_isXPath(s)) {
    try {
      final result = HtmlXPath.html(html).query(s);
      return [
        for (final node in result.nodes)
          // html Node 的 outerHtml：Element 才有；文本节点退化为文本。
          _outerHtmlOf(node.node),
      ].where((e) => e.isNotEmpty).toList();
    } catch (_) {
      return const [];
    }
  }
  return [for (final hit in _queryHtml(html, s)) hit.text]
      .where((e) => e.isNotEmpty)
      .toList();
}

String _outerHtmlOf(Object? node) {
  if (node == null) return '';
  try {
    // html.Element.outerHtml（动态调用避免强依赖类型名）。
    final dynamic d = node;
    final outer = d.outerHtml;
    if (outer is String && outer.isNotEmpty) return outer;
  } catch (_) {}
  try {
    final dynamic d = node;
    return '${d.text ?? ''}';
  } catch (_) {
    return '';
  }
}

/// JSONPath 子集：$.a.b[*].c / $['a'][0]，返回命中值列表。
List<Object?> jsonPathValues(Object? root, String path) {
  var p = path.trim();
  if (!p.startsWith(r'$')) return const [];
  p = p.substring(1);
  var current = <Object?>[root];
  final token = RegExp(r'''\.([\w-]+)|\[(\*|\d+|'[^']*'|"[^"]*")\]''');
  var consumed = 0;
  for (final m in token.allMatches(p)) {
    if (m.start != consumed) return const [];
    consumed = m.end;
    final key = m.group(1);
    final bracket = m.group(2);
    final next = <Object?>[];
    for (final value in current) {
      if (key != null) {
        if (value is Map && value.containsKey(key)) next.add(value[key]);
      } else if (bracket == '*') {
        if (value is List) next.addAll(value);
        if (value is Map) next.addAll(value.values);
      } else if (bracket != null) {
        final index = int.tryParse(bracket);
        if (index != null) {
          if (value is List && index < value.length) next.add(value[index]);
        } else {
          final k = bracket.substring(1, bracket.length - 1);
          if (value is Map && value.containsKey(k)) next.add(value[k]);
        }
      }
    }
    current = next;
  }
  if (consumed != p.length) return const [];
  return current;
}

bool _isJsonPath(String selector) => selector.trim().startsWith(r'$');

// ---------------- 搜索 / 详情 / 播放提取 ----------------

class KazumiSearchHit {
  const KazumiSearchHit({
    required this.title,
    required this.detailUrl,
    this.pic = '',
  });
  final String title;
  final String detailUrl;
  final String pic;
}

const _defaultUa =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 '
    'Mobile/15E148 Safari/604.1';

class KazumiClient {
  KazumiClient(
    this.rule, {
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
  }) : _http = httpClient ?? http.Client();

  final KazumiRule rule;
  final http.Client _http;
  final Duration timeout;

  Map<String, String> get _headers => {
    'User-Agent': rule.userAgent.isNotEmpty ? rule.userAgent : _defaultUa,
    if (rule.referer.isNotEmpty) 'Referer': rule.referer,
  };

  String searchUrlFor(String keyword) {
    final encoded = Uri.encodeComponent(keyword.trim());
    var url = rule.searchUrl.trim();
    if (url.contains('@keyword')) {
      url = url.replaceAll('@keyword', encoded);
    } else if (url.contains('{keyword}')) {
      url = url.replaceAll('{keyword}', encoded);
    } else {
      url = url + encoded;
    }
    if (!url.startsWith('http')) {
      url = _resolveUrl(rule.baseUrl, url);
    }
    return url;
  }

  Future<String> _get(String url) async {
    http.Response resp;
    try {
      resp = await _http
          .get(Uri.parse(url), headers: _headers)
          .timeout(timeout);
    } on TimeoutException {
      throw KazumiException('「${rule.name}」请求超时');
    } catch (e) {
      if (e is KazumiException) rethrow;
      throw KazumiException('「${rule.name}」连不上：$e');
    }
    if (resp.statusCode >= 400) {
      throw KazumiException('「${rule.name}」返回 HTTP ${resp.statusCode}');
    }
    return utf8.decode(resp.bodyBytes, allowMalformed: true);
  }

  /// 搜索真通：拼 searchURL → 拉页面/JSON → 按规则提取标题与详情链接。
  Future<List<KazumiSearchHit>> search(String keyword) async {
    if (!rule.isUsable) {
      throw KazumiException('规则「${rule.name}」不完整（缺 searchURL/searchList）');
    }
    final url = searchUrlFor(keyword);
    final body = await _get(url);
    return parseSearchBody(body, pageUrl: url);
  }

  /// 搜索响应解析（纯函数可测）：XPath / JSONPath / 正则三路。
  List<KazumiSearchHit> parseSearchBody(String body, {String pageUrl = ''}) {
    final hits = <KazumiSearchHit>[];
    if (_isJsonPath(rule.searchList)) {
      Object? decoded;
      try {
        decoded = jsonDecode(body);
      } catch (_) {
        throw KazumiException('「${rule.name}」搜索返回的不是 JSON');
      }
      for (final entry in jsonPathValues(decoded, rule.searchList)) {
        final name = _jsonValueText(entry, rule.searchName);
        final link = _jsonValueText(entry, rule.searchResult);
        if (name.isEmpty || link.isEmpty) continue;
        hits.add(
          KazumiSearchHit(title: name, detailUrl: _absolute(link, pageUrl)),
        );
      }
      return hits;
    }
    for (final fragment in _queryFragments(body, rule.searchList)) {
      var name = _extractOne(fragment, rule.searchName);
      if (name.isEmpty) {
        // searchName 没命中时退化取片段文本首行。
        name = _extractOne(fragment, '//a');
      }
      var link = _extractOne(fragment, rule.searchResult, preferHref: true);
      if (link.isEmpty) {
        link = _extractOne(fragment, '//a/@href', preferHref: true);
      }
      if (name.isEmpty || link.isEmpty) continue;
      final pic = _extractOne(fragment, '//img/@src', preferHref: true);
      hits.add(
        KazumiSearchHit(
          title: name,
          detailUrl: _absolute(link, pageUrl),
          pic: pic.isEmpty ? '' : _absolute(pic, pageUrl),
        ),
      );
    }
    return hits;
  }

  String _jsonValueText(Object? entry, String selector) {
    if (selector.trim().isEmpty) return '';
    if (_isJsonPath(selector)) {
      final values = jsonPathValues(entry, selector);
      return values.isEmpty ? '' : '${values.first ?? ''}'.trim();
    }
    if (entry is Map && entry.containsKey(selector.trim())) {
      return '${entry[selector.trim()] ?? ''}'.trim();
    }
    return '';
  }

  String _absolute(String ref, String pageUrl) {
    final r = ref.trim();
    if (r.startsWith('http')) return r;
    final base = pageUrl.isNotEmpty ? pageUrl : rule.baseUrl;
    if (base.isEmpty) return r;
    return Uri.parse(base).resolve(r).toString();
  }

  /// 详情选集：chapterRoads 分线路，chapterResult 取每集链接。
  Future<List<PlayLine>> chapters(String detailUrl) async {
    final body = await _get(detailUrl);
    return parseChaptersBody(body, pageUrl: detailUrl);
  }

  List<PlayLine> parseChaptersBody(String body, {String pageUrl = ''}) {
    if (_isJsonPath(rule.chapterRoads) || _isJsonPath(rule.chapterResult)) {
      Object? decoded;
      try {
        decoded = jsonDecode(body);
      } catch (_) {
        throw KazumiException('「${rule.name}」详情返回的不是 JSON');
      }
      final roads = rule.chapterRoads.trim().isEmpty
          ? [decoded]
          : jsonPathValues(decoded, rule.chapterRoads);
      final lines = <PlayLine>[];
      for (var i = 0; i < roads.length; i++) {
        final eps = <Episode>[];
        for (final entry in jsonPathValues(roads[i], rule.chapterResult)) {
          if (entry is Map) {
            final name = '${entry['name'] ?? entry['title'] ?? ''}'.trim();
            final link = '${entry['url'] ?? entry['href'] ?? ''}'.trim();
            if (link.isEmpty) continue;
            eps.add(
              Episode(
                name.isEmpty ? '第${eps.length + 1}集' : name,
                _absolute(link, pageUrl),
              ),
            );
          } else if (entry is String && entry.trim().isNotEmpty) {
            eps.add(Episode('第${eps.length + 1}集', _absolute(entry, pageUrl)));
          }
        }
        if (eps.isNotEmpty) {
          lines.add(PlayLine('播放线路 ${lines.length + 1}', eps));
        }
      }
      return lines;
    }

    final roadFragments = rule.chapterRoads.trim().isEmpty
        ? [body]
        : _queryFragments(body, rule.chapterRoads);
    final lines = <PlayLine>[];
    for (final fragment in roadFragments) {
      final eps = <Episode>[];
      final selector = rule.chapterResult.trim().isEmpty
          ? '//a'
          : rule.chapterResult;
      for (final epFragment in _queryFragments(fragment, selector)) {
        var link = _extractOne(epFragment, '//a/@href', preferHref: true);
        if (link.isEmpty && epFragment.startsWith('http')) {
          link = epFragment.trim();
        }
        if (link.isEmpty) continue;
        var name = _extractOne(epFragment, '//a');
        if (name.isEmpty) name = _extractOne(epFragment, '//*');
        eps.add(
          Episode(
            name.isEmpty ? '第${eps.length + 1}集' : name,
            _absolute(link, pageUrl),
          ),
        );
      }
      if (eps.isNotEmpty) {
        lines.add(PlayLine('播放线路 ${lines.length + 1}', eps));
      }
      if (!rule.multiSources && lines.isNotEmpty) break;
    }
    return lines;
  }

  /// 播放地址提取：直链直接用；网页拉 HTML 提 m3u8/mp4 等，
  /// iframe 跟随一层。提不到抛错说明原因（可能需 WebView 嗅探）。
  Future<PlayRequest> resolvePlay({
    required String episodeUrl,
    required String title,
    required String episodeName,
    String sourceId = '',
    String vodId = '',
    String poster = '',
  }) async {
    final direct = PlayRequest.direct(
      episodeUrl,
      headers: _headers,
      title: title,
      episodeName: episodeName,
      sourceId: sourceId,
      vodId: vodId,
      poster: poster,
    );
    if (!direct.needsParse && direct.kind != StreamKind.unknown) {
      return direct;
    }
    var pageUrl = episodeUrl;
    for (var depth = 0; depth < 2; depth++) {
      final body = await _get(pageUrl);
      final stream = extractStreamUrl(body);
      if (stream != null) {
        return PlayRequest.direct(
          _absolute(stream, pageUrl),
          headers: {..._headers, 'Referer': pageUrl},
          title: title,
          episodeName: episodeName,
          sourceId: sourceId,
          vodId: vodId,
          poster: poster,
        );
      }
      final iframe = _extractOne(body, '//iframe/@src', preferHref: true);
      if (iframe.isEmpty) break;
      pageUrl = _absolute(iframe, pageUrl);
    }
    throw KazumiException(
      '「${rule.name}」播放页里没提取到直链'
      '${rule.useWebview ? '（这条规则标注需 WebView 嗅探，可用网页嗅探打开）' : ''}'
      '，可换一条线路试试',
    );
  }
}

/// 从播放页 HTML 提取真实流地址（纯函数可测）。
/// 处理 \/ 转义、&amp;、url:"..." 等常见写法。
String? extractStreamUrl(String html) {
  final text = html
      .replaceAll(r'\/', '/')
      .replaceAll('&amp;', '&')
      .replaceAll(r'\u0026', '&');
  final patterns = [
    RegExp(r'''https?://[^\s"'<>]+\.m3u8(?:\?[^\s"'<>]*)?'''),
    RegExp(
      r'''https?://[^\s"'<>]+\.(?:mp4|mkv|flv|webm|ts)(?:\?[^\s"'<>]*)?''',
    ),
    RegExp(r'''(?:url|src|file)\s*[:=]\s*["'](https?://[^"']+)["']'''),
  ];
  for (final pattern in patterns) {
    final m = pattern.firstMatch(text);
    if (m != null) {
      final url = (m.groupCount >= 1 ? m.group(1) : m.group(0)) ?? '';
      if (url.startsWith('http') &&
          detectStreamKind(url) != StreamKind.webPage) {
        return url;
      }
    }
  }
  return null;
}

// ---------------- Store 扩展（规则存取 / 更新 / 聚合搜索） ----------------

class KazumiAggregateHit {
  const KazumiAggregateHit(this.source, this.entry, this.hit);
  final SourceRecord source;
  final KazumiRuleEntry entry;
  final KazumiSearchHit hit;
}

extension KazumiStoreX on AppStore {
  List<KazumiRuleEntry> kazumiRulesOf(SourceRecord source) => [
    for (final e in (source.config['rules'] as List? ?? const []))
      if (e is Map) KazumiRuleEntry.fromJson(e.cast<String, dynamic>()),
  ];

  List<SourceRecord> get kazumiSources =>
      sources.where((s) => s.enabled && s.type == SourceType.kazumi).toList();

  /// 导入规则：合并进已有 Kazumi 源（同名规则更新本体、保留启停），
  /// 没有则新建源卡。返回 (源, 新增数, 更新数)。
  Future<(SourceRecord, int, int)> importKazumiRules(
    List<KazumiRuleEntry> entries, {
    String name = 'Kazumi 规则',
    String location = '',
  }) async {
    var source = sources.where((s) => s.type == SourceType.kazumi).firstOrNull;
    source ??= SourceRecord(
      id: newId(),
      type: SourceType.kazumi,
      name: name,
      origin: location.startsWith('http')
          ? SourceOrigin.url
          : SourceOrigin.paste,
      location: location,
    );
    final existing = kazumiRulesOf(source);
    var added = 0, updated = 0;
    for (final entry in entries) {
      final i = existing.indexWhere((e) => e.rule.name == entry.rule.name);
      if (i >= 0) {
        existing[i] = entry.copyWith(enabled: existing[i].enabled);
        updated++;
      } else {
        existing.add(entry);
        added++;
      }
    }
    source.config['rules'] = existing.map((e) => e.toJson()).toList();
    source
      ..itemCount = existing.length
      ..searchableCount = existing.where((e) => e.enabled).length
      ..categoryCount = existing.length
      ..status = SourceStatus.ready
      ..statusNote = ''
      ..lastCheckedAt = DateTime.now();
    if (location.isNotEmpty) source.location = location;
    if (sources.contains(source)) {
      await saveSources();
    } else {
      await addSource(source);
    }
    return (source, added, updated);
  }

  Future<void> setKazumiRuleEnabled(
    SourceRecord source,
    String ruleName,
    bool enabled,
  ) async {
    final rules = kazumiRulesOf(source);
    final i = rules.indexWhere((e) => e.rule.name == ruleName);
    if (i < 0) return;
    rules[i] = rules[i].copyWith(enabled: enabled);
    source.config['rules'] = rules.map((e) => e.toJson()).toList();
    source.searchableCount = rules.where((e) => e.enabled).length;
    await saveSources();
  }

  KazumiClient kazumiClientFor(KazumiRule rule) =>
      KazumiClient(rule, httpClient: injectedHttpClient);

  /// 更新一条规则：按 originUrl 重新拉取单条规则 JSON 并替换本体。
  /// 粘贴导入（无 originUrl）明确报错，不假装更新。
  Future<KazumiRuleEntry> updateKazumiRule(
    SourceRecord source,
    KazumiRuleEntry entry,
  ) async {
    if (entry.originUrl.isEmpty) {
      throw const KazumiException('这条规则是粘贴导入的，没有更新地址，重新粘贴导入即可');
    }
    final client = injectedHttpClient ?? http.Client();
    http.Response resp;
    try {
      resp = await client
          .get(Uri.parse(entry.originUrl))
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      throw KazumiException('更新失败：$e');
    }
    if (resp.statusCode >= 400) {
      throw KazumiException('更新失败：HTTP ${resp.statusCode}');
    }
    final parsed = parseKazumiImport(
      utf8.decode(resp.bodyBytes, allowMalformed: true),
      baseUrl: entry.originUrl,
    );
    if (parsed.rules.isEmpty) {
      throw const KazumiException('更新地址返回的不是单条规则');
    }
    final fresh = entry.copyWith(
      rule: parsed.rules.first,
      updatedAt: DateTime.now(),
    );
    final rules = kazumiRulesOf(source);
    final i = rules.indexWhere((e) => e.rule.name == entry.rule.name);
    if (i >= 0) rules[i] = fresh;
    source.config['rules'] = rules.map((e) => e.toJson()).toList();
    await saveSources();
    return fresh;
  }

  /// 聚合搜索：全部启用规则并行搜，单条失败不拖垮整体。
  Future<List<KazumiAggregateHit>> searchKazumi(String term) async {
    final keyword = term.trim();
    if (keyword.isEmpty) return const [];
    final targets = <(SourceRecord, KazumiRuleEntry)>[
      for (final source in kazumiSources)
        for (final entry in kazumiRulesOf(source))
          if (entry.enabled && entry.rule.isUsable) (source, entry),
    ];
    final results = await Future.wait([
      for (final (source, entry) in targets)
        () async {
          try {
            final hits = await kazumiClientFor(entry.rule)
                .search(keyword)
                .timeout(const Duration(seconds: 15));
            return [
              for (final hit in hits.take(20))
                KazumiAggregateHit(source, entry, hit),
            ];
          } catch (_) {
            return const <KazumiAggregateHit>[];
          }
        }(),
    ]);
    return [for (final list in results) ...list];
  }
}
