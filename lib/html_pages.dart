/// HTML 网页源页面：添加/编辑表单、WKWebView 浏览、嗅探列表点播。
/// 网页在沙箱（nonPersistent 数据存储）里打开，window.fm 桥收集
/// 播放请求，JS 嗅探 + 原生导航拦截收集 m3u8/mp4 直链。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'glass.dart';
import 'html_source.dart';
import 'models.dart';
import 'pages_main.dart' show EmptyState;
import 'pages_resources.dart' show formField;
import 'play_request.dart';
import 'player_page.dart';

// ---------------- 表单（CRUD 的新建/编辑） ----------------

class HtmlFormPage extends StatefulWidget {
  const HtmlFormPage({super.key, this.existing, this.initialUrl});
  final SourceRecord? existing;
  final String? initialUrl;
  @override
  State<HtmlFormPage> createState() => _HtmlFormPageState();
}

class _HtmlFormPageState extends State<HtmlFormPage> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _url = TextEditingController();
  late final _ua = TextEditingController();
  bool _allowSniff = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialUrl != null) _url.text = widget.initialUrl!;
    final existing = widget.existing;
    if (existing != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final config = AppScope.of(context).htmlConfigOf(existing);
        setState(() {
          _url.text = config.url;
          _ua.text = config.userAgent;
          _allowSniff = config.allowSniff;
        });
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final isLocal =
        widget.existing != null &&
        store.htmlConfigOf(widget.existing!).isLocalFile;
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
          widget.existing == null ? '添加 HTML 网页源' : '编辑 HTML 网页源',
          style: TextStyle(color: pal.text),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          formField(context, '名称（可空）', _name, hint: '如：某网页应用'),
          formField(
            context,
            isLocal ? '本地 HTML 文件路径' : '网页地址',
            _url,
            hint: 'https://example.com/app',
          ),
          formField(context, 'User-Agent（可空）', _ua, hint: '留空用默认移动端 UA'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('嗅探媒体直链', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '注入脚本收集页面请求的 m3u8/mp4 到嗅探列表；关掉后只保留 window.fm 桥。',
              style: TextStyle(color: pal.textMuted),
            ),
            value: _allowSniff,
            onChanged: (v) => setState(() => _allowSniff = v),
          ),
          const SizedBox(height: 8),
          Text(
            '沙箱提示：网页在隔离的 WKWebView 里打开，Cookie/缓存/localStorage '
            '不持久化、关掉即清；网页拿不到你的源配置与账号。'
            'window.fm 桥只接收网页主动发来的播放请求。',
            style: TextStyle(color: pal.textMuted, fontSize: 13, height: 1.6),
          ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            Text(_error!, style: TextStyle(color: pal.red)),
          ],
          const SizedBox(height: 20),
          GlassActionButton(
            label: widget.existing == null ? '保存并打开' : '保存',
            primary: true,
            onTap: () async {
              final raw = _url.text.trim();
              if (raw.isEmpty) {
                setState(() => _error = '先填网页地址');
                return;
              }
              final config = HtmlSourceConfig(
                url: isLocal ? raw : HtmlSourceConfig.normalizeUrl(raw),
                userAgent: _ua.text.trim(),
                allowSniff: _allowSniff,
                isLocalFile: isLocal,
              );
              final source = await store.saveHtmlSource(
                existing: widget.existing,
                name: _name.text.trim(),
                config: config,
              );
              if (!context.mounted) return;
              if (widget.existing == null) {
                Navigator.pushReplacement(
                  context,
                  MaterialPageRoute(
                    builder: (_) => HtmlBrowserPage(source: source),
                  ),
                );
              } else {
                Navigator.pop(context);
                showToast(context, '已保存');
              }
            },
          ),
        ],
      ),
    );
  }
}

// ---------------- 浏览器 + 嗅探列表 ----------------

class HtmlBrowserPage extends StatefulWidget {
  const HtmlBrowserPage({super.key, required this.source});
  final SourceRecord source;
  @override
  State<HtmlBrowserPage> createState() => _HtmlBrowserPageState();
}

class _HtmlBrowserPageState extends State<HtmlBrowserPage> {
  MethodChannel? _channel;
  final List<SniffedStream> _sniffed = [];
  String _pageUrl = '';
  String _pageTitle = '';
  String? _error;
  bool _loading = true;
  bool _canGoBack = false;

  HtmlSourceConfig get _config =>
      AppScope.of(context).htmlConfigOf(widget.source);

  void _attach(int viewId) {
    _channel = MethodChannel('lgp/webview_$viewId');
    _channel!.setMethodCallHandler((call) async {
      final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
      switch (call.method) {
        case 'onFmPlay':
          _collect(
            parseFmPayload(
              args['payload'],
              pageUrl: '${args['pageUrl'] ?? ''}',
            ),
            autoPlayFirst: true,
          );
        case 'onSniff':
          if (_config.allowSniff) {
            final streams = parseFmPayload(
              args['payload'],
              pageUrl: '${args['pageUrl'] ?? ''}',
            );
            _collect([
              for (final s in streams)
                SniffedStream(
                  url: s.url,
                  title: s.title,
                  headers: s.headers,
                  from: '${args['from'] ?? 'sniff'}',
                  pageUrl: s.pageUrl,
                ),
            ]);
          }
        case 'onPageStarted':
          if (mounted) {
            setState(() {
              _loading = true;
              _pageUrl = '${args['url'] ?? ''}';
            });
          }
        case 'onPageFinished':
          if (mounted) {
            setState(() {
              _loading = false;
              _pageUrl = '${args['url'] ?? ''}';
              _pageTitle = '${args['title'] ?? ''}';
              _canGoBack = (args['canGoBack'] ?? false) as bool;
            });
          }
        case 'onError':
          if (mounted) {
            setState(() {
              _loading = false;
              _error = '${args['message'] ?? '网页加载失败'}';
            });
          }
      }
      return null;
    });
    _load();
  }

  Future<void> _load() async {
    final config = _config;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _channel?.invokeMethod('load', {
        'url': config.url,
        'isLocalFile': config.isLocalFile,
        'userAgent': config.userAgent,
        'bridgeScript': fmBridgeScript,
      });
    } on MissingPluginException {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'WKWebView 原生桥未注册（需 iOS 真机/CI 构建验证）';
        });
      }
    }
  }

  void _collect(List<SniffedStream> streams, {bool autoPlayFirst = false}) {
    if (streams.isEmpty) return;
    final merged = dedupeSniffed([...streams, ..._sniffed]);
    if (mounted) {
      setState(() {
        _sniffed
          ..clear()
          ..addAll(merged);
      });
    }
    // window.fm 是网页应用主动请求播放：直接进播放器；
    // 嗅探到的只进列表，等用户点播，避免误播广告流。
    if (autoPlayFirst && mounted) {
      _play(streams.first);
    }
  }

  void _play(SniffedStream stream) {
    final store = AppScope.of(context);
    final history = store.userData.history
        .where((e) => e.userKey == '${widget.source.id}:${stream.url}')
        .firstOrNull;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          request: stream.toPlayRequest(
            sourceId: widget.source.id,
            fallbackTitle: _pageTitle.isNotEmpty
                ? _pageTitle
                : widget.source.name,
            startPosition: history != null && history.positionSec > 0
                ? Duration(seconds: history.positionSec)
                : Duration.zero,
          ),
          // 嗅探列表作选集，episodeResolver 保证每条的请求头不丢。
          lines: _sniffed.length > 1
              ? [
                  PlayLine('嗅探列表', [
                    for (final s in _sniffed) Episode(s.displayTitle, s.url),
                  ]),
                ]
              : const [],
          episodeIndex: _sniffed
              .indexWhere((s) => s.url == stream.url)
              .clamp(0, 1 << 30),
          episodeResolver: _sniffed.length > 1
              ? (line, ep) async => (
                  _sniffed[ep].toPlayRequest(
                    sourceId: widget.source.id,
                    fallbackTitle: widget.source.name,
                  ),
                  null,
                )
              : null,
        ),
      ),
    );
  }

  void _showSniffed() {
    final pal = context.pal;
    showGlassSheet(
      context,
      title: '嗅探到的媒体 · ${_sniffed.length}',
      builder: (ctx) => _sniffed.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Text(
                '还没嗅探到 m3u8/mp4 直链。\n在网页里点开视频播放后，这里会出现可点播的直链；'
                'window.fm 网页应用点播放会直接进播放器。',
                style: TextStyle(color: pal.textMuted, height: 1.6),
              ),
            )
          : Column(
              children: [
                for (final s in _sniffed)
                  SheetMenuItem(
                    label: s.displayTitle,
                    subtitle: '${s.kind.label} · ${s.from} · ${s.url}',
                    icon: Icons.play_circle_outline_rounded,
                    onTap: () {
                      Navigator.pop(ctx);
                      _play(s);
                    },
                  ),
              ],
            ),
    );
  }

  @override
  void dispose() {
    _channel?.invokeMethod('dispose').catchError((_) => null);
    super.dispose();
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
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _pageTitle.isNotEmpty ? _pageTitle : widget.source.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: pal.text, fontSize: 16),
            ),
            Text(
              _pageUrl.isEmpty ? _config.url : _pageUrl,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: pal.textMuted, fontSize: 11),
            ),
          ],
        ),
        actions: [
          if (_loading)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: Center(child: AppLoading(size: 22)),
            ),
          IconButton(
            icon: Icon(
              Icons.arrow_back_rounded,
              color: _canGoBack ? pal.text : pal.textMuted,
            ),
            onPressed: _canGoBack
                ? () => _channel?.invokeMethod('goBack')
                : null,
          ),
          IconButton(
            icon: Icon(Icons.refresh_rounded, color: pal.text),
            onPressed: () => _channel?.invokeMethod('reload'),
          ),
          Stack(
            children: [
              IconButton(
                icon: Icon(Icons.radar_rounded, color: pal.text),
                onPressed: _showSniffed,
              ),
              if (_sniffed.isNotEmpty)
                Positioned(
                  right: 6,
                  top: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: pal.accent,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${_sniffed.length}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: pal.orange.withValues(alpha: 0.14),
            child: Text(
              '沙箱打开：网页数据不持久化、拿不到你的账号与源配置；'
              '嗅探直链点右上雷达图标点播。',
              style: TextStyle(color: pal.text, fontSize: 12, height: 1.5),
            ),
          ),
          Expanded(
            child: !Platform.isIOS
                ? const EmptyState(message: 'WKWebView 仅 iOS 可用')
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
                : UiKitView(
                    viewType: 'lgp/webview',
                    onPlatformViewCreated: _attach,
                    creationParamsCodec: const StandardMessageCodec(),
                  ),
          ),
        ],
      ),
    );
  }
}
