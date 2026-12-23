/// EPG 节目单（D 组）：XMLTV 导入（URL/文件）、与直播源关联、
/// 频道当前/下一节目、节目单时间轴、catchup 回看地址拼装。
/// XMLTV 解析纯 Dart 可单测，含时区偏移处理（+0800 等，缺省按本地）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'models.dart';

class EpgProgramme {
  const EpgProgramme({
    required this.channelId,
    required this.start,
    required this.stop,
    required this.title,
    this.desc = '',
    this.category = '',
  });
  final String channelId;

  /// 本地时间。
  final DateTime start;
  final DateTime stop;
  final String title;
  final String desc;
  final String category;

  bool isLiveAt(DateTime now) => !now.isBefore(start) && now.isBefore(stop);
  Duration get duration => stop.difference(start);

  Map<String, dynamic> toJson() => {
    'c': channelId,
    's': start.millisecondsSinceEpoch,
    'e': stop.millisecondsSinceEpoch,
    't': title,
    'd': desc,
    'g': category,
  };
  factory EpgProgramme.fromJson(Map<String, dynamic> j) => EpgProgramme(
    channelId: '${j['c'] ?? ''}',
    start: DateTime.fromMillisecondsSinceEpoch(((j['s'] ?? 0) as num).toInt()),
    stop: DateTime.fromMillisecondsSinceEpoch(((j['e'] ?? 0) as num).toInt()),
    title: '${j['t'] ?? ''}',
    desc: '${j['d'] ?? ''}',
    category: '${j['g'] ?? ''}',
  );
}

class EpgGuide {
  EpgGuide({
    required this.liveSourceId,
    this.url = '',
    Map<String, String>? channelNames,
    List<EpgProgramme>? programmes,
    this.updatedAt,
  }) : channelNames = channelNames ?? {},
       programmes = programmes ?? [];

  /// 关联的直播源 id。
  final String liveSourceId;

  /// XMLTV 来源 URL（文件导入为空）。
  String url;

  /// XMLTV channel id → display-name。
  final Map<String, String> channelNames;
  final List<EpgProgramme> programmes;
  DateTime? updatedAt;

  late final Map<String, List<EpgProgramme>> _byChannel = () {
    final map = <String, List<EpgProgramme>>{};
    for (final prog in programmes) {
      map.putIfAbsent(prog.channelId, () => []).add(prog);
    }
    for (final list in map.values) {
      list.sort((a, b) => a.start.compareTo(b.start));
    }
    return map;
  }();

  int get channelCount => channelNames.length;

  /// 把直播频道匹配到 XMLTV channel id：先 tvg-id 精确，
  /// 再频道名与 display-name 归一相等，再包含关系。
  String? matchChannelId(LiveChannel channel) {
    if (channel.tvgId.isNotEmpty && channelNames.containsKey(channel.tvgId)) {
      return channel.tvgId;
    }
    final want = _norm(channel.name);
    for (final e in channelNames.entries) {
      if (_norm(e.value) == want || _norm(e.key) == want) return e.key;
    }
    for (final e in channelNames.entries) {
      final name = _norm(e.value);
      if (name.isNotEmpty && (name.contains(want) || want.contains(name))) {
        return e.key;
      }
    }
    return null;
  }

  List<EpgProgramme> programmesFor(LiveChannel channel) {
    final id = matchChannelId(channel);
    if (id == null) return const [];
    return _byChannel[id] ?? const [];
  }

  /// 当前 + 下一节目（没有则对应为 null）。
  (EpgProgramme?, EpgProgramme?) nowNext(LiveChannel channel, {DateTime? now}) {
    final at = now ?? DateTime.now();
    final list = programmesFor(channel);
    EpgProgramme? current;
    EpgProgramme? next;
    for (final prog in list) {
      if (prog.isLiveAt(at)) current = prog;
      if (prog.start.isAfter(at)) {
        next = prog;
        break;
      }
    }
    return (current, next);
  }

  Map<String, dynamic> toJson() => {
    'liveSourceId': liveSourceId,
    'url': url,
    'channelNames': channelNames,
    'programmes': programmes.map((e) => e.toJson()).toList(),
    'updatedAt': updatedAt?.toIso8601String(),
  };
  factory EpgGuide.fromJson(Map<String, dynamic> j) => EpgGuide(
    liveSourceId: '${j['liveSourceId'] ?? ''}',
    url: '${j['url'] ?? ''}',
    channelNames: ((j['channelNames'] as Map?) ?? const {}).map(
      (k, v) => MapEntry('$k', '$v'),
    ),
    programmes: [
      for (final e in ((j['programmes'] as List?) ?? const []))
        if (e is Map) EpgProgramme.fromJson(e.cast<String, dynamic>()),
    ],
    updatedAt: DateTime.tryParse('${j['updatedAt'] ?? ''}'),
  );
}

String _norm(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[\s\-_·:：()（）\[\]]+'), '');

// ---------------- XMLTV 解析 ----------------

String _xmlUnescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAllMapped(
      RegExp(r'&#(\d+);'),
      (m) => String.fromCharCode(int.parse(m.group(1)!)),
    )
    .replaceAllMapped(
      RegExp(r'&#x([0-9a-fA-F]+);'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    )
    .replaceAll('&amp;', '&')
    .trim();

String _innerText(String block, String tag) {
  final m = RegExp(
    '<$tag(?:\\s[^>]*)?>(.*?)</$tag>',
    dotAll: true,
  ).firstMatch(block);
  if (m == null) return '';
  var text = m.group(1)!;
  final cdata = RegExp(r'<!\[CDATA\[(.*?)\]\]>', dotAll: true).firstMatch(text);
  if (cdata != null) text = cdata.group(1)!;
  return _xmlUnescape(text.replaceAll(RegExp(r'<[^>]+>'), ''));
}

String? _attrOf(String attrs, String name) =>
    RegExp('$name="([^"]*)"').firstMatch(attrs)?.group(1);

/// 解析 XMLTV 时间：`20261224120000 +0800` / `20261224120000` /
/// 带冒号时区 `+08:00`。带时区按偏移换算到本地；无时区按本地时间。
DateTime? parseXmltvTime(String raw) {
  final m = RegExp(
    r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?\s*([+-]\d{2}:?\d{2})?$',
  ).firstMatch(raw.trim());
  if (m == null) return null;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  final h = int.parse(m.group(4)!);
  final mi = int.parse(m.group(5)!);
  final s = int.parse(m.group(6) ?? '0');
  final tz = m.group(7);
  if (tz == null) return DateTime(y, mo, d, h, mi, s);
  final sign = tz.startsWith('-') ? -1 : 1;
  final digits = tz.substring(1).replaceAll(':', '');
  final offset =
      Duration(
        hours: int.parse(digits.substring(0, 2)),
        minutes: int.parse(digits.substring(2, 4)),
      ) *
      sign;
  // 该墙上时间在 offset 时区，UTC = 墙上 - offset，再转本地。
  return DateTime.utc(y, mo, d, h, mi, s).subtract(offset).toLocal();
}

/// 解析 XMLTV 全文。只保留 stop 在 [keepAfter] 之后的节目
/// （默认保留最近 1 天起，避免文件无限膨胀）；节目按频道分组排序。
EpgGuide parseXmltv(
  String xml, {
  required String liveSourceId,
  String url = '',
  DateTime? keepAfter,
}) {
  final names = <String, String>{};
  final channelRe = RegExp(r'<channel\s+([^>]*)>(.*?)</channel>', dotAll: true);
  for (final m in channelRe.allMatches(xml)) {
    final id = _attrOf(m.group(1)!, 'id');
    if (id == null || id.isEmpty) continue;
    final name = _innerText(m.group(2)!, 'display-name');
    names[id] = name.isEmpty ? id : name;
  }
  final cutoff = keepAfter ?? DateTime.now().subtract(const Duration(days: 1));
  final programmes = <EpgProgramme>[];
  final progRe = RegExp(
    r'<programme\s+([^>]*)>(.*?)</programme>',
    dotAll: true,
  );
  for (final m in progRe.allMatches(xml)) {
    final attrs = m.group(1)!;
    final channelId = _attrOf(attrs, 'channel') ?? '';
    final start = parseXmltvTime(_attrOf(attrs, 'start') ?? '');
    final stop = parseXmltvTime(_attrOf(attrs, 'stop') ?? '');
    if (channelId.isEmpty || start == null || stop == null) continue;
    if (!stop.isAfter(cutoff)) continue;
    final title = _innerText(m.group(2)!, 'title');
    if (title.isEmpty) continue;
    programmes.add(
      EpgProgramme(
        channelId: channelId,
        start: start,
        stop: stop,
        title: title,
        desc: _innerText(m.group(2)!, 'desc'),
        category: _innerText(m.group(2)!, 'category'),
      ),
    );
    names.putIfAbsent(channelId, () => channelId);
  }
  if (names.isEmpty && programmes.isEmpty) {
    throw const FormatException('不是 XMLTV 节目单（没有 channel/programme）');
  }
  return EpgGuide(
    liveSourceId: liveSourceId,
    url: url,
    channelNames: names,
    programmes: programmes,
    updatedAt: DateTime.now(),
  );
}

// ---------------- catchup 回看 ----------------

/// 按 M3U catchup-source 模板拼回看地址。支持常见占位符：
/// - TiviMate：`${(b)yyyyMMddHHmmss}` `${(e)yyyyMMddHHmmss}`（本地时间格式串）
/// - `{utc}` `{utcend}`（Unix 秒）、`{start}` `{end}` 同义
/// - `{Y}{m}{d}{H}{M}{S}` 开始时间分量（本地）、`{duration}` 秒
/// 模板为空返回 null（源不支持回看，调用方明确提示）。
String? buildCatchupUrl(
  String template, {
  required DateTime start,
  required DateTime stop,
}) {
  var url = template.trim();
  if (url.isEmpty) return null;

  String fmt(DateTime t, String pattern) {
    String two(int v) => v.toString().padLeft(2, '0');
    return pattern
        .replaceAll('yyyy', '${t.year}')
        .replaceAll('MM', two(t.month))
        .replaceAll('dd', two(t.day))
        .replaceAll('HH', two(t.hour))
        .replaceAll('mm', two(t.minute))
        .replaceAll('ss', two(t.second));
  }

  url = url.replaceAllMapped(
    RegExp(r'\$\{\(([be])\)([^}]*)\}'),
    (m) => fmt(m.group(1) == 'b' ? start : stop, m.group(2)!),
  );
  String two(int v) => v.toString().padLeft(2, '0');
  final replacements = <String, String>{
    '{utc}': '${start.millisecondsSinceEpoch ~/ 1000}',
    '{utcend}': '${stop.millisecondsSinceEpoch ~/ 1000}',
    '{start}': '${start.millisecondsSinceEpoch ~/ 1000}',
    '{end}': '${stop.millisecondsSinceEpoch ~/ 1000}',
    '{duration}': '${stop.difference(start).inSeconds}',
    '{Y}': '${start.year}',
    '{m}': two(start.month),
    '{d}': two(start.day),
    '{H}': two(start.hour),
    '{M}': two(start.minute),
    '{S}': two(start.second),
    '{lutc}': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
  };
  replacements.forEach((k, v) => url = url.replaceAll(k, v));
  return url;
}

/// 频道是否支持回看（有 catchup-source 模板）。
bool channelSupportsCatchup(LiveChannel channel) =>
    channel.catchupSource.trim().isNotEmpty;

// ---------------- EPG 管理（持久化 + 导入） ----------------

/// 按直播源关联的 EPG 存储：epg_\<liveSourceId\>.json 落文档目录。
class EpgManager extends ChangeNotifier {
  EpgManager({this._baseDir, http.Client? httpClient}) : _client = httpClient;

  static final EpgManager instance = EpgManager();

  Directory? _baseDir;
  final http.Client? _client;
  final Map<String, EpgGuide> _guides = {};
  bool _loaded = false;

  EpgGuide? guideFor(String liveSourceId) => _guides[liveSourceId];

  Future<Directory> _dir() async =>
      _baseDir ??= await getApplicationDocumentsDirectory();

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final dir = await _dir();
      await for (final e in dir.list()) {
        if (e is File && p.basename(e.path).startsWith('epg_')) {
          try {
            final decoded = jsonDecode(await e.readAsString());
            if (decoded is Map) {
              final guide = EpgGuide.fromJson(decoded.cast<String, dynamic>());
              _guides[guide.liveSourceId] = guide;
            }
          } catch (_) {}
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _save(EpgGuide guide) async {
    final dir = await _dir();
    final file = File(p.join(dir.path, 'epg_${guide.liveSourceId}.json'));
    await file.writeAsString(jsonEncode(guide.toJson()));
    _guides[guide.liveSourceId] = guide;
    notifyListeners();
  }

  /// 从 URL 导入/刷新 XMLTV 并关联到直播源。
  Future<EpgGuide> importFromUrl(String liveSourceId, String url) async {
    final resp = await (_client ?? http.Client())
        .get(
          Uri.parse(url.trim()),
          headers: const {'User-Agent': 'LGP/1.0 (iOS)'},
        )
        .timeout(const Duration(seconds: 30));
    if (resp.statusCode >= 400) {
      throw HttpException('EPG 下载失败 HTTP ${resp.statusCode}');
    }
    final guide = parseXmltv(
      utf8.decode(resp.bodyBytes, allowMalformed: true),
      liveSourceId: liveSourceId,
      url: url.trim(),
    );
    await _save(guide);
    return guide;
  }

  /// 从本地文件导入 XMLTV。
  Future<EpgGuide> importFromFile(String liveSourceId, String path) async {
    final text = await File(path).readAsString();
    final guide = parseXmltv(text, liveSourceId: liveSourceId);
    await _save(guide);
    return guide;
  }

  /// 按已保存 URL 刷新；文件导入的没有 URL，明确报错。
  Future<EpgGuide> refresh(String liveSourceId) async {
    final guide = _guides[liveSourceId];
    if (guide == null || guide.url.isEmpty) {
      throw const FormatException('这个节目单是文件导入的，没有可刷新的 URL');
    }
    return importFromUrl(liveSourceId, guide.url);
  }

  Future<void> remove(String liveSourceId) async {
    _guides.remove(liveSourceId);
    final dir = await _dir();
    final file = File(p.join(dir.path, 'epg_$liveSourceId.json'));
    if (await file.exists()) await file.delete();
    notifyListeners();
  }
}
