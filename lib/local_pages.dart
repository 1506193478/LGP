/// 本地导入页面与流程：
/// - 多选文件按类型识别路由（py/php/TVBox/直播/db/js/html/json/视频…），
///   导入副本落应用文档目录，重启不丢；
/// - 文件夹递归挂载（原生安全书签持久化，浏览时实时重扫）；
/// - ZIP 解压入库（防 zip slip，识别 TVBox/drpy-node/PHP 包）；
/// - 本地视频封面网格 / 播放 / 同目录字幕 / TMDB 刮削。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'code_pages.dart';
import 'glass.dart';
import 'kazumi.dart';
import 'tvbox_cms.dart';
import 'tvbox_pages.dart';
import 'html_pages.dart';
import 'html_source.dart';
import 'local_import.dart';
import 'models.dart';
import 'pages_main.dart' show EmptyState;
import 'pages_resources.dart' show DbImportPage, LiveImportPage;
import 'parsers.dart';
import 'play_request.dart';
import 'player_page.dart';
import 'store.dart';
import 'tmdb.dart';
import 'webdav.dart' show formatBytes;

// ---------------- 多选文件导入路由 ----------------

/// 多选本地文件并按类型路由导入。返回导入摘要文案。
Future<String> pickAndImportLocalFiles(BuildContext context) async {
  final store = AppScope.of(context);
  final result = await FilePicker.platform.pickFiles(
    allowMultiple: true,
    type: FileType.any,
  );
  if (result == null || !context.mounted) return '';
  final summaries = <String>[];
  final localVideos = <LocalMediaEntry>[];
  String? videoCopyDir;

  for (final file in result.files) {
    final path = file.path;
    if (path == null) continue;
    var sample = '';
    try {
      sample = await readFileSample(path);
    } catch (_) {}
    final kind = classifyLocalFile(file.name, sample: sample);
    final baseName = p.basenameWithoutExtension(file.name);
    switch (kind) {
      case LocalFileKind.dbLibrary:
        if (context.mounted) {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => DbImportPage(initialPath: path)),
          );
        }
        summaries.add('$baseName：db 片库待确认导入');
      case LocalFileKind.liveList:
        final text = await File(path).readAsString();
        final channels = parseLiveList(text);
        if (channels.isEmpty) {
          summaries.add('$baseName：没解析到频道');
        } else {
          await store.importLive(
            name: baseName,
            origin: SourceOrigin.localFile,
            location: path,
            channels: channels,
          );
          summaries.add('$baseName：直播 ${channels.length} 个频道');
        }
      case LocalFileKind.tvboxConfig:
        try {
          final config = parseTvBoxConfig(await File(path).readAsString());
          await store.importTvBox(
            name: baseName,
            origin: SourceOrigin.localFile,
            location: path,
            config: config,
          );
          summaries.add('$baseName：TVBox ${config.sites.length} 个站点');
        } catch (e) {
          summaries.add('$baseName：TVBox 解析失败 $e');
        }
      case LocalFileKind.zipPackage:
        if (!context.mounted) return summaries.join('\n');
        final summary = await importZipFile(context, path, file.name);
        summaries.add(summary);
      case LocalFileKind.htmlPage:
        final copy = await _copyIntoStore(store, path, file.name);
        await store.saveHtmlSource(
          name: baseName,
          config: HtmlSourceConfig(url: copy.$1, isLocalFile: true),
        );
        // 记录副本目录，删源时清理。
        final created = store.sources.first;
        created.config['copyDir'] = copy.$2;
        await store.saveSources();
        summaries.add('$baseName：HTML 网页源');
      case LocalFileKind.codePy ||
          LocalFileKind.codeJs ||
          LocalFileKind.codePhp:
        // 代码源直接进引擎（JS 沙盒 / Py / PHP 子集解释器）。
        final copy = await _copyIntoStore(store, path, file.name);
        try {
          final code = await File(copy.$1).readAsString();
          await saveCodeSource(
            store,
            type: sourceTypeForKind(kind)!,
            name: baseName,
            origin: SourceOrigin.localFile,
            location: copy.$1,
            code: code,
          );
          summaries.add('$baseName：${kind.label}已导入可运行');
        } catch (e) {
          summaries.add('$baseName：${kind.label}导入失败 $e');
        }
      case LocalFileKind.jsonConfig:
        final copy = await _copyIntoStore(store, path, file.name);
        final text = await File(copy.$1).readAsString();
        var imported = false;
        try {
          final config = parseTvBoxConfig(text);
          if (config.sites.isNotEmpty) {
            await store.importTvBox(
              name: baseName,
              origin: SourceOrigin.localFile,
              location: copy.$1,
              config: config,
            );
            summaries.add('$baseName：TVBox 配置已导入 ${config.sites.length} 站点');
            imported = true;
          }
        } catch (_) {}
        if (!imported) {
          try {
            final parsed = parseKazumiImport(text);
            if (parsed.rules.isEmpty) {
              throw const FormatException('不是 Kazumi 规则');
            }
            await store.importKazumiRules([
              for (final r in parsed.rules) KazumiRuleEntry(rule: r),
            ]);
            summaries.add('$baseName：Kazumi 规则已导入');
            imported = true;
          } catch (_) {}
        }
        if (!imported) summaries.add('$baseName：JSON 未识别为 TVBox/Kazumi，未导入');
      case LocalFileKind.video || LocalFileKind.audio:
        final copy = await _copyIntoStore(store, path, file.name);
        videoCopyDir ??= copy.$2;
        localVideos.add(
          LocalMediaEntry(
            path: copy.$1,
            name: file.name,
            kind: kind,
            size: file.size,
            relativePath: file.name,
          ),
        );
      case LocalFileKind.subtitle || LocalFileKind.image:
        // 字幕/图片跟随同批视频一起入库（同目录匹配），单独选则提示。
        final copy = await _copyIntoStore(store, path, file.name);
        videoCopyDir ??= copy.$2;
        localVideos.add(
          LocalMediaEntry(
            path: copy.$1,
            name: file.name,
            kind: kind,
            size: file.size,
            relativePath: file.name,
          ),
        );
      case LocalFileKind.unknown:
        summaries.add('$baseName：未识别类型，已跳过');
    }
  }

  final playable = localVideos.where((e) => e.isPlayable).toList();
  if (playable.isNotEmpty) {
    await store.addSource(
      SourceRecord(
        id: store.newId(),
        type: SourceType.localFile,
        name: playable.length == 1
            ? playable.first.parsed.title
            : '本地视频 ${playable.length} 个',
        origin: SourceOrigin.localFile,
        location: videoCopyDir ?? '',
        itemCount: localVideos.length,
        searchableCount: playable.length,
        lastCheckedAt: DateTime.now(),
        config: {
          'copyDir': videoCopyDir ?? '',
          'entries': localVideos.map((e) => e.toJson()).toList(),
        },
      ),
    );
    summaries.add('本地视频 ${playable.length} 个已入库');
  } else if (localVideos.isNotEmpty) {
    summaries.add('字幕/图片需和视频一起选，已跳过单独入库');
  }
  return summaries.join('\n');
}

/// 把导入文件复制进应用文档目录 imported/<时间戳>/，返回 (副本路径, 目录)。
Future<(String, String)> _copyIntoStore(
  AppStore store,
  String path,
  String fileName,
) async {
  final docs = await store.appDocsDir();
  final dir = Directory(p.join(docs.path, 'imported', store.newId()));
  await dir.create(recursive: true);
  final dest = File(p.join(dir.path, fileName));
  await File(path).copy(dest.path);
  return (dest.path, dir.path);
}

// ---------------- 文件夹挂载 ----------------

/// 挂载本地文件夹：原生选择器拿安全书签，非 iOS 回退 file_picker。
Future<String> pickAndMountFolder(BuildContext context) async {
  final store = AppScope.of(context);
  String? dirPath;
  var bookmark = '';
  final picked = await FolderBookmark.pickFolder();
  if (picked != null) {
    dirPath = picked.$1;
    bookmark = picked.$2;
  } else {
    dirPath = await FilePicker.platform.getDirectoryPath();
    if (dirPath != null) bookmark = await FolderBookmark.create(dirPath);
  }
  if (dirPath == null || !context.mounted) return '';
  final entries = await scanFolder(dirPath);
  final playable = entries.where((e) => e.isPlayable).length;
  await store.addSource(
    SourceRecord(
      id: store.newId(),
      type: SourceType.localFolder,
      name: p.basename(dirPath),
      origin: SourceOrigin.folderMount,
      location: dirPath,
      itemCount: entries.length,
      categoryCount: entries.map((e) => e.kind).toSet().length,
      searchableCount: playable,
      lastCheckedAt: DateTime.now(),
      statusNote: bookmark.isEmpty ? '未拿到安全书签，重启后可能需重新挂载' : '',
      config: {
        'bookmark': bookmark,
        'entries': entries.map((e) => e.toJson()).toList(),
      },
    ),
  );
  return '已挂载文件夹：${entries.length} 个文件（可播 $playable）';
}

// ---------------- ZIP 本地包 ----------------

Future<String> pickAndImportZip(BuildContext context) async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['zip'],
  );
  final file = result?.files.firstOrNull;
  if (file?.path == null || !context.mounted) return '';
  return importZipFile(context, file!.path!, file.name);
}

/// 解压 ZIP 入库：TVBox 包顺带导入站点；drpy/PHP 包完整存档待引擎。
Future<String> importZipFile(
  BuildContext context,
  String zipPath,
  String fileName,
) async {
  final store = AppScope.of(context);
  final docs = await store.appDocsDir();
  final id = store.newId();
  final destDir = p.join(docs.path, 'zip_packages', id);
  ZipInventory inventory;
  try {
    inventory = await extractZipPackage(zipPath, destDir);
  } on ZipSlipException catch (e) {
    return '${p.basenameWithoutExtension(fileName)}：$e';
  } catch (e) {
    return '${p.basenameWithoutExtension(fileName)}：解压失败 $e';
  }
  final source = SourceRecord(
    id: id,
    type: SourceType.zipPackage,
    name: p.basenameWithoutExtension(fileName),
    origin: SourceOrigin.localFile,
    location: destDir,
    itemCount: inventory.entries.length,
    categoryCount: inventory.counts.length,
    searchableCount: inventory.siteCount,
    lastCheckedAt: DateTime.now(),
    statusNote:
        inventory.kind == ZipPackageKind.drpyNode ||
            inventory.kind == ZipPackageKind.php
        ? '${inventory.kind.label}已解压，包内代码源/视频可直接浏览播放'
        : '',
    config: {
      'copyDir': destDir,
      'packageKind': inventory.kind.name,
      'packageKindLabel': inventory.kind.label,
      'counts': inventory.counts,
      'tvboxConfigPath': inventory.tvboxConfigPath,
      'entries': inventory.entries.map((e) => e.toJson()).toList(),
    },
  );
  await store.addSource(source);
  // 包内 TVBox 配置直接导入站点（与 TVBox 源同数据）。
  if (inventory.tvboxConfigPath.isNotEmpty) {
    try {
      final config = parseTvBoxConfig(
        await File(inventory.tvboxConfigPath).readAsString(),
      );
      source.config['sites'] = config.sites.map((e) => e.toJson()).toList();
      source.config['lives'] = config.lives;
      await store.saveSources();
    } catch (_) {}
  }
  // 包内代码源（drpy JS / Py / PHP）直接进引擎入库。
  var codeCount = 0;
  for (final entry in inventory.entries) {
    final type = sourceTypeForKind(entry.kind);
    if (type == null || !isCodeSource(type)) continue;
    try {
      await saveCodeSource(
        store,
        type: type,
        name: p.basenameWithoutExtension(entry.name),
        origin: SourceOrigin.localFile,
        location: entry.path,
        code: await File(entry.path).readAsString(),
      );
      codeCount++;
    } catch (_) {}
  }
  if (codeCount > 0) {
    source.statusNote = '包内 $codeCount 个代码源已导入可运行';
    await store.saveSources();
  }
  return '${source.name}：${inventory.summary}${codeCount > 0 ? '，代码源 $codeCount 个' : ''}';
}

// ---------------- 本地浏览（文件夹 / ZIP / 本地文件源） ----------------

class LocalBrowserPage extends StatefulWidget {
  const LocalBrowserPage({super.key, required this.source});
  final SourceRecord source;
  @override
  State<LocalBrowserPage> createState() => _LocalBrowserPageState();
}

class _LocalBrowserPageState extends State<LocalBrowserPage> {
  List<LocalMediaEntry>? _entries;
  bool _loading = true;
  String _query = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final store = AppScope.of(context);
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      List<LocalMediaEntry> entries;
      if (widget.source.type == SourceType.localFolder) {
        final bookmark = widget.source.config['bookmark'] as String? ?? '';
        if (bookmark.isNotEmpty) {
          final resolved = await FolderBookmark.resolve(bookmark);
          if (resolved != null && resolved.isNotEmpty) {
            widget.source.location = resolved;
          }
        }
        entries = await scanFolder(widget.source.location);
        widget.source.config['entries'] = entries
            .map((e) => e.toJson())
            .toList();
        widget.source.itemCount = entries.length;
        await store.saveSources();
      } else if (widget.source.type == SourceType.zipPackage) {
        entries = await scanFolder(widget.source.location);
      } else {
        entries = store.localEntriesOf(widget.source);
      }
      if (mounted) {
        setState(() {
          _entries = entries;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '读取失败：$e';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final all = _entries ?? const <LocalMediaEntry>[];
    final filtered = all
        .where(
          (e) =>
              _query.isEmpty ||
              e.name.toLowerCase().contains(_query.toLowerCase()),
        )
        .toList();
    final playable = filtered.where((e) => e.isPlayable).toList();
    final others = filtered.where((e) => !e.isPlayable).toList();
    final sites = store.sitesOf(widget.source);
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(widget.source.name, style: TextStyle(color: pal.text)),
        actions: [
          IconButton(
            icon: Icon(Icons.refresh_rounded, color: pal.text),
            onPressed: _load,
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: GlassSurface(
              radius: 26,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: TextField(
                style: TextStyle(color: pal.text),
                decoration: InputDecoration(
                  border: InputBorder.none,
                  icon: Icon(Icons.search, color: pal.textMuted),
                  hintText: '搜索本地文件',
                  hintStyle: TextStyle(color: pal.textMuted),
                ),
                onChanged: (v) => setState(() => _query = v.trim()),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _loading
                ? const Center(child: AppLoading())
                : _error != null
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_error!, style: TextStyle(color: pal.red)),
                        const SizedBox(height: 14),
                        GlassActionButton(label: '重试', onTap: _load),
                      ],
                    ),
                  )
                : filtered.isEmpty && sites.isEmpty
                ? const EmptyState(message: '没有可识别的本地文件。\n文件夹挂载失效时，删除后重新挂载。')
                : ListView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 50),
                    children: [
                      if (widget.source.statusNote.isNotEmpty) ...[
                        Text(
                          widget.source.statusNote,
                          style: TextStyle(color: pal.textMuted, height: 1.6),
                        ),
                        const SizedBox(height: 14),
                      ],
                      if (sites.isNotEmpty) ...[
                        Text(
                          '包内 TVBox 站点 · ${sites.length}',
                          style: TextStyle(
                            color: pal.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final site in sites)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.dns_rounded, color: pal.accent),
                            title: Text(
                              site.name,
                              style: TextStyle(color: pal.text),
                            ),
                            subtitle: Text(
                              'type ${site.type} · ${siteKindOf(site).label}${site.searchable ? ' · 可搜索' : ''}'
                              '${siteKindOf(site).canBrowse
                                  ? ' · CMS 可浏览'
                                  : siteKindOf(site).isCode
                                  ? ' · 点进代码引擎'
                                  : ' · 不可浏览'}',
                              style: TextStyle(color: pal.textMuted),
                            ),
                            onTap: () => openTvSite(
                              context,
                              source: widget.source,
                              site: site,
                            ),
                          ),
                        const SizedBox(height: 18),
                      ],
                      if (playable.isNotEmpty) ...[
                        Text(
                          '本地媒体 · ${playable.length}',
                          style: TextStyle(
                            color: pal.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 12),
                        GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 3,
                                mainAxisSpacing: 16,
                                crossAxisSpacing: 14,
                                childAspectRatio: 0.56,
                              ),
                          itemCount: playable.length,
                          itemBuilder: (ctx, i) {
                            final entry = playable[i];
                            final scrape = store.cachedScrape(
                              entry.parsed.title,
                              year: entry.parsed.year,
                              mediaTypeHint: entry.parsed.isEpisode
                                  ? 'tv'
                                  : null,
                            );
                            return GestureDetector(
                              onTap: () => Navigator.push(
                                ctx,
                                MaterialPageRoute(
                                  builder: (_) => LocalVideoDetailPage(
                                    source: widget.source,
                                    entry: entry,
                                    siblings: all,
                                  ),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: _LocalCover(
                                      entry: entry,
                                      scrape: scrape,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    entry.parsed.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: pal.text,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    [
                                      if (entry.parsed.episodeLabel.isNotEmpty)
                                        entry.parsed.episodeLabel,
                                      formatBytes(entry.size),
                                    ].join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: pal.textMuted,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 20),
                      ],
                      if (others.isNotEmpty) ...[
                        Text(
                          '其他文件 · ${others.length}',
                          style: TextStyle(
                            color: pal.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final entry in others)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              _iconForKind(entry.kind),
                              color: pal.textMuted,
                            ),
                            title: Text(
                              entry.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: pal.text),
                            ),
                            subtitle: Text(
                              '${entry.kind.label} · ${entry.relativePath}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: pal.textMuted),
                            ),
                            onTap: () => _openOther(entry),
                          ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  IconData _iconForKind(LocalFileKind kind) => switch (kind) {
    LocalFileKind.subtitle => Icons.subtitles_rounded,
    LocalFileKind.image => Icons.image_rounded,
    LocalFileKind.htmlPage => Icons.language_rounded,
    LocalFileKind.liveList => Icons.sensors_rounded,
    LocalFileKind.dbLibrary => Icons.storage_rounded,
    LocalFileKind.tvboxConfig ||
    LocalFileKind.jsonConfig => Icons.description_rounded,
    _ => Icons.code_rounded,
  };

  Future<void> _openOther(LocalMediaEntry entry) async {
    final store = AppScope.of(context);
    switch (entry.kind) {
      case LocalFileKind.htmlPage:
        final source = await store.saveHtmlSource(
          name: p.basenameWithoutExtension(entry.name),
          config: HtmlSourceConfig(url: entry.path, isLocalFile: true),
        );
        if (mounted) {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => HtmlBrowserPage(source: source)),
          );
        }
      case LocalFileKind.liveList:
        final text = await File(entry.path).readAsString();
        final channels = parseLiveList(text);
        if (channels.isEmpty) {
          if (mounted) showToast(context, '没解析到频道');
          return;
        }
        await store.importLive(
          name: p.basenameWithoutExtension(entry.name),
          origin: SourceOrigin.localFile,
          location: entry.path,
          channels: channels,
        );
        if (mounted) showToast(context, '已导入直播 ${channels.length} 个频道');
      case LocalFileKind.dbLibrary:
        if (mounted) {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => DbImportPage(initialPath: entry.path),
            ),
          );
        }
      case LocalFileKind.subtitle:
        showToast(context, '字幕文件，播放同目录视频时自动挂载');
      case LocalFileKind.codePy ||
          LocalFileKind.codeJs ||
          LocalFileKind.codePhp:
        try {
          final created = await saveCodeSource(
            store,
            type: sourceTypeForKind(entry.kind)!,
            name: p.basenameWithoutExtension(entry.name),
            origin: SourceOrigin.localFile,
            location: entry.path,
            code: await File(entry.path).readAsString(),
          );
          if (mounted) {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => CodeSourcePage(source: created),
              ),
            );
          }
        } catch (e) {
          if (mounted) showToast(context, '代码源导入失败：$e');
        }
      case LocalFileKind.tvboxConfig || LocalFileKind.jsonConfig:
        try {
          final config = parseTvBoxConfig(
            await File(entry.path).readAsString(),
          );
          final created = await store.importTvBox(
            name: p.basenameWithoutExtension(entry.name),
            origin: SourceOrigin.localFile,
            location: entry.path,
            config: config,
          );
          if (mounted) {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => TvBoxSourcePage(source: created),
              ),
            );
          }
        } catch (e) {
          if (mounted) showToast(context, '配置导入失败：$e');
        }
      default:
        showToast(context, '${entry.kind.label}已存档');
    }
  }
}

class _LocalCover extends StatelessWidget {
  const _LocalCover({required this.entry, this.scrape});
  final LocalMediaEntry entry;
  final TmdbCacheEntry? scrape;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final parsed = entry.parsed;
    final hue = (parsed.title.hashCode % 360).abs().toDouble();
    Widget fallback() {
      final c1 = HSLColor.fromAHSL(1, hue, 0.42, 0.30).toColor();
      final c2 = HSLColor.fromAHSL(1, (hue + 50) % 360, 0.45, 0.16).toColor();
      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [c1, c2],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              entry.kind == LocalFileKind.audio
                  ? Icons.music_note_rounded
                  : Icons.movie_rounded,
              color: Colors.white70,
              size: 22,
            ),
            const Spacer(),
            Text(
              parsed.title,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                height: 1.25,
              ),
            ),
            if (parsed.badges.isNotEmpty)
              Text(
                parsed.badges.join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFFFFC24B),
                  fontWeight: FontWeight.w900,
                  fontSize: 11,
                  shadows: [Shadow(color: Colors.black, blurRadius: 4)],
                ),
              ),
          ],
        ),
      );
    }

    Widget image;
    final local = scrape?.posterFile ?? '';
    if (local.isNotEmpty && File(local).existsSync()) {
      image = Image.file(
        File(local),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback(),
      );
    } else if (scrape != null &&
        store.tmdbConfig.imageUrl(scrape!.title.posterPath).isNotEmpty) {
      image = Image.network(
        store.tmdbConfig.imageUrl(scrape!.title.posterPath),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback(),
        loadingBuilder: (_, child, progress) =>
            progress == null ? child : fallback(),
      );
    } else {
      image = fallback();
    }
    return ClipRRect(borderRadius: BorderRadius.circular(16), child: image);
  }
}

// ---------------- 本地视频详情（刮削/字幕/选集/播放） ----------------

class LocalVideoDetailPage extends StatefulWidget {
  const LocalVideoDetailPage({
    super.key,
    required this.source,
    required this.entry,
    required this.siblings,
  });
  final SourceRecord source;
  final LocalMediaEntry entry;
  final List<LocalMediaEntry> siblings;
  @override
  State<LocalVideoDetailPage> createState() => _LocalVideoDetailPageState();
}

class _LocalVideoDetailPageState extends State<LocalVideoDetailPage> {
  TmdbCacheEntry? _scrape;
  String? _scrapeNote;
  bool _scraping = false;

  String get _userKey => '${widget.source.id}:${widget.entry.path}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _runScrape());
  }

  Future<void> _runScrape({bool force = false}) async {
    final store = AppScope.of(context);
    final parsed = widget.entry.parsed;
    if (!store.settings.tmdbScrapeEnabled) {
      setState(() => _scrapeNote = 'TMDB 刮削已关闭（设置 → TMDB），不请求');
      return;
    }
    if (!store.tmdbConfig.hasKey) {
      setState(() => _scrapeNote = '未填 TMDB API Key，刮削未开启');
      return;
    }
    setState(() => _scraping = true);
    try {
      final entry = await store.scrapeTitle(
        parsed.title,
        year: parsed.year,
        mediaTypeHint: parsed.isEpisode ? 'tv' : null,
        force: force,
      );
      if (!mounted) return;
      setState(() {
        _scrape = entry;
        _scraping = false;
        _scrapeNote = entry == null
            ? 'TMDB 没找到可靠匹配，保留源信息'
            : entry.reliable
            ? '已刮削 TMDB（置信度 ${(entry.confidence * 100).round()}%）'
            : '匹配不确定（置信度 ${(entry.confidence * 100).round()}%），保留源信息';
      });
    } on TmdbException catch (e) {
      if (mounted) {
        setState(() {
          _scraping = false;
          _scrapeNote = e.message;
        });
      }
    }
  }

  void _play(LocalMediaEntry entry) {
    final store = AppScope.of(context);
    final episodes = sameSeriesLocalEpisodes(entry, widget.siblings);
    final index = episodes.indexWhere((e) => e.path == entry.path);
    PlayRequest requestFor(LocalMediaEntry e) {
      final history = store.userData.history
          .where((h) => h.userKey == '${widget.source.id}:${e.path}')
          .firstOrNull;
      return e.toPlayRequest(
        sourceId: widget.source.id,
        siblings: widget.siblings,
        poster: _scrape != null && _scrape!.reliable
            ? store.tmdbConfig.imageUrl(_scrape!.title.posterPath)
            : '',
        startPosition: history != null && history.positionSec > 0
            ? Duration(seconds: history.positionSec)
            : Duration.zero,
      );
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          request: requestFor(entry),
          lines: episodes.length > 1
              ? [
                  PlayLine('同目录选集', [
                    for (final e in episodes)
                      Episode(
                        e.parsed.episodeLabel.isEmpty
                            ? e.name
                            : e.parsed.episodeLabel,
                        e.path,
                      ),
                  ]),
                ]
              : const [],
          episodeIndex: index < 0 ? 0 : index,
          episodeResolver: episodes.length > 1
              ? (line, ep) async => (requestFor(episodes[ep]), null)
              : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final entry = widget.entry;
    final parsed = entry.parsed;
    final episodes = sameSeriesLocalEpisodes(entry, widget.siblings);
    final subs = matchLocalSubtitles(entry, widget.siblings);
    final reliable = _scrape != null && _scrape!.reliable;
    final backdrop = reliable
        ? store.tmdbConfig.imageUrl(_scrape!.title.backdropPath, size: 'w780')
        : '';
    final history = store.userData.history
        .where((e) => e.userKey == _userKey)
        .firstOrNull;
    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 300,
            pinned: true,
            backgroundColor: pal.bgDeep,
            leading: IconButton(
              icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
            actions: [
              IconButton(
                icon: Icon(
                  store.isFavorite(_userKey)
                      ? Icons.favorite
                      : Icons.favorite_border,
                  color: store.isFavorite(_userKey) ? pal.red : Colors.white,
                ),
                onPressed: () async {
                  await store.toggleFavorite(_userKey);
                  if (context.mounted) {
                    showToast(
                      context,
                      store.isFavorite(_userKey) ? '已收藏' : '已取消收藏',
                    );
                  }
                },
              ),
            ],
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  if (backdrop.isNotEmpty)
                    Image.network(
                      backdrop,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(color: pal.bgDeep),
                    )
                  else
                    Container(color: pal.bgDeep),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.transparent,
                          pal.bg.withValues(alpha: 0.92),
                        ],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ),
                    ),
                  ),
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: 18,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          reliable ? _scrape!.title.title : parsed.title,
                          style: TextStyle(
                            color: pal.text,
                            fontSize: 27,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          [
                            if (parsed.year != null) '${parsed.year}',
                            if (parsed.episodeLabel.isNotEmpty)
                              parsed.episodeLabel,
                            formatBytes(entry.size),
                            widget.source.name,
                            ...parsed.badges,
                          ].join(' · '),
                          style: TextStyle(color: pal.textMuted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 50),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  GlassActionButton(
                    label: history != null && history.positionSec > 0
                        ? '继续播放'
                        : '播放',
                    icon: Icons.play_arrow_rounded,
                    primary: true,
                    onTap: () => _play(entry),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _scraping ? 'TMDB 刮削中…' : (_scrapeNote ?? ''),
                          style: TextStyle(color: pal.textMuted, fontSize: 13),
                        ),
                      ),
                      GlassActionButton(
                        label: '重新刮削',
                        onTap: _scraping ? null : () => _runScrape(force: true),
                      ),
                    ],
                  ),
                  if (reliable && _scrape!.title.overview.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    Text(
                      '简介',
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _scrape!.title.overview,
                      style: TextStyle(color: pal.textMuted, height: 1.65),
                    ),
                  ],
                  if (reliable && _scrape!.title.cast.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      '演员：${_scrape!.title.cast.join('、')}',
                      style: TextStyle(color: pal.textMuted, height: 1.65),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Text(
                    '文件：${entry.relativePath.isEmpty ? entry.name : entry.relativePath}',
                    style: TextStyle(color: pal.textMuted, height: 1.6),
                  ),
                  Text(
                    subs.isEmpty
                        ? '同目录外挂字幕：无'
                        : '同目录外挂字幕：${subs.map((e) => e.name).join('、')}（播放时自动挂载）',
                    style: TextStyle(color: pal.textMuted, height: 1.6),
                  ),
                  if (episodes.length > 1) ...[
                    const SizedBox(height: 24),
                    Text(
                      '同目录选集 · ${episodes.length} 集',
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final ep in episodes)
                          GlassActionButton(
                            label: ep.parsed.episodeLabel.isEmpty
                                ? ep.name
                                : ep.parsed.episodeLabel,
                            primary: ep.path == entry.path,
                            onTap: () => _play(ep),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 直播文件入口复用（本地 M3U/TXT）。
Widget localLiveImportPage() => const LiveImportPage(fileFirst: true);
