/// 统一播放请求与格式识别。所有源（db / TVBox / 直播 / 后续
/// Emby / Kazumi / HTML 嗅探）都产出 [PlayRequest] 进同一播放器。
library;

enum StreamKind {
  hls('HLS'),
  mp4('MP4/MOV'),
  mkv('MKV'),
  ts('TS'),
  flv('FLV'),
  webm('WebM'),
  audio('音频'),
  dash('DASH'),
  localFile('本地文件'),
  webPage('网页（需解析）'),
  unknown('未知流');

  const StreamKind(this.label);
  final String label;
}

class PlayRequest {
  const PlayRequest({
    required this.url,
    this.headers = const {},
    this.title = '',
    this.episodeName = '',
    this.sourceId = '',
    this.vodId = '',
    this.subtitleUrls = const [],
    this.isLive = false,
    this.startPosition = Duration.zero,
    this.poster = '',
    this.kind = StreamKind.unknown,
    this.needsParse = false,
    this.parseNote = '',
    this.badgeText = '',
    this.posterHeaders = const {},
  });

  final String url;

  /// Referer / User-Agent / Cookie 等请求头，透传给内核。
  final Map<String, String> headers;
  final String title;
  final String episodeName;
  final String sourceId;
  final String vodId;
  final List<String> subtitleUrls;
  final bool isLive;
  final Duration startPosition;
  final String poster;
  final StreamKind kind;

  /// true 表示这是需要 parse 解析的页面地址，本批不假装能播。
  final bool needsParse;
  final String parseNote;

  /// 媒体徽章文字（Emby 分辨率/HDR/音频规格），播放器透明无底显示。
  final String badgeText;

  /// 海报请求头（Emby 海报需要 token）。
  final Map<String, String> posterHeaders;

  String get userKey => '$sourceId:$vodId';

  PlayRequest copyWith({
    String? url,
    Map<String, String>? headers,
    String? episodeName,
    Duration? startPosition,
    StreamKind? kind,
    List<String>? subtitleUrls,
    String? badgeText,
    Map<String, String>? posterHeaders,
    bool? needsParse,
  }) => PlayRequest(
    url: url ?? this.url,
    headers: headers ?? this.headers,
    title: title,
    episodeName: episodeName ?? this.episodeName,
    sourceId: sourceId,
    vodId: vodId,
    subtitleUrls: subtitleUrls ?? this.subtitleUrls,
    isLive: isLive,
    startPosition: startPosition ?? this.startPosition,
    poster: poster,
    kind: kind ?? this.kind,
    needsParse: needsParse ?? this.needsParse,
    parseNote: parseNote,
    badgeText: badgeText ?? this.badgeText,
    posterHeaders: posterHeaders ?? this.posterHeaders,
  );

  /// 从直链构造，自动识别格式；网页地址标 needsParse。
  factory PlayRequest.direct(
    String url, {
    Map<String, String> headers = const {},
    String title = '',
    String episodeName = '',
    String sourceId = '',
    String vodId = '',
    bool isLive = false,
    Duration startPosition = Duration.zero,
    String poster = '',
    Map<String, String> posterHeaders = const {},
    String? contentType,
  }) {
    final kind = detectStreamKind(url, contentType: contentType);
    final parse = kind == StreamKind.webPage;
    return PlayRequest(
      url: url,
      headers: headers,
      title: title,
      episodeName: episodeName,
      sourceId: sourceId,
      vodId: vodId,
      isLive: isLive,
      startPosition: startPosition,
      poster: poster,
      kind: kind,
      needsParse: parse,
      posterHeaders: posterHeaders,
      parseNote: parse ? '这是网页地址，需要解析器嗅探真实流（待接解析层）' : '',
    );
  }
}

const _extKind = <String, StreamKind>{
  'm3u8': StreamKind.hls,
  'mpd': StreamKind.dash,
  'mp4': StreamKind.mp4,
  'mov': StreamKind.mp4,
  'm4v': StreamKind.mp4,
  'mkv': StreamKind.mkv,
  'ts': StreamKind.ts,
  'm2ts': StreamKind.ts,
  'flv': StreamKind.flv,
  'webm': StreamKind.webm,
  'avi': StreamKind.mkv,
  'wmv': StreamKind.mkv,
  'mp3': StreamKind.audio,
  'flac': StreamKind.audio,
  'aac': StreamKind.audio,
  'm4a': StreamKind.audio,
  'ogg': StreamKind.audio,
  'wav': StreamKind.audio,
  'opus': StreamKind.audio,
};

const _ctKind = <String, StreamKind>{
  'application/vnd.apple.mpegurl': StreamKind.hls,
  'application/x-mpegurl': StreamKind.hls,
  'audio/mpegurl': StreamKind.hls,
  'application/dash+xml': StreamKind.dash,
  'video/mp4': StreamKind.mp4,
  'video/quicktime': StreamKind.mp4,
  'video/x-matroska': StreamKind.mkv,
  'video/mp2t': StreamKind.ts,
  'video/x-flv': StreamKind.flv,
  'video/webm': StreamKind.webm,
  'audio/mpeg': StreamKind.audio,
  'audio/flac': StreamKind.audio,
  'audio/aac': StreamKind.audio,
  'audio/mp4': StreamKind.audio,
  'text/html': StreamKind.webPage,
};

/// 按扩展名 + Content-Type 识别流格式。
StreamKind detectStreamKind(String url, {String? contentType}) {
  if (contentType != null && contentType.isNotEmpty) {
    final ct = contentType.split(';').first.trim().toLowerCase();
    final k = _ctKind[ct];
    if (k != null) return k;
    if (ct.startsWith('audio/')) return StreamKind.audio;
    if (ct.startsWith('video/')) return StreamKind.unknown;
  }
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return StreamKind.unknown;
  if (uri.scheme == 'file' || uri.scheme.isEmpty) {
    final ext = _extension(uri.path);
    return _extKind[ext] ?? StreamKind.localFile;
  }
  final ext = _extension(uri.path);
  final byExt = _extKind[ext];
  if (byExt != null) return byExt;
  if (ext == 'html' ||
      ext == 'htm' ||
      ext == 'php' ||
      ext == 'asp' ||
      ext == 'aspx' ||
      ext == 'jsp') {
    return StreamKind.webPage;
  }
  // 无扩展名的 http 地址：可能是无后缀流，也可能是解析页。
  // 路径含 play/video/watch 等页面特征时按网页处理，其余先按未知流尝试直连。
  final path = uri.path.toLowerCase();
  if (path.contains('/play') ||
      path.contains('watch') ||
      path.contains('/vod') && path.contains('detail')) {
    return StreamKind.webPage;
  }
  return StreamKind.unknown;
}

String _extension(String path) {
  final seg = path.split('/').last;
  final dot = seg.lastIndexOf('.');
  if (dot < 0 || dot == seg.length - 1) return '';
  return seg.substring(dot + 1).toLowerCase();
}

/// 一集。
class Episode {
  const Episode(this.name, this.url);
  final String name;
  final String url;
}

/// 一条播放线路（$$$ 分隔的一段）。
class PlayLine {
  const PlayLine(this.name, this.episodes);
  final String name;
  final List<Episode> episodes;
}

/// 解析 TVBox / db 的选集串：
/// `第1集$url#第2集$url`，多线路用 `$$$` 分隔；
/// 线路名可由 [lineNames]（vod_play_from 以 $$$ 分隔）提供。
List<PlayLine> parsePlayLines(String vodPlayUrl, {String lineNames = ''}) {
  final text = vodPlayUrl.trim();
  if (text.isEmpty) return const [];
  final names = lineNames.split(r'$$$');
  final segments = text.split(r'$$$');
  final lines = <PlayLine>[];
  for (var i = 0; i < segments.length; i++) {
    final eps = <Episode>[];
    for (final part in segments[i].split('#')) {
      final p = part.trim();
      if (p.isEmpty) continue;
      final dollar = p.indexOf(r'$');
      if (dollar < 0) {
        eps.add(Episode(eps.isEmpty ? '正片' : '第${eps.length + 1}集', p));
      } else {
        final name = p.substring(0, dollar).trim();
        final url = p.substring(dollar + 1).trim();
        if (url.isEmpty) continue;
        eps.add(Episode(name.isEmpty ? '第${eps.length + 1}集' : name, url));
      }
    }
    if (eps.isEmpty) continue;
    final name = i < names.length && names[i].trim().isNotEmpty
        ? names[i].trim()
        : (segments.length > 1 ? '线路${lines.length + 1}' : '默认线路');
    lines.add(PlayLine(name, eps));
  }
  return lines;
}

/// 选集分组：超过 [groupSize] 集时按区间分组（100+ 集折叠展示）。
List<(String, List<Episode>)> groupEpisodes(
  List<Episode> eps, {
  int groupSize = 50,
}) {
  if (eps.length <= groupSize) return [('全部', eps)];
  final groups = <(String, List<Episode>)>[];
  for (var i = 0; i < eps.length; i += groupSize) {
    final end = (i + groupSize).clamp(0, eps.length);
    groups.add(('${i + 1}-$end', eps.sublist(i, end)));
  }
  return groups;
}
