/// 自适应颜色：从海报图取主色调首页配色（纯 Dart 像素采样，可单测）。
/// 首页轮播切到哪张海报，就用哪张的主色作强调色（胶囊/按钮/选中态）；
/// 取色失败（无网/图坏）保留用户选的强调色，不假装。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// 当前自适应强调色（ARGB）；null = 未取到色，用设置里的强调色。
/// glass.dart 的 Palette 在自适应开关开启时读取它。
final ValueNotifier<int?> adaptiveAccent = ValueNotifier<int?>(null);

/// 从 RGBA 像素里取主色：量化分桶（每通道 4 bit）统计，
/// 跳过近黑/近白/低饱和像素（海报黑边白字不该主导配色），
/// 返回桶内平均色的 ARGB；没有合格像素返回 null。
int? dominantColorFromRgba(
  Uint8List rgba,
  int width,
  int height, {
  int step = 2,
}) {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return null;
  }
  // bucket -> [count, rSum, gSum, bSum]
  final buckets = <int, List<int>>{};
  for (var y = 0; y < height; y += step) {
    for (var x = 0; x < width; x += step) {
      final i = (y * width + x) * 4;
      final r = rgba[i], g = rgba[i + 1], b = rgba[i + 2], a = rgba[i + 3];
      if (a < 200) continue;
      final maxC = [r, g, b].reduce((m, v) => v > m ? v : m);
      final minC = [r, g, b].reduce((m, v) => v < m ? v : m);
      if (maxC < 36 || minC > 232) continue; // 近黑 / 近白
      if (maxC - minC < 28) continue; // 低饱和灰
      final key = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
      final bucket = buckets.putIfAbsent(key, () => [0, 0, 0, 0]);
      bucket[0]++;
      bucket[1] += r;
      bucket[2] += g;
      bucket[3] += b;
    }
  }
  if (buckets.isEmpty) return null;
  var best = buckets.values.first;
  for (final bucket in buckets.values) {
    if (bucket[0] > best[0]) best = bucket;
  }
  final r = best[1] ~/ best[0];
  final g = best[2] ~/ best[0];
  final b = best[3] ~/ best[0];
  return 0xFF000000 | (r << 16) | (g << 8) | b;
}

/// 把主色调成可用的强调色：饱和度不足时拉高，亮度钳在可读区间，
/// 保证胶囊/按钮上的白字与选中态看得清。纯函数，可单测。
int accentFromDominant(int argb) {
  final r = (argb >> 16) & 0xFF;
  final g = (argb >> 8) & 0xFF;
  final b = argb & 0xFF;
  final hsl = _rgbToHsl(r, g, b);
  final s = hsl.$2.clamp(0.45, 0.85);
  final l = hsl.$3.clamp(0.42, 0.62);
  final (nr, ng, nb) = _hslToRgb(hsl.$1, s, l);
  return 0xFF000000 | (nr << 16) | (ng << 8) | nb;
}

(double, double, double) _rgbToHsl(int r, int g, int b) {
  final rf = r / 255, gf = g / 255, bf = b / 255;
  final maxC = [rf, gf, bf].reduce((m, v) => v > m ? v : m);
  final minC = [rf, gf, bf].reduce((m, v) => v < m ? v : m);
  final l = (maxC + minC) / 2;
  if (maxC == minC) return (0, 0, l);
  final d = maxC - minC;
  final s = l > 0.5 ? d / (2 - maxC - minC) : d / (maxC + minC);
  double h;
  if (maxC == rf) {
    h = ((gf - bf) / d) % 6;
  } else if (maxC == gf) {
    h = (bf - rf) / d + 2;
  } else {
    h = (rf - gf) / d + 4;
  }
  return (h * 60 % 360, s, l);
}

(int, int, int) _hslToRgb(double h, double s, double l) {
  final c = (1 - (2 * l - 1).abs()) * s;
  final x = c * (1 - ((h / 60) % 2 - 1).abs());
  final m = l - c / 2;
  final (rf, gf, bf) = switch (h) {
    < 60 => (c, x, 0.0),
    < 120 => (x, c, 0.0),
    < 180 => (0.0, c, x),
    < 240 => (0.0, x, c),
    < 300 => (x, 0.0, c),
    _ => (c, 0.0, x),
  };
  return (
    ((rf + m) * 255).round().clamp(0, 255),
    ((gf + m) * 255).round().clamp(0, 255),
    ((bf + m) * 255).round().clamp(0, 255),
  );
}

final _cache = <String, int?>{};

/// 拉海报图（缩到 48px 解码）取主色并写入 [adaptiveAccent]。
/// 同一 URL 只算一次；失败保持原值。返回是否取到色。
Future<bool> updateAdaptiveColorFromPoster(
  String url, {
  Map<String, String> headers = const {},
  http.Client? httpClient,
}) async {
  if (url.isEmpty || !url.startsWith('http')) return false;
  if (_cache.containsKey(url)) {
    final cached = _cache[url];
    if (cached != null) adaptiveAccent.value = cached;
    return cached != null;
  }
  try {
    final client = httpClient ?? http.Client();
    final resp = await client
        .get(Uri.parse(url), headers: headers.isEmpty ? null : headers)
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
      _cache[url] = null;
      return false;
    }
    final codec = await ui.instantiateImageCodec(
      resp.bodyBytes,
      targetWidth: 48,
    );
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final dominant = data == null
        ? null
        : dominantColorFromRgba(
            data.buffer.asUint8List(),
            image.width,
            image.height,
          );
    image.dispose();
    final accent = dominant == null ? null : accentFromDominant(dominant);
    _cache[url] = accent;
    if (accent != null) adaptiveAccent.value = accent;
    return accent != null;
  } catch (_) {
    _cache[url] = null;
    return false;
  }
}
