/// Kazumi 页面：规则导入（仓库 index.json / 单条规则 URL 或粘贴）、
/// 规则列表（启停/更新）、规则搜索、详情选集播放。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'glass.dart';
import 'html_pages.dart';
import 'html_source.dart';
import 'kazumi.dart';
import 'models.dart';
import 'pages_main.dart';
import 'play_request.dart';
import 'player_page.dart';
import 'store.dart';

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

Widget _field(
  BuildContext context,
  String label,
  TextEditingController controller, {
  String hint = '',
  int maxLines = 1,
}) {
  final pal = context.pal;
  return Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(color: pal.textMuted, fontSize: 13)),
        const SizedBox(height: 6),
        GlassSurface(
          radius: 20,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: TextField(
            controller: controller,
            maxLines: maxLines,
            style: TextStyle(color: pal.text),
            decoration: InputDecoration(
              border: InputBorder.none,
              hintText: hint,
              hintStyle: TextStyle(color: pal.textMuted),
            ),
          ),
        ),
      ],
    ),
  );
}

// ---------------- 规则导入 ----------------

class KazumiImportPage extends StatefulWidget {
  const KazumiImportPage({super.key, this.initialUrl, this.initialText});
  final String? initialUrl;
  final String? initialText;
  @override
  State<KazumiImportPage> createState() => _KazumiImportPageState();
}

class _KazumiImportPageState extends State<KazumiImportPage> {
  late final _url = TextEditingController(text: widget.initialUrl ?? '');
  late final _text = TextEditingController(text: widget.initialText ?? '');
  bool _busy = false;
  String? _error;
  String? _result;

  Future<String> _fetch(String url) async {
    final store = AppScope.of(context);
    final client = store.injectedHttpClient ?? http.Client();
    final resp = await client
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode >= 400) {
      throw KazumiException('拉取失败：HTTP ${resp.statusCode}');
    }
    return utf8.decode(resp.bodyBytes, allowMalformed: true);
  }

  /// 拉取/解析并导入：仓库 index 逐条拉规则文件（单条失败跳过并计数），
  /// 单条规则直接导入；同名规则更新本体保留启停。
  Future<void> _import({required bool fromUrl}) async {
    final store = AppScope.of(context);
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final location = fromUrl ? _url.text.trim() : '';
      if (fromUrl && !location.startsWith('http')) {
        throw const KazumiException('填规则仓库 index.json 或单条规则的 http 地址');
      }
      final body = fromUrl ? await _fetch(location) : _text.text;
      final parsed = parseKazumiImport(body, baseUrl: location);
      final entries = <KazumiRuleEntry>[
        for (final rule in parsed.rules)
          KazumiRuleEntry(
            rule: rule,
            originUrl: parsed.rules.length == 1 ? location : '',
            updatedAt: DateTime.now(),
          ),
      ];
      var failed = 0;
      for (final indexEntry in parsed.index) {
        try {
          final ruleBody = await _fetch(indexEntry.ruleUrl);
          final ruleParsed = parseKazumiImport(
            ruleBody,
            baseUrl: indexEntry.ruleUrl,
          );
          for (final rule in ruleParsed.rules) {
            entries.add(
              KazumiRuleEntry(
                rule: rule,
                originUrl: indexEntry.ruleUrl,
                updatedAt: DateTime.now(),
              ),
            );
          }
          if (ruleParsed.rules.isEmpty) failed++;
        } catch (_) {
          failed++;
        }
      }
      if (entries.isEmpty) {
        throw KazumiException('没有导入任何规则${failed > 0 ? '（$failed 条拉取失败）' : ''}');
      }
      final (_, added, updated) = await store.importKazumiRules(
        entries,
        location: location,
      );
      if (!mounted) return;
      setState(() {
        _result =
            '导入完成：新增 $added 条 · 更新 $updated 条'
            '${failed > 0 ? ' · $failed 条拉取失败已跳过' : ''}';
        _busy = false;
      });
      showToast(context, 'Kazumi 规则已导入');
    } on KazumiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _busy = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '导入失败：$e';
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: _appBar(context, 'Kazumi 规则') as PreferredSizeWidget,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          Text(
            '填规则仓库 index.json 地址会逐条拉取规则；'
            '填单条规则地址或粘贴规则 JSON 导入一条。'
            '同名规则再次导入会更新本体、保留启停。',
            style: TextStyle(color: pal.textMuted, height: 1.6),
          ),
          const SizedBox(height: 18),
          _field(
            context,
            '规则仓库 / 单条规则地址',
            _url,
            hint: 'https://…/index.json 或 https://…/规则.json',
          ),
          GlassActionButton(
            label: _busy ? '导入中…' : '拉取并导入',
            primary: true,
            onTap: _busy ? null : () => _import(fromUrl: true),
          ),
          const SizedBox(height: 18),
          _field(context, '或粘贴规则 JSON', _text, maxLines: 6),
          GlassActionButton(
            label: '解析粘贴内容并导入',
            onTap: _busy ? null : () => _import(fromUrl: false),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Text(_error!, style: TextStyle(color: pal.red, height: 1.5)),
          ],
          if (_result != null) ...[
            const SizedBox(height: 16),
            Text(_result!, style: TextStyle(color: pal.green, height: 1.5)),
            const SizedBox(height: 14),
            GlassActionButton(
              label: '去资源页看规则',
              primary: true,
              onTap: () => Navigator.popUntil(context, (r) => r.isFirst),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------- 规则列表（资源卡点进） ----------------

class KazumiSourcePage extends StatelessWidget {
  const KazumiSourcePage({super.key, required this.source});
  final SourceRecord source;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final s =
        store.sources.where((e) => e.id == source.id).firstOrNull ?? source;
    final rules = store.kazumiRulesOf(s);
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: _appBar(context, s.name) as PreferredSizeWidget,
      body: rules.isEmpty
          ? EmptyState(
              message: '还没有规则。导入规则仓库 index.json 或单条规则后，\n这里会列出全部规则。',
              action: GlassActionButton(
                label: '导入规则',
                primary: true,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const KazumiImportPage()),
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
              children: [
                Text(
                  '${rules.length} 条规则 · '
                  '${rules.where((e) => e.enabled).length} 条启用中。'
                  '点规则进搜索，开关控制是否参与聚合搜索。',
                  style: TextStyle(color: pal.textMuted, height: 1.6),
                ),
                const SizedBox(height: 14),
                for (final entry in rules) _ruleTile(context, store, s, entry),
                const SizedBox(height: 18),
                GlassActionButton(
                  label: '导入更多规则',
                  icon: Icons.add_rounded,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const KazumiImportPage()),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _ruleTile(
    BuildContext context,
    AppStore store,
    SourceRecord source,
    KazumiRuleEntry entry,
  ) {
    final pal = context.pal;
    final rule = entry.rule;
    return Opacity(
      opacity: entry.enabled ? 1 : 0.45,
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(Icons.auto_awesome_rounded, color: pal.red),
        title: Text(rule.name, style: TextStyle(color: pal.text)),
        subtitle: Text(
          [
            if (rule.version.isNotEmpty) 'v${rule.version}',
            if (rule.baseUrl.isNotEmpty) rule.baseUrl,
            if (!rule.isUsable) '规则不完整',
            if (rule.useWebview) '需 WebView 嗅探',
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: pal.textMuted),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: Icon(Icons.refresh_rounded, color: pal.textMuted),
              tooltip: '更新规则',
              onPressed: () async {
                try {
                  final fresh = await store.updateKazumiRule(source, entry);
                  if (context.mounted) {
                    showToast(
                      context,
                      '「${fresh.rule.name}」已更新${fresh.rule.version.isEmpty ? '' : '到 v${fresh.rule.version}'}',
                    );
                  }
                } on KazumiException catch (e) {
                  if (context.mounted) showToast(context, e.message);
                }
              },
            ),
            Switch(
              value: entry.enabled,
              onChanged: (v) =>
                  store.setKazumiRuleEnabled(source, rule.name, v),
            ),
          ],
        ),
        onTap: () {
          if (!entry.enabled) {
            showToast(context, '规则已停用，打开开关后再进');
            return;
          }
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => KazumiRulePage(source: source, entry: entry),
            ),
          );
        },
      ),
    );
  }
}

// ---------------- 规则搜索 ----------------

class KazumiRulePage extends StatefulWidget {
  const KazumiRulePage({super.key, required this.source, required this.entry});
  final SourceRecord source;
  final KazumiRuleEntry entry;
  @override
  State<KazumiRulePage> createState() => _KazumiRulePageState();
}

class _KazumiRulePageState extends State<KazumiRulePage> {
  final _search = TextEditingController();
  List<KazumiSearchHit> _hits = const [];
  bool _loading = false;
  String? _error;
  bool _searched = false;

  Future<void> _runSearch() async {
    final keyword = _search.text.trim();
    if (keyword.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
      _searched = true;
    });
    try {
      final hits = await AppScope.of(context)
          .kazumiClientFor(widget.entry.rule)
          .search(keyword);
      if (!mounted) return;
      setState(() {
        _hits = hits;
        _loading = false;
      });
    } on KazumiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
        _hits = const [];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: _appBar(context, widget.entry.rule.name) as PreferredSizeWidget,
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
                autofocus: true,
                style: TextStyle(color: pal.text),
                decoration: InputDecoration(
                  border: InputBorder.none,
                  hintText: '在「${widget.entry.rule.name}」里搜番名',
                  hintStyle: TextStyle(color: pal.textMuted),
                  suffixIcon: IconButton(
                    icon: Icon(Icons.search_rounded, color: pal.textMuted),
                    onPressed: _runSearch,
                  ),
                ),
                onSubmitted: (_) => _runSearch(),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _loading
                ? const Center(child: AppLoading())
                : _error != null
                ? EmptyState(
                    message: _error!,
                    action: GlassActionButton(
                      label: '重试',
                      primary: true,
                      onTap: _runSearch,
                    ),
                  )
                : !_searched
                ? const EmptyState(message: '输入番名搜索，点结果进详情选集。')
                : _hits.isEmpty
                ? const EmptyState(
                    message: '没搜到。可能是关键词不对，或规则已失效，\n可在规则列表点更新重新拉取。',
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 40),
                    itemCount: _hits.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (ctx, i) {
                      final hit = _hits[i];
                      return GlassSurface(
                        radius: 20,
                        padding: const EdgeInsets.all(14),
                        onTap: () => Navigator.push(
                          ctx,
                          MaterialPageRoute(
                            builder: (_) => KazumiDetailPage(
                              source: widget.source,
                              entry: widget.entry,
                              hit: hit,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            if (hit.pic.startsWith('http'))
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Image.network(
                                  hit.pic,
                                  width: 44,
                                  height: 62,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => Icon(
                                    Icons.movie_outlined,
                                    color: pal.textMuted,
                                  ),
                                ),
                              )
                            else
                              Icon(Icons.movie_outlined, color: pal.textMuted),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                hit.title,
                                style: TextStyle(
                                  color: pal.text,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Icon(Icons.chevron_right, color: pal.textMuted),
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

// ---------------- Kazumi 详情选集 ----------------

class KazumiDetailPage extends StatefulWidget {
  const KazumiDetailPage({
    super.key,
    required this.source,
    required this.entry,
    required this.hit,
  });
  final SourceRecord source;
  final KazumiRuleEntry entry;
  final KazumiSearchHit hit;
  @override
  State<KazumiDetailPage> createState() => _KazumiDetailPageState();
}

class _KazumiDetailPageState extends State<KazumiDetailPage> {
  List<PlayLine> _lines = const [];
  bool _loading = true;
  String? _error;

  String get _vodId => '${widget.entry.rule.name}:${widget.hit.detailUrl}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final lines = await AppScope.of(context)
          .kazumiClientFor(widget.entry.rule)
          .chapters(widget.hit.detailUrl);
      if (!mounted) return;
      setState(() {
        _lines = lines;
        _loading = false;
      });
    } on KazumiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  Future<void> _play(int line, int ep) async {
    final store = AppScope.of(context);
    final episode = _lines[line].episodes[ep];
    final history = store.userData.history
        .where((e) => e.userKey == '${widget.source.id}:$_vodId')
        .firstOrNull;
    showToast(context, '正在提取播放地址…');
    try {
      final client = store.kazumiClientFor(widget.entry.rule);
      final request = await client.resolvePlay(
        episodeUrl: episode.url,
        title: widget.hit.title,
        episodeName: episode.name,
        sourceId: widget.source.id,
        vodId: _vodId,
        poster: widget.hit.pic,
      );
      if (!mounted) return;
      final start =
          (history != null &&
              history.episodeName == episode.name &&
              history.positionSec > 0)
          ? Duration(seconds: history.positionSec)
          : Duration.zero;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PlayerPage(
            request: request.copyWith(startPosition: start),
            lines: _lines,
            lineIndex: line,
            episodeIndex: ep,
            // 播放器内换集/换线时逐集重新提取播放地址。
            episodeResolver: (l, e) async {
              final ep2 = _lines[l].episodes[e];
              final resolved = await client.resolvePlay(
                episodeUrl: ep2.url,
                title: widget.hit.title,
                episodeName: ep2.name,
                sourceId: widget.source.id,
                vodId: _vodId,
                poster: widget.hit.pic,
              );
              return (resolved, null);
            },
          ),
        ),
      );
    } on KazumiException catch (e) {
      if (!mounted) return;
      final canSniff =
          episode.url.startsWith('http://') ||
          episode.url.startsWith('https://');
      if (!canSniff) {
        showToast(context, e.message);
        return;
      }
      await showGlassSheet(
        context,
        title: '没提取到直链',
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${e.message}\n\n可用沙箱网页打开这一集并嗅探 m3u8/mp4，'
              '嗅探到后在列表里点播。',
              style: TextStyle(color: ctx.pal.text, height: 1.6),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: GlassActionButton(
                    label: '换一条线路',
                    onTap: () => Navigator.pop(ctx),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: GlassActionButton(
                    label: '用网页嗅探打开',
                    primary: true,
                    icon: Icons.radar_rounded,
                    onTap: () async {
                      Navigator.pop(ctx);
                      final htmlSource = await store.saveHtmlSource(
                        name: '${widget.hit.title} ${episode.name}',
                        config: HtmlSourceConfig(
                          url: episode.url,
                          userAgent: widget.entry.rule.userAgent,
                          allowSniff: true,
                        ),
                      );
                      if (!mounted) return;
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => HtmlBrowserPage(source: htmlSource),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final userKey = '${widget.source.id}:$_vodId';
    final history = store.userData.history
        .where((e) => e.userKey == userKey)
        .firstOrNull;
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: _appBar(context, widget.hit.title) as PreferredSizeWidget,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 50),
        children: [
          Text(
            '${widget.entry.rule.name} · 详情选集',
            style: TextStyle(color: pal.textMuted),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              if (_lines.isNotEmpty)
                GlassActionButton(
                  label: history != null && history.positionSec > 0
                      ? '继续播放 ${history.episodeName}'
                      : '播放',
                  icon: Icons.play_arrow_rounded,
                  primary: true,
                  onTap: () => _play(0, 0),
                ),
              const SizedBox(width: 10),
              GlassActionButton(
                label: store.isFavorite(userKey) ? '已收藏' : '收藏',
                icon: store.isFavorite(userKey)
                    ? Icons.favorite
                    : Icons.favorite_border,
                onTap: () async {
                  await store.toggleFavorite(userKey);
                  if (context.mounted) setState(() {});
                },
              ),
            ],
          ),
          if (_loading) ...[
            const SizedBox(height: 40),
            const Center(child: AppLoading()),
          ],
          if (_error != null) ...[
            const SizedBox(height: 20),
            Text(_error!, style: TextStyle(color: pal.red, height: 1.5)),
            const SizedBox(height: 12),
            GlassActionButton(label: '重试', primary: true, onTap: _load),
          ],
          for (var li = 0; li < _lines.length; li++) ...[
            const SizedBox(height: 24),
            Text(
              '${_lines[li].name} · ${_lines[li].episodes.length} 集',
              style: TextStyle(
                color: pal.text,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 12),
            for (final group in groupEpisodes(_lines[li].episodes)) ...[
              if (_lines[li].episodes.length > 50)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8, top: 6),
                  child: Text(group.$1, style: TextStyle(color: pal.textMuted)),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final ep in group.$2)
                    GlassActionButton(
                      label: ep.name,
                      primary: history?.episodeName == ep.name,
                      onTap: () => _play(li, _lines[li].episodes.indexOf(ep)),
                    ),
                ],
              ),
            ],
          ],
          if (!_loading && _error == null && _lines.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 40),
              child: EmptyState(
                message: '详情页没提取到选集。规则可能已失效，\n可在规则列表点更新重新拉取，或换一条规则。',
              ),
            ),
        ],
      ),
    );
  }
}
