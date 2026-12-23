/// Emby 页面：添加/编辑表单（账号登录 + Quick Connect）、媒体库浏览、
/// 详情（季/集、收藏/已看同步、版本/音轨/字幕选择）、首页整合区。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'emby.dart';
import 'glass.dart';
import 'models.dart';
import 'pages_main.dart' show EmptyState;
import 'play_request.dart';
import 'player_page.dart';
import 'store.dart';

// ---------------- 通用小组件 ----------------

class EmbyPoster extends StatelessWidget {
  const EmbyPoster({
    super.key,
    required this.client,
    required this.item,
    this.width = 112,
  });
  final EmbyClient client;
  final EmbyItem item;
  final double width;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final hue = (item.name.hashCode % 360).abs().toDouble();
    Widget fallback() {
      final c1 = HSLColor.fromAHSL(1, hue, 0.42, 0.30).toColor();
      final c2 = HSLColor.fromAHSL(1, (hue + 50) % 360, 0.45, 0.16).toColor();
      return Container(
        decoration: BoxDecoration(gradient: LinearGradient(colors: [c1, c2])),
        padding: const EdgeInsets.all(10),
        alignment: Alignment.bottomLeft,
        child: Text(
          item.name,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w800,
            height: 1.25,
          ),
        ),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        width: width,
        height: width * 1.42,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.network(
              client.imageUrl(item.id, tag: item.primaryImageTag),
              headers: client.imageHeaders,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => fallback(),
              loadingBuilder: (_, child, progress) =>
                  progress == null ? child : fallback(),
            ),
            if (item.progress > 0 && item.progress < 1)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  value: item.progress,
                  minHeight: 4,
                  color: pal.accent,
                  backgroundColor: Colors.black45,
                ),
              ),
            if (item.played)
              const Positioned(
                top: 6,
                right: 6,
                child: Icon(
                  Icons.check_circle,
                  color: Colors.white,
                  size: 18,
                  shadows: [Shadow(color: Colors.black, blurRadius: 4)],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

void openEmbyDetail(BuildContext context, SourceRecord source, EmbyItem item) {
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => EmbyDetailPage(source: source, item: item),
    ),
  );
}

/// 协商并打开播放器；选集切换时逐集重新协商，进度上报跟随当前集。
Future<void> openEmbyPlayer(
  BuildContext context, {
  required SourceRecord source,
  required EmbyItem item,
  List<EmbyItem> episodes = const [],
  String? mediaSourceId,
  int? audioStreamIndex,
  int? subtitleStreamIndex,
}) async {
  final store = AppScope.of(context);
  final client = store.embyClientFor(source.id);
  if (client == null) {
    showToast(context, '这个 Emby 源还没登录，编辑里重新登录');
    return;
  }
  final holder = _PlaybackHolder();
  Future<EmbyPlayback> negotiate(EmbyItem ep) async {
    final playback = await client.negotiatePlayback(
      ep,
      sourceId: source.id,
      mediaSourceId: mediaSourceId,
      audioStreamIndex: audioStreamIndex,
      subtitleStreamIndex: subtitleStreamIndex,
      preferredSubtitle: store.settings.preferredSubtitle,
      startPosition: ep.resumePosition,
    );
    holder.current = playback;
    return playback;
  }

  try {
    final playback = await negotiate(item);
    if (!context.mounted) return;
    final epIndex = episodes.indexWhere((e) => e.id == item.id);
    final lines = episodes.isEmpty
        ? const <PlayLine>[]
        : [
            PlayLine('选集', [
              for (final ep in episodes)
                Episode(
                  ep.episodeLabel.isEmpty
                      ? ep.name
                      : '${ep.episodeLabel} ${ep.name}',
                  'emby://${ep.id}',
                ),
            ]),
          ];
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          request: playback.request,
          transcodeRequest: playback.transcodeRequest,
          playMethod: playback.playMethod,
          lines: lines,
          episodeIndex: epIndex < 0 ? 0 : epIndex,
          episodeResolver: episodes.isEmpty
              ? null
              : (line, ep) async {
                  final next = await negotiate(episodes[ep]);
                  return (next.request, next.transcodeRequest);
                },
          onPlaybackEvent: (event, position, isPaused, method) async {
            final current = holder.current;
            if (current == null) return;
            switch (event) {
              case 'playing':
                await client.reportPlaying(
                  current,
                  position: position,
                  isPaused: isPaused,
                  playMethod: method.isEmpty ? null : method,
                );
              case 'stopped':
                await client.reportStopped(current, position: position);
              default:
                await client.reportProgress(
                  current,
                  position: position,
                  isPaused: isPaused,
                  eventName: isPaused ? 'pause' : 'timeupdate',
                  playMethod: method.isEmpty ? null : method,
                );
            }
          },
        ),
      ),
    );
  } on EmbyException catch (e) {
    if (context.mounted) showToast(context, e.message);
  } catch (e) {
    if (context.mounted) showToast(context, '播放协商失败：$e');
  }
}

class _PlaybackHolder {
  EmbyPlayback? current;
}

// ---------------- 添加 / 编辑表单 ----------------

class EmbyFormPage extends StatefulWidget {
  const EmbyFormPage({super.key, this.existing, this.initialAddress = ''});
  final SourceRecord? existing;
  final String initialAddress;
  @override
  State<EmbyFormPage> createState() => _EmbyFormPageState();
}

class _EmbyFormPageState extends State<EmbyFormPage> {
  late final TextEditingController _name;
  late final TextEditingController _host;
  late final TextEditingController _path;
  late final TextEditingController _port;
  late final TextEditingController _username;
  final _password = TextEditingController();
  bool _https = true;
  bool _allowSelfSigned = false;
  bool _busy = false;
  String? _result;
  Timer? _qcTimer;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    final address = existing != null
        ? EmbyAddress.fromJson(
            ((existing.config['address'] as Map?) ?? const {})
                .cast<String, dynamic>(),
          )
        : EmbyAddress.parse(widget.initialAddress);
    _name = TextEditingController(text: existing?.name ?? '');
    _host = TextEditingController(
      text: address.host.isEmpty && widget.initialAddress.isNotEmpty
          ? widget.initialAddress
          : address.host,
    );
    _path = TextEditingController(text: address.path);
    _port = TextEditingController(
      text: address.port == null ? '' : '${address.port}',
    );
    _username = TextEditingController(
      text: '${existing?.config['username'] ?? ''}',
    );
    _https = address.https;
    _allowSelfSigned = (existing?.config['allowSelfSigned'] ?? false) as bool;
  }

  @override
  void dispose() {
    _qcTimer?.cancel();
    super.dispose();
  }

  EmbyAddress get _address => EmbyAddress.parse(
    _host.text,
    path: _path.text,
    https: _https,
    port: int.tryParse(_port.text.trim()),
  );

  EmbyClient _makeClient(AppStore store) {
    final existing = widget.existing;
    final oldClient = existing == null
        ? null
        : store.embyClientFor(existing.id);
    return EmbyClient(
      address: _address,
      deviceId:
          oldClient?.deviceId ??
          (existing?.config['deviceId'] as String?) ??
          'newplayer-${store.newId()}',
      credentials: oldClient?.credentials ?? const EmbyCredentials(),
      apiPrefix: existing?.config['apiPrefix'] as String?,
      allowSelfSigned: _allowSelfSigned,
    );
  }

  Future<void> _test() async {
    final store = AppScope.of(context);
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final sw = Stopwatch()..start();
      final info = await _makeClient(store).testConnection();
      sw.stop();
      _result =
          '连通：${info.serverName.isEmpty ? 'Emby 服务器' : info.serverName}'
          '${info.version.isEmpty ? '' : ' · v${info.version}'} · ${sw.elapsedMilliseconds}ms';
    } on EmbyException catch (e) {
      _result = e.message;
    } catch (e) {
      _result = '连接失败：$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _loginAndSave() async {
    final store = AppScope.of(context);
    final username = _username.text.trim();
    if (username.isEmpty) {
      setState(() => _result = '请填用户名，或用 Quick Connect 登录');
      return;
    }
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final client = _makeClient(store);
      final password = _password.text.isNotEmpty
          ? _password.text
          : client.credentials.password;
      if (password.isEmpty) {
        setState(() {
          _busy = false;
          _result = '请填密码（编辑已有源时留空表示不改，但首次登录必须填）';
        });
        return;
      }
      await client.login(username, password);
      await _save(store, client);
    } on EmbyException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _result = e.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _result = '登录失败：$e';
        });
      }
    }
  }

  Future<void> _save(AppStore store, EmbyClient client) async {
    final source = await store.saveEmbySource(
      existing: widget.existing,
      name: _name.text.trim(),
      client: client,
      allowSelfSigned: _allowSelfSigned,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    showToast(context, '已登录「${source.name}」，${source.categoryCount} 个媒体库');
    Navigator.popUntil(context, (r) => r.isFirst);
  }

  Future<void> _quickConnect() async {
    final store = AppScope.of(context);
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final client = _makeClient(store);
      final session = await client.quickConnectInitiate();
      if (!mounted) return;
      setState(() => _busy = false);
      var polls = 0;
      await showGlassSheet(
        context,
        title: 'Quick Connect',
        builder: (ctx) {
          _qcTimer?.cancel();
          _qcTimer = Timer.periodic(const Duration(seconds: 3), (timer) async {
            polls++;
            if (polls > 40) {
              timer.cancel();
              if (ctx.mounted) Navigator.pop(ctx);
              if (mounted) setState(() => _result = 'Quick Connect 超时，请重试');
              return;
            }
            try {
              final done = await client.quickConnectPoll(session.secret);
              if (done) {
                timer.cancel();
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  setState(() => _busy = true);
                  await _save(store, client);
                }
              }
            } catch (_) {
              // 轮询失败静默重试，超时后提示。
            }
          });
          return Column(
            children: [
              Text(
                '在已登录 Emby 的设备上打开 设置 → Quick Connect，输入这个代码确认：',
                style: TextStyle(color: ctx.pal.textMuted, height: 1.6),
              ),
              const SizedBox(height: 16),
              Text(
                session.code,
                style: TextStyle(
                  color: ctx.pal.text,
                  fontSize: 40,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 6,
                ),
              ),
              const SizedBox(height: 16),
              const AppLoading(),
              const SizedBox(height: 8),
              Text('等待确认…', style: TextStyle(color: ctx.pal.textMuted)),
              const SizedBox(height: 16),
              GlassActionButton(
                label: '取消',
                onTap: () {
                  _qcTimer?.cancel();
                  Navigator.pop(ctx);
                },
              ),
            ],
          );
        },
      );
      _qcTimer?.cancel();
    } on EmbyException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _result = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final editing = widget.existing != null;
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
          editing ? '编辑 Emby 服务器' : '添加 Emby 服务器',
          style: TextStyle(color: pal.text),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          Text(
            '直连填服务器地址；用反代时填代理地址，路径填 /原域名，'
            'HTTPS 打开、端口留空。密码与登录会话只存 iOS 钥匙串。',
            style: TextStyle(color: pal.textMuted, height: 1.6),
          ),
          const SizedBox(height: 18),
          _field('名称（留空用服务器名）', _name, hint: '如：家里 Emby'),
          _field('服务器地址', _host, hint: 'emby.example.com 或代理地址'),
          _field('路径（反代填 /原域名，直连留空）', _path, hint: '/emby.example.com'),
          Row(
            children: [
              Expanded(child: _field('端口（可空）', _port, hint: '8096')),
              const SizedBox(width: 16),
              Column(
                children: [
                  Text('HTTPS', style: TextStyle(color: pal.textMuted)),
                  Switch(
                    value: _https,
                    onChanged: (v) => setState(() => _https = v),
                  ),
                ],
              ),
            ],
          ),
          _field('用户名', _username),
          _field(editing ? '密码（留空不改）' : '密码', _password, obscure: true),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('允许自签证书', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '默认关。打开后不再校验 HTTPS 证书，有被中间人冒充的风险，'
              '只在自己的自签服务器上开。',
              style: TextStyle(color: pal.textMuted),
            ),
            value: _allowSelfSigned,
            onChanged: (v) => setState(() => _allowSelfSigned = v),
          ),
          if (_result != null) ...[
            const SizedBox(height: 8),
            Text(_result!, style: TextStyle(color: pal.textMuted, height: 1.5)),
          ],
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: GlassActionButton(
                  label: _busy ? '处理中…' : '测试连接',
                  onTap: _busy ? null : _test,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: GlassActionButton(
                  label: '登录并保存',
                  primary: true,
                  onTap: _busy ? null : _loginAndSave,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          GlassActionButton(
            label: 'Quick Connect 登录',
            icon: Icons.qr_code_rounded,
            onTap: _busy ? null : _quickConnect,
          ),
        ],
      ),
    );
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    String hint = '',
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
              obscureText: obscure,
              autocorrect: false,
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
}

// ---------------- 媒体库浏览 ----------------

class EmbyLibraryPage extends StatefulWidget {
  const EmbyLibraryPage({super.key, required this.source});
  final SourceRecord source;
  @override
  State<EmbyLibraryPage> createState() => _EmbyLibraryPageState();
}

class _EmbyLibraryPageState extends State<EmbyLibraryPage> {
  List<EmbyView> _views = const [];
  EmbyView? _view;
  List<EmbyItem> _items = const [];
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  String _sortBy = 'SortName';
  bool _descending = false;
  bool _unplayedOnly = false;
  bool _favoriteOnly = false;
  final _scroll = ScrollController();

  AppStore get store => AppScope.of(context);
  EmbyClient? get client => store.embyClientFor(widget.source.id);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 600) {
        _loadMore();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadViews());
  }

  Future<void> _loadViews() async {
    final c = client;
    if (c == null || !c.hasSession) {
      setState(() {
        _loading = false;
        _error = '这个 Emby 源还没登录，点资源卡「···」→ 编辑重新登录';
      });
      return;
    }
    try {
      final views = await c.views();
      if (!mounted) return;
      setState(() {
        _views = views;
        _view = views.firstOrNull;
      });
      await _loadItems(reset: true);
    } on EmbyException catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.message;
        });
      }
    }
  }

  List<String> _typesFor(EmbyView view) => switch (view.kind) {
    EmbyLibraryKind.movies => const ['Movie'],
    EmbyLibraryKind.tvshows => const ['Series'],
    EmbyLibraryKind.music => const ['MusicAlbum'],
    EmbyLibraryKind.audiobooks => const ['AudioBook', 'Audio'],
    EmbyLibraryKind.livetv || EmbyLibraryKind.radio => const [],
    EmbyLibraryKind.mixed => const ['Movie', 'Series', 'Audio', 'MusicAlbum'],
  };

  Future<void> _loadItems({required bool reset}) async {
    final c = client;
    final view = _view;
    if (c == null || view == null) {
      setState(() => _loading = false);
      return;
    }
    setState(() {
      if (reset) _loading = true;
      _error = null;
    });
    try {
      if (view.kind == EmbyLibraryKind.livetv ||
          view.kind == EmbyLibraryKind.radio) {
        final channels = await c.liveChannels(sourceId: widget.source.id);
        if (!mounted) return;
        setState(() {
          _items = channels;
          _total = channels.length;
          _loading = false;
        });
        return;
      }
      final page = await c.items(
        parentId: view.id,
        includeTypes: _typesFor(view),
        sortBy: _sortBy,
        sortDescending: _descending,
        startIndex: reset ? 0 : _items.length,
        limit: 60,
        unplayedOnly: _unplayedOnly,
        favoriteOnly: _favoriteOnly,
        sourceId: widget.source.id,
      );
      if (!mounted) return;
      setState(() {
        _items = reset ? page.items : [..._items, ...page.items];
        _total = page.totalRecordCount;
        _loading = false;
      });
    } on EmbyException catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.message;
        });
      }
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || _items.length >= _total) return;
    if (_view?.kind == EmbyLibraryKind.livetv ||
        _view?.kind == EmbyLibraryKind.radio) {
      return;
    }
    _loadingMore = true;
    await _loadItems(reset: false);
    _loadingMore = false;
  }

  void _showSortFilter() {
    showGlassSheet(
      context,
      title: '排序与筛选',
      builder: (ctx) {
        final pal = ctx.pal;
        Widget option(String label, String sortBy, bool desc) => SheetMenuItem(
          label: label,
          trailing: _sortBy == sortBy && _descending == desc
              ? Icon(Icons.check, color: pal.accent)
              : null,
          onTap: () {
            setState(() {
              _sortBy = sortBy;
              _descending = desc;
            });
            Navigator.pop(ctx);
            _loadItems(reset: true);
          },
        );
        return Column(
          children: [
            option('名称 A→Z', 'SortName', false),
            option('最新入库', 'DateCreated', true),
            option('年份新→旧', 'PremiereDate', true),
            option('评分高→低', 'CommunityRating', true),
            const Divider(),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('只看未看', style: TextStyle(color: pal.text)),
              value: _unplayedOnly,
              onChanged: (v) {
                setState(() => _unplayedOnly = v);
                Navigator.pop(ctx);
                _loadItems(reset: true);
              },
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('只看收藏', style: TextStyle(color: pal.text)),
              value: _favoriteOnly,
              onChanged: (v) {
                setState(() => _favoriteOnly = v);
                Navigator.pop(ctx);
                _loadItems(reset: true);
              },
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final c = client;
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
            icon: Icon(Icons.sort_rounded, color: pal.text),
            onPressed: _showSortFilter,
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_views.isNotEmpty)
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: _views.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (ctx, i) {
                  final view = _views[i];
                  return GlassActionButton(
                    label: view.name,
                    primary: view.id == _view?.id,
                    onTap: () {
                      setState(() => _view = view);
                      _loadItems(reset: true);
                    },
                  );
                },
              ),
            ),
          const SizedBox(height: 10),
          Expanded(child: _body(pal, c)),
        ],
      ),
    );
  }

  Widget _body(Palette pal, EmbyClient? c) {
    if (_loading) return const Center(child: AppLoading());
    if (_error != null) {
      return EmptyState(
        message: _error!,
        action: GlassActionButton(
          label: '重试',
          primary: true,
          onTap: _loadViews,
        ),
      );
    }
    if (c == null || _items.isEmpty) {
      return const EmptyState(message: '这个媒体库里暂时没有内容。');
    }
    final isChannelList =
        _view?.kind == EmbyLibraryKind.livetv ||
        _view?.kind == EmbyLibraryKind.radio;
    if (isChannelList) {
      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 50),
        itemCount: _items.length,
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (ctx, i) {
          final ch = _items[i];
          return GlassSurface(
            radius: 20,
            padding: const EdgeInsets.all(14),
            onTap: () => openEmbyPlayer(ctx, source: widget.source, item: ch),
            child: Row(
              children: [
                Icon(
                  _view?.kind == EmbyLibraryKind.radio
                      ? Icons.radio_rounded
                      : Icons.live_tv_rounded,
                  color: pal.orange,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    ch.channelNumber.isEmpty
                        ? ch.name
                        : '${ch.channelNumber} · ${ch.name}',
                    style: TextStyle(
                      color: pal.text,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Icon(Icons.play_arrow_rounded, color: pal.accent),
              ],
            ),
          );
        },
      );
    }
    return GridView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 50),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 16,
        crossAxisSpacing: 14,
        childAspectRatio: 0.58,
      ),
      itemCount: _items.length,
      itemBuilder: (ctx, i) {
        final item = _items[i];
        return GestureDetector(
          onTap: () => openEmbyDetail(ctx, widget.source, item),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: EmbyPoster(client: c, item: item, width: 200),
              ),
              const SizedBox(height: 6),
              Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: pal.text,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                item.metaLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: pal.textMuted, fontSize: 11),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ---------------- 详情 ----------------

class EmbyDetailPage extends StatefulWidget {
  const EmbyDetailPage({super.key, required this.source, required this.item});
  final SourceRecord source;
  final EmbyItem item;
  @override
  State<EmbyDetailPage> createState() => _EmbyDetailPageState();
}

class _EmbyDetailPageState extends State<EmbyDetailPage> {
  late EmbyItem _item = widget.item;
  List<EmbyItem> _seasons = const [];
  List<EmbyItem> _episodes = const [];
  List<EmbyItem> _tracks = const [];
  String? _seasonId;
  bool _loading = true;
  String? _error;
  String? _mediaSourceId;
  int? _audioIndex;
  int? _subtitleIndex;

  AppStore get store => AppScope.of(context);
  EmbyClient? get client => store.embyClientFor(widget.source.id);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final c = client;
    if (c == null) {
      setState(() {
        _loading = false;
        _error = '这个 Emby 源还没登录';
      });
      return;
    }
    try {
      final detail = await c.itemDetail(
        widget.item.id,
        sourceId: widget.source.id,
      );
      if (!mounted) return;
      setState(() => _item = detail);
      if (detail.isSeries) {
        final seasons = await c.seasons(detail.id, sourceId: widget.source.id);
        if (!mounted) return;
        setState(() {
          _seasons = seasons;
          _seasonId = seasons.firstOrNull?.id;
        });
        await _loadEpisodes();
      } else if (detail.type == 'MusicAlbum') {
        final page = await c.items(
          parentId: detail.id,
          includeTypes: const ['Audio'],
          sortBy: 'IndexNumber',
          recursive: false,
          limit: 200,
          sourceId: widget.source.id,
        );
        if (mounted) setState(() => _tracks = page.items);
      }
    } on EmbyException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadEpisodes() async {
    final c = client;
    if (c == null) return;
    try {
      final eps = await c.episodes(
        _item.id,
        seasonId: _seasonId,
        sourceId: widget.source.id,
      );
      if (mounted) setState(() => _episodes = eps);
    } on EmbyException catch (e) {
      if (mounted) showToast(context, e.message);
    }
  }

  Future<void> _toggleFavorite() async {
    final c = client;
    if (c == null) return;
    final next = !_item.isFavorite;
    try {
      await c.setFavorite(_item.id, next);
      if (!mounted) return;
      setState(
        () => _item = _item
            .withSource(widget.source.id)
            .copyFlags(favorite: next),
      );
      showToast(context, next ? '已收藏（已同步到服务器）' : '已取消收藏');
    } on EmbyException catch (e) {
      if (mounted) showToast(context, e.message);
    }
  }

  Future<void> _togglePlayed() async {
    final c = client;
    if (c == null) return;
    final next = !_item.played;
    try {
      await c.setPlayed(_item.id, next);
      if (!mounted) return;
      setState(() => _item = _item.copyFlags(played: next));
      showToast(context, next ? '已标为看过（已同步）' : '已标为未看');
    } on EmbyException catch (e) {
      if (mounted) showToast(context, e.message);
    }
  }

  void _play(EmbyItem item, {List<EmbyItem> episodes = const []}) {
    openEmbyPlayer(
      context,
      source: widget.source,
      item: item,
      episodes: episodes,
      mediaSourceId: _mediaSourceId,
      audioStreamIndex: _audioIndex,
      subtitleStreamIndex: _subtitleIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final c = client;
    final item = _item;
    final resumeEp = _episodes
        .where((e) => e.playbackPositionTicks > 0 && !e.played)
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
                  item.isFavorite ? Icons.favorite : Icons.favorite_border,
                  color: item.isFavorite ? pal.red : Colors.white,
                ),
                onPressed: _toggleFavorite,
              ),
              IconButton(
                icon: Icon(
                  item.played ? Icons.check_circle : Icons.check_circle_outline,
                  color: Colors.white,
                ),
                tooltip: item.played ? '标为未看' : '标为看过',
                onPressed: _togglePlayed,
              ),
            ],
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  if (c != null)
                    Image.network(
                      c.imageUrl(
                        item.id,
                        type: item.backdropImageTag.isNotEmpty
                            ? 'Backdrop'
                            : 'Primary',
                        maxWidth: 1200,
                        tag: item.backdropImageTag.isNotEmpty
                            ? item.backdropImageTag
                            : item.primaryImageTag,
                      ),
                      headers: c.imageHeaders,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(color: pal.bgDeep),
                    ),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.transparent,
                          pal.bg.withValues(alpha: 0.94),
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
                          item.name,
                          style: TextStyle(
                            color: pal.text,
                            fontSize: 27,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          item.metaLine,
                          style: TextStyle(color: pal.textMuted),
                        ),
                        if (item.mediaSources.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            item.mediaSources.first.badges.join(' · '),
                            style: const TextStyle(
                              color: Color(0xFFFFC24B),
                              fontWeight: FontWeight.w900,
                              fontSize: 12,
                              shadows: [
                                Shadow(color: Colors.black, blurRadius: 4),
                              ],
                            ),
                          ),
                        ],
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
                  if (_loading) const Center(child: AppLoading()),
                  if (_error != null)
                    Text(_error!, style: TextStyle(color: pal.red)),
                  if (!item.isSeries && item.type != 'MusicAlbum')
                    GlassActionButton(
                      label: item.resumePosition > Duration.zero
                          ? '继续播放 ${item.resumePosition.inMinutes} 分钟处'
                          : '播放',
                      icon: Icons.play_arrow_rounded,
                      primary: true,
                      onTap: () => _play(item),
                    ),
                  if (item.isSeries && _episodes.isNotEmpty)
                    GlassActionButton(
                      label: resumeEp != null
                          ? '继续播放 ${resumeEp.episodeLabel}'
                          : '播放第 1 集',
                      icon: Icons.play_arrow_rounded,
                      primary: true,
                      onTap: () => _play(
                        resumeEp ?? _episodes.first,
                        episodes: _episodes,
                      ),
                    ),
                  if (item.overview.isNotEmpty) ...[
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
                      item.overview,
                      style: TextStyle(color: pal.textMuted, height: 1.65),
                    ),
                  ],
                  if (item.people.isNotEmpty) ...[
                    const SizedBox(height: 22),
                    Text(
                      '演员',
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 104,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: item.people.take(20).length,
                        separatorBuilder: (_, _) => const SizedBox(width: 14),
                        itemBuilder: (ctx, i) {
                          final person = item.people[i];
                          return SizedBox(
                            width: 64,
                            child: Column(
                              children: [
                                CircleAvatar(
                                  radius: 28,
                                  backgroundColor: pal.surfaceAlt,
                                  backgroundImage:
                                      c == null || person.id.isEmpty
                                      ? null
                                      : NetworkImage(
                                          c.imageUrl(
                                            person.id,
                                            maxWidth: 160,
                                            tag: person.imageTag,
                                          ),
                                          headers: c.imageHeaders,
                                        ),
                                  child: const Icon(Icons.person),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  person.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: pal.text,
                                    fontSize: 12,
                                  ),
                                ),
                                Text(
                                  person.role,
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
                    ),
                  ],
                  ..._versionAndTracks(context),
                  if (_seasons.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    SizedBox(
                      height: 42,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _seasons.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (ctx, i) => GlassActionButton(
                          label: _seasons[i].name,
                          primary: _seasons[i].id == _seasonId,
                          onTap: () {
                            setState(() => _seasonId = _seasons[i].id);
                            _loadEpisodes();
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    for (final ep in _episodes)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: c == null
                            ? null
                            : EmbyPoster(client: c, item: ep, width: 56),
                        title: Text(
                          '${ep.episodeLabel} ${ep.name}'.trim(),
                          style: TextStyle(color: pal.text),
                        ),
                        subtitle: Text(
                          [
                            if (ep.duration > Duration.zero)
                              '${ep.duration.inMinutes} 分钟',
                            if (ep.played) '已看',
                            if (ep.progress > 0 && !ep.played)
                              '看到 ${(ep.progress * 100).round()}%',
                          ].join(' · '),
                          style: TextStyle(color: pal.textMuted),
                        ),
                        trailing: Icon(
                          Icons.play_circle_outline,
                          color: pal.accent,
                        ),
                        onTap: () => _play(ep, episodes: _episodes),
                      ),
                  ],
                  if (_tracks.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    Text(
                      '曲目',
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    for (final track in _tracks)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.music_note, color: pal.accent),
                        title: Text(
                          track.name,
                          style: TextStyle(color: pal.text),
                        ),
                        subtitle: Text(
                          '${track.albumArtist} · ${track.duration.inMinutes}:${(track.duration.inSeconds % 60).toString().padLeft(2, '0')}',
                          style: TextStyle(color: pal.textMuted),
                        ),
                        onTap: () => _play(track, episodes: _tracks),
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

  List<Widget> _versionAndTracks(BuildContext context) {
    final pal = context.pal;
    final sources = _item.mediaSources;
    if (sources.isEmpty) return const [];
    final current =
        sources.where((s) => s.id == _mediaSourceId).firstOrNull ??
        sources.first;
    return [
      const SizedBox(height: 24),
      Text(
        '版本与音轨字幕',
        style: TextStyle(
          color: pal.text,
          fontSize: 18,
          fontWeight: FontWeight.w800,
        ),
      ),
      const SizedBox(height: 10),
      if (sources.length > 1)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final s in sources)
              GlassActionButton(
                label: [
                  if (s.name.isNotEmpty) s.name,
                  s.badges.join(' '),
                  s.sizeLabel,
                ].where((e) => e.isNotEmpty).join(' · '),
                primary: s.id == current.id,
                onTap: () => setState(() {
                  _mediaSourceId = s.id;
                  _audioIndex = null;
                  _subtitleIndex = null;
                }),
              ),
          ],
        )
      else
        Text(
          [
            current.badges.join(' · '),
            current.sizeLabel,
            current.bitrateLabel,
          ].where((e) => e.isNotEmpty).join(' · '),
          style: TextStyle(color: pal.textMuted),
        ),
      if (current.audioStreams.length > 1) ...[
        const SizedBox(height: 14),
        Text('音轨', style: TextStyle(color: pal.textMuted, fontSize: 13)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final s in current.audioStreams)
              GlassActionButton(
                label: s.label,
                primary:
                    _audioIndex == s.index ||
                    (_audioIndex == null && s.isDefault),
                onTap: () => setState(() => _audioIndex = s.index),
              ),
          ],
        ),
      ],
      if (current.subtitleStreams.isNotEmpty) ...[
        const SizedBox(height: 14),
        Text('字幕', style: TextStyle(color: pal.textMuted, fontSize: 13)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            GlassActionButton(
              label: '按优先字幕设置',
              primary: _subtitleIndex == null,
              onTap: () => setState(() => _subtitleIndex = null),
            ),
            for (final s in current.subtitleStreams)
              GlassActionButton(
                label: s.label,
                primary: _subtitleIndex == s.index,
                onTap: () => setState(() => _subtitleIndex = s.index),
              ),
          ],
        ),
      ],
    ];
  }
}

extension on EmbyItem {
  EmbyItem copyFlags({bool? favorite, bool? played}) => EmbyItem(
    id: id,
    name: name,
    type: type,
    overview: overview,
    productionYear: productionYear,
    communityRating: communityRating,
    officialRating: officialRating,
    runTimeTicks: runTimeTicks,
    primaryImageTag: primaryImageTag,
    backdropImageTag: backdropImageTag,
    seriesId: seriesId,
    seriesName: seriesName,
    seasonId: seasonId,
    parentIndexNumber: parentIndexNumber,
    indexNumber: indexNumber,
    genres: genres,
    people: people,
    mediaSources: mediaSources,
    isFavorite: favorite ?? isFavorite,
    played: played ?? this.played,
    playbackPositionTicks: playbackPositionTicks,
    playCount: playCount,
    childCount: childCount,
    collectionType: collectionType,
    channelNumber: channelNumber,
    album: album,
    albumArtist: albumArtist,
    sourceId: sourceId,
  );
}

// ---------------- 首页整合 ----------------

/// 当前源是 Emby 时首页显示：继续观看 / 下一集 / 各媒体库最新。
class EmbyHomeSection extends StatefulWidget {
  const EmbyHomeSection({super.key, required this.source});
  final SourceRecord source;
  @override
  State<EmbyHomeSection> createState() => _EmbyHomeSectionState();
}

class _EmbyHomeSectionState extends State<EmbyHomeSection> {
  List<EmbyItem> _resume = const [];
  List<EmbyItem> _nextUp = const [];
  List<(EmbyView, List<EmbyItem>)> _rows = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final store = AppScope.of(context);
    final client = store.embyClientFor(widget.source.id);
    if (client == null || !client.hasSession) {
      setState(() {
        _loading = false;
        _error = '当前 Emby 源还没登录，资源页编辑里重新登录';
      });
      return;
    }
    try {
      final resume = await client.resume(sourceId: widget.source.id);
      final nextUp = await client.nextUp(sourceId: widget.source.id);
      final views = await client.views();
      final rows = <(EmbyView, List<EmbyItem>)>[];
      for (final view in views.take(6)) {
        try {
          final latest = await client.latest(
            parentId: view.id,
            sourceId: widget.source.id,
          );
          if (latest.isNotEmpty) rows.add((view, latest));
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _resume = resume;
        _nextUp = nextUp;
        _rows = rows;
        _loading = false;
      });
    } on EmbyException catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final client = store.embyClientFor(widget.source.id);
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 30),
        child: Center(child: AppLoading()),
      );
    }
    if (_error != null || client == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
        child: GlassSurface(
          radius: 22,
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(Icons.cloud_off_rounded, color: pal.orange),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _error ?? 'Emby 未连接',
                  style: TextStyle(color: pal.text, height: 1.5),
                ),
              ),
              GlassActionButton(
                label: '重试',
                onTap: () {
                  setState(() {
                    _loading = true;
                    _error = null;
                  });
                  _load();
                },
              ),
            ],
          ),
        ),
      );
    }
    Widget row(String title, List<EmbyItem> items) {
      if (items.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
            child: Text(
              title,
              style: TextStyle(
                color: pal.text,
                fontSize: 19,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          SizedBox(
            height: 196,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (ctx, i) {
                final item = items[i];
                return GestureDetector(
                  onTap: () => openEmbyDetail(ctx, widget.source, item),
                  child: SizedBox(
                    width: 112,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        EmbyPoster(client: client, item: item),
                        const SizedBox(height: 6),
                        Text(
                          item.isEpisode && item.seriesName.isNotEmpty
                              ? item.seriesName
                              : item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: pal.text,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          item.isEpisode ? item.episodeLabel : item.metaLine,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: pal.textMuted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row('继续观看 · ${widget.source.name}', _resume),
        row('下一集', _nextUp),
        for (final (view, items) in _rows) row('${view.name} · 最新', items),
        if (_resume.isEmpty && _nextUp.isEmpty && _rows.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 40),
            child: EmptyState(message: '这个 Emby 服务器暂时没有可显示的内容。'),
          ),
      ],
    );
  }
}
