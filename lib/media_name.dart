/// 媒体文件名解析：从 WebDAV/本地常见命名提取片名、年份、季集，
/// 剥离分辨率/编码/来源等噪音。纯 Dart，可单测。
library;

class ParsedMediaName {
  const ParsedMediaName({
    required this.title,
    this.year,
    this.season,
    this.episode,
    this.badges = const [],
  });

  final String title;
  final int? year;
  final int? season;
  final int? episode;

  /// 从文件名识别的规格徽章（1080p / WEB-DL / x265 / HDR 等）。
  final List<String> badges;

  bool get isEpisode => episode != null;

  String get episodeLabel {
    if (episode == null) return '';
    final ep = episode.toString().padLeft(2, '0');
    return season != null
        ? 'S${season.toString().padLeft(2, '0')}E$ep'
        : '第$episode集';
  }

  /// 同剧分组键：片名归一 + 季。
  String get seriesKey => '${normalizeTitle(title)}|${season ?? 0}';
}

/// 标题归一：小写、去空格标点、去常见后缀，供匹配/分组/搜索。
String normalizeTitle(String input) {
  var s = input.toLowerCase().trim();
  s = s.replaceAll(RegExp(r'[\s\-_·:：,，.。!！?？\(\)（）\[\]「」『』"“”‘’/\\|]+'), '');
  return s;
}

const _noisePatterns = <(String, String)>[
  (r'2160p|4k|uhd', '4K'),
  (r'1080p', '1080p'),
  (r'720p', '720p'),
  (r'480p', '480p'),
  (r'web[-]?dl', 'WEB-DL'),
  (r'webrip', 'WEBRip'),
  (r'blu[-]?ray|bdrip|brrip', 'BluRay'),
  (r'remux', 'Remux'),
  (r'hdr10\+|hdr10|hdr', 'HDR'),
  (r'dolby[.]?vision|dovi|\bdv\b', 'Dolby Vision'),
  (r'atmos', 'Atmos'),
  (r'x265|h[.]?265|hevc', 'x265'),
  (r'x264|h[.]?264|avc', 'x264'),
  (r'\b10bit\b', '10bit'),
  (r'dts[-]?hd', 'DTS-HD'),
  (r'\bdts\b', 'DTS'),
  (r'truehd', 'TrueHD'),
  (r'\baac\b', 'AAC'),
  (r'\bflac\b', 'FLAC'),
  (r'5\.1', '5.1'),
  (r'7\.1', '7.1'),
];

const _noiseWords = [
  '中字',
  '中英字幕',
  '双字',
  '国语',
  '粤语',
  '日语',
  '英语',
  '韩语',
  '完整版',
  '未删减',
  '高清',
  '超清',
  '蓝光',
  '原盘',
  '内封字幕',
  '外挂字幕',
  '简繁',
  '繁体',
  '简体',
  '字幕组',
  '压制',
  '转载',
  '首发',
  '完结',
  '更新',
  'hdtv',
  'dvdrip',
  'hdrip',
  'cam',
  'ts版',
  'tc版',
  'proper',
  'repack',
  'internal',
  'limited',
  'extended',
  'uncut',
  'multi',
  'subs',
  'subbed',
  'amzn',
  'nf',
  'dsnp',
  'hmax',
  'atvp',
  'pcok',
  'hulu',
  'imax',
  'ddp',
  'dd',
  'ac3',
  'eac3',
  'mp3',
  'opus',
  'av1',
  'vp9',
  '60fps',
  '120fps',
  'sdr',
  'hlg',
];

ParsedMediaName parseMediaFileName(String fileName) {
  var name = fileName.trim();
  // 去扩展名（只去最后一段已知媒体/字幕扩展）。
  name = name.replaceAll(
    RegExp(
      r'\.(mp4|mkv|ts|m2ts|flv|webm|mov|avi|wmv|mp3|flac|aac|m4a|ogg|wav|srt|ass|ssa|vtt|sup)$',
      caseSensitive: false,
    ),
    '',
  );

  final badges = <String>[];
  final lower = name.toLowerCase();
  for (final (pattern, label) in _noisePatterns) {
    if (RegExp(pattern, caseSensitive: false).hasMatch(lower) &&
        !badges.contains(label)) {
      badges.add(label);
    }
  }

  int? season;
  int? episode;
  var work = name;

  // 季集：S01E02 / S1E2
  var m = RegExp(r'[Ss](\d{1,2})[Ee](\d{1,4})').firstMatch(work);
  if (m != null) {
    season = int.parse(m.group(1)!);
    episode = int.parse(m.group(2)!);
    work = work.replaceAll(m.group(0)!, ' ');
  }
  // 第02集 / 第2话 / 第02期 / 第02回
  m ??= RegExp(r'第\s*(\d{1,4})\s*[集话期回]').firstMatch(work);
  if (m != null && episode == null) {
    episode = int.parse(m.group(1)!);
    work = work.replaceAll(m.group(0)!, ' ');
  }
  // EP02 / E02（独立 token，避免误伤英文片名里的字母）
  if (episode == null) {
    m = RegExp(
      r'(^|[^A-Za-z0-9])(?:EP|E)\s?(\d{1,4})(?![0-9])',
      caseSensitive: false,
    ).firstMatch(work);
    if (m != null) {
      episode = int.parse(m.group(2)!);
      work = work.replaceAll(m.group(0)!, ' ');
    }
  }
  // [02] / 【02】纯数字括号集数
  if (episode == null) {
    m = RegExp(r'[\[【]\s*(\d{1,4})\s*[\]】]').firstMatch(work);
    if (m != null) {
      episode = int.parse(m.group(1)!);
      work = work.replaceAll(m.group(0)!, ' ');
    }
  }
  // 季：Season 2 / 第2季 / S02（无集数时）
  if (season == null) {
    m = RegExp(
      r'(?:Season\s*(\d{1,2})|第\s*(\d{1,2})\s*季)',
      caseSensitive: false,
    ).firstMatch(work);
    if (m != null) {
      season = int.parse(m.group(1) ?? m.group(2)!);
      work = work.replaceAll(m.group(0)!, ' ');
    }
  }

  // 年份（1900-2099，优先括号内或独立 token）。
  int? year;
  m = RegExp(r'(^|[^0-9])((?:19|20)\d{2})(?![0-9])').firstMatch(work);
  if (m != null) {
    final y = int.parse(m.group(2)!);
    // 避免把集数/年份混淆：年份后面紧跟集字样时不取（上面已处理集数）。
    year = y;
    work = work.replaceAll(m.group(0)!, ' ');
  }

  // 去括号组：[1080p][字幕组]【中字】(2024) 等整组去掉；
  // 但保留纯标题括号内容（如「【片名】」在开头且无噪音时取其内容）。
  work = work.replaceAllMapped(RegExp(r'[\[【\(（]([^\]】\)）]*)[\]】\)）]'), (
    match,
  ) {
    final inner = match.group(1)!.trim();
    final innerLower = inner.toLowerCase();
    final isNoise =
        inner.isEmpty ||
        RegExp(r'^\d+$').hasMatch(inner) ||
        _noisePatterns.any(
          (p) => RegExp(p.$1, caseSensitive: false).hasMatch(innerLower),
        ) ||
        _noiseWords.any((w) => innerLower.contains(w));
    return isNoise ? ' ' : ' $inner ';
  });

  // 分隔符统一为空格，剥离噪音词与规格 token。
  work = work.replaceAll(RegExp(r'[._]+'), ' ');
  for (final (pattern, _) in _noisePatterns) {
    work = work.replaceAll(RegExp(pattern, caseSensitive: false), ' ');
  }
  for (final w in _noiseWords) {
    final isAscii = RegExp(r'^[a-z0-9]+$').hasMatch(w);
    work = work.replaceAll(
      isAscii
          ? RegExp(r'\b' + RegExp.escape(w) + r'\b', caseSensitive: false)
          : RegExp(RegExp.escape(w)),
      ' ',
    );
  }
  // 发布组尾巴：-GROUP / @GROUP（全大写字母数字短串在结尾）。
  work = work.replaceAll(RegExp(r'[-@][A-Za-z0-9]{2,12}\s*$'), ' ');
  // 残留纯数字 token（码率/大小等）与多余符号。
  work = work.replaceAll(RegExp(r'(^|\s)\d{3,}(?=\s|$)'), ' ');
  work = work.replaceAll(RegExp(r'\s+'), ' ').trim();
  work = work.replaceAll(RegExp(r'^[-–—:：·\s\[\]【】()（）]+|[-–—:：·\s\[\]【】()（）]+$'), '');

  // 尾部孤立集数：片名 - 02 / 片名 02（前面已识别季集时不再取）。
  if (episode == null) {
    m = RegExp(r'^(.*?)[\s\-–—]+(\d{1,4})$').firstMatch(work);
    if (m != null && m.group(1)!.trim().isNotEmpty) {
      final n = int.parse(m.group(2)!);
      // 数字像年份已在上面处理；这里只认 1-999 的集数。
      if (n >= 1 && n <= 999) {
        episode = n;
        work = m.group(1)!.trim();
      }
    }
  }

  if (work.isEmpty) work = name;
  return ParsedMediaName(
    title: work,
    year: year,
    season: season,
    episode: episode,
    badges: badges,
  );
}
