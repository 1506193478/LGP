/// 海报视频预览：详情背景 / 首页轮播静音播放预告，失败保留海报。
/// - 来源按设置「海报视频来源」：TMDB（videos 接口挑 Trailer，
///   YouTube/Vimeo 嵌入静音自动播放）或 Bilibili（按片名搜预告，
///   失败回退 TMDB）。
/// - 「视频预览优先」关时只显示海报，不发任何请求。
/// - 嵌入播放走原生 WKWebView platform view（AppDelegate.swift），
///   加载成功才淡入覆盖海报；超时/失败/无预告始终保留海报。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'bilibili.dart';
import 'glass.dart';
import 'tmdb.dart';

/// 已解析的嵌入地址缓存（key = 来源+片名/id），避免轮播来回重搜。
final _embedCache = <String, String?>{};

/// 解析预览嵌入地址（可注入客户端单测逻辑在 bilibili/tmdb 纯函数里）。
Future<String?> resolveTrailerEmbed({
  required String source,
  required String title,
  int? tmdbId,
  String mediaType = 'movie',
  TmdbClient? tmdbClient,
  BilibiliClient? bilibiliClient,
}) async {
  Future<String?> fromTmdb() async {
    if (tmdbId == null || tmdbClient == null) return null;
    try {
      final videos = await tmdbClient.videos(tmdbId, mediaType);
      return pickTmdbTrailer(videos)?.embedUrl;
    } catch (_) {
      return null;
    }
  }

  Future<String?> fromBilibili() async {
    final trailer = await (bilibiliClient ?? BilibiliClient()).searchTrailer(
      title,
    );
    return trailer?.embedUrl;
  }

  if (source == 'bilibili') {
    return await fromBilibili() ?? await fromTmdb();
  }
  return fromTmdb();
}

class TrailerPreview extends StatefulWidget {
  const TrailerPreview({
    super.key,
    required this.title,
    this.tmdbId,
    this.mediaType = 'movie',
    this.posterUrl = '',
    this.posterHeaders = const {},
    this.active = true,
  });

  final String title;
  final int? tmdbId;
  final String mediaType;
  final String posterUrl;
  final Map<String, String> posterHeaders;

  /// 轮播里只有当前页 active，避免多页同时播预告。
  final bool active;

  @override
  State<TrailerPreview> createState() => _TrailerPreviewState();
}

class _TrailerPreviewState extends State<TrailerPreview> {
  String? _embedUrl;
  bool _loaded = false;
  bool _failed = false;
  Timer? _delay;
  Timer? _timeout;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeStart());
  }

  @override
  void didUpdateWidget(TrailerPreview old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active || old.title != widget.title) {
      _loaded = false;
      _failed = false;
      _embedUrl = null;
      _maybeStart();
    }
  }

  @override
  void dispose() {
    _delay?.cancel();
    _timeout?.cancel();
    super.dispose();
  }

  void _maybeStart() {
    _delay?.cancel();
    if (!mounted || !widget.active || !Platform.isIOS) return;
    final settings = AppScope.of(context).settings;
    if (!settings.videoPreviewFirst) return;
    // 稍等页面稳定再拉预告，避免快速滑动时一堆请求。
    _delay = Timer(const Duration(milliseconds: 700), _resolve);
  }

  Future<void> _resolve() async {
    if (!mounted || !widget.active) return;
    final store = AppScope.of(context);
    final source = store.settings.posterVideoSource;
    final cacheKey = '$source|${widget.tmdbId ?? widget.title}';
    String? url;
    if (_embedCache.containsKey(cacheKey)) {
      url = _embedCache[cacheKey];
    } else {
      url = await resolveTrailerEmbed(
        source: source,
        title: widget.title,
        tmdbId: widget.tmdbId,
        mediaType: widget.mediaType,
        tmdbClient: store.tmdbConfig.hasKey ? store.tmdbClient() : null,
        bilibiliClient: BilibiliClient(httpClient: store.injectedHttpClient),
      );
      _embedCache[cacheKey] = url;
    }
    if (!mounted || url == null || url.isEmpty) return;
    setState(() => _embedUrl = url);
    // 12 秒还没加载出来就放弃，保留海报。
    _timeout?.cancel();
    _timeout = Timer(const Duration(seconds: 12), () {
      if (mounted && !_loaded) setState(() => _failed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (widget.posterUrl.startsWith('http'))
          Image.network(
            widget.posterUrl,
            headers: widget.posterHeaders.isEmpty ? null : widget.posterHeaders,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => Container(color: pal.bgDeep),
          )
        else
          Container(color: pal.bgDeep),
        if (_embedUrl != null && !_failed && widget.active)
          AnimatedOpacity(
            opacity: _loaded ? 1 : 0,
            duration: const Duration(milliseconds: 500),
            child: IgnorePointer(
              child: _PreviewWebView(
                url: _embedUrl!,
                onLoaded: () {
                  _timeout?.cancel();
                  if (mounted) setState(() => _loaded = true);
                },
                onError: () {
                  if (mounted) setState(() => _failed = true);
                },
              ),
            ),
          ),
      ],
    );
  }
}

class _PreviewWebView extends StatelessWidget {
  const _PreviewWebView({
    required this.url,
    required this.onLoaded,
    required this.onError,
  });
  final String url;
  final VoidCallback onLoaded;
  final VoidCallback onError;

  @override
  Widget build(BuildContext context) {
    return UiKitView(
      viewType: 'lgp/preview',
      creationParams: {'url': url},
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: (viewId) {
        final channel = MethodChannel('lgp/preview_$viewId');
        channel.setMethodCallHandler((call) async {
          if (call.method == 'onLoaded') onLoaded();
          if (call.method == 'onError') onError();
          return null;
        });
      },
    );
  }
}
