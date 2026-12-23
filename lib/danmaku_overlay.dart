/// 播放器弹幕渲染层（D 组）：
/// - 滚动（右→左）/ 顶部 / 底部三类轨道，分配时防重叠；
/// - 位置由播放进度推导：暂停即冻结、拖动进度即同步跳变；
/// - 开关 / 透明度 / 字号由设置真生效（播放器面板可调并持久化）。
/// 轨道分配是纯逻辑，可单测。
library;

import 'package:flutter/material.dart';

import 'danmaku.dart';

/// 估算弹幕文字宽度（CJK 约 1em，ASCII 约 0.55em）。
double estimateDanmakuWidth(String text, double fontSize) {
  var w = 0.0;
  for (final rune in text.runes) {
    w += rune > 0x2E7F ? fontSize : fontSize * 0.55;
  }
  return w;
}

/// 一条已分配轨道的弹幕。
class PlacedDanmaku {
  const PlacedDanmaku(this.comment, this.lane, this.width);
  final DanmakuComment comment;
  final int lane;
  final double width;
}

/// 轨道分配器：同一轨道内滚动弹幕不追尾重叠，顶部/底部同时段不叠。
class DanmakuLaneAllocator {
  DanmakuLaneAllocator({
    required this.viewWidth,
    required this.fontSize,
    this.scrollDurationSec = 8,
    this.fixedDurationSec = 4,
    this.maxScrollLanes = 12,
    this.maxFixedLanes = 6,
  });

  final double viewWidth;
  final double fontSize;

  /// 滚动弹幕横穿屏幕时长（秒）。
  final double scrollDurationSec;

  /// 顶部/底部停留时长（秒）。
  final double fixedDurationSec;
  final int maxScrollLanes;
  final int maxFixedLanes;

  /// 滚动速度（px/s）：(屏宽+文宽)/时长，因文宽而异。
  double speedFor(double textWidth) =>
      (viewWidth + textWidth) / scrollDurationSec;

  /// 分配全部弹幕轨道；放不下的（轨道全满）丢弃，避免糊成一团。
  List<PlacedDanmaku> allocate(List<DanmakuComment> comments) {
    final sorted = [...comments]
      ..sort((a, b) => a.timeSec.compareTo(b.timeSec));
    // 每条滚动轨道最后一条的 (开始时间, 文宽)。
    final scrollLanes = <(double, double)>[];
    final topLanes = <double>[]; // 每轨最后一条结束时间
    final bottomLanes = <double>[];
    final out = <PlacedDanmaku>[];

    bool scrollLaneFree((double, double) last, double start, double width) {
      final (lastStart, lastWidth) = last;
      // 前一条尾部完全进入屏幕的时刻。
      final enteredAt = lastStart + lastWidth / speedFor(lastWidth);
      if (start < enteredAt) return false;
      // 追尾检查：后一条更快时，须保证前一条离场前不被追上。
      final lastExit = lastStart + scrollDurationSec;
      final mySpeed = speedFor(width);
      final lastSpeed = speedFor(lastWidth);
      if (mySpeed > lastSpeed) {
        // 前一条尾部位置 x(t)=W-(t-lastStart)*lastSpeed-lastWidth；
        // 后一条头部 x(t)=W-(t-start)*mySpeed。要求头部 >= 尾部+间隔，
        // 最紧时刻是前一条离场时。
        final gapAtExit =
            (viewWidth - (lastExit - start) * mySpeed) - (-lastWidth);
        if (gapAtExit < 12) return false;
      }
      return true;
    }

    for (final c in sorted) {
      final width = estimateDanmakuWidth(c.text, fontSize);
      switch (c.kind) {
        case DanmakuKind.top:
        case DanmakuKind.bottom:
          final lanes = c.kind == DanmakuKind.top ? topLanes : bottomLanes;
          var lane = -1;
          for (var i = 0; i < lanes.length; i++) {
            if (c.timeSec >= lanes[i]) {
              lane = i;
              break;
            }
          }
          if (lane < 0 && lanes.length < maxFixedLanes) {
            lanes.add(0);
            lane = lanes.length - 1;
          }
          if (lane < 0) continue; // 轨道全满，丢弃防重叠
          lanes[lane] = c.timeSec + fixedDurationSec;
          out.add(PlacedDanmaku(c, lane, width));
        case DanmakuKind.scroll:
        case DanmakuKind.reverse:
        case DanmakuKind.other:
          // 高级/代码弹幕按滚动渲染（不执行代码，防注入）。
          var lane = -1;
          for (var i = 0; i < scrollLanes.length; i++) {
            if (scrollLaneFree(scrollLanes[i], c.timeSec, width)) {
              lane = i;
              break;
            }
          }
          if (lane < 0 && scrollLanes.length < maxScrollLanes) {
            scrollLanes.add((-1e9, 0));
            lane = scrollLanes.length - 1;
          }
          if (lane < 0) continue;
          scrollLanes[lane] = (c.timeSec, width);
          out.add(PlacedDanmaku(c, lane, width));
      }
    }
    return out;
  }
}

/// 弹幕覆盖层。position 变化即重绘；暂停时 position 不变，弹幕冻结。
class DanmakuOverlay extends StatefulWidget {
  const DanmakuOverlay({
    super.key,
    required this.comments,
    required this.position,
    required this.opacity,
    required this.fontSize,
  });

  final List<DanmakuComment> comments;
  final Duration position;

  /// 0-1。
  final double opacity;
  final double fontSize;

  @override
  State<DanmakuOverlay> createState() => _DanmakuOverlayState();
}

class _DanmakuOverlayState extends State<DanmakuOverlay> {
  List<PlacedDanmaku>? _placedCache;
  Object? _cacheKey;

  @override
  Widget build(BuildContext context) {
    final comments = widget.comments;
    final opacity = widget.opacity;
    final fontSize = widget.fontSize;
    final position = widget.position;
    if (comments.isEmpty || opacity <= 0) return const SizedBox.shrink();
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final h = constraints.maxHeight;
          if (w <= 0 || h <= 0) return const SizedBox.shrink();
          final laneHeight = fontSize * 1.35;
          final maxLanes = ((h * 0.72) / laneHeight).floor().clamp(1, 16);
          final allocator = DanmakuLaneAllocator(
            viewWidth: w,
            fontSize: fontSize,
            maxScrollLanes: maxLanes,
            maxFixedLanes: (maxLanes ~/ 2).clamp(1, 8),
          );
          // 轨道分配只在弹幕集/尺寸/字号变化时重算，进度推进只重定位。
          final key = (identityHashCode(comments), w.round(), fontSize);
          if (_cacheKey != key || _placedCache == null) {
            _cacheKey = key;
            _placedCache = allocator.allocate(comments);
          }
          final placed = _placedCache!;
          final now = position.inMilliseconds / 1000.0;
          final children = <Widget>[];
          for (final p in placed) {
            final c = p.comment;
            final age = now - c.timeSec;
            double? x;
            double y;
            switch (c.kind) {
              case DanmakuKind.top:
                if (age < 0 || age > allocator.fixedDurationSec) continue;
                x = (w - p.width) / 2;
                y = 8 + p.lane * laneHeight;
              case DanmakuKind.bottom:
                if (age < 0 || age > allocator.fixedDurationSec) continue;
                x = (w - p.width) / 2;
                y = h - 8 - (p.lane + 1) * laneHeight;
              case DanmakuKind.scroll:
              case DanmakuKind.reverse:
              case DanmakuKind.other:
                if (age < 0 || age > allocator.scrollDurationSec) continue;
                final speed = allocator.speedFor(p.width);
                x = c.kind == DanmakuKind.reverse
                    ? -p.width + age * speed
                    : w - age * speed;
                y = 8 + p.lane * laneHeight;
            }
            children.add(
              Positioned(
                left: x,
                top: y,
                child: Text(
                  c.text,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: fontSize,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF000000 | c.colorRgb)
                        .withValues(alpha: opacity.clamp(0, 1)),
                    shadows: [
                      Shadow(
                        color: Colors.black.withValues(
                          alpha: 0.85 * opacity.clamp(0, 1),
                        ),
                        blurRadius: 3,
                        offset: const Offset(1, 1),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          return Stack(children: children);
        },
      ),
    );
  }
}
