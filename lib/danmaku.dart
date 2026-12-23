/// 弹幕三类源真接（D 组）：
/// - LogVar（danmu_api 自部署）：填地址（可含 /{TOKEN} 前缀），
///   `GET /api/v2/search/anime?keyword=` 搜索 → `GET /api/v2/bangumi/{id}`
///   取分集 → 按片名+集数匹配 → `GET /api/v2/comment/{episodeId}?format=json`
///   拉弹幕；也支持 `POST /api/v2/match` 自动匹配。
/// - 弹弹play 开放平台：appId/appSecret（secret 只进 Keychain），
///   签名 `X-Signature = base64(sha256(appId + timestamp + path + appSecret))`，
///   头 X-AppId/X-Timestamp/X-Signature；search/bangumi/comment/match 同上。
/// - 本机 JS 插件：保存插件代码，协议层见 [DanmakuJsPlugin]；执行走
///   [JsSandboxRunner] 接口（B 组 JS 沙盒合并后注入实现），未合并前用
///   [UnavailableJsSandbox] 明确报错，绝不假装执行成功。
///
/// 弹幕 XML（B 站 8 字段 p 属性）与 JSON（弹弹play p/m、DPlayer data 数组）
/// 解析纯 Dart 可单测。凭据不进日志、不进 settings.json。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'media_name.dart' show normalizeTitle;

// ---------------- 模型 ----------------

enum DanmakuKind { scroll, top, bottom, reverse, other }

class DanmakuComment {
  const DanmakuComment({
    required this.timeSec,
    required this.text,
    this.mode = 1,
    this.colorRgb = 0xFFFFFF,
    this.source = '',
  });

  /// 出现时间（秒，相对视频起点）。
  final double timeSec;
  final String text;

  /// B 站/弹弹play 模式：1 滚动，4 底部，5 顶部，6 逆向，7 高级，8 代码。
  final int mode;

  /// 0xRRGGBB。
  final int colorRgb;
  final String source;

  DanmakuKind get kind => switch (mode) {
    4 => DanmakuKind.bottom,
    5 => DanmakuKind.top,
    6 => DanmakuKind.reverse,
    1 => DanmakuKind.scroll,
    _ => DanmakuKind.other,
  };

  Map<String, dynamic> toJson() => {
    't': timeSec,
    'm': text,
    'mode': mode,
    'c': colorRgb,
  };

  @override
  String toString() =>
      'Danmaku(${timeSec.toStringAsFixed(1)}s mode=$mode $text)';
}

class DanmakuException implements Exception {
  const DanmakuException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 一个弹幕源配置（存 settings.danmakuSources 的 map 归一后）。
/// type: logvar / dandanplay / plugin。
/// - logvar: address = API 地址（可含 token 前缀，如 https://host/TOKEN）
/// - dandanplay: address = appId，appSecret 只进 Keychain（key 为 danmaku_ 加源 id）
/// - plugin: code = JS 插件代码，address = 可选来源说明/地址
class DanmakuSourceConfig {
  const DanmakuSourceConfig({
    required this.id,
    required this.type,
    required this.name,
    this.address = '',
    this.code = '',
    this.enabled = true,
  });

  final String id;
  final String type;
  final String name;
  final String address;
  final String code;
  final bool enabled;

  String get secretKey => 'danmaku_$id';

  factory DanmakuSourceConfig.fromMap(Map<String, dynamic> m) =>
      DanmakuSourceConfig(
        id: '${m['id'] ?? ''}',
        type: '${m['type'] ?? 'logvar'}',
        name: '${m['name'] ?? '弹幕源'}',
        address: '${m['address'] ?? ''}',
        code: '${m['code'] ?? ''}',
        enabled: m['enabled'] != false,
      );

  Map<String, dynamic> toMap() => {
    'id': id,
    'type': type,
    'name': name,
    'address': address,
    if (code.isNotEmpty) 'code': code,
    'enabled': enabled,
  };
}

/// 搜索到的一部番/剧（LogVar 与弹弹play 归一）。
class DanmakuAnime {
  const DanmakuAnime({
    required this.animeId,
    required this.title,
    this.type = '',
    this.episodeCount = 0,
    this.imageUrl = '',
  });
  final int animeId;
  final String title;
  final String type;
  final int episodeCount;
  final String imageUrl;
}

class DanmakuEpisode {
  const DanmakuEpisode({
    required this.episodeId,
    required this.title,
    this.episodeNumber = '',
  });
  final int episodeId;
  final String title;

  /// 短集数标识（弹弹play episodeNumber，如 "1"、"S1"）。
  final String episodeNumber;
}

class DanmakuMatchResult {
  const DanmakuMatchResult({
    required this.animeTitle,
    required this.episodeTitle,
    required this.episodeId,
    required this.comments,
    this.sourceName = '',
  });
  final String animeTitle;
  final String episodeTitle;
  final int episodeId;
  final List<DanmakuComment> comments;
  final String sourceName;
}

// ---------------- 集数提取 ----------------

const _cnDigits = {
  '零': 0,
  '一': 1,
  '二': 2,
  '两': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
};

int? _cnNumber(String s) {
  if (s.isEmpty) return null;
  if (s == '十') return 10;
  final ten = s.indexOf('十');
  if (ten >= 0) {
    final tens = ten == 0 ? 1 : _cnDigits[s[ten - 1]];
    final ones = ten == s.length - 1 ? 0 : _cnDigits[s[ten + 1]];
    if (tens == null || ones == null) return null;
    return tens * 10 + ones;
  }
  if (s.length == 1) return _cnDigits[s];
  // 一百零五 之类简单处理百位。
  final hundred = s.indexOf('百');
  if (hundred > 0) {
    final h = _cnDigits[s[hundred - 1]];
    if (h == null) return null;
    final rest = s.substring(hundred + 1).replaceAll('零', '');
    return h * 100 + (rest.isEmpty ? 0 : (_cnNumber(rest) ?? 0));
  }
  return null;
}

/// 从集名提取集数：第12集 / 第十二话 / EP12 / S01E12 / 12 / E12。
/// 提不到返回 null（调用方可用选集下标+1 兜底）。
int? extractEpisodeNumber(String episodeName) {
  final s = episodeName.trim();
  if (s.isEmpty) return null;
  var m = RegExp(r'[Ss]\d{1,2}[Ee](\d{1,4})').firstMatch(s);
  if (m != null) return int.parse(m.group(1)!);
  m = RegExp(r'第\s*(\d{1,4})\s*[集话話期回]').firstMatch(s);
  if (m != null) return int.parse(m.group(1)!);
  m = RegExp(r'第\s*([零一二两三四五六七八九十百]+)\s*[集话話期回]').firstMatch(s);
  if (m != null) return _cnNumber(m.group(1)!);
  m = RegExp(r'(?:EP|Ep|ep|E)\.?\s*(\d{1,4})\b').firstMatch(s);
  if (m != null) return int.parse(m.group(1)!);
  m = RegExp(r'^(\d{1,4})$').firstMatch(s);
  if (m != null) return int.parse(m.group(1)!);
  m = RegExp(r'(\d{1,4})\s*[集话話]$').firstMatch(s);
  if (m != null) return int.parse(m.group(1)!);
  return null;
}

/// 在分集列表里按集数挑一集：先 episodeNumber 精确，再标题提取，
/// 再下标（episode-1），都没有返回 null。
DanmakuEpisode? pickEpisode(List<DanmakuEpisode> episodes, int? episode) {
  if (episodes.isEmpty) return null;
  if (episode == null) return episodes.first;
  for (final e in episodes) {
    if (int.tryParse(e.episodeNumber.trim()) == episode) return e;
  }
  for (final e in episodes) {
    if (extractEpisodeNumber(e.title) == episode) return e;
  }
  if (episode >= 1 && episode <= episodes.length) {
    return episodes[episode - 1];
  }
  return null;
}

/// 搜索结果里挑最像的一部：归一标题完全一致 > 包含 > 第一部。
DanmakuAnime? pickAnime(List<DanmakuAnime> animes, String title) {
  if (animes.isEmpty) return null;
  final want = normalizeTitle(title);
  for (final a in animes) {
    if (normalizeTitle(a.title) == want) return a;
  }
  for (final a in animes) {
    final t = normalizeTitle(a.title);
    if (t.contains(want) || want.contains(t)) return a;
  }
  return animes.first;
}

// ---------------- XML / JSON 解析 ----------------

String _xmlUnescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAllMapped(
      RegExp(r'&#(\d+);'),
      (m) => String.fromCharCode(int.parse(m.group(1)!)),
    )
    .replaceAllMapped(
      RegExp(r'&#x([0-9a-fA-F]+);'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    )
    .replaceAll('&amp;', '&');

/// B 站弹幕 XML：`<d p="time,mode,size,color,timestamp,pool,uid,rowid">文本</d>`。
List<DanmakuComment> parseDanmakuXml(String xml, {String source = ''}) {
  final out = <DanmakuComment>[];
  final re = RegExp(r'<d\s+p="([^"]*)"[^>]*>(.*?)</d>', dotAll: true);
  for (final m in re.allMatches(xml)) {
    final parts = m.group(1)!.split(',');
    if (parts.length < 4) continue;
    final time = double.tryParse(parts[0].trim());
    final mode = int.tryParse(parts[1].trim()) ?? 1;
    final color = int.tryParse(parts[3].trim()) ?? 0xFFFFFF;
    var text = m.group(2)!;
    final cdata = RegExp(
      r'<!\[CDATA\[(.*?)\]\]>',
      dotAll: true,
    ).firstMatch(text);
    text = cdata != null ? cdata.group(1)! : _xmlUnescape(text);
    text = text.trim();
    if (time == null || text.isEmpty) continue;
    out.add(
      DanmakuComment(
        timeSec: time,
        text: text,
        mode: mode,
        colorRgb: color & 0xFFFFFF,
        source: source,
      ),
    );
  }
  out.sort((a, b) => a.timeSec.compareTo(b.timeSec));
  return out;
}

/// 弹弹play/LogVar JSON：`{count, comments:[{cid, p:"time,mode,color,uid", m}]}`；
/// 也兼容 DPlayer `{data:[[time,mode,color,author,text],...]}` 与
/// 通用数组 `[{time,text,mode,color}]`。
List<DanmakuComment> parseDanmakuJson(Object? decoded, {String source = ''}) {
  final out = <DanmakuComment>[];
  void addP(String p, String text) {
    final parts = p.split(',');
    if (parts.isEmpty) return;
    final time = double.tryParse(parts[0].trim());
    if (time == null || text.trim().isEmpty) return;
    out.add(
      DanmakuComment(
        timeSec: time,
        text: text.trim(),
        mode: parts.length > 1 ? (int.tryParse(parts[1].trim()) ?? 1) : 1,
        colorRgb: parts.length > 2
            ? ((int.tryParse(parts[2].trim()) ?? 0xFFFFFF) & 0xFFFFFF)
            : 0xFFFFFF,
        source: source,
      ),
    );
  }

  void walkList(List<dynamic> list) {
    for (final e in list) {
      if (e is Map) {
        final m = e.cast<String, dynamic>();
        if (m['p'] is String && m['m'] != null) {
          addP('${m['p']}', '${m['m']}');
        } else if (m['text'] != null || m['content'] != null) {
          final time = ((m['time'] ?? m['t'] ?? 0) as num).toDouble();
          final text = '${m['text'] ?? m['content']}'.trim();
          if (text.isEmpty) continue;
          out.add(
            DanmakuComment(
              timeSec: time,
              text: text,
              mode: ((m['mode'] ?? m['type'] ?? 1) as num).toInt(),
              colorRgb: (((m['color'] ?? 0xFFFFFF) as num).toInt()) & 0xFFFFFF,
              source: source,
            ),
          );
        }
      } else if (e is List && e.length >= 5) {
        // DPlayer: [time, type(0右/1上/2下), color, author, text]
        final time = (e[0] as num).toDouble();
        final type = (e[1] as num).toInt();
        final text = '${e[4]}'.trim();
        if (text.isEmpty) continue;
        out.add(
          DanmakuComment(
            timeSec: time,
            text: text,
            mode: switch (type) {
              1 => 5,
              2 => 4,
              _ => 1,
            },
            colorRgb: ((e[2] as num).toInt()) & 0xFFFFFF,
            source: source,
          ),
        );
      }
    }
  }

  if (decoded is Map) {
    final m = decoded.cast<String, dynamic>();
    if (m['comments'] is List) walkList(m['comments'] as List);
    if (m['data'] is List) walkList(m['data'] as List);
  } else if (decoded is List) {
    walkList(decoded);
  }
  out.sort((a, b) => a.timeSec.compareTo(b.timeSec));
  return out;
}

/// 按内容嗅探 XML / JSON 解析。
List<DanmakuComment> parseDanmakuAuto(String body, {String source = ''}) {
  final t = body.trimLeft();
  if (t.startsWith('<')) return parseDanmakuXml(body, source: source);
  return parseDanmakuJson(jsonDecode(body), source: source);
}

// ---------------- SHA-256（纯 Dart，避免新增依赖） ----------------

const _shaK = <int>[
  0x428a2f98,
  0x71374491,
  0xb5c0fbcf,
  0xe9b5dba5,
  0x3956c25b,
  0x59f111f1,
  0x923f82a4,
  0xab1c5ed5,
  0xd807aa98,
  0x12835b01,
  0x243185be,
  0x550c7dc3,
  0x72be5d74,
  0x80deb1fe,
  0x9bdc06a7,
  0xc19bf174,
  0xe49b69c1,
  0xefbe4786,
  0x0fc19dc6,
  0x240ca1cc,
  0x2de92c6f,
  0x4a7484aa,
  0x5cb0a9dc,
  0x76f988da,
  0x983e5152,
  0xa831c66d,
  0xb00327c8,
  0xbf597fc7,
  0xc6e00bf3,
  0xd5a79147,
  0x06ca6351,
  0x14292967,
  0x27b70a85,
  0x2e1b2138,
  0x4d2c6dfc,
  0x53380d13,
  0x650a7354,
  0x766a0abb,
  0x81c2c92e,
  0x92722c85,
  0xa2bfe8a1,
  0xa81a664b,
  0xc24b8b70,
  0xc76c51a3,
  0xd192e819,
  0xd6990624,
  0xf40e3585,
  0x106aa070,
  0x19a4c116,
  0x1e376c08,
  0x2748774c,
  0x34b0bcb5,
  0x391c0cb3,
  0x4ed8aa4a,
  0x5b9cca4f,
  0x682e6ff3,
  0x748f82ee,
  0x78a5636f,
  0x84c87814,
  0x8cc70208,
  0x90befffa,
  0xa4506ceb,
  0xbef9a3f7,
  0xc67178f2,
];

List<int> sha256Bytes(List<int> input) {
  const mask = 0xFFFFFFFF;
  int rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & mask;
  final h = <int>[
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ];
  final data = List<int>.from(input);
  final bitLen = input.length * 8;
  data.add(0x80);
  while (data.length % 64 != 56) {
    data.add(0);
  }
  for (var i = 7; i >= 0; i--) {
    data.add((bitLen >> (8 * i)) & 0xFF);
  }
  final w = List<int>.filled(64, 0);
  for (var chunk = 0; chunk < data.length; chunk += 64) {
    for (var i = 0; i < 16; i++) {
      final o = chunk + i * 4;
      w[i] =
          (data[o] << 24) |
          (data[o + 1] << 16) |
          (data[o + 2] << 8) |
          data[o + 3];
    }
    for (var i = 16; i < 64; i++) {
      final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & mask;
    }
    var [a, b, c, d, e, f, g, hh] = h;
    for (var i = 0; i < 64; i++) {
      final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final ch = (e & f) ^ ((~e & mask) & g);
      final t1 = (hh + s1 + ch + _shaK[i] + w[i]) & mask;
      final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (s0 + maj) & mask;
      hh = g;
      g = f;
      f = e;
      e = (d + t1) & mask;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & mask;
    }
    h[0] = (h[0] + a) & mask;
    h[1] = (h[1] + b) & mask;
    h[2] = (h[2] + c) & mask;
    h[3] = (h[3] + d) & mask;
    h[4] = (h[4] + e) & mask;
    h[5] = (h[5] + f) & mask;
    h[6] = (h[6] + g) & mask;
    h[7] = (h[7] + hh) & mask;
  }
  return [
    for (final v in h) ...[
      (v >> 24) & 0xFF,
      (v >> 16) & 0xFF,
      (v >> 8) & 0xFF,
      v & 0xFF,
    ],
  ];
}

String sha256Hex(String input) =>
    sha256Bytes(utf8.encode(input))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

/// 弹弹play 开放平台签名：
/// `X-Signature = base64(sha256(appId + timestamp + path + appSecret))`
/// path 为不含 query 的请求路径（如 /api/v2/search/anime）。
String dandanplaySignature({
  required String appId,
  required int timestamp,
  required String path,
  required String appSecret,
}) => base64Encode(sha256Bytes(utf8.encode('$appId$timestamp$path$appSecret')));

// ---------------- LogVar / 弹弹play 客户端 ----------------

/// 两个源共用弹弹play 兼容接口形状；差异只在 base 与鉴权头。
class DanmakuApiClient {
  DanmakuApiClient({
    required this.baseUrl,
    this.appId = '',
    this.appSecret = '',
    http.Client? httpClient,
    DateTime Function()? now,
  }) : _client = httpClient ?? http.Client(),
       _now = now ?? DateTime.now;

  /// LogVar: 用户填的地址（可含 /TOKEN 前缀）；弹弹play: https://api.dandanplay.net
  final String baseUrl;
  final String appId;
  final String appSecret;
  final http.Client _client;
  final DateTime Function() _now;

  bool get _signed => appId.isNotEmpty && appSecret.isNotEmpty;

  String get _base => baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  Uri _uri(String path, [Map<String, String>? query]) {
    final uri = Uri.parse('$_base$path');
    return query == null ? uri : uri.replace(queryParameters: query);
  }

  Map<String, String> _headers(String path) {
    final headers = {
      'User-Agent': 'LGP/1.0 (iOS)',
      'Accept': 'application/json',
    };
    if (_signed) {
      final ts = _now().millisecondsSinceEpoch ~/ 1000;
      headers['X-AppId'] = appId;
      headers['X-Timestamp'] = '$ts';
      headers['X-Signature'] = dandanplaySignature(
        appId: appId,
        timestamp: ts,
        path: path,
        appSecret: appSecret,
      );
    }
    return headers;
  }

  Future<Map<String, dynamic>> _getJson(
    String path, [
    Map<String, String>? query,
  ]) async {
    final resp = await _client
        .get(_uri(path, query), headers: _headers(path))
        .timeout(const Duration(seconds: 20));
    return _decode(resp, path);
  }

  Future<Map<String, dynamic>> _postJson(
    String path,
    Map<String, dynamic> body,
  ) async {
    final resp = await _client
        .post(
          _uri(path),
          headers: {..._headers(path), 'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 20));
    return _decode(resp, path);
  }

  Map<String, dynamic> _decode(http.Response resp, String path) {
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw DanmakuException(
        _signed
            ? '弹弹play 鉴权失败（HTTP ${resp.statusCode}），检查 AppId/AppSecret 与系统时间'
            : '弹幕服务器拒绝访问（HTTP ${resp.statusCode}），检查地址里的 TOKEN 前缀',
      );
    }
    if (resp.statusCode >= 400) {
      throw DanmakuException('弹幕接口 $path 返回 HTTP ${resp.statusCode}');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    } catch (_) {
      throw const DanmakuException('弹幕服务器返回的不是 JSON，检查地址是否填对');
    }
    if (decoded is! Map) {
      throw const DanmakuException('弹幕服务器响应格式异常');
    }
    final m = decoded.cast<String, dynamic>();
    // ResponseBase: success/errorCode/errorMessage（弹弹play）。
    if (m['success'] == false) {
      throw DanmakuException('${m['errorMessage'] ?? '弹幕接口返回失败'}');
    }
    return m;
  }

  /// 按片名搜索。LogVar 与弹弹play 同形：{animes:[{animeId,animeTitle,...}]}
  Future<List<DanmakuAnime>> searchAnime(String keyword) async {
    final m = await _getJson('/api/v2/search/anime', {'keyword': keyword});
    return [
      for (final e in (m['animes'] as List? ?? const []))
        if (e is Map)
          DanmakuAnime(
            animeId: ((e['animeId'] ?? 0) as num).toInt(),
            title: '${e['animeTitle'] ?? ''}',
            type: '${e['typeDescription'] ?? e['type'] ?? ''}',
            episodeCount: ((e['episodeCount'] ?? 0) as num).toInt(),
            imageUrl: '${e['imageUrl'] ?? ''}',
          ),
    ];
  }

  /// 番剧详情分集：{bangumi:{episodes:[{episodeId,episodeTitle,episodeNumber}]}}
  Future<List<DanmakuEpisode>> bangumiEpisodes(int animeId) async {
    final m = await _getJson('/api/v2/bangumi/$animeId');
    final bangumi = (m['bangumi'] as Map?)?.cast<String, dynamic>() ?? m;
    return [
      for (final e in (bangumi['episodes'] as List? ?? const []))
        if (e is Map)
          DanmakuEpisode(
            episodeId: ((e['episodeId'] ?? 0) as num).toInt(),
            title: '${e['episodeTitle'] ?? ''}',
            episodeNumber: '${e['episodeNumber'] ?? ''}',
          ),
    ];
  }

  /// 拉一集弹幕（JSON 格式，withRelated 合并关联源）。
  Future<List<DanmakuComment>> comments(int episodeId) async {
    final m = await _getJson('/api/v2/comment/$episodeId', {
      'withRelated': 'true',
      'chConvert': '1',
      'format': 'json',
    });
    return parseDanmakuJson(m);
  }

  /// POST /api/v2/match 自动匹配（fileNameOnly，不需要文件 hash）。
  /// 返回候选 (animeTitle, episodeTitle, episodeId)；无候选返回空。
  Future<List<(String, String, int)>> matchByFileName(String fileName) async {
    final m = await _postJson('/api/v2/match', {
      'fileName': fileName,
      'matchMode': 'fileNameOnly',
    });
    return [
      for (final e in (m['matches'] as List? ?? const []))
        if (e is Map)
          (
            '${e['animeTitle'] ?? ''}',
            '${e['episodeTitle'] ?? ''}',
            ((e['episodeId'] ?? 0) as num).toInt(),
          ),
    ];
  }

  /// 完整链路：先 match 自动匹配，失败再 search → bangumi → 按集数挑集
  /// → comment。任何一步无结果抛人话错误，不返回假弹幕。
  Future<DanmakuMatchResult> fetchForTitle({
    required String title,
    int? episode,
    String episodeName = '',
    String sourceName = '',
  }) async {
    final ep = episode ?? extractEpisodeNumber(episodeName);
    // 1) match：fileName 拼「片名 S01E集数」给服务端提取。
    try {
      final fileName = ep == null
          ? title
          : '$title S01E${ep.toString().padLeft(2, '0')}';
      final matches = await matchByFileName(fileName);
      if (matches.isNotEmpty && matches.first.$3 > 0) {
        final comments = await this.comments(matches.first.$3);
        if (comments.isNotEmpty) {
          return DanmakuMatchResult(
            animeTitle: matches.first.$1,
            episodeTitle: matches.first.$2,
            episodeId: matches.first.$3,
            comments: comments,
            sourceName: sourceName,
          );
        }
      }
    } on DanmakuException {
      rethrow;
    } catch (_) {
      // match 不可用（部分 LogVar 部署关闭）时走搜索链路。
    }
    // 2) search → bangumi → pick → comment。
    final animes = await searchAnime(title);
    final anime = pickAnime(animes, title);
    if (anime == null) {
      throw DanmakuException('弹幕源里没搜到「$title」');
    }
    final episodes = await bangumiEpisodes(anime.animeId);
    final picked = pickEpisode(episodes, ep);
    if (picked == null) {
      throw DanmakuException(
        '「${anime.title}」共 ${episodes.length} 集，没有第 ${ep ?? 1} 集的弹幕',
      );
    }
    final comments = await this.comments(picked.episodeId);
    if (comments.isEmpty) {
      throw DanmakuException('「${anime.title} ${picked.title}」暂时没有弹幕');
    }
    return DanmakuMatchResult(
      animeTitle: anime.title,
      episodeTitle: picked.title,
      episodeId: picked.episodeId,
      comments: comments,
      sourceName: sourceName,
    );
  }
}

// ---------------- 本机 JS 插件协议 ----------------

/// 本机弹幕 JS 插件协议（执行走 JavaScriptCore 沙盒，见 danmaku_js_runner）。
///
/// 插件代码是一个 JS 脚本，须定义全局对象 `danmakuPlugin`：
/// ```js
/// globalThis.danmakuPlugin = {
///   // ctx: {title, episode, episodeName, season}
///   // 返回 JSON 字符串或对象: {animes:[{id,title,episodeCount}]}
///   async search(ctx) { ... },
///   // ctx: {animeId, title, episode, episodeName}
///   // 返回 {episodeId, episodeTitle} 或 null
///   async matchEpisode(ctx) { ... },
///   // ctx: {episodeId, title, episode}
///   // 返回弹幕数组 [{time, text, mode, color}] 或弹弹play 形 {comments:[{p,m}]}
///   // 或 B 站 XML 字符串
///   async getDanmaku(ctx) { ... },
/// };
/// ```
/// 宿主注入能力（沙盒侧提供）：`host.fetch(url, options)` 返回
/// `{status, body}`；`host.log(msg)`。插件无文件系统/凭据访问。
/// 宿主调用约定：[JsSandboxRunner.run] 传插件代码 + 方法名 + JSON 参数，
/// 返回 JSON 字符串（插件返回对象时沙盒负责 stringify，返回字符串原样）。
abstract class JsSandboxRunner {
  Future<String> run({
    required String pluginCode,
    required String method,
    required Map<String, dynamic> args,
  });
}

/// 调用方未注入真实沙盒时的兜底：明确报错，不假装执行。
/// App 内播放器与弹幕设置页均注入 JavaScriptCoreDanmakuRunner。
class UnavailableJsSandbox implements JsSandboxRunner {
  const UnavailableJsSandbox();
  @override
  Future<String> run({
    required String pluginCode,
    required String method,
    required Map<String, dynamic> args,
  }) async {
    throw const DanmakuException('未注入 JS 沙盒，无法执行本机弹幕插件');
  }
}

/// 测试用 mock 沙盒：按方法名返回预置 JSON，并记录调用。
class MockJsSandbox implements JsSandboxRunner {
  MockJsSandbox(this.responses);
  final Map<String, String> responses;
  final List<(String, Map<String, dynamic>)> calls = [];

  @override
  Future<String> run({
    required String pluginCode,
    required String method,
    required Map<String, dynamic> args,
  }) async {
    calls.add((method, args));
    final r = responses[method];
    if (r == null) throw DanmakuException('mock 沙盒没有 $method 的响应');
    return r;
  }
}

/// JS 插件弹幕源：走协议三步 search → matchEpisode → getDanmaku。
class DanmakuJsPlugin {
  DanmakuJsPlugin({required this.code, required this.sandbox, this.name = ''});
  final String code;
  final JsSandboxRunner sandbox;
  final String name;

  Future<DanmakuMatchResult> fetchForTitle({
    required String title,
    int? episode,
    String episodeName = '',
  }) async {
    if (code.trim().isEmpty) {
      throw const DanmakuException('这个弹幕插件还没有保存代码');
    }
    final ep = episode ?? extractEpisodeNumber(episodeName);
    final searchRaw = await sandbox.run(
      pluginCode: code,
      method: 'search',
      args: {'title': title, 'episode': ep, 'episodeName': episodeName},
    );
    final search = _decodePluginJson(searchRaw, 'search');
    final animes = [
      for (final e in (search['animes'] as List? ?? const []))
        if (e is Map)
          DanmakuAnime(
            animeId: ((e['id'] ?? e['animeId'] ?? 0) as num).toInt(),
            title: '${e['title'] ?? e['animeTitle'] ?? ''}',
            episodeCount: ((e['episodeCount'] ?? 0) as num).toInt(),
          ),
    ];
    final anime = pickAnime(animes, title);
    if (anime == null) throw DanmakuException('插件里没搜到「$title」');

    final matchRaw = await sandbox.run(
      pluginCode: code,
      method: 'matchEpisode',
      args: {
        'animeId': anime.animeId,
        'title': anime.title,
        'episode': ep,
        'episodeName': episodeName,
      },
    );
    final match = _decodePluginJson(matchRaw, 'matchEpisode');
    final episodeId = ((match['episodeId'] ?? 0) as num).toInt();
    final episodeTitle = '${match['episodeTitle'] ?? ''}';

    final danmakuRaw = await sandbox.run(
      pluginCode: code,
      method: 'getDanmaku',
      args: {'episodeId': episodeId, 'title': anime.title, 'episode': ep},
    );
    final comments = parseDanmakuAuto(danmakuRaw, source: name);
    if (comments.isEmpty) {
      throw DanmakuException('插件返回的弹幕为空（${anime.title} $episodeTitle）');
    }
    return DanmakuMatchResult(
      animeTitle: anime.title,
      episodeTitle: episodeTitle,
      episodeId: episodeId,
      comments: comments,
      sourceName: name,
    );
  }

  Map<String, dynamic> _decodePluginJson(String raw, String method) {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      throw DanmakuException('插件 $method 返回的不是 JSON');
    }
    if (decoded is Map) return decoded.cast<String, dynamic>();
    if (decoded is List) return {'animes': decoded};
    throw DanmakuException('插件 $method 返回格式异常');
  }
}

/// 按源配置构造拉取器。secret 由调用方从 Keychain 读出传入。
Future<DanmakuMatchResult> fetchDanmakuFromSource(
  DanmakuSourceConfig source, {
  required String title,
  int? episode,
  String episodeName = '',
  String appSecret = '',
  http.Client? httpClient,
  JsSandboxRunner sandbox = const UnavailableJsSandbox(),
}) {
  switch (source.type) {
    case 'logvar':
      if (source.address.trim().isEmpty) {
        throw const DanmakuException('LogVar 弹幕源还没有填 API 地址');
      }
      return DanmakuApiClient(
        baseUrl: source.address,
        httpClient: httpClient,
      ).fetchForTitle(
        title: title,
        episode: episode,
        episodeName: episodeName,
        sourceName: source.name,
      );
    case 'dandanplay':
      if (source.address.trim().isEmpty || appSecret.isEmpty) {
        throw const DanmakuException('弹弹play 还没有填 AppId/AppSecret');
      }
      return DanmakuApiClient(
        baseUrl: 'https://api.dandanplay.net',
        appId: source.address.trim(),
        appSecret: appSecret,
        httpClient: httpClient,
      ).fetchForTitle(
        title: title,
        episode: episode,
        episodeName: episodeName,
        sourceName: source.name,
      );
    case 'plugin':
      return DanmakuJsPlugin(
        code: source.code,
        sandbox: sandbox,
        name: source.name,
      ).fetchForTitle(title: title, episode: episode, episodeName: episodeName);
    default:
      throw DanmakuException('未知弹幕源类型：${source.type}');
  }
}
