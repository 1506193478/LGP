/// 详情页小窗播放：详情页内嵌 16:9 小窗播放选中的集，
/// 可暂停/继续、关小窗、放大到全屏播放器（带当前进度）。
/// 设置 → 播放 → 详情页点选集 = 小窗播放时生效；全屏则直接进播放器。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'engines.dart';
import 'glass.dart';
import 'kernel_params.dart';
import 'play_request.dart';
import 'player_page.dart';
import 'store.dart';

class MiniPlayer extends StatefulWidget {
  const MiniPlayer({
    super.key,
    required this.request,
    this.lines = const [],
    this.lineIndex = 0,
    this.episodeIndex = 0,
    required this.onClose,
  });

  final PlayRequest request;
  final List<PlayLine> lines;
  final int lineIndex;
  final int episodeIndex;
  final VoidCallback onClose;

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {
  PlayerEngine? _engine;
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  @override
  void didUpdateWidget(MiniPlayer old) {
    super.didUpdateWidget(old);
    if (old.request.url != widget.request.url ||
        old.episodeIndex != widget.episodeIndex ||
        old.lineIndex != widget.lineIndex) {
      _open();
    }
  }

  Future<void> _open() async {
    final store = AppScope.of(context);
    await _sub?.cancel();
    final old = _engine;
    final id = store.settings.defaultEngine.isWired
        ? store.settings.defaultEngine
        : PlayerEngineId.mpv;
    final engine = createEngine(
      id,
      hardwareDecode: store.settings.hardwareDecode,
      kernel: kernelParamsFor(store.settings, id),
    );
    setState(() => _engine = engine);
    _sub = engine.changes.listen((_) {
      if (mounted) setState(() {});
    });
    if (old != null) {
      Future.delayed(const Duration(milliseconds: 300), old.dispose);
    }
    try {
      await engine.open(widget.request);
    } catch (e) {
      engine.error = '$e';
      if (mounted) setState(() {});
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _engine?.dispose();
    super.dispose();
  }

  void _toFullscreen() {
    final pos = _engine?.position ?? widget.request.startPosition;
    _engine?.pause();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          request: widget.request.copyWith(startPosition: pos),
          lines: widget.lines,
          lineIndex: widget.lineIndex,
          episodeIndex: widget.episodeIndex,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final engine = _engine;
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Container(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (engine != null) engine.buildView(context),
              if (engine?.buffering == true && engine?.error == null)
                const Center(child: AppLoading()),
              if (engine?.error != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      '小窗播放失败：${engine!.error}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ),
                ),
              Positioned(
                left: 10,
                bottom: 8,
                child: Text(
                  '${widget.request.title} ${widget.request.episodeName}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    shadows: [Shadow(color: Colors.black, blurRadius: 6)],
                  ),
                ),
              ),
              Positioned(
                right: 6,
                top: 6,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(
                        engine?.playing == true
                            ? Icons.pause_circle_filled
                            : Icons.play_circle_filled,
                        color: Colors.white,
                      ),
                      onPressed: () => engine?.playing == true
                          ? engine?.pause()
                          : engine?.play(),
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.fullscreen_rounded,
                        color: Colors.white,
                      ),
                      tooltip: '全屏播放',
                      onPressed: _toFullscreen,
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                      ),
                      tooltip: '关闭小窗',
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),
              if (engine != null && engine.duration > Duration.zero)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: LinearProgressIndicator(
                    value:
                        (engine.position.inMilliseconds /
                                engine.duration.inMilliseconds)
                            .clamp(0, 1),
                    minHeight: 3,
                    color: context.pal.accent,
                    backgroundColor: Colors.white24,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
