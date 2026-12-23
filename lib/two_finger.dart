/// 双指滑动换集检测（纯逻辑，可单测）。
/// 播放器用 Listener 把指针事件喂进来：两指同时按下后，
/// 两指平均纵向位移超过阈值触发一次换集（上滑下一集、下滑上一集），
/// 触发后需双指抬起才能再触发，防误触连跳。
library;

enum TwoFingerSwipe { next, previous }

class TwoFingerSwipeDetector {
  TwoFingerSwipeDetector({this.threshold = 70});

  /// 触发阈值（逻辑像素）。
  final double threshold;

  final _starts = <int, double>{}; // pointer -> 起始 y
  final _current = <int, double>{};
  bool _fired = false;

  int get pointerCount => _starts.length;

  /// 指针按下。返回 null（按下不触发）。
  TwoFingerSwipe? pointerDown(int pointer, double y) {
    _starts[pointer] = y;
    _current[pointer] = y;
    if (_starts.length < 2) _fired = false;
    return null;
  }

  /// 指针移动：双指平均位移超阈值时返回换集方向（只触发一次）。
  TwoFingerSwipe? pointerMove(int pointer, double y) {
    if (!_starts.containsKey(pointer)) return null;
    _current[pointer] = y;
    if (_starts.length != 2 || _fired) return null;
    var total = 0.0;
    for (final id in _starts.keys) {
      total += (_current[id] ?? _starts[id]!) - _starts[id]!;
    }
    final avg = total / 2;
    if (avg <= -threshold) {
      _fired = true;
      return TwoFingerSwipe.next; // 双指上滑 -> 下一集
    }
    if (avg >= threshold) {
      _fired = true;
      return TwoFingerSwipe.previous; // 双指下滑 -> 上一集
    }
    return null;
  }

  void pointerUp(int pointer) {
    _starts.remove(pointer);
    _current.remove(pointer);
    if (_starts.length < 2) _fired = false;
  }

  void reset() {
    _starts.clear();
    _current.clear();
    _fired = false;
  }
}
