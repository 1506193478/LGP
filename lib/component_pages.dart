/// 组件页面（B 组任务 3）：内置数据源浏览、导入组件模块浏览、
/// 自定义页面新建/编辑/删除、首页组件区渲染与换源弹窗。
library;

import 'package:flutter/material.dart';

import 'code_source.dart';
import 'components.dart';
import 'glass.dart';
import 'models.dart';
import 'pages_main.dart';
import 'pages_resources.dart' show formField;
import 'play_request.dart';
import 'player_page.dart';
import 'store.dart';
import 'tmdb.dart';
import 'tmdb_pages.dart' show searchInMySources;

// ---------------- 设置读写辅助 ----------------

List<ImportedComponent> importedComponentsOf(AppStore store) => [
  for (final e in store.settings.importedComponents)
    ImportedComponent.fromJson(e),
];

Future<void> saveImportedComponents(
  AppStore store,
  List<ImportedComponent> components,
) async {
  store.settings.importedComponents = [for (final c in components) c.toJson()];
  await store.saveSettings();
}

List<CustomPageDef> customPageDefsOf(AppStore store) {
  final defs = [
    for (final e in store.settings.customPageDefs) CustomPageDef.fromJson(e),
  ];
  // 旧版只有名字列表：迁移成空定义，编辑时再选数据源。
  for (final name in store.settings.customPages) {
    if (!defs.any((d) => d.name == name)) {
      defs.add(CustomPageDef(id: 'legacy_$name', name: name));
    }
  }
  return defs;
}

Future<void> saveCustomPageDefs(
  AppStore store,
  List<CustomPageDef> defs,
) async {
  store.settings.customPageDefs = [for (final d in defs) d.toJson()];
  store.settings.customPages = [for (final d in defs) d.name];
  if (!defs.any((d) => d.id == store.settings.homeComponentPageId)) {
    store.settings.homeComponentPageId = '';
  }
  await store.saveSettings();
}

BuiltinComponentClient builtinClientOf(AppStore store) =>
    BuiltinComponentClient(
      tmdbClient: store.tmdbClient(),
      tmdbConfig: store.tmdbConfig,
    );

bool repoEnabled(AppStore store, String repoId) =>
    store.settings.componentReposEnabled[repoId] ?? true;

bool dataSourceEnabled(AppStore store, BuiltinDataSource source) =>
    repoEnabled(store, source.repoId) &&
    (store.settings.componentDataSourcesEnabled[source.id] ?? true);

// ---------------- 条目点击 ----------------

Future<void> openComponentItem(BuildContext context, ComponentItem item) async {
  final pal = context.pal;
  await showGlassSheet(
    context,
    title: item.title,
    builder: (ctx) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (item.subtitle.isNotEmpty)
          Text(item.subtitle, style: TextStyle(color: pal.textMuted)),
        if (item.rating > 0) ...[
          const SizedBox(height: 6),
          Text(
            '评分 ${item.rating.toStringAsFixed(1)}',
            style: TextStyle(color: pal.orange, fontWeight: FontWeight.w700),
          ),
        ],
        if (item.description.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            item.description,
            maxLines: 8,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: pal.textMuted, height: 1.6),
          ),
        ],
        const SizedBox(height: 18),
        if (item.playable)
          GlassActionButton(
            label: '播放',
            primary: true,
            icon: Icons.play_arrow_rounded,
            onTap: () {
              Navigator.pop(ctx);
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PlayerPage(
                    request: PlayRequest.direct(
                      item.link,
                      title: item.title,
                      poster: item.cover,
                    ),
                  ),
                ),
              );
            },
          ),
        if (item.playable) const SizedBox(height: 12),
        GlassActionButton(
          label: '在我的源里搜',
          icon: Icons.search_rounded,
          onTap: () {
            Navigator.pop(ctx);
            searchInMySources(
              context,
              TmdbTitle(id: 0, mediaType: 'movie', title: item.title),
            );
          },
        ),
      ],
    ),
  );
}

Widget componentItemCard(
  BuildContext context,
  ComponentItem item, {
  double width = 112,
}) {
  final pal = context.pal;
  final mediaItem = MediaItem(
    vodId: item.id,
    title: item.title,
    pic: item.cover,
    remarks: item.subtitle,
    year: item.year,
  );
  return GestureDetector(
    onTap: () => openComponentItem(context, item),
    child: SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Poster(item: mediaItem, width: width),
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
            item.rating > 0
                ? '评分 ${item.rating.toStringAsFixed(1)}'
                : item.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: pal.textMuted, fontSize: 11),
          ),
        ],
      ),
    ),
  );
}

// ---------------- 内置数据源浏览 ----------------

class BuiltinDataSourcePage extends StatefulWidget {
  const BuiltinDataSourcePage({super.key, required this.source});
  final BuiltinDataSource source;
  @override
  State<BuiltinDataSourcePage> createState() => _BuiltinDataSourcePageState();
}

class _BuiltinDataSourcePageState extends State<BuiltinDataSourcePage> {
  List<ComponentItem> _items = const [];
  String? _error;
  bool _loading = true;
  final _paramController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.source.paramLabel.isEmpty && !widget.source.isSearch) {
        _load();
      } else {
        setState(() => _loading = false);
      }
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await builtinClientOf(AppScope.of(context))
          .load(widget.source, param: _paramController.text.trim());
      if (mounted) {
        setState(() {
          _items = items;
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
    } on TmdbException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final needsInput =
        widget.source.paramLabel.isNotEmpty || widget.source.isSearch;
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
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: Column(
        children: [
          if (needsInput)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
              child: Row(
                children: [
                  Expanded(
                    child: GlassSurface(
                      radius: 24,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: TextField(
                        controller: _paramController,
                        style: TextStyle(color: pal.text),
                        decoration: InputDecoration(
                          border: InputBorder.none,
                          hintText: widget.source.isSearch
                              ? '输入搜索词'
                              : widget.source.paramLabel,
                          hintStyle: TextStyle(color: pal.textMuted),
                        ),
                        onSubmitted: (_) => _load(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  GlassActionButton(
                    label: widget.source.isSearch ? '搜索' : '加载',
                    primary: true,
                    onTap: _loading ? null : _load,
                  ),
                ],
              ),
            ),
          Expanded(
            child: _loading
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
                : _items.isEmpty
                ? EmptyState(
                    message: needsInput
                        ? '填好${widget.source.isSearch ? '搜索词' : '参数'}后加载。'
                        : '没有返回条目。',
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 50),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 16,
                          crossAxisSpacing: 14,
                          childAspectRatio: 0.58,
                        ),
                    itemCount: _items.length,
                    itemBuilder: (ctx, i) =>
                        componentItemCard(ctx, _items[i], width: 200),
                  ),
          ),
        ],
      ),
    );
  }
}

// ---------------- 导入组件模块浏览 ----------------

class WidgetModulePage extends StatefulWidget {
  const WidgetModulePage({
    super.key,
    required this.component,
    required this.module,
  });
  final ImportedComponent component;
  final WidgetModule module;
  @override
  State<WidgetModulePage> createState() => _WidgetModulePageState();
}

class _WidgetModulePageState extends State<WidgetModulePage> {
  List<ComponentItem> _items = const [];
  String? _error;
  bool _loading = true;
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, String> _enumValues = {};

  @override
  void initState() {
    super.initState();
    for (final param in widget.module.params) {
      if (param.type == 'enumeration') {
        _enumValues[param.name] = param.value.isNotEmpty
            ? param.value
            : (param.enumOptions.firstOrNull?.$2 ?? '');
      } else if (param.type != 'constant' && param.type != 'page') {
        _controllers[param.name] = TextEditingController(text: param.value);
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final store = AppScope.of(context);
      final params = <String, dynamic>{
        for (final e in _controllers.entries) e.key: e.value.text.trim(),
        ..._enumValues,
      };
      final items = await runWidgetModule(
        component: widget.component,
        module: widget.module,
        params: params,
        tmdbBridge: store.tmdbConfig.hasKey
            ? (path, p) => store.tmdbClient().getRaw(path, {
                for (final e in p.entries) e.key: '${e.value}',
              })
            : null,
      );
      if (mounted) {
        setState(() {
          _items = items;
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
          '${widget.component.name} · ${widget.module.title}',
          style: TextStyle(color: pal.text),
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.refresh_rounded, color: pal.text),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: Column(
        children: [
          if (widget.module.params.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Column(
                children: [
                  for (final param in widget.module.params)
                    if (param.type == 'enumeration')
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: SizedBox(
                          height: 40,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: param.enumOptions.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 8),
                            itemBuilder: (ctx, i) {
                              final option = param.enumOptions[i];
                              return GlassActionButton(
                                label: option.$1,
                                primary: _enumValues[param.name] == option.$2,
                                onTap: () {
                                  setState(
                                    () => _enumValues[param.name] = option.$2,
                                  );
                                  _load();
                                },
                              );
                            },
                          ),
                        ),
                      )
                    else if (_controllers.containsKey(param.name))
                      formField(
                        context,
                        param.title.isEmpty ? param.name : param.title,
                        _controllers[param.name]!,
                        hint: param.description,
                      ),
                  GlassActionButton(
                    label: '按参数加载',
                    primary: true,
                    onTap: _loading ? null : _load,
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          Expanded(
            child: _loading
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
                : _items.isEmpty
                ? const EmptyState(message: '组件数据源没有返回条目。')
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 50),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 16,
                          crossAxisSpacing: 14,
                          childAspectRatio: 0.58,
                        ),
                    itemCount: _items.length,
                    itemBuilder: (ctx, i) =>
                        componentItemCard(ctx, _items[i], width: 200),
                  ),
          ),
        ],
      ),
    );
  }
}

// ---------------- 自定义页面编辑 ----------------

class CustomPageEditorPage extends StatefulWidget {
  const CustomPageEditorPage({super.key, this.existing});
  final CustomPageDef? existing;
  @override
  State<CustomPageEditorPage> createState() => _CustomPageEditorPageState();
}

class _CustomPageEditorPageState extends State<CustomPageEditorPage> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final Set<String> _builtin = {
    ...(widget.existing?.builtinSourceIds ?? const []),
  };
  late final Set<String> _modules = {
    ...(widget.existing?.componentModules ?? const []),
  };

  Future<void> _save() async {
    final store = AppScope.of(context);
    final name = _name.text.trim();
    if (name.isEmpty) {
      showToast(context, '先填页面名称');
      return;
    }
    final defs = customPageDefsOf(store);
    final def = CustomPageDef(
      id: widget.existing?.id ?? store.newId(),
      name: name,
      builtinSourceIds: _builtin.toList(),
      componentModules: _modules.toList(),
    );
    final index = defs.indexWhere((d) => d.id == def.id);
    if (index >= 0) {
      defs[index] = def;
    } else {
      defs.add(def);
    }
    await saveCustomPageDefs(store, defs);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final components = importedComponentsOf(store);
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
          widget.existing == null ? '新建自定义页面' : '编辑自定义页面',
          style: TextStyle(color: pal.text),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          formField(context, '页面名称', _name),
          Text(
            '选择要在这个页面渲染的数据源（首页换源弹窗「自定义组件」分组切换到它）。',
            style: TextStyle(color: pal.textMuted, height: 1.55),
          ),
          for (final repo in builtinRepos) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 20, 0, 8),
              child: Text(
                repo.name,
                style: TextStyle(
                  color: pal.textMuted,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            GlassSurface(
              radius: 24,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Column(
                children: [
                  for (final source in dataSourcesOfRepo(repo.id))
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        source.name,
                        style: TextStyle(color: pal.text),
                      ),
                      subtitle: source.needsTmdbKey
                          ? Text(
                              '需要 TMDB Key',
                              style: TextStyle(color: pal.textMuted),
                            )
                          : null,
                      value: _builtin.contains(source.id),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          _builtin.add(source.id);
                        } else {
                          _builtin.remove(source.id);
                        }
                      }),
                    ),
                ],
              ),
            ),
          ],
          if (components.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 20, 0, 8),
              child: Text(
                '导入组件',
                style: TextStyle(
                  color: pal.textMuted,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            GlassSurface(
              radius: 24,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Column(
                children: [
                  for (final component in components)
                    for (final module in component.metadata.modules)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${component.name} · ${module.title}',
                          style: TextStyle(color: pal.text),
                        ),
                        value: _modules.contains(
                          '${component.id}:${module.functionName}',
                        ),
                        onChanged: (v) => setState(() {
                          final ref = '${component.id}:${module.functionName}';
                          if (v == true) {
                            _modules.add(ref);
                          } else {
                            _modules.remove(ref);
                          }
                        }),
                      ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 22),
          GlassActionButton(label: '保存', primary: true, onTap: _save),
        ],
      ),
    );
  }
}

// ---------------- 首页组件区与换源弹窗 ----------------

/// 首页渲染当前选中的自定义组件页面：每个数据源一行横滑海报。
class HomeComponentSection extends StatelessWidget {
  const HomeComponentSection({super.key});

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pageId = store.settings.homeComponentPageId;
    if (pageId.isEmpty) return const SizedBox.shrink();
    final def = customPageDefsOf(store)
        .where((d) => d.id == pageId)
        .firstOrNull;
    if (def == null) return const SizedBox.shrink();
    final pal = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 4),
          child: Text(
            def.name,
            style: TextStyle(
              color: pal.text,
              fontSize: 19,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        for (final sourceId in def.builtinSourceIds)
          if (builtinDataSourceById(sourceId) case final source?)
            if (dataSourceEnabled(store, source)) _BuiltinRow(source: source),
        for (final ref in def.componentModules) _ModuleRow(reference: ref),
      ],
    );
  }
}

class _BuiltinRow extends StatefulWidget {
  const _BuiltinRow({required this.source});
  final BuiltinDataSource source;
  @override
  State<_BuiltinRow> createState() => _BuiltinRowState();
}

class _BuiltinRowState extends State<_BuiltinRow> {
  late final Future<List<ComponentItem>> _future = builtinClientOf(
    AppScope.of(context),
  ).load(widget.source);

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
          child: GestureDetector(
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => BuiltinDataSourcePage(source: widget.source),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.source.name,
                    style: TextStyle(
                      color: pal.text,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Icon(Icons.chevron_right, color: pal.textMuted, size: 18),
              ],
            ),
          ),
        ),
        FutureBuilder<List<ComponentItem>>(
          future: _future,
          builder: (ctx, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const SizedBox(
                height: 80,
                child: Center(child: AppLoading()),
              );
            }
            if (snap.hasError) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  '${snap.error}',
                  style: TextStyle(color: pal.textMuted, fontSize: 12),
                ),
              );
            }
            final items = snap.data ?? const [];
            if (items.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  '暂无条目',
                  style: TextStyle(color: pal.textMuted, fontSize: 12),
                ),
              );
            }
            return SizedBox(
              height: 196,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: items.length.clamp(0, 20),
                separatorBuilder: (_, _) => const SizedBox(width: 14),
                itemBuilder: (ctx, i) => componentItemCard(ctx, items[i]),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _ModuleRow extends StatefulWidget {
  const _ModuleRow({required this.reference});
  final String reference;
  @override
  State<_ModuleRow> createState() => _ModuleRowState();
}

class _ModuleRowState extends State<_ModuleRow> {
  Future<List<ComponentItem>>? _future;
  String _title = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final store = AppScope.of(context);
      final parts = widget.reference.split(':');
      if (parts.length < 2) return;
      final component = importedComponentsOf(store)
          .where((c) => c.id == parts.first && c.enabled)
          .firstOrNull;
      final module = component?.metadata.modules
          .where((m) => m.functionName == parts.sublist(1).join(':'))
          .firstOrNull;
      if (component == null || module == null) return;
      setState(() {
        _title = '${component.name} · ${module.title}';
        _future = runWidgetModule(
          component: component,
          module: module,
          tmdbBridge: store.tmdbConfig.hasKey
              ? (path, p) => store.tmdbClient().getRaw(path, {
                  for (final e in p.entries) e.key: '${e.value}',
                })
              : null,
        );
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_future == null) return const SizedBox.shrink();
    final pal = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
          child: Text(
            _title,
            style: TextStyle(
              color: pal.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        FutureBuilder<List<ComponentItem>>(
          future: _future,
          builder: (ctx, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const SizedBox(
                height: 80,
                child: Center(child: AppLoading()),
              );
            }
            if (snap.hasError) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  '${snap.error}',
                  style: TextStyle(color: pal.textMuted, fontSize: 12),
                ),
              );
            }
            final items = snap.data ?? const [];
            return SizedBox(
              height: 196,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: items.length.clamp(0, 20),
                separatorBuilder: (_, _) => const SizedBox(width: 14),
                itemBuilder: (ctx, i) => componentItemCard(ctx, items[i]),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// 首页换源弹窗：我的资源 / 内置组件 / 自定义组件 三个分组。
Future<void> showHomeSourceSwitcher(BuildContext context) async {
  final store = AppScope.of(context);
  await showGlassSheet(
    context,
    title: '切换首页数据源',
    builder: (ctx) {
      final pal = ctx.pal;
      final defs = customPageDefsOf(store);
      Widget groupTitle(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 16, 0, 4),
        child: Text(
          title,
          style: TextStyle(
            color: pal.textMuted,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          groupTitle('我的资源'),
          if (store.sources.isEmpty)
            Text('还没有导入资源，去资源页添加。', style: TextStyle(color: pal.textMuted)),
          for (final source in store.sources.where((s) => s.enabled))
            SheetMenuItem(
              label: source.name,
              subtitle: source.type.label,
              icon: source.isCurrent
                  ? Icons.check_circle_rounded
                  : Icons.circle_outlined,
              onTap: () async {
                await store.setCurrent(source.id);
                if (ctx.mounted) Navigator.pop(ctx);
              },
            ),
          groupTitle('内置组件'),
          for (final repo in builtinRepos)
            if (repoEnabled(store, repo.id))
              SheetMenuItem(
                label: repo.name,
                subtitle: repo.description,
                icon: Icons.widgets_rounded,
                onTap: () {
                  Navigator.pop(ctx);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => BuiltinRepoPage(repo: repo),
                    ),
                  );
                },
              ),
          groupTitle('自定义组件'),
          SheetMenuItem(
            label: '不显示组件区',
            icon: store.settings.homeComponentPageId.isEmpty
                ? Icons.check_circle_rounded
                : Icons.circle_outlined,
            onTap: () async {
              store.settings.homeComponentPageId = '';
              await store.saveSettings();
              if (ctx.mounted) Navigator.pop(ctx);
            },
          ),
          for (final def in defs)
            SheetMenuItem(
              label: def.name,
              subtitle:
                  '${def.builtinSourceIds.length + def.componentModules.length} 个数据源',
              icon: store.settings.homeComponentPageId == def.id
                  ? Icons.check_circle_rounded
                  : Icons.dashboard_customize_rounded,
              onTap: () async {
                store.settings.homeComponentPageId = def.id;
                await store.saveSettings();
                if (ctx.mounted) Navigator.pop(ctx);
              },
            ),
          if (defs.isEmpty)
            Text(
              '还没有自定义页面，到设置 → 组件里新建。',
              style: TextStyle(color: pal.textMuted, fontSize: 12),
            ),
        ],
      );
    },
  );
}

/// 内置仓库数据源清单（启停 + 打开浏览），设置页与换源弹窗共用。
class BuiltinRepoPage extends StatelessWidget {
  const BuiltinRepoPage({super.key, required this.repo});
  final BuiltinRepo repo;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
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
        title: Text(repo.name, style: TextStyle(color: pal.text)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          GlassSurface(
            radius: 24,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Column(
              children: [
                for (final source in dataSourcesOfRepo(repo.id))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.dataset_rounded, color: pal.accent),
                    title: Text(source.name, style: TextStyle(color: pal.text)),
                    subtitle: Text(
                      source.needsTmdbKey
                          ? '内置 · 需要 TMDB Key'
                          : source.paramLabel.isNotEmpty
                          ? '内置 · 需填参数'
                          : '内置',
                      style: TextStyle(color: pal.textMuted),
                    ),
                    trailing: Switch(
                      value:
                          store.settings.componentDataSourcesEnabled[source
                              .id] ??
                          true,
                      onChanged: (v) async {
                        store.settings.componentDataSourcesEnabled[source.id] =
                            v;
                        await store.saveSettings();
                      },
                    ),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => BuiltinDataSourcePage(source: source),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
