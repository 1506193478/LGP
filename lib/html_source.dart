/// HTML 网页源 / window.fm 桥的纯 Dart 协议层。
///
/// 网页在原生 WKWebView 沙箱（nonPersistent 数据存储）里打开；
/// 注入脚本做三件事：
/// 1. 提供 `window.fm` 桥：网页应用调用 fm.play / fm.openVideo 等
///    把播放请求发回原生，Dart 侧归一为统一 PlayRequest；
/// 2. 嗅探：hook fetch / XMLHttpRequest / <video> src 赋值 /
///    PerformanceObserver，收集 m3u8/mp4 等直链回传；
/// 3. 原生导航拦截也会回传候选直链（见 WebViewPlugin.swift）。
/// 本文件全部可单测，不依赖平台。
library;

import 'dart:convert';

import 'play_request.dart';

/// 一条嗅探到的可播直链。
class SniffedStream {
  const SniffedStream({
    required this.url,
    this.title = '',
    this.headers = const {},
    this.from = 'sniff',
    this.pageUrl = '',
  });

  final String url;
  final String title;
  final Map<String, String> headers;

  /// 来源：window.fm / sniff（JS 嗅探）/ navigation（原生拦截）。
  final String from;
  final String pageUrl;

  StreamKind get kind => detectStreamKind(url);

  String get displayTitle {
    if (title.isNotEmpty) return title;
    final seg = Uri.tryParse(url)?.pathSegments.lastOrNull ?? '';
    return seg.isEmpty ? url : Uri.decodeComponent(seg);
  }

  PlayRequest toPlayRequest({
    required String sourceId,
    String fallbackTitle = '',
    Duration startPosition = Duration.zero,
  }) {
    final merged = <String, String>{
      if (pageUrl.isNotEmpty) 'Referer': pageUrl,
      ...headers,
    };
    return PlayRequest.direct(
      url,
      headers: merged,
      title: title.isNotEmpty ? title : fallbackTitle,
      episodeName: kind.label,
      sourceId: sourceId,
      vodId: url,
      startPosition: startPosition,
    );
  }

  Map<String, dynamic> toJson() => {
    'url': url,
    'title': title,
    'headers': headers,
    'from': from,
    'pageUrl': pageUrl,
  };

  factory SniffedStream.fromJson(Map<String, dynamic> j) => SniffedStream(
    url: '${j['url'] ?? ''}',
    title: '${j['title'] ?? ''}',
    headers: (j['headers'] as Map? ?? const {}).map(
      (k, v) => MapEntry('$k', '$v'),
    ),
    from: '${j['from'] ?? 'sniff'}',
    pageUrl: '${j['pageUrl'] ?? ''}',
  );
}

const _playableExts = {
  'm3u8',
  'mp4',
  'mov',
  'm4v',
  'mkv',
  'ts',
  'm2ts',
  'flv',
  'webm',
  'mpd',
  'mp3',
  'flac',
  'aac',
  'm4a',
};

/// 是否像可直接播放的媒体直链（扩展名在路径里，容忍查询串）。
bool isPlayableMediaUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return false;
  }
  final path = uri.path.toLowerCase();
  final dot = path.lastIndexOf('.');
  if (dot < 0) return false;
  return _playableExts.contains(path.substring(dot + 1));
}

/// 从任意文本（HTML/JS/JSON）里抽媒体直链，处理 \/ 转义与 &amp;。
List<String> extractMediaUrls(String text) {
  final unescaped = text
      .replaceAll(r'\/', '/')
      .replaceAll('&amp;', '&')
      .replaceAll(r'\u0026', '&');
  final re = RegExp(
    r'''https?://[^\s"'<>\\)\]]+?\.(?:m3u8|mp4|mov|m4v|mkv|ts|m2ts|flv|webm|mpd)(?:\?[^\s"'<>\\)\]]*)?''',
    caseSensitive: false,
  );
  final seen = <String>{};
  final out = <String>[];
  for (final m in re.allMatches(unescaped)) {
    var url = m.group(0)!;
    // 去掉尾部标点。
    url = url.replaceAll(RegExp(r'[.,;]+$'), '');
    if (seen.add(url)) out.add(url);
  }
  return out;
}

Map<String, String> _stringMap(Object? raw) {
  if (raw is! Map) return const {};
  return {
    for (final e in raw.entries)
      if ('${e.value}'.isNotEmpty) '${e.key}': '${e.value}',
  };
}

/// 解析 window.fm 桥回传的载荷，归一为嗅探流列表。
///
/// 兼容常见形态（不同网页应用写法不一）：
/// - 字符串直链 / JSON 字符串
/// - {url|playUrl|src|videoUrl|m3u8, title|name, headers, referer}
/// - {list|episodes|urls: [...]} 选集数组，元素为字符串或对象
/// - 数组（同上）
/// 非媒体直链（如网页地址）不收，返回空，避免假装能播。
List<SniffedStream> parseFmPayload(Object? payload, {String pageUrl = ''}) {
  Object? data = payload;
  if (data is String) {
    final t = data.trim();
    if (t.startsWith('{') || t.startsWith('[')) {
      try {
        data = jsonDecode(t);
      } catch (_) {
        data = t;
      }
    } else {
      data = t;
    }
  }
  final out = <SniffedStream>[];
  void addOne(Object? item, {String titleHint = ''}) {
    if (item is String) {
      final url = item.trim().replaceAll('&amp;', '&');
      if (isPlayableMediaUrl(url)) {
        out.add(
          SniffedStream(
            url: url,
            title: titleHint,
            from: 'window.fm',
            pageUrl: pageUrl,
          ),
        );
      } else {
        // 字符串里可能埋着直链（如整段 HTML/JSON 文本）。
        for (final u in extractMediaUrls(url)) {
          out.add(
            SniffedStream(
              url: u,
              title: titleHint,
              from: 'window.fm',
              pageUrl: pageUrl,
            ),
          );
        }
      }
      return;
    }
    if (item is Map) {
      final j = item.cast<String, dynamic>();
      final title = '${j['title'] ?? j['name'] ?? j['episode'] ?? titleHint}';
      final headers = <String, String>{
        ..._stringMap(j['headers'] ?? j['header']),
        if ('${j['referer'] ?? j['Referer'] ?? ''}'.isNotEmpty)
          'Referer': '${j['referer'] ?? j['Referer']}',
        if ('${j['userAgent'] ?? j['ua'] ?? ''}'.isNotEmpty)
          'User-Agent': '${j['userAgent'] ?? j['ua']}',
      };
      final url =
          '${j['url'] ?? j['playUrl'] ?? j['src'] ?? j['videoUrl'] ?? j['m3u8'] ?? j['link'] ?? ''}'
              .trim().replaceAll('&amp;', '&');
      if (url.isNotEmpty && isPlayableMediaUrl(url)) {
        out.add(
          SniffedStream(
            url: url,
            title: title,
            headers: headers,
            from: 'window.fm',
            pageUrl: pageUrl,
          ),
        );
      }
      for (final key in const ['list', 'episodes', 'urls', 'items', 'data']) {
        final v = j[key];
        if (v is List) {
          for (final e in v) {
            addOne(e, titleHint: title);
          }
        } else if (v is Map || v is String) {
          addOne(v, titleHint: title);
        }
      }
    }
  }

  if (data is List) {
    for (final e in data) {
      addOne(e);
    }
  } else {
    addOne(data);
  }
  return dedupeSniffed(out);
}

/// 按 URL 去重，保留信息更全（有标题/请求头）的那条。
List<SniffedStream> dedupeSniffed(List<SniffedStream> streams) {
  final byUrl = <String, SniffedStream>{};
  for (final s in streams) {
    if (s.url.isEmpty) continue;
    final old = byUrl[s.url];
    if (old == null ||
        (old.title.isEmpty && s.title.isNotEmpty) ||
        (old.headers.isEmpty && s.headers.isNotEmpty)) {
      byUrl[s.url] = s;
    }
  }
  return byUrl.values.toList();
}

/// 网页源配置（存 SourceRecord.config，地址存 location）。
class HtmlSourceConfig {
  const HtmlSourceConfig({
    this.url = '',
    this.userAgent = '',
    this.allowSniff = true,
    this.isLocalFile = false,
  });

  final String url;
  final String userAgent;
  final bool allowSniff;

  /// 本地 .html 文件导入（location 为文件路径）。
  final bool isLocalFile;

  Map<String, dynamic> toJson() => {
    'url': url,
    'userAgent': userAgent,
    'allowSniff': allowSniff,
    'isLocalFile': isLocalFile,
  };

  factory HtmlSourceConfig.fromJson(Map<String, dynamic> j) => HtmlSourceConfig(
    url: '${j['url'] ?? ''}',
    userAgent: '${j['userAgent'] ?? ''}',
    allowSniff: (j['allowSniff'] ?? true) as bool,
    isLocalFile: (j['isLocalFile'] ?? false) as bool,
  );

  /// 规范化用户填的网页地址：无协议补 https。
  static String normalizeUrl(String input) {
    var t = input.trim();
    if (t.isEmpty) return '';
    if (!t.contains('://')) t = 'https://$t';
    return t;
  }
}

/// 注入 WKWebView 的脚本：window.fm 桥 + 媒体嗅探。
/// 通过 webkit.messageHandlers.fm / .sniff 回传 JSON 字符串。
/// 沙箱说明：脚本只在页面上下文运行，拿不到 App 数据；
/// 页面数据存储为 nonPersistent，关掉即清。
const fmBridgeScript = r'''
(function(){
  if (window.__fmBridgeInstalled) return;
  window.__fmBridgeInstalled = true;
  function post(name, payload){
    try {
      var s = (typeof payload === 'string') ? payload : JSON.stringify(payload);
      window.webkit.messageHandlers[name].postMessage(s);
    } catch(e) {}
  }
  function play(payload){ post('fm', payload); return true; }
  var fm = {
    play: play,
    openVideo: play,
    playVideo: play,
    open: play,
    // 部分网页应用约定：fm.req(url, headers) 请求原生带头拉取，
    // 这里把直链同样收集为可播候选，不假装已代理请求。
    req: function(url, headers){ post('fm', {url: url, headers: headers || {}}); },
    sniff: function(url){ post('sniff', {url: url}); },
    log: function(msg){ post('fmLog', String(msg)); },
    version: '1.0',
    platform: 'ios'
  };
  window.fm = fm;
  window.FM = fm;

  var seen = {};
  var mediaRe = /\.(m3u8|mp4|mov|m4v|mkv|ts|m2ts|flv|webm|mpd)(\?|$)/i;
  function report(url){
    try {
      if (!url || typeof url !== 'string') return;
      var abs = new URL(url, location.href).href;
      if (!mediaRe.test(abs)) return;
      if (seen[abs]) return;
      seen[abs] = 1;
      post('sniff', {url: abs, title: document.title || ''});
    } catch(e) {}
  }
  // fetch
  if (window.fetch) {
    var origFetch = window.fetch;
    window.fetch = function(input, init){
      try { report(typeof input === 'string' ? input : (input && input.url)); } catch(e){}
      return origFetch.apply(this, arguments);
    };
  }
  // XHR
  var origOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function(method, url){
    try { report(url); } catch(e){}
    return origOpen.apply(this, arguments);
  };
  // <video>/<source> src
  function scanMedia(){
    try {
      var els = document.querySelectorAll('video, source');
      for (var i = 0; i < els.length; i++) {
        report(els[i].currentSrc || els[i].src);
      }
    } catch(e){}
  }
  try {
    var desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
    if (desc && desc.set) {
      Object.defineProperty(HTMLMediaElement.prototype, 'src', {
        get: desc.get,
        set: function(v){ report(v); return desc.set.call(this, v); }
      });
    }
  } catch(e){}
  document.addEventListener('play', function(e){
    try { report(e.target && (e.target.currentSrc || e.target.src)); } catch(err){}
  }, true);
  if (window.PerformanceObserver) {
    try {
      new PerformanceObserver(function(list){
        list.getEntries().forEach(function(en){ report(en.name); });
      }).observe({entryTypes: ['resource']});
    } catch(e){}
  }
  document.addEventListener('DOMContentLoaded', scanMedia);
  setInterval(scanMedia, 3000);
})();
''';
