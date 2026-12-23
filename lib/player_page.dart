/// 播放器页：统一 PlayRequest 进同一播放器；四内核面板切换保留进度；
/// 黑屏/无画面检测自动兜底（默认 MPV→AVPlayer，可配置）；真实错误信息。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'danmaku.dart';
import 'danmaku_js_runner.dart';
import 'danmaku_overlay.dart';
import 'downloads.dart';
import 'badge_pack.dart';
import 'engines.dart';
import 'kernel_params.dart';
import 'glass.dart';
import 'models.dart';
import 'parsers.dart';
import 'pip_background.dart';
import 'play_request.dart';
import 'store.dart';
import 'tvbox_cms.dart';
import 'two_finger.dart';

/// 播放事件回调（Emby 进度上报）：event = playing/progress/stopped。
typedef PlaybackEventCallback = Future<void> Function(
  String event,
  Duration position,
  bool isPaused,
  String playMethod,
);

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.request,
    this.lines = const [],
    this.lineIndex = 0,
    this.episodeIndex = 0,
    this.item,
    this.transcodeRequest,
    this.episodeResolver,
    this.onPlaybackEvent,
    this.playMethod = '',
    this.parses = const [],
    this.preferredParseName = '',
  });

  final PlayRequest request;

  /// 多线路选集（db/TVBox）；直播/单集为空。
  final List<PlayLine> lines;
  final int lineIndex;
  final int episodeIndex;
  final MediaItem? item;

  /// 直链失败/黑屏时的转码兜底请求（Emby PlaybackInfo 协商结果）。
  final PlayRequest? transcodeRequest;

  /// 选集解析器（Emby 每集播放前重新协商 PlaybackInfo）。
  /// 返回 (请求, 转码兜底)；为 null 时按 lines 里的直链播放。
  final Future<(PlayRequest, PlayRequest?)> Function(int line, int episode)?
  episodeResolver;

  final PlaybackEventCallback? onPlaybackEvent;

  /// DirectPlay / DirectStream / Transcode（进度上报用）。
  final String playMethod;

  /// TVBox 解析器：网页地址先走 parse 解析层，失败可换解析器/换线。
  final List<TvParse> parses;
  final String preferredParseName;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  late PlayRequest _request;
  late int _lineIndex;
  late int _episodeIndex;
  PlayerEngine? _engine;
  PlayerEngineId _engineId = PlayerEngineId.mpv;
  StreamSubscription<void>? _sub;
  Timer? _hideTimer;
  Timer? _watchdog;
  Timer? _saveTimer;
  bool _controlsVisible = true;
  bool _locked = false;
  double _rate = 1;
  double _volume = 1;
  double _brightnessOverlay = 0; // 0=不遮罩，左滑手势调暗画面
  String? _gestureLabel;
  bool _fallbackTried = false;
  bool _lineSwitchTried = false;
  PlayRequest? _transcodeRequest;
  bool _usedTranscode = false;
  bool _softwareTried = false;
  String _playMethod = '';
  String? _errorHandledUrl;
  bool _subtitleAutoPicked = false;
  String _preferredParseName = '';
  String? _parseError;
  bool _parsing = false;

  // 弹幕（D 组）
  bool _danmakuVisible = true;
  List<DanmakuComment> _danmakuComments = const [];
  String _danmakuStatus = '';
  bool _danmakuLoading = false;

  // 短剧预载已触发的当前集 URL（防重复）。
  final Set<String> _preloadTriggered = {};
  final _twoFinger = TwoFingerSwipeDetector();

  /// 换集（双指滑动/横滑共用）：delta +1 下一集 / -1 上一集。
  void _stepEpisode(int delta) {
    if (widget.lines.isEmpty) return;
    final episodes = widget.lines[_lineIndex].episodes;
    final next = _episodeIndex + delta;
    if (next < 0 || next >= episodes.length) {
      showToast(context, delta > 0 ? '已经是最后一集' : '已经是第一集');
      return;
    }
    showToast(
      context,
      delta > 0 ? '下一集：${episodes[next].name}' : '上一集：${episodes[next].name}',
    );
    _playEpisode(_lineIndex, next);
  }

  AppStore get store => AppScope.of(context);

  @override
  void initState() {
    super.initState();
    _request = widget.request;
    _transcodeRequest = widget.transcodeRequest;
    _playMethod = widget.playMethod;
    _lineIndex = widget.lineIndex;
    _episodeIndex = widget.episodeIndex;
    _preferredParseName = widget.preferredParseName;
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rate = store.settings.defaultRate;
      if (store.settings.playbackBrightnessMode == 'perSource') {
        _brightnessOverlay =
            store.settings.brightnessBySource[_request.sourceId] ?? 0;
      }
      _engineId = store.settings.defaultEngine;
      if (!_engineId.isWired) _engineId = PlayerEngineId.mpv;
      _applyOrientation();
      _openEngine(_engineId, _request);
      _scheduleHide();
      // 弹幕：默认显示设置真生效；有启用弹幕源才自动匹配。
      _danmakuVisible = store.settings.danmakuDefaultShow;
      if (_danmakuVisible && !_request.isLive) _loadDanmaku();
      // 后台/锁屏远程命令（MPRemoteCommandCenter）。
      BackgroundPlayback.instance.setRemoteCommandHandler(_onRemoteCommand);
      _updateNowPlaying();
      _saveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
        _saveHistory();
        _report('progress', isPaused: !(_engine?.playing ?? false));
        _updateNowPlaying();
      });
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && !store.settings.backgroundPlay) {
      _engine?.pause();
      _saveHistory();
    }
  }

  void _applyOrientation() {
    switch (store.settings.enterOrientation) {
      case 'landscape':
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        break;
      case 'portrait':
        SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
        break;
      default:
        SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
  }

  Future<void> _openEngine(PlayerEngineId id, PlayRequest request) async {
    _watchdog?.cancel();
    await _sub?.cancel();
    final old = _engine;
    final engine = createEngine(
      id,
      hardwareDecode: store.settings.hardwareDecode && !_softwareTried,
      kernel: kernelParamsFor(store.settings, id),
    );
    setState(() {
      _engine = engine;
      _engineId = id;
    });
    _sub = engine.changes.listen((_) {
      if (mounted) setState(() {});
      _checkError(engine);
      _maybePreloadNext(engine);
    });
    if (old != null) {
      // 先挂新引擎视图再释放旧的，避免 AVPlayer platform view 闪黑。
      Future.delayed(const Duration(milliseconds: 300), old.dispose);
    }
    if (request.needsParse) {
      await _resolveParse(request);
      return;
    }
    var effective = request;
    // 浏览器 UA 真生效：未带 UA 时注入设置里的 UA。
    if (store.settings.browserUa.isNotEmpty &&
        !effective.headers.containsKey('User-Agent')) {
      effective = effective.copyWith(
        headers: {...effective.headers, 'User-Agent': store.settings.browserUa},
      );
    }
    // 去除 m3u8 插播广告：拉取播放列表过滤异源片段后本地播放。
    if (store.settings.removeM3u8Ads &&
        effective.kind == StreamKind.hls &&
        effective.url.startsWith('http')) {
      try {
        final resp = await http
            .get(Uri.parse(effective.url), headers: effective.headers)
            .timeout(const Duration(seconds: 10));
        if (resp.statusCode == 200) {
          final filtered = filterHlsAds(resp.body, baseUrl: effective.url);
          if (filtered != resp.body) {
            final dir = await getTemporaryDirectory();
            final file = File(
              '${dir.path}/filtered_${DateTime.now().millisecondsSinceEpoch}.m3u8',
            );
            await file.writeAsString(filtered);
            effective = effective.copyWith(url: file.path);
          }
        }
      } catch (_) {
        // 过滤失败不阻塞播放，用原地址。
      }
    }
    try {
      await engine.open(effective);
      await engine.setRate(_rate);
      await engine.setVolume(_volume);
      _report('playing', isPaused: false);
    } catch (e) {
      engine.error = '$e';
      if (mounted) setState(() {});
    }
    _startWatchdog(engine);
  }

  /// 网页地址走 parse 解析层：成功换成直链继续播；
  /// 失败展示原因，可换解析器或换线路，不黑屏假死。
  Future<void> _resolveParse(PlayRequest request) async {
    if (_parsing) return;
    setState(() {
      _parsing = true;
      _parseError = null;
    });
    try {
      final resolved = await resolvePlayRequest(
        request,
        widget.parses,
        lineName: widget.lines.isEmpty ? '' : widget.lines[_lineIndex].name,
        preferredName: _preferredParseName,
        httpClient: store.injectedHttpClient,
      );
      if (!mounted) return;
      _request = resolved;
      setState(() => _parsing = false);
      await _openEngine(_engineId, resolved);
    } on ParseException catch (e) {
      if (!mounted) return;
      setState(() {
        _parsing = false;
        _parseError = e.message;
      });
    }
  }

  void _showParseSelector() {
    showGlassSheet(
      context,
      title: '选择解析器',
      builder: (ctx) => Column(
        children: [
          SheetMenuItem(
            label: '自动（适配线路优先，失败依次换）',
            trailing: _preferredParseName.isEmpty
                ? Icon(Icons.check, color: ctx.pal.accent)
                : null,
            onTap: () {
              Navigator.pop(ctx);
              setState(() => _preferredParseName = '');
              _resolveParse(_request);
            },
          ),
          for (final parse in widget.parses)
            SheetMenuItem(
              label: parse.name,
              subtitle: parse.usable
                  ? parse.typeLabel
                  : '${parse.typeLabel}，未接通',
              trailing: _preferredParseName == parse.name
                  ? Icon(Icons.check, color: ctx.pal.accent)
                  : null,
              onTap: () {
                Navigator.pop(ctx);
                if (!parse.usable) {
                  showToast(
                    context,
                    '「${parse.name}」是${parse.typeLabel}，依赖 Android WebView 嗅探，未接通',
                  );
                  return;
                }
                setState(() => _preferredParseName = parse.name);
                _resolveParse(_request);
              },
            ),
        ],
      ),
    );
  }

  /// 黑屏检测：打开 10 秒后仍无画面尺寸（且不是纯音频）视为无画面，
  /// 按兜底顺序自动切换并提示；不黑屏假死。
  void _startWatchdog(PlayerEngine engine) {
    if (_request.kind == StreamKind.audio || _request.needsParse) return;
    _watchdog = Timer(const Duration(seconds: 10), () {
      if (!mounted || _engine != engine) return;
      if (engine.videoSize != null) return;
      if (!store.settings.autoFallback) {
        showToast(context, '暂无画面，可点「内核」切换或换线');
        return;
      }
      _fallbackLadder('检测到无画面');
    });
  }

  /// 兜底顺序（保留进度）：直链→转码 HLS→MPV 软解→换内核。
  void _fallbackLadder(String reason) {
    final pos = _engine?.position ?? _request.startPosition;
    if (!_usedTranscode && _transcodeRequest != null) {
      _usedTranscode = true;
      _playMethod = 'Transcode';
      _request = _transcodeRequest!.copyWith(startPosition: pos);
      showToast(context, '$reason，自动切到服务器转码继续播放');
      _openEngine(_engineId, _request);
      return;
    }
    if (!_softwareTried &&
        _engineId == PlayerEngineId.mpv &&
        store.settings.hardwareDecode) {
      _softwareTried = true;
      _request = _request.copyWith(startPosition: pos);
      showToast(context, '$reason，自动切到软件解码继续播放');
      _openEngine(_engineId, _request);
      return;
    }
    if (!_fallbackTried) {
      final next = _nextFallback();
      if (next != null) {
        _fallbackTried = true;
        showToast(context, '$reason，自动切换到 ${next.label} 继续播放');
        _switchEngine(next);
        return;
      }
    }
    showToast(context, '暂无画面，可点「内核」切换或换线');
  }

  void _report(String event, {required bool isPaused}) {
    final cb = widget.onPlaybackEvent;
    if (cb == null) return;
    final pos = _engine?.position ?? _request.startPosition;
    cb(event, pos, isPaused, _playMethod);
  }

  PlayerEngineId? _nextFallback() {
    final order = store.settings.fallbackOrder.where((e) => e.isWired);
    for (final e in order) {
      if (e != _engineId) return e;
    }
    return null;
  }

  void _checkError(PlayerEngine engine) {
    // 优先字幕：按设置语言自动匹配字幕轨（只自动选一次）。
    if (!_subtitleAutoPicked && engine.subtitleTracks.isNotEmpty) {
      final pref = store.settings.preferredSubtitle;
      if (pref == 'off') {
        _subtitleAutoPicked = true;
        engine.selectSubtitleTrack('no');
      } else if (pref != 'followSource') {
        final keywords = switch (pref) {
          'zh-Hans' => ['简', 'chs', 'zh-hans', 'simplified'],
          'zh-Hant' => ['繁', 'cht', 'zh-hant', 'traditional'],
          'zh' => ['中', 'zh', 'chs', 'cht'],
          'en' => ['en', 'english'],
          'ja' => ['ja', 'japanese', '日'],
          'ko' => ['ko', 'korean', '韩'],
          _ => <String>[],
        };
        for (final track in engine.subtitleTracks) {
          final label = track.label.toLowerCase();
          if (keywords.any(label.contains)) {
            _subtitleAutoPicked = true;
            engine.selectSubtitleTrack(track.id);
            break;
          }
        }
      }
    }
    if (engine.error == null || !mounted) return;
    // 直链播放失败：先自动切转码（Emby），不让用户对着黑屏。
    if (store.settings.autoFallback &&
        !_usedTranscode &&
        _transcodeRequest != null &&
        _errorHandledUrl != _request.url) {
      _errorHandledUrl = _request.url;
      _fallbackLadder('直链播放失败');
      return;
    }
    // 播放失败自动换线路：先换线路（同一集），再提示换源。
    if (store.settings.autoSwitchLineSource &&
        !_lineSwitchTried &&
        widget.lines.length > 1 &&
        _lineIndex + 1 < widget.lines.length) {
      _lineSwitchTried = true;
      showToast(context, '播放失败，自动换到下一条线路');
      _playEpisode(
        _lineIndex + 1,
        _episodeIndex.clamp(
          0,
          widget.lines[_lineIndex + 1].episodes.length - 1,
        ),
      );
    }
    // 错误信息在画面上真实展示，并提供换内核/换线按钮，不吞错误。
  }

  Future<void> _switchEngine(PlayerEngineId id) async {
    final pos = _engine?.position ?? _request.startPosition;
    _request = _request.copyWith(startPosition: pos);
    await _openEngine(id, _request);
  }

  Future<void> _playEpisode(int line, int episode) async {
    final ep = widget.lines[line].episodes[episode];
    _report('stopped', isPaused: true);
    setState(() {
      _lineIndex = line;
      _episodeIndex = episode;
    });
    _fallbackTried = false;
    _usedTranscode = false;
    _softwareTried = false;
    _errorHandledUrl = null;
    if (widget.episodeResolver != null) {
      try {
        final (request, transcode) = await widget.episodeResolver!(
          line,
          episode,
        );
        _request = request;
        _transcodeRequest = transcode;
      } catch (e) {
        if (mounted) showToast(context, '这一集协商播放失败：$e');
        return;
      }
    } else {
      _transcodeRequest = null;
      // 短剧预载命中：用混合 m3u8（前段本地分片 + 其余远端）起播。
      final preloaded = await DownloadManager.instance.preloadedPlaylistFor(
        ep.url,
      );
      _request =
          PlayRequest.direct(
            preloaded ?? ep.url,
            headers: _request.headers,
            title: _request.title,
            episodeName: ep.name,
            sourceId: _request.sourceId,
            vodId: _request.vodId,
            poster: _request.poster,
            posterHeaders: _request.posterHeaders,
          ).copyWith(
            subtitleUrls: _request.subtitleUrls,
            badgeText: _request.badgeText,
          );
    }
    await _openEngine(_engineId, _request);
    _updateNowPlaying();
    if (_danmakuVisible && !_request.isLive) _loadDanmaku();
  }

  // ---------------- 弹幕 ----------------

  Future<void> _loadDanmaku({DanmakuSourceConfig? only}) async {
    if (_danmakuLoading) return;
    final sources = only != null
        ? [only]
        : [
            for (final m in store.settings.danmakuSources)
              DanmakuSourceConfig.fromMap(m),
          ].where((e) => e.enabled).toList();
    if (sources.isEmpty) {
      setState(() => _danmakuStatus = '还没有弹幕源，去设置-弹幕源添加');
      return;
    }
    setState(() {
      _danmakuLoading = true;
      _danmakuStatus = '弹幕匹配中…';
    });
    String? lastError;
    for (final source in sources) {
      try {
        final secret = await store.secretStore.read(source.secretKey) ?? '';
        final result = await fetchDanmakuFromSource(
          source,
          title: _request.title,
          episodeName: _request.episodeName,
          appSecret: secret,
          httpClient: store.injectedHttpClient,
          sandbox: JavaScriptCoreDanmakuRunner(),
        );
        if (!mounted) return;
        setState(() {
          _danmakuComments = result.comments;
          _danmakuLoading = false;
          _danmakuStatus =
              '${source.name} · ${result.animeTitle} ${result.episodeTitle} · ${result.comments.length} 条';
        });
        return;
      } catch (e) {
        lastError = '${source.name}：$e';
      }
    }
    if (!mounted) return;
    setState(() {
      _danmakuLoading = false;
      _danmakuComments = const [];
      _danmakuStatus = '弹幕没匹配到（$lastError）';
    });
  }

  void _showDanmakuPanel() {
    final sources = [
      for (final m in store.settings.danmakuSources)
        DanmakuSourceConfig.fromMap(m),
    ];
    showGlassSheet(
      context,
      title: '弹幕',
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final pal = ctx.pal;
          final s = store.settings;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('显示弹幕', style: TextStyle(color: pal.text)),
                subtitle: Text(
                  _danmakuStatus.isEmpty ? '按片名+集数自动匹配' : _danmakuStatus,
                  style: TextStyle(color: pal.textMuted),
                ),
                value: _danmakuVisible,
                onChanged: (v) {
                  setState(() => _danmakuVisible = v);
                  setSheetState(() {});
                  if (v && _danmakuComments.isEmpty) _loadDanmaku();
                },
              ),
              Text(
                '透明度 ${(s.danmakuOpacity * 100).round()}%',
                style: TextStyle(color: pal.text),
              ),
              Slider(
                value: s.danmakuOpacity.clamp(0.1, 1),
                min: 0.1,
                max: 1,
                onChanged: (v) {
                  s.danmakuOpacity = v;
                  setState(() {});
                  setSheetState(() {});
                },
                onChangeEnd: (_) => store.saveSettings(),
              ),
              Text(
                '字号 ${s.danmakuFontSize.round()}',
                style: TextStyle(color: pal.text),
              ),
              Slider(
                value: s.danmakuFontSize.clamp(12, 32),
                min: 12,
                max: 32,
                onChanged: (v) {
                  s.danmakuFontSize = v;
                  setState(() {});
                  setSheetState(() {});
                },
                onChangeEnd: (_) => store.saveSettings(),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  GlassActionButton(
                    label: _danmakuLoading ? '匹配中…' : '重新匹配',
                    primary: true,
                    onTap: _danmakuLoading
                        ? null
                        : () {
                            Navigator.pop(ctx);
                            setState(() => _danmakuVisible = true);
                            _loadDanmaku();
                          },
                  ),
                  for (final source in sources.where((e) => e.enabled))
                    GlassActionButton(
                      label: source.name,
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() => _danmakuVisible = true);
                        _loadDanmaku(only: source);
                      },
                    ),
                ],
              ),
              if (sources.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    '还没有弹幕源，去设置-弹幕源添加 LogVar / 弹弹play / JS 插件。',
                    style: TextStyle(color: pal.textMuted, height: 1.55),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  // ---------------- 画中画 / 后台 / 下载 / 预载 ----------------

  Future<void> _startPip() async {
    final engine = _engine;
    if (engine is AvPlayerEngine) {
      final (ok, message) = await engine.startPictureInPicture();
      if (!ok && mounted) showToast(context, message);
      return;
    }
    // MPV 无原生 PiP：格式 AVPlayer 能播的，提示后自动切并保留进度。
    const avKinds = {StreamKind.hls, StreamKind.mp4, StreamKind.unknown};
    if (!avKinds.contains(_request.kind)) {
      showToast(
        context,
        '画中画需要 AVPlayer 内核，但 ${_request.kind.label} 格式 AVPlayer 播不了，无法开启画中画',
      );
      return;
    }
    showGlassSheet(
      context,
      title: '画中画',
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '画中画由 AVPlayer 原生提供。自动切换到 AVPlayer（保留当前进度）后开启画中画？',
            style: TextStyle(color: ctx.pal.textMuted, height: 1.55),
          ),
          const SizedBox(height: 16),
          GlassActionButton(
            label: '切换并开启画中画',
            primary: true,
            onTap: () async {
              Navigator.pop(ctx);
              await _switchEngine(PlayerEngineId.avplayer);
              // 等画面就绪（isPictureInPicturePossible）再启动。
              for (var i = 0; i < 16; i++) {
                await Future<void>.delayed(const Duration(milliseconds: 500));
                final e = _engine;
                if (e is AvPlayerEngine && e.videoSize != null) {
                  final (ok, message) = await e.startPictureInPicture();
                  if (!ok && mounted) showToast(context, message);
                  return;
                }
              }
              if (mounted) {
                showToast(context, '已切换到 AVPlayer，画面就绪后点画中画按钮开启');
              }
            },
          ),
        ],
      ),
    );
  }

  void _updateNowPlaying() {
    final engine = _engine;
    BackgroundPlayback.instance.setNowPlaying(
      title: _request.title,
      episodeName: _request.episodeName,
      position: engine?.position ?? _request.startPosition,
      duration: engine?.duration ?? Duration.zero,
      playing: engine?.playing ?? false,
      rate: _rate,
    );
  }

  void _onRemoteCommand(RemoteCommand cmd) {
    final engine = _engine;
    switch (cmd.command) {
      case 'play':
        engine?.play();
      case 'pause':
        engine?.pause();
        _saveHistory();
      case 'toggle':
        if (engine?.playing == true) {
          engine?.pause();
        } else {
          engine?.play();
        }
      case 'seek':
        if (cmd.position != null) engine?.seek(cmd.position!);
      case 'next':
        _playAdjacent(1);
      case 'previous':
        _playAdjacent(-1);
    }
    _updateNowPlaying();
  }

  void _playAdjacent(int delta) {
    if (widget.lines.isEmpty) return;
    final episodes = widget.lines[_lineIndex].episodes;
    final next = _episodeIndex + delta;
    if (next < 0 || next >= episodes.length) return;
    _playEpisode(_lineIndex, next);
  }

  Future<void> _downloadCurrent() async {
    if (_request.isLive) {
      showToast(context, '直播流不能下载，去节目单回看或下载点播内容');
      return;
    }
    if (!_request.url.startsWith('http')) {
      showToast(context, '这是本地/离线文件，无需下载');
      return;
    }
    if (_request.needsParse) {
      showToast(context, '网页地址需要先解析出直链才能下载');
      return;
    }
    await DownloadManager.instance.addDownload(
      url: _request.url,
      title: _request.title,
      episodeName: _request.episodeName,
      headers: _request.headers,
      poster: _request.poster,
      sourceId: _request.sourceId,
      vodId: _request.vodId,
    );
    if (mounted) showToast(context, '已加入下载，在设置-下载缓存查看进度');
  }

  /// 短剧预载：开关开、当前集时长 < 预载上限、有下一集时，
  /// 预读下一集前段分片到缓存（设置开关/上限真生效）。
  void _maybePreloadNext(PlayerEngine engine) {
    final s = store.settings;
    if (!s.shortDramaPreload || widget.lines.isEmpty) return;
    if (engine.duration <= Duration.zero) return;
    if (engine.duration.inSeconds > s.preloadLimitMinutes * 60) return;
    final episodes = widget.lines[_lineIndex].episodes;
    if (_episodeIndex + 1 >= episodes.length) return;
    final key = '${_lineIndex}_$_episodeIndex';
    if (!_preloadTriggered.add(key)) return;
    final next = episodes[_episodeIndex + 1];
    DownloadManager.instance.preloadNextEpisode(
      episodeUrl: next.url,
      headers: _request.headers,
      maxSeconds: s.preloadLimitMinutes * 60,
    );
  }

  void _saveHistory() {
    final engine = _engine;
    if (engine == null || _request.vodId.isEmpty) return;
    store.recordHistory(
      HistoryEntry(
        userKey: _request.userKey,
        title: _request.title,
        sourceId: _request.sourceId,
        vodId: _request.vodId,
        episodeName: _request.episodeName,
        positionSec: engine.position.inSeconds,
        durationSec: engine.duration.inSeconds,
        poster: _request.poster,
        locator: _request.vodId,
      ),
    );
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && !_locked) setState(() => _controlsVisible = false);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _watchdog?.cancel();
    _saveTimer?.cancel();
    _saveHistory();
    _report('stopped', isPaused: true);
    _sub?.cancel();
    BackgroundPlayback.instance.setRemoteCommandHandler(null);
    BackgroundPlayback.instance.clearNowPlaying();
    _engine?.dispose();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    super.dispose();
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final engine = _engine;
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          setState(() => _controlsVisible = !_controlsVisible);
          if (_controlsVisible) _scheduleHide();
        },
        onVerticalDragUpdate: _locked
            ? null
            : (details) {
                final width = MediaQuery.of(context).size.width;
                final delta = -details.delta.dy / 220;
                final leftSide = details.globalPosition.dx < width / 2;
                // 默认左音量·右亮度，交换后左亮度·右音量。
                final brightnessSide =
                    leftSide == store.settings.gestureSidesSwapped;
                if (brightnessSide) {
                  setState(() {
                    _brightnessOverlay = (_brightnessOverlay - delta).clamp(
                      0,
                      0.85,
                    );
                    _gestureLabel =
                        '亮度 ${((1 - _brightnessOverlay) * 100).round()}%';
                  });
                } else {
                  setState(() {
                    _volume = (_volume + delta).clamp(0, 1);
                    _gestureLabel = '音量 ${(_volume * 100).round()}%';
                  });
                  engine?.setVolume(_volume);
                }
              },
        onVerticalDragEnd: (_) =>
            Future.delayed(const Duration(milliseconds: 700), () {
              if (mounted) setState(() => _gestureLabel = null);
            }),
        // 上下滑动换集设置开启时：横滑换集（纵滑留给音量/亮度，防误触）。
        onHorizontalDragEnd: (_locked || !store.settings.swipeEpisode)
            ? null
            : (details) {
                final v = details.primaryVelocity ?? 0;
                if (v < -260) _stepEpisode(1);
                if (v > 260) _stepEpisode(-1);
              },
        child: Listener(
          // 双指滑动换集：双指上滑下一集、下滑上一集。
          onPointerDown: (e) =>
              _twoFinger.pointerDown(e.pointer, e.position.dy),
          onPointerMove: (e) {
            if (_locked || !store.settings.twoFingerSwipeEpisode) return;
            final swipe = _twoFinger.pointerMove(e.pointer, e.position.dy);
            if (swipe == TwoFingerSwipe.next) _stepEpisode(1);
            if (swipe == TwoFingerSwipe.previous) _stepEpisode(-1);
          },
          onPointerUp: (e) => _twoFinger.pointerUp(e.pointer),
          onPointerCancel: (e) => _twoFinger.pointerUp(e.pointer),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (engine != null && !_request.needsParse)
                engine.buildView(context),
              if (_request.kind == StreamKind.audio)
                _AudioCover(
                  title: _request.title,
                  poster: _request.poster,
                  headers: _request.posterHeaders,
                ),
              if (_brightnessOverlay > 0)
                IgnorePointer(
                  child: Container(
                    color: Colors.black.withValues(alpha: _brightnessOverlay),
                  ),
                ),
              if (_danmakuVisible && _danmakuComments.isNotEmpty)
                Positioned.fill(
                  child: DanmakuOverlay(
                    comments: _danmakuComments,
                    position: engine?.position ?? Duration.zero,
                    opacity: store.settings.danmakuOpacity,
                    fontSize: store.settings.danmakuFontSize,
                  ),
                ),
              if (engine?.buffering == true && engine?.error == null)
                const Center(child: AppLoading()),
              if (_request.needsParse)
                _MessageOverlay(
                  title: _parsing ? '正在解析网页地址…' : '解析失败',
                  message: _parsing
                      ? '正在用解析器提取真实流地址'
                      : (_parseError ??
                            '这是网页地址，需要解析器提取真实流；'
                                '这个源没有可用解析器时请换一条直链线路。'),
                  actions: [
                    if (!_parsing && widget.parses.isNotEmpty)
                      GlassActionButton(
                        label: '换解析器',
                        primary: true,
                        onTap: _showParseSelector,
                      ),
                    if (!_parsing && widget.lines.length > 1)
                      GlassActionButton(label: '换线路', onTap: _showEpisodes),
                    GlassActionButton(
                      label: '返回',
                      onTap: () => Navigator.pop(context),
                    ),
                  ],
                ),
              if (engine?.error != null && !_request.needsParse)
                _MessageOverlay(
                  title: '播放失败（${_engineId.label}）',
                  message: engine!.error!,
                  actions: [
                    GlassActionButton(
                      label: '重试',
                      onTap: () => _openEngine(_engineId, _request),
                    ),
                    if (_nextFallback() != null)
                      GlassActionButton(
                        label: '换 ${_nextFallback()!.label} 内核',
                        primary: true,
                        onTap: () => _switchEngine(_nextFallback()!),
                      ),
                    if (widget.lines.length > 1)
                      GlassActionButton(label: '换线路', onTap: _showEpisodes),
                  ],
                ),
              if (store.settings.badgeEnabled &&
                  store.settings.badgeInPlayer &&
                  (!store.settings.badgeFollowControls || _controlsVisible))
                Positioned(
                  top: 64,
                  right: 18,
                  child: IgnorePointer(
                    // 按当前徽章包渲染：导入包图标优先，其余透明文字。
                    child: BadgeLine(
                      text: _request.badgeText.isNotEmpty
                          ? _request.badgeText
                          : '${_request.kind.label}${widget.item?.remarks.isNotEmpty == true ? ' · ${widget.item!.remarks}' : ''}',
                    ),
                  ),
                ),
              if (_gestureLabel != null)
                Center(
                  child: GlassSurface(
                    radius: 20,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    child: Text(
                      _gestureLabel!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              if (_controlsVisible) _buildControls(engine),
              if (_locked)
                Positioned(
                  left: 18,
                  bottom: 90,
                  child: GlassActionButton(
                    label: '解锁',
                    icon: Icons.lock_open_rounded,
                    onTap: () => setState(() => _locked = false),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildControls(PlayerEngine? engine) {
    final duration = engine?.duration ?? Duration.zero;
    final position = engine?.position ?? Duration.zero;
    return MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(store.settings.osdScale)),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(
                      Icons.arrow_back_ios_new,
                      color: Colors.white,
                    ),
                    onPressed: () => Navigator.pop(context),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _request.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          '${_request.episodeName} · ${_engineId.label} · ${_request.kind.label}${_request.isLive ? ' · 直播' : ''}',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!_locked) ...[
                    IconButton(
                      icon: Icon(
                        _danmakuVisible
                            ? Icons.comment_rounded
                            : Icons.comments_disabled_rounded,
                        color: Colors.white,
                      ),
                      tooltip: '弹幕',
                      onPressed: _showDanmakuPanel,
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.picture_in_picture_alt_rounded,
                        color: Colors.white,
                      ),
                      tooltip: '画中画',
                      onPressed: _startPip,
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.download_rounded,
                        color: Colors.white,
                      ),
                      tooltip: '下载本集',
                      onPressed: _downloadCurrent,
                    ),
                  ],
                  for (final id in store.settings.playerButtonOrder)
                    if (store.settings.playerButtonPositions[id] == 'top')
                      _playerButton(id),
                ],
              ),
            ),
            const Spacer(),
            if (!_locked) ...[
              if (!_request.isLive && duration > Duration.zero)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Row(
                    children: [
                      Text(
                        _fmt(position),
                        style: const TextStyle(color: Colors.white70),
                      ),
                      Expanded(
                        child: Slider(
                          value: position.inMilliseconds
                              .clamp(0, duration.inMilliseconds)
                              .toDouble(),
                          max: duration.inMilliseconds.toDouble(),
                          onChanged: (v) =>
                              engine?.seek(Duration(milliseconds: v.round())),
                        ),
                      ),
                      Text(
                        _fmt(duration),
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    IconButton(
                      icon: Icon(
                        engine?.playing == true
                            ? Icons.pause_circle_filled
                            : Icons.play_circle_filled,
                        color: Colors.white,
                        size: 42,
                      ),
                      onPressed: () {
                        if (engine?.playing == true) {
                          engine?.pause();
                          _saveHistory();
                          _report('progress', isPaused: true);
                        } else {
                          engine?.play();
                          _report('progress', isPaused: false);
                        }
                        _updateNowPlaying();
                        _scheduleHide();
                      },
                    ),
                    for (final id in store.settings.playerButtonOrder)
                      if ((store.settings.playerButtonPositions[id] ??
                              'bottom') ==
                          'bottom')
                        _playerButton(id),
                    IconButton(
                      icon: const Icon(Icons.lock_outline, color: Colors.white),
                      onPressed: () => setState(() {
                        _locked = true;
                        _controlsVisible = false;
                      }),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _playerButton(String id) {
    final iconStyle = store.settings.playerButtonStyle == 'icon';
    final (icon, label, onTap) = switch (id) {
      'rate' => (Icons.speed_rounded, '${_rate}x', _showRates),
      'episodes' => (Icons.list_rounded, '选集', _showEpisodes),
      'tracks' => (Icons.subtitles_rounded, '字幕', _showTracks),
      _ => (Icons.memory_rounded, '内核', _showKernelPanel),
    };
    if (id == 'episodes' && widget.lines.isEmpty) {
      return const SizedBox.shrink();
    }
    return iconStyle
        ? IconButton(
            icon: Icon(icon, color: Colors.white),
            tooltip: label,
            onPressed: onTap,
          )
        : TextButton(
            onPressed: onTap,
            child: Text(label, style: const TextStyle(color: Colors.white)),
          );
  }

  void _showKernelPanel() {
    showGlassSheet(
      context,
      title: '播放内核',
      builder: (ctx) {
        final pal = ctx.pal;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final id in PlayerEngineId.values)
              GlassSurface(
                radius: 20,
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(14),
                borderColor: id == _engineId ? pal.accent : null,
                borderWidth: id == _engineId ? 1.6 : 1,
                onTap: () {
                  Navigator.pop(ctx);
                  if (!id.isWired) {
                    showToast(
                      context,
                      '${id.label} 内核尚未集成（离线依赖/许可证卡点见 docs/kernels.md）',
                    );
                    return;
                  }
                  if (id != _engineId) {
                    _fallbackTried = false;
                    _switchEngine(id);
                    showToast(context, '已切换到 ${id.label}，从当前进度继续');
                  }
                },
                child: Row(
                  children: [
                    Icon(
                      id == _engineId
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      color: id == _engineId ? pal.accent : pal.textMuted,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                id.label,
                                style: TextStyle(
                                  color: pal.text,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              if (!id.isWired) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: pal.orange.withValues(alpha: 0.22),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    '待接通',
                                    style: TextStyle(
                                      color: pal.orange,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          Text(
                            id.description,
                            style: TextStyle(
                              color: pal.textMuted,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            Text(
              '从当前进度继续播放。杜比 P5 出现紫绿画面时用 AVPlayer + 硬解；不同内核的音轨、字幕能力可能不同。',
              style: TextStyle(color: pal.textMuted, fontSize: 13, height: 1.5),
            ),
          ],
        );
      },
    );
  }

  void _showRates() {
    showGlassSheet(
      context,
      title: '倍速',
      builder: (ctx) => Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final r in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0])
            GlassActionButton(
              label: '${r}x',
              primary: r == _rate,
              onTap: () {
                setState(() => _rate = r);
                _engine?.setRate(r);
                Navigator.pop(ctx);
              },
            ),
        ],
      ),
    );
  }

  void _showEpisodes() {
    showGlassSheet(
      context,
      title: '选集',
      builder: (ctx) {
        final pal = ctx.pal;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var li = 0; li < widget.lines.length; li++) ...[
              Text(
                widget.lines[li].name,
                style: TextStyle(color: pal.text, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              for (final group in groupEpisodes(widget.lines[li].episodes)) ...[
                if (widget.lines[li].episodes.length > 50)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 6),
                    child: Text(
                      group.$1,
                      style: TextStyle(color: pal.textMuted),
                    ),
                  ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final ep in group.$2)
                      GlassActionButton(
                        label: ep.name,
                        primary:
                            li == _lineIndex &&
                            widget.lines[li].episodes.indexOf(ep) ==
                                _episodeIndex,
                        onTap: () {
                          Navigator.pop(ctx);
                          _playEpisode(
                            li,
                            widget.lines[li].episodes.indexOf(ep),
                          );
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 16),
            ],
          ],
        );
      },
    );
  }

  void _showTracks() {
    final engine = _engine;
    showGlassSheet(
      context,
      title: '音轨 / 字幕',
      builder: (ctx) {
        final pal = ctx.pal;
        Widget section(
          String title,
          List<TrackInfo> tracks,
          Future<void> Function(String) select,
        ) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(color: pal.text, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              if (tracks.isEmpty)
                Text(
                  '当前内核未报告可用${title == '音轨' ? '音轨' : '字幕'}',
                  style: TextStyle(color: pal.textMuted),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final t in tracks)
                    GlassActionButton(
                      label: t.label,
                      onTap: () async {
                        await select(t.id);
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 16),
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            section(
              '音轨',
              engine?.audioTracks ?? const [],
              (id) async => engine?.selectAudioTrack(id),
            ),
            section(
              '字幕',
              engine?.subtitleTracks ?? const [],
              (id) async => engine?.selectSubtitleTrack(id),
            ),
            Text(
              'MPV 支持内封 PGS/ASS 字幕与多音轨；AVPlayer 支持系统字幕/音轨选择。',
              style: TextStyle(color: pal.textMuted, fontSize: 13),
            ),
          ],
        );
      },
    );
  }
}

class _AudioCover extends StatelessWidget {
  const _AudioCover({
    required this.title,
    required this.poster,
    this.headers = const {},
  });
  final String title;
  final String poster;
  final Map<String, String> headers;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF16283C), Color(0xFF05070A)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (poster.isNotEmpty)
              ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Image.network(
                  poster,
                  headers: headers.isEmpty ? null : headers,
                  width: 180,
                  height: 180,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const Icon(
                    Icons.music_note,
                    size: 90,
                    color: Colors.white54,
                  ),
                ),
              )
            else
              const Icon(Icons.music_note, size: 90, color: Colors.white54),
            const SizedBox(height: 16),
            Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageOverlay extends StatelessWidget {
  const _MessageOverlay({
    required this.title,
    required this.message,
    required this.actions,
  });
  final String title;
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black.withValues(alpha: 0.72),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, height: 1.5),
              ),
              const SizedBox(height: 18),
              Wrap(spacing: 10, runSpacing: 10, children: actions),
            ],
          ),
        ),
      ),
    );
  }
}
