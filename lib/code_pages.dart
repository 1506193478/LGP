/// 代码源页面（B 组）：JS/Py/PHP 导入与浏览/搜索/详情/播放。
/// 导入三种方式：URL 拉取（可自动更新）、本地文件、粘贴代码；
/// 代码存源 config['code']，ext 存 config['ext']，
/// JS 存储桥数据存 config['jsStorage']（源更新不丢）。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'code_source.dart';
import 'glass.dart';
import 'js_engine.dart';
import 'models.dart';
import 'pages_main.dart';
import 'pages_resources.dart' show formField;
import 'player_page.dart';
import 'py_php_engine.dart';
import 'store.dart';

bool isCodeSource(SourceType type) =>
    type == SourceType.codeJs ||
    type == SourceType.codePy ||
    type == SourceType.codePhp;

String codeExtension(SourceType type) => switch (type) {
  SourceType.codeJs => 'js',
  SourceType.codePy => 'py',
  SourceType.codePhp => 'php',
  _ => 'txt',
};

/// 校验代码并返回状态说明；语法错误抛 [CodeSourceException]。
String validateCode(SourceType type, String code) {
  if (code.trim().isEmpty) {
    throw const CodeSourceException('代码是空的');
  }
  return switch (type) {
    SourceType.codeJs => switch (detectJsSourceKind(code)) {
      JsSourceKind.drpy => 'drpy rule · JS 沙盒执行',
      JsSourceKind.spider => 'TVBox JS spider · JS 沙盒执行',
      JsSourceKind.unknown => throw const CodeSourceException(
        '没识别出 drpy rule 或 JS spider（__jsEvalReturn/homeContent），'
        '请确认这是 JS 代码源文件',
      ),
    },
    SourceType.codePy => () {
      final error = checkPySyntax(code);
      if (error != null) throw CodeSourceException(error);
      return 'Py 子集解释器执行';
    }(),
    SourceType.codePhp => () {
      final error = checkPhpSyntax(code);
      if (error != null) throw CodeSourceException(error);
      return 'PHP 子集解释器执行';
    }(),
    _ => '',
  };
}

/// 由源记录构造引擎。JS 存储桥回写 config 并落盘。
CodeSourceEngine engineForSource(AppStore store, SourceRecord source) {
  final code = '${source.config['code'] ?? ''}';
  final ext = '${source.config['ext'] ?? ''}';
  if (code.isEmpty) {
    throw const CodeSourceException('该源还没有保存代码（旧草稿）：编辑源重新导入代码后可用');
  }
  return switch (source.type) {
    SourceType.codeJs => JsSourceEngine(
      sourceId: source.id,
      displayName: source.name,
      code: code,
      ext: ext,
      bridge: JsBridge(
        storage: {
          for (final e
              in ((source.config['jsStorage'] as Map?) ?? const {}).entries)
            '${e.key}': '${e.value}',
        },
        onStorageChanged: (storage) {
          source.config['jsStorage'] = storage;
          store.saveSources();
        },
      ),
    ),
    SourceType.codePy => PySourceEngine(
      sourceId: source.id,
      displayName: source.name,
      code: code,
      ext: ext,
    ),
    SourceType.codePhp => PhpSourceEngine(
      sourceId: source.id,
      displayName: source.name,
      code: code,
      ext: ext,
    ),
    _ => throw CodeSourceException('${source.type.label} 不是代码源'),
  };
}

/// 保存代码源（新建或更新同名同类型源的代码，保留历史/收藏）。
Future<SourceRecord> saveCodeSource(
  AppStore store, {
  required SourceType type,
  required String name,
  required SourceOrigin origin,
  required String location,
  required String code,
  String ext = '',
}) async {
  final note = validateCode(type, code);
  final existing = store.sources
      .where((s) => s.type == type && s.name == name)
      .firstOrNull;
  if (existing != null) {
    existing
      ..origin = origin
      ..location = location
      ..status = SourceStatus.ready
      ..statusNote = note
      ..lastCheckedAt = DateTime.now();
    existing.config['code'] = code;
    existing.config['ext'] = ext;
    await store.saveSources();
    return existing;
  }
  final source = SourceRecord(
    id: store.newId(),
    type: type,
    name: name,
    origin: origin,
    location: location,
    status: SourceStatus.ready,
    statusNote: note,
    lastCheckedAt: DateTime.now(),
    searchableCount: 1,
    config: {'code': code, 'ext': ext},
  );
  await store.addSource(source);
  return source;
}

// ---------------- 导入页 ----------------

class CodeSourceImportPage extends StatefulWidget {
  const CodeSourceImportPage({
    super.key,
    required this.type,
    this.initialUrl = '',
  });
  final SourceType type;
  final String initialUrl;
  @override
  State<CodeSourceImportPage> createState() => _CodeSourceImportPageState();
}

class _CodeSourceImportPageState extends State<CodeSourceImportPage> {
  late final _name = TextEditingController();
  late final _url = TextEditingController(text: widget.initialUrl);
  final _paste = TextEditingController();
  final _ext = TextEditingController();
  bool _busy = false;
  String? _error;

  String get _extName => codeExtension(widget.type);

  Future<void> _save({
    required SourceOrigin origin,
    required String location,
    required String code,
    String fallbackName = '',
  }) async {
    final store = AppScope.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final name = _name.text.trim().isNotEmpty
          ? _name.text.trim()
          : (fallbackName.isNotEmpty ? fallbackName : widget.type.label);
      await saveCodeSource(
        store,
        type: widget.type,
        name: name,
        origin: origin,
        location: location,
        code: code,
        ext: _ext.text.trim(),
      );
      if (mounted) {
        showToast(context, '已导入「$name」');
        Navigator.popUntil(context, (r) => r.isFirst);
      }
    } on CodeSourceException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFromUrl() async {
    final url = _url.text.trim();
    if (url.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final code = await fetchText(url);
      await _save(
        origin: SourceOrigin.url,
        location: url,
        code: code,
        fallbackName: p.basenameWithoutExtension(Uri.parse(url).path),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '拉取失败：$e';
          _busy = false;
        });
      }
    }
  }

  Future<void> _importFromFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: [_extName, 'txt'],
    );
    final file = result?.files.firstOrNull;
    if (file?.path == null) return;
    final code = await File(file!.path!).readAsString();
    await _save(
      origin: SourceOrigin.localFile,
      location: file.path!,
      code: code,
      fallbackName: p.basenameWithoutExtension(file.name),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          '导入${widget.type.label}',
          style: TextStyle(color: pal.text),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          Text(switch (widget.type) {
            SourceType.codeJs =>
              '支持 drpy rule 与 TVBox JS spider，在 iOS JavaScriptCore '
                  '沙盒运行，网络走 App 桥。ESM import 不支持。',
            SourceType.codePy =>
              '支持 TVBox Py Spider 模板（requests/re/json 等常用库），'
                  '纯 Dart 子集解释器运行；BeautifulSoup/lxml 不支持。',
            _ =>
              '支持 Spider 类与 \$api/echo json 模板，纯 Dart 子集解释器运行；'
                  'namespace/heredoc 不支持。',
          }, style: TextStyle(color: pal.textMuted, height: 1.6)),
          const SizedBox(height: 18),
          formField(context, '名称（留空自动）', _name),
          formField(
            context,
            '代码地址（URL 导入，可自动更新）',
            _url,
            hint: 'https://…/source.$_extName',
          ),
          GlassActionButton(
            label: '从地址导入',
            primary: true,
            icon: Icons.link_rounded,
            onTap: _busy ? null : _importFromUrl,
          ),
          const SizedBox(height: 12),
          GlassActionButton(
            label: '选择本地文件导入',
            icon: Icons.folder_open_rounded,
            onTap: _busy ? null : _importFromFile,
          ),
          const SizedBox(height: 18),
          formField(context, '或粘贴代码', _paste, maxLines: 8),
          GlassActionButton(
            label: '粘贴导入',
            icon: Icons.content_paste_rounded,
            onTap: _busy
                ? null
                : () => _save(
                    origin: SourceOrigin.paste,
                    location: '粘贴代码',
                    code: _paste.text,
                  ),
          ),
          const SizedBox(height: 18),
          formField(
            context,
            'ext 配置（可选，TVBox site ext）',
            _ext,
            hint: '源需要的额外参数，没有就留空',
          ),
          if (_busy) ...[
            const SizedBox(height: 20),
            const Center(child: AppLoading()),
          ],
          if (_error != null) ...[
            const SizedBox(height: 16),
            Text(_error!, style: TextStyle(color: pal.red, height: 1.55)),
          ],
        ],
      ),
    );
  }
}

// ---------------- 浏览页 ----------------

class CodeSourcePage extends StatefulWidget {
  const CodeSourcePage({super.key, required this.source});
  final SourceRecord source;
  @override
  State<CodeSourcePage> createState() => _CodeSourcePageState();
}

class _CodeSourcePageState extends State<CodeSourcePage> {
  CodeSourceEngine? _engine;
  CodeHome? _home;
  String? _error;
  bool _loading = true;
  String? _categoryId;
  List<MediaItem> _items = const [];
  int _page = 1;
  bool _hasMore = false;
  bool _loadingMore = false;
  final _searchController = TextEditingController();
  String _searchKeyword = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadHome());
  }

  @override
  void dispose() {
    _engine?.dispose();
    super.dispose();
  }

  Future<void> _loadHome() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final store = AppScope.of(context);
      _engine ??= engineForSource(store, widget.source);
      final home = await _engine!.home();
      if (!mounted) return;
      setState(() {
        _home = home;
        _items = home.items;
        _categoryId = null;
        _searchKeyword = '';
        _page = 1;
        _hasMore = false;
        _loading = false;
      });
      // 首页无推荐条目但有分类时，自动打开第一个分类。
      if (home.items.isEmpty && home.categories.isNotEmpty) {
        await _openCategory(home.categories.first.id);
      }
    } on CodeSourceException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  Future<void> _openCategory(String categoryId) async {
    setState(() {
      _loading = true;
      _error = null;
      _categoryId = categoryId;
      _searchKeyword = '';
    });
    try {
      final page = await _engine!.category(categoryId);
      if (!mounted) return;
      setState(() {
        _items = page.items;
        _page = page.page;
        _hasMore = page.hasMore && page.items.isNotEmpty;
        _loading = false;
      });
    } on CodeSourceException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _search() async {
    final keyword = _searchController.text.trim();
    if (keyword.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
      _searchKeyword = keyword;
      _categoryId = null;
    });
    try {
      final page = await _engine!.search(keyword);
      if (!mounted) return;
      setState(() {
        _items = page.items;
        _page = page.page;
        _hasMore = page.hasMore && page.items.isNotEmpty;
        _loading = false;
      });
    } on CodeSourceException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final nextPage = _page + 1;
      final page = _searchKeyword.isNotEmpty
          ? await _engine!.search(_searchKeyword, page: nextPage)
          : await _engine!.category(_categoryId ?? '', page: nextPage);
      if (!mounted) return;
      final existingIds = _items.map((e) => e.vodId).toSet();
      final fresh = page.items
          .where((e) => !existingIds.contains(e.vodId))
          .toList();
      setState(() {
        _items = [..._items, ...fresh];
        _page = page.page;
        _hasMore = page.hasMore && fresh.isNotEmpty;
        _loadingMore = false;
      });
    } on CodeSourceException catch (e) {
      if (mounted) {
        setState(() => _loadingMore = false);
        showToast(context, e.message);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final categories = _home?.categories ?? const <CodeCategory>[];
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(widget.source.name, style: TextStyle(color: pal.text)),
        actions: [
          IconButton(
            icon: Icon(Icons.refresh_rounded, color: pal.text),
            onPressed: _loading ? null : _loadHome,
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
            child: GlassSurface(
              radius: 24,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  Icon(Icons.search, color: pal.textMuted, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      style: TextStyle(color: pal.text),
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        hintText: '在这个源里搜索',
                        hintStyle: TextStyle(color: pal.textMuted),
                      ),
                      onSubmitted: (_) => _search(),
                    ),
                  ),
                  TextButton(
                    onPressed: _loading ? null : _search,
                    child: const Text('搜索'),
                  ),
                ],
              ),
            ),
          ),
          if (categories.isNotEmpty)
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: categories.length + 1,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (ctx, i) {
                  if (i == 0) {
                    return GlassActionButton(
                      label: '首页',
                      primary: _categoryId == null && _searchKeyword.isEmpty,
                      onTap: _loadHome,
                    );
                  }
                  final category = categories[i - 1];
                  return GlassActionButton(
                    label: category.name,
                    primary: _categoryId == category.id,
                    onTap: () => _openCategory(category.id),
                  );
                },
              ),
            ),
          Expanded(child: _body(context)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    final pal = context.pal;
    if (_loading) return const Center(child: AppLoading());
    if (_error != null) {
      return EmptyState(
        message: _error!,
        action: GlassActionButton(label: '重试', primary: true, onTap: _loadHome),
      );
    }
    if (_items.isEmpty) {
      return const EmptyState(message: '这个分类/搜索没有返回条目。');
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 50),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 16,
        crossAxisSpacing: 14,
        childAspectRatio: 0.58,
      ),
      itemCount: _items.length + (_hasMore ? 1 : 0),
      itemBuilder: (ctx, i) {
        if (i == _items.length) {
          return Center(
            child: GlassActionButton(
              label: _loadingMore ? '加载中…' : '加载更多',
              onTap: _loadingMore ? null : _loadMore,
            ),
          );
        }
        final item = _items[i];
        return GestureDetector(
          onTap: () => Navigator.push(
            ctx,
            MaterialPageRoute(
              builder: (_) => CodeDetailPage(
                engine: _engine!,
                source: widget.source,
                item: item,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Poster(item: item, width: 200)),
              const SizedBox(height: 6),
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: pal.text,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                [
                  item.year,
                  item.remarks,
                ].where((e) => e.isNotEmpty).join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: pal.textMuted, fontSize: 11),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ---------------- 详情页 ----------------

class CodeDetailPage extends StatefulWidget {
  const CodeDetailPage({
    super.key,
    required this.engine,
    required this.source,
    required this.item,
  });
  final CodeSourceEngine engine;
  final SourceRecord source;
  final MediaItem item;
  @override
  State<CodeDetailPage> createState() => _CodeDetailPageState();
}

class _CodeDetailPageState extends State<CodeDetailPage> {
  CodeDetail? _detail;
  String? _error;
  bool _loading = true;
  int _lineIndex = 0;
  bool _resolving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await widget.engine.detail(widget.item.vodId);
      if (mounted) {
        setState(() {
          _detail = detail;
          _loading = false;
        });
      }
    } on CodeSourceException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _play(String flag, String episodeName, String episodeUrl) async {
    if (_resolving) return;
    setState(() => _resolving = true);
    try {
      final detail = _detail!;
      final request = await widget.engine.play(
        flag: flag,
        episodeUrl: episodeUrl,
        title: detail.item.title.isEmpty
            ? widget.item.title
            : detail.item.title,
        episodeName: episodeName,
        vodId: detail.item.vodId,
        poster: detail.item.pic,
      );
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => PlayerPage(request: request)),
      );
    } on CodeSourceException catch (e) {
      if (mounted) showToast(context, e.message);
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final item = _detail?.item ?? widget.item;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          item.title.isEmpty ? widget.item.title : item.title,
          style: TextStyle(color: pal.text),
        ),
      ),
      body: _loading
          ? const Center(child: AppLoading())
          : _error != null
          ? EmptyState(
              message: _error!,
              action: GlassActionButton(
                label: '重试',
                primary: true,
                onTap: _load,
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Poster(item: item, width: 120),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.title.isEmpty ? widget.item.title : item.title,
                            style: TextStyle(
                              color: pal.text,
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            [
                              widget.source.name,
                              item.typeName,
                              item.year,
                              item.remarks,
                            ].where((e) => e.isNotEmpty).join(' · '),
                            style: TextStyle(color: pal.textMuted),
                          ),
                          if (item.content.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Text(
                              item.content,
                              maxLines: 6,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: pal.textMuted,
                                height: 1.55,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                if (_detail!.lines.length > 1)
                  SizedBox(
                    height: 44,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _detail!.lines.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (ctx, i) => GlassActionButton(
                        label: _detail!.lines[i].name,
                        primary: _lineIndex == i,
                        onTap: () => setState(() => _lineIndex = i),
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                if (_detail!.lines.isEmpty)
                  Text('详情没有返回选集线路。', style: TextStyle(color: pal.textMuted))
                else
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final episode in _detail!.lines[_lineIndex].episodes)
                        GlassActionButton(
                          label: episode.name,
                          onTap: _resolving
                              ? null
                              : () => _play(
                                  _detail!.lines[_lineIndex].name,
                                  episode.name,
                                  episode.url,
                                ),
                        ),
                    ],
                  ),
                if (_resolving) ...[
                  const SizedBox(height: 18),
                  const Center(child: AppLoading()),
                ],
              ],
            ),
    );
  }
}
