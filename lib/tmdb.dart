/// TMDB 客户端与刮削匹配（第三批真接）。
/// - 接口地址/API Key/代理/图片代理来自设置，Key 由 Clara 自己填，
///   禁止把任何 Key 写进代码/文档/汇报。
/// - 代理填域名自动补 /3（API）或 /t/p（图片），完整路径原样用。
/// - 刮削只在可靠匹配时覆盖源信息，不确定保留源信息（见 matchConfidence）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'media_name.dart';

/// 把用户填的地址归一：补 https、去尾斜杠、纯域名补后缀路径。
String resolveTmdbBase(String input, String suffix) {
  var base = input.trim();
  if (base.isEmpty) return '';
  if (!base.startsWith('http://') && !base.startsWith('https://')) {
    base = 'https://$base';
  }
  base = base.replaceAll(RegExp(r'/+$'), '');
  final uri = Uri.parse(base);
  if (uri.path.isEmpty || uri.path == '/') {
    base = '$base$suffix';
  }
  return base;
}

class TmdbConfig {
  const TmdbConfig({
    this.apiBase = 'https://api.themoviedb.org/3',
    this.apiKey = '',
    this.apiProxy = '',
    this.imageProxy = '',
    this.languageRegion = 'zh-CN',
  });

  final String apiBase;
  final String apiKey;
  final String apiProxy;
  final String imageProxy;
  final String languageRegion;

  bool get hasKey => apiKey.trim().isNotEmpty;

  String get resolvedApiBase => apiProxy.trim().isNotEmpty
      ? resolveTmdbBase(apiProxy, '/3')
      : resolveTmdbBase(apiBase, '/3');

  String get resolvedImageBase => imageProxy.trim().isNotEmpty
      ? resolveTmdbBase(imageProxy, '/t/p')
      : 'https://image.tmdb.org/t/p';

  String imageUrl(String? path, {String size = 'w500'}) {
    if (path == null || path.isEmpty) return '';
    final p = path.startsWith('/') ? path : '/$path';
    return '$resolvedImageBase/$size$p';
  }

  String get language => languageRegion;
  String get region {
    final parts = languageRegion.split('-');
    return parts.length > 1 ? parts.last.toUpperCase() : '';
  }
}

enum TmdbErrorKind {
  noKey,
  invalidKey,
  proxyUnreachable,
  rateLimited,
  timeout,
  server,
  badResponse,
  unknown,
}

class TmdbException implements Exception {
  const TmdbException(this.kind, this.message, {this.statusCode});
  final TmdbErrorKind kind;
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

class TmdbTitle {
  const TmdbTitle({
    required this.id,
    required this.mediaType,
    required this.title,
    this.originalTitle = '',
    this.overview = '',
    this.posterPath = '',
    this.backdropPath = '',
    this.year,
    this.rating = 0,
    this.popularity = 0,
    this.cast = const [],
    this.episodeCount,
    this.seasonCount,
    this.genres = const [],
  });

  final int id;

  /// movie / tv
  final String mediaType;
  final String title;
  final String originalTitle;
  final String overview;
  final String posterPath;
  final String backdropPath;
  final int? year;
  final double rating;
  final double popularity;
  final List<String> cast;
  final int? episodeCount;
  final int? seasonCount;
  final List<String> genres;

  bool get isTv => mediaType == 'tv';

  factory TmdbTitle.fromJson(
    Map<String, dynamic> j, {
    String? fallbackMediaType,
  }) {
    final type = '${j['media_type'] ?? fallbackMediaType ?? ''}';
    final date = '${j['release_date'] ?? j['first_air_date'] ?? ''}';
    final castRaw = (j['credits'] as Map?)?['cast'];
    return TmdbTitle(
      id: ((j['id'] ?? 0) as num).toInt(),
      mediaType: type.isEmpty ? 'movie' : type,
      title: '${j['title'] ?? j['name'] ?? ''}',
      originalTitle: '${j['original_title'] ?? j['original_name'] ?? ''}',
      overview: '${j['overview'] ?? ''}',
      posterPath: '${j['poster_path'] ?? ''}',
      backdropPath: '${j['backdrop_path'] ?? ''}',
      year: date.length >= 4 ? int.tryParse(date.substring(0, 4)) : null,
      rating: ((j['vote_average'] ?? 0) as num).toDouble(),
      popularity: ((j['popularity'] ?? 0) as num).toDouble(),
      cast: [
        if (castRaw is List)
          for (final e in castRaw.take(12))
            if (e is Map && '${e['name'] ?? ''}'.isNotEmpty) '${e['name']}',
      ],
      episodeCount: (j['number_of_episodes'] as num?)?.toInt(),
      seasonCount: (j['number_of_seasons'] as num?)?.toInt(),
      genres: [
        if (j['genres'] is List)
          for (final e in j['genres'] as List)
            if (e is Map && '${e['name'] ?? ''}'.isNotEmpty) '${e['name']}',
      ],
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'mediaType': mediaType,
    'title': title,
    'originalTitle': originalTitle,
    'overview': overview,
    'posterPath': posterPath,
    'backdropPath': backdropPath,
    'year': year,
    'rating': rating,
    'popularity': popularity,
    'cast': cast,
    'episodeCount': episodeCount,
    'seasonCount': seasonCount,
    'genres': genres,
  };

  factory TmdbTitle.fromCacheJson(Map<String, dynamic> j) => TmdbTitle(
    id: ((j['id'] ?? 0) as num).toInt(),
    mediaType: '${j['mediaType'] ?? 'movie'}',
    title: '${j['title'] ?? ''}',
    originalTitle: '${j['originalTitle'] ?? ''}',
    overview: '${j['overview'] ?? ''}',
    posterPath: '${j['posterPath'] ?? ''}',
    backdropPath: '${j['backdropPath'] ?? ''}',
    year: (j['year'] as num?)?.toInt(),
    rating: ((j['rating'] ?? 0) as num).toDouble(),
    popularity: ((j['popularity'] ?? 0) as num).toDouble(),
    cast: [for (final e in (j['cast'] as List? ?? const [])) '$e'],
    episodeCount: (j['episodeCount'] as num?)?.toInt(),
    seasonCount: (j['seasonCount'] as num?)?.toInt(),
    genres: [for (final e in (j['genres'] as List? ?? const [])) '$e'],
  );
}

/// 刮削匹配结果：confidence 0-1，reliable 才允许覆盖源信息。
class ScrapeMatch {
  const ScrapeMatch({
    required this.title,
    required this.confidence,
    required this.reliable,
    required this.reason,
  });
  final TmdbTitle title;
  final double confidence;
  final bool reliable;
  final String reason;
}

/// 置信度逻辑（写清并单测）：
/// - 片名或原名归一后完全相等 +0.72；互相包含 +0.42；都不沾边 0 分直接排除。
/// - 年份：相等 +0.22；差 1 年 +0.08；差 ≥2 年 −0.30；任一未知 +0.04。
/// - 类型提示（movie/tv）相符 +0.06，不符 −0.10。
/// - 热度只做同分微调，上限 +0.02。
/// - 可靠 = 置信度 ≥0.82 且领先第二名 ≥0.08（防同名不同片误刮）。
ScrapeMatch? matchConfidence(
  String queryTitle, {
  int? queryYear,
  String? mediaTypeHint,
  required List<TmdbTitle> candidates,
}) {
  final q = normalizeTitle(queryTitle);
  if (q.isEmpty || candidates.isEmpty) return null;
  final scored = <(TmdbTitle, double, String)>[];
  for (final c in candidates) {
    final names = {
      normalizeTitle(c.title),
      if (c.originalTitle.isNotEmpty) normalizeTitle(c.originalTitle),
    };
    double score;
    String reason;
    if (names.contains(q)) {
      score = 0.72;
      reason = '片名完全匹配';
    } else if (names.any((n) => n.contains(q) || q.contains(n))) {
      score = 0.42;
      reason = '片名部分匹配';
    } else {
      continue;
    }
    if (queryYear != null && c.year != null) {
      final diff = (queryYear - c.year!).abs();
      if (diff == 0) {
        score += 0.22;
        reason += '、年份一致';
      } else if (diff == 1) {
        score += 0.08;
        reason += '、年份差 1 年';
      } else {
        score -= 0.30;
        reason += '、年份差 $diff 年';
      }
    } else {
      score += 0.04;
    }
    if (mediaTypeHint != null && mediaTypeHint.isNotEmpty) {
      if (c.mediaType == mediaTypeHint) {
        score += 0.06;
      } else {
        score -= 0.10;
        reason += '、类型不符';
      }
    }
    score += (c.popularity.clamp(0, 100) / 100) * 0.02;
    scored.add((c, score.clamp(0, 1), reason));
  }
  if (scored.isEmpty) return null;
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  final best = scored.first;
  final margin = scored.length > 1 ? best.$2 - scored[1].$2 : 1.0;
  final reliable = best.$2 >= 0.82 && margin >= 0.08;
  return ScrapeMatch(
    title: best.$1,
    confidence: best.$2,
    reliable: reliable,
    reason: reliable
        ? best.$3
        : '${best.$3}；置信度 ${(best.$2 * 100).round()}%'
              '${margin < 0.08 ? '，与第二名太接近' : ''}，不确定，保留源信息',
  );
}

/// 刮削缓存条目：记住匹配结果 + 海报/剧照本地文件（store 负责落盘）。
class TmdbCacheEntry {
  TmdbCacheEntry({
    required this.key,
    required this.title,
    required this.confidence,
    required this.reliable,
    this.posterFile = '',
    this.backdropFile = '',
    DateTime? fetchedAt,
  }) : fetchedAt = fetchedAt ?? DateTime.now();

  final String key;
  TmdbTitle title;
  double confidence;
  bool reliable;
  String posterFile;
  String backdropFile;
  DateTime fetchedAt;

  /// 连载剧集缓存过期（7 天）需刷新分集信息。
  bool get isStale =>
      title.isTv && DateTime.now().difference(fetchedAt).inDays >= 7;

  Map<String, dynamic> toJson() => {
    'key': key,
    'title': title.toJson(),
    'confidence': confidence,
    'reliable': reliable,
    'posterFile': posterFile,
    'backdropFile': backdropFile,
    'fetchedAt': fetchedAt.toIso8601String(),
  };

  factory TmdbCacheEntry.fromJson(Map<String, dynamic> j) => TmdbCacheEntry(
    key: '${j['key'] ?? ''}',
    title: TmdbTitle.fromCacheJson(
      (j['title'] as Map? ?? const {}).cast<String, dynamic>(),
    ),
    confidence: ((j['confidence'] ?? 0) as num).toDouble(),
    reliable: (j['reliable'] ?? false) as bool,
    posterFile: '${j['posterFile'] ?? ''}',
    backdropFile: '${j['backdropFile'] ?? ''}',
    fetchedAt: DateTime.tryParse('${j['fetchedAt'] ?? ''}'),
  );
}

String tmdbCacheKey(String title, {int? year, String? mediaTypeHint}) =>
    '${normalizeTitle(title)}|${year ?? ''}|${mediaTypeHint ?? ''}';

class TmdbClient {
  TmdbClient(this.config, {http.Client? httpClient})
    : _http = httpClient ?? http.Client();

  final TmdbConfig config;
  final http.Client _http;

  Future<dynamic> _get(String path, [Map<String, String>? query]) async {
    if (!config.hasKey) {
      throw const TmdbException(
        TmdbErrorKind.noKey,
        '还没有填 TMDB API Key：到设置 → TMDB 里填你自己的 Key',
      );
    }
    final uri = Uri.parse('${config.resolvedApiBase}$path').replace(
      queryParameters: {
        'api_key': config.apiKey.trim(),
        'language': config.language,
        if (config.region.isNotEmpty) 'region': config.region,
        ...?query,
      },
    );
    http.Response resp;
    try {
      resp = await _http.get(uri).timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw TmdbException(
        TmdbErrorKind.timeout,
        config.apiProxy.trim().isNotEmpty
            ? 'TMDB 代理连接超时：代理地址可能不通，换一个或留空直连'
            : 'TMDB 连接超时：当前网络可能连不上官方接口，可在设置里填 API 代理',
      );
    } on SocketException catch (e) {
      throw TmdbException(
        TmdbErrorKind.proxyUnreachable,
        config.apiProxy.trim().isNotEmpty
            ? 'TMDB 代理连不上（${e.message}）：检查代理地址'
            : '连不上 TMDB（${e.message}）：当前网络可能需要代理',
      );
    } on http.ClientException catch (e) {
      throw TmdbException(
        TmdbErrorKind.proxyUnreachable,
        'TMDB 请求失败：${e.message}',
      );
    }
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw TmdbException(
        TmdbErrorKind.invalidKey,
        'TMDB API Key 无效（${resp.statusCode}）：检查设置里的 Key 是否填对',
        statusCode: resp.statusCode,
      );
    }
    if (resp.statusCode == 429) {
      throw const TmdbException(
        TmdbErrorKind.rateLimited,
        'TMDB 请求太频繁被限流（429），稍等一会儿再试',
        statusCode: 429,
      );
    }
    if (resp.statusCode >= 500) {
      throw TmdbException(
        TmdbErrorKind.server,
        'TMDB 服务器错误（${resp.statusCode}），稍后再试',
        statusCode: resp.statusCode,
      );
    }
    if (resp.statusCode >= 400) {
      throw TmdbException(
        TmdbErrorKind.badResponse,
        'TMDB 响应异常（${resp.statusCode}）',
        statusCode: resp.statusCode,
      );
    }
    try {
      return jsonDecode(utf8.decode(resp.bodyBytes));
    } on FormatException {
      throw const TmdbException(
        TmdbErrorKind.badResponse,
        'TMDB 返回的不是 JSON：接口/代理地址可能填错',
      );
    }
  }

  List<TmdbTitle> _results(dynamic data, {String? fallbackMediaType}) {
    if (data is! Map) return const [];
    final list = data['results'];
    if (list is! List) return const [];
    return [
      for (final e in list)
        if (e is Map)
          TmdbTitle.fromJson(
            e.cast<String, dynamic>(),
            fallbackMediaType: fallbackMediaType,
          ),
    ].where((t) => t.title.isNotEmpty).toList();
  }

  Future<void> testConnection() async {
    await _get('/configuration');
  }

  Future<List<TmdbTitle>> trending() async =>
      _results(await _get('/trending/all/week'));
  Future<List<TmdbTitle>> popularMovies() async =>
      _results(await _get('/movie/popular'), fallbackMediaType: 'movie');
  Future<List<TmdbTitle>> popularTv() async =>
      _results(await _get('/tv/popular'), fallbackMediaType: 'tv');
  Future<List<TmdbTitle>> search(String query) async =>
      _results(await _get('/search/multi', {'query': query}));

  // 组件引擎内置数据源（B 组）复用同一客户端与 Key/代理设置。
  Future<List<TmdbTitle>> nowPlaying() async =>
      _results(await _get('/movie/now_playing'), fallbackMediaType: 'movie');
  Future<List<TmdbTitle>> upcoming() async =>
      _results(await _get('/movie/upcoming'), fallbackMediaType: 'movie');
  Future<List<TmdbTitle>> airingToday() async =>
      _results(await _get('/tv/airing_today'), fallbackMediaType: 'tv');
  Future<List<TmdbTitle>> onTheAir() async =>
      _results(await _get('/tv/on_the_air'), fallbackMediaType: 'tv');
  Future<List<TmdbTitle>> topRatedMovies() async =>
      _results(await _get('/movie/top_rated'), fallbackMediaType: 'movie');

  /// 组件 Widget.tmdb.get(path, params) 的桥：任意 TMDB GET 路径，
  /// 返回原始 JSON（Key/代理仍走设置，不暴露给 JS）。
  Future<dynamic> getRaw(String path, [Map<String, String>? query]) =>
      _get(path.startsWith('/') ? path : '/$path', query);

  Future<TmdbTitle> detail(int id, String mediaType) async {
    final data = await _get('/$mediaType/$id', {
      'append_to_response': 'credits',
    });
    if (data is Map) {
      return TmdbTitle.fromJson(
        data.cast<String, dynamic>(),
        fallbackMediaType: mediaType,
      );
    }
    throw const TmdbException(TmdbErrorKind.badResponse, 'TMDB 详情格式不对');
  }

  /// 刮削一条：搜索候选 → 置信度匹配 → 可靠时拉详情补演员/分集。
  /// 不可靠也返回 match（reliable=false），由调用方保留源信息并缓存结论。
  Future<ScrapeMatch?> scrape(
    String title, {
    int? year,
    String? mediaTypeHint,
  }) async {
    final candidates = await search(title);
    final match = matchConfidence(
      title,
      queryYear: year,
      mediaTypeHint: mediaTypeHint,
      candidates: candidates,
    );
    if (match == null || !match.reliable) return match;
    try {
      final full = await detail(match.title.id, match.title.mediaType);
      return ScrapeMatch(
        title: full,
        confidence: match.confidence,
        reliable: true,
        reason: match.reason,
      );
    } on TmdbException {
      return match; // 详情拉不到就用搜索结果，不丢已可靠的匹配。
    }
  }

  /// 预告视频列表（/{movie|tv}/{id}/videos）：海报视频预览用。
  /// 先按资料语言拉，拉不到预告再补拉英文（中文预告常缺失）。
  Future<List<TmdbVideo>> videos(int id, String mediaType) async {
    final data = await _get('/$mediaType/$id/videos');
    var list = parseTmdbVideos(data);
    if (pickTmdbTrailer(list) == null && config.language != 'en-US') {
      try {
        final en = await _get('/$mediaType/$id/videos', {'language': 'en-US'});
        list = [...list, ...parseTmdbVideos(en)];
      } on TmdbException {
        // 英文补拉失败就用已有的，不阻塞预览回退海报。
      }
    }
    return list;
  }
}

/// TMDB 预告视频条目（site 多为 YouTube，key 为视频 id）。
class TmdbVideo {
  const TmdbVideo({
    required this.key,
    required this.site,
    required this.type,
    this.name = '',
    this.official = false,
    this.language = '',
  });

  final String key;
  final String site;
  final String type;
  final String name;
  final bool official;
  final String language;

  bool get isYouTube => site.toLowerCase() == 'youtube';
  bool get isVimeo => site.toLowerCase() == 'vimeo';

  /// 静音自动播放的嵌入地址；不支持的站点返回空（调用方保留海报）。
  String get embedUrl {
    if (isYouTube) {
      return 'https://www.youtube.com/embed/$key'
          '?autoplay=1&mute=1&playsinline=1&controls=0'
          '&loop=1&playlist=$key&rel=0&modestbranding=1';
    }
    if (isVimeo) {
      return 'https://player.vimeo.com/video/$key'
          '?autoplay=1&muted=1&loop=1&background=1';
    }
    return '';
  }
}

/// 解析 videos 接口 JSON（纯函数，可单测）。
List<TmdbVideo> parseTmdbVideos(dynamic data) {
  if (data is! Map) return const [];
  final results = data['results'];
  if (results is! List) return const [];
  return [
    for (final e in results)
      if (e is Map && '${e['key'] ?? ''}'.isNotEmpty)
        TmdbVideo(
          key: '${e['key']}',
          site: '${e['site'] ?? ''}',
          type: '${e['type'] ?? ''}',
          name: '${e['name'] ?? ''}',
          official: (e['official'] ?? false) as bool,
          language: '${e['iso_639_1'] ?? ''}',
        ),
  ];
}

/// 挑最适合静音预览的预告（纯函数）：只认 YouTube/Vimeo 可嵌入站点，
/// Trailer > Teaser > Clip，官方优先，中文优先于英文。
TmdbVideo? pickTmdbTrailer(List<TmdbVideo> videos) {
  final playable = videos.where((v) => v.embedUrl.isNotEmpty).toList();
  if (playable.isEmpty) return null;
  int score(TmdbVideo v) {
    var s = switch (v.type) {
      'Trailer' => 40,
      'Teaser' => 30,
      'Clip' => 10,
      _ => 0,
    };
    if (v.official) s += 8;
    if (v.language == 'zh') s += 5;
    if (v.isYouTube) s += 2;
    return s;
  }

  playable.sort((a, b) => score(b).compareTo(score(a)));
  return playable.first;
}
