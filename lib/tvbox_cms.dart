/// TVBox CMS 站点真浏览（type1 JSON / type0 XML）+ parse 解析层 +
/// 站点类型识别（cms/js/py/php/jar）。
///
/// - CMS：MacCMS 采集接口约定 `ac=list/detail`、`t` 分类、`pg` 分页、
///   `wd` 搜索、`ids` 详情；详情多线路 `vod_play_from`/`vod_play_url`
///   以 `$$$` 分线、`name$url#` 分集，产出统一 [PlayRequest]。
/// - parse：配置 `parses` 里的 type0/type1 JSON 解析接口
///   （解析地址 + 网页地址 → JSON 取 url/headers）；type2/3/4 是
///   聚合/嗅探/超级解析依赖 Android WebView 嗅探形态，iOS 未接，
///   UI 明确标注，不假装可用。JS/Py/PHP 站点由代码源引擎打开。
/// - spider jar 是 Android 字节码，iOS 不能运行；这类站点需换 JS 版
///   站点（drpy/JS 源）或 CMS 接口，UI 明确说明。
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart' as xml;

import 'models.dart';
import 'play_request.dart';
import 'store.dart';

// ---------------- 站点类型识别 ----------------

enum TvSiteKind {
  cmsJson('CMS · JSON'),
  cmsXml('CMS · XML'),
  js('JS 源'),
  py('Py 源'),
  php('PHP 源'),
  jar('spider jar'),
  remote('远程接口'),
  unknown('未知类型');

  const TvSiteKind(this.label);
  final String label;

  /// CMS 站点直接浏览；JS/Py/PHP 站点拉取代码后进代码源引擎。
  bool get canBrowse => this == cmsJson || this == cmsXml;
  bool get isCode => this == js || this == py || this == php;
  bool get canOpen => canBrowse || isCode;

  SourceType? get codeSourceType => switch (this) {
    js => SourceType.codeJs,
    py => SourceType.codePy,
    php => SourceType.codePhp,
    _ => null,
  };

  String get unavailableReason => switch (this) {
    cmsJson || cmsXml || js || py || php => '',
    jar =>
      'spider jar 是 Android 字节码，iOS 不能运行。'
          '请换同一站点的 JS 版（.js 源）或 CMS 接口版本再导入。',
    remote =>
      'type 4 是远程 spider 接口，通常依赖 Android 端运行环境，'
          'iOS 无法直接执行；请换 CMS 接口或 JS/Py/PHP 代码版站点。',
    unknown => '无法识别这个站点的类型，配置已保留，可换 CMS 或代码版站点。',
  };
}

/// 按 type 与 api 后缀识别站点类型。CMS 的 api 常带 .php 路径
/// （如 /api.php/provide/vod/），所以先按 type 判 CMS，再看后缀。
TvSiteKind siteKindOf(TvSite site) {
  if (site.type == 1) return TvSiteKind.cmsJson;
  if (site.type == 0) return TvSiteKind.cmsXml;
  if (site.type == 4) return TvSiteKind.remote;
  final api = site.api.trim().toLowerCase();
  final path = Uri.tryParse(api)?.path ?? api;
  if (path.endsWith('.js') || api.contains('.js?') || api.contains('.js/')) {
    return TvSiteKind.js;
  }
  if (path.endsWith('.py') || api.contains('.py?')) return TvSiteKind.py;
  if (path.endsWith('.php') || api.contains('.php?')) return TvSiteKind.php;
  // type 3 自定义 spider：api 是 csp_ 类名或带 jar，靠 jar 运行。
  if (site.jar.isNotEmpty ||
      api.startsWith('csp_') ||
      !api.startsWith('http')) {
    return TvSiteKind.jar;
  }
  return TvSiteKind.unknown;
}

// ---------------- parse 解析层 ----------------

class TvParse {
  const TvParse({
    required this.name,
    required this.url,
    this.type = 0,
    this.flags = const [],
    this.headers = const {},
  });

  final String name;
  final String url;

  /// 0=普通解析，1=JSON 解析，2=聚合，3=嗅探，4=超级解析。
  final int type;

  /// ext.flag：这个解析器适配的线路名（vod_play_from）。
  final List<String> flags;
  final Map<String, String> headers;

  /// 本批真接通 type0/type1 的 JSON 解析接口。
  bool get usable => (type == 0 || type == 1) && url.trim().startsWith('http');

  String get typeLabel => switch (type) {
    0 => '普通解析',
    1 => 'JSON 解析',
    2 => '聚合解析（未接）',
    3 => '嗅探解析（未接）',
    4 => '超级解析（未接）',
    _ => '解析 type $type',
  };

  Map<String, dynamic> toJson() => {
    'name': name,
    'type': type,
    'url': url,
    'ext': {
      if (flags.isNotEmpty) 'flag': flags,
      if (headers.isNotEmpty) 'header': headers,
    },
  };

  factory TvParse.fromJson(Map<String, dynamic> j) {
    final ext = j['ext'] is Map
        ? (j['ext'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final flagRaw = ext['flag'];
    final headerRaw = ext['header'];
    return TvParse(
      name: '${j['name'] ?? '解析器'}',
      url: '${j['url'] ?? ''}',
      type: ((j['type'] ?? 0) as num).toInt(),
      flags: flagRaw is List
          ? [for (final e in flagRaw) '$e']
          : flagRaw is String && flagRaw.isNotEmpty
          ? [flagRaw]
          : const [],
      headers: headerRaw is Map
          ? headerRaw.map((k, v) => MapEntry('$k', '$v'))
          : const {},
    );
  }
}

/// 解析结果：真实流地址 + 播放请求头。
class ParsedStream {
  const ParsedStream(this.url, this.headers, this.parseName);
  final String url;
  final Map<String, String> headers;
  final String parseName;
}

class ParseException implements Exception {
  const ParseException(this.message);
  final String message;
  @override
  String toString() => message;
}

const _ua =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 '
    'Mobile/15E148 Safari/604.1';

/// type0/type1 JSON 解析接口客户端：GET 解析地址 + 编码后的网页地址，
/// 响应 JSON 取 url / header(s)。全部可 mock 单测。
class ParseClient {
  ParseClient({
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
  }) : _http = httpClient ?? http.Client();

  final http.Client _http;
  final Duration timeout;

  /// 用单个解析器解析网页地址。失败抛 [ParseException]（人话原因）。
  Future<ParsedStream> resolve(TvParse parse, String pageUrl) async {
    if (!parse.usable) {
      throw ParseException(
        '「${parse.name}」是${parse.typeLabel}，只接通 type0/type1 JSON 解析接口',
      );
    }
    final target = parse.url.trim() + Uri.encodeComponent(pageUrl);
    http.Response resp;
    try {
      resp = await _http
          .get(
            Uri.parse(target),
            headers: {'User-Agent': _ua, ...parse.headers},
          )
          .timeout(timeout);
    } on TimeoutException {
      throw ParseException('「${parse.name}」解析超时，换个解析器或换线路试试');
    } catch (e) {
      throw ParseException('「${parse.name}」连不上：$e');
    }
    if (resp.statusCode >= 400) {
      throw ParseException('「${parse.name}」返回 HTTP ${resp.statusCode}');
    }
    final body = utf8.decode(resp.bodyBytes, allowMalformed: true).trim();
    return parseParseResponse(body, parseName: parse.name);
  }

  /// 依次尝试解析器（适配当前线路名的优先），全部失败抛汇总原因，
  /// 调用方明确提示用户换解析器/换线路，不假装能播。
  Future<ParsedStream> resolveAny(
    List<TvParse> parses,
    String pageUrl, {
    String lineName = '',
    String preferredName = '',
  }) async {
    final usable = parses.where((p) => p.usable).toList();
    if (usable.isEmpty) {
      throw const ParseException(
        '这个源没有可用的解析器（需要 type0/type1 JSON 解析接口），'
        '网页地址播不了，可换一条直链线路',
      );
    }
    usable.sort((a, b) {
      int rank(TvParse p) =>
          p.name == preferredName ? 0 : (p.flags.contains(lineName) ? 1 : 2);
      return rank(a).compareTo(rank(b));
    });
    final errors = <String>[];
    for (final parse in usable) {
      try {
        return await resolve(parse, pageUrl);
      } on ParseException catch (e) {
        errors.add(e.message);
      }
    }
    throw ParseException('解析失败，可换解析器或换线路：${errors.join('；')}');
  }
}

/// 解析接口响应体 → [ParsedStream]。兼容：
/// `{"code":200,"url":"...","header":{...}}`、`{"url":...,"headers":"{...}"}`、
/// `{"data":{"url":...}}`、纯文本直链。返回网页/空地址视为失败。
ParsedStream parseParseResponse(String body, {String parseName = ''}) {
  final text = body.trim();
  if (text.isEmpty) {
    throw ParseException('「$parseName」返回空内容');
  }
  if (text.startsWith('http') && !text.contains(' ') && !text.contains('<')) {
    return _validateStream(text, const {}, parseName);
  }
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    throw ParseException('「$parseName」返回的不是 JSON（可能是网页嗅探页），本批解析层只接 JSON 接口');
  }
  if (decoded is! Map) {
    throw ParseException('「$parseName」响应格式不对');
  }
  final j = decoded.cast<String, dynamic>();
  final data = j['data'] is Map
      ? (j['data'] as Map).cast<String, dynamic>()
      : j;
  final code = (j['code'] as num?)?.toInt();
  final url = '${data['url'] ?? j['url'] ?? ''}'.trim();
  if (url.isEmpty) {
    final msg = '${j['msg'] ?? j['message'] ?? ''}'.trim();
    throw ParseException(
      '「$parseName」没解析出地址${code != null ? '（code $code）' : ''}'
      '${msg.isNotEmpty ? '：$msg' : ''}',
    );
  }
  final headers = <String, String>{};
  for (final raw in [
    data['header'],
    data['headers'],
    j['header'],
    j['headers'],
  ]) {
    if (raw is Map) {
      headers.addAll(raw.map((k, v) => MapEntry('$k', '$v')));
    } else if (raw is String && raw.trim().startsWith('{')) {
      try {
        final m = jsonDecode(raw);
        if (m is Map) {
          headers.addAll(m.map((k, v) => MapEntry('$k', '$v')));
        }
      } catch (_) {}
    }
  }
  return _validateStream(url, headers, parseName);
}

ParsedStream _validateStream(
  String url,
  Map<String, String> headers,
  String parseName,
) {
  if (!url.startsWith('http')) {
    throw ParseException('「$parseName」返回的不是 http 直链：$url');
  }
  if (detectStreamKind(url) == StreamKind.webPage) {
    throw ParseException('「$parseName」返回的还是网页地址，不是真实流');
  }
  return ParsedStream(url, headers, parseName);
}

/// 把需要解析的 [PlayRequest] 解析成可播请求（保留标题/进度/海报）。
Future<PlayRequest> resolvePlayRequest(
  PlayRequest request,
  List<TvParse> parses, {
  String lineName = '',
  String preferredName = '',
  http.Client? httpClient,
}) async {
  if (!request.needsParse) return request;
  final parsed = await ParseClient(httpClient: httpClient).resolveAny(
    parses,
    request.url,
    lineName: lineName,
    preferredName: preferredName,
  );
  return request.copyWith(
    url: parsed.url,
    headers: {...request.headers, ...parsed.headers},
    kind: detectStreamKind(parsed.url),
    needsParse: false,
  );
}

// ---------------- CMS 客户端 ----------------

class CmsCategory {
  const CmsCategory(this.id, this.name);
  final String id;
  final String name;
}

class CmsPage {
  const CmsPage({
    required this.items,
    this.categories = const [],
    this.page = 1,
    this.pageCount = 1,
    this.total = 0,
  });
  final List<MediaItem> items;
  final List<CmsCategory> categories;
  final int page;
  final int pageCount;
  final int total;

  bool get hasMore => page < pageCount;
}

class CmsException implements Exception {
  const CmsException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// MacCMS 采集接口客户端，type1 JSON 与 type0 XML 共用参数约定。
class CmsClient {
  CmsClient(
    this.site, {
    this.sourceId = '',
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
  }) : _http = httpClient ?? http.Client();

  final TvSite site;
  final String sourceId;
  final http.Client _http;
  final Duration timeout;

  bool get isXml => site.type == 0;

  Uri _uri(Map<String, String> params) {
    final base = Uri.parse(site.api.trim());
    return base.replace(queryParameters: {...base.queryParameters, ...params});
  }

  Future<String> _get(Map<String, String> params) async {
    http.Response resp;
    try {
      resp = await _http
          .get(_uri(params), headers: const {'User-Agent': _ua})
          .timeout(timeout);
    } on TimeoutException {
      throw CmsException('「${site.name}」请求超时，检查网络或换站点');
    } catch (e) {
      if (e is CmsException) rethrow;
      throw CmsException('「${site.name}」连不上：$e');
    }
    if (resp.statusCode >= 400) {
      throw CmsException('「${site.name}」返回 HTTP ${resp.statusCode}');
    }
    return utf8.decode(resp.bodyBytes, allowMalformed: true);
  }

  CmsPage _decode(String body) {
    final text = body.trim();
    if (text.isEmpty) throw CmsException('「${site.name}」返回空内容');
    if (isXml || text.startsWith('<?xml') || text.startsWith('<rss')) {
      return parseCmsXml(text, sourceId: sourceId);
    }
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) throw const FormatException('not object');
      return parseCmsJson(decoded.cast<String, dynamic>(), sourceId: sourceId);
    } catch (_) {
      throw CmsException('「${site.name}」返回的不是 CMS JSON（可能是网页或接口地址不对）');
    }
  }

  /// 首页：分类 + 最新列表（ac=list）。
  Future<CmsPage> home({int page = 1}) async =>
      _decode(await _get({'ac': 'list', 'pg': '$page'}));

  /// 分类列表（ac=list&t&pg；空结果时兼容 ac=videolist 的站点）。
  Future<CmsPage> category(String typeId, {int page = 1}) async {
    var result = _decode(
      await _get({'ac': 'list', 't': typeId, 'pg': '$page'}),
    );
    if (result.items.isEmpty && !isXml) {
      final alt = _decode(
        await _get({'ac': 'videolist', 't': typeId, 'pg': '$page'}),
      );
      if (alt.items.isNotEmpty) result = alt;
    }
    return result;
  }

  /// 搜索（ac=list&wd；部分站点搜索需 ac=detail 才有结果，自动兼容）。
  Future<CmsPage> search(String keyword, {int page = 1}) async {
    var result = _decode(
      await _get({'ac': 'list', 'wd': keyword, 'pg': '$page'}),
    );
    if (result.items.isEmpty && !isXml) {
      final alt = _decode(
        await _get({'ac': 'detail', 'wd': keyword, 'pg': '$page'}),
      );
      if (alt.items.isNotEmpty) result = alt;
    }
    return result;
  }

  /// 详情（ac=detail&ids），含多线路选集。
  Future<MediaItem?> detail(String vodId) async {
    final page = _decode(await _get({'ac': 'detail', 'ids': vodId}));
    return page.items.isEmpty ? null : page.items.first;
  }
}

int _intOf(Object? v, [int fallback = 0]) =>
    v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? fallback;

String _strOf(Map<String, dynamic> j, List<String> keys) {
  for (final k in keys) {
    final v = '${j[k] ?? ''}'.trim();
    if (v.isNotEmpty && v != 'null') return v;
  }
  return '';
}

/// 去掉简介里的 HTML 标签（CMS vod_content 常带 <p>）。
String stripHtml(String text) => text
    .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&')
    .trim();

MediaItem _itemFromCmsJson(Map<String, dynamic> j, String sourceId) {
  final playFrom = _strOf(j, ['vod_play_from']);
  final playUrl = _strOf(j, ['vod_play_url']);
  final lines = parsePlayLines(playUrl, lineNames: playFrom);
  final actor = _strOf(j, ['vod_actor']);
  final director = _strOf(j, ['vod_director']);
  final content = stripHtml(_strOf(j, ['vod_content', 'vod_blurb']));
  return MediaItem(
    vodId: _strOf(j, ['vod_id', 'id']),
    title: _strOf(j, ['vod_name', 'name', 'title']),
    pic: _strOf(j, ['vod_pic', 'pic']),
    // 直达地址取第一条线路第一集；完整选集在 vodPlayUrl。
    playUrl: lines.isEmpty || lines.first.episodes.isEmpty
        ? ''
        : lines.first.episodes.first.url,
    vodPlayUrl: playUrl,
    playFrom: playFrom,
    content: [
      if (director.isNotEmpty) '导演：$director',
      if (actor.isNotEmpty) '演员：$actor',
      if (content.isNotEmpty) content,
    ].join('\n'),
    typeName: _strOf(j, ['type_name', 'vod_class']),
    year: _strOf(j, ['vod_year', 'year']),
    remarks: _strOf(j, ['vod_remarks', 'remarks', 'vod_score']),
    sourceId: sourceId,
  );
}

/// CMS 详情的多线路（vod_play_from 以 $$$ 分线路名）。
/// [MediaItem] 只存 vod_play_url，线路名拼回时用 [playLinesOf]。
List<PlayLine> playLinesOf(MediaItem item) =>
    parsePlayLines(item.vodPlayUrl, lineNames: item.playFrom);

/// type1 JSON 响应解析（纯函数，可单测）。
CmsPage parseCmsJson(Map<String, dynamic> j, {String sourceId = ''}) {
  final categories = <CmsCategory>[];
  for (final key in ['class', 'categories', 'types']) {
    final raw = j[key];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          final m = e.cast<String, dynamic>();
          final name = _strOf(m, ['type_name', 'name']);
          final id = _strOf(m, ['type_id', 'id']);
          if (name.isNotEmpty && id.isNotEmpty) {
            categories.add(CmsCategory(id, name));
          }
        }
      }
      if (categories.isNotEmpty) break;
    }
  }
  final items = <MediaItem>[];
  final list = j['list'];
  if (list is List) {
    for (final e in list) {
      if (e is Map) {
        final item = _itemFromCmsJson(e.cast<String, dynamic>(), sourceId);
        if (item.title.isNotEmpty) items.add(item);
      }
    }
  }
  return CmsPage(
    items: items,
    categories: categories,
    page: _intOf(j['page'], 1),
    pageCount: _intOf(j['pagecount'], 1),
    total: _intOf(j['total'], items.length),
  );
}

/// type0 XML 响应解析（纯函数，可单测）。
/// 结构：rss/list/video(id,name,type,pic,year,note,actor,director,des,
/// dl/dd[flag]) + rss/class/ty[id]。
CmsPage parseCmsXml(String text, {String sourceId = ''}) {
  xml.XmlDocument doc;
  try {
    doc = xml.XmlDocument.parse(text);
  } catch (_) {
    throw const CmsException('站点返回的不是 CMS XML');
  }
  String childText(xml.XmlElement el, String name) =>
      el.getElement(name)?.innerText.trim() ?? '';

  final categories = <CmsCategory>[];
  for (final ty in doc.findAllElements('ty')) {
    final id = ty.getAttribute('id') ?? '';
    final name = ty.innerText.trim();
    if (id.isNotEmpty && name.isNotEmpty) {
      categories.add(CmsCategory(id, name));
    }
  }
  final listEl = doc.findAllElements('list').firstOrNull;
  final items = <MediaItem>[];
  for (final video in doc.findAllElements('video')) {
    final dds = video.findAllElements('dd').toList();
    final playUrl = dds.map((dd) => dd.innerText.trim()).join(r'$$$');
    final playFrom = dds
        .map((dd) => dd.getAttribute('flag') ?? '')
        .join(r'$$$');
    final lines = parsePlayLines(playUrl);
    final actor = childText(video, 'actor');
    final director = childText(video, 'director');
    final des = stripHtml(childText(video, 'des'));
    final item = MediaItem(
      vodId: childText(video, 'id'),
      title: childText(video, 'name'),
      pic: childText(video, 'pic'),
      playUrl: lines.isEmpty || lines.first.episodes.isEmpty
          ? ''
          : lines.first.episodes.first.url,
      vodPlayUrl: playUrl,
      playFrom: playFrom,
      content: [
        if (director.isNotEmpty) '导演：$director',
        if (actor.isNotEmpty) '演员：$actor',
        if (des.isNotEmpty) des,
      ].join('\n'),
      typeName: childText(video, 'type'),
      year: childText(video, 'year'),
      remarks: childText(video, 'note'),
      sourceId: sourceId,
    );
    if (item.title.isNotEmpty) items.add(item);
  }
  return CmsPage(
    items: items,
    categories: categories,
    page: _intOf(listEl?.getAttribute('page'), 1),
    pageCount: _intOf(listEl?.getAttribute('pagecount'), 1),
    total: _intOf(listEl?.getAttribute('recordcount'), items.length),
  );
}

/// XML 详情的线路名（dd 的 flag 属性），JSON 详情用 vod_play_from。
/// [MediaItem] 不存线路名时，页面层从原始响应取；这里提供从
/// vod_play_from 串拼线路的便捷入口，见 [playLinesOf]。

// ---------------- Store 扩展（站点启停 / 解析器 / 聚合搜索） ----------------

class CmsSearchHit {
  const CmsSearchHit(this.source, this.site, this.item);
  final SourceRecord source;
  final TvSite site;
  final MediaItem item;
}

extension TvBoxStoreX on AppStore {
  /// 配置里的解析器列表。旧数据 config['parses'] 只存了数量（int），
  /// 那种情况返回空，重新导入配置即可补齐（UI 会说明）。
  List<TvParse> parsesOf(SourceRecord source) {
    final raw = source.config['parses'];
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map) TvParse.fromJson(e.cast<String, dynamic>()),
    ];
  }

  /// 旧版导入只存了解析器数量、没存列表。
  bool parsesAreLegacyCount(SourceRecord source) =>
      source.config['parses'] is num;

  Set<String> disabledSiteKeys(SourceRecord source) => {
    for (final e in (source.config['disabledSites'] as List? ?? const [])) '$e',
  };

  bool isSiteEnabled(SourceRecord source, TvSite site) =>
      !disabledSiteKeys(source).contains(site.key);

  Future<void> setSiteEnabled(
    SourceRecord source,
    TvSite site,
    bool enabled,
  ) async {
    final disabled = disabledSiteKeys(source);
    if (enabled) {
      disabled.remove(site.key);
    } else {
      disabled.add(site.key);
    }
    source.config['disabledSites'] = disabled.toList();
    // 可搜索数按启用中的可搜索站点重算，资源卡数字真实。
    source.searchableCount = sitesOf(source)
        .where((s) => s.searchable && !disabled.contains(s.key))
        .length;
    await saveSources();
  }

  CmsClient cmsClientFor(SourceRecord source, TvSite site) =>
      CmsClient(site, sourceId: source.id, httpClient: injectedHttpClient);

  /// 聚合搜索真参与：全部启用源里启用中、可搜索的 CMS 站点并行搜，
  /// 单站失败/超时不拖垮整体；每站最多取 20 条。
  Future<List<CmsSearchHit>> searchTvBoxCms(String term) async {
    final keyword = term.trim();
    if (keyword.isEmpty) return const [];
    final targets = <(SourceRecord, TvSite)>[
      for (final source in sources)
        if (source.enabled &&
            (source.type == SourceType.tvbox ||
                source.type == SourceType.pasteConfig))
          for (final site in sitesOf(source))
            if (site.searchable &&
                siteKindOf(site).canBrowse &&
                isSiteEnabled(source, site))
              (source, site),
    ];
    final results = await Future.wait([
      for (final (source, site) in targets)
        () async {
          try {
            final page = await cmsClientFor(
              source,
              site,
            ).search(keyword).timeout(const Duration(seconds: 15));
            return [
              for (final item in page.items.take(20))
                CmsSearchHit(source, site, item),
            ];
          } catch (_) {
            return const <CmsSearchHit>[];
          }
        }(),
    ]);
    return [for (final list in results) ...list];
  }

  /// 配置自带 spider jar 说明（Android 字节码，iOS 不能运行）。
  String spiderNoteOf(SourceRecord source) {
    final spider = '${source.config['spider'] ?? ''}'.trim();
    if (spider.isEmpty) return '';
    return '这份配置带 spider jar（Android 字节码），iOS 不能运行；'
        '依赖 jar 的站点已标注，CMS / JS 版站点不受影响。';
  }
}
