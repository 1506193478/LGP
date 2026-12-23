/// 内核参数（缓冲时长 / 磁盘缓存 / 渲染器 / 播放日志）的真应用映射。
/// 设置里存的是中文选项字符串，这里纯函数解析成各内核能用的参数：
/// - MPV（media_kit/libmpv）：bufferSize + cache-secs/demuxer 属性、
///   cache-on-disk + cache-dir（超限打开前清理强制执行上限）、
///   渲染器 GPU/CPU 对应硬件加速渲染开/关、logLevel + 日志流。
/// - AVPlayer：缓冲时长对应 preferredForwardBufferDuration；
///   磁盘缓存/渲染器由系统托管，无对应开关，设置页明确标注。
/// - MDK/KSPlayer 未接通，参数只存不用（见 docs/kernels.md）。
library;

import 'store.dart';

class KernelParams {
  const KernelParams({
    this.bufferSeconds,
    this.diskCacheBytes,
    this.renderer = 'auto',
    this.logEnabled = false,
  });

  /// 缓冲时长（秒）；null = 自动（内核默认）。
  final int? bufferSeconds;

  /// 磁盘缓存上限（字节）；0 = 关；null = 自动（不设上限）。
  final int? diskCacheBytes;

  /// auto / gpu / cpu
  final String renderer;

  final bool logEnabled;

  bool get diskCacheOn => diskCacheBytes == null || diskCacheBytes! > 0;

  /// MPV demuxer 缓存字节数：按约 4 MiB/s 码率估算缓冲秒数，
  /// 自动时用 media_kit 默认 32 MiB。
  int get mpvBufferSizeBytes {
    final secs = bufferSeconds;
    if (secs == null) return 32 * 1024 * 1024;
    return (secs * 4 * 1024 * 1024).clamp(8 * 1024 * 1024, 256 * 1024 * 1024);
  }

  /// 打开媒体前要 setProperty 的 libmpv 属性（cacheDir 由引擎填实际路径）。
  Map<String, String> mpvProperties({String cacheDir = ''}) => {
    'cache': 'yes',
    if (bufferSeconds != null) ...{
      'cache-secs': '$bufferSeconds',
      'demuxer-readahead-secs': '$bufferSeconds',
      'demuxer-max-bytes': '$mpvBufferSizeBytes',
      'demuxer-max-back-bytes': '${mpvBufferSizeBytes ~/ 2}',
    },
    'cache-on-disk': diskCacheOn ? 'yes' : 'no',
    if (diskCacheOn && cacheDir.isNotEmpty) 'cache-dir': cacheDir,
  };

  /// 渲染器：CPU = 关硬件加速渲染（软件渲染路径），GPU/自动 = 开。
  bool get hardwareAcceleration => renderer != 'cpu';

  @override
  String toString() =>
      'KernelParams(buffer=${bufferSeconds ?? '自动'}s, '
      'disk=${diskCacheBytes ?? '自动'}, renderer=$renderer, log=$logEnabled)';
}

/// 从设置里解析某内核参数。选项字符串与设置页一致：
/// 缓冲 ['5 秒','10 秒','30 秒','自动']、磁盘 ['关','256 MB','1 GB','自动']、
/// 渲染器 ['自动','GPU','CPU']、日志 ['关','开']。
KernelParams kernelParamsFor(AppSettings settings, PlayerEngineId id) {
  final raw = settings.kernelSettings[id.name];
  final map = raw is Map
      ? raw.cast<String, dynamic>()
      : const <String, dynamic>{};
  return parseKernelParams(map);
}

KernelParams parseKernelParams(Map<String, dynamic> map) {
  final bufferLabel = '${map['buffer'] ?? '自动'}';
  final bufferSeconds = switch (bufferLabel) {
    '5 秒' => 5,
    '10 秒' => 10,
    '30 秒' => 30,
    _ => null,
  };
  final diskLabel = '${map['diskCache'] ?? '自动'}';
  final diskCacheBytes = switch (diskLabel) {
    '关' => 0,
    '256 MB' => 256 * 1024 * 1024,
    '1 GB' => 1024 * 1024 * 1024,
    _ => null,
  };
  final renderer = switch ('${map['renderer'] ?? '自动'}') {
    'GPU' => 'gpu',
    'CPU' => 'cpu',
    _ => 'auto',
  };
  return KernelParams(
    bufferSeconds: bufferSeconds,
    diskCacheBytes: diskCacheBytes,
    renderer: renderer,
    logEnabled: '${map['log'] ?? '关'}' == '开',
  );
}
