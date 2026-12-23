/// WebDAV 挂载客户端（第三批真接）。
/// - PROPFIND Depth 0/1 测连通与列目录，XML 手写解析（命名空间无关）。
/// - 用户名/密码只进安全存储（store 负责），播放请求带 Basic Authorization。
/// - FTP 已自实现接通（ftp.dart）；SFTP 缺 SSH 依赖未接通（ftp_pages 说明）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'media_name.dart';
import 'play_request.dart';

class WebDavCredentials {
  const WebDavCredentials({this.username = '', this.password = ''});
  final String username;
  final String password;

  bool get hasAuth => username.isNotEmpty;
  String get basicAuth =>
      'Basic ${base64Encode(utf8.encode('$username:$password'))}';

  Map<String, dynamic> toJson() => {'username': username, 'password': password};
  factory WebDavCredentials.fromJson(Map<String, dynamic> j) =>
      WebDavCredentials(
        username: '${j['username'] ?? ''}',
        password: '${j['password'] ?? ''}',
      );
}

/// WebDAV 地址：主机 + 挂载路径 + HTTPS + 端口可空。
class WebDavAddress {
  const WebDavAddress({
    required this.host,
    this.path = '/',
    this.https = true,
    this.port,
  });
  final String host;
  final String path;
  final bool https;
  final int? port;

  String get scheme => https ? 'https' : 'http';

  String get baseUrl {
    var p = path.trim();
    if (p.isEmpty) p = '/';
    if (!p.startsWith('/')) p = '/$p';
    if (!p.endsWith('/')) p = '$p/';
    final portPart = port == null ? '' : ':$port';
    return '$scheme://$host$portPart$p';
  }

  String get display => baseUrl;

  Map<String, dynamic> toJson() => {
    'host': host,
    'path': path,
    'https': https,
    'port': port,
  };
  factory WebDavAddress.fromJson(Map<String, dynamic> j) => WebDavAddress(
    host: '${j['host'] ?? ''}',
    path: '${j['path'] ?? '/'}',
    https: (j['https'] ?? true) as bool,
    port: (j['port'] as num?)?.toInt(),
  );

  static WebDavAddress parse(
    String input, {
    String path = '',
    bool? https,
    int? port,
  }) {
    var text = input.trim();
    if (text.isEmpty) {
      return WebDavAddress(
        host: '',
        path: path.isEmpty ? '/' : path,
        https: https ?? true,
        port: port,
      );
    }
    if (!text.contains('://')) {
      text = '${(https ?? true) ? 'https' : 'http'}://$text';
    }
    final uri = Uri.parse(text);
    return WebDavAddress(
      host: uri.host,
      path: path.trim().isNotEmpty
          ? path.trim()
          : (uri.path.isEmpty ? '/' : Uri.decodeComponent(uri.path)),
      https: https ?? (uri.scheme == 'https'),
      port: port ?? (uri.hasPort ? uri.port : null),
    );
  }
}

enum WebDavErrorKind {
  unreachable,
  unauthorized,
  forbidden,
  notFound,
  notWebDav,
  certificate,
  timeout,
  server,
  unknown,
}

class WebDavException implements Exception {
  const WebDavException(this.kind, this.message, {this.statusCode});
  final WebDavErrorKind kind;
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

WebDavException webDavStatusError(int code) => switch (code) {
  401 => const WebDavException(
    WebDavErrorKind.unauthorized,
    'WebDAV 账号或密码不对（401），检查用户名密码；有些服务要用应用专用密码',
    statusCode: 401,
  ),
  403 => const WebDavException(
    WebDavErrorKind.forbidden,
    'WebDAV 拒绝访问（403）：账号没有这个目录的权限，或服务器限制了当前网络',
    statusCode: 403,
  ),
  404 => const WebDavException(
    WebDavErrorKind.notFound,
    'WebDAV 路径不存在（404）：检查挂载路径拼写',
    statusCode: 404,
  ),
  405 => const WebDavException(
    WebDavErrorKind.notWebDav,
    '这个地址不是 WebDAV 服务（405）：确认填的是 WebDAV 地址而不是普通网页',
    statusCode: 405,
  ),
  >= 500 => WebDavException(
    WebDavErrorKind.server,
    'WebDAV 服务器内部错误（$code），稍后再试',
    statusCode: code,
  ),
  _ => WebDavException(
    WebDavErrorKind.unknown,
    'WebDAV 响应异常（$code）',
    statusCode: code,
  ),
};

WebDavException mapWebDavError(Object e) {
  if (e is WebDavException) return e;
  if (e is TimeoutException) {
    return const WebDavException(
      WebDavErrorKind.timeout,
      'WebDAV 连接超时：服务器没响应，检查地址、端口和网络',
    );
  }
  if (e is HandshakeException || e is TlsException) {
    return const WebDavException(
      WebDavErrorKind.certificate,
      '证书错误：HTTPS 证书校验没通过。自签证书可在编辑里打开「允许自签证书」（有风险，默认关）',
    );
  }
  if (e is SocketException) {
    return WebDavException(
      WebDavErrorKind.unreachable,
      '连不上 WebDAV 服务器：${e.message}。检查地址/端口，或当前网络是否需要节点',
    );
  }
  if (e is http.ClientException) {
    final msg = e.message;
    if (msg.contains('CERTIFICATE') || msg.contains('Handshake')) {
      return const WebDavException(
        WebDavErrorKind.certificate,
        '证书错误：HTTPS 证书校验没通过。自签证书可在编辑里打开「允许自签证书」（有风险，默认关）',
      );
    }
    return WebDavException(WebDavErrorKind.unreachable, '连不上 WebDAV 服务器：$msg');
  }
  return WebDavException(WebDavErrorKind.unknown, 'WebDAV 出错了：$e');
}

// ---------------- 目录条目 ----------------

const videoExtensions = {
  'mp4',
  'mkv',
  'ts',
  'm2ts',
  'flv',
  'webm',
  'mov',
  'avi',
  'wmv',
  'm4v',
};
const audioExtensions = {'mp3', 'flac', 'aac', 'm4a', 'ogg', 'wav', 'opus'};
const subtitleExtensions = {'srt', 'ass', 'ssa', 'vtt', 'sup'};
const imageExtensions = {'jpg', 'jpeg', 'png', 'webp'};

class WebDavEntry {
  const WebDavEntry({
    required this.name,
    required this.href,
    required this.isCollection,
    this.size = 0,
    this.modified,
    this.contentType = '',
  });

  final String name;

  /// 服务器返回的路径（已 URL 解码），目录以 / 结尾。
  final String href;
  final bool isCollection;
  final int size;
  final DateTime? modified;
  final String contentType;

  String get extension {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i + 1).toLowerCase();
  }

  bool get isVideo => !isCollection && videoExtensions.contains(extension);
  bool get isAudio => !isCollection && audioExtensions.contains(extension);
  bool get isSubtitle =>
      !isCollection && subtitleExtensions.contains(extension);
  bool get isImage => !isCollection && imageExtensions.contains(extension);
  bool get isPlayable => isVideo || isAudio;

  ParsedMediaName get parsed => parseMediaFileName(name);

  String get parentPath {
    var h = href;
    if (h.endsWith('/')) h = h.substring(0, h.length - 1);
    final i = h.lastIndexOf('/');
    return i <= 0 ? '/' : h.substring(0, i + 1);
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'href': href,
    'isCollection': isCollection,
    'size': size,
    'modified': modified?.toIso8601String(),
    'contentType': contentType,
  };
  factory WebDavEntry.fromJson(Map<String, dynamic> j) => WebDavEntry(
    name: '${j['name'] ?? ''}',
    href: '${j['href'] ?? ''}',
    isCollection: (j['isCollection'] ?? false) as bool,
    size: ((j['size'] ?? 0) as num).toInt(),
    modified: DateTime.tryParse('${j['modified'] ?? ''}'),
    contentType: '${j['contentType'] ?? ''}',
  );
}

String _xmlUnescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

String? _tagText(String block, String localName) {
  final re = RegExp(
    '<(?:[A-Za-z0-9_-]+:)?$localName(?:\\s[^>]*)?>([\\s\\S]*?)</(?:[A-Za-z0-9_-]+:)?$localName>',
    caseSensitive: false,
  );
  final m = re.firstMatch(block);
  return m == null ? null : _xmlUnescape(m.group(1)!.trim());
}

/// 解析 PROPFIND multistatus XML。requestPath 为请求目录路径，
/// 返回其子条目（排除目录自身）。命名空间前缀无关。
List<WebDavEntry> parsePropfindXml(String xml, String requestPath) {
  final entries = <WebDavEntry>[];
  final responseRe = RegExp(
    r'<(?:[A-Za-z0-9_-]+:)?response(?:\s[^>]*)?>([\s\S]*?)</(?:[A-Za-z0-9_-]+:)?response>',
    caseSensitive: false,
  );
  String normalizePath(String p) {
    var out = p;
    try {
      out = Uri.decodeComponent(out);
    } catch (_) {}
    if (!out.startsWith('/')) out = '/$out';
    return out;
  }

  final selfPath = normalizePath(requestPath);
  for (final m in responseRe.allMatches(xml)) {
    final block = m.group(1)!;
    final rawHref = _tagText(block, 'href');
    if (rawHref == null || rawHref.isEmpty) continue;
    var href = rawHref;
    // href 可能是完整 URL，取其 path。
    if (href.startsWith('http://') || href.startsWith('https://')) {
      href = Uri.parse(href).path;
    }
    href = normalizePath(href);
    final isCollection = RegExp(
      r'<(?:[A-Za-z0-9_-]+:)?collection\s*/>',
      caseSensitive: false,
    ).hasMatch(block);
    // 排除目录自身（Depth 1 第一条通常是自己）。
    final hrefNoSlash = href.endsWith('/')
        ? href.substring(0, href.length - 1)
        : href;
    final selfNoSlash = selfPath.endsWith('/')
        ? selfPath.substring(0, selfPath.length - 1)
        : selfPath;
    if (hrefNoSlash == selfNoSlash) continue;

    var displayName = _tagText(block, 'displayname') ?? '';
    if (displayName.isEmpty) {
      final trimmed = href.endsWith('/')
          ? href.substring(0, href.length - 1)
          : href;
      displayName = trimmed.split('/').last;
    }
    final sizeText = _tagText(block, 'getcontentlength');
    final modifiedText = _tagText(block, 'getlastmodified');
    entries.add(
      WebDavEntry(
        name: displayName,
        href: isCollection && !href.endsWith('/') ? '$href/' : href,
        isCollection: isCollection,
        size: int.tryParse(sizeText ?? '') ?? 0,
        modified: modifiedText == null
            ? null
            : () {
                try {
                  return HttpDate.parse(modifiedText).toLocal();
                } catch (_) {
                  return DateTime.tryParse(modifiedText);
                }
              }(),
        contentType: _tagText(block, 'getcontenttype') ?? '',
      ),
    );
  }
  return entries;
}

enum WebDavSort { name, size, modified }

List<WebDavEntry> sortWebDavEntries(
  List<WebDavEntry> entries,
  WebDavSort sort, {
  bool ascending = true,
}) {
  final list = [...entries];
  int cmp(WebDavEntry a, WebDavEntry b) {
    // 目录永远在前。
    if (a.isCollection != b.isCollection) return a.isCollection ? -1 : 1;
    final base = switch (sort) {
      WebDavSort.name => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      WebDavSort.size => a.size.compareTo(b.size),
      WebDavSort.modified => (a.modified ?? DateTime(1970)).compareTo(
        b.modified ?? DateTime(1970),
      ),
    };
    return ascending ? base : -base;
  }

  list.sort(cmp);
  return list;
}

/// 同目录外挂字幕匹配：同名（去扩展名）优先，其次同片名+同集数，
/// 再其次同集数且语言标记（chs/cht/简/繁）排序靠前。
List<WebDavEntry> matchSubtitles(
  WebDavEntry video,
  List<WebDavEntry> siblings,
) {
  final subs = siblings.where((e) => e.isSubtitle).toList();
  if (subs.isEmpty) return const [];
  String baseOf(String name) {
    final i = name.lastIndexOf('.');
    return (i < 0 ? name : name.substring(0, i)).toLowerCase();
  }

  final videoBase = baseOf(video.name);
  final vp = video.parsed;
  int score(WebDavEntry sub) {
    final sb = baseOf(sub.name);
    var s = 0;
    if (sb == videoBase) s += 100;
    if (sb.startsWith(videoBase)) s += 60;
    final sp = sub.parsed;
    if (normalizeTitle(sp.title) == normalizeTitle(vp.title)) {
      s += 30;
    } else if (sb != videoBase && !sb.startsWith(videoBase)) {
      return -100; // 片名对不上，不是这部的字幕
    }
    if (vp.episode != null && sp.episode == vp.episode) s += 30;
    if (vp.episode != null && sp.episode != null && sp.episode != vp.episode) {
      s -= 100;
    }
    final lower = sub.name.toLowerCase();
    if (lower.contains('chs') || lower.contains('简')) s += 5;
    if (lower.contains('cht') || lower.contains('繁')) s += 3;
    return s;
  }

  final scored = [
    for (final sub in subs)
      if (score(sub) > 0) (sub, score(sub)),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  return [for (final e in scored) e.$1];
}

/// 同目录同剧集文件排序（选集）：同 seriesKey 的可播文件按季/集/名称。
List<WebDavEntry> sameSeriesEpisodes(
  WebDavEntry current,
  List<WebDavEntry> siblings,
) {
  final key = current.parsed.seriesKey;
  final list = siblings
      .where((e) => e.isPlayable && e.parsed.seriesKey == key)
      .toList();
  if (list.length <= 1) return [current];
  list.sort((a, b) {
    final pa = a.parsed;
    final pb = b.parsed;
    final bySeason = (pa.season ?? 0).compareTo(pb.season ?? 0);
    if (bySeason != 0) return bySeason;
    final byEp = (pa.episode ?? 0).compareTo(pb.episode ?? 0);
    if (byEp != 0) return byEp;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return list;
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '—';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
}

// ---------------- 客户端 ----------------

const webDavUserAgent =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 LGP/1.0';

class WebDavClient {
  WebDavClient({
    required this.address,
    this.credentials = const WebDavCredentials(),
    this.allowSelfSigned = false,
    http.Client? httpClient,
  }) : injectedHttpClient = httpClient,
       _http = httpClient ?? _defaultClient(allowSelfSigned);

  final http.Client? injectedHttpClient;
  final WebDavAddress address;
  final WebDavCredentials credentials;
  final bool allowSelfSigned;
  final http.Client _http;

  static http.Client _defaultClient(bool allowSelfSigned) {
    if (!allowSelfSigned) return http.Client();
    final inner = HttpClient()
      ..badCertificateCallback = (cert, host, port) => true;
    return IOClient(inner);
  }

  Map<String, String> get _authHeaders => {
    'User-Agent': webDavUserAgent,
    if (credentials.hasAuth) 'Authorization': credentials.basicAuth,
  };

  /// 播放请求头：Basic Authorization + UA，Range 由内核按需发。
  Map<String, String> get playbackHeaders => _authHeaders;

  String get _rootPath {
    final p = Uri.parse(address.baseUrl).path;
    return p.isEmpty ? '/' : p;
  }

  /// 把条目 href 解析成绝对播放/下载地址（逐段编码，保留 /）。
  String resolveUrl(String href) {
    if (href.startsWith('http://') || href.startsWith('https://')) return href;
    final base = Uri.parse(address.baseUrl);
    final path = href.startsWith('/') ? href : '$_rootPath$href';
    final encoded = path
        .split('/')
        .map((seg) => seg.isEmpty ? seg : Uri.encodeComponent(seg))
        .join('/');
    return '${base.scheme}://${base.host}${base.hasPort ? ':${base.port}' : ''}$encoded';
  }

  Future<List<WebDavEntry>> _propfind(String path, int depth) async {
    final url = resolveUrl(path);
    final request = http.Request('PROPFIND', Uri.parse(url))
      ..headers.addAll({
        ..._authHeaders,
        'Depth': '$depth',
        'Content-Type': 'application/xml; charset=utf-8',
        'Accept': 'application/xml, text/xml',
      })
      ..body =
          '<?xml version="1.0" encoding="utf-8"?>'
          '<propfind xmlns="DAV:"><prop>'
          '<displayname/><resourcetype/><getcontentlength/>'
          '<getlastmodified/><getcontenttype/>'
          '</prop></propfind>';
    http.Response resp;
    try {
      final streamed = await _http
          .send(request)
          .timeout(const Duration(seconds: 20));
      resp = await http.Response.fromStream(streamed);
    } catch (e) {
      throw mapWebDavError(e);
    }
    if (resp.statusCode >= 400) throw webDavStatusError(resp.statusCode);
    final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
    if (!body.contains('multistatus') && !body.contains('response')) {
      throw const WebDavException(
        WebDavErrorKind.notWebDav,
        '这个地址返回的不是 WebDAV 目录数据，确认填的是 WebDAV 地址',
      );
    }
    return parsePropfindXml(body, path);
  }

  /// 测试连接：PROPFIND Depth 0 验证可达与凭据，再 Depth 1 数根目录条目。
  Future<int> testConnection() async {
    await _propfind(_rootPath, 0);
    final entries = await _propfind(_rootPath, 1);
    return entries.length;
  }

  /// 列目录（path 为服务器绝对路径，默认挂载根）。
  Future<List<WebDavEntry>> list([String? path]) =>
      _propfind(path ?? _rootPath, 1);

  String get rootPath => _rootPath;

  /// 构造统一播放请求：带 Authorization、同目录字幕、徽章。
  PlayRequest playRequestFor(
    WebDavEntry entry, {
    required String sourceId,
    List<WebDavEntry> siblings = const [],
    String poster = '',
    Duration startPosition = Duration.zero,
  }) {
    final parsed = entry.parsed;
    final subs = matchSubtitles(entry, siblings);
    return PlayRequest.direct(
      resolveUrl(entry.href),
      headers: playbackHeaders,
      title: parsed.title,
      episodeName: parsed.episodeLabel,
      sourceId: sourceId,
      vodId: entry.href,
      poster: poster,
      startPosition: startPosition,
    ).copyWith(
      subtitleUrls: [for (final s in subs) resolveUrl(s.href)],
      badgeText: parsed.badges.join(' · '),
    );
  }
}
