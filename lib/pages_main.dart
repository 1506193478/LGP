/// 首页 / 发现 / 直播 / 设置 / 全局搜索 / 详情。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'code_pages.dart';
import 'code_source.dart';
import 'component_pages.dart';
import 'adaptive_color.dart';
import 'emby.dart';
import 'emby_pages.dart';
import 'epg.dart';
import 'epg_pages.dart';
import 'glass.dart';
import 'kazumi.dart';
import 'kazumi_pages.dart';
import 'l10n.dart';
import 'mini_player.dart';
import 'models.dart';
import 'parsers.dart';
import 'play_request.dart';
import 'player_page.dart';
import 'remote_keyboard.dart';
import 'store.dart';
import 'tmdb.dart';
import 'tmdb_pages.dart';
import 'tvbox_cms.dart';
import 'tvbox_pages.dart';
import 'trailer_preview.dart';
import 'tv_mode.dart';
import 'webdav.dart';
import 'webdav_pages.dart';

class Poster extends StatelessWidget {
  const Poster({super.key, required this.item, this.width = 112});
  final MediaItem item;
  final double width;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final hue = (item.title.hashCode % 360).abs().toDouble();
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        width: width,
        height: width * 1.42,
        child: item.pic.startsWith('http')
            ? Image.network(
                item.pic,
                headers: item.picHeaders.isEmpty ? null : item.picHeaders,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => _fallback(hue, pal),
                loadingBuilder: (_, child, progress) =>
                    progress == null ? child : _fallback(hue, pal),
              )
            : _fallback(hue, pal),
      ),
    );
  }

  Widget _fallback(double hue, Palette pal) {
    final c1 = HSLColor.fromAHSL(1, hue, 0.42, 0.30).toColor();
    final c2 = HSLColor.fromAHSL(1, (hue + 50) % 360, 0.45, 0.16).toColor();
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [c1, c2],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      padding: const EdgeInsets.all(10),
      alignment: Alignment.bottomLeft,
      child: Text(
        item.title,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w800,
          height: 1.25,
        ),
      ),
    );
  }
}

void openDetail(BuildContext context, MediaItem item) {
  Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => DetailPage(item: item)),
  );
}

class PageHeader extends StatelessWidget {
  const PageHeader({super.key, required this.title, this.trailing});
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                color: context.pal.text,
                fontSize: 32,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.message, this.action});
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.layers_outlined, size: 52, color: context.pal.textMuted),
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.pal.textMuted, height: 1.6),
            ),
            if (action != null) ...[const SizedBox(height: 18), action!],
          ],
        ),
      ),
    );
  }
}

// ---------------- 首页 ----------------

class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.onGoResources});
  final VoidCallback onGoResources;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final categories = store.itemsByCategory();
    final sortedCats = categories.entries.toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));
    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 110),
        children: [
          PageHeader(
            title: context.str.t('home'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: Icon(
                    Icons.swap_horiz_rounded,
                    color: pal.text,
                    size: 27,
                  ),
                  tooltip: '切换首页数据源',
                  onPressed: () => showHomeSourceSwitcher(context),
                ),
                IconButton(
                  icon: Icon(Icons.search_rounded, color: pal.text, size: 27),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SearchPage()),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: GlassSurface(
              radius: 26,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SearchPage()),
              ),
              child: Row(
                children: [
                  Icon(Icons.search, color: pal.textMuted),
                  const SizedBox(width: 10),
                  Text(
                    context.str.t('searchHint'),
                    style: TextStyle(color: pal.textMuted, fontSize: 15),
                  ),
                ],
              ),
            ),
          ),
          if (store.currentSource?.type == SourceType.emby)
            EmbyHomeSection(source: store.currentSource!),
          if (store.settings.homeTmdbData) const TmdbHomeSection(),
          const HomeComponentSection(),
          if (store.settings.homeCarousel && store.allItems.isNotEmpty) ...[
            const SizedBox(height: 18),
            _HomeCarousel(items: store.allItems.take(6).toList()),
          ],
          if (store.settings.homeLayout != 'categories' &&
              store.sources.isNotEmpty) ...[
            _sectionTitle(
              context,
              store.settings.homeLayout == 'platforms'
                  ? context.str.t('platforms')
                  : context.str.t('myResources'),
            ),
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: store.sources.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (ctx, i) {
                  final source = store.sources[i];
                  final limit = store.settings.homePlatformNameLimit;
                  final name = source.name.length > limit
                      ? '${source.name.substring(0, limit)}…'
                      : source.name;
                  return GlassActionButton(
                    label: name,
                    primary: source.isCurrent,
                    onTap: onGoResources,
                  );
                },
              ),
            ),
          ],
          if (store.userData.history.isNotEmpty) ...[
            _sectionTitle(context, context.str.t('continueWatching')),
            SizedBox(
              height: 196,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: store.userData.history.length,
                separatorBuilder: (_, _) => const SizedBox(width: 14),
                itemBuilder: (ctx, i) {
                  final h = store.userData.history[i];
                  final item = store.allItems
                      .where((e) => e.userKey == h.userKey)
                      .firstOrNull;
                  return GestureDetector(
                    onTap: () async {
                      if (item != null) {
                        openDetail(ctx, item);
                        return;
                      }
                      final source = store.sources
                          .where((e) => e.id == h.sourceId)
                          .firstOrNull;
                      if (source != null &&
                          source.type == SourceType.webdav &&
                          h.locator.isNotEmpty) {
                        try {
                          final client = await store.webDavClient(source);
                          final parent = h.locator.substring(
                            0,
                            h.locator.lastIndexOf('/') + 1,
                          );
                          final siblings = await client.list(parent);
                          final entry = siblings
                              .where((e) => e.href == h.locator)
                              .firstOrNull;
                          if (!ctx.mounted) return;
                          if (entry != null) {
                            Navigator.push(
                              ctx,
                              MaterialPageRoute(
                                builder: (_) => WebDavFileDetailPage(
                                  source: source,
                                  entry: entry,
                                  siblings: siblings,
                                ),
                              ),
                            );
                          } else {
                            Navigator.push(
                              ctx,
                              MaterialPageRoute(
                                builder: (_) => WebDavBrowserPage(
                                  source: source,
                                  initialPath: parent,
                                ),
                              ),
                            );
                          }
                        } on WebDavException catch (e) {
                          if (ctx.mounted) showToast(ctx, e.message);
                        }
                        return;
                      }
                      if (ctx.mounted) showToast(ctx, '该条目已不在当前源中');
                    },
                    child: SizedBox(
                      width: 112,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (item != null)
                            Poster(item: item)
                          else if (h.poster.startsWith('http'))
                            ClipRRect(
                              borderRadius: BorderRadius.circular(16),
                              child: Image.network(
                                h.poster,
                                width: 112,
                                height: 159,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => Container(
                                  width: 112,
                                  height: 159,
                                  color: pal.surfaceAlt,
                                ),
                              ),
                            )
                          else
                            Container(
                              width: 112,
                              height: 159,
                              decoration: BoxDecoration(
                                color: pal.surfaceAlt,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Icon(
                                Icons.movie_outlined,
                                color: pal.textMuted,
                                size: 36,
                              ),
                            ),
                          const SizedBox(height: 6),
                          LinearProgressIndicator(
                            value: h.progress,
                            minHeight: 4,
                            color: pal.accent,
                            backgroundColor: pal.surfaceAlt,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${h.title} ${h.episodeName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: pal.text, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
          if (sortedCats.isEmpty &&
              store.currentSource?.type != SourceType.emby)
            Padding(
              padding: const EdgeInsets.only(top: 60),
              child: EmptyState(
                message: context.str.t('noSourcesYet'),
                action: GlassActionButton(
                  label: context.str.t('goAddResources'),
                  primary: true,
                  onTap: onGoResources,
                ),
              ),
            )
          else if (sortedCats.isNotEmpty)
            for (final cat in sortedCats.take(8)) ...[
              _sectionTitle(context, '${cat.key} · ${cat.value.length}'),
              SizedBox(
                height: 196,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: cat.value.length.clamp(0, 30),
                  separatorBuilder: (_, _) => const SizedBox(width: 14),
                  itemBuilder: (ctx, i) {
                    final item = cat.value[i];
                    return GestureDetector(
                      onTap: () => openDetail(ctx, item),
                      child: SizedBox(
                        width: 112,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Poster(item: item),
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
                      ),
                    );
                  },
                ),
              ),
            ],
        ],
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
    child: Text(
      title,
      style: TextStyle(
        color: context.pal.text,
        fontSize: 19,
        fontWeight: FontWeight.w800,
      ),
    ),
  );
}

/// 首页轮播：当前页静音预告预览（失败保留海报），
/// 自适应颜色开启时按当前海报主色调首页强调色。
class _HomeCarousel extends StatefulWidget {
  const _HomeCarousel({required this.items});
  final List<MediaItem> items;

  @override
  State<_HomeCarousel> createState() => _HomeCarouselState();
}

class _HomeCarouselState extends State<_HomeCarousel> {
  int _page = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onPage(0));
  }

  void _onPage(int i) {
    if (!mounted || i >= widget.items.length) return;
    setState(() => _page = i);
    final store = AppScope.of(context);
    if (store.settings.adaptiveColor) {
      final item = widget.items[i];
      updateAdaptiveColorFromPoster(
        item.pic,
        headers: item.picHeaders,
        httpClient: store.injectedHttpClient,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    return SizedBox(
      height: 190,
      child: PageView.builder(
        controller: PageController(viewportFraction: 0.88),
        itemCount: widget.items.length,
        onPageChanged: _onPage,
        itemBuilder: (ctx, i) {
          final item = widget.items[i];
          // 已刮削可靠匹配时用 TMDB id 拉预告；否则 Bilibili 按片名搜。
          final scrape =
              store.tmdbCache[tmdbCacheKey(
                item.title,
                year: int.tryParse(item.year),
              )];
          final tmdbId = (scrape != null && scrape.reliable)
              ? scrape.title.id
              : null;
          return FocusableTap(
            onTap: () => openDetail(ctx, item),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(26),
                color: pal.surfaceAlt,
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  TrailerPreview(
                    title: item.title,
                    tmdbId: tmdbId,
                    mediaType: scrape?.title.mediaType ?? 'movie',
                    posterUrl: item.pic,
                    posterHeaders: item.picHeaders,
                    active: i == _page,
                  ),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.72),
                        ],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ),
                    ),
                  ),
                  Positioned(
                    left: 18,
                    right: 18,
                    bottom: 16,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 21,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        Text(
                          '${item.typeName} · ${item.year} · ${item.remarks}',
                          style: const TextStyle(color: Colors.white70),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

// ---------------- 发现 ----------------

class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key});
  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  String? _category;
  final _searchController = TextEditingController();
  List<MediaItem>? _searchResults;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final categories = store.itemsByCategory();
    final cats = categories.keys.toList()
      ..sort((a, b) => categories[b]!.length.compareTo(categories[a]!.length));
    _category ??= cats.firstOrNull;
    final items =
        _searchResults ??
        (_category == null
            ? const <MediaItem>[]
            : categories[_category] ?? const <MediaItem>[]);
    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PageHeader(title: context.str.t('discover')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: GlassSurface(
              radius: 26,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: TextField(
                controller: _searchController,
                style: TextStyle(color: pal.text),
                decoration: InputDecoration(
                  border: InputBorder.none,
                  icon: Icon(Icons.search, color: pal.textMuted),
                  hintText: '在我的源里搜片名',
                  hintStyle: TextStyle(color: pal.textMuted),
                ),
                onSubmitted: (q) {
                  final query = q.trim();
                  setState(() {
                    _searchResults = query.isEmpty
                        ? null
                        : store.allItems
                              .where((e) => e.title.contains(query))
                              .toList();
                  });
                  if (_searchResults != null && _searchResults!.isEmpty) {
                    showToast(context, '我的源里还没有这部作品');
                  }
                },
              ),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              'TMDB 热门/电影/剧集/搜索在上方；下方是本地分类浏览。',
              style: TextStyle(color: pal.textMuted, fontSize: 12),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 42,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: cats.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (ctx, i) => GlassActionButton(
                label: cats[i],
                primary: _searchResults == null && cats[i] == _category,
                onTap: () => setState(() {
                  _category = cats[i];
                  _searchResults = null;
                }),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 110),
              children: [
                const TmdbDiscoverSection(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
                  child: Text(
                    '本地分类',
                    style: TextStyle(
                      color: pal.text,
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 30),
                    child: EmptyState(message: '暂无内容，先到资源页导入 db 片库。'),
                  )
                else
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 16,
                          crossAxisSpacing: 14,
                          childAspectRatio: 0.58,
                        ),
                    itemCount: items.length,
                    itemBuilder: (ctx, i) {
                      final item = items[i];
                      return GestureDetector(
                        onTap: () => openDetail(ctx, item),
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
                              '${store.sourceName(item.sourceId)} · ${item.year}',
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
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------- 直播 ----------------

class LivePage extends StatefulWidget {
  const LivePage({super.key});
  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  String? _group;

  @override
  void initState() {
    super.initState();
    EpgManager.instance.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    });
    EpgManager.instance.addListener(_onEpgChanged);
  }

  @override
  void dispose() {
    EpgManager.instance.removeListener(_onEpgChanged);
    super.dispose();
  }

  void _onEpgChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final groups = groupChannels(store.allChannels);
    final groupNames = groups.keys.toList();
    _group ??= groupNames.firstOrNull;
    final channels = _group == null
        ? const <LiveChannel>[]
        : groups[_group] ?? const [];
    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PageHeader(
            title: context.str.t('live'),
            trailing: IconButton(
              icon: Icon(Icons.calendar_month_rounded, color: pal.accent),
              tooltip: 'EPG 节目单',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const EpgManagePage()),
              ),
            ),
          ),
          if (groupNames.isEmpty)
            const Expanded(
              child: EmptyState(message: '还没有直播频道。\n到资源页添加 M3U/TXT 直播列表。'),
            )
          else ...[
            SizedBox(
              height: 42,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: groupNames.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (ctx, i) => GlassActionButton(
                  label: '${groupNames[i]} ${groups[groupNames[i]]!.length}',
                  primary: groupNames[i] == _group,
                  onTap: () => setState(() => _group = groupNames[i]),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 110),
                itemCount: channels.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (ctx, i) {
                  final ch = channels[i];
                  return GlassSurface(
                    radius: 20,
                    padding: const EdgeInsets.all(14),
                    onTap: () => Navigator.push(
                      ctx,
                      MaterialPageRoute(
                        builder: (_) => PlayerPage(
                          request: PlayRequest.direct(
                            ch.url,
                            title: ch.name,
                            episodeName: ch.group,
                            sourceId: ch.sourceId,
                            isLive: true,
                          ),
                        ),
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: pal.orange.withValues(alpha: 0.22),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(Icons.live_tv_rounded, color: pal.orange),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                ch.name,
                                style: TextStyle(
                                  color: pal.text,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                '${ch.group} · ${store.sourceName(ch.sourceId)}',
                                style: TextStyle(
                                  color: pal.textMuted,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.list_alt_rounded,
                            color: pal.textMuted,
                          ),
                          tooltip: '节目单',
                          onPressed: () => Navigator.push(
                            ctx,
                            MaterialPageRoute(
                              builder: (_) => ChannelGuidePage(channel: ch),
                            ),
                          ),
                        ),
                        Icon(Icons.play_arrow_rounded, color: pal.accent),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------- 全局搜索 ----------------

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  String _query = '';
  final _controller = TextEditingController();

  void _setQuery(String v) {
    _controller.text = v;
    _controller.selection = TextSelection.collapsed(offset: v.length);
    setState(() => _query = v);
    _scheduleEmbySearch(v);
  }

  List<EmbyItem> _embyResults = const [];
  bool _searchingEmby = false;
  List<CmsSearchHit> _cmsResults = const [];
  List<KazumiAggregateHit> _kazumiResults = const [];
  List<(SourceRecord, MediaItem)> _codeResults = const [];
  bool _searchingRemote = false;
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _scheduleEmbySearch(String q) {
    _debounce?.cancel();
    final store = AppScope.of(context);
    final scopeAllowsEmby =
        !store.settings.aggregateSearch ||
        store.settings.aggregateScope == 'emby';
    // 聚合范围 TVBox·Py（或未开聚合的全局搜索）真搜 CMS、Kazumi 与代码源。
    final scopeAllowsTvBox =
        !store.settings.aggregateSearch ||
        store.settings.aggregateScope == 'tvboxPy';
    final keyword = q.trim();
    if (keyword.length < 2) {
      setState(() {
        _embyResults = const [];
        _cmsResults = const [];
        _kazumiResults = const [];
        _codeResults = const [];
        _searchingEmby = false;
        _searchingRemote = false;
      });
      return;
    }
    setState(() {
      _searchingEmby = scopeAllowsEmby && store.embySources.isNotEmpty;
      _searchingRemote = scopeAllowsTvBox;
      if (!scopeAllowsEmby) _embyResults = const [];
      if (!scopeAllowsTvBox) {
        _cmsResults = const [];
        _kazumiResults = const [];
        _codeResults = const [];
      }
    });
    _debounce = Timer(const Duration(milliseconds: 600), () async {
      final embyFuture = scopeAllowsEmby && store.embySources.isNotEmpty
          ? store.searchEmby(keyword)
          : Future.value(const <EmbyItem>[]);
      final cmsFuture = scopeAllowsTvBox
          ? store.searchTvBoxCms(keyword)
          : Future.value(const <CmsSearchHit>[]);
      final kazumiFuture = scopeAllowsTvBox
          ? store.searchKazumi(keyword)
          : Future.value(const <KazumiAggregateHit>[]);
      final codeFuture = scopeAllowsTvBox
          ? _searchCodeSources(store, keyword)
          : Future.value(const <(SourceRecord, MediaItem)>[]);
      final emby = await embyFuture;
      final cms = await cmsFuture;
      final kazumi = await kazumiFuture;
      final code = await codeFuture;
      if (!mounted || _query.trim() != keyword) return;
      setState(() {
        _embyResults = emby;
        _cmsResults = cms;
        _kazumiResults = kazumi;
        _codeResults = code;
        _searchingEmby = false;
        _searchingRemote = false;
      });
    });
  }

  /// 聚合搜索代码源：启用中的 JS/Py/PHP 源并行真搜，单源失败不拖垮整体。
  Future<List<(SourceRecord, MediaItem)>> _searchCodeSources(
    AppStore store,
    String keyword,
  ) async {
    final targets = store.sources
        .where((e) => e.enabled && isCodeSource(e.type))
        .toList();
    final results = await Future.wait([
      for (final source in targets)
        () async {
          CodeSourceEngine? engine;
          try {
            engine = engineForSource(store, source);
            final page = await engine
                .search(keyword)
                .timeout(const Duration(seconds: 15));
            return [for (final item in page.items.take(20)) (source, item)];
          } catch (_) {
            return const <(SourceRecord, MediaItem)>[];
          } finally {
            await engine?.dispose();
          }
        }(),
    ]);
    return [for (final list in results) ...list];
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final q = _query.trim();
    // 聚合搜索：只聚合与当前资源同类（Emby / TVBox·Py）。
    bool inScope(String sourceId) {
      if (!store.settings.aggregateSearch) return true;
      final source = store.sources.where((e) => e.id == sourceId).firstOrNull;
      if (source == null) return false;
      if (store.settings.aggregateScope == 'emby') {
        return source.type == SourceType.emby;
      }
      return source.type == SourceType.tvbox ||
          source.type == SourceType.codeJs ||
          source.type == SourceType.codePy ||
          source.type == SourceType.codePhp ||
          source.type == SourceType.dbLibrary ||
          source.type == SourceType.kazumi ||
          source.type == SourceType.pasteConfig;
    }

    final items = q.isEmpty
        ? const <MediaItem>[]
        : store.allItems
              .where(
                (e) =>
                    PinyinTable.instance.titleMatches(e.title, q) &&
                    inScope(e.sourceId),
              )
              .toList();
    final channels = q.isEmpty
        ? const <LiveChannel>[]
        : store.allChannels
              .where((e) => e.name.contains(q) && inScope(e.sourceId))
              .toList();
    final sites = <(SourceRecord, TvSite)>[
      if (q.isNotEmpty)
        for (final s in store.sources)
          for (final site in store.sitesOf(s))
            if (site.name.contains(q)) (s, site),
    ];
    return Scaffold(
      backgroundColor: pal.bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconButton(
                  icon: Icon(Icons.arrow_back_ios_new, color: pal.text),
                  onPressed: () => Navigator.pop(context),
                ),
                Expanded(
                  child: GlassSurface(
                    radius: 26,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: TextField(
                      controller: _controller,
                      autofocus: !store.settings.remoteKeyboard,
                      style: TextStyle(color: pal.text),
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        hintText: context.str.t('searchPlaceholder'),
                        hintStyle: TextStyle(color: pal.textMuted),
                      ),
                      onChanged: (v) {
                        setState(() => _query = v);
                        _scheduleEmbySearch(v);
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 16),
              ],
            ),
            if (store.settings.platformListLayout == 'topRow' &&
                store.sources.isNotEmpty) ...[
              const SizedBox(height: 12),
              SizedBox(
                height: 42,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: store.sources.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (ctx, i) => GlassActionButton(
                    label: store.sources[i].name,
                    primary: store.sources[i].isCurrent,
                    onTap: () async {
                      await store.setCurrent(store.sources[i].id);
                      setState(() {});
                    },
                  ),
                ),
              ),
            ],
            if (store.settings.remoteKeyboard)
              RemoteKeyboard(
                titles: [for (final e in store.allItems) e.title],
                onText: (ch) => _setQuery(_query + ch),
                onBackspace: () => _setQuery(
                  _query.isEmpty ? '' : _query.substring(0, _query.length - 1),
                ),
                onClear: () => _setQuery(''),
                onPickTitle: _setQuery,
              ),
            const SizedBox(height: 12),
            Expanded(
              child: q.isEmpty
                  ? const EmptyState(
                      message: '搜索 db 片库、Emby、直播频道、TVBox CMS、Kazumi 规则与 JS/Py/PHP 代码源。',
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 40),
                      children: [
                        if (items.isNotEmpty) ...[
                          _title(
                            context,
                            '${context.str.t('movies')} ${items.length}',
                          ),
                          for (final item in items.take(60))
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Poster(item: item, width: 44),
                              title: Text(
                                item.title,
                                style: TextStyle(color: pal.text),
                              ),
                              subtitle: Text(
                                '${store.sourceName(item.sourceId)} · ${item.typeName} · ${item.year}',
                                style: TextStyle(color: pal.textMuted),
                              ),
                              onTap: () => openDetail(context, item),
                            ),
                        ],
                        if (_searchingEmby)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Center(child: AppLoading()),
                          ),
                        if (_embyResults.isNotEmpty) ...[
                          _title(context, 'Emby ${_embyResults.length}'),
                          for (final item in _embyResults.take(60))
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading:
                                  store.embyClientFor(item.sourceId) == null
                                  ? const Icon(Icons.movie_outlined)
                                  : EmbyPoster(
                                      client: store.embyClientFor(
                                        item.sourceId,
                                      )!,
                                      item: item,
                                      width: 44,
                                    ),
                              title: Text(
                                item.isEpisode && item.seriesName.isNotEmpty
                                    ? '${item.seriesName} ${item.episodeLabel}'
                                    : item.name,
                                style: TextStyle(color: pal.text),
                              ),
                              subtitle: Text(
                                '${store.sourceName(item.sourceId)} · ${item.type} · ${item.metaLine}',
                                style: TextStyle(color: pal.textMuted),
                              ),
                              onTap: () {
                                final source = store.sources
                                    .where((e) => e.id == item.sourceId)
                                    .firstOrNull;
                                if (source != null) {
                                  openEmbyDetail(context, source, item);
                                }
                              },
                            ),
                        ],
                        if (_searchingRemote)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Center(child: AppLoading()),
                          ),
                        if (_cmsResults.isNotEmpty) ...[
                          _title(context, 'TVBox 站点结果 ${_cmsResults.length}'),
                          for (final hit in _cmsResults.take(60))
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Poster(item: hit.item, width: 44),
                              title: Text(
                                hit.item.title,
                                style: TextStyle(color: pal.text),
                              ),
                              subtitle: Text(
                                '${hit.site.name} · ${hit.item.typeName} · ${hit.item.year} ${hit.item.remarks}',
                                style: TextStyle(color: pal.textMuted),
                              ),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => CmsDetailPage(
                                    source: hit.source,
                                    site: hit.site,
                                    item: hit.item,
                                  ),
                                ),
                              ),
                            ),
                        ],
                        if (_kazumiResults.isNotEmpty) ...[
                          _title(
                            context,
                            'Kazumi 规则结果 ${_kazumiResults.length}',
                          ),
                          for (final hit in _kazumiResults.take(60))
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                Icons.auto_awesome_rounded,
                                color: pal.red,
                              ),
                              title: Text(
                                hit.hit.title,
                                style: TextStyle(color: pal.text),
                              ),
                              subtitle: Text(
                                'Kazumi · ${hit.entry.rule.name}',
                                style: TextStyle(color: pal.textMuted),
                              ),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => KazumiDetailPage(
                                    source: hit.source,
                                    entry: hit.entry,
                                    hit: hit.hit,
                                  ),
                                ),
                              ),
                            ),
                        ],
                        if (_codeResults.isNotEmpty) ...[
                          _title(context, '代码源结果 ${_codeResults.length}'),
                          for (final (source, item) in _codeResults.take(60))
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Poster(item: item, width: 44),
                              title: Text(
                                item.title,
                                style: TextStyle(color: pal.text),
                              ),
                              subtitle: Text(
                                '${source.name} · ${source.type.label}'
                                '${item.typeName.isEmpty ? '' : ' · ${item.typeName}'}'
                                '${item.year.isEmpty ? '' : ' · ${item.year}'}'
                                '${item.remarks.isEmpty ? '' : ' ${item.remarks}'}',
                                style: TextStyle(color: pal.textMuted),
                              ),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => _CodeAggregateDetailPage(
                                    source: source,
                                    item: item,
                                  ),
                                ),
                              ),
                            ),
                        ],
                        if (channels.isNotEmpty) ...[
                          _title(
                            context,
                            '${context.str.t('liveChannels')} ${channels.length}',
                          ),
                          for (final ch in channels.take(40))
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                Icons.live_tv_rounded,
                                color: pal.orange,
                              ),
                              title: Text(
                                ch.name,
                                style: TextStyle(color: pal.text),
                              ),
                              subtitle: Text(
                                '${ch.group} · ${store.sourceName(ch.sourceId)}',
                                style: TextStyle(color: pal.textMuted),
                              ),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => PlayerPage(
                                    request: PlayRequest.direct(
                                      ch.url,
                                      title: ch.name,
                                      episodeName: ch.group,
                                      sourceId: ch.sourceId,
                                      isLive: true,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                        if (sites.isNotEmpty) ...[
                          _title(context, 'TVBox 站点 ${sites.length}'),
                          for (final (source, site) in sites)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                siteKindOf(site).canBrowse
                                    ? Icons.dns_rounded
                                    : siteKindOf(site).isCode
                                    ? Icons.code_rounded
                                    : Icons.block_rounded,
                                color: siteKindOf(site).canOpen
                                    ? pal.accent
                                    : pal.orange,
                              ),
                              title: Text(
                                site.name,
                                style: TextStyle(color: pal.text),
                              ),
                              subtitle: Text(
                                '${source.name} · ${siteKindOf(site).label}'
                                '${siteKindOf(site).isCode ? ' · 点进代码引擎' : ''}',
                                style: TextStyle(color: pal.textMuted),
                              ),
                              onTap: () => openTvSite(
                                context,
                                source: source,
                                site: site,
                              ),
                            ),
                        ],
                        if (items.isEmpty &&
                            channels.isEmpty &&
                            sites.isEmpty &&
                            _embyResults.isEmpty &&
                            _cmsResults.isEmpty &&
                            _kazumiResults.isEmpty &&
                            _codeResults.isEmpty &&
                            !_searchingEmby &&
                            !_searchingRemote)
                          Padding(
                            padding: const EdgeInsets.only(top: 60),
                            child: EmptyState(
                              message: context.str.t('searchNoResult'),
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _title(BuildContext context, String t) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Text(
      t,
      style: TextStyle(
        color: context.pal.text,
        fontSize: 17,
        fontWeight: FontWeight.w800,
      ),
    ),
  );
}

/// 聚合搜索点进代码源详情：本页持有引擎，退出时释放 JS 会话。
class _CodeAggregateDetailPage extends StatefulWidget {
  const _CodeAggregateDetailPage({required this.source, required this.item});
  final SourceRecord source;
  final MediaItem item;
  @override
  State<_CodeAggregateDetailPage> createState() =>
      _CodeAggregateDetailPageState();
}

class _CodeAggregateDetailPageState extends State<_CodeAggregateDetailPage> {
  CodeSourceEngine? _engine;
  String? _error;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    try {
      _engine = engineForSource(AppScope.of(context), widget.source);
    } catch (e) {
      _error = '$e';
    }
  }

  @override
  void dispose() {
    _engine?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final engine = _engine;
    if (engine != null) {
      return CodeDetailPage(
        engine: engine,
        source: widget.source,
        item: widget.item,
      );
    }
    return Scaffold(
      backgroundColor: context.pal.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: context.pal.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          widget.item.title,
          style: TextStyle(color: context.pal.text),
        ),
      ),
      body: EmptyState(message: _error ?? '代码源引擎创建失败'),
    );
  }
}

// ---------------- 详情 ----------------

class DetailPage extends StatefulWidget {
  const DetailPage({super.key, required this.item});
  final MediaItem item;
  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  TmdbCacheEntry? _scrape;
  String? _scrapeNote;
  bool _scraping = false;
  // 小窗播放状态（详情页点选集 = 小窗播放时）。
  PlayRequest? _miniRequest;
  int _miniLine = 0;
  int _miniEpisode = 0;
  MediaItem get item => widget.item;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _runScrape());
  }

  Future<void> _runScrape({bool force = false}) async {
    final store = AppScope.of(context);
    if (!store.settings.tmdbScrapeEnabled) {
      setState(() => _scrapeNote = 'TMDB 刮削已关闭（设置 → TMDB），不请求');
      return;
    }
    if (!store.tmdbConfig.hasKey) {
      setState(() => _scrapeNote = '未填 TMDB API Key，刮削未开启');
      return;
    }
    setState(() => _scraping = true);
    try {
      final entry = await store.scrapeTitle(
        item.title,
        year: int.tryParse(item.year),
        force: force,
      );
      if (!mounted) return;
      setState(() {
        _scrape = entry;
        _scraping = false;
        _scrapeNote = entry == null
            ? 'TMDB 没找到可靠匹配，保留源信息'
            : entry.reliable
            ? '已刮削 TMDB（置信度 ${(entry.confidence * 100).round()}%）'
            : '匹配不确定（置信度 ${(entry.confidence * 100).round()}%），保留源信息';
      });
    } on TmdbException catch (e) {
      if (mounted) {
        setState(() {
          _scraping = false;
          _scrapeNote = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final lines = playLinesOf(item);
    final reliable = _scrape != null && _scrape!.reliable;
    final backdrop = reliable
        ? store.tmdbConfig.imageUrl(_scrape!.title.backdropPath, size: 'w780')
        : '';
    final overview = reliable && _scrape!.title.overview.isNotEmpty
        ? _scrape!.title.overview
        : item.content;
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
                  // 静音预告预览（失败保留海报/背景图）。
                  TrailerPreview(
                    title: item.title,
                    tmdbId: reliable ? _scrape!.title.id : null,
                    mediaType: _scrape?.title.mediaType ?? 'movie',
                    posterUrl: backdrop.isNotEmpty ? backdrop : item.pic,
                    posterHeaders: item.picHeaders,
                  ),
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
                            store.sourceName(item.sourceId),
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
                  if (_miniRequest != null) ...[
                    MiniPlayer(
                      request: _miniRequest!,
                      lines: lines,
                      lineIndex: _miniLine,
                      episodeIndex: _miniEpisode,
                      onClose: () => setState(() => _miniRequest = null),
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (lines.isNotEmpty)
                    GlassActionButton(
                      label: history != null && history.positionSec > 0
                          ? '继续播放 ${history.episodeName}'
                          : context.str.t('play'),
                      icon: Icons.play_arrow_rounded,
                      primary: true,
                      onTap: () => _play(context, lines, 0, 0, history),
                    ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _scraping ? 'TMDB 刮削中…' : (_scrapeNote ?? ''),
                          style: TextStyle(color: pal.textMuted, fontSize: 13),
                        ),
                      ),
                      GlassActionButton(
                        label: '重新刮削',
                        onTap: _scraping ? null : () => _runScrape(force: true),
                      ),
                    ],
                  ),
                  if (overview.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    Text(
                      context.str.t('overview'),
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      overview,
                      style: TextStyle(color: pal.textMuted, height: 1.65),
                    ),
                  ],
                  if (reliable && _scrape!.title.cast.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      '${context.str.t('cast')}：${_scrape!.title.cast.join('、')}',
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
                  if (lines.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 30),
                      child: EmptyState(message: '这个条目没有可解析的播放地址。'),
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
    final store = AppScope.of(context);
    final source = store.sources
        .where((e) => e.id == item.sourceId)
        .firstOrNull;
    final request = PlayRequest.direct(
      episode.url,
      title: item.title,
      episodeName: episode.name,
      sourceId: item.sourceId,
      vodId: item.vodId,
      poster: item.pic,
      startPosition: start,
    );
    // 详情页点选集：小窗播放 = 页内嵌小窗；全屏 = 解析层后进播放器。
    if (store.settings.detailEpisodeTap == 'smallWindow' &&
        !request.needsParse) {
      setState(() {
        _miniRequest = request;
        _miniLine = line;
        _miniEpisode = ep;
      });
      return;
    }
    playEpisodeWithParse(
      context,
      request: request,
      lines: lines,
      lineIndex: line,
      episodeIndex: ep,
      item: item,
      parses: source == null ? const [] : store.parsesOf(source),
    );
  }
}
