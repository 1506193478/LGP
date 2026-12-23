/// TMDB 页面：发现（热门/电影/剧集/搜索）、详情、在我的源里搜。
/// 无 Key 时明确引导去设置填 Key，不假装有数据。
library;

import 'dart:io';

import 'package:flutter/material.dart';

import 'emby_pages.dart';
import 'glass.dart';
import 'media_name.dart';
import 'models.dart';
import 'pages_main.dart' show EmptyState, openDetail;
import 'player_page.dart';
import 'play_request.dart';
import 'settings_pages.dart' show TmdbSettingsPage;
import 'l10n.dart';
import 'tmdb.dart';
import 'trailer_preview.dart';

class TmdbPoster extends StatelessWidget {
  const TmdbPoster({
    super.key,
    required this.title,
    this.width = 112,
    this.cacheEntry,
  });
  final TmdbTitle title;
  final double width;
  final TmdbCacheEntry? cacheEntry;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final hue = (title.title.hashCode % 360).abs().toDouble();
    Widget fallback() {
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
          title.title,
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

    Widget image;
    final localFile = cacheEntry?.posterFile ?? '';
    if (localFile.isNotEmpty && File(localFile).existsSync()) {
      image = Image.file(
        File(localFile),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback(),
      );
    } else {
      final url = store.tmdbConfig.imageUrl(title.posterPath);
      image = url.isEmpty
          ? fallback()
          : Image.network(
              url,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => fallback(),
              loadingBuilder: (_, child, progress) =>
                  progress == null ? child : fallback(),
            );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        width: width,
        height: width * 1.42,
        child: Stack(
          fit: StackFit.expand,
          children: [
            image,
            if (title.rating > 0)
              Positioned(
                left: 8,
                top: 8,
                child: Text(
                  title.rating.toStringAsFixed(1),
                  style: TextStyle(
                    color: pal.accent,
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                    shadows: const [Shadow(color: Colors.black, blurRadius: 6)],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 在我的源里搜一部 TMDB 作品：db 条目 / Emby / TVBox 站点 / 直播频道。
/// 找到出片源卡可点进详情，没找到明确提示。
Future<void> searchInMySources(BuildContext context, TmdbTitle title) async {
  final store = AppScope.of(context);
  final q = normalizeTitle(title.title);
  final dbHits = store.allItems
      .where(
        (e) =>
            normalizeTitle(e.title) == q || normalizeTitle(e.title).contains(q),
      )
      .toList();
  final liveHits = store.allChannels
      .where((e) => normalizeTitle(e.name).contains(q))
      .toList();
  final siteHits = <(SourceRecord, TvSite)>[
    for (final s in store.sources)
      if (s.enabled)
        for (final site in store.sitesOf(s))
          if (site.searchable) (s, site),
  ];
  if (!context.mounted) return;
  showGlassSheet(
    context,
    title: '在我的源里搜《${title.title}》',
    builder: (ctx) {
      final pal = ctx.pal;
      return FutureBuilder(
        future: store.searchEmby(title.title),
        builder: (ctx, snap) {
          final embyHits = snap.data ?? const [];
          final searching = snap.connectionState != ConnectionState.done;
          final found =
              dbHits.isNotEmpty || embyHits.isNotEmpty || liveHits.isNotEmpty;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (searching)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 14),
                  child: Center(child: AppLoading()),
                ),
              if (!found && !searching)
                Text(
                  '媒体库里还没有这部作品。已搜 db 片库、Emby、直播频道，'
                  'TVBox 站点浏览/搜索接通后也会一并搜。',
                  style: TextStyle(color: pal.textMuted, height: 1.6),
                ),
              for (final item in dbHits.take(20))
                SheetMenuItem(
                  label: item.title,
                  subtitle:
                      '${store.sourceName(item.sourceId)} · ${item.typeName} · ${item.year} · ${item.remarks}',
                  icon: Icons.storage_rounded,
                  onTap: () {
                    Navigator.pop(ctx);
                    openDetail(context, item);
                  },
                ),
              for (final item in embyHits.take(20))
                SheetMenuItem(
                  label: item.isEpisode && item.seriesName.isNotEmpty
                      ? '${item.seriesName} ${item.episodeLabel}'
                      : item.name,
                  subtitle:
                      '${store.sourceName(item.sourceId)} · Emby · ${item.metaLine}',
                  icon: Icons.play_circle_fill_rounded,
                  onTap: () {
                    Navigator.pop(ctx);
                    final source = store.sources
                        .where((e) => e.id == item.sourceId)
                        .firstOrNull;
                    if (source != null) {
                      openEmbyDetail(context, source, item);
                    }
                  },
                ),
              for (final ch in liveHits.take(10))
                SheetMenuItem(
                  label: ch.name,
                  subtitle: '${ch.group} · ${store.sourceName(ch.sourceId)}',
                  icon: Icons.live_tv_rounded,
                  onTap: () {
                    Navigator.pop(ctx);
                    Navigator.push(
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
                    );
                  },
                ),
              if (siteHits.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  'TVBox 可搜索站点 ${siteHits.length} 个（在搜索页聚合搜索中参与）',
                  style: TextStyle(color: pal.textMuted, fontSize: 12),
                ),
              ],
            ],
          );
        },
      );
    },
  );
}

class TmdbTitlePage extends StatelessWidget {
  const TmdbTitlePage({super.key, required this.title});
  final TmdbTitle title;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final backdrop = store.tmdbConfig.imageUrl(
      title.backdropPath,
      size: 'w780',
    );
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
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  // 静音预告预览（失败保留背景图）。
                  TrailerPreview(
                    title: title.title,
                    tmdbId: title.id,
                    mediaType: title.mediaType,
                    posterUrl: backdrop,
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
                          title.title,
                          style: TextStyle(
                            color: pal.text,
                            fontSize: 27,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          [
                            title.isTv ? '剧集' : '电影',
                            if (title.year != null) '${title.year}',
                            if (title.rating > 0)
                              '评分 ${title.rating.toStringAsFixed(1)}',
                            if (title.seasonCount != null)
                              '${title.seasonCount} 季',
                            if (title.episodeCount != null)
                              '${title.episodeCount} 集',
                            ...title.genres,
                          ].join(' · '),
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
                  GlassActionButton(
                    label: '在我的源里搜',
                    icon: Icons.search_rounded,
                    primary: true,
                    onTap: () => searchInMySources(context, title),
                  ),
                  if (title.overview.isNotEmpty) ...[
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
                      title.overview,
                      style: TextStyle(color: pal.textMuted, height: 1.65),
                    ),
                  ],
                  if (title.cast.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    Text(
                      context.str.t('cast'),
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      title.cast.join('、'),
                      style: TextStyle(color: pal.textMuted, height: 1.65),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 发现页 TMDB 区：热门/电影/剧集 + TMDB 搜索。
class TmdbDiscoverSection extends StatefulWidget {
  const TmdbDiscoverSection({super.key});
  @override
  State<TmdbDiscoverSection> createState() => _TmdbDiscoverSectionState();
}

class _TmdbDiscoverSectionState extends State<TmdbDiscoverSection> {
  String _tab = 'trending';
  List<TmdbTitle>? _items;
  String? _error;
  bool _loading = false;
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load([String? query]) async {
    final store = AppScope.of(context);
    if (!store.tmdbConfig.hasKey) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final client = store.tmdbClient();
      final items = query != null && query.trim().isNotEmpty
          ? await client.search(query.trim())
          : switch (_tab) {
              'movie' => await client.popularMovies(),
              'tv' => await client.popularTv(),
              _ => await client.trending(),
            };
      if (mounted) {
        setState(() {
          _items = items;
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
    final store = AppScope.of(context);
    final pal = context.pal;
    if (!store.tmdbConfig.hasKey) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        child: GlassSurface(
          radius: 24,
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'TMDB 发现还没开启',
                style: TextStyle(
                  color: pal.text,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '填上你自己的 TMDB API Key 后，这里会显示热门/电影/剧集，'
                '点条目就能在你的源里搜。Key 只存本机 Keychain。',
                style: TextStyle(color: pal.textMuted, height: 1.6),
              ),
              const SizedBox(height: 14),
              GlassActionButton(
                label: '去设置填 Key',
                primary: true,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const TmdbSettingsPage()),
                ).then((_) => _load()),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
                hintText: '搜 TMDB 作品',
                hintStyle: TextStyle(color: pal.textMuted),
              ),
              onSubmitted: _load,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              for (final (key, label) in const [
                ('trending', '热门'),
                ('movie', '电影'),
                ('tv', '剧集'),
              ]) ...[
                GlassActionButton(
                  label: label,
                  primary: _tab == key,
                  onTap: () {
                    setState(() => _tab = key);
                    _searchController.clear();
                    _load();
                  },
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 40),
            child: Center(child: AppLoading()),
          )
        else if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_error!, style: TextStyle(color: pal.red, height: 1.6)),
                const SizedBox(height: 12),
                GlassActionButton(label: '重试', onTap: () => _load()),
              ],
            ),
          )
        else if (_items == null || _items!.isEmpty)
          const EmptyState(message: 'TMDB 暂无数据。')
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 16,
              crossAxisSpacing: 14,
              childAspectRatio: 0.58,
            ),
            itemCount: _items!.length,
            itemBuilder: (ctx, i) {
              final item = _items![i];
              return GestureDetector(
                onTap: () => Navigator.push(
                  ctx,
                  MaterialPageRoute(builder: (_) => TmdbTitlePage(title: item)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: TmdbPoster(title: item, width: 200)),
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
                      '${item.isTv ? '剧集' : '电影'} · ${item.year ?? ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: pal.textMuted, fontSize: 11),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}

/// 首页 TMDB 推荐行（设置「首页 TMDB 数据」开时显示）。
class TmdbHomeSection extends StatefulWidget {
  const TmdbHomeSection({super.key});
  @override
  State<TmdbHomeSection> createState() => _TmdbHomeSectionState();
}

class _TmdbHomeSectionState extends State<TmdbHomeSection> {
  List<TmdbTitle>? _items;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final store = AppScope.of(context);
    if (!store.tmdbConfig.hasKey) {
      setState(() => _error = 'no-key');
      return;
    }
    try {
      final items = await store.tmdbClient().trending();
      if (mounted) setState(() => _items = items);
    } on TmdbException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
          child: Text(
            'TMDB 推荐',
            style: TextStyle(
              color: pal.text,
              fontSize: 19,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        if (_error == 'no-key')
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              '已开首页 TMDB 数据，但还没填 API Key：设置 → TMDB 里填你自己的 Key。',
              style: TextStyle(color: pal.textMuted, height: 1.6),
            ),
          )
        else if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(_error!, style: TextStyle(color: pal.red)),
          )
        else if (_items == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: AppLoading()),
          )
        else
          SizedBox(
            height: 196,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: _items!.length.clamp(0, 20),
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (ctx, i) {
                final item = _items![i];
                return GestureDetector(
                  onTap: () => searchInMySources(ctx, item),
                  child: SizedBox(
                    width: 112,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TmdbPoster(title: item),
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
                          '${item.isTv ? '剧集' : '电影'} · ${item.year ?? ''}',
                          style: TextStyle(color: pal.textMuted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}
