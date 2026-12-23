/// 本地导入核心：多选文件识别路由、文件夹递归扫描、ZIP 安全解压与
/// 包类型识别（TVBox / drpy-node DS / PHP 源包）、本地媒体条目模型。
/// 纯逻辑 + dart:io，可单测；UI 在 local_pages.dart。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'media_name.dart';
import 'models.dart';
import 'parsers.dart';
import 'play_request.dart';
import 'webdav.dart'
    show videoExtensions, audioExtensions, subtitleExtensions, imageExtensions;

enum LocalFileKind {
  dbLibrary('db 片库'),
  tvboxConfig('TVBox 配置'),
  liveList('直播列表'),
  htmlPage('HTML 网页'),
  codePy('Py 源'),
  codeJs('JS 源'),
  codePhp('PHP 源'),
  jsonConfig('JSON 配置'),
  video('本地视频'),
  audio('本地音频'),
  subtitle('字幕'),
  image('图片'),
  zipPackage('ZIP 本地包'),
  unknown('未知文件');

  const LocalFileKind(this.label);
  final String label;
}

String _extOf(String name) {
  final e = p.extension(name).toLowerCase();
  return e.startsWith('.') ? e.substring(1) : e;
}

/// 按扩展名 + 内容样本识别本地文件类型，路由到对应导入流程。
/// [sample] 为文件开头文本（json/txt/m3u/html 判断用，可空）。
LocalFileKind classifyLocalFile(String fileName, {String sample = ''}) {
  final ext = _extOf(fileName);
  final head = sample.trimLeft();
  switch (ext) {
    case 'db':
    case 'sqlite':
    case 'sqlite3':
      return LocalFileKind.dbLibrary;
    case 'zip':
      return LocalFileKind.zipPackage;
    case 'py':
      return LocalFileKind.codePy;
    case 'php':
      return LocalFileKind.codePhp;
    case 'js':
    case 'mjs':
      return LocalFileKind.codeJs;
    case 'html':
    case 'htm':
      return LocalFileKind.htmlPage;
    case 'm3u':
    case 'm3u8':
      // m3u8 也可能是单条 HLS 播放列表；含 EXTINF 频道结构才算直播表，
      // 否则按视频直链文件处理（播放器直接打开）。
      if (head.contains('#EXTINF') || ext == 'm3u') {
        return LocalFileKind.liveList;
      }
      return LocalFileKind.video;
    case 'json':
      if (head.contains('"sites"')) return LocalFileKind.tvboxConfig;
      return LocalFileKind.jsonConfig;
    case 'txt':
      if (head.contains(',#genre#') ||
          head.contains('#EXTINF') ||
          _looksLikeTxtLive(head)) {
        return LocalFileKind.liveList;
      }
      return LocalFileKind.unknown;
  }
  if (videoExtensions.contains(ext)) return LocalFileKind.video;
  if (audioExtensions.contains(ext)) return LocalFileKind.audio;
  if (subtitleExtensions.contains(ext)) return LocalFileKind.subtitle;
  if (imageExtensions.contains(ext)) return LocalFileKind.image;
  // 无扩展名靠内容猜。
  if (head.startsWith('{') && head.contains('"sites"')) {
    return LocalFileKind.tvboxConfig;
  }
  if (head.toLowerCase().startsWith('<!doctype html') ||
      head.toLowerCase().startsWith('<html')) {
    return LocalFileKind.htmlPage;
  }
  if (head.contains('#EXTM3U')) return LocalFileKind.liveList;
  return LocalFileKind.unknown;
}

bool _looksLikeTxtLive(String head) {
  var hits = 0;
  for (final line in head.split('\n').take(30)) {
    final t = line.trim();
    final comma = t.indexOf(',');
    if (comma > 0 && t.substring(comma + 1).trim().startsWith('http')) {
      hits++;
    }
  }
  return hits >= 2;
}

/// 代码/配置源对应的 SourceType（引擎批次接通，导入先完整存档）。
SourceType? sourceTypeForKind(LocalFileKind kind) => switch (kind) {
  LocalFileKind.dbLibrary => SourceType.dbLibrary,
  LocalFileKind.tvboxConfig => SourceType.tvbox,
  LocalFileKind.liveList => SourceType.live,
  LocalFileKind.htmlPage => SourceType.html,
  LocalFileKind.codePy => SourceType.codePy,
  LocalFileKind.codeJs => SourceType.codeJs,
  LocalFileKind.codePhp => SourceType.codePhp,
  LocalFileKind.zipPackage => SourceType.zipPackage,
  LocalFileKind.video || LocalFileKind.audio => SourceType.localFile,
  _ => null,
};

// ---------------- 本地媒体条目 ----------------

class LocalMediaEntry {
  const LocalMediaEntry({
    required this.path,
    required this.name,
    required this.kind,
    this.size = 0,
    this.modified,
    this.relativePath = '',
  });

  final String path;
  final String name;
  final LocalFileKind kind;
  final int size;
  final DateTime? modified;

  /// 相对挂载根的路径（文件夹/ZIP 浏览分组用）。
  final String relativePath;

  String get extension => _extOf(name);
  bool get isPlayable =>
      kind == LocalFileKind.video || kind == LocalFileKind.audio;
  bool get isSubtitle => kind == LocalFileKind.subtitle;
  bool get isImage => kind == LocalFileKind.image;
  ParsedMediaName get parsed => parseMediaFileName(name);

  Map<String, dynamic> toJson() => {
    'path': path,
    'name': name,
    'kind': kind.name,
    'size': size,
    'modified': modified?.toIso8601String(),
    'relativePath': relativePath,
  };

  factory LocalMediaEntry.fromJson(Map<String, dynamic> j) => LocalMediaEntry(
    path: '${j['path'] ?? ''}',
    name: '${j['name'] ?? ''}',
    kind: LocalFileKind.values.firstWhere(
      (e) => e.name == j['kind'],
      orElse: () => LocalFileKind.unknown,
    ),
    size: ((j['size'] ?? 0) as num).toInt(),
    modified: DateTime.tryParse('${j['modified'] ?? ''}'),
    relativePath: '${j['relativePath'] ?? ''}',
  );

  PlayRequest toPlayRequest({
    required String sourceId,
    List<LocalMediaEntry> siblings = const [],
    String poster = '',
    Duration startPosition = Duration.zero,
  }) {
    final subs = matchLocalSubtitles(this, siblings);
    return PlayRequest.direct(
      path,
      title: parsed.title,
      episodeName: parsed.episodeLabel,
      sourceId: sourceId,
      vodId: path,
      poster: poster,
      startPosition: startPosition,
    ).copyWith(
      subtitleUrls: [for (final s in subs) s.path],
      badgeText: parsed.badges.join(' · '),
    );
  }
}

List<LocalMediaEntry> matchLocalSubtitles(
  LocalMediaEntry video,
  List<LocalMediaEntry> siblings,
) {
  final subs = siblings.where((e) => e.isSubtitle).toList();
  String baseOf(String name) => p.basenameWithoutExtension(name).toLowerCase();
  final videoBase = baseOf(video.name);
  final vp = video.parsed;
  int score(LocalMediaEntry sub) {
    final sb = baseOf(sub.name);
    var s = 0;
    if (sb == videoBase) s += 100;
    if (sb.startsWith(videoBase)) s += 60;
    final sp = sub.parsed;
    if (normalizeTitle(sp.title) == normalizeTitle(vp.title)) {
      s += 30;
    } else if (sb != videoBase && !sb.startsWith(videoBase)) {
      return -100;
    }
    if (vp.episode != null && sp.episode == vp.episode) s += 30;
    if (vp.episode != null && sp.episode != null && sp.episode != vp.episode) {
      s -= 100;
    }
    final lower = sub.name.toLowerCase();
    if (lower.contains('chs') || lower.contains('简')) s += 5;
    return s;
  }

  final scored = [
    for (final sub in subs)
      if (score(sub) > 0) (sub, score(sub)),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  return [for (final e in scored) e.$1];
}

List<LocalMediaEntry> sameSeriesLocalEpisodes(
  LocalMediaEntry current,
  List<LocalMediaEntry> siblings,
) {
  final key = current.parsed.seriesKey;
  final dir = p.dirname(current.path);
  final list = siblings
      .where(
        (e) =>
            e.isPlayable &&
            p.dirname(e.path) == dir &&
            e.parsed.seriesKey == key,
      )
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

/// 递归扫描文件夹，返回全部已识别条目（视频/音频/字幕/代码/配置/直播…）。
/// 跳过隐藏目录与 __MACOSX；[maxFiles] 防超大目录拖死。
Future<List<LocalMediaEntry>> scanFolder(
  String root, {
  int maxFiles = 5000,
}) async {
  final entries = <LocalMediaEntry>[];
  final dir = Directory(root);
  if (!await dir.exists()) return entries;
  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    if (entries.length >= maxFiles) break;
    if (entity is! File) continue;
    final rel = p.relative(entity.path, from: root);
    final segments = p.split(rel);
    if (segments.any((s) => s.startsWith('.') || s == '__MACOSX')) continue;
    final name = p.basename(entity.path);
    var kind = classifyLocalFile(name);
    if (kind == LocalFileKind.jsonConfig ||
        kind == LocalFileKind.unknown ||
        kind == LocalFileKind.liveList) {
      // 需要内容确认的类型读开头样本再判一次。
      try {
        final sample = await _readSample(entity);
        kind = classifyLocalFile(name, sample: sample);
      } catch (_) {}
    }
    if (kind == LocalFileKind.unknown) continue;
    final stat = await entity.stat();
    entries.add(
      LocalMediaEntry(
        path: entity.path,
        name: name,
        kind: kind,
        size: stat.size,
        modified: stat.modified,
        relativePath: rel,
      ),
    );
  }
  entries.sort((a, b) => a.relativePath.compareTo(b.relativePath));
  return entries;
}

Future<String> _readSample(File file, {int bytes = 8192}) async {
  final raf = await file.open();
  try {
    final data = await raf.read(bytes);
    return utf8.decode(data, allowMalformed: true);
  } finally {
    await raf.close();
  }
}

/// 读文件开头样本（导入路由用）。
Future<String> readFileSample(String path) => _readSample(File(path));

/// iOS 安全书签（原生 NativeBridge.swift 的 lgp/bookmark 通道）。
/// 文件夹挂载靠它在重启后恢复 security-scoped 访问；
/// 非 iOS / 通道不可用时返回 null，调用方回退普通路径。
class FolderBookmark {
  static const _channel = MethodChannel('lgp/bookmark');

  /// 原生文件夹选择器（UIDocumentPicker .folder），
  /// 返回 (路径, 书签 base64)；用户取消返回 null。
  static Future<(String, String)?> pickFolder() async {
    if (!Platform.isIOS) return null;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'pickFolder',
      );
      if (result == null) return null;
      final path = '${result['path'] ?? ''}';
      if (path.isEmpty) return null;
      return (path, '${result['bookmark'] ?? ''}');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 为已选路径创建书签（base64），失败返回空串。
  static Future<String> create(String path) async {
    if (!Platform.isIOS) return '';
    try {
      return await _channel.invokeMethod<String>('createBookmark', {
            'path': path,
          }) ??
          '';
    } catch (_) {
      return '';
    }
  }

  /// 解析书签并开始 security-scoped 访问，返回当前真实路径。
  static Future<String?> resolve(String bookmark) async {
    if (!Platform.isIOS || bookmark.isEmpty) return null;
    try {
      return await _channel.invokeMethod<String>('resolveBookmark', {
        'bookmark': bookmark,
      });
    } catch (_) {
      return null;
    }
  }
}

// ---------------- ZIP 安全解压与包识别 ----------------

class ZipSlipException implements Exception {
  const ZipSlipException(this.entryName);
  final String entryName;
  @override
  String toString() => 'ZIP 条目路径不安全，已拒绝解压：$entryName';
}

/// 计算 ZIP 条目在目标目录内的安全落盘路径。
/// 拒绝绝对路径、盘符、`..` 穿越（zip slip），返回规范化绝对路径。
String safeZipEntryPath(String destDir, String entryName) {
  var name = entryName.replaceAll('\\', '/').trim();
  if (name.isEmpty) throw ZipSlipException(entryName);
  if (name.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(name)) {
    throw ZipSlipException(entryName);
  }
  final dest = p.normalize(p.absolute(destDir));
  final target = p.normalize(p.join(dest, name));
  if (target != dest && !p.isWithin(dest, target)) {
    throw ZipSlipException(entryName);
  }
  return target;
}

enum ZipPackageKind {
  tvbox('TVBox 本地包'),
  drpyNode('drpy-node（DS）本地包'),
  php('PHP 源包'),
  mixed('混合本地包'),
  unknown('ZIP 文件包');

  const ZipPackageKind(this.label);
  final String label;
}

class ZipInventory {
  const ZipInventory({
    required this.kind,
    required this.entries,
    this.tvboxConfigPath = '',
    this.siteCount = 0,
    this.counts = const {},
  });

  final ZipPackageKind kind;

  /// 解压后的全部条目（相对路径）。
  final List<LocalMediaEntry> entries;

  /// 包内 TVBox 配置文件路径（有则可直接导入站点）。
  final String tvboxConfigPath;
  final int siteCount;

  /// 各类型计数（py/php/js/json/视频…）。
  final Map<String, int> counts;

  String get summary {
    final parts = [
      for (final e in counts.entries)
        if (e.value > 0) '${e.key} ${e.value}',
    ];
    return '${kind.label} · ${entries.length} 个文件'
        '${parts.isEmpty ? '' : '（${parts.join(' · ')}）'}'
        '${siteCount > 0 ? ' · $siteCount 个站点' : ''}';
  }
}

/// 按包内文件清单判断包类型（纯逻辑，可单测）。
ZipPackageKind classifyZipPackage(List<String> relativePaths) {
  final lower = [for (final e in relativePaths) e.toLowerCase()];
  bool has(String suffix) => lower.any((e) => e.endsWith(suffix));
  final hasPhp = has('.php');
  final hasPy = has('.py');
  final hasJs = has('.js');
  final hasPackageJson = lower.any(
    (e) => e == 'package.json' || e.endsWith('/package.json'),
  );
  final hasDrpyMarker = lower.any(
    (e) =>
        e.contains('drpy') ||
        e.endsWith('/index.js') ||
        e.contains('/rules/') ||
        e.contains('ds_'),
  );
  if (hasPackageJson && (hasJs || hasDrpyMarker)) {
    return ZipPackageKind.drpyNode;
  }
  if (hasPhp && !hasPy) return ZipPackageKind.php;
  if (hasJs && hasDrpyMarker) return ZipPackageKind.drpyNode;
  if (hasPy || hasJs || hasPhp) return ZipPackageKind.mixed;
  return ZipPackageKind.unknown;
}

/// 解压 ZIP 到 [destDir]（防 zip slip、限总大小/条目数），
/// 返回包清单；包内有 TVBox 配置时解析站点数。
Future<ZipInventory> extractZipPackage(
  String zipPath,
  String destDir, {
  int maxEntries = 5000,
  int maxTotalBytes = 512 * 1024 * 1024,
}) async {
  final bytes = await File(zipPath).readAsBytes();
  final archive = ZipDecoder().decodeBytes(bytes);
  if (archive.files.length > maxEntries) {
    throw FormatException('ZIP 条目太多（${archive.files.length}），超过上限 $maxEntries');
  }
  final dest = Directory(destDir);
  if (await dest.exists()) await dest.delete(recursive: true);
  await dest.create(recursive: true);

  var total = 0;
  for (final file in archive.files) {
    if (!file.isFile) continue;
    // 先做安全校验，任何一条穿越直接整包拒绝（不部分落盘后才发现）。
    safeZipEntryPath(destDir, file.name);
    total += file.size;
    if (total > maxTotalBytes) {
      throw const FormatException('ZIP 解压后体积超过上限，已拒绝');
    }
  }
  for (final file in archive.files) {
    if (!file.isFile) continue;
    final target = safeZipEntryPath(destDir, file.name);
    if (p.split(p.relative(target, from: destDir)).contains('__MACOSX')) {
      continue;
    }
    final out = File(target);
    await out.parent.create(recursive: true);
    await out.writeAsBytes(file.content as List<int>);
  }

  final entries = await scanFolder(destDir);
  final relPaths = [for (final e in entries) e.relativePath];
  var kind = classifyZipPackage(relPaths);
  var tvboxConfigPath = '';
  var siteCount = 0;
  for (final e in entries) {
    if (e.kind != LocalFileKind.tvboxConfig) continue;
    try {
      final config = parseTvBoxConfig(await File(e.path).readAsString());
      if (config.sites.length > siteCount) {
        siteCount = config.sites.length;
        tvboxConfigPath = e.path;
      }
    } catch (_) {}
  }
  if (siteCount > 0 && kind == ZipPackageKind.unknown) {
    kind = ZipPackageKind.tvbox;
  } else if (siteCount > 0 && kind == ZipPackageKind.mixed) {
    kind = ZipPackageKind.tvbox;
  }
  final counts = <String, int>{};
  for (final e in entries) {
    counts[e.kind.label] = (counts[e.kind.label] ?? 0) + 1;
  }
  return ZipInventory(
    kind: kind,
    entries: entries,
    tvboxConfigPath: tvboxConfigPath,
    siteCount: siteCount,
    counts: counts,
  );
}
