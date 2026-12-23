/// FTP 页面：添加/编辑表单、目录浏览、递归搜索、本地代理播放；
/// SFTP 卡点说明 + 草稿保存（明确未接通，替代 WebDAV/FTP）。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'ftp.dart';
import 'glass.dart';
import 'media_name.dart';
import 'models.dart';
import 'pages_main.dart' show EmptyState;
import 'pages_resources.dart' show formField;
import 'play_request.dart';
import 'player_page.dart';
import 'tmdb.dart';

// ---------------- FTP 表单 ----------------

class FtpFormPage extends StatefulWidget {
  const FtpFormPage({super.key, this.existing, this.initialAddress});
  final SourceRecord? existing;
  final String? initialAddress;
  @override
  State<FtpFormPage> createState() => _FtpFormPageState();
}

class _FtpFormPageState extends State<FtpFormPage> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _address = TextEditingController();
  late final _path = TextEditingController();
  late final _port = TextEditingController();
  late final _username = TextEditingController(
    text: '${widget.existing?.config['username'] ?? ''}',
  );
  final _password = TextEditingController();
  bool _busy = false;
  String? _result;

  @override
  void initState() {
    super.initState();
    if (widget.initialAddress != null) {
      final addr = FtpAddress.parse(widget.initialAddress!);
      _address.text = addr.host;
      _path.text = addr.path;
      _port.text = '${addr.port}';
    }
    final existing = widget.existing;
    if (existing != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final addr = AppScope.of(context).ftpAddressOf(existing);
        setState(() {
          _address.text = addr.host;
          _path.text = addr.path;
          _port.text = '${addr.port}';
        });
      });
    }
  }

  Future<FtpClient> _buildClient() async {
    final store = AppScope.of(context);
    final addr = FtpAddress.parse(
      _address.text,
      path: _path.text,
      port: int.tryParse(_port.text.trim()),
    );
    var username = _username.text.trim();
    var password = _password.text;
    // 编辑且密码留空：沿用 Keychain 已存密码。
    if (widget.existing != null && password.isEmpty) {
      final old = await store.ftpClient(widget.existing!);
      if (username.isEmpty) username = old.credentials.username;
      password = old.credentials.password;
    }
    return FtpClient(
      address: addr,
      credentials: FtpCredentials(
        username: username.isEmpty ? 'anonymous' : username,
        password: password,
      ),
    );
  }

  Future<void> _test({required bool save}) async {
    final store = AppScope.of(context);
    if (_address.text.trim().isEmpty) {
      setState(() => _result = '先填服务器地址');
      return;
    }
    setState(() {
      _busy = true;
      _result = null;
    });
    final client = await _buildClient();
    try {
      final sw = Stopwatch()..start();
      final count = await client.testConnection();
      sw.stop();
      if (save) {
        final source = await store.saveFtpSource(
          existing: widget.existing,
          name: _name.text.trim(),
          client: client,
          rootEntryCount: count,
        );
        source.latencyMs = sw.elapsedMilliseconds;
        await store.saveSources();
        if (mounted) {
          Navigator.pop(context);
          showToast(context, 'FTP 挂载已保存，根目录 $count 项');
        }
        return;
      }
      setState(
        () => _result =
            '连接成功：${sw.elapsedMilliseconds}ms，根目录 $count 项'
            '（${client.supportsMlsd ? 'MLSD' : 'LIST'}）',
      );
    } on FtpException catch (e) {
      setState(() => _result = e.message);
      await client.close();
    } catch (e) {
      setState(() => _result = '连接失败：$e');
      await client.close();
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
          widget.existing == null ? '添加 FTP 挂载' : '编辑 FTP 挂载',
          style: TextStyle(color: pal.text),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          formField(context, '名称（可空）', _name, hint: '如：家里 NAS'),
          formField(context, '服务器地址', _address, hint: 'ftp.example.com'),
          formField(context, '起始目录', _path, hint: '/影视'),
          formField(context, '端口', _port, hint: '默认 21'),
          formField(context, '用户名', _username, hint: '匿名填 anonymous'),
          formField(
            context,
            widget.existing == null ? '密码' : '密码（留空不改）',
            _password,
            obscure: true,
          ),
          Text(
            '密码只存 iOS Keychain，不明文落盘。FTP 本身是明文协议，'
            '账号密码在网络上不加密，只建议在可信网络/内网使用；'
            '播放走本机回环代理，密码不进播放地址。',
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

// ---------------- SFTP 卡点 + 草稿 ----------------

/// SFTP 未接通说明：写清卡点与替代，不做假入口。
class SftpFormPage extends StatefulWidget {
  const SftpFormPage({super.key, this.existing});
  final SourceRecord? existing;
  @override
  State<SftpFormPage> createState() => _SftpFormPageState();
}

class _SftpFormPageState extends State<SftpFormPage> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _host = TextEditingController(
    text: '${widget.existing?.config['host'] ?? ''}',
  );
  late final _port = TextEditingController(
    text: '${widget.existing?.config['port'] ?? 22}',
  );
  late final _path = TextEditingController(
    text: '${widget.existing?.config['path'] ?? '/'}',
  );
  late final _username = TextEditingController(
    text: '${widget.existing?.config['username'] ?? ''}',
  );
  final _password = TextEditingController();
  bool _busy = false;
  String? _result;

  Future<void> _probePort() async {
    final host = _host.text.trim();
    final port = int.tryParse(_port.text.trim()) ?? 22;
    if (host.isEmpty) {
      setState(() => _result = '先填服务器地址');
      return;
    }
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final sw = Stopwatch()..start();
      final socket = await Socket.connect(
        host,
        port,
        timeout: const Duration(seconds: 10),
      );
      // 只读 SSH banner 证明端口是 SSH 服务，不做握手/登录（未接通）。
      final banner = await socket
          .map((d) => String.fromCharCodes(d))
          .first
          .timeout(const Duration(seconds: 5), onTimeout: () => '');
      await socket.close();
      sw.stop();
      setState(
        () => _result =
            '端口可达（${sw.elapsedMilliseconds}ms）'
            '${banner.trim().isEmpty ? '' : '，SSH banner：${banner.trim()}'}。'
            '这只是端口探测，SFTP 登录/浏览尚未接通。',
      );
    } catch (e) {
      setState(() => _result = '端口探测失败：$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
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
        title: Text('SFTP 挂载（未接通）', style: TextStyle(color: pal.text)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: pal.orange.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Text(
              'SFTP 卡点：它跑在 SSH 传输层之上，需要密钥交换、主机密钥校验、'
              '加密套件与 SFTP 子系统整套实现；当前离线环境拿不到可用的 SSH 依赖，'
              '自研加密协议既不可靠也不安全，所以本批不假装接通。\n'
              '替代方案：同一台 NAS/服务器通常也能开 WebDAV 或 FTP，'
              '用本应用已接通的 WebDAV / FTP 挂载即可浏览播放；'
              'SFTP 配置可先存草稿（密码进 Keychain），依赖可得后直接启用。',
              style: TextStyle(color: pal.text, height: 1.6),
            ),
          ),
          const SizedBox(height: 18),
          formField(context, '名称（可空）', _name),
          formField(context, '服务器地址', _host, hint: 'nas.example.com'),
          formField(context, '端口', _port, hint: '默认 22'),
          formField(context, '起始目录', _path, hint: '/'),
          formField(context, '用户名', _username),
          formField(
            context,
            widget.existing == null ? '密码' : '密码（留空不改）',
            _password,
            obscure: true,
          ),
          Row(
            children: [
              Expanded(
                child: GlassActionButton(
                  label: _busy ? '探测中…' : '探测端口（非登录）',
                  onTap: _busy ? null : _probePort,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: GlassActionButton(
                  label: '保存草稿',
                  primary: true,
                  onTap: () async {
                    await store.saveSftpDraft(
                      existing: widget.existing,
                      name: _name.text.trim(),
                      host: _host.text.trim(),
                      port: int.tryParse(_port.text.trim()) ?? 22,
                      path: _path.text.trim().isEmpty ? '/' : _path.text.trim(),
                      username: _username.text.trim(),
                      password: _password.text,
                    );
                    if (context.mounted) {
                      Navigator.pop(context);
                      showToast(context, 'SFTP 草稿已保存（未接通）');
                    }
                  },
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

// ---------------- 目录浏览 / 搜索 ----------------

class FtpBrowserPage extends StatefulWidget {
  const FtpBrowserPage({super.key, required this.source});
  final SourceRecord source;
  @override
  State<FtpBrowserPage> createState() => _FtpBrowserPageState();
}

class _FtpBrowserPageState extends State<FtpBrowserPage> {
  String _path = '';
  List<FtpEntry>? _entries;
  List<FtpEntry>? _searchResults;
  String? _error;
  bool _loading = true;
  bool _searching = false;
  String _query = '';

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
      _searchResults = null;
    });
    try {
      final client = await store.ftpClient(widget.source);
      if (_path.isEmpty) _path = client.rootPath;
      final entries = await client.list(_path);
      if (mounted) {
        setState(() {
          _entries = entries;
          _loading = false;
        });
      }
    } on FtpException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _runSearch() async {
    if (_query.isEmpty) {
      setState(() => _searchResults = null);
      return;
    }
    final store = AppScope.of(context);
    setState(() => _searching = true);
    try {
      final client = await store.ftpClient(widget.source);
      final results = await client.search(_query, from: _path);
      if (mounted) {
        setState(() {
          _searchResults = results;
          _searching = false;
        });
      }
    } on FtpException catch (e) {
      if (mounted) {
        setState(() => _searching = false);
        showToast(context, e.message);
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
    final showingSearch = _searchResults != null;
    final entries = showingSearch
        ? _searchResults!
        : (_entries ?? const <FtpEntry>[])
              .where(
                (e) =>
                    _query.isEmpty ||
                    e.name.toLowerCase().contains(_query.toLowerCase()),
              )
              .toList();
    final folders = entries.where((e) => e.isDirectory).toList();
    final files = entries.where((e) => !e.isDirectory).toList();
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
            child: Row(
              children: [
                Expanded(
                  child: GlassSurface(
                    radius: 26,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: TextField(
                      style: TextStyle(color: pal.text),
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        icon: Icon(Icons.search, color: pal.textMuted),
                        hintText: '搜索当前挂载（递归 3 层）',
                        hintStyle: TextStyle(color: pal.textMuted),
                      ),
                      onChanged: (v) => setState(() => _query = v.trim()),
                      onSubmitted: (_) => _runSearch(),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                GlassActionButton(
                  label: _searching ? '搜索中…' : '搜索',
                  onTap: _searching ? null : _runSearch,
                ),
              ],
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
                ? EmptyState(
                    message: showingSearch
                        ? '没搜到「$_query」（递归 3 层内）。'
                        : '这个目录是空的，或没有符合搜索的文件。',
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 50),
                    children: [
                      if (showingSearch)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(
                            '搜索结果 ${entries.length} 项（点文件进详情，目录进目录）',
                            style: TextStyle(color: pal.textMuted),
                          ),
                        ),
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
                            showingSearch ? folder.path : '文件夹',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: pal.textMuted),
                          ),
                          trailing: Icon(
                            Icons.chevron_right,
                            color: pal.textMuted,
                          ),
                          onTap: () {
                            setState(() => _path = folder.path);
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
                                      builder: (_) => FtpFileDetailPage(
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
                                    child: _FtpCover(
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

class _FtpCover extends StatelessWidget {
  const _FtpCover({required this.entry, this.scrape});
  final FtpEntry entry;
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

// ---------------- 文件详情（代理播放/字幕下载缓存/刮削） ----------------

class FtpFileDetailPage extends StatefulWidget {
  const FtpFileDetailPage({
    super.key,
    required this.source,
    required this.entry,
    required this.siblings,
  });
  final SourceRecord source;
  final FtpEntry entry;
  final List<FtpEntry> siblings;
  @override
  State<FtpFileDetailPage> createState() => _FtpFileDetailPageState();
}

class _FtpFileDetailPageState extends State<FtpFileDetailPage> {
  TmdbCacheEntry? _scrape;
  String? _scrapeNote;
  bool _scraping = false;
  bool _preparing = false;

  ParsedMediaName get _parsed => widget.entry.parsed;
  String get _userKey => '${widget.source.id}:${widget.entry.path}';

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

  /// 字幕先 RETR 下载缓存到本地，再作为本地路径挂给内核。
  Future<List<String>> _cacheSubtitles(FtpEntry entry) async {
    final store = AppScope.of(context);
    final subs = matchFtpSubtitles(entry, widget.siblings);
    if (subs.isEmpty) return const [];
    final client = await store.ftpClient(widget.source);
    final docs = await store.appDocsDir();
    final dir = Directory(p.join(docs.path, 'ftp_subtitles', widget.source.id));
    await dir.create(recursive: true);
    final paths = <String>[];
    for (final sub in subs) {
      final dest = File(p.join(dir.path, sub.name));
      if (!await dest.exists() || await dest.length() != sub.size) {
        await client.downloadTo(sub.path, dest);
      }
      paths.add(dest.path);
    }
    return paths;
  }

  Future<void> _play(FtpEntry entry) async {
    final store = AppScope.of(context);
    setState(() => _preparing = true);
    try {
      final proxy = await store.ftpProxy(widget.source);
      final episodes = sameSeriesFtpEpisodes(entry, widget.siblings);
      final index = episodes.indexWhere((e) => e.path == entry.path);
      Future<PlayRequest> requestFor(FtpEntry e) async {
        final history = store.userData.history
            .where((h) => h.userKey == '${widget.source.id}:${e.path}')
            .firstOrNull;
        return proxy.playRequestFor(
          e,
          sourceId: widget.source.id,
          subtitleLocalPaths: await _cacheSubtitles(e),
          poster: _scrape != null && _scrape!.reliable
              ? store.tmdbConfig.imageUrl(_scrape!.title.posterPath)
              : '',
          startPosition: history != null && history.positionSec > 0
              ? Duration(seconds: history.positionSec)
              : Duration.zero,
        );
      }

      final request = await requestFor(entry);
      if (!mounted) return;
      setState(() => _preparing = false);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PlayerPage(
            request: request,
            lines: episodes.length > 1
                ? [
                    PlayLine('同目录选集', [
                      for (final e in episodes)
                        Episode(
                          e.parsed.episodeLabel.isEmpty
                              ? e.name
                              : e.parsed.episodeLabel,
                          proxy.urlFor(e),
                        ),
                    ]),
                  ]
                : const [],
            episodeIndex: index < 0 ? 0 : index,
            episodeResolver: episodes.length > 1
                ? (line, ep) async => (await requestFor(episodes[ep]), null)
                : null,
          ),
        ),
      );
    } on FtpException catch (e) {
      if (mounted) {
        setState(() => _preparing = false);
        showToast(context, e.message);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final entry = widget.entry;
    final episodes = sameSeriesFtpEpisodes(entry, widget.siblings);
    final subs = matchFtpSubtitles(entry, widget.siblings);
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
                    label: _preparing
                        ? '准备中…'
                        : history != null && history.positionSec > 0
                        ? '继续播放'
                        : '播放',
                    icon: Icons.play_arrow_rounded,
                    primary: true,
                    onTap: _preparing ? null : () => _play(entry),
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
                  const SizedBox(height: 20),
                  Text(
                    '文件：${entry.path}',
                    style: TextStyle(color: pal.textMuted, height: 1.6),
                  ),
                  Text(
                    subs.isEmpty
                        ? '同目录外挂字幕：无'
                        : '同目录外挂字幕：${subs.map((e) => e.name).join('、')}（播放时下载缓存并自动挂载）',
                    style: TextStyle(color: pal.textMuted, height: 1.6),
                  ),
                  Text(
                    '播放走本机回环代理（Range/REST 断点），密码不进播放地址。',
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
