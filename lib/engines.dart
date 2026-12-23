/// 可插拔播放内核：
/// - MPV（media_kit/libmpv）：本批真接，格式最广、PGS/ASS 字幕、多音轨。
/// - AVPlayer（原生 platform view）：本批真接，HDR/杜比视界、请求头透传。
/// - MDK（libmdk/fvp）/ KSPlayer（Swift 库）：接口占位，面板明确标注
///   「待接通」，点选不会假装切换成功。
/// 切换内核保留进度与选集（由 PlayerPage 持有 PlayRequest + position）。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

import 'kernel_params.dart';
import 'play_request.dart';
import 'playback_log.dart';
import 'store.dart';

class TrackInfo {
  const TrackInfo(this.id, this.label);
  final String id;
  final String label;
}

abstract class PlayerEngine {
  PlayerEngineId get id;
  bool get isWired => id.isWired;

  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  bool playing = false;
  bool buffering = false;
  Size? videoSize;
  String? error;
  List<TrackInfo> audioTracks = const [];
  List<TrackInfo> subtitleTracks = const [];

  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  void notify() {
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<void> open(PlayRequest request);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setRate(double rate);

  /// 0.0 - 1.0
  Future<void> setVolume(double volume);
  Future<void> selectAudioTrack(String trackId);
  Future<void> selectSubtitleTrack(String trackId);
  Widget buildView(BuildContext context);
  Future<void> dispose() async {
    await _changes.close();
  }
}

PlayerEngine createEngine(
  PlayerEngineId id, {
  bool hardwareDecode = true,
  KernelParams kernel = const KernelParams(),
}) => switch (id) {
  PlayerEngineId.mpv => MpvEngine(
    hardwareDecode: hardwareDecode,
    kernel: kernel,
  ),
  PlayerEngineId.avplayer => AvPlayerEngine(kernel: kernel),
  PlayerEngineId.mdk || PlayerEngineId.ksplayer => PendingEngine(id),
};

/// 待接通内核占位：open 直接抛错，绝不假装能播。
class PendingEngine extends PlayerEngine {
  PendingEngine(this._id);
  final PlayerEngineId _id;
  @override
  PlayerEngineId get id => _id;

  Never _fail() => throw StateError(
    '${id.label} 内核尚未集成（卡点见 docs/kernels.md），请用 MPV/AVPlayer',
  );

  @override
  Future<void> open(PlayRequest request) async => _fail();
  @override
  Future<void> play() async => _fail();
  @override
  Future<void> pause() async => _fail();
  @override
  Future<void> seek(Duration position) async => _fail();
  @override
  Future<void> setRate(double rate) async => _fail();
  @override
  Future<void> setVolume(double volume) async => _fail();
  @override
  Future<void> selectAudioTrack(String trackId) async => _fail();
  @override
  Future<void> selectSubtitleTrack(String trackId) async => _fail();
  @override
  Widget buildView(BuildContext context) => const SizedBox.expand();
}

/// MPV 内核（media_kit / libmpv）。
/// 内核参数真应用：缓冲 -> PlayerConfiguration.bufferSize + cache-secs
/// 等 libmpv 属性；磁盘缓存 -> cache-on-disk/cache-dir（超限清理）；
/// 渲染器 CPU -> 关硬件加速渲染；日志 -> logLevel + 日志流进播放日志页。
class MpvEngine extends PlayerEngine {
  MpvEngine({this.hardwareDecode = true, this.kernel = const KernelParams()})
    : _player = Player(
        configuration: PlayerConfiguration(
          bufferSize: kernel.mpvBufferSizeBytes,
          logLevel: kernel.logEnabled ? MPVLogLevel.info : MPVLogLevel.error,
        ),
      ) {
    _controller = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: kernel.hardwareAcceleration,
      ),
    );
    _subs = [
      _player.stream.position.listen((v) {
        position = v;
        notify();
      }),
      _player.stream.duration.listen((v) {
        duration = v;
        notify();
      }),
      _player.stream.playing.listen((v) {
        playing = v;
        notify();
      }),
      _player.stream.buffering.listen((v) {
        buffering = v;
        notify();
      }),
      _player.stream.error.listen((v) {
        error = v;
        PlaybackLog.instance.add('MPV', '错误：$v');
        notify();
      }),
      if (kernel.logEnabled)
        _player.stream.log.listen((log) {
          PlaybackLog.instance.add('MPV/${log.level}', log.text.trim());
        }),
      _player.stream.width.listen((_) => _updateSize()),
      _player.stream.height.listen((_) => _updateSize()),
      _player.stream.tracks.listen((tracks) {
        audioTracks = [
          for (final t in tracks.audio)
            TrackInfo(t.id, t.title ?? t.language ?? '音轨 ${t.id}'),
        ];
        subtitleTracks = [
          for (final t in tracks.subtitle)
            TrackInfo(t.id, t.title ?? t.language ?? '字幕 ${t.id}'),
        ];
        notify();
      }),
    ];
  }

  final bool hardwareDecode;
  final KernelParams kernel;
  final Player _player;
  late final VideoController _controller;
  late final List<StreamSubscription<dynamic>> _subs;

  @override
  PlayerEngineId get id => PlayerEngineId.mpv;

  void _updateSize() {
    final w = _player.state.width;
    final h = _player.state.height;
    if (w != null && h != null && w > 0 && h > 0) {
      videoSize = Size(w.toDouble(), h.toDouble());
      notify();
    }
  }

  @override
  Future<void> open(PlayRequest request) async {
    error = null;
    videoSize = null;
    try {
      // 硬解开关真生效：hwdec=auto-safe / no（软解）。
      // 内核参数真生效：缓冲/磁盘缓存属性（见 kernel_params.dart）。
      final platform = _player.platform as dynamic;
      await platform.setProperty('hwdec', hardwareDecode ? 'auto-safe' : 'no');
      var cacheDir = '';
      if (kernel.diskCacheOn) {
        final support = await getApplicationSupportDirectory();
        final dir = Directory('${support.path}/mpv-cache');
        await dir.create(recursive: true);
        cacheDir = dir.path;
        await _enforceDiskCacheCap(dir);
      }
      for (final entry in kernel.mpvProperties(cacheDir: cacheDir).entries) {
        await platform.setProperty(entry.key, entry.value);
      }
      if (kernel.logEnabled) {
        PlaybackLog.instance.add(
          'MPV',
          '打开 ${request.title} ${request.episodeName}（$kernel）',
        );
      }
    } catch (e) {
      PlaybackLog.instance.add('MPV', '应用内核参数失败：$e');
    }
    await _player.open(
      Media(
        request.url,
        httpHeaders: request.headers.isEmpty ? null : request.headers,
        start: request.startPosition > Duration.zero
            ? request.startPosition
            : null,
      ),
    );
    for (final sub in request.subtitleUrls) {
      await _player.setSubtitleTrack(SubtitleTrack.uri(sub));
    }
  }

  /// 磁盘缓存上限强制执行：libmpv 本身没有大小上限选项，
  /// 打开媒体前量目录，超限按修改时间删最旧文件直到达标。
  Future<void> _enforceDiskCacheCap(Directory dir) async {
    final cap = kernel.diskCacheBytes;
    if (cap == null || cap <= 0) return;
    try {
      final files = <(File, int, DateTime)>[];
      var total = 0;
      await for (final e in dir.list(recursive: true)) {
        if (e is File) {
          final stat = await e.stat();
          files.add((e, stat.size, stat.modified));
          total += stat.size;
        }
      }
      if (total <= cap) return;
      files.sort((a, b) => a.$3.compareTo(b.$3));
      for (final (file, size, _) in files) {
        if (total <= cap) break;
        await file.delete();
        total -= size;
      }
      PlaybackLog.instance.add(
        'MPV',
        '磁盘缓存超限已清理到 ${(total / 1048576).toStringAsFixed(0)} MB',
      );
    } catch (_) {}
  }

  @override
  Future<void> play() => _player.play();
  @override
  Future<void> pause() => _player.pause();
  @override
  Future<void> seek(Duration position) => _player.seek(position);
  @override
  Future<void> setRate(double rate) => _player.setRate(rate);
  @override
  Future<void> setVolume(double volume) =>
      _player.setVolume((volume * 100).clamp(0, 100));
  @override
  Future<void> selectAudioTrack(String trackId) =>
      _player.setAudioTrack(AudioTrack(trackId, null, null));
  @override
  Future<void> selectSubtitleTrack(String trackId) =>
      _player.setSubtitleTrack(SubtitleTrack(trackId, null, null));

  @override
  Widget buildView(BuildContext context) => Video(
    controller: _controller,
    controls: NoVideoControls,
    fit: BoxFit.contain,
  );

  @override
  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
    await _player.dispose();
    await super.dispose();
  }
}

/// AVPlayer 内核：原生 platform view（ios/Runner/AvPlayerView.swift），
/// method channel 控制，事件回传进度/时长/状态/错误/画面尺寸。
class AvPlayerEngine extends PlayerEngine {
  AvPlayerEngine({this.kernel = const KernelParams()});

  /// AVPlayer 只应用缓冲时长（preferredForwardBufferDuration）；
  /// 磁盘缓存/渲染器系统托管，日志记引擎事件。
  final KernelParams kernel;
  MethodChannel? _channel;
  PlayRequest? _pending;
  double _rate = 1;

  /// PiP 状态变化回调（true=进入画中画）。
  void Function(bool active)? onPipChanged;
  bool pipActive = false;

  /// 启动画中画（AVPictureInPictureController）。返回 (成功, 失败原因)。
  Future<(bool, String)> startPictureInPicture() async {
    if (_channel == null) return (false, 'AVPlayer 视图尚未就绪');
    try {
      final result = await _channel!.invokeMapMethod<String, dynamic>(
        'startPiP',
      );
      final ok = result?['ok'] == true;
      return (ok, '${result?['message'] ?? ''}');
    } catch (e) {
      return (false, '画中画启动失败：$e');
    }
  }

  Future<void> stopPictureInPicture() async {
    try {
      await _channel?.invokeMethod('stopPiP');
    } catch (_) {}
  }

  @override
  PlayerEngineId get id => PlayerEngineId.avplayer;

  void _attach(int viewId) {
    _channel = MethodChannel('lgp/avplayer_$viewId');
    _channel!.setMethodCallHandler((call) async {
      final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
      switch (call.method) {
        case 'onPosition':
          position = Duration(milliseconds: ((args['ms'] ?? 0) as num).toInt());
          break;
        case 'onDuration':
          duration = Duration(milliseconds: ((args['ms'] ?? 0) as num).toInt());
          break;
        case 'onPlaying':
          playing = (args['playing'] ?? false) as bool;
          buffering = (args['buffering'] ?? false) as bool;
          break;
        case 'onVideoSize':
          final w = ((args['width'] ?? 0) as num).toDouble();
          final h = ((args['height'] ?? 0) as num).toDouble();
          if (w > 0 && h > 0) videoSize = Size(w, h);
          break;
        case 'onError':
          error = '${args['message'] ?? 'AVPlayer 播放失败'}';
          PlaybackLog.instance.add('AVPlayer', '错误：$error');
          break;
        case 'onPipChanged':
          pipActive = (args['active'] ?? false) as bool;
          onPipChanged?.call(pipActive);
          break;
        case 'onTracks':
          audioTracks = [
            for (final e in (args['audio'] as List? ?? const []))
              TrackInfo('${(e as Map)['id']}', '${e['label']}'),
          ];
          subtitleTracks = [
            for (final e in (args['subtitle'] as List? ?? const []))
              TrackInfo('${(e as Map)['id']}', '${e['label']}'),
          ];
          break;
      }
      notify();
      return null;
    });
    final pending = _pending;
    if (pending != null) {
      _pending = null;
      open(pending);
    }
  }

  @override
  Future<void> open(PlayRequest request) async {
    error = null;
    videoSize = null;
    if (_channel == null) {
      _pending = request;
      return;
    }
    if (kernel.logEnabled) {
      PlaybackLog.instance.add(
        'AVPlayer',
        '打开 ${request.title} ${request.episodeName}（$kernel）',
      );
    }
    await _channel!.invokeMethod('open', {
      'url': request.url,
      'headers': request.headers,
      'startMs': request.startPosition.inMilliseconds,
      'rate': _rate,
      // 缓冲时长真应用：原生侧设 preferredForwardBufferDuration。
      'bufferSeconds': kernel.bufferSeconds ?? 0,
    });
  }

  @override
  Future<void> play() async => _channel?.invokeMethod('play');
  @override
  Future<void> pause() async => _channel?.invokeMethod('pause');
  @override
  Future<void> seek(Duration position) async =>
      _channel?.invokeMethod('seek', {'ms': position.inMilliseconds});
  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    await _channel?.invokeMethod('setRate', {'rate': rate});
  }

  @override
  Future<void> setVolume(double volume) async =>
      _channel?.invokeMethod('setVolume', {'volume': volume});
  @override
  Future<void> selectAudioTrack(String trackId) async =>
      _channel?.invokeMethod('selectAudioTrack', {'id': trackId});
  @override
  Future<void> selectSubtitleTrack(String trackId) async =>
      _channel?.invokeMethod('selectSubtitleTrack', {'id': trackId});

  @override
  Widget buildView(BuildContext context) {
    if (!Platform.isIOS) {
      return const Center(child: Text('AVPlayer 仅 iOS 可用'));
    }
    return UiKitView(
      viewType: 'lgp/avplayer',
      onPlatformViewCreated: _attach,
      creationParamsCodec: const StandardMessageCodec(),
    );
  }

  @override
  Future<void> dispose() async {
    try {
      await _channel?.invokeMethod('dispose');
    } catch (_) {}
    await super.dispose();
  }
}
