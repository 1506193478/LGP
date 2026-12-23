/// 第二媒体界面：收藏 / 追剧 / 历史聚合页。
/// 入口（设置「第二媒体界面」开时）：按住底栏上滑、首页左边缘右滑，
/// 以及设置页顶部「我的界面」卡片点按。页签顺序跟随
/// 设置 → 外观 → 我的界面顺序。
library;

import 'package:flutter/material.dart';

import 'glass.dart';
import 'l10n.dart';
import 'models.dart';
import 'pages_main.dart' show Poster, openDetail;
import 'store.dart';
import 'tv_mode.dart';

void openSecondMedia(BuildContext context, {String? initialTab}) {
  Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => SecondMediaPage(initialTab: initialTab)),
  );
}

class SecondMediaPage extends StatefulWidget {
  const SecondMediaPage({super.key, this.initialTab});
  final String? initialTab;

  @override
  State<SecondMediaPage> createState() => _SecondMediaPageState();
}

class _SecondMediaPageState extends State<SecondMediaPage> {
  late String _tab;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab ?? '收藏';
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final order = store.settings.myPageOrder;
    if (!order.contains(_tab)) _tab = order.first;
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
                Text(
                  context.str.t('secondMedia'),
                  style: TextStyle(
                    color: pal.text,
                    fontSize: 26,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
              child: Row(
                children: [
                  for (final name in order)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: GlassActionButton(
                        label:
                            '${_tabLabel(context, name)} ${_count(store, name)}',
                        primary: _tab == name,
                        onTap: () => setState(() => _tab = name),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(child: _body(store)),
          ],
        ),
      ),
    );
  }

  String _tabLabel(BuildContext context, String name) => switch (name) {
    '收藏' => context.str.t('favorites'),
    '追剧' => context.str.t('following'),
    _ => context.str.t('history'),
  };

  /// 追剧 = 看了一半还没看完的历史（进度 0~95%），按片去重。
  List<HistoryEntry> _following(AppStore store) {
    final seen = <String>{};
    return [
      for (final h in store.userData.history)
        if (h.progress > 0 && h.progress < 0.95 && seen.add(h.userKey)) h,
    ];
  }

  int _count(AppStore store, String name) => switch (name) {
    '收藏' => store.userData.favorites.length,
    '追剧' => _following(store).length,
    _ => store.userData.history.length,
  };

  Widget _body(AppStore store) {
    final pal = context.pal;
    if (_tab == '收藏') {
      final items = store.allItems
          .where((e) => store.userData.favorites.contains(e.userKey))
          .toList();
      if (items.isEmpty) {
        return _empty(
          store.userData.favorites.isEmpty
              ? '还没有收藏。详情页点爱心即可收藏。'
              : '收藏的条目不在当前已导入的源里（源更新后会自动找回）。',
        );
      }
      return GridView.builder(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 40),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 16,
          crossAxisSpacing: 14,
          childAspectRatio: 0.62,
        ),
        itemCount: items.length,
        itemBuilder: (ctx, i) {
          final item = items[i];
          return FocusableTap(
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
    final entries = _tab == '追剧' ? _following(store) : store.userData.history;
    if (entries.isEmpty) {
      return _empty(_tab == '追剧' ? '没有追到一半的剧。' : '还没有观看历史。');
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 40),
      itemCount: entries.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (ctx, i) {
        final h = entries[i];
        final item = store.allItems
            .where((e) => e.userKey == h.userKey)
            .firstOrNull;
        return FocusableTap(
          onTap: () {
            if (item != null) {
              openDetail(ctx, item);
            } else {
              showToast(ctx, '该条目已不在当前源中');
            }
          },
          child: GlassSurface(
            radius: 20,
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                if (item != null)
                  Poster(item: item, width: 52)
                else if (h.poster.startsWith('http'))
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.network(
                      h.poster,
                      width: 52,
                      height: 74,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => _posterFallback(pal),
                    ),
                  )
                else
                  _posterFallback(pal),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        h.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: pal.text,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${h.episodeName} · ${store.sourceName(h.sourceId)}',
                        style: TextStyle(color: pal.textMuted, fontSize: 13),
                      ),
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: h.progress,
                        minHeight: 4,
                        color: pal.accent,
                        backgroundColor: pal.surfaceAlt,
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.play_circle_fill_rounded,
                  color: pal.accent,
                  size: 30,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _posterFallback(Palette pal) => Container(
    width: 52,
    height: 74,
    decoration: BoxDecoration(
      color: pal.surfaceAlt,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Icon(Icons.movie_outlined, color: pal.textMuted),
  );

  Widget _empty(String message) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: TextStyle(color: context.pal.textMuted, height: 1.6),
      ),
    ),
  );
}
