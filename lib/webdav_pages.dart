/// WebDAV 页面：添加/编辑表单、目录浏览（面包屑/排序/搜索/封面网格）、
/// 文件详情（TMDB 刮削、选集、字幕自动挂载、收藏/继续观看）。
/// FTP 已自实现接通（ftp.dart）；SFTP 缺 SSH 依赖未接通（ftp_pages 说明）。
library;

import 'dart:io';

import 'package:flutter/material.dart';

import 'glass.dart';
import 'media_name.dart';
import 'models.dart';
import 'pages_main.dart' show EmptyState;
import 'pages_resources.dart' show formField;
import 'play_request.dart';
import 'player_page.dart';
import 'tmdb.dart';
import 'webdav.dart';

// ---------------- 表单 ----------------

class WebDavFormPage extends StatefulWidget {
  const WebDavFormPage({super.key, this.existing, this.initialAddress});
  final SourceRecord? existing;
  final String? initialAddress;
  @override
  State<WebDavFormPage> createState() => _WebDavFormPageState();
}

class _WebDavFormPageState extends State<WebDavFormPage> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _address = TextEditingController();
  late final _path = TextEditingController();
  late final _port = TextEditingController();
  late final _username = TextEditingController(
    text: '${widget.existing?.config['username'] ?? ''}',
  );
  final _password = TextEditingController();
  bool _https = true;
  bool _allowSelfSigned = false;
  bool _busy = false;
  String? _result;

  @override
  void initState() {
    super.initState();
    if (widget.initialAddress != null) {
      final addr = WebDavAddress.parse(widget.initialAddress!);
      _address.text = addr.host;
      _path.text = addr.path;
      _port.text = addr.port?.toString() ?? '';
      _https = addr.https;
    }
    final existing = widget.existing;
    if (existing != null) {
      final store = AppScope.of(context);
      final addr = store.webDavAddressOf(existing);
      _address.text = addr.host;
      _path.text = addr.path;
      _port.text = addr.port?.toString() ?? '';
      _https = addr.https;
      _allowSelfSigned = (existing.config['allowSelfSigned'] ?? false) as bool;
    }
  }

  WebDavClient _buildClient() {
    final addr = WebDavAddress.parse(
      _address.text,
      path: _path.text,
      https: _https,
      port: int.tryParse(_port.text.trim()),
    );
    return WebDavClient(
      address: addr,
      credentials: WebDavCredentials(
        username: _username.text.trim(),
        password: _password.text,
      ),
      allowSelfSigned: _allowSelfSigned,
      httpClient: AppScope.of(context).injectedHttpClient,
    );
  }

  Future<void> _test({required bool save}) async {
    final store = AppScope.of(context);
    if (_address.text.trim().isEmpty) {
      setState(() => _result = '先填服务器地址');
      return;
    }
    // 编辑且密码留空：沿用 Keychain 里已存的密码。
    var client = _buildClient();
    if (widget.existing != null && _password.text.isEmpty) {
      final old = await store.webDavClient(widget.existing!);
      client = WebDavClient(
        address: client.address,
        credentials: WebDavCredentials(
          username: _username.text.trim().isEmpty
              ? old.credentials.username
              : _username.text.trim(),
          password: old.credentials.password,
        ),
        allowSelfSigned: _allowSelfSigned,
        httpClient: store.injectedHttpClient,
      );
    }
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final sw = Stopwatch()..start();
      final count = await client.testConnection();
      sw.stop();
      if (save) {
        final source = await store.saveWebDavSource(
          existing: widget.existing,
          name: _name.text.trim(),
          client: client,
          allowSelfSigned: _allowSelfSigned,
          rootEntryCount: count,
        );
        source.latencyMs = sw.elapsedMilliseconds;
        await store.saveSources();
        if (mounted) {
          Navigator.pop(context);
          showToast(context, 'WebDAV 挂载已保存，根目录 $count 项');
        }
        return;
      }
      setState(() => _result = '连接成功：${sw.elapsedMilliseconds}ms，根目录 $count 项');
    } on WebDavException catch (e) {
      setState(() => _result = e.message);
    } catch (e) {
      setState(() => _result = '连接失败：$e');
    }
    if (mounted) setState(() => _busy = false);
  }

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
          widget.existing == null ? '添加 WebDAV 挂载' : '编辑 WebDAV 挂载',
          style: TextStyle(color: pal.text),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          formField(context, '名称（可空）', _name, hint: '如：家里 NAS'),
          formField(context, '服务器地址', _address, hint: 'dav.example.com 或完整地址'),
          formField(context, '挂载路径', _path, hint: '/dav/影视'),
          formField(context, '端口（可空）', _port, hint: '留空用默认端口'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('HTTPS', style: TextStyle(color: pal.text)),
            value: _https,
            onChanged: (v) => setState(() => _https = v),
          ),
          formField(context, '用户名', _username),
          formField(
            context,
            widget.existing == null ? '密码' : '密码（留空不改）',
            _password,
            obscure: true,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('允许自签证书', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '默认关。开启后不校验 HTTPS 证书，有中间人风险，只对你信任的服务器开。',
              style: TextStyle(color: pal.textMuted),
            ),
            value: _allowSelfSigned,
            onChanged: (v) => setState(() => _allowSelfSigned = v),
          ),
          const SizedBox(height: 8),
          Text(
            '密码只存 iOS Keychain，不明文落盘。FTP 挂载在添加资源里单独入口；SFTP 缺 SSH 依赖未接通，可存草稿。',
            style: TextStyle(color: pal.textMuted, fontSize: 13, height: 1.6),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: GlassActionButton(
                  label: _busy ? '测试中…' : '测试连接',
                  onTap: _busy ? null : () => _test(save: false),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: GlassActionButton(
                  label: '保存挂载',
                  primary: true,
                  onTap: _busy ? null : () => _test(save: true),
                ),
              ),
            ],
          ),
          if (_result != null) ...[
            const SizedBox(height: 14),
            Text(_result!, style: TextStyle(color: pal.textMuted, height: 1.6)),
          ],
        ],
      ),
    );
  }
}

// ---------------- 目录浏览 ----------------

class WebDavBrowserPage extends StatefulWidget {
  const WebDavBrowserPage({super.key, required this.source, this.initialPath});
  final SourceRecord source;
  final String? initialPath;
  @override
  State<WebDavBrowserPage> createState() => _WebDavBrowserPageState();
}

class _WebDavBrowserPageState extends State<WebDavBrowserPage> {
  late String _path;
  List<WebDavEntry>? _entries;
  String? _error;
  bool _loading = true;
  String _query = '';
  WebDavSort _sort = WebDavSort.name;
  bool _ascending = true;

  @override
  void initState() {
    super.initState();
    _path = widget.initialPath ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final store = AppScope.of(context);
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final client = await store.webDavClient(widget.source);
      if (_path.isEmpty) _path = client.rootPath;
      final entries = await client.list(_path);
      if (mounted) {
        setState(() {
          _entries = entries;
          _loading = false;
        });
      }
    } on WebDavException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  List<String> get _crumbs =>
      _path.split('/').where((e) => e.isNotEmpty).toList();

  void _goToCrumb(int index) {
    final crumbs = _crumbs;
    setState(() {
      _path = index < 0 ? '/' : '/${crumbs.take(index + 1).join('/')}/';
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final entries = sortWebDavEntries(
      (_entries ?? const [])
          .where(
            (e) =>
                _query.isEmpty ||
                e.name.toLowerCase().contains(_query.toLowerCase()) ||
                normalizeTitle(e.parsed.title).contains(normalizeTitle(_query)),
          )
          .toList(),
      _sort,
      ascending: _ascending,
    );
    final folders = entries.where((e) => e.isCollection).toList();
    final files = entries.where((e) => !e.isCollection).toList();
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
          PopupMenuButton<String>(
            icon: Icon(Icons.sort_rounded, color: pal.text),
            onSelected: (v) => setState(() {
              switch (v) {
                case 'name':
                  _sort = WebDavSort.name;
                case 'size':
                  _sort = WebDavSort.size;
                case 'modified':
                  _sort = WebDavSort.modified;
                case 'direction':
                  _ascending = !_ascending;
              }
            }),
            itemBuilder: (_) => [
              CheckedPopupMenuItem(
                value: 'name',
                checked: _sort == WebDavSort.name,
                child: const Text('按名称'),
              ),
              CheckedPopupMenuItem(
                value: 'size',
                checked: _sort == WebDavSort.size,
                child: const Text('按大小'),
              ),
              CheckedPopupMenuItem(
                value: 'modified',
                checked: _sort == WebDavSort.modified,
                child: const Text('按修改时间'),
              ),
              PopupMenuItem(
                value: 'direction',
                child: Text(_ascending ? '切换为倒序' : '切换为正序'),
              ),
            ],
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
                  hintText: '搜索当前挂载（当前目录）',
                  hintStyle: TextStyle(color: pal.textMuted),
                ),
                onChanged: (v) => setState(() => _query = v.trim()),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 38,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              children: [
                GlassActionButton(label: '根目录', onTap: () => _goToCrumb(-1)),
                for (var i = 0; i < _crumbs.length; i++) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Icon(
                      Icons.chevron_right,
                      color: pal.textMuted,
                      size: 18,
                    ),
                  ),
                  GlassActionButton(
                    label: _crumbs[i],
                    primary: i == _crumbs.length - 1,
                    onTap: () => _goToCrumb(i),
                  ),
                ],
              ],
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
                        Text(
                          _error!,
                          style: TextStyle(color: pal.red, height: 1.6),
                        ),
                        const SizedBox(height: 14),
                        GlassActionButton(label: '重试', onTap: _load),
                      ],
                    ),
                  )
                : entries.isEmpty
                ? const EmptyState(message: '这个目录是空的，或没有符合搜索的文件。')
                : ListView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 50),
                    children: [
                      for (final folder in folders)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.folder_rounded,
                            color: pal.orange,
                            size: 30,
                          ),
                          title: Text(
                            folder.name,
                            style: TextStyle(color: pal.text),
                          ),
                          subtitle: Text(
                            folder.modified == null
                                ? '文件夹'
                                : '文件夹 · ${timeAgo(folder.modified)}',
                            style: TextStyle(color: pal.textMuted),
                          ),
                          trailing: Icon(
                            Icons.chevron_right,
                            color: pal.textMuted,
                          ),
                          onTap: () {
                            setState(() => _path = folder.href);
                            _load();
                          },
                        ),
                      if (files.isNotEmpty) ...[
                        const SizedBox(height: 10),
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
                          itemCount: files.length,
                          itemBuilder: (ctx, i) {
                            final file = files[i];
                            final parsed = file.parsed;
                            final scrape = store.cachedScrape(
                              parsed.title,
                              year: parsed.year,
                              mediaTypeHint: parsed.isEpisode ? 'tv' : null,
                            );
                            return GestureDetector(
                              onTap: () {
                                if (file.isPlayable) {
                                  Navigator.push(
                                    ctx,
                                    MaterialPageRoute(
                                      builder: (_) => WebDavFileDetailPage(
                                        source: widget.source,
                                        entry: file,
                                        siblings: _entries ?? const [],
                                      ),
                                    ),
                                  );
                                } else {
                                  showToast(
                                    ctx,
                                    file.isSubtitle
                                        ? '字幕文件，播放同目录视频时自动挂载'
                                        : '这类文件暂不支持打开',
                                  );
                                }
                              },
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: _FileCover(
                                      entry: file,
                                      scrape: scrape,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    parsed.title,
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
                                      if (parsed.episodeLabel.isNotEmpty)
                                        parsed.episodeLabel,
                                      formatBytes(file.size),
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
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _FileCover extends StatelessWidget {
  const _FileCover({required this.entry, this.scrape});
  final WebDavEntry entry;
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
              entry.isAudio
                  ? Icons.music_note_rounded
                  : entry.isSubtitle
                  ? Icons.subtitles_rounded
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

// ---------------- 文件详情 ----------------

class WebDavFileDetailPage extends StatefulWidget {
  const WebDavFileDetailPage({
    super.key,
    required this.source,
    required this.entry,
    required this.siblings,
  });
  final SourceRecord source;
  final WebDavEntry entry;
  final List<WebDavEntry> siblings;
  @override
  State<WebDavFileDetailPage> createState() => _WebDavFileDetailPageState();
}

class _WebDavFileDetailPageState extends State<WebDavFileDetailPage> {
  TmdbCacheEntry? _scrape;
  String? _scrapeNote;
  bool _scraping = false;

  ParsedMediaName get _parsed => widget.entry.parsed;
  String get _userKey => '${widget.source.id}:${widget.entry.href}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _runScrape());
  }

  Future<void> _runScrape({bool force = false}) async {
    final store = AppScope.of(context);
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
        _parsed.title,
        year: _parsed.year,
        mediaTypeHint: _parsed.isEpisode ? 'tv' : null,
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

  Future<void> _play(WebDavEntry entry) async {
    final store = AppScope.of(context);
    final client = await store.webDavClient(widget.source);
    final episodes = sameSeriesEpisodes(entry, widget.siblings);
    final index = episodes.indexWhere((e) => e.href == entry.href);
    final history = store.userData.history
        .where((e) => e.userKey == '${widget.source.id}:${entry.href}')
        .firstOrNull;
    final poster = _scrape != null && _scrape!.reliable
        ? store.tmdbConfig.imageUrl(_scrape!.title.posterPath)
        : '';
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          request: client.playRequestFor(
            entry,
            sourceId: widget.source.id,
            siblings: widget.siblings,
            poster: poster,
            startPosition: history != null && history.positionSec > 0
                ? Duration(seconds: history.positionSec)
                : Duration.zero,
          ),
          lines: [
            PlayLine(
              '同目录选集',
              episodes
                  .map(
                    (e) => Episode(
                      e.parsed.episodeLabel.isEmpty
                          ? e.name
                          : e.parsed.episodeLabel,
                      client.resolveUrl(e.href),
                    ),
                  )
                  .toList(),
            ),
          ],
          episodeIndex: index < 0 ? 0 : index,
          episodeResolver: (line, ep) async {
            final target = episodes[ep];
            final h = store.userData.history
                .where((e) => e.userKey == '${widget.source.id}:${target.href}')
                .firstOrNull;
            return (
              client.playRequestFor(
                target,
                sourceId: widget.source.id,
                siblings: widget.siblings,
                poster: poster,
                startPosition: h != null && h.positionSec > 0
                    ? Duration(seconds: h.positionSec)
                    : Duration.zero,
              ),
              null,
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final entry = widget.entry;
    final episodes = sameSeriesEpisodes(entry, widget.siblings);
    final subs = matchSubtitles(entry, widget.siblings);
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
                          reliable ? _scrape!.title.title : _parsed.title,
                          style: TextStyle(
                            color: pal.text,
                            fontSize: 27,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          [
                            if (_parsed.year != null) '${_parsed.year}',
                            if (_parsed.episodeLabel.isNotEmpty)
                              _parsed.episodeLabel,
                            formatBytes(entry.size),
                            widget.source.name,
                            ..._parsed.badges,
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
                    '文件：${entry.name}',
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
                            primary: ep.href == entry.href,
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
