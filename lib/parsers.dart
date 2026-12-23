/// 纯 Dart 解析层：M3U/TXT 直播、TVBox 配置、智能识别、db 统计与差异合并。
/// 全部可单测，不依赖平台插件。
library;

import 'dart:convert';

import 'models.dart';
import 'play_request.dart';

// ---------------- 直播 M3U / TXT ----------------

List<LiveChannel> parseLiveList(String text, {String sourceId = ''}) {
  final t = text.trim();
  if (t.isEmpty) return const [];
  if (t.contains('#EXTINF') || t.startsWith('#EXTM3U')) {
    return _parseM3u(text, sourceId: sourceId);
  }
  return _parseTxtLive(text, sourceId: sourceId);
}

List<LiveChannel> _parseM3u(String text, {String sourceId = ''}) {
  final channels = <LiveChannel>[];
  String? name, group, logo, tvgId, catchupSource;
  var catchupDays = 0;
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('#EXTINF')) {
      group = _attr(line, 'group-title');
      logo = _attr(line, 'tvg-logo');
      tvgId = _attr(line, 'tvg-id');
      catchupSource = _attr(line, 'catchup-source');
      catchupDays = int.tryParse(_attr(line, 'catchup-days') ?? '') ?? 0;
      final comma = line.lastIndexOf(',');
      name = comma >= 0 ? line.substring(comma + 1).trim() : '未命名频道';
    } else if (line.isNotEmpty && !line.startsWith('#')) {
      channels.add(
        LiveChannel(
          name: (name == null || name.isEmpty) ? '未命名频道' : name,
          url: line,
          group: (group == null || group.isEmpty) ? '未分组' : group,
          logo: logo ?? '',
          tvgId: tvgId ?? '',
          sourceId: sourceId,
          catchupSource: catchupSource ?? '',
          catchupDays: catchupDays,
        ),
      );
      name = group = logo = tvgId = catchupSource = null;
      catchupDays = 0;
    }
  }
  return channels;
}

String? _attr(String line, String key) {
  final m = RegExp('$key="([^"]*)"').firstMatch(line);
  return m?.group(1);
}

/// TXT 直播格式：`分组名,#genre#` 起组，`频道名,地址` 一行一个。
List<LiveChannel> _parseTxtLive(String text, {String sourceId = ''}) {
  final channels = <LiveChannel>[];
  var group = '未分组';
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final comma = line.indexOf(',');
    if (comma < 0) continue;
    final name = line.substring(0, comma).trim();
    final rest = line.substring(comma + 1).trim();
    if (rest == '#genre#') {
      group = name.isEmpty ? '未分组' : name;
    } else if (rest.startsWith('http') ||
        rest.startsWith('rtmp') ||
        rest.startsWith('rtsp')) {
      // 同频道多地址以 # 分隔，取全部生成多条（同名不同线）。
      for (final url in rest.split('#')) {
        final u = url.trim();
        if (u.isEmpty) continue;
        channels.add(
          LiveChannel(name: name, url: u, group: group, sourceId: sourceId),
        );
      }
    }
  }
  return channels;
}

Map<String, List<LiveChannel>> groupChannels(List<LiveChannel> channels) {
  final map = <String, List<LiveChannel>>{};
  for (final c in channels) {
    map.putIfAbsent(c.group, () => []).add(c);
  }
  return map;
}

// ---------------- TVBox 配置 ----------------

class TvBoxConfig {
  const TvBoxConfig({
    this.sites = const [],
    this.lives = const [],
    this.parses = const [],
    this.spider = '',
    this.wallpaper = '',
  });
  final List<TvSite> sites;

  /// lives 原始条目（name/url/epg 等），频道在导入时再拉取解析。
  final List<Map<String, dynamic>> lives;
  final List<Map<String, dynamic>> parses;
  final String spider;
  final String wallpaper;

  int get searchableCount => sites.where((s) => s.searchable).length;
}

/// 解析 TVBox 配置 JSON（容忍 // 与 /* */ 注释）。
TvBoxConfig parseTvBoxConfig(String text) {
  final decoded = jsonDecode(_stripJsonComments(text));
  if (decoded is! Map) throw const FormatException('TVBox 配置不是 JSON 对象');
  final j = decoded.cast<String, dynamic>();
  final sites = <TvSite>[];
  for (final s in (j['sites'] as List? ?? const [])) {
    if (s is Map) sites.add(TvSite.fromJson(s.cast<String, dynamic>()));
  }
  List<Map<String, dynamic>> maps(String key) => [
    for (final e in (j[key] as List? ?? const []))
      if (e is Map) e.cast<String, dynamic>(),
  ];
  return TvBoxConfig(
    sites: sites,
    lives: maps('lives'),
    parses: maps('parses'),
    spider: '${j['spider'] ?? ''}',
    wallpaper: '${j['wallpaper'] ?? ''}',
  );
}

String _stripJsonComments(String text) {
  var t = text.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
  t = t
      .split('\n')
      .map((line) {
        final i = line.indexOf('//');
        // 避免误伤 http:// —— 只去掉行首注释或空白后的 //
        if (i == 0) return '';
        if (i > 0 && line[i - 1] == ' ' && !line.contains('://')) {
          return line.substring(0, i);
        }
        return line;
      })
      .join('\n');
  return t;
}

/// 粘贴的单个/多个站点对象：{"key":...,"api":...} 或数组。
List<TvSite> parsePastedSites(String text) {
  final decoded = jsonDecode(_stripJsonComments(text.trim()));
  if (decoded is Map) {
    final j = decoded.cast<String, dynamic>();
    if (j.containsKey('sites')) return parseTvBoxConfig(text).sites;
    return [TvSite.fromJson(j)];
  }
  if (decoded is List) {
    return [
      for (final e in decoded)
        if (e is Map) TvSite.fromJson(e.cast<String, dynamic>()),
    ];
  }
  throw const FormatException('不是站点 JSON');
}

// ---------------- 智能识别 ----------------

enum SmartKind {
  dbFile,
  tvboxConfig,
  kazumiRule,
  pastedSite,
  liveList,
  embyServer,
  webdav,
  ftpServer,
  htmlPage,
  codeFile,
  zipPackage,
  directStream,
  unknown,
}

class SmartResult {
  const SmartResult(this.kind, this.label, this.detail);
  final SmartKind kind;
  final String label;
  final String detail;
}

/// 按内容判断粘贴文本/链接的类型，路由到对应导入流程。
SmartResult detectSmartInput(String input) {
  final t = input.trim();
  if (t.isEmpty) return const SmartResult(SmartKind.unknown, '空内容', '先粘贴链接或文本');
  final lower = t.toLowerCase();

  if (lower.endsWith('.db') || lower.contains('.db?')) {
    return const SmartResult(SmartKind.dbFile, 'db 片库', 'SQLite 片库文件');
  }
  if (lower.endsWith('.zip')) {
    return const SmartResult(
      SmartKind.zipPackage,
      'ZIP 本地包',
      'TVBox/drpy-node/PHP 源包',
    );
  }
  if (lower.endsWith('.py') ||
      lower.endsWith('.js') ||
      lower.endsWith('.php')) {
    return SmartResult(SmartKind.codeFile, '代码源', t.split('/').last);
  }
  if (t.contains('#EXTM3U') ||
      t.contains('#EXTINF') ||
      t.contains(',#genre#')) {
    return const SmartResult(SmartKind.liveList, '直播列表', 'M3U/TXT 直播源');
  }
  if (t.startsWith('{') || t.startsWith('[')) {
    try {
      final decoded = jsonDecode(_stripJsonComments(t));
      if (decoded is Map && decoded.containsKey('sites')) {
        final cfg = parseTvBoxConfig(t);
        return SmartResult(
          SmartKind.tvboxConfig,
          'TVBox 配置',
          '${cfg.sites.length} 个站点 · ${cfg.lives.length} 条直播',
        );
      }
      if (decoded is Map &&
          (decoded.containsKey('searchURL') ||
              decoded.containsKey('searchList'))) {
        return SmartResult(
          SmartKind.kazumiRule,
          'Kazumi 规则',
          '${decoded['name'] ?? '单条规则'}',
        );
      }
      if (decoded is Map && decoded.containsKey('api')) {
        return const SmartResult(SmartKind.pastedSite, '单个站点', '站点 JSON 对象');
      }
      if (decoded is List) {
        return const SmartResult(SmartKind.pastedSite, '站点列表', '站点 JSON 数组');
      }
    } catch (_) {
      return const SmartResult(SmartKind.unknown, 'JSON 解析失败', '检查粘贴内容是否完整');
    }
  }
  final uri = Uri.tryParse(t);
  if (uri != null && uri.scheme == 'ftp') {
    return const SmartResult(SmartKind.ftpServer, 'FTP 挂载', 'ftp:// 地址');
  }
  if (uri != null && uri.scheme == 'sftp') {
    return const SmartResult(
      SmartKind.ftpServer,
      'SFTP 挂载（未接通）',
      'sftp:// 地址，先存草稿',
    );
  }
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
    final path = uri.path.toLowerCase();
    if (path.endsWith('.m3u') ||
        path.endsWith('.m3u8') && path.contains('live') ||
        path.endsWith('.txt')) {
      return const SmartResult(SmartKind.liveList, '直播列表链接', 'M3U/TXT 地址');
    }
    if (path.endsWith('.json')) {
      return const SmartResult(
        SmartKind.tvboxConfig,
        'TVBox 配置链接',
        'JSON 配置地址',
      );
    }
    if (path.contains('/dav') ||
        uri.host.startsWith('dav.') ||
        uri.host.contains('.dav.')) {
      return const SmartResult(
        SmartKind.webdav,
        'WebDAV 挂载',
        '检测到 WebDAV 路径/域名',
      );
    }
    if (uri.port == 8096 || uri.port == 8920 || path.contains('/emby')) {
      return const SmartResult(
        SmartKind.embyServer,
        'Emby 服务器',
        '检测到 Emby 端口/路径',
      );
    }
    final kind = detectStreamKind(t);
    if (kind != StreamKind.webPage && kind != StreamKind.unknown) {
      return SmartResult(SmartKind.directStream, '直链流', kind.label);
    }
    if (path.endsWith('.html') ||
        path.endsWith('.htm') ||
        path == '/' ||
        path.isEmpty) {
      return const SmartResult(SmartKind.htmlPage, 'HTML 网页', '网页应用/网页源');
    }
    return const SmartResult(SmartKind.htmlPage, '网页地址', '按 HTML 网页源处理');
  }
  return const SmartResult(SmartKind.unknown, '未识别', '可从下方入口手动选择类型');
}

// ---------------- db 片库统计与合并 ----------------

class DbStats {
  const DbStats({
    required this.total,
    required this.categories,
    required this.multiEpisode,
    required this.maxEpisodes,
  });
  final int total;
  final Map<String, int> categories;
  final int multiEpisode;
  final int maxEpisodes;

  List<MapEntry<String, int>> get categoriesByCount {
    final list = categories.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return list;
  }
}

DbStats dbStats(List<MediaItem> items) {
  final cats = <String, int>{};
  var multi = 0;
  var maxEp = 0;
  for (final item in items) {
    final cat = item.typeName.isEmpty ? '未分类' : item.typeName;
    cats[cat] = (cats[cat] ?? 0) + 1;
    final eps = parsePlayLines(item.vodPlayUrl)
        .fold<int>(0, (sum, line) => sum + line.episodes.length);
    if (eps > 1) multi++;
    if (eps > maxEp) maxEp = eps;
  }
  return DbStats(
    total: items.length,
    categories: cats,
    multiEpisode: multi,
    maxEpisodes: maxEp,
  );
}

class MergeResult {
  const MergeResult({
    required this.items,
    required this.added,
    required this.updated,
    required this.removed,
    required this.unchanged,
  });
  final List<MediaItem> items;
  final int added;
  final int updated;
  final int removed;
  final int unchanged;

  String get summary => '新增 $added · 更新 $updated · 下架 $removed · 未变 $unchanged';
}

/// 按 vod_id 差异合并：新库为准，统计增/改/删/未变。
/// 历史/收藏/进度在 UserData 独立存储，不受合并影响。
MergeResult mergeDbItems(List<MediaItem> existing, List<MediaItem> incoming) {
  final oldById = {for (final e in existing) e.vodId: e};
  var added = 0, updated = 0, unchanged = 0;
  for (final item in incoming) {
    final old = oldById[item.vodId];
    if (old == null) {
      added++;
    } else if (old.sameContentAs(item)) {
      unchanged++;
    } else {
      updated++;
    }
  }
  final incomingIds = incoming.map((e) => e.vodId).toSet();
  final removed = existing.where((e) => !incomingIds.contains(e.vodId)).length;
  return MergeResult(
    items: incoming,
    added: added,
    updated: updated,
    removed: removed,
    unchanged: unchanged,
  );
}

/// 去除 m3u8 插播广告：移除与主片不同域名（异源）的
/// EXT-X-DISCONTINUITY 片段块。返回过滤后的播放列表；
/// 无异源片段时原样返回。相对地址按 [baseUrl] 解析判断域名。
String filterHlsAds(String playlist, {String baseUrl = ''}) {
  if (!playlist.contains('#EXTINF')) return playlist;
  final lines = playlist.split('\n');
  // 统计各域名片段数，主域名 = 出现最多的域名。
  final hostCount = <String, int>{};
  String hostOf(String line) {
    final uri = Uri.tryParse(line.trim());
    if (uri == null) return '';
    if (uri.host.isNotEmpty) return uri.host;
    final base = Uri.tryParse(baseUrl);
    return base?.host ?? '';
  }

  for (final line in lines) {
    final t = line.trim();
    if (t.isEmpty || t.startsWith('#')) continue;
    final h = hostOf(t);
    if (h.isNotEmpty) hostCount[h] = (hostCount[h] ?? 0) + 1;
  }
  if (hostCount.length <= 1) return playlist;
  final mainHost = hostCount.entries
      .reduce((a, b) => a.value >= b.value ? a : b)
      .key;

  final out = <String>[];
  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    if (line.trim().startsWith('#EXT-X-DISCONTINUITY')) {
      // 收集该不连续块直到下一个 DISCONTINUITY 或列表尾，
      // 若块内片段全是异源则整块去掉。
      final block = <String>[line];
      i++;
      var foreignOnly = true;
      var hasSegment = false;
      while (i < lines.length &&
          !lines[i].trim().startsWith('#EXT-X-DISCONTINUITY') &&
          !lines[i].trim().startsWith('#EXT-X-ENDLIST')) {
        block.add(lines[i]);
        final t = lines[i].trim();
        if (t.isNotEmpty && !t.startsWith('#')) {
          hasSegment = true;
          if (hostOf(t) == mainHost) foreignOnly = false;
        }
        i++;
      }
      if (!(hasSegment && foreignOnly)) {
        out.addAll(block);
      }
      continue;
    }
    out.add(line);
    i++;
  }
  return out.join('\n');
}

/// M3U 头里声明的 EPG 地址：#EXTM3U x-tvg-url="..." / url-tvg="..."。
String? parseM3uEpgUrl(String text) {
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (!line.startsWith('#EXTM3U')) continue;
    return _attr(line, 'x-tvg-url') ?? _attr(line, 'url-tvg');
  }
  return null;
}
