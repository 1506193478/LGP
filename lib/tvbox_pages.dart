/// TVBox 页面：源详情（站点列表/启停/类型标注/解析器/spider 说明）、
/// CMS 站点浏览（分类/搜索/分页）、CMS 详情选集多线路 + 解析器选择。
library;

import 'package:flutter/material.dart';

import 'code_pages.dart';
import 'code_source.dart';
import 'glass.dart';
import 'models.dart';
import 'pages_main.dart';
import 'play_request.dart';
import 'player_page.dart';
import 'store.dart';
import 'tvbox_cms.dart';

Widget _appBar(BuildContext context, String title) {
  final pal = context.pal;
  return AppBar(
    backgroundColor: Colors.transparent,
    elevation: 0,
    leading: IconButton(
      icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
      onPressed: () => Navigator.pop(context),
    ),
    title: Text(title, style: TextStyle(color: pal.text)),
  );
}

Widget _note(BuildContext context, String text, {bool warn = false}) {
  final pal = context.pal;
  return Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: (warn ? pal.orange : pal.accent).withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(18),
    ),
    child: Text(text, style: TextStyle(color: pal.text, height: 1.55)),
  );
}

/// 播放一集：直链直接进播放器；网页地址先走 parse 解析层，
/// 失败明确提示换解析器/换线路（播放器内也可再选解析器）。
Future<void> playEpisodeWithParse(
  BuildContext context, {
  required PlayRequest request,
  required List<PlayLine> lines,
  required int lineIndex,
  required int episodeIndex,
  MediaItem? item,
  List<TvParse> parses = const [],
  String preferredParseName = '',
}) async {
  final store = AppScope.of(context);
  var effective = request;
  if (request.needsParse) {
    final usable = parses.where((p) => p.usable).toList();
    if (usable.isEmpty) {
      showToast(
        context,
        parses.isEmpty
            ? '这是网页地址，这个源没有解析器，播不了，可换一条直链线路'
            : '这是网页地址，配置里的解析器都是聚合/嗅探型（未接），可换一条直链线路',
      );
      return;
    }
    showToast(context, '网页地址，正在用解析器解析…');
    try {
      effective = await resolvePlayRequest(
        request,
        parses,
        lineName: lines.isEmpty ? '' : lines[lineIndex].name,
        preferredName: preferredParseName,
        httpClient: store.injectedHttpClient,
      );
    } on ParseException catch (e) {
      if (context.mounted) showToast(context, e.message);
      return;
    }
  }
  if (!context.mounted) return;
  await Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => PlayerPage(
        request: effective,
        lines: lines,
        lineIndex: lineIndex,
        episodeIndex: episodeIndex,
        item: item,
        parses: parses,
        preferredParseName: preferredParseName,
      ),
    ),
  );
}

/// 解析器选择行：自动（适配线路优先、失败依次换）或指定一个。
class ParseSelector extends StatelessWidget {
  const ParseSelector({
    super.key,
    required this.parses,
    required this.selectedName,
    required this.onChanged,
  });

  final List<TvParse> parses;

  /// '' = 自动。
  final String selectedName;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    if (parses.isEmpty) {
      return Text(
        '这个源没有解析器：网页地址的线路播不了，直链线路正常。',
        style: TextStyle(color: pal.textMuted, fontSize: 13, height: 1.5),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '解析器（网页地址先解析再播）',
          style: TextStyle(
            color: pal.text,
            fontSize: 15,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            GlassActionButton(
              label: '自动',
              primary: selectedName.isEmpty,
              onTap: () => onChanged(''),
            ),
            for (final parse in parses)
              GlassActionButton(
                label: parse.usable
                    ? parse.name
                    : '${parse.name} · ${parse.typeLabel}',
                primary: selectedName == parse.name,
                onTap: parse.usable
                    ? () => onChanged(parse.name)
                    : () => showToast(
                        context,
                        '「${parse.name}」是${parse.typeLabel}，依赖 Android WebView 嗅探，未接通',
                      ),
              ),
          ],
        ),
      ],
    );
  }
}

String? _resolveTvSiteUrl(String raw, SourceRecord source) {
  final value = raw.trim();
  if (value.isEmpty) return null;
  if (value.startsWith('http://') || value.startsWith('https://')) {
    return value;
  }
  final base = source.location.trim();
  if (base.startsWith('http://') || base.startsWith('https://')) {
    try {
      return Uri.parse(base).resolve(value).toString();
    } catch (_) {
      return null;
    }
  }
  return null;
}

/// 打开 TVBox 站点：CMS 直接浏览；JS/Py/PHP 拉取 api 代码并保存为
/// 可自动更新的代码源后进引擎；jar/远程/未知明确说明原因。
Future<void> openTvSite(
  BuildContext context, {
  required SourceRecord source,
  required TvSite site,
}) async {
  final kind = siteKindOf(site);
  if (kind.canBrowse) {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CmsSitePage(source: source, site: site),
      ),
    );
    return;
  }
  if (kind.isCode) {
    final store = AppScope.of(context);
    final type = kind.codeSourceType!;
    final api = _resolveTvSiteUrl(site.api, source);
    if (api == null) {
      showToast(context, '「${site.name}」的代码地址不是可拉取的 http(s) 地址，无法进引擎');
      return;
    }
    showToast(context, '正在拉取「${site.name}」代码源…');
    try {
      final code = await fetchText(api);
      var name = site.name.trim().isEmpty ? type.label : site.name.trim();
      final clash = store.sources
          .where((e) => e.type == type && e.name == name)
          .firstOrNull;
      if (clash != null && clash.location != api) {
        name = '$name（${source.name}）';
      }
      final rawExt = site.ext.trim();
      final ext =
          (rawExt.startsWith('./') ||
              rawExt.startsWith('../') ||
              rawExt.startsWith('/'))
          ? (_resolveTvSiteUrl(rawExt, source) ?? rawExt)
          : rawExt;
      final created = await saveCodeSource(
        store,
        type: type,
        name: name,
        origin: SourceOrigin.url,
        location: api,
        code: code,
        ext: ext,
      );
      if (!context.mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => CodeSourcePage(source: created)),
      );
    } on CodeSourceException catch (e) {
      if (context.mounted) {
        showToast(context, '「${site.name}」代码源不可用：${e.message}');
      }
    } catch (e) {
      if (context.mounted) showToast(context, '「${site.name}」代码拉取失败：$e');
    }
    return;
  }
  await showGlassSheet(
    context,
    title: site.name,
    builder: (ctx) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${kind.label} · type ${site.type}',
          style: TextStyle(color: ctx.pal.textMuted),
        ),
        const SizedBox(height: 12),
        Text(
          kind.unavailableReason,
          style: TextStyle(color: ctx.pal.text, height: 1.6),
        ),
      ],
    ),
  );
}

// ---------------- TVBox 源详情：站点列表 ----------------

class TvBoxSourcePage extends StatelessWidget {
  const TvBoxSourcePage({super.key, required this.source});
  final SourceRecord source;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final s =
        store.sources.where((e) => e.id == source.id).firstOrNull ?? source;
    final sites = store.sitesOf(s);
    final parses = store.parsesOf(s);
    final spiderNote = store.spiderNoteOf(s);
    final cmsCount = sites.where((e) => siteKindOf(e).canBrowse).length;
    final codeCount = sites.where((e) => siteKindOf(e).isCode).length;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: _appBar(context, s.name) as PreferredSizeWidget,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          Text(
            '${sites.length} 个站点 · $cmsCount 个 CMS · $codeCount 个代码源 · '
            '${s.searchableCount} 个可搜索 · ${parses.length} 个解析器',
            style: TextStyle(color: pal.textMuted, height: 1.6),
          ),
          if (spiderNote.isNotEmpty) ...[
            const SizedBox(height: 12),
            _note(context, spiderNote, warn: true),
          ],
          if (store.parsesAreLegacyCount(s)) ...[
            const SizedBox(height: 12),
            _note(
              context,
              '这份配置是旧版导入的，只存了解析器数量没存列表；'
              '重新导入一次配置即可补齐解析器。',
              warn: true,
            ),
          ],
          const SizedBox(height: 16),
          for (final site in sites) _siteTile(context, store, s, site),
          if (parses.isNotEmpty) ...[
            const SizedBox(height: 24),
            Text(
              '解析器',
              style: TextStyle(
                color: pal.text,
                fontSize: 17,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            for (final parse in parses)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  parse.usable ? Icons.link_rounded : Icons.link_off_rounded,
                  color: parse.usable ? pal.green : pal.textMuted,
                ),
                title: Text(parse.name, style: TextStyle(color: pal.text)),
                subtitle: Text(
                  '${parse.typeLabel}${parse.flags.isEmpty ? '' : ' · 适配 ${parse.flags.join('/')}'}',
                  style: TextStyle(color: pal.textMuted),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _siteTile(
    BuildContext context,
    AppStore store,
    SourceRecord source,
    TvSite site,
  ) {
    final pal = context.pal;
    final kind = siteKindOf(site);
    final enabled = store.isSiteEnabled(source, site);
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(
          kind.canBrowse
              ? Icons.dns_rounded
              : kind.isCode
              ? Icons.code_rounded
              : Icons.block_rounded,
          color: kind.canOpen ? pal.accent : pal.orange,
        ),
        title: Text(site.name, style: TextStyle(color: pal.text)),
        subtitle: Text(
          '${kind.label}${site.searchable ? ' · 可搜索' : ''}'
          '${kind.canBrowse
              ? ' · CMS 可浏览'
              : kind.isCode
              ? ' · 点进代码引擎'
              : ' · 不可浏览'}',
          style: TextStyle(color: pal.textMuted),
        ),
        trailing: Switch(
          value: enabled,
          onChanged: (v) => store.setSiteEnabled(source, site, v),
        ),
        onTap: () {
          if (!enabled) {
            showToast(context, '站点已停用，打开开关后再进');
            return;
          }
          openTvSite(context, source: source, site: site);
        },
      ),
    );
  }
}

// ---------------- CMS 站点浏览 ----------------

class CmsSitePage extends StatefulWidget {
  const CmsSitePage({super.key, required this.source, required this.site});
  final SourceRecord source;
  final TvSite site;
  @override
  State<CmsSitePage> createState() => _CmsSitePageState();
}

class _CmsSitePageState extends State<CmsSitePage> {
  final _search = TextEditingController();
  List<CmsCategory> _categories = const [];
  String _typeId = '';
  String _keyword = '';
  List<MediaItem> _items = const [];
  int _page = 1;
  int _pageCount = 1;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load(reset: true));
  }

  Future<void> _load({required bool reset}) async {
    final store = AppScope.of(context);
    final client = store.cmsClientFor(widget.source, widget.site);
    setState(() {
      if (reset) {
        _loading = true;
        _page = 1;
      } else {
        _loadingMore = true;
      }
      _error = null;
    });
    try {
      final nextPage = reset ? 1 : _page + 1;
      final result = _keyword.isNotEmpty
          ? await client.search(_keyword, page: nextPage)
          : _typeId.isEmpty
          ? await client.home(page: nextPage)
          : await client.category(_typeId, page: nextPage);
      if (!mounted) return;
      setState(() {
        if (result.categories.isNotEmpty) _categories = result.categories;
        _items = reset ? result.items : [..._items, ...result.items];
        _page = result.page;
        _pageCount = result.pageCount;
        _loading = false;
        _loadingMore = false;
      });
    } on CmsException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: _appBar(context, widget.site.name) as PreferredSizeWidget,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: GlassSurface(
              radius: 24,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: TextField(
                controller: _search,
                style: TextStyle(color: pal.text),
                decoration: InputDecoration(
                  border: InputBorder.none,
                  hintText: '在「${widget.site.name}」里搜片名',
                  hintStyle: TextStyle(color: pal.textMuted),
                  suffixIcon: IconButton(
                    icon: Icon(Icons.search_rounded, color: pal.textMuted),
                    onPressed: () {
                      setState(() => _keyword = _search.text.trim());
                      _load(reset: true);
                    },
                  ),
                ),
                onSubmitted: (v) {
                  setState(() => _keyword = v.trim());
                  _load(reset: true);
                },
              ),
            ),
          ),
          if (_categories.isNotEmpty)
            SizedBox(
              height: 54,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                itemCount: _categories.length + 1,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (ctx, i) {
                  if (i == 0) {
                    return GlassActionButton(
                      label: '全部',
                      primary: _typeId.isEmpty && _keyword.isEmpty,
                      onTap: () {
                        setState(() {
                          _typeId = '';
                          _keyword = '';
                          _search.clear();
                        });
                        _load(reset: true);
                      },
                    );
                  }
                  final cat = _categories[i - 1];
                  return GlassActionButton(
                    label: cat.name,
                    primary: _typeId == cat.id && _keyword.isEmpty,
                    onTap: () {
                      setState(() {
                        _typeId = cat.id;
                        _keyword = '';
                        _search.clear();
                      });
                      _load(reset: true);
                    },
                  );
                },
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
                      onTap: () => _load(reset: true),
                    ),
                  )
                : _items.isEmpty
                ? const EmptyState(message: '这里没有内容，换个分类或关键词试试。')
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 16,
                          crossAxisSpacing: 14,
                          childAspectRatio: 0.58,
                        ),
                    itemCount: _items.length + (_page < _pageCount ? 1 : 0),
                    itemBuilder: (ctx, i) {
                      if (i == _items.length) {
                        return Center(
                          child: GlassActionButton(
                            label: _loadingMore
                                ? '加载中…'
                                : '加载更多 $_page/$_pageCount',
                            onTap: _loadingMore
                                ? null
                                : () => _load(reset: false),
                          ),
                        );
                      }
                      final item = _items[i];
                      return GestureDetector(
                        onTap: () => Navigator.push(
                          ctx,
                          MaterialPageRoute(
                            builder: (_) => CmsDetailPage(
                              source: widget.source,
                              site: widget.site,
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
                              style: TextStyle(
                                color: pal.textMuted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

// ---------------- CMS 详情选集 ----------------

class CmsDetailPage extends StatefulWidget {
  const CmsDetailPage({
    super.key,
    required this.source,
    required this.site,
    required this.item,
  });
  final SourceRecord source;
  final TvSite site;
  final MediaItem item;
  @override
  State<CmsDetailPage> createState() => _CmsDetailPageState();
}

class _CmsDetailPageState extends State<CmsDetailPage> {
  MediaItem? _detail;
  bool _loading = false;
  String? _error;
  String _preferredParse = '';

  MediaItem get item => _detail ?? widget.item;

  @override
  void initState() {
    super.initState();
    // 列表条目常没有选集，详情按 ids 拉全。
    if (widget.item.vodPlayUrl.isEmpty && widget.item.vodId.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _fetchDetail());
    } else {
      _detail = widget.item;
    }
  }

  Future<void> _fetchDetail() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await AppScope.of(context)
          .cmsClientFor(widget.source, widget.site)
          .detail(widget.item.vodId);
      if (!mounted) return;
      setState(() {
        _detail = detail ?? widget.item;
        _loading = false;
        if (detail == null) _error = '站点没返回详情，先按列表信息展示';
      });
    } on CmsException catch (e) {
      if (!mounted) return;
      setState(() {
        _detail = widget.item;
        _loading = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final lines = playLinesOf(item);
    final parses = store.parsesOf(widget.source);
    final hasWebPage = lines.any(
      (line) => line.episodes.any(
        (ep) => detectStreamKind(ep.url) == StreamKind.webPage,
      ),
    );
    final history = store.userData.history
        .where((e) => e.userKey == item.userKey)
        .firstOrNull;
    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 300,
            pinned: true,
            backgroundColor: pal.bgDeep,
            leading: IconButton(
              icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
            actions: [
              IconButton(
                icon: Icon(
                  store.isFavorite(item.userKey)
                      ? Icons.favorite
                      : Icons.favorite_border,
                  color: store.isFavorite(item.userKey)
                      ? pal.red
                      : Colors.white,
                ),
                onPressed: () async {
                  await store.toggleFavorite(item.userKey);
                  if (context.mounted) {
                    showToast(
                      context,
                      store.isFavorite(item.userKey) ? '已收藏' : '已取消收藏',
                    );
                  }
                },
              ),
            ],
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  if (item.pic.startsWith('http'))
                    Image.network(
                      item.pic,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(color: pal.bgDeep),
                    )
                  else
                    Container(color: pal.bgDeep),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.transparent,
                          pal.bg.withValues(alpha: 0.92),
                        ],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ),
                    ),
                  ),
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: 18,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.title,
                          style: TextStyle(
                            color: pal.text,
                            fontSize: 27,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          [
                            item.typeName,
                            item.year,
                            item.remarks,
                            widget.site.name,
                          ].where((e) => e.isNotEmpty).join(' · '),
                          style: TextStyle(color: pal.textMuted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 50),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_loading) const Center(child: AppLoading()),
                  if (_error != null) ...[
                    Text(_error!, style: TextStyle(color: pal.orange)),
                    const SizedBox(height: 12),
                  ],
                  if (lines.isNotEmpty)
                    GlassActionButton(
                      label: history != null && history.positionSec > 0
                          ? '继续播放 ${history.episodeName}'
                          : '播放',
                      icon: Icons.play_arrow_rounded,
                      primary: true,
                      onTap: () => _play(context, lines, 0, 0, history),
                    ),
                  if (hasWebPage) ...[
                    const SizedBox(height: 18),
                    ParseSelector(
                      parses: parses,
                      selectedName: _preferredParse,
                      onChanged: (v) => setState(() => _preferredParse = v),
                    ),
                  ],
                  if (item.content.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    Text(
                      '简介',
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      item.content,
                      style: TextStyle(color: pal.textMuted, height: 1.65),
                    ),
                  ],
                  for (var li = 0; li < lines.length; li++) ...[
                    const SizedBox(height: 24),
                    Text(
                      '${lines[li].name} · ${lines[li].episodes.length} 集',
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final group in groupEpisodes(lines[li].episodes)) ...[
                      if (lines[li].episodes.length > 50)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8, top: 6),
                          child: Text(
                            group.$1,
                            style: TextStyle(color: pal.textMuted),
                          ),
                        ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final ep in group.$2)
                            GlassActionButton(
                              label: ep.name,
                              primary: history?.episodeName == ep.name,
                              onTap: () => _play(
                                context,
                                lines,
                                li,
                                lines[li].episodes.indexOf(ep),
                                history,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                  if (!_loading && lines.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 30),
                      child: EmptyState(message: '这个条目没有可解析的播放地址，换个站点试试。'),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _play(
    BuildContext context,
    List<PlayLine> lines,
    int line,
    int ep,
    HistoryEntry? history,
  ) {
    final episode = lines[line].episodes[ep];
    final start =
        (history != null &&
            history.episodeName == episode.name &&
            history.positionSec > 0)
        ? Duration(seconds: history.positionSec)
        : Duration.zero;
    playEpisodeWithParse(
      context,
      request: PlayRequest.direct(
        episode.url,
        title: item.title,
        episodeName: episode.name,
        sourceId: widget.source.id,
        vodId: item.vodId,
        poster: item.pic,
        startPosition: start,
      ),
      lines: lines,
      lineIndex: line,
      episodeIndex: ep,
      item: item,
      parses: AppScope.of(context).parsesOf(widget.source),
      preferredParseName: _preferredParse,
    );
  }
}
