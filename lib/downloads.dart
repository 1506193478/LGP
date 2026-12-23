/// 下载缓存 + 短剧预载（D 组）：
/// - 直链文件下载：http 流式、Range 断点续传、暂停/继续/删除；
/// - m3u8 下载：拉播放列表（主列表选最高码率）+ 分片顺序下载合并为
///   .ts 文件离线播；加密分片（EXT-X-KEY 非 NONE）明确报错不假装；
/// - 下载列表持久化、离线播放产出 PlayRequest、缓存大小统计与真清理；
/// - 短剧预载：当前集时长 < 预载上限时预读下一集前段分片到缓存，
///   生成「本地分片 + 远端其余分片」的混合 m3u8，下一集真从本地起播。
/// 状态机纯逻辑 + mock http 可单测。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'play_request.dart';

enum DownloadStatus { queued, downloading, paused, completed, failed }

class DownloadTask {
  DownloadTask({
    required this.id,
    required this.url,
    required this.title,
    this.episodeName = '',
    this.headers = const {},
    this.isHls = false,
    this.status = DownloadStatus.queued,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.segmentsDone = 0,
    this.segmentsTotal = 0,
    this.fileName = '',
    this.error = '',
    this.poster = '',
    this.sourceId = '',
    this.vodId = '',
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  final String id;
  final String url;
  String title;
  String episodeName;
  final Map<String, String> headers;
  final bool isHls;
  DownloadStatus status;
  int downloadedBytes;
  int totalBytes;
  int segmentsDone;
  int segmentsTotal;

  /// 下载目录内文件名（.part 为未完成）。
  String fileName;
  String error;
  String poster;
  String sourceId;
  String vodId;
  final DateTime createdAt;

  double get progress {
    if (status == DownloadStatus.completed) return 1;
    if (isHls && segmentsTotal > 0) return segmentsDone / segmentsTotal;
    if (totalBytes > 0) return (downloadedBytes / totalBytes).clamp(0, 1);
    return 0;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'url': url,
    'title': title,
    'episodeName': episodeName,
    // 请求头可能含 Authorization/Cookie，不落盘；续传时用原头（内存）
    // 或无头重试，服务端拒绝会明确报错。
    'isHls': isHls,
    'status': status.name,
    'downloadedBytes': downloadedBytes,
    'totalBytes': totalBytes,
    'segmentsDone': segmentsDone,
    'segmentsTotal': segmentsTotal,
    'fileName': fileName,
    'error': error,
    'poster': poster,
    'sourceId': sourceId,
    'vodId': vodId,
    'createdAt': createdAt.toIso8601String(),
  };

  factory DownloadTask.fromJson(Map<String, dynamic> j) => DownloadTask(
    id: '${j['id'] ?? ''}',
    url: '${j['url'] ?? ''}',
    title: '${j['title'] ?? ''}',
    episodeName: '${j['episodeName'] ?? ''}',
    isHls: j['isHls'] == true,
    status: switch ('${j['status']}') {
      'completed' => DownloadStatus.completed,
      'failed' => DownloadStatus.failed,
      // 上次退出时正在下载的，恢复为暂停待续传。
      _ => DownloadStatus.paused,
    },
    downloadedBytes: ((j['downloadedBytes'] ?? 0) as num).toInt(),
    totalBytes: ((j['totalBytes'] ?? 0) as num).toInt(),
    segmentsDone: ((j['segmentsDone'] ?? 0) as num).toInt(),
    segmentsTotal: ((j['segmentsTotal'] ?? 0) as num).toInt(),
    fileName: '${j['fileName'] ?? ''}',
    error: '${j['error'] ?? ''}',
    poster: '${j['poster'] ?? ''}',
    sourceId: '${j['sourceId'] ?? ''}',
    vodId: '${j['vodId'] ?? ''}',
    createdAt: DateTime.tryParse('${j['createdAt'] ?? ''}'),
  );
}

/// HLS 播放列表解析结果。
class HlsPlaylist {
  const HlsPlaylist({
    required this.segments,
    required this.segmentDurations,
    this.initSegment,
    this.encrypted = false,
    this.encryptionMethod = '',
    this.isMaster = false,
    this.variantUrl = '',
  });

  /// 分片绝对 URL（顺序即播放顺序）。
  final List<String> segments;
  final List<double> segmentDurations;

  /// EXT-X-MAP 初始化分片（fMP4），下载时拼在最前。
  final String? initSegment;
  final bool encrypted;
  final String encryptionMethod;
  final bool isMaster;

  /// 主列表选中的最高码率子列表 URL。
  final String variantUrl;

  double get totalDuration => segmentDurations.fold(0, (a, b) => a + b);
}

/// 解析 m3u8：主列表选 BANDWIDTH 最高的子列表；媒体列表收分片，
/// 识别 EXT-X-KEY 加密与 EXT-X-MAP。相对地址按 [baseUrl] 解析。
HlsPlaylist parseHlsPlaylist(String text, {required String baseUrl}) {
  final lines = text.split('\n').map((e) => e.trim()).toList();
  String resolve(String ref) => Uri.parse(baseUrl).resolve(ref).toString();

  if (lines.any((l) => l.startsWith('#EXT-X-STREAM-INF'))) {
    var bestBandwidth = -1;
    var bestUrl = '';
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
      final bw =
          int.tryParse(
            RegExp(r'BANDWIDTH=(\d+)').firstMatch(lines[i])?.group(1) ?? '',
          ) ??
          0;
      // 下一行非空非 # 即子列表地址。
      for (var j = i + 1; j < lines.length; j++) {
        if (lines[j].isEmpty) continue;
        if (!lines[j].startsWith('#') && bw >= bestBandwidth) {
          bestBandwidth = bw;
          bestUrl = resolve(lines[j]);
        }
        break;
      }
    }
    return HlsPlaylist(
      segments: const [],
      segmentDurations: const [],
      isMaster: true,
      variantUrl: bestUrl,
    );
  }

  final segments = <String>[];
  final durations = <double>[];
  String? initSegment;
  var encrypted = false;
  var method = '';
  var pendingDuration = 0.0;
  for (final line in lines) {
    if (line.startsWith('#EXT-X-KEY')) {
      final m = RegExp(r'METHOD=([^,]+)').firstMatch(line)?.group(1) ?? '';
      if (m.isNotEmpty && m != 'NONE') {
        encrypted = true;
        method = m;
      }
    } else if (line.startsWith('#EXT-X-MAP')) {
      final uri = RegExp(r'URI="([^"]*)"').firstMatch(line)?.group(1);
      if (uri != null && uri.isNotEmpty) initSegment = resolve(uri);
    } else if (line.startsWith('#EXTINF')) {
      pendingDuration =
          double.tryParse(
            RegExp(r'#EXTINF:([\d.]+)').firstMatch(line)?.group(1) ?? '',
          ) ??
          0;
    } else if (line.isNotEmpty && !line.startsWith('#')) {
      segments.add(resolve(line));
      durations.add(pendingDuration);
      pendingDuration = 0;
    }
  }
  return HlsPlaylist(
    segments: segments,
    segmentDurations: durations,
    initSegment: initSegment,
    encrypted: encrypted,
    encryptionMethod: method,
  );
}

String _safeFileName(String title, String episode, String ext) {
  final base = '$title $episode'.trim().replaceAll(
    RegExp(r'[\\/:*?"<>|\s]+'),
    '_',
  );
  final trimmed = base.length > 60 ? base.substring(0, 60) : base;
  return '${trimmed.isEmpty ? 'video' : trimmed}$ext';
}

String _extOf(String url, {required bool isHls}) {
  if (isHls) return '.ts';
  final path = Uri.tryParse(url)?.path ?? '';
  final dot = path.lastIndexOf('.');
  if (dot >= 0) {
    final ext = path.substring(dot).toLowerCase();
    if (RegExp(r'^\.[a-z0-9]{2,5}$').hasMatch(ext)) return ext;
  }
  return '.mp4';
}

class DownloadManager extends ChangeNotifier {
  DownloadManager({this._baseDir, http.Client? httpClient})
    : _client = httpClient ?? http.Client();

  static final DownloadManager instance = DownloadManager();

  Directory? _baseDir;
  final http.Client _client;
  final List<DownloadTask> tasks = [];
  final Map<String, StreamSubscription<List<int>>> _subs = {};
  final Map<String, IOSink> _sinks = {};
  final Map<String, Completer<void>> _completers = {};
  final Set<String> _pauseRequested = {};
  bool _loaded = false;

  Future<Directory> _root() async {
    _baseDir ??= await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(_baseDir!.path, 'downloads'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> preloadDir() async {
    _baseDir ??= await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(_baseDir!.path, 'preload_cache'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final root = await _root();
      final file = File(p.join(root.path, 'downloads.json'));
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is List) {
          tasks.addAll([
            for (final e in decoded)
              if (e is Map) DownloadTask.fromJson(e.cast<String, dynamic>()),
          ]);
        }
      }
      // 校准已下载字节（以 .part 实际大小为准）。
      for (final t in tasks) {
        if (t.status != DownloadStatus.completed) {
          final part = File(p.join(root.path, '${t.fileName}.part'));
          if (await part.exists()) t.downloadedBytes = await part.length();
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _persist() async {
    try {
      final root = await _root();
      await File(p.join(root.path, 'downloads.json'))
          .writeAsString(jsonEncode(tasks.map((e) => e.toJson()).toList()));
    } catch (_) {}
    notifyListeners();
  }

  /// 新建下载任务并开始。重复 URL 的未完成任务直接返回已有任务。
  Future<DownloadTask> addDownload({
    required String url,
    required String title,
    String episodeName = '',
    Map<String, String> headers = const {},
    String poster = '',
    String sourceId = '',
    String vodId = '',
  }) async {
    await ensureLoaded();
    for (final t in tasks) {
      if (t.url == url && t.status != DownloadStatus.failed) return t;
    }
    final isHls = detectStreamKind(url) == StreamKind.hls;
    final id = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final task = DownloadTask(
      id: id,
      url: url,
      title: title,
      episodeName: episodeName,
      headers: headers,
      isHls: isHls,
      poster: poster,
      sourceId: sourceId,
      vodId: vodId,
      fileName:
          '${id}_${_safeFileName(title, episodeName, _extOf(url, isHls: isHls))}',
    );
    tasks.insert(0, task);
    await _persist();
    unawaited(_run(task));
    return task;
  }

  Future<void> _run(DownloadTask task) async {
    if (task.status == DownloadStatus.downloading) return;
    _pauseRequested.remove(task.id);
    task.status = DownloadStatus.downloading;
    task.error = '';
    notifyListeners();
    try {
      if (task.isHls) {
        await _downloadHls(task);
      } else {
        await _downloadDirect(task);
      }
      if (_pauseRequested.contains(task.id)) {
        task.status = DownloadStatus.paused;
      } else if (task.status == DownloadStatus.downloading) {
        // _download* 内部完成时会置 completed；到这里仍 downloading
        // 说明被暂停中断。
        task.status = DownloadStatus.paused;
      }
    } catch (e) {
      if (_pauseRequested.contains(task.id)) {
        task.status = DownloadStatus.paused;
      } else {
        task.status = DownloadStatus.failed;
        task.error = '$e';
      }
    }
    await _persist();
  }

  /// 直链：Range 续传。服务器不支持 Range（回 200）则从头写；
  /// 416 表示已下完。
  Future<void> _downloadDirect(DownloadTask task) async {
    final root = await _root();
    final part = File(p.join(root.path, '${task.fileName}.part'));
    var have = await part.exists() ? await part.length() : 0;
    task.downloadedBytes = have;

    final request = http.Request('GET', Uri.parse(task.url));
    request.headers.addAll(task.headers);
    if (have > 0) request.headers['Range'] = 'bytes=$have-';
    final resp = await _client
        .send(request)
        .timeout(const Duration(seconds: 30));
    if (resp.statusCode == 416 && have > 0) {
      await _finishFile(task, part);
      return;
    }
    if (resp.statusCode >= 400) {
      throw HttpException('下载失败 HTTP ${resp.statusCode}');
    }
    final append = have > 0 && resp.statusCode == 206;
    if (!append) {
      have = 0;
      task.downloadedBytes = 0;
    }
    final contentLength = resp.contentLength ?? 0;
    task.totalBytes = contentLength > 0 ? have + contentLength : 0;

    final sink = part.openWrite(
      mode: append ? FileMode.append : FileMode.write,
    );
    _sinks[task.id] = sink;
    final completer = Completer<void>();
    _completers[task.id] = completer;
    var lastNotify = DateTime.now();
    _subs[task.id] = resp.stream.listen(
      (chunk) {
        sink.add(chunk);
        task.downloadedBytes += chunk.length;
        if (DateTime.now().difference(lastNotify).inMilliseconds > 400) {
          lastNotify = DateTime.now();
          notifyListeners();
        }
      },
      onError: (Object e) {
        if (!completer.isCompleted) completer.completeError(e);
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete();
      },
      cancelOnError: true,
    );
    try {
      await completer.future;
    } finally {
      _completers.remove(task.id);
      await _subs.remove(task.id)?.cancel();
      await sink.flush();
      await sink.close();
      _sinks.remove(task.id);
    }
    if (_pauseRequested.contains(task.id)) return;
    if (task.totalBytes > 0 && task.downloadedBytes < task.totalBytes) {
      throw const HttpException('连接中断，下载不完整，可继续续传');
    }
    await _finishFile(task, part);
  }

  /// m3u8：分片顺序下载追加合并为单个 .ts；按已完成分片数续传
  /// （.part 里是前 segmentsDone 个分片的拼接）。
  Future<void> _downloadHls(DownloadTask task) async {
    final root = await _root();
    final part = File(p.join(root.path, '${task.fileName}.part'));
    final playlist = await _fetchPlaylist(task.url, task.headers);
    if (playlist.encrypted) {
      throw HttpException(
        '这个 m3u8 的分片是加密的（${playlist.encryptionMethod}），不支持离线下载，请在线播放',
      );
    }
    if (playlist.segments.isEmpty) {
      throw const HttpException('m3u8 里没有可下载的分片（可能是直播流）');
    }
    task.segmentsTotal = playlist.segments.length;
    if (!await part.exists()) {
      task.segmentsDone = 0;
      task.downloadedBytes = 0;
    }
    final sink = part.openWrite(
      mode: task.segmentsDone > 0 ? FileMode.append : FileMode.write,
    );
    _sinks[task.id] = sink;
    try {
      if (task.segmentsDone == 0 && playlist.initSegment != null) {
        final bytes = await _fetchBytes(playlist.initSegment!, task.headers);
        sink.add(bytes);
        task.downloadedBytes += bytes.length;
      }
      for (var i = task.segmentsDone; i < playlist.segments.length; i++) {
        if (_pauseRequested.contains(task.id)) return;
        final bytes = await _fetchBytes(playlist.segments[i], task.headers);
        sink.add(bytes);
        task.downloadedBytes += bytes.length;
        task.segmentsDone = i + 1;
        notifyListeners();
        if (i % 10 == 9) await _persist();
      }
    } finally {
      await sink.flush();
      await sink.close();
      _sinks.remove(task.id);
    }
    if (_pauseRequested.contains(task.id)) return;
    await _finishFile(task, part);
  }

  Future<HlsPlaylist> _fetchPlaylist(
    String url,
    Map<String, String> headers,
  ) async {
    var current = url;
    for (var hop = 0; hop < 3; hop++) {
      final resp = await _client
          .get(Uri.parse(current), headers: headers)
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode >= 400) {
        throw HttpException('拉取 m3u8 失败 HTTP ${resp.statusCode}');
      }
      final playlist = parseHlsPlaylist(
        utf8.decode(resp.bodyBytes, allowMalformed: true),
        baseUrl: current,
      );
      if (!playlist.isMaster) return playlist;
      if (playlist.variantUrl.isEmpty) {
        throw const HttpException('m3u8 主列表里没有可用子列表');
      }
      current = playlist.variantUrl;
    }
    throw const HttpException('m3u8 嵌套层级太深');
  }

  Future<List<int>> _fetchBytes(String url, Map<String, String> headers) async {
    final resp = await _client
        .get(Uri.parse(url), headers: headers)
        .timeout(const Duration(seconds: 30));
    if (resp.statusCode >= 400) {
      throw HttpException('分片下载失败 HTTP ${resp.statusCode}');
    }
    return resp.bodyBytes;
  }

  Future<void> _finishFile(DownloadTask task, File part) async {
    final root = await _root();
    final target = File(p.join(root.path, task.fileName));
    if (await target.exists()) await target.delete();
    await part.rename(target.path);
    task.downloadedBytes = await target.length();
    task.totalBytes = task.downloadedBytes;
    task.status = DownloadStatus.completed;
    task.error = '';
  }

  Future<void> pause(DownloadTask task) async {
    _pauseRequested.add(task.id);
    await _subs[task.id]?.cancel();
    // 唤醒直链下载的等待，_run finally 关 sink 并置 paused 落盘。
    final completer = _completers[task.id];
    if (completer != null && !completer.isCompleted) completer.complete();
    task.status = DownloadStatus.paused;
    await _persist();
  }

  Future<void> resume(DownloadTask task) async {
    if (task.status == DownloadStatus.completed) return;
    unawaited(_run(task));
  }

  /// 删除任务并真删文件（.part 与成品）。
  Future<void> delete(DownloadTask task) async {
    _pauseRequested.add(task.id);
    await _subs[task.id]?.cancel();
    final completer = _completers[task.id];
    if (completer != null && !completer.isCompleted) completer.complete();
    tasks.remove(task);
    final root = await _root();
    for (final name in [task.fileName, '${task.fileName}.part']) {
      final f = File(p.join(root.path, name));
      if (await f.exists()) await f.delete();
    }
    await _persist();
  }

  /// 离线播放请求（未完成返回 null）。
  Future<PlayRequest?> offlineRequest(DownloadTask task) async {
    if (task.status != DownloadStatus.completed) return null;
    final root = await _root();
    final file = File(p.join(root.path, task.fileName));
    if (!await file.exists()) return null;
    return PlayRequest.direct(
      file.path,
      title: task.title,
      episodeName: task.episodeName,
      sourceId: task.sourceId,
      vodId: task.vodId,
      poster: task.poster,
    );
  }

  /// 下载缓存总大小（成品 + .part，不含预载）。
  Future<int> downloadsSize() async {
    final root = await _root();
    var total = 0;
    await for (final e in root.list()) {
      if (e is File && p.basename(e.path) != 'downloads.json') {
        total += await e.length();
      }
    }
    return total;
  }

  /// 清理全部下载（真删文件 + 清任务列表）。
  Future<void> clearDownloads() async {
    for (final t in [...tasks]) {
      await delete(t);
    }
  }

  // ---------------- 短剧预载 ----------------

  /// 预载索引：episodeUrl → 混合 m3u8 本地路径。
  final Map<String, String> _preloadIndex = {};
  bool _preloadIndexLoaded = false;

  Future<void> _loadPreloadIndex() async {
    if (_preloadIndexLoaded) return;
    _preloadIndexLoaded = true;
    try {
      final dir = await preloadDir();
      final file = File(p.join(dir.path, 'preload_index.json'));
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          _preloadIndex.addAll(decoded.map((k, v) => MapEntry('$k', '$v')));
        }
      }
    } catch (_) {}
  }

  Future<void> _savePreloadIndex() async {
    final dir = await preloadDir();
    await File(p.join(dir.path, 'preload_index.json'))
        .writeAsString(jsonEncode(_preloadIndex));
  }

  /// 已预载的下一集混合播放列表路径（没有返回 null）。
  Future<String?> preloadedPlaylistFor(String episodeUrl) async {
    await _loadPreloadIndex();
    final path = _preloadIndex[episodeUrl];
    if (path == null) return null;
    if (!await File(path).exists()) {
      _preloadIndex.remove(episodeUrl);
      return null;
    }
    return path;
  }

  /// 预读下一集前段：仅 HLS。下载前 [maxSeconds] 秒（且不超
  /// [maxBytes]）分片到预载缓存，生成混合 m3u8（本地分片在前，
  /// 其余分片保留远端绝对地址），返回本地播放列表路径。
  /// 非 HLS / 加密 / 失败返回 null 并记录原因到 [lastPreloadError]。
  String lastPreloadError = '';

  Future<String?> preloadNextEpisode({
    required String episodeUrl,
    Map<String, String> headers = const {},
    required int maxSeconds,
    int maxBytes = 48 * 1024 * 1024,
  }) async {
    await _loadPreloadIndex();
    final existing = await preloadedPlaylistFor(episodeUrl);
    if (existing != null) return existing;
    if (detectStreamKind(episodeUrl) != StreamKind.hls) {
      lastPreloadError = '下一集不是 HLS 流，预载只支持 m3u8 前段分片';
      return null;
    }
    try {
      final playlist = await _fetchPlaylist(episodeUrl, headers);
      if (playlist.encrypted) {
        lastPreloadError = '下一集分片加密（${playlist.encryptionMethod}），不预载';
        return null;
      }
      if (playlist.segments.isEmpty) {
        lastPreloadError = '下一集 m3u8 没有分片';
        return null;
      }
      final dir = await preloadDir();
      final key = episodeUrl.hashCode.abs().toRadixString(36);
      final segDir = Directory(p.join(dir.path, 'seg_$key'));
      if (!await segDir.exists()) await segDir.create(recursive: true);

      var seconds = 0.0;
      var bytes = 0;
      var localCount = 0;
      final localNames = <String>[];
      if (playlist.initSegment != null) {
        final data = await _fetchBytes(playlist.initSegment!, headers);
        await File(p.join(segDir.path, 'init.mp4')).writeAsBytes(data);
        bytes += data.length;
      }
      for (var i = 0; i < playlist.segments.length; i++) {
        if (seconds >= maxSeconds || bytes >= maxBytes) break;
        final data = await _fetchBytes(playlist.segments[i], headers);
        final name = 'seg_$i.ts';
        await File(p.join(segDir.path, name)).writeAsBytes(data);
        localNames.add(name);
        bytes += data.length;
        seconds += playlist.segmentDurations[i];
        localCount++;
      }
      if (localCount == 0) {
        lastPreloadError = '预载没有下到任何分片';
        return null;
      }
      // 混合播放列表：本地分片用绝对路径，其余远端地址；
      // 不带 ENDLIST 的直播式列表会让播放器等后续分片，
      // 这里是点播全集，必须带 ENDLIST 且分片齐全。
      final buf = StringBuffer()
        ..writeln('#EXTM3U')
        ..writeln('#EXT-X-VERSION:3')
        ..writeln(
          '#EXT-X-TARGETDURATION:${playlist.segmentDurations.fold<double>(0, (a, b) => a > b ? a : b).ceil()}',
        )
        ..writeln('#EXT-X-MEDIA-SEQUENCE:0');
      if (playlist.initSegment != null) {
        buf.writeln('#EXT-X-MAP:URI="${p.join(segDir.path, 'init.mp4')}"');
      }
      for (var i = 0; i < playlist.segments.length; i++) {
        buf.writeln(
          '#EXTINF:${playlist.segmentDurations[i].toStringAsFixed(3)},',
        );
        buf.writeln(
          i < localCount
              ? p.join(segDir.path, localNames[i])
              : playlist.segments[i],
        );
      }
      buf.writeln('#EXT-X-ENDLIST');
      final playlistFile = File(p.join(dir.path, 'preload_$key.m3u8'));
      await playlistFile.writeAsString(buf.toString());
      _preloadIndex[episodeUrl] = playlistFile.path;
      await _savePreloadIndex();
      lastPreloadError = '';
      notifyListeners();
      return playlistFile.path;
    } catch (e) {
      lastPreloadError = '预载失败：$e';
      return null;
    }
  }

  /// 预载缓存大小（真统计文件）。
  Future<int> preloadCacheSize() async {
    final dir = await preloadDir();
    var total = 0;
    await for (final e in dir.list(recursive: true)) {
      if (e is File) total += await e.length();
    }
    return total;
  }

  /// 清理预载缓存（真删目录内容 + 索引）。
  Future<void> clearPreloadCache() async {
    final dir = await preloadDir();
    await for (final e in dir.list()) {
      await e.delete(recursive: true);
    }
    _preloadIndex.clear();
    notifyListeners();
  }
}
