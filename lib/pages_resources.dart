/// 资源页（Clara 截图布局：两列源卡 + 右上液态工具胶囊 + ··· 四项面板）
/// 与添加资源（智能识别 + 全部入口）。
/// 已真接通：Emby、db 片库、M3U/TXT 直播、TVBox 配置、粘贴站点/配置、WebDAV 挂载；
/// SFTP 等受限入口保存草稿并明确标注原因，不假装成功。
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'code_pages.dart';
import 'emby_pages.dart';
import 'kazumi_pages.dart';
import 'ftp_pages.dart';
import 'glass.dart';
import 'html_pages.dart';
import 'local_pages.dart';
import 'models.dart';
import 'pages_main.dart';
import 'parsers.dart';
import 'play_request.dart';
import 'player_page.dart';
import 'store.dart';
import 'tvbox_pages.dart';
import 'webdav_pages.dart';

IconData sourceIcon(SourceType type) => switch (type) {
  SourceType.emby => Icons.play_circle_fill_rounded,
  SourceType.dbLibrary => Icons.storage_rounded,
  SourceType.tvbox => Icons.layers_rounded,
  SourceType.kazumi => Icons.auto_awesome_rounded,
  SourceType.webdav ||
  SourceType.sftp ||
  SourceType.ftp => Icons.folder_rounded,
  SourceType.live || SourceType.localLiveFile => Icons.sensors_rounded,
  SourceType.pasteConfig => Icons.description_rounded,
  SourceType.html => Icons.language_rounded,
  SourceType.localFile => Icons.insert_drive_file_rounded,
  SourceType.localFolder => Icons.folder_open_rounded,
  SourceType.zipPackage => Icons.archive_rounded,
  SourceType.codePy ||
  SourceType.codeJs ||
  SourceType.codePhp => Icons.code_rounded,
};

Color sourceColor(SourceType type) => switch (type) {
  SourceType.emby => const Color(0xFF52B54B),
  SourceType.dbLibrary => const Color(0xFF7C6BD9),
  SourceType.tvbox => const Color(0xFF3E8BFF),
  SourceType.kazumi => const Color(0xFFE5484D),
  SourceType.webdav ||
  SourceType.sftp ||
  SourceType.ftp => const Color(0xFF5B5BD6),
  SourceType.live || SourceType.localLiveFile => const Color(0xFFF59E0B),
  SourceType.pasteConfig => const Color(0xFF64B5F6),
  SourceType.html => const Color(0xFF26A6B5),
  SourceType.localFolder => const Color(0xFFB45BD6),
  SourceType.zipPackage => const Color(0xFF8E8E93),
  _ => const Color(0xFF5B7A99),
};

class ResourcesPage extends StatefulWidget {
  const ResourcesPage({super.key});
  @override
  State<ResourcesPage> createState() => _ResourcesPageState();
}

class _ResourcesPageState extends State<ResourcesPage> {
  SourceType? _filter;
  String _query = '';
  bool _searching = false;
  bool _multiSelect = false;
  final Set<String> _selected = {};
  bool _checkingAll = false;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    var sources = store.sources.where((s) {
      if (_filter != null && s.type != _filter) return false;
      if (_query.isNotEmpty && !s.name.contains(_query)) return false;
      return true;
    }).toList();

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '资源',
                    style: TextStyle(
                      color: pal.text,
                      fontSize: 32,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                GlassSurface(
                  radius: 28,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _toolIcon(Icons.tune_rounded, _showFilter),
                      _toolIcon(
                        Icons.search_rounded,
                        () => setState(() => _searching = !_searching),
                      ),
                      _toolIcon(Icons.add_rounded, () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const AddSourcePage(),
                          ),
                        );
                      }),
                      _toolIcon(
                        _multiSelect
                            ? Icons.check_circle
                            : Icons.check_circle_outline,
                        () {
                          setState(() {
                            _multiSelect = !_multiSelect;
                            _selected.clear();
                          });
                        },
                      ),
                      _toolIcon(Icons.monitor_heart_outlined, () async {
                        if (_checkingAll) return;
                        final ctx = context;
                        setState(() => _checkingAll = true);
                        await store.recheckAll();
                        if (!ctx.mounted) return;
                        setState(() => _checkingAll = false);
                        showToast(ctx, '全部检测完成');
                      }),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_searching)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: GlassSurface(
                radius: 24,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: TextField(
                  autofocus: true,
                  style: TextStyle(color: pal.text),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintText: '搜索源名称',
                    hintStyle: TextStyle(color: pal.textMuted),
                  ),
                  onChanged: (v) => setState(() => _query = v.trim()),
                ),
              ),
            ),
          if (_multiSelect)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Row(
                children: [
                  Text(
                    '已选 ${_selected.length} 个',
                    style: TextStyle(color: pal.text),
                  ),
                  const Spacer(),
                  GlassActionButton(
                    label: '批量启用',
                    onTap: () async {
                      for (final id in _selected) {
                        await store.setEnabled(id, true);
                      }
                      setState(() {
                        _multiSelect = false;
                        _selected.clear();
                      });
                    },
                  ),
                  const SizedBox(width: 8),
                  GlassActionButton(
                    label: '批量停用',
                    onTap: () async {
                      for (final id in _selected) {
                        await store.setEnabled(id, false);
                      }
                      setState(() {
                        _multiSelect = false;
                        _selected.clear();
                      });
                    },
                  ),
                  const SizedBox(width: 8),
                  GlassActionButton(
                    label: '批量删除',
                    danger: true,
                    onTap: () => _confirmDeleteMany(),
                  ),
                ],
              ),
            ),
          Expanded(
            child: sources.isEmpty
                ? EmptyState(
                    message: store.sources.isEmpty
                        ? '还没有资源。点右上 + 添加，\n支持 db 片库、TVBox、直播、Emby 等。'
                        : '没有符合筛选的源。',
                    action: store.sources.isEmpty
                        ? GlassActionButton(
                            label: '添加资源',
                            primary: true,
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const AddSourcePage(),
                              ),
                            ),
                          )
                        : null,
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 110),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 14,
                          childAspectRatio: 1.02,
                        ),
                    itemCount: sources.length,
                    itemBuilder: (ctx, i) => _sourceCard(ctx, sources[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _toolIcon(IconData icon, VoidCallback onTap) {
    return IconButton(
      icon: Icon(icon, color: context.pal.text, size: 22),
      onPressed: onTap,
      constraints: const BoxConstraints(minWidth: 42, minHeight: 42),
      padding: EdgeInsets.zero,
    );
  }

  Widget _sourceCard(BuildContext context, SourceRecord s) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final selected = _selected.contains(s.id);
    return GlassSurface(
      radius: 26,
      padding: const EdgeInsets.all(14),
      borderColor: s.isCurrent
          ? pal.accent
          : selected
          ? pal.green
          : null,
      borderWidth: s.isCurrent || selected ? 1.8 : 1,
      onTap: () {
        if (_multiSelect) {
          setState(() {
            if (!selected) {
              _selected.add(s.id);
            } else {
              _selected.remove(s.id);
            }
          });
        } else {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => SourceDetailPage(source: s)),
          );
        }
      },
      child: Opacity(
        opacity: s.enabled ? 1 : 0.45,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: sourceColor(s.type).withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    sourceIcon(s.type),
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: pal.text,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        s.isCurrent
                            ? '当前使用'
                            : s.type == SourceType.emby &&
                                  (s.config['serverName'] as String?)
                                          ?.isNotEmpty ==
                                      true
                            ? '${s.config['serverName']}'
                                  '${(s.config['version'] as String?)?.isNotEmpty == true ? ' · v${s.config['version']}' : ''}'
                            : s.type.label,
                        style: TextStyle(
                          color: s.isCurrent ? pal.accent : pal.textMuted,
                          fontSize: 12,
                          fontWeight: s.isCurrent
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _showSourceMenu(s),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.more_horiz, color: pal.textMuted),
                  ),
                ),
              ],
            ),
            const Spacer(),
            if (s.status == SourceStatus.draft)
              Text(
                s.statusNote.isEmpty ? '草稿 · 未接通' : '草稿 · ${s.statusNote}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: pal.orange, fontSize: 12),
              )
            else if (s.status == SourceStatus.error)
              Text(
                s.statusNote.isEmpty ? '检测异常' : s.statusNote,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: pal.red, fontSize: 12),
              )
            else
              RichText(
                text: TextSpan(
                  children: [
                    TextSpan(
                      text: s.latencyMs == null ? '--ms' : '${s.latencyMs}ms',
                      style: TextStyle(
                        color: pal.green,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    TextSpan(
                      text:
                          ' · ${timeAgo(s.lastCheckedAt)}${s.type == SourceType.webdav ? ' · 根目录 ${s.itemCount} 项' : ''}',
                      style: TextStyle(color: pal.textMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
            if (store.settings.badgeEnabled &&
                store.settings.badgeInCards &&
                s.itemCount > 0)
              Text(
                '${s.type.label} · ${s.itemCount}',
                style: const TextStyle(
                  color: Color(0xFFFFC24B),
                  fontWeight: FontWeight.w900,
                  fontSize: 11,
                  shadows: [Shadow(color: Colors.black, blurRadius: 4)],
                ),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.layers_outlined, size: 17, color: pal.textMuted),
                const SizedBox(width: 4),
                Text(
                  '${s.categoryCount}',
                  style: TextStyle(color: pal.textMuted),
                ),
                const Spacer(),
                Icon(Icons.search, size: 17, color: pal.textMuted),
                const SizedBox(width: 4),
                Text(
                  '${s.searchableCount}',
                  style: TextStyle(color: pal.textMuted),
                ),
                const SizedBox(width: 10),
                Switch(
                  value: s.enabled,
                  onChanged: (v) => store.setEnabled(s.id, v),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showFilter() {
    final store = AppScope.of(context);
    final types = store.sources.map((s) => s.type).toSet().toList();
    showGlassSheet(
      context,
      title: '筛选源类型',
      builder: (ctx) => Column(
        children: [
          SheetMenuItem(
            label: '全部',
            trailing: _filter == null
                ? Icon(Icons.check, color: ctx.pal.accent)
                : null,
            onTap: () {
              setState(() => _filter = null);
              Navigator.pop(ctx);
            },
          ),
          for (final t in types)
            SheetMenuItem(
              label: t.label,
              icon: sourceIcon(t),
              trailing: _filter == t
                  ? Icon(Icons.check, color: ctx.pal.accent)
                  : null,
              onTap: () {
                setState(() => _filter = t);
                Navigator.pop(ctx);
              },
            ),
        ],
      ),
    );
  }

  /// ··· 面板：只有四项，无 AI 修复。
  void _showSourceMenu(SourceRecord s) {
    final store = AppScope.of(context);
    showGlassSheet(
      context,
      title: s.name,
      builder: (ctx) => Column(
        children: [
          SheetMenuItem(
            label: '设为当前资源',
            icon: Icons.check_circle_outline,
            onTap: () async {
              await store.setCurrent(s.id);
              if (ctx.mounted) Navigator.pop(ctx);
              if (mounted) showToast(context, '已设为当前资源');
            },
          ),
          SheetMenuItem(
            label: '重新检测',
            icon: Icons.monitor_heart_outlined,
            onTap: () async {
              Navigator.pop(ctx);
              await store.recheck(s);
              if (mounted) {
                showToast(
                  context,
                  s.latencyMs == null
                      ? '检测失败：${s.statusNote}'
                      : '检测完成 ${s.latencyMs}ms',
                );
              }
            },
          ),
          SheetMenuItem(
            label: '编辑',
            icon: Icons.edit_outlined,
            onTap: () {
              Navigator.pop(ctx);
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => s.type == SourceType.emby
                      ? EmbyFormPage(existing: s)
                      : s.type == SourceType.webdav
                      ? WebDavFormPage(existing: s)
                      : s.type == SourceType.ftp
                      ? FtpFormPage(existing: s)
                      : s.type == SourceType.sftp
                      ? SftpFormPage(existing: s)
                      : s.type == SourceType.html
                      ? HtmlFormPage(existing: s)
                      : EditSourcePage(source: s),
                ),
              );
            },
          ),
          SheetMenuItem(
            label: '删除',
            icon: Icons.delete_outline,
            danger: true,
            onTap: () {
              Navigator.pop(ctx);
              _confirmDelete(s);
            },
          ),
        ],
      ),
    );
  }

  void _confirmDelete(SourceRecord s) {
    final store = AppScope.of(context);
    showGlassSheet(
      context,
      title: '删除「${s.name}」？',
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '源卡与它导入的本地数据会被删除；观看历史、收藏与进度单独保存，不受影响。',
            style: TextStyle(color: ctx.pal.textMuted, height: 1.6),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: GlassActionButton(
                  label: '取消',
                  onTap: () => Navigator.pop(ctx),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: GlassActionButton(
                  label: '删除',
                  danger: true,
                  onTap: () async {
                    await store.deleteSource(s.id);
                    if (ctx.mounted) Navigator.pop(ctx);
                    if (mounted) showToast(context, '已删除');
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _confirmDeleteMany() {
    final store = AppScope.of(context);
    showGlassSheet(
      context,
      title: '删除选中的 ${_selected.length} 个源？',
      builder: (ctx) => Row(
        children: [
          Expanded(
            child: GlassActionButton(
              label: '取消',
              onTap: () => Navigator.pop(ctx),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: GlassActionButton(
              label: '删除',
              danger: true,
              onTap: () async {
                for (final id in _selected.toList()) {
                  await store.deleteSource(id);
                }
                if (ctx.mounted) Navigator.pop(ctx);
                setState(() {
                  _multiSelect = false;
                  _selected.clear();
                });
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------- 源详情 ----------------

class SourceDetailPage extends StatelessWidget {
  const SourceDetailPage({super.key, required this.source});
  final SourceRecord source;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    // 取最新记录（编辑/检测后刷新）。
    final s =
        store.sources.where((e) => e.id == source.id).firstOrNull ?? source;
    if (s.type == SourceType.emby) return EmbyLibraryPage(source: s);
    if (s.type == SourceType.webdav) return WebDavBrowserPage(source: s);
    if (s.type == SourceType.tvbox || s.type == SourceType.pasteConfig) {
      return TvBoxSourcePage(source: s);
    }
    if (s.type == SourceType.kazumi) return KazumiSourcePage(source: s);
    if (isCodeSource(s.type)) return CodeSourcePage(source: s);
    if (s.type == SourceType.ftp) return FtpBrowserPage(source: s);
    if (s.type == SourceType.html) return HtmlBrowserPage(source: s);
    if (s.type == SourceType.localFolder ||
        s.type == SourceType.zipPackage ||
        s.type == SourceType.localFile) {
      return LocalBrowserPage(source: s);
    }
    if (s.type == SourceType.sftp) return SftpFormPage(existing: s);
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(s.name, style: TextStyle(color: pal.text)),
      ),
      body: _body(context, store, s),
    );
  }

  Widget _body(BuildContext context, AppStore store, SourceRecord s) {
    final pal = context.pal;
    if (s.type == SourceType.dbLibrary) {
      final items = store.libraryItems[s.id] ?? const <MediaItem>[];
      final stats = dbStats(items);
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          Text(
            '${stats.total} 部 · ${stats.categories.length} 分类 · '
            '${stats.multiEpisode} 部多集 · 最多 ${stats.maxEpisodes} 集',
            style: TextStyle(color: pal.textMuted),
          ),
          const SizedBox(height: 16),
          for (final cat in stats.categoriesByCount)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(cat.key, style: TextStyle(color: pal.text)),
              trailing: Text(
                '${cat.value}',
                style: TextStyle(color: pal.textMuted),
              ),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => _CategoryItemsPage(
                    title: cat.key,
                    items: items.where((e) => e.typeName == cat.key).toList(),
                  ),
                ),
              ),
            ),
        ],
      );
    }
    if (s.type == SourceType.live) {
      final channels = store.liveChannels[s.id] ?? const <LiveChannel>[];
      final groups = groupChannels(channels);
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          Text(
            '${channels.length} 个频道 · ${groups.length} 个分组',
            style: TextStyle(color: pal.textMuted),
          ),
          const SizedBox(height: 12),
          for (final entry in groups.entries) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                entry.key,
                style: TextStyle(
                  color: pal.text,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            for (final ch in entry.value)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.live_tv_rounded, color: pal.orange),
                title: Text(ch.name, style: TextStyle(color: pal.text)),
                trailing: Icon(Icons.play_arrow_rounded, color: pal.accent),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => PlayerPage(
                      request: PlayRequest.direct(
                        ch.url,
                        title: ch.name,
                        episodeName: ch.group,
                        sourceId: ch.sourceId,
                        isLive: true,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ],
      );
    }
    if (s.type == SourceType.tvbox || s.type == SourceType.pasteConfig) {
      final sites = store.sitesOf(s);
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          Text(
            '${sites.length} 个站点 · ${s.searchableCount} 个可搜索\n'
            'CMS 站点可浏览/搜索，JS/Py/PHP 站点走代码源引擎。',
            style: TextStyle(color: pal.textMuted, height: 1.6),
          ),
          const SizedBox(height: 12),
          for (final site in sites)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.dns_rounded, color: pal.accent),
              title: Text(site.name, style: TextStyle(color: pal.text)),
              subtitle: Text(
                'type ${site.type}${site.isCms ? ' · CMS' : ' · 自定义 spider'}${site.searchable ? ' · 可搜索' : ''}',
                style: TextStyle(color: pal.textMuted),
              ),
            ),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.all(24),
      child: EmptyState(
        message: s.status == SourceStatus.draft
            ? '「${s.name}」配置已保存为草稿。\n${s.statusNote.isEmpty ? '${s.type.label} 尚未接通，原因见添加入口说明。' : s.statusNote}'
            : '暂无可浏览内容。',
        action: GlassActionButton(
          label: '编辑配置',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => EditSourcePage(source: s)),
          ),
        ),
      ),
    );
  }
}

class _CategoryItemsPage extends StatelessWidget {
  const _CategoryItemsPage({required this.title, required this.items});
  final String title;
  final List<MediaItem> items;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          '$title · ${items.length}',
          style: TextStyle(color: pal.text),
        ),
      ),
      body: GridView.builder(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 16,
          crossAxisSpacing: 14,
          childAspectRatio: 0.58,
        ),
        itemCount: items.length,
        itemBuilder: (ctx, i) {
          final item = items[i];
          return GestureDetector(
            onTap: () => openDetail(ctx, item),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Poster(item: item, width: 200)),
                const SizedBox(height: 6),
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: pal.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${item.year} · ${item.remarks}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: pal.textMuted, fontSize: 11),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// ---------------- 编辑源 ----------------

class EditSourcePage extends StatefulWidget {
  const EditSourcePage({super.key, required this.source});
  final SourceRecord source;
  @override
  State<EditSourcePage> createState() => _EditSourcePageState();
}

class _EditSourcePageState extends State<EditSourcePage> {
  late final _name = TextEditingController(text: widget.source.name);
  late final _location = TextEditingController(text: widget.source.location);
  late bool _autoUpdate = widget.source.autoUpdate;
  late bool _enabled = widget.source.enabled;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final s = widget.source;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('编辑源', style: TextStyle(color: pal.text)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          Text(
            '${s.type.label} · ${s.origin.label}',
            style: TextStyle(color: pal.textMuted),
          ),
          const SizedBox(height: 18),
          _field(context, '名称', _name),
          const SizedBox(height: 14),
          _field(context, '地址 / 路径', _location),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('启用', style: TextStyle(color: pal.text)),
            value: _enabled,
            onChanged: (v) => setState(() => _enabled = v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('自动更新', style: TextStyle(color: pal.text)),
            subtitle: Text(
              s.origin == SourceOrigin.url
                  ? '链接源定期检查新版并合并'
                  : '本地文件原位置变化时自动重读/一键合并',
              style: TextStyle(color: pal.textMuted),
            ),
            value: _autoUpdate,
            onChanged: (v) => setState(() => _autoUpdate = v),
          ),
          const SizedBox(height: 20),
          GlassActionButton(
            label: '保存',
            primary: true,
            onTap: () async {
              s
                ..name = _name.text.trim().isEmpty ? s.name : _name.text.trim()
                ..location = _location.text.trim()
                ..enabled = _enabled
                ..autoUpdate = _autoUpdate;
              await store.saveSources();
              if (context.mounted) {
                Navigator.pop(context);
                showToast(context, '已保存');
              }
            },
          ),
          const SizedBox(height: 12),
          GlassActionButton(
            label: '检查更新',
            onTap: () async {
              await store.recheck(s);
              if (context.mounted) {
                showToast(
                  context,
                  s.latencyMs == null
                      ? '检查失败：${s.statusNote}'
                      : '已是最新（${s.latencyMs}ms）',
                );
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _field(BuildContext context, String label, TextEditingController c) {
    final pal = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(color: pal.textMuted, fontSize: 13)),
        const SizedBox(height: 6),
        GlassSurface(
          radius: 20,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: TextField(
            controller: c,
            style: TextStyle(color: pal.text),
            decoration: const InputDecoration(border: InputBorder.none),
          ),
        ),
      ],
    );
  }
}

// ---------------- 添加资源 ----------------

class AddSourcePage extends StatefulWidget {
  const AddSourcePage({super.key});
  @override
  State<AddSourcePage> createState() => _AddSourcePageState();
}

class _AddSourcePageState extends State<AddSourcePage> {
  final _smart = TextEditingController();

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('添加资源', style: TextStyle(color: pal.text)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          GlassSurface(
            radius: 26,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '智能识别导入',
                  style: TextStyle(
                    color: pal.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '粘贴链接或配置文本，自动判断是 db / TVBox / 直播 / Emby / WebDAV / 网页。',
                  style: TextStyle(color: pal.textMuted, fontSize: 13),
                ),
                const SizedBox(height: 12),
                GlassSurface(
                  radius: 18,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: TextField(
                    controller: _smart,
                    maxLines: 3,
                    style: TextStyle(color: pal.text),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      hintText: '粘贴链接或文本…',
                      hintStyle: TextStyle(color: pal.textMuted),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                GlassActionButton(
                  label: '识别并导入',
                  primary: true,
                  icon: Icons.auto_awesome_rounded,
                  onTap: _runSmart,
                ),
              ],
            ),
          ),
          _groupTitle(context, '服务器'),
          _entry(
            context,
            SourceType.emby,
            '用账号登录自己或朋友分享的 Emby',
            () => _openForm(const EmbyFormPage()),
          ),
          _groupTitle(context, '影视源'),
          _entry(
            context,
            SourceType.dbLibrary,
            'SQLite 片库文件，导入即本地可搜',
            () => _openForm(const DbImportPage()),
          ),
          _entry(
            context,
            SourceType.tvbox,
            '填配置地址，聚合多个点播平台',
            () => _openForm(const TvBoxImportPage()),
          ),
          _entry(
            context,
            SourceType.kazumi,
            '动漫网站规则：仓库 index.json 或单条规则',
            () => _openForm(const KazumiImportPage()),
          ),
          _entry(
            context,
            SourceType.webdav,
            'WebDAV 挂载浏览播放，可按 TMDB 刮削',
            () => _openForm(const WebDavFormPage()),
          ),
          _entry(
            context,
            SourceType.ftp,
            'FTP 挂载浏览/搜索/播放（本地代理 Range）',
            () => _openForm(const FtpFormPage()),
          ),
          _entry(
            context,
            SourceType.sftp,
            'SFTP 未接通：缺 SSH 依赖，先存草稿，替代用 WebDAV/FTP',
            () => _openForm(const SftpFormPage()),
          ),
          _entry(
            context,
            SourceType.live,
            'M3U / TXT 直播列表地址',
            () => _openForm(const LiveImportPage()),
          ),
          _entry(
            context,
            SourceType.pasteConfig,
            '配置里的一个或几个站点，或整份配置 JSON',
            () => _openForm(const PasteImportPage()),
          ),
          _entry(
            context,
            SourceType.html,
            '网页应用（window.fm）、网页源、普通网页，沙箱打开+嗅探点播',
            () => _openForm(const HtmlFormPage()),
          ),
          _groupTitle(context, '代码源'),
          _entry(
            context,
            SourceType.codeJs,
            'drpy rule / TVBox JS spider，沙盒运行',
            () =>
                _openForm(const CodeSourceImportPage(type: SourceType.codeJs)),
          ),
          _entry(
            context,
            SourceType.codePy,
            'TVBox Py Spider 模板，子集解释器运行',
            () =>
                _openForm(const CodeSourceImportPage(type: SourceType.codePy)),
          ),
          _entry(
            context,
            SourceType.codePhp,
            'Spider 类 / echo json 模板，子集解释器运行',
            () =>
                _openForm(const CodeSourceImportPage(type: SourceType.codePhp)),
          ),
          _groupTitle(context, '从本地导入'),
          _entry(
            context,
            SourceType.localFile,
            'py / php / js / TVBox / 直播 / db / html / json / 视频，可多选识别路由',
            _pickLocalFiles,
          ),
          _entry(
            context,
            SourceType.localLiveFile,
            '本地 M3U / TXT 直播源',
            () => _openForm(const LiveImportPage(fileFirst: true)),
          ),
          _entry(
            context,
            SourceType.localFolder,
            '递归挂载文件夹（安全书签持久化），视频网格/字幕/刮削',
            _pickFolder,
          ),
          _entry(
            context,
            SourceType.zipPackage,
            'TVBox 本地包、drpy-node（DS）本地包、PHP 源包',
            _pickZip,
          ),
        ],
      ),
    );
  }

  Widget _groupTitle(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 24, 0, 10),
    child: Text(
      title,
      style: TextStyle(
        color: context.pal.textMuted,
        fontSize: 13,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  Widget _entry(
    BuildContext context,
    SourceType type,
    String subtitle,
    VoidCallback onTap,
  ) {
    final pal = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GlassSurface(
        radius: 22,
        padding: const EdgeInsets.all(14),
        onTap: onTap,
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: sourceColor(type),
                shape: BoxShape.circle,
              ),
              child: Icon(sourceIcon(type), color: Colors.white, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    type.label,
                    style: TextStyle(
                      color: pal.text,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(color: pal.textMuted, fontSize: 13),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: pal.textMuted),
          ],
        ),
      ),
    );
  }

  void _openForm(Widget page) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  }

  void _runSmart() {
    final input = _smart.text.trim();
    final result = detectSmartInput(input);
    switch (result.kind) {
      case SmartKind.dbFile:
        _openForm(DbImportPage(initialUrl: input));
        break;
      case SmartKind.tvboxConfig:
        _openForm(
          TvBoxImportPage(
            initial: input.startsWith('http') ? input : null,
            initialText: input.startsWith('http') ? null : input,
          ),
        );
        break;
      case SmartKind.kazumiRule:
        _openForm(KazumiImportPage(initialText: input));
        break;
      case SmartKind.pastedSite:
        _openForm(PasteImportPage(initialText: input));
        break;
      case SmartKind.liveList:
        _openForm(
          LiveImportPage(
            initialUrl: input.startsWith('http') ? input : null,
            initialText: input.startsWith('http') ? null : input,
          ),
        );
        break;
      case SmartKind.embyServer:
        _openForm(EmbyFormPage(initialAddress: input));
        break;
      case SmartKind.webdav:
        _openForm(WebDavFormPage(initialAddress: input));
        break;
      case SmartKind.ftpServer:
        if (input.toLowerCase().startsWith('sftp://')) {
          _openForm(const SftpFormPage());
        } else {
          _openForm(FtpFormPage(initialAddress: input));
        }
        break;
      case SmartKind.htmlPage:
        _openForm(HtmlFormPage(initialUrl: input));
        break;
      case SmartKind.directStream:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) =>
                PlayerPage(request: PlayRequest.direct(input, title: '直链播放')),
          ),
        );
        break;
      case SmartKind.codeFile:
        final type = input.toLowerCase().endsWith('.py')
            ? SourceType.codePy
            : input.toLowerCase().endsWith('.php')
            ? SourceType.codePhp
            : SourceType.codeJs;
        _openForm(CodeSourceImportPage(type: type, initialUrl: input));
        break;
      case SmartKind.zipPackage:
        showToast(context, '识别为${result.label}，请用下方本地导入选择文件');
        break;
      case SmartKind.unknown:
        showToast(context, '未识别：${result.detail}');
        break;
    }
  }

  Future<void> _pickLocalFiles() async {
    final summary = await pickAndImportLocalFiles(context);
    if (summary.isNotEmpty && mounted) {
      showToast(context, summary);
      Navigator.popUntil(context, (r) => r.isFirst);
    }
  }

  Future<void> _pickFolder() async {
    final summary = await pickAndMountFolder(context);
    if (summary.isNotEmpty && mounted) {
      showToast(context, summary);
      Navigator.popUntil(context, (r) => r.isFirst);
    }
  }

  Future<void> _pickZip() async {
    final summary = await pickAndImportZip(context);
    if (summary.isNotEmpty && mounted) {
      showToast(context, summary);
      Navigator.popUntil(context, (r) => r.isFirst);
    }
  }
}

// ---------------- 通用表单骨架 ----------------

class _FormScaffold extends StatelessWidget {
  const _FormScaffold({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(title, style: TextStyle(color: pal.text)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: children,
      ),
    );
  }
}

Widget formField(
  BuildContext context,
  String label,
  TextEditingController controller, {
  String hint = '',
  int maxLines = 1,
  bool obscure = false,
}) {
  final pal = context.pal;
  return Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(color: pal.textMuted, fontSize: 13)),
        const SizedBox(height: 6),
        GlassSurface(
          radius: 20,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: TextField(
            controller: controller,
            maxLines: maxLines,
            obscureText: obscure,
            style: TextStyle(color: pal.text),
            decoration: InputDecoration(
              border: InputBorder.none,
              hintText: hint,
              hintStyle: TextStyle(color: pal.textMuted),
            ),
          ),
        ),
      ],
    ),
  );
}

// ---------------- db 导入 ----------------

class DbImportPage extends StatefulWidget {
  const DbImportPage({super.key, this.initialPath, this.initialUrl});
  final String? initialPath;
  final String? initialUrl;
  @override
  State<DbImportPage> createState() => _DbImportPageState();
}

class _DbImportPageState extends State<DbImportPage> {
  final _url = TextEditingController();
  bool _busy = false;
  String? _error;
  List<MediaItem>? _items;
  String _fileName = '';
  String _originPath = '';

  @override
  void initState() {
    super.initState();
    if (widget.initialUrl != null) _url.text = widget.initialUrl!;
    if (widget.initialPath != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _inspectPath(widget.initialPath!),
      );
    }
  }

  Future<void> _pick() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['db', 'sqlite', 'sqlite3'],
    );
    final file = result?.files.firstOrNull;
    if (file?.path != null) {
      _fileName = file!.name;
      await _inspectPath(file.path!);
    }
  }

  Future<void> _inspectPath(String path) async {
    setState(() {
      _busy = true;
      _error = null;
      _originPath = path;
      if (_fileName.isEmpty) _fileName = p.basename(path);
    });
    try {
      final items = await AppScope.of(context).inspectDbFile(path);
      if (mounted) {
        setState(() {
          _items = items;
          _busy = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '识别失败：$e';
          _busy = false;
        });
      }
    }
  }

  Future<void> _downloadAndInspect() async {
    final url = _url.text.trim();
    if (url.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final resp = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 60));
      if (resp.statusCode >= 400) {
        throw HttpException('HTTP ${resp.statusCode}');
      }
      final dir = await getTemporaryDirectory();
      _fileName = p.basename(Uri.parse(url).path);
      final file = File(p.join(dir.path, _fileName));
      await file.writeAsBytes(resp.bodyBytes);
      await _inspectPath(file.path);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '下载失败：$e';
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final items = _items;
    return _FormScaffold(
      title: 'db 片库导入',
      children: [
        Text(
          'SQLite 片库（videos 表）导入后成为本地可搜索片库；'
          '再次导入同名 db 会按 vod_id 差异合并，历史/收藏/进度不丢失。',
          style: TextStyle(color: pal.textMuted, height: 1.6),
        ),
        const SizedBox(height: 18),
        GlassActionButton(
          label: '选择 db 文件',
          primary: true,
          icon: Icons.folder_open,
          onTap: _pick,
        ),
        const SizedBox(height: 16),
        formField(
          context,
          '或填 db 下载链接（可自动检查更新）',
          _url,
          hint: 'https://…/library.db',
        ),
        GlassActionButton(
          label: '下载并识别',
          onTap: _busy ? null : _downloadAndInspect,
        ),
        if (_busy) ...[
          const SizedBox(height: 20),
          const Center(child: CircularProgressIndicator()),
        ],
        if (_error != null) ...[
          const SizedBox(height: 16),
          Text(_error!, style: TextStyle(color: pal.red)),
        ],
        if (items != null) ...[
          const SizedBox(height: 22),
          _DbConfirmCard(
            fileName: _fileName,
            items: items,
            onConfirm: () async {
              final name = p.basenameWithoutExtension(_fileName);
              final (source, merge) = await store.commitDbImport(
                name: name.isEmpty ? 'db 片库' : name,
                originPath: _originPath,
                items: items,
              );
              if (context.mounted) {
                showToast(
                  context,
                  merge == null
                      ? '已导入 ${source.itemCount} 部'
                      : '合并完成：${merge.summary}',
                );
                Navigator.popUntil(context, (r) => r.isFirst);
              }
            },
          ),
        ],
      ],
    );
  }
}

class _DbConfirmCard extends StatelessWidget {
  const _DbConfirmCard({
    required this.fileName,
    required this.items,
    required this.onConfirm,
  });
  final String fileName;
  final List<MediaItem> items;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final stats = dbStats(items);
    return GlassSurface(
      radius: 26,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            fileName,
            style: TextStyle(
              color: pal.text,
              fontSize: 17,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '识别结果：${stats.total} 部 · ${stats.categories.length} 个分类 · '
            '${stats.multiEpisode} 部多集 · 最多 ${stats.maxEpisodes} 集',
            style: TextStyle(color: pal.textMuted, height: 1.6),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final cat in stats.categoriesByCount.take(12))
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: pal.surfaceAlt,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '${cat.key} ${cat.value}',
                    style: TextStyle(color: pal.text, fontSize: 12),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 18),
          GlassActionButton(label: '导入为本地片库', primary: true, onTap: onConfirm),
        ],
      ),
    );
  }
}

// ---------------- 直播导入 ----------------

class LiveImportPage extends StatefulWidget {
  const LiveImportPage({
    super.key,
    this.initialUrl,
    this.initialText,
    this.fileFirst = false,
  });
  final String? initialUrl;
  final String? initialText;
  final bool fileFirst;
  @override
  State<LiveImportPage> createState() => _LiveImportPageState();
}

class _LiveImportPageState extends State<LiveImportPage> {
  late final _url = TextEditingController(text: widget.initialUrl ?? '');
  late final _text = TextEditingController(text: widget.initialText ?? '');
  final _name = TextEditingController(text: '直播频道');
  bool _busy = false;
  String? _error;
  List<LiveChannel>? _channels;
  SourceOrigin _origin = SourceOrigin.url;
  String _location = '';

  Future<void> _parseText(String text, SourceOrigin origin, String loc) async {
    final channels = parseLiveList(text);
    setState(() {
      _channels = channels;
      _origin = origin;
      _location = loc;
      _error = channels.isEmpty ? '没有解析到频道，检查列表格式' : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    return _FormScaffold(
      title: '直播频道导入',
      children: [
        formField(context, '名称', _name),
        formField(context, 'M3U/TXT 列表链接', _url, hint: 'https://…/live.m3u'),
        GlassActionButton(
          label: _busy ? '拉取中…' : '拉取并解析',
          primary: true,
          onTap: _busy
              ? null
              : () async {
                  setState(() {
                    _busy = true;
                    _error = null;
                  });
                  try {
                    final text = await fetchText(_url.text.trim());
                    await _parseText(text, SourceOrigin.url, _url.text.trim());
                  } catch (e) {
                    setState(() => _error = '拉取失败：$e');
                  }
                  if (mounted) setState(() => _busy = false);
                },
        ),
        const SizedBox(height: 14),
        GlassActionButton(
          label: '选择本地 M3U/TXT 文件',
          icon: Icons.folder_open,
          onTap: () async {
            final result = await FilePicker.platform.pickFiles(
              type: FileType.custom,
              allowedExtensions: ['m3u', 'm3u8', 'txt'],
            );
            final file = result?.files.firstOrNull;
            if (file?.path == null) return;
            _name.text = p.basenameWithoutExtension(file!.name);
            final text = await File(file.path!).readAsString();
            await _parseText(text, SourceOrigin.localFile, file.path!);
          },
        ),
        const SizedBox(height: 14),
        formField(context, '或粘贴列表文本', _text, maxLines: 4),
        GlassActionButton(
          label: '解析粘贴文本',
          onTap: () => _parseText(_text.text, SourceOrigin.paste, '粘贴文本'),
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          Text(_error!, style: TextStyle(color: pal.red)),
        ],
        if (_channels != null && _channels!.isNotEmpty) ...[
          const SizedBox(height: 20),
          GlassSurface(
            radius: 24,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '解析到 ${_channels!.length} 个频道 · ${groupChannels(_channels!).length} 个分组',
                  style: TextStyle(
                    color: pal.text,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  groupChannels(_channels!).entries
                      .take(8)
                      .map((e) => '${e.key} ${e.value.length}')
                      .join(' · '),
                  style: TextStyle(color: pal.textMuted),
                ),
                const SizedBox(height: 16),
                GlassActionButton(
                  label: '导入直播源',
                  primary: true,
                  onTap: () async {
                    await store.importLive(
                      name: _name.text.trim().isEmpty
                          ? '直播频道'
                          : _name.text.trim(),
                      origin: _origin,
                      location: _location,
                      channels: _channels!,
                    );
                    if (context.mounted) {
                      showToast(context, '直播源已导入');
                      Navigator.popUntil(context, (r) => r.isFirst);
                    }
                  },
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

// ---------------- TVBox / 粘贴导入 ----------------

class TvBoxImportPage extends StatefulWidget {
  const TvBoxImportPage({super.key, this.initial, this.initialText});
  final String? initial;
  final String? initialText;
  @override
  State<TvBoxImportPage> createState() => _TvBoxImportPageState();
}

class _TvBoxImportPageState extends State<TvBoxImportPage> {
  late final _url = TextEditingController(text: widget.initial ?? '');
  late final _text = TextEditingController(text: widget.initialText ?? '');
  final _name = TextEditingController(text: 'TVBox 配置');
  bool _busy = false;
  String? _error;
  TvBoxConfig? _config;
  SourceOrigin _origin = SourceOrigin.url;
  String _location = '';

  void _parse(String text, SourceOrigin origin, String loc) {
    try {
      setState(() {
        _config = parseTvBoxConfig(text);
        _origin = origin;
        _location = loc;
        _error = null;
      });
    } catch (e) {
      setState(() => _error = '解析失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final config = _config;
    return _FormScaffold(
      title: 'TVBox 影视源',
      children: [
        formField(context, '名称', _name),
        formField(context, '配置地址', _url, hint: 'https://…/config.json'),
        GlassActionButton(
          label: _busy ? '拉取中…' : '拉取并解析',
          primary: true,
          onTap: _busy
              ? null
              : () async {
                  setState(() {
                    _busy = true;
                    _error = null;
                  });
                  try {
                    final text = await fetchText(_url.text.trim());
                    _parse(text, SourceOrigin.url, _url.text.trim());
                  } catch (e) {
                    setState(() => _error = '拉取失败：$e');
                  }
                  if (mounted) setState(() => _busy = false);
                },
        ),
        const SizedBox(height: 14),
        formField(context, '或粘贴配置 JSON', _text, maxLines: 5),
        GlassActionButton(
          label: '解析粘贴配置',
          onTap: () => _parse(_text.text, SourceOrigin.paste, '粘贴配置'),
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          Text(_error!, style: TextStyle(color: pal.red)),
        ],
        if (config != null) ...[
          const SizedBox(height: 20),
          GlassSurface(
            radius: 24,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${config.sites.length} 个站点 · ${config.searchableCount} 个可搜索 · '
                  '${config.lives.length} 条直播 · ${config.parses.length} 个解析',
                  style: TextStyle(
                    color: pal.text,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  config.sites.take(10).map((s) => s.name).join(' · '),
                  style: TextStyle(color: pal.textMuted),
                ),
                const SizedBox(height: 8),
                Text(
                  'CMS 站点可直接浏览/搜索；jar 站点 iOS 不能运行，导入后会标注原因。',
                  style: TextStyle(color: pal.textMuted, fontSize: 13),
                ),
                const SizedBox(height: 16),
                GlassActionButton(
                  label: '导入 TVBox 源',
                  primary: true,
                  onTap: () async {
                    await store.importTvBox(
                      name: _name.text.trim().isEmpty
                          ? 'TVBox 配置'
                          : _name.text.trim(),
                      origin: _origin,
                      location: _location,
                      config: config,
                    );
                    // 配置里的直播链接顺带拉取成直播源（失败不阻塞）。
                    for (final live in config.lives) {
                      final url = '${live['url'] ?? ''}';
                      if (!url.startsWith('http')) continue;
                      try {
                        final text = await fetchText(url);
                        final channels = parseLiveList(text);
                        if (channels.isNotEmpty) {
                          await store.importLive(
                            name: '${live['name'] ?? 'TVBox 直播'}',
                            origin: SourceOrigin.url,
                            location: url,
                            channels: channels,
                          );
                        }
                      } catch (_) {}
                    }
                    if (context.mounted) {
                      showToast(context, 'TVBox 源已导入');
                      Navigator.popUntil(context, (r) => r.isFirst);
                    }
                  },
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class PasteImportPage extends StatefulWidget {
  const PasteImportPage({super.key, this.initialText});
  final String? initialText;
  @override
  State<PasteImportPage> createState() => _PasteImportPageState();
}

class _PasteImportPageState extends State<PasteImportPage> {
  late final _text = TextEditingController(text: widget.initialText ?? '');
  final _name = TextEditingController(text: '粘贴站点');
  String? _error;
  List<TvSite>? _sites;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    return _FormScaffold(
      title: '粘贴站点 / 配置文本',
      children: [
        formField(context, '名称', _name),
        formField(
          context,
          '站点 JSON（{"key":…,"api":…}，含 .js 源）或整份配置',
          _text,
          maxLines: 6,
        ),
        GlassActionButton(
          label: '解析',
          primary: true,
          onTap: () {
            try {
              setState(() {
                _sites = parsePastedSites(_text.text);
                _error = null;
              });
            } catch (e) {
              setState(() => _error = '解析失败：$e');
            }
          },
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          Text(_error!, style: TextStyle(color: pal.red)),
        ],
        if (_sites != null) ...[
          const SizedBox(height: 20),
          GlassSurface(
            radius: 24,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '解析到 ${_sites!.length} 个站点',
                  style: TextStyle(
                    color: pal.text,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _sites!.map((s) => s.name).join(' · '),
                  style: TextStyle(color: pal.textMuted),
                ),
                const SizedBox(height: 16),
                GlassActionButton(
                  label: '导入站点',
                  primary: true,
                  onTap: () async {
                    await store.addSource(
                      SourceRecord(
                        id: store.newId(),
                        type: SourceType.pasteConfig,
                        name: _name.text.trim().isEmpty
                            ? '粘贴站点'
                            : _name.text.trim(),
                        origin: SourceOrigin.paste,
                        location: '粘贴文本',
                        itemCount: _sites!.length,
                        searchableCount: _sites!
                            .where((s) => s.searchable)
                            .length,
                        lastCheckedAt: DateTime.now(),
                        statusNote: '',
                        config: {
                          'sites': _sites!.map((e) => e.toJson()).toList(),
                          'raw': base64Encode(utf8.encode(_text.text)),
                        },
                      ),
                    );
                    if (context.mounted) {
                      showToast(context, '站点已导入');
                      Navigator.popUntil(context, (r) => r.isFirst);
                    }
                  },
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
