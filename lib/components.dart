/// 组件引擎（B 组任务 3）。
///
/// 内置数据源仓库：豆瓣 / TMDB / Bangumi / 蜜柑计划，清单与启停
/// 真生效（设置 componentReposEnabled + componentDataSourcesEnabled）。
/// - TMDB：复用 tmdb.dart 真请求，无 Key 明确提示去设置填。
/// - 豆瓣：公开网页 JSON 接口（movie.douban.com/j/...），不内置任何 Key；
///   接口若被限流/改版会明确报错，不假装有数据。
/// - Bangumi：api.bgm.tv 公开只读接口（需 UA，桥统一带）。
/// - 蜜柑：mikanani.me RSS；番剧/字幕组源需填 ID 后加载。
///
/// 导入组件（CapyPlayer/Forward 兼容）：解析 WidgetMetadata
/// （id/title/modules[].functionName/params/search），数据源函数
/// 在 JS 沙盒执行（复用 js_engine 的桥协议 + Widget.http 全局）。
/// 返回条目归一为 [ComponentItem]：type=url/link 可直接播放，
/// douban/tmdb 等类型点开走「在我的源里搜」。
///
/// 自定义页面：[CustomPageDef]（名称 + 选中的内置数据源/导入组件模块），
/// 首页换源弹窗「自定义组件」分组切换渲染（见 component_pages.dart）。
library;

import 'dart:convert';

import 'code_source.dart';
import 'js_engine.dart';
import 'tmdb.dart';

class ComponentItem {
  const ComponentItem({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.cover = '',
    this.backdrop = '',
    this.rating = 0,
    this.description = '',
    this.link = '',
    this.type = '',
    this.year = '',
  });
  final String id;
  final String title;
  final String subtitle;
  final String cover;
  final String backdrop;
  final double rating;
  final String description;

  /// type=url/link 时的播放/页面地址。
  final String link;

  /// url / douban / tmdb / bangumi / mikan / ''（仅展示+搜源）。
  final String type;
  final String year;

  bool get playable => link.isNotEmpty && (type == 'url' || type == 'link');
}

class BuiltinRepo {
  const BuiltinRepo(this.id, this.name, this.description);
  final String id;
  final String name;
  final String description;
}

class BuiltinDataSource {
  const BuiltinDataSource({
    required this.id,
    required this.repoId,
    required this.name,
    this.description = '',
    this.needsTmdbKey = false,

    /// 非空表示加载前需要用户填参数（如蜜柑番剧 ID）。
    this.paramLabel = '',
    this.isSearch = false,
  });
  final String id;
  final String repoId;
  final String name;
  final String description;
  final bool needsTmdbKey;
  final String paramLabel;
  final bool isSearch;
}

const builtinRepos = [
  BuiltinRepo('douban', '豆瓣', 'v1.0.0 · 16 数据源 · 内置'),
  BuiltinRepo('tmdb', 'TMDB', 'v1.0.0 · 8 数据源 · 内置'),
  BuiltinRepo('bangumi', 'Bangumi 番组计划', 'v1.0.0 · 5 数据源 · 内置'),
  BuiltinRepo('mikan', '蜜柑计划', 'v1.0.0 · 4 数据源 · 内置'),
];

const builtinDataSources = <BuiltinDataSource>[
  // 豆瓣 16：tag 型走 /j/search_subjects，榜单型走 /j/chart/top_list。
  BuiltinDataSource(id: 'douban_hot_movie', repoId: 'douban', name: '热门电影'),
  BuiltinDataSource(id: 'douban_hot_tv', repoId: 'douban', name: '热门电视剧'),
  BuiltinDataSource(id: 'douban_hot_variety', repoId: 'douban', name: '热门综艺'),
  BuiltinDataSource(id: 'douban_hot_anime', repoId: 'douban', name: '热门动漫'),
  BuiltinDataSource(id: 'douban_documentary', repoId: 'douban', name: '纪录片'),
  BuiltinDataSource(id: 'douban_cn_tv', repoId: 'douban', name: '国产剧'),
  BuiltinDataSource(id: 'douban_us_tv', repoId: 'douban', name: '美剧'),
  BuiltinDataSource(id: 'douban_jp_tv', repoId: 'douban', name: '日剧'),
  BuiltinDataSource(id: 'douban_kr_tv', repoId: 'douban', name: '韩剧'),
  BuiltinDataSource(id: 'douban_top', repoId: 'douban', name: '豆瓣高分'),
  BuiltinDataSource(id: 'douban_cold', repoId: 'douban', name: '冷门佳片'),
  BuiltinDataSource(id: 'douban_cn_movie', repoId: 'douban', name: '华语电影'),
  BuiltinDataSource(id: 'douban_west_movie', repoId: 'douban', name: '欧美电影'),
  BuiltinDataSource(id: 'douban_kr_movie', repoId: 'douban', name: '韩国电影'),
  BuiltinDataSource(id: 'douban_jp_movie', repoId: 'douban', name: '日本电影'),
  BuiltinDataSource(id: 'douban_action', repoId: 'douban', name: '动作电影'),
  // TMDB 8：真请求复用 tmdb.dart。
  BuiltinDataSource(
    id: 'tmdb_trending',
    repoId: 'tmdb',
    name: '热门趋势',
    needsTmdbKey: true,
  ),
  BuiltinDataSource(
    id: 'tmdb_popular_movie',
    repoId: 'tmdb',
    name: '热门电影',
    needsTmdbKey: true,
  ),
  BuiltinDataSource(
    id: 'tmdb_popular_tv',
    repoId: 'tmdb',
    name: '热门剧集',
    needsTmdbKey: true,
  ),
  BuiltinDataSource(
    id: 'tmdb_now_playing',
    repoId: 'tmdb',
    name: '正在上映',
    needsTmdbKey: true,
  ),
  BuiltinDataSource(
    id: 'tmdb_upcoming',
    repoId: 'tmdb',
    name: '即将上映',
    needsTmdbKey: true,
  ),
  BuiltinDataSource(
    id: 'tmdb_airing_today',
    repoId: 'tmdb',
    name: '今日播出',
    needsTmdbKey: true,
  ),
  BuiltinDataSource(
    id: 'tmdb_on_the_air',
    repoId: 'tmdb',
    name: '本周播出',
    needsTmdbKey: true,
  ),
  BuiltinDataSource(
    id: 'tmdb_top_rated',
    repoId: 'tmdb',
    name: '高分电影',
    needsTmdbKey: true,
  ),
  // Bangumi 5。
  BuiltinDataSource(id: 'bangumi_calendar', repoId: 'bangumi', name: '每日放送'),
  BuiltinDataSource(id: 'bangumi_anime_rank', repoId: 'bangumi', name: '动画排行'),
  BuiltinDataSource(id: 'bangumi_book_rank', repoId: 'bangumi', name: '书籍排行'),
  BuiltinDataSource(id: 'bangumi_game_rank', repoId: 'bangumi', name: '游戏排行'),
  BuiltinDataSource(id: 'bangumi_real_rank', repoId: 'bangumi', name: '三次元排行'),
  // 蜜柑 4。
  BuiltinDataSource(id: 'mikan_classic', repoId: 'mikan', name: '经典番组 RSS'),
  BuiltinDataSource(
    id: 'mikan_search',
    repoId: 'mikan',
    name: '搜索 RSS',
    isSearch: true,
  ),
  BuiltinDataSource(
    id: 'mikan_bangumi',
    repoId: 'mikan',
    name: '番剧订阅 RSS',
    paramLabel: '蜜柑番剧 ID（bangumiId）',
  ),
  BuiltinDataSource(
    id: 'mikan_subgroup',
    repoId: 'mikan',
    name: '字幕组 RSS',
    paramLabel: '蜜柑字幕组 ID（subgroupid）',
  ),
];

List<BuiltinDataSource> dataSourcesOfRepo(String repoId) =>
    builtinDataSources.where((e) => e.repoId == repoId).toList();

BuiltinDataSource? builtinDataSourceById(String id) =>
    builtinDataSources.where((e) => e.id == id).firstOrNull;

/// 内置数据源请求层。http 走桥（可注入 mock），TMDB 走 TmdbClient。
class BuiltinComponentClient {
  BuiltinComponentClient({
    CodeHttpBridge? httpBridge,
    this.tmdbClient,
    this.tmdbConfig,
  }) : _bridge = httpBridge ?? CodeHttpBridge();

  final CodeHttpBridge _bridge;
  final TmdbClient? tmdbClient;
  final TmdbConfig? tmdbConfig;

  Future<List<ComponentItem>> load(
    BuiltinDataSource source, {
    String param = '',
    int page = 1,
  }) async {
    return switch (source.repoId) {
      'douban' => _loadDouban(source, page),
      'tmdb' => _loadTmdb(source, page),
      'bangumi' => _loadBangumi(source, page),
      'mikan' => _loadMikan(source, param),
      _ => throw CodeSourceException('未知组件仓库 ${source.repoId}'),
    };
  }

  // ---- 豆瓣 ----
  static const _doubanTags = <String, (String, String)>{
    // id -> (type, tag)
    'douban_hot_movie': ('movie', '热门'),
    'douban_hot_tv': ('tv', '热门'),
    'douban_hot_variety': ('tv', '综艺'),
    'douban_hot_anime': ('tv', '动漫'),
    'douban_documentary': ('movie', '纪录片'),
    'douban_cn_tv': ('tv', '国产剧'),
    'douban_us_tv': ('tv', '美剧'),
    'douban_jp_tv': ('tv', '日剧'),
    'douban_kr_tv': ('tv', '韩剧'),
    'douban_top': ('movie', '豆瓣高分'),
    'douban_cold': ('movie', '冷门佳片'),
    'douban_cn_movie': ('movie', '华语'),
    'douban_west_movie': ('movie', '欧美'),
    'douban_kr_movie': ('movie', '韩国'),
    'douban_jp_movie': ('movie', '日本'),
    'douban_action': ('movie', '动作'),
  };

  Future<List<ComponentItem>> _loadDouban(
    BuiltinDataSource source,
    int page,
  ) async {
    final (type, tag) = _doubanTags[source.id] ?? ('movie', '热门');
    final uri = Uri.https('movie.douban.com', '/j/search_subjects', {
      'type': type,
      'tag': tag,
      'sort': 'recommend',
      'page_limit': '30',
      'page_start': '${(page - 1) * 30}',
    });
    final resp = await _bridge.request(
      url: uri.toString(),
      headers: const {'Referer': 'https://movie.douban.com/'},
    );
    if (resp.statusCode >= 400) {
      throw CodeSourceException('豆瓣接口返回 HTTP ${resp.statusCode}（可能被限流，稍后再试）');
    }
    return parseDoubanSubjects(resp.body);
  }

  // ---- TMDB ----
  Future<List<ComponentItem>> _loadTmdb(
    BuiltinDataSource source,
    int page,
  ) async {
    final client = tmdbClient;
    if (client == null || !(tmdbConfig?.hasKey ?? false)) {
      throw const CodeSourceException(
        'TMDB 组件需要 API Key：到设置 → TMDB 里填你自己的 Key 后再打开',
      );
    }
    final titles = switch (source.id) {
      'tmdb_trending' => await client.trending(),
      'tmdb_popular_movie' => await client.popularMovies(),
      'tmdb_popular_tv' => await client.popularTv(),
      'tmdb_now_playing' => await client.nowPlaying(),
      'tmdb_upcoming' => await client.upcoming(),
      'tmdb_airing_today' => await client.airingToday(),
      'tmdb_on_the_air' => await client.onTheAir(),
      'tmdb_top_rated' => await client.topRatedMovies(),
      _ => await client.trending(),
    };
    return [
      for (final t in titles)
        ComponentItem(
          id: '${t.mediaType}:${t.id}',
          title: t.title,
          subtitle: [
            if (t.year != null) '${t.year}',
            t.mediaType == 'tv' ? '剧集' : '电影',
          ].join(' · '),
          cover: tmdbConfig!.imageUrl(t.posterPath),
          backdrop: tmdbConfig!.imageUrl(t.backdropPath, size: 'w780'),
          rating: t.rating,
          description: t.overview,
          type: 'tmdb',
          year: t.year?.toString() ?? '',
        ),
    ];
  }

  // ---- Bangumi ----
  Future<List<ComponentItem>> _loadBangumi(
    BuiltinDataSource source,
    int page,
  ) async {
    if (source.id == 'bangumi_calendar') {
      final resp = await _bridge.request(
        url: 'https://api.bgm.tv/calendar',
        headers: const {'Accept': 'application/json'},
      );
      if (resp.statusCode >= 400) {
        throw CodeSourceException('Bangumi 接口返回 HTTP ${resp.statusCode}');
      }
      return parseBangumiCalendar(resp.body);
    }
    final type = switch (source.id) {
      'bangumi_book_rank' => 1,
      'bangumi_game_rank' => 4,
      'bangumi_real_rank' => 6,
      _ => 2,
    };
    final uri = Uri.https('api.bgm.tv', '/v0/subjects', {
      'type': '$type',
      'sort': 'rank',
      'limit': '30',
      'offset': '${(page - 1) * 30}',
    });
    final resp = await _bridge.request(
      url: uri.toString(),
      headers: const {'Accept': 'application/json'},
    );
    if (resp.statusCode >= 400) {
      throw CodeSourceException('Bangumi 接口返回 HTTP ${resp.statusCode}');
    }
    return parseBangumiSubjects(resp.body);
  }

  // ---- 蜜柑 ----
  Future<List<ComponentItem>> _loadMikan(
    BuiltinDataSource source,
    String param,
  ) async {
    final url = switch (source.id) {
      'mikan_classic' => 'https://mikanani.me/RSS/Classic',
      'mikan_search' =>
        'https://mikanani.me/RSS/Search?searchstr=${Uri.encodeQueryComponent(param)}',
      'mikan_bangumi' =>
        'https://mikanani.me/RSS/Bangumi?bangumiId=${Uri.encodeQueryComponent(param)}',
      'mikan_subgroup' =>
        'https://mikanani.me/RSS/Bangumi?subgroupid=${Uri.encodeQueryComponent(param)}',
      _ => 'https://mikanani.me/RSS/Classic',
    };
    if ((source.id == 'mikan_bangumi' || source.id == 'mikan_subgroup') &&
        param.trim().isEmpty) {
      throw CodeSourceException('先填${source.paramLabel}再加载');
    }
    final resp = await _bridge.request(url: url);
    if (resp.statusCode >= 400) {
      throw CodeSourceException('蜜柑 RSS 返回 HTTP ${resp.statusCode}');
    }
    return parseMikanRss(resp.body);
  }
}

/// 豆瓣 /j/search_subjects 解析：{subjects:[{id,title,rate,cover,url}]}。
List<ComponentItem> parseDoubanSubjects(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw const CodeSourceException('豆瓣接口返回的不是 JSON（可能被风控拦截）');
  }
  if (decoded is! Map) return const [];
  final subjects = decoded['subjects'];
  if (subjects is! List) return const [];
  return [
    for (final e in subjects)
      if (e is Map)
        ComponentItem(
          id: '${e['id'] ?? ''}',
          title: '${e['title'] ?? ''}',
          subtitle: '豆瓣 ${e['rate'] ?? ''}',
          cover: '${e['cover'] ?? ''}',
          rating: double.tryParse('${e['rate'] ?? ''}') ?? 0,
          link: '${e['url'] ?? ''}',
          type: 'douban',
        ),
  ].where((e) => e.title.isNotEmpty).toList();
}

/// Bangumi /v0/subjects 解析：{data:[{id,name,name_cn,images,rating,summary,date}]}。
List<ComponentItem> parseBangumiSubjects(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw const CodeSourceException('Bangumi 接口返回的不是 JSON');
  }
  final List<dynamic> data;
  if (decoded is Map && decoded['data'] is List) {
    data = decoded['data'] as List;
  } else if (decoded is List) {
    data = decoded;
  } else {
    return const [];
  }
  return [
    for (final e in data)
      if (e is Map) _bangumiItem(e),
  ].where((e) => e.title.isNotEmpty).toList();
}

/// Bangumi /calendar 解析：[{weekday:{cn}, items:[...]}]，只取今天一栏，
/// 今天为空则合并全部并标注星期。
List<ComponentItem> parseBangumiCalendar(String body, {DateTime? now}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw const CodeSourceException('Bangumi 接口返回的不是 JSON');
  }
  if (decoded is! List) return const [];
  final weekday = (now ?? DateTime.now()).weekday; // 1=周一
  for (final day in decoded) {
    if (day is Map) {
      final wd = day['weekday'];
      final id = wd is Map ? (wd['id'] as num?)?.toInt() : null;
      if (id == weekday) {
        final items = day['items'];
        if (items is List && items.isNotEmpty) {
          return [
            for (final e in items)
              if (e is Map) _bangumiItem(e, subtitlePrefix: '今日放送'),
          ].where((e) => e.title.isNotEmpty).toList();
        }
      }
    }
  }
  final out = <ComponentItem>[];
  for (final day in decoded) {
    if (day is Map && day['items'] is List) {
      final cn = (day['weekday'] as Map?)?['cn'] ?? '';
      for (final e in day['items'] as List) {
        if (e is Map) out.add(_bangumiItem(e, subtitlePrefix: '$cn'));
      }
    }
  }
  return out.where((e) => e.title.isNotEmpty).toList();
}

ComponentItem _bangumiItem(
  Map<dynamic, dynamic> e, {
  String subtitlePrefix = '',
}) {
  final images = e['images'];
  final rating = e['rating'];
  final date = '${e['date'] ?? e['air_date'] ?? ''}';
  return ComponentItem(
    id: '${e['id'] ?? ''}',
    title: '${e['name_cn'] ?? ''}'.isNotEmpty
        ? '${e['name_cn']}'
        : '${e['name'] ?? ''}',
    subtitle: [
      if (subtitlePrefix.isNotEmpty) subtitlePrefix,
      if (date.isNotEmpty) date,
      if (rating is Map && rating['score'] != null) '评分 ${rating['score']}',
    ].join(' · '),
    cover: images is Map ? '${images['large'] ?? images['common'] ?? ''}' : '',
    rating: rating is Map ? (rating['score'] as num?)?.toDouble() ?? 0 : 0,
    description: '${e['summary'] ?? ''}',
    type: 'bangumi',
    year: date.length >= 4 ? date.substring(0, 4) : '',
  );
}

/// 蜜柑 RSS 解析：item 的 title/link/enclosure（种子或磁力不直接播放，
/// 点开走搜源；link 保留条目页）。
List<ComponentItem> parseMikanRss(String body) {
  final items = <ComponentItem>[];
  final itemPattern = RegExp(r'<item>([\s\S]*?)</item>');
  String tag(String xml, String name) {
    final m = RegExp(
      '<$name>(?:<!\\[CDATA\\[)?([\\s\\S]*?)(?:\\]\\]>)?</$name>',
    ).firstMatch(xml);
    return (m?.group(1) ?? '')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .trim();
  }

  for (final m in itemPattern.allMatches(body)) {
    final xml = m.group(1)!;
    final title = tag(xml, 'title');
    if (title.isEmpty) continue;
    items.add(
      ComponentItem(
        id: tag(xml, 'guid').isNotEmpty ? tag(xml, 'guid') : tag(xml, 'link'),
        title: title,
        subtitle: tag(xml, 'pubDate'),
        description: tag(xml, 'description'),
        link: tag(xml, 'link'),
        type: 'mikan',
      ),
    );
  }
  return items;
}

// ---------------- WidgetMetadata（CapyPlayer/Forward） ----------------

class WidgetParam {
  const WidgetParam({
    required this.name,
    this.title = '',
    this.type = 'input',
    this.description = '',
    this.value = '',
    this.enumOptions = const [],
  });
  final String name;
  final String title;

  /// input / enumeration / constant / page 等（Forward 规范）。
  final String type;
  final String description;
  final String value;
  final List<(String, String)> enumOptions;

  Map<String, dynamic> toJson() => {
    'name': name,
    'title': title,
    'type': type,
    'description': description,
    'value': value,
    'enumOptions': [
      for (final o in enumOptions) {'title': o.$1, 'value': o.$2},
    ],
  };

  factory WidgetParam.fromJson(Map<String, dynamic> j) => WidgetParam(
    name: '${j['name'] ?? ''}',
    title: '${j['title'] ?? ''}',
    type: '${j['type'] ?? 'input'}',
    description: '${j['description'] ?? ''}',
    value: '${j['value'] ?? ''}',
    enumOptions: [
      for (final e in (j['enumOptions'] as List? ?? const []))
        if (e is Map) ('${e['title'] ?? ''}', '${e['value'] ?? ''}'),
    ],
  );
}

class WidgetModule {
  const WidgetModule({
    required this.title,
    required this.functionName,
    this.description = '',
    this.params = const [],
    this.requiresWebView = false,
  });
  final String title;
  final String functionName;
  final String description;
  final List<WidgetParam> params;
  final bool requiresWebView;

  Map<String, dynamic> toJson() => {
    'title': title,
    'functionName': functionName,
    'description': description,
    'requiresWebView': requiresWebView,
    'params': [for (final p in params) p.toJson()],
  };

  factory WidgetModule.fromJson(Map<String, dynamic> j) => WidgetModule(
    title: '${j['title'] ?? ''}',
    functionName: '${j['functionName'] ?? ''}',
    description: '${j['description'] ?? ''}',
    requiresWebView: j['requiresWebView'] == true,
    params: [
      for (final e in (j['params'] as List? ?? const []))
        if (e is Map) WidgetParam.fromJson(e.cast<String, dynamic>()),
    ],
  );
}

class WidgetMetadata {
  const WidgetMetadata({
    required this.id,
    required this.title,
    this.description = '',
    this.author = '',
    this.version = '',
    this.modules = const [],
    this.searchModule,
  });
  final String id;
  final String title;
  final String description;
  final String author;
  final String version;
  final List<WidgetModule> modules;
  final WidgetModule? searchModule;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'description': description,
    'author': author,
    'version': version,
    'modules': [for (final m in modules) m.toJson()],
    if (searchModule != null) 'search': searchModule!.toJson(),
  };

  factory WidgetMetadata.fromJson(Map<String, dynamic> j) => WidgetMetadata(
    id: '${j['id'] ?? ''}',
    title: '${j['title'] ?? ''}',
    description: '${j['description'] ?? ''}',
    author: '${j['author'] ?? ''}',
    version: '${j['version'] ?? ''}',
    modules: [
      for (final e in (j['modules'] as List? ?? const []))
        if (e is Map) WidgetModule.fromJson(e.cast<String, dynamic>()),
    ],
    searchModule: j['search'] is Map
        ? WidgetModule.fromJson((j['search'] as Map).cast<String, dynamic>())
        : null,
  );
}

/// 从组件 JS 源码解析 WidgetMetadata 对象字面量（不执行代码）。
/// 容忍：无引号键、单引号字符串、尾逗号、注释、模板字符串。
WidgetMetadata parseWidgetMetadata(String code) {
  final start = code.indexOf('WidgetMetadata');
  if (start < 0) {
    throw const CodeSourceException(
      '组件里没有 WidgetMetadata 定义（CapyPlayer/Forward 组件需声明它）',
    );
  }
  final braceStart = code.indexOf('{', start);
  if (braceStart < 0) {
    throw const CodeSourceException('WidgetMetadata 不是对象字面量');
  }
  final literal = _extractBalanced(code, braceStart);
  final jsonText = _jsLiteralToJson(literal);
  final Object? decoded;
  try {
    decoded = jsonDecode(jsonText);
  } on FormatException catch (e) {
    throw CodeSourceException('WidgetMetadata 解析失败：${e.message}');
  }
  if (decoded is! Map) {
    throw const CodeSourceException('WidgetMetadata 不是对象');
  }
  final metadata = WidgetMetadata.fromJson(decoded.cast<String, dynamic>());
  if (metadata.title.isEmpty && metadata.id.isEmpty) {
    throw const CodeSourceException('WidgetMetadata 缺少 id/title');
  }
  if (metadata.modules.isEmpty && metadata.searchModule == null) {
    throw const CodeSourceException('WidgetMetadata 没有 modules 数据源');
  }
  return metadata;
}

String _extractBalanced(String code, int start) {
  var depth = 0;
  var i = start;
  String? quote;
  while (i < code.length) {
    final ch = code[i];
    if (quote != null) {
      if (ch == r'\') {
        i += 2;
        continue;
      }
      if (ch == quote) quote = null;
      i++;
      continue;
    }
    if (ch == '"' || ch == "'" || ch == '`') {
      quote = ch;
    } else if (ch == '{' || ch == '[') {
      depth++;
    } else if (ch == '}' || ch == ']') {
      depth--;
      if (depth == 0) return code.substring(start, i + 1);
    }
    i++;
  }
  throw const CodeSourceException('WidgetMetadata 对象未闭合');
}

/// JS 对象字面量 -> JSON：去注释、键加引号、单引号/模板串转双引号、
/// 去尾逗号、undefined -> null。
String _jsLiteralToJson(String literal) {
  final buf = StringBuffer();
  var i = 0;
  while (i < literal.length) {
    final ch = literal[i];
    // 注释
    if (ch == '/' && i + 1 < literal.length && literal[i + 1] == '/') {
      final nl = literal.indexOf('\n', i);
      i = nl < 0 ? literal.length : nl;
      continue;
    }
    if (ch == '/' && i + 1 < literal.length && literal[i + 1] == '*') {
      final end = literal.indexOf('*/', i + 2);
      i = end < 0 ? literal.length : end + 2;
      continue;
    }
    // 字符串
    if (ch == '"' || ch == "'" || ch == '`') {
      final quote = ch;
      i++;
      final content = StringBuffer();
      while (i < literal.length && literal[i] != quote) {
        if (literal[i] == r'\' && i + 1 < literal.length) {
          final next = literal[i + 1];
          if (quote != '"' && (next == quote || next == '`')) {
            content.write(next);
          } else {
            content.write(r'\');
            content.write(next);
          }
          i += 2;
        } else {
          if (literal[i] == '"') {
            content.write(r'\"');
          } else if (literal[i] == '\n') {
            content.write(r'\n');
          } else {
            content.write(literal[i]);
          }
          i++;
        }
      }
      i++; // closing quote
      buf.write('"${content.toString()}"');
      continue;
    }
    // 标识符（键或 true/false/null/undefined）
    if (RegExp(r'[A-Za-z_$]').hasMatch(ch)) {
      final match = RegExp(r'^[A-Za-z0-9_$]+')
          .firstMatch(literal.substring(i))!;
      final word = match.group(0)!;
      i += match.end;
      // 向后看是否冒号（键）
      var j = i;
      while (j < literal.length && ' \t\n\r'.contains(literal[j])) {
        j++;
      }
      if (j < literal.length && literal[j] == ':') {
        buf.write('"$word"');
      } else if (word == 'undefined') {
        buf.write('null');
      } else {
        buf.write(word);
      }
      continue;
    }
    // 尾逗号：, 后面紧跟 } 或 ] 时丢弃
    if (ch == ',') {
      var j = i + 1;
      while (j < literal.length && ' \t\n\r'.contains(literal[j])) {
        j++;
      }
      if (j < literal.length && (literal[j] == '}' || literal[j] == ']')) {
        i++;
        continue;
      }
    }
    buf.write(ch);
    i++;
  }
  return buf.toString();
}

/// 导入组件的持久化记录（存 settings.importedComponents）。
class ImportedComponent {
  const ImportedComponent({
    required this.id,
    required this.name,
    required this.location,
    required this.code,
    required this.metadata,
    this.enabled = true,
  });
  final String id;
  final String name;
  final String location;
  final String code;
  final WidgetMetadata metadata;
  final bool enabled;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'location': location,
    'code': code,
    'metadata': metadata.toJson(),
    'enabled': enabled,
  };

  factory ImportedComponent.fromJson(Map<String, dynamic> j) {
    final metadataRaw = j['metadata'];
    return ImportedComponent(
      id: '${j['id'] ?? ''}',
      name: '${j['name'] ?? j['id'] ?? '组件'}',
      location: '${j['location'] ?? ''}',
      code: '${j['code'] ?? ''}',
      metadata: metadataRaw is Map
          ? WidgetMetadata.fromJson(metadataRaw.cast<String, dynamic>())
          : WidgetMetadata(
              id: '${j['id'] ?? ''}',
              title: '${j['name'] ?? '组件'}',
            ),
      enabled: j['enabled'] != false,
    );
  }

  ImportedComponent copyWith({bool? enabled}) => ImportedComponent(
    id: id,
    name: name,
    location: location,
    code: code,
    metadata: metadata,
    enabled: enabled ?? this.enabled,
  );
}

/// 执行导入组件的数据源函数并归一结果。
/// tmdbBridge 非空时 Widget.tmdb.get 走 Dart 的 TMDB 客户端
/// （用设置里的 Key）；为空时组件调用会明确报错提示填 Key。
Future<List<ComponentItem>> runWidgetModule({
  required ImportedComponent component,
  required WidgetModule module,
  Map<String, dynamic> params = const {},
  JsRuntime? runtime,
  CodeHttpBridge? httpBridge,
  Future<Object?> Function(String path, Map<String, dynamic> params)?
  tmdbBridge,
  Map<String, String>? storage,
  void Function(Map<String, String>)? onStorageChanged,
}) async {
  if (module.requiresWebView) {
    throw const CodeSourceException(
      '该组件模块声明 requiresWebView，当前沙盒不支持 WebView 数据源',
    );
  }
  final bridge = JsBridge(
    httpBridge: httpBridge,
    storage: storage,
    onStorageChanged: onStorageChanged,
    extraHandler: (method, args) async {
      if (method == 'tmdb') {
        if (tmdbBridge == null) {
          throw const CodeSourceException(
            '该组件要用 TMDB 接口：先到设置 → TMDB 填你自己的 API Key',
          );
        }
        final path = '${args['path'] ?? ''}';
        final params = (args['params'] as Map?)?.cast<String, dynamic>() ?? {};
        return tmdbBridge(path, params);
      }
      return null;
    },
  );
  final executor = JsComponentExecutor(
    code: component.code,
    runtime: runtime,
    bridge: bridge,
  );
  try {
    // 参数默认值填充：constant/enumeration/input 的 value。
    final merged = <String, dynamic>{
      for (final p in module.params)
        if (p.value.isNotEmpty) p.name: p.value,
      ...params,
    };
    final raw = await executor.callFunction(module.functionName, merged);
    return normalizeWidgetItems(raw);
  } finally {
    await executor.dispose();
  }
}

/// Forward 条目归一：[{id,type,title,posterPath,backdropPath,releaseDate,
/// rating,description,genreTitle,link,mediaType}]，也兼容
/// {items:[...]} / {list:[...]} 包裹。
List<ComponentItem> normalizeWidgetItems(Object? raw) {
  Object? list = raw;
  if (raw is Map) {
    list = raw['items'] ?? raw['list'] ?? raw['data'] ?? raw['results'];
  }
  if (list is! List) {
    if (raw == null) return const [];
    throw const CodeSourceException('组件数据源返回的不是条目数组');
  }
  return [
    for (final e in list)
      if (e is Map)
        ComponentItem(
          id: '${e['id'] ?? ''}',
          title: '${e['title'] ?? e['name'] ?? ''}',
          subtitle: [
            '${e['genreTitle'] ?? ''}',
            '${e['releaseDate'] ?? ''}',
          ].where((s) => s.isNotEmpty).join(' · '),
          cover: '${e['posterPath'] ?? e['cover'] ?? e['pic'] ?? ''}',
          backdrop: '${e['backdropPath'] ?? ''}',
          rating:
              (e['rating'] as num?)?.toDouble() ??
              double.tryParse('${e['rating'] ?? ''}') ??
              0,
          description: '${e['description'] ?? e['overview'] ?? ''}',
          link: '${e['link'] ?? e['url'] ?? ''}',
          type: '${e['type'] ?? ''}',
          year: '${e['releaseDate'] ?? ''}'.length >= 4
              ? '${e['releaseDate']}'.substring(0, 4)
              : '',
        ),
  ].where((e) => e.title.isNotEmpty).toList();
}

// ---------------- 自定义页面 ----------------

/// 自定义页面定义：选中的内置数据源 id 与导入组件模块
/// （模块引用格式 `componentId:functionName`）。
class CustomPageDef {
  const CustomPageDef({
    required this.id,
    required this.name,
    this.builtinSourceIds = const [],
    this.componentModules = const [],
  });
  final String id;
  final String name;
  final List<String> builtinSourceIds;
  final List<String> componentModules;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'builtinSourceIds': builtinSourceIds,
    'componentModules': componentModules,
  };

  factory CustomPageDef.fromJson(Map<String, dynamic> j) => CustomPageDef(
    id: '${j['id'] ?? ''}',
    name: '${j['name'] ?? '自定义页面'}',
    builtinSourceIds: [
      for (final e in (j['builtinSourceIds'] as List? ?? const [])) '$e',
    ],
    componentModules: [
      for (final e in (j['componentModules'] as List? ?? const [])) '$e',
    ],
  );

  CustomPageDef copyWith({
    String? name,
    List<String>? builtinSourceIds,
    List<String>? componentModules,
  }) => CustomPageDef(
    id: id,
    name: name ?? this.name,
    builtinSourceIds: builtinSourceIds ?? this.builtinSourceIds,
    componentModules: componentModules ?? this.componentModules,
  );
}
