/// 媒体徽章包：导入（zip / 文件夹 / 地址下载）/ 更新 / 删除 /
/// 离线缓存 / 预览与播放器真切换。
///
/// 包格式：zip 或文件夹里放图标图片（png/webp/jpg），文件名即徽章词，
/// 如 `4K.png`、`Dolby Vision.png`、`WEB-DL.png`、`Atmos.png`；
/// 或带 `manifest.json`：{"name":"包名","icons":{"4K":"icons/4k.png"}}。
/// 导入后图标复制到应用目录离线可用；地址导入记住来源可一键更新。
/// 内置两套：builtin（金色透明徽章）/ obsidian（内置离线文字样式，
/// 不含第三方图标素材）；导入包选中后，匹配到图标的徽章词显示图标，
/// 没匹配到的仍显示透明文字，不遮挡画面。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'glass.dart';

class BadgePack {
  const BadgePack({
    required this.id,
    required this.name,
    required this.dirPath,
    required this.icons,
    this.sourceUrl = '',
  });

  final String id;
  final String name;
  final String dirPath;

  /// 归一徽章词 -> 图标文件绝对路径
  final Map<String, String> icons;
  final String sourceUrl;

  int get iconCount => icons.length;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'icons': icons.map((k, v) => MapEntry(k, p.basename(v))),
    'sourceUrl': sourceUrl,
  };
}

/// 徽章词归一：小写、去空格/连字符/点，方便文件名匹配。
/// 例：'Dolby Vision' / 'dolby-vision' / 'DolbyVision' 都 -> 'dolbyvision'。
String normalizeBadgeToken(String token) =>
    token.toLowerCase().replaceAll(RegExp(r'[\s\-_.·/]'), '');

/// 把徽章文本拆成词：'WEB-DL 4K · Dolby Vision · 5.1'
/// -> ['WEB-DL', '4K', 'Dolby Vision', '5.1']（纯函数，可单测）。
List<String> splitBadgeText(String text) {
  final parts = text
      .split(RegExp(r'[·|/]'))
      .expand((e) => e.split(RegExp(r'\s{2,}')))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  // 无分隔符的空格串（如 'WEB-DL 720p'）再按空格拆，但保留
  // 'Dolby Vision' 这类已知多词徽章整体。
  const multiWord = [
    'Dolby Vision',
    'Dolby Atmos',
    'Dolby Digital+',
    'Dolby TrueHD',
    'BluRay Remux',
  ];
  final out = <String>[];
  for (final part in parts) {
    var rest = part;
    for (final phrase in multiWord) {
      final idx = rest.toLowerCase().indexOf(phrase.toLowerCase());
      if (idx >= 0) {
        final before = rest.substring(0, idx).trim();
        if (before.isNotEmpty) out.addAll(before.split(RegExp(r'\s+')));
        out.add(rest.substring(idx, idx + phrase.length));
        rest = rest.substring(idx + phrase.length).trim();
      }
    }
    if (rest.isNotEmpty) out.addAll(rest.split(RegExp(r'\s+')));
  }
  return out.where((e) => e.isNotEmpty).toList();
}

class BadgePackStore {
  BadgePackStore._();
  static final BadgePackStore instance = BadgePackStore._();

  final ValueNotifier<int> revision = ValueNotifier(0);
  List<BadgePack> _packs = const [];
  bool _loaded = false;
  Directory? _baseDirOverride;

  List<BadgePack> get packs => _packs;

  /// 测试注入目录。
  set debugBaseDir(Directory? dir) {
    _baseDirOverride = dir;
    _loaded = false;
    _packs = const [];
  }

  Future<Directory> _root() async {
    final base = _baseDirOverride ?? await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, 'badge_packs'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<List<BadgePack>> load({bool force = false}) async {
    if (_loaded && !force) return _packs;
    final root = await _root();
    final packs = <BadgePack>[];
    await for (final e in root.list()) {
      if (e is! Directory) continue;
      final manifest = File(p.join(e.path, 'pack.json'));
      if (!await manifest.exists()) continue;
      try {
        final j = (jsonDecode(await manifest.readAsString()) as Map)
            .cast<String, dynamic>();
        final icons = <String, String>{};
        final rawIcons = (j['icons'] as Map?) ?? const {};
        for (final entry in rawIcons.entries) {
          final file = File(p.join(e.path, '${entry.value}'));
          if (await file.exists()) {
            icons[normalizeBadgeToken('${entry.key}')] = file.path;
          }
        }
        packs.add(
          BadgePack(
            id: '${j['id'] ?? p.basename(e.path)}',
            name: '${j['name'] ?? p.basename(e.path)}',
            dirPath: e.path,
            icons: icons,
            sourceUrl: '${j['sourceUrl'] ?? ''}',
          ),
        );
      } catch (_) {}
    }
    packs.sort((a, b) => a.name.compareTo(b.name));
    _packs = packs;
    _loaded = true;
    revision.value++;
    return packs;
  }

  BadgePack? byId(String id) => _packs.where((e) => e.id == id).firstOrNull;

  static const _imageExts = {'.png', '.webp', '.jpg', '.jpeg'};

  /// 从 zip 字节导入（文件选择/地址下载共用）。返回导入的包；
  /// zip 里没有可用图标时抛 FormatException 说明原因。
  Future<BadgePack> importZipBytes(
    List<int> bytes, {
    required String fallbackName,
    String sourceUrl = '',
    String? replaceId,
  }) async {
    final archive = ZipDecoder().decodeBytes(bytes);
    final files = <String, List<int>>{};
    String? manifestName;
    Map<String, String> manifestIcons = {};
    for (final file in archive) {
      if (!file.isFile) continue;
      final name = file.name.replaceAll('\\', '/');
      if (name.contains('__MACOSX') || p.basename(name).startsWith('.')) {
        continue;
      }
      final content = file.content as List<int>;
      if (p.basename(name) == 'manifest.json') {
        try {
          final j = (jsonDecode(utf8.decode(content)) as Map)
              .cast<String, dynamic>();
          manifestName = '${j['name'] ?? ''}';
          manifestIcons = ((j['icons'] as Map?) ?? const {}).map(
            (k, v) => MapEntry('$k', '$v'),
          );
        } catch (_) {}
        continue;
      }
      if (_imageExts.contains(p.extension(name).toLowerCase())) {
        files[name] = content;
      }
    }
    return _install(
      files,
      name: (manifestName != null && manifestName.isNotEmpty)
          ? manifestName
          : fallbackName,
      manifestIcons: manifestIcons,
      sourceUrl: sourceUrl,
      replaceId: replaceId,
    );
  }

  /// 从文件夹导入：递归收集图标图片与 manifest.json。
  Future<BadgePack> importFolder(String folderPath) async {
    final dir = Directory(folderPath);
    if (!await dir.exists()) {
      throw const FormatException('文件夹不存在');
    }
    final files = <String, List<int>>{};
    String? manifestName;
    Map<String, String> manifestIcons = {};
    await for (final e in dir.list(recursive: true)) {
      if (e is! File) continue;
      final rel = p.relative(e.path, from: dir.path).replaceAll('\\', '/');
      if (p.basename(rel) == 'manifest.json') {
        try {
          final j = (jsonDecode(await e.readAsString()) as Map)
              .cast<String, dynamic>();
          manifestName = '${j['name'] ?? ''}';
          manifestIcons = ((j['icons'] as Map?) ?? const {}).map(
            (k, v) => MapEntry('$k', '$v'),
          );
        } catch (_) {}
        continue;
      }
      if (_imageExts.contains(p.extension(rel).toLowerCase())) {
        files[rel] = await e.readAsBytes();
      }
    }
    return _install(
      files,
      name: (manifestName != null && manifestName.isNotEmpty)
          ? manifestName
          : p.basename(folderPath),
      manifestIcons: manifestIcons,
    );
  }

  /// 从地址下载 zip 导入（记住来源，之后可更新）。
  Future<BadgePack> importUrl(
    String url, {
    http.Client? httpClient,
    String? replaceId,
  }) async {
    final client = httpClient ?? http.Client();
    final resp = await client
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 30));
    if (resp.statusCode != 200) {
      throw FormatException('下载失败（${resp.statusCode}），检查徽章包地址');
    }
    final name = p.basenameWithoutExtension(Uri.parse(url).path);
    return importZipBytes(
      resp.bodyBytes,
      fallbackName: name.isEmpty ? '导入徽章包' : name,
      sourceUrl: url,
      replaceId: replaceId,
    );
  }

  Future<BadgePack> _install(
    Map<String, List<int>> files, {
    required String name,
    Map<String, String> manifestIcons = const {},
    String sourceUrl = '',
    String? replaceId,
  }) async {
    if (files.isEmpty) {
      throw const FormatException('包里没有可用图标（需要 png/webp/jpg，文件名即徽章词，如 4K.png）');
    }
    final root = await _root();
    final id =
        replaceId ??
        'pack_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    final dir = Directory(p.join(root.path, id));
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final icons = <String, String>{};
    // manifest 指定的映射优先；其余按文件名（去扩展名）作徽章词。
    final byRelPath = <String, String>{};
    for (final entry in files.entries) {
      final fileName = p.basename(entry.key);
      final dest = File(p.join(dir.path, fileName));
      await dest.writeAsBytes(entry.value);
      byRelPath[entry.key] = fileName;
      icons[normalizeBadgeToken(p.basenameWithoutExtension(fileName))] =
          dest.path;
    }
    for (final entry in manifestIcons.entries) {
      final fileName =
          byRelPath[entry.value] ?? byRelPath[p.basename(entry.value)];
      if (fileName != null) {
        icons[normalizeBadgeToken(entry.key)] = p.join(dir.path, fileName);
      }
    }
    final pack = BadgePack(
      id: id,
      name: name,
      dirPath: dir.path,
      icons: icons,
      sourceUrl: sourceUrl,
    );
    await File(p.join(dir.path, 'pack.json'))
        .writeAsString(jsonEncode(pack.toJson()));
    await load(force: true);
    return byId(id) ?? pack;
  }

  /// 更新：按记住的来源地址重新下载覆盖（同 id，选中状态不变）。
  Future<BadgePack> update(BadgePack pack, {http.Client? httpClient}) {
    if (pack.sourceUrl.isEmpty) {
      throw const FormatException('这个包是本地导入的，没有来源地址可更新');
    }
    return importUrl(
      pack.sourceUrl,
      httpClient: httpClient,
      replaceId: pack.id,
    );
  }

  Future<void> delete(BadgePack pack) async {
    final dir = Directory(pack.dirPath);
    if (await dir.exists()) await dir.delete(recursive: true);
    await load(force: true);
  }

  /// 离线缓存总大小（全部导入包图标占用）。
  Future<int> cacheSize() async {
    final root = await _root();
    var total = 0;
    await for (final e in root.list(recursive: true)) {
      if (e is File) total += await e.length();
    }
    return total;
  }
}

/// 徽章行：按当前徽章包渲染。导入包匹配到图标显示图标，
/// 其余显示透明无底等级色粗字描边（Clara 定的样式，不遮画面）。
class BadgeLine extends StatelessWidget {
  const BadgeLine({super.key, required this.text, this.fontSize = 13});
  final String text;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final settings = AppScope.of(context).settings;
    if (text.trim().isEmpty) return const SizedBox.shrink();
    // Obsidian 内置离线文字样式：冷白蓝描边，与内置金色真切换。
    final textColor = settings.badgePack == 'obsidian'
        ? const Color(0xFFDCE9F5)
        : const Color(0xFFFFC24B);
    final tokens = splitBadgeText(text);
    return FutureBuilder<List<BadgePack>>(
      future: BadgePackStore.instance.load(),
      builder: (context, snap) {
        final pack = BadgePackStore.instance.byId(settings.badgePack);
        return Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final token in tokens)
              if (pack != null &&
                  pack.icons.containsKey(normalizeBadgeToken(token)))
                Image.file(
                  File(pack.icons[normalizeBadgeToken(token)]!),
                  height: fontSize + 7,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => _tokenText(token, textColor),
                )
              else
                _tokenText(token, textColor),
          ],
        );
      },
    );
  }

  Widget _tokenText(String token, Color color) => Text(
    token,
    style: TextStyle(
      color: color,
      fontWeight: FontWeight.w900,
      fontSize: fontSize,
      shadows: const [
        Shadow(color: Colors.black, blurRadius: 6),
        Shadow(color: Colors.black, offset: Offset(1, 1)),
      ],
    ),
  );
}
