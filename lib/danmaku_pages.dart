/// 弹幕源设置页（D 组真接）：LogVar / 弹弹play / 本机 JS 插件
/// 添加、编辑、启停、删除（Secret 同步清 Keychain）、真实测试拉取。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'd_pages_common.dart';
import 'danmaku.dart';
import 'danmaku_js_runner.dart';
import 'glass.dart';
import 'store.dart';

class DanmakuSourcesPage extends StatelessWidget {
  const DanmakuSourcesPage({super.key});

  static const types = [
    ('logvar', 'LogVar 弹幕服务器'),
    ('dandanplay', '弹弹play 开放平台'),
    ('plugin', '本机弹幕插件（JS）'),
  ];

  static String typeLabel(String type) =>
      types.where((e) => e.$1 == type).firstOrNull?.$2 ?? type;

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final sources = [
      for (final m in store.settings.danmakuSources)
        DanmakuSourceConfig.fromMap(m),
    ];
    return DSubPage(
      title: '弹幕源',
      children: [
        if (sources.isEmpty)
          dNote(
            context,
            '还没有弹幕源。添加后播放时按片名 + 集数自动匹配弹幕。\n'
            '支持 LogVar 自部署 API、弹弹play 开放平台、本机 JS 插件。',
          ),
        dGroup(context, [
          for (final source in sources)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Container(
                width: 38,
                height: 38,
                decoration: const BoxDecoration(
                  color: Color(0xFF26A6B5),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.comment_rounded,
                  color: Colors.white,
                  size: 20,
                ),
              ),
              title: Text(source.name, style: TextStyle(color: pal.text)),
              subtitle: Text(
                '${typeLabel(source.type)}'
                '${source.type == 'plugin' ? ' · 代码 ${source.code.length} 字' : ' · ${source.address}'}'
                '${source.enabled ? '' : ' · 已停用'}',
                style: TextStyle(color: pal.textMuted),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: PopupMenuButton<String>(
                icon: Icon(Icons.more_horiz, color: pal.textMuted),
                onSelected: (v) => _onAction(context, source, v),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'test', child: Text('测试拉取')),
                  const PopupMenuItem(value: 'edit', child: Text('编辑')),
                  PopupMenuItem(
                    value: 'toggle',
                    child: Text(source.enabled ? '停用' : '启用'),
                  ),
                  const PopupMenuItem(value: 'delete', child: Text('删除')),
                ],
              ),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Container(
              width: 38,
              height: 38,
              decoration: const BoxDecoration(
                color: Color(0xFF35C759),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.add_rounded, color: Colors.white),
            ),
            title: Text('添加弹幕源', style: TextStyle(color: pal.text)),
            onTap: () => _editSource(context, null),
          ),
        ]),
        dNote(
          context,
          '播放时按启用的顺序逐个尝试，第一个匹配到的弹幕上屏；'
          '播放器「弹幕」面板可开关、调透明度/字号、手动换源重匹配。\n'
          '弹弹play AppSecret 只存 iOS Keychain，不进设置文件。\n'
          '本机 JS 插件：代码已可保存与编辑，执行依赖 JS 沙盒（B 组）合并，'
          '合并前测试会明确提示沙盒未就绪，不会假装成功。',
        ),
      ],
    );
  }

  Future<void> _onAction(
    BuildContext context,
    DanmakuSourceConfig source,
    String action,
  ) async {
    final store = AppScope.of(context);
    switch (action) {
      case 'edit':
        _editSource(context, source);
      case 'toggle':
        _replace(
          store,
          DanmakuSourceConfig(
            id: source.id,
            type: source.type,
            name: source.name,
            address: source.address,
            code: source.code,
            enabled: !source.enabled,
          ),
        );
        await store.saveSettings();
      case 'delete':
        store.settings.danmakuSources.removeWhere(
          (m) => '${m['id']}' == source.id,
        );
        await store.secretStore.delete(source.secretKey);
        await store.saveSettings();
        if (context.mounted) showToast(context, '已删除 ${source.name}');
      case 'test':
        _testSource(context, source);
    }
  }

  void _replace(AppStore store, DanmakuSourceConfig source) {
    final list = store.settings.danmakuSources;
    final i = list.indexWhere((m) => '${m['id']}' == source.id);
    if (i >= 0) {
      list[i] = source.toMap();
    } else {
      list.add(source.toMap());
    }
  }

  void _testSource(BuildContext context, DanmakuSourceConfig source) {
    final store = AppScope.of(context);
    final title = TextEditingController();
    final episode = TextEditingController(text: '1');
    var busy = false;
    var result = '';
    showGlassSheet(
      context,
      title: '测试 ${source.name}',
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            dField(ctx, '片名', title, hint: '输入一部剧/番的名字'),
            dField(ctx, '集数', episode),
            if (result.isNotEmpty) ...[
              Text(
                result,
                style: TextStyle(color: ctx.pal.textMuted, height: 1.55),
              ),
              const SizedBox(height: 12),
            ],
            GlassActionButton(
              label: busy ? '拉取中…' : '搜索并拉弹幕',
              primary: true,
              onTap: busy
                  ? null
                  : () async {
                      if (title.text.trim().isEmpty) return;
                      setState(() {
                        busy = true;
                        result = '';
                      });
                      try {
                        final secret =
                            await store.secretStore.read(source.secretKey) ??
                            '';
                        final r = await fetchDanmakuFromSource(
                          source,
                          title: title.text.trim(),
                          episode: int.tryParse(episode.text.trim()),
                          appSecret: secret,
                          httpClient: store.injectedHttpClient,
                          sandbox: JavaScriptCoreDanmakuRunner(),
                        );
                        result =
                            '匹配成功：${r.animeTitle} ${r.episodeTitle}\n'
                            '共 ${r.comments.length} 条弹幕，'
                            '首条 ${r.comments.first.timeSec.toStringAsFixed(1)}s「${r.comments.first.text}」';
                      } catch (e) {
                        result = '失败：$e';
                      }
                      if (ctx.mounted) setState(() => busy = false);
                    },
            ),
          ],
        ),
      ),
    );
  }

  void _editSource(BuildContext context, DanmakuSourceConfig? existing) {
    final store = AppScope.of(context);
    var type = existing?.type ?? 'logvar';
    final name = TextEditingController(text: existing?.name ?? '');
    final address = TextEditingController(text: existing?.address ?? '');
    final secret = TextEditingController();
    final code = TextEditingController(text: existing?.code ?? '');
    showGlassSheet(
      context,
      title: existing == null ? '添加弹幕源' : '编辑弹幕源',
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (existing == null) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (value, label) in types)
                    GlassActionButton(
                      label: label,
                      primary: type == value,
                      onTap: () => setState(() => type = value),
                    ),
                ],
              ),
              const SizedBox(height: 16),
            ],
            dField(ctx, '名称', name, hint: typeLabel(type)),
            if (type == 'logvar')
              dField(
                ctx,
                'API 地址（自部署，可含 /TOKEN 前缀）',
                address,
                hint: 'https://你的服务器/TOKEN',
              ),
            if (type == 'dandanplay') ...[
              dField(ctx, 'AppId', address, hint: '开放平台申请的应用 ID'),
              dField(
                ctx,
                existing == null ? 'AppSecret' : 'AppSecret（留空不改）',
                secret,
                obscure: true,
                hint: '只存 Keychain',
              ),
            ],
            if (type == 'plugin') ...[
              dField(
                ctx,
                '插件 JS 代码',
                code,
                maxLines: 8,
                hint:
                    'globalThis.danmakuPlugin = { async search(ctx){}, '
                    'async matchEpisode(ctx){}, async getDanmaku(ctx){} }',
              ),
              GlassActionButton(
                label: '从文件导入 .js',
                icon: Icons.folder_open_rounded,
                onTap: () async {
                  final picked = await FilePicker.platform.pickFiles(
                    type: FileType.custom,
                    allowedExtensions: ['js', 'txt'],
                  );
                  final path = picked?.files.firstOrNull?.path;
                  if (path == null) return;
                  code.text = await File(path).readAsString();
                  if (ctx.mounted) setState(() {});
                },
              ),
              const SizedBox(height: 12),
              Text(
                '协议：search(ctx{title,episode}) → {animes:[{id,title}]}；'
                'matchEpisode(ctx{animeId,episode}) → {episodeId,episodeTitle}；'
                'getDanmaku(ctx{episodeId}) → [{time,text,mode,color}] 或弹弹play JSON / B站 XML。'
                '宿主提供 host.fetch / host.log。执行等 JS 沙盒（B 组）合并。',
                style: TextStyle(color: ctx.pal.textMuted, height: 1.55),
              ),
              const SizedBox(height: 12),
            ],
            GlassActionButton(
              label: '保存弹幕源',
              primary: true,
              onTap: () async {
                if (type != 'plugin' && address.text.trim().isEmpty) {
                  showToast(ctx, type == 'logvar' ? '先填 API 地址' : '先填 AppId');
                  return;
                }
                if (type == 'plugin' && code.text.trim().isEmpty) {
                  showToast(ctx, '先粘贴或导入插件代码');
                  return;
                }
                final id = existing?.id.isNotEmpty == true
                    ? existing!.id
                    : store.newId();
                final source = DanmakuSourceConfig(
                  id: id,
                  type: type,
                  name: name.text.trim().isEmpty
                      ? typeLabel(type)
                      : name.text.trim(),
                  address: address.text.trim(),
                  code: type == 'plugin' ? code.text : '',
                  enabled: existing?.enabled ?? true,
                );
                _replace(store, source);
                if (type == 'dandanplay' && secret.text.trim().isNotEmpty) {
                  await store.secretStore.write(
                    source.secretKey,
                    secret.text.trim(),
                  );
                }
                await store.saveSettings();
                if (ctx.mounted) Navigator.pop(ctx);
              },
            ),
          ],
        ),
      ),
    );
  }
}
