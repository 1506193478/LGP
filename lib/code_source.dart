/// 代码源统一模型与网络桥（B 组：JS / Py / PHP 代码源共用）。
///
/// 三种代码源都归一到 TVBox 风格的 dict 协议：
/// - home:    {class:[{type_id,type_name}], list:[vod...], filters?}
/// - category/search: {list:[vod...], page, pagecount, total}
/// - detail:  {list:[{vod_id,vod_name,vod_pic,vod_content,vod_play_from,
///              vod_play_url, ...}]}
/// - play:    {parse:0/1, url, header:{...}, jx?}
/// vod 字段兼容 vod_id/vod_name/vod_pic/vod_remarks/vod_year，
/// 也兼容 id/name/pic/remarks/year 等简写（见 [normalizeVodList]）。
///
/// 网络桥：JS 的 request()/req()、Py 的 requests/self.fetch、
/// PHP 的 file_get_contents()/curl_* 全部由 Dart 的 http 执行，
/// 代码本身拿不到文件系统与系统权限（沙盒）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'play_request.dart';

class CodeSourceException implements Exception {
  const CodeSourceException(this.message, {this.cause});
  final String message;
  final Object? cause;
  @override
  String toString() => message;
}

class CodeCategory {
  const CodeCategory(this.id, this.name);
  final String id;
  final String name;
  @override
  String toString() => '$id:$name';
}

class CodeHome {
  const CodeHome({this.categories = const [], this.items = const []});
  final List<CodeCategory> categories;
  final List<MediaItem> items;
}

class CodePage {
  const CodePage({
    this.items = const [],
    this.page = 1,
    this.pageCount = 1,
    this.total = 0,
  });
  final List<MediaItem> items;
  final int page;
  final int pageCount;
  final int total;
  bool get hasMore => page < pageCount;
}

/// 详情：条目 + 线路（vod_play_from / vod_play_url 解析后）。
class CodeDetail {
  const CodeDetail({required this.item, this.lines = const []});
  final MediaItem item;
  final List<PlayLine> lines;
}

/// 代码源引擎统一接口。JS/Py/PHP 各自实现，UI 只认这一套。
abstract class CodeSourceEngine {
  String get sourceId;
  String get displayName;

  /// 引擎子集说明（展示给用户，写清不支持什么）。
  String get subsetNote;

  Future<CodeHome> home();
  Future<CodePage> category(String categoryId, {int page = 1});
  Future<CodePage> search(String keyword, {int page = 1});
  Future<CodeDetail> detail(String vodId);

  /// 解析一集的播放地址。episodeUrl 是详情选集串里的原始地址，
  /// flag 是线路名。返回可直接进播放器的 [PlayRequest]；
  /// 网页地址且源未解析时 needsParse=true，不假装能播。
  Future<PlayRequest> play({
    required String flag,
    required String episodeUrl,
    required String title,
    required String episodeName,
    required String vodId,
    String poster = '',
  });

  Future<void> dispose() async {}
}

// ---------------- 网络桥 ----------------

class CodeHttpResponse {
  const CodeHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
    this.finalUrl = '',
  });
  final int statusCode;
  final Map<String, String> headers;
  final String body;
  final String finalUrl;

  Map<String, dynamic> toJson() => {
    'status': statusCode,
    'headers': headers,
    'body': body,
    'url': finalUrl,
  };
}

/// 代码源的网络出口。所有代码源的 HTTP 都经这里，
/// 统一 UA、超时、重定向与错误人话；测试注入 mock client。
class CodeHttpBridge {
  CodeHttpBridge({
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
  }) : _http = httpClient ?? http.Client();

  final http.Client _http;
  final Duration timeout;

  static const defaultUa =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1';

  Future<CodeHttpResponse> request({
    required String url,
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
    Map<String, String>? formData,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw CodeSourceException('代码源请求了无效地址：$url');
    }
    final merged = <String, String>{'User-Agent': defaultUa, ...headers};
    try {
      final req = http.Request(method.toUpperCase(), uri)
        ..headers.addAll(merged)
        ..followRedirects = true
        ..maxRedirects = 5;
      if (formData != null && formData.isNotEmpty) {
        req.bodyFields = formData;
      } else if (body != null) {
        req.body = body;
      }
      final streamed = await _http.send(req).timeout(timeout);
      final resp = await http.Response.fromStream(streamed).timeout(timeout);
      return CodeHttpResponse(
        statusCode: resp.statusCode,
        headers: resp.headers,
        body: utf8.decode(resp.bodyBytes, allowMalformed: true),
        finalUrl: streamed.request?.url.toString() ?? url,
      );
    } on TimeoutException {
      throw CodeSourceException('代码源请求超时：${uri.host}');
    } on SocketException catch (e) {
      throw CodeSourceException('代码源连不上 ${uri.host}：${e.message}');
    } on http.ClientException catch (e) {
      throw CodeSourceException('代码源请求失败：${e.message}');
    }
  }
}

// ---------------- TVBox dict 归一 ----------------

String _str(Object? v) => v == null ? '' : '$v';

int _int(Object? v, int fallback) {
  if (v is num) return v.toInt();
  return int.tryParse(_str(v)) ?? fallback;
}

/// 把引擎返回的任意值（Map / JSON 字符串 / List）归一成 Map。
Map<String, dynamic> asResultMap(Object? raw, String what) {
  Object? value = raw;
  if (value is String) {
    final t = value.trim();
    if (t.isEmpty) return const {};
    try {
      value = jsonDecode(t);
    } on FormatException {
      throw CodeSourceException(
        '$what 返回的不是 JSON：${t.length > 80 ? '${t.substring(0, 80)}…' : t}',
      );
    }
  }
  if (value is List) return {'list': value};
  if (value is Map) return value.cast<String, dynamic>();
  if (value == null) return const {};
  throw CodeSourceException('$what 返回格式不对（${value.runtimeType}）');
}

List<CodeCategory> normalizeCategories(Object? raw) {
  if (raw is! List) return const [];
  final out = <CodeCategory>[];
  for (final e in raw) {
    if (e is Map) {
      final id = _str(e['type_id'] ?? e['id'] ?? e['tid']);
      final name = _str(e['type_name'] ?? e['name'] ?? e['title']);
      if (name.isNotEmpty) out.add(CodeCategory(id.isEmpty ? name : id, name));
    } else if (e != null && '$e'.isNotEmpty) {
      out.add(CodeCategory('$e', '$e'));
    }
  }
  return out;
}

MediaItem normalizeVod(Map<dynamic, dynamic> v, {required String sourceId}) {
  final playUrl = _str(v['vod_play_url'] ?? v['play_url'] ?? v['url']);
  return MediaItem(
    vodId: _str(v['vod_id'] ?? v['id'] ?? v['vodId']),
    title: _str(v['vod_name'] ?? v['name'] ?? v['title']),
    pic: _str(v['vod_pic'] ?? v['pic'] ?? v['poster'] ?? v['cover']),
    playUrl: _str(v['play_url'] ?? ''),
    vodPlayUrl: playUrl,
    content: _str(
      v['vod_content'] ?? v['content'] ?? v['desc'] ?? v['description'],
    ),
    typeName: _str(v['type_name'] ?? v['type'] ?? ''),
    year: _str(v['vod_year'] ?? v['year'] ?? ''),
    remarks: _str(v['vod_remarks'] ?? v['remarks'] ?? v['note'] ?? ''),
    sourceId: sourceId,
  );
}

List<MediaItem> normalizeVodList(Object? raw, {required String sourceId}) {
  if (raw is! List) return const [];
  return [
    for (final e in raw)
      if (e is Map) normalizeVod(e, sourceId: sourceId),
  ].where((e) => e.title.isNotEmpty).toList();
}

CodeHome normalizeHome(Object? raw, {required String sourceId}) {
  final map = asResultMap(raw, 'home');
  return CodeHome(
    categories: normalizeCategories(map['class'] ?? map['categories']),
    items: normalizeVodList(map['list'], sourceId: sourceId),
  );
}

CodePage normalizePage(Object? raw, {required String sourceId, int page = 1}) {
  final map = asResultMap(raw, '列表');
  final items = normalizeVodList(map['list'], sourceId: sourceId);
  final pageCount = _int(
    map['pagecount'] ?? map['pageCount'],
    items.isEmpty ? page : page + 1,
  );
  return CodePage(
    items: items,
    page: _int(map['page'], page),
    pageCount: pageCount < page ? page : pageCount,
    total: _int(map['total'], items.length),
  );
}

CodeDetail normalizeDetail(
  Object? raw, {
  required String sourceId,
  String fallbackId = '',
}) {
  final map = asResultMap(raw, 'detail');
  final list = map['list'];
  Map<dynamic, dynamic> vod;
  if (list is List && list.isNotEmpty && list.first is Map) {
    vod = list.first as Map;
  } else if (map.containsKey('vod_name') || map.containsKey('vod_play_url')) {
    vod = map;
  } else {
    throw const CodeSourceException('detail 没有返回条目（list 为空）');
  }
  final item = normalizeVod(vod, sourceId: sourceId);
  final playFrom = _str(vod['vod_play_from'] ?? vod['play_from']);
  final lines = parsePlayLines(item.vodPlayUrl, lineNames: playFrom);
  return CodeDetail(
    item: item.vodId.isEmpty && fallbackId.isNotEmpty
        ? MediaItem(
            vodId: fallbackId,
            title: item.title,
            pic: item.pic,
            playUrl: item.playUrl,
            vodPlayUrl: item.vodPlayUrl,
            content: item.content,
            typeName: item.typeName,
            year: item.year,
            remarks: item.remarks,
            sourceId: sourceId,
          )
        : item,
    lines: lines,
  );
}

/// play 结果归一：{parse,url,header} / 纯字符串 / {url,headers}。
PlayRequest normalizePlay(
  Object? raw, {
  required String sourceId,
  required String title,
  required String episodeName,
  required String vodId,
  String poster = '',
  String fallbackUrl = '',
}) {
  var url = fallbackUrl;
  var headers = <String, String>{};
  var parse = false;
  if (raw is String && raw.trim().isNotEmpty) {
    url = raw.trim();
  } else if (raw is Map) {
    final map = raw.cast<String, dynamic>();
    url = _str(map['url'] ?? map['playUrl'] ?? fallbackUrl);
    parse = map['parse'] == 1 || map['parse'] == true || map['parse'] == '1';
    final header = map['header'] ?? map['headers'];
    if (header is Map) {
      headers = {for (final e in header.entries) '${e.key}': '${e.value}'};
    } else if (header is String && header.trim().startsWith('{')) {
      try {
        final decoded = jsonDecode(header);
        if (decoded is Map) {
          headers = {for (final e in decoded.entries) '${e.key}': '${e.value}'};
        }
      } catch (_) {}
    }
  }
  if (url.isEmpty) {
    throw const CodeSourceException('play 没有返回播放地址');
  }
  final request = PlayRequest.direct(
    url,
    headers: headers,
    title: title,
    episodeName: episodeName,
    sourceId: sourceId,
    vodId: vodId,
    poster: poster,
  );
  if (parse && !request.needsParse) {
    // 源说还要解析（parse=1）但地址像直链：按直链尝试，失败有兜底面板。
    return request;
  }
  if (parse && request.needsParse) {
    return PlayRequest(
      url: request.url,
      headers: request.headers,
      title: title,
      episodeName: episodeName,
      sourceId: sourceId,
      vodId: vodId,
      poster: poster,
      kind: request.kind,
      needsParse: true,
      parseNote: '该源返回 parse=1 的网页地址，需要解析器嗅探真实流（待接解析层）',
    );
  }
  return request;
}
