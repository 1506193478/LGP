/// 设置分组子页面（Clara 14 张截图清单，见 docs/settings-spec.md）。
/// 液态玻璃底卡 + 彩色圆形图标，适配蓝灰玻璃，无白卡。
/// 所有开关/选项持久化；受限未接的明确标注原因。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'component_pages.dart';
import 'components.dart';
import 'danmaku_pages.dart';
import 'downloads.dart';
import 'downloads_pages.dart';
import 'epg_pages.dart';
import 'badge_pack.dart';
import 'glass.dart';
import 'l10n.dart';
import 'playback_log.dart';
import 'second_media.dart';
import 'pages_resources.dart' show formField;
import 'store.dart';
import 'tmdb.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final s = store.settings;
    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 110),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
            child: Text(
              context.str.t('settings'),
              style: TextStyle(
                color: pal.text,
                fontSize: 32,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          // 我的界面：收藏/追剧/历史按设置顺序显示。
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
            child: Row(
              children: [
                for (final name in s.myPageOrder)
                  Expanded(
                    child: GlassSurface(
                      radius: 22,
                      onTap: () => openSecondMedia(context, initialTab: name),
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Column(
                        children: [
                          Icon(switch (name) {
                            '收藏' => Icons.favorite_rounded,
                            '追剧' => Icons.bookmark_rounded,
                            _ => Icons.history_rounded,
                          }, color: pal.accent),
                          const SizedBox(height: 6),
                          Text(name, style: TextStyle(color: pal.text)),
                          Text(switch (name) {
                            '收藏' => '${store.userData.favorites.length}',
                            '历史' => '${store.userData.history.length}',
                            _ =>
                              '${store.userData.history.where((h) => h.progress > 0 && h.progress < 0.95).map((h) => h.userKey).toSet().length}',
                          }, style: TextStyle(color: pal.textMuted)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          _group(context, [
            _navRow(
              context,
              Icons.search_rounded,
              const Color(0xFF3E8BFF),
              context.str.t('searchAndInput'),
              '平台布局 · 聚合搜索 · 遥控器键盘',
              const SearchSettingsPage(),
            ),
            _navRow(
              context,
              Icons.widgets_rounded,
              const Color(0xFF7C6BD9),
              context.str.t('components'),
              '豆瓣 / TMDB / Bangumi / 蜜柑 · 自定义页面',
              const ComponentsSettingsPage(),
            ),
            _navRow(
              context,
              Icons.palette_rounded,
              const Color(0xFFE5484D),
              context.str.t('appearance'),
              '外观模式 · 强调色 · 液态玻璃 · 电视模式',
              const AppearanceSettingsPage(),
            ),
            _navRow(
              context,
              Icons.home_rounded,
              const Color(0xFF35C759),
              context.str.t('homeAndNav'),
              '导航栏 · 首页布局 · 轮播海报',
              const HomeNavSettingsPage(),
            ),
            _navRow(
              context,
              Icons.play_circle_fill_rounded,
              const Color(0xFFF59E0B),
              context.str.t('playback'),
              '内核 · 解码 · 倍速 · 手势 · 弹幕显示',
              const PlaybackSettingsPage(),
            ),
            _navRow(
              context,
              Icons.comment_rounded,
              const Color(0xFF26A6B5),
              context.str.t('danmakuSources'),
              s.danmakuSources.isEmpty
                  ? '未配置'
                  : '${s.danmakuSources.length} 个弹幕源',
              const DanmakuSettingsPage(),
            ),
            _navRow(
              context,
              Icons.download_rounded,
              const Color(0xFF3E8BFF),
              '下载缓存',
              '下载任务 · 离线播放 · 预载缓存',
              const DownloadsPage(),
            ),
            _navRow(
              context,
              Icons.live_tv_rounded,
              const Color(0xFFF59E0B),
              'EPG 节目单',
              'XMLTV 导入 · 关联直播源 · 回看',
              const EpgManagePage(),
            ),
            _navRow(
              context,
              Icons.workspace_premium_rounded,
              const Color(0xFFB45BD6),
              context.str.t('mediaBadges'),
              '分辨率 / HDR / 音频规格徽章',
              const BadgeSettingsPage(),
            ),
            _navRow(
              context,
              Icons.movie_filter_rounded,
              const Color(0xFF01B4E4),
              'TMDB',
              '接口 · 刮削 · 海报视频',
              const TmdbSettingsPage(),
            ),
          ]),
          _group(context, [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _circleIcon(
                Icons.storage_rounded,
                const Color(0xFF5B7A99),
              ),
              title: Text(
                context.str.t('importedSources'),
                style: TextStyle(color: pal.text),
              ),
              subtitle: Text(
                '${store.sources.length} 个源 · ${store.allItems.length} 部影视 · ${store.allChannels.length} 个频道',
                style: TextStyle(color: pal.textMuted),
              ),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: Text(
              'LGP · iOS 16\nMPV / AVPlayer 内核已接通，MDK / KSPlayer 待接通（卡点见 docs/kernels.md）。',
              style: TextStyle(color: pal.textMuted, height: 1.6),
            ),
          ),
        ],
      ),
    );
  }
}

Widget _circleIcon(IconData icon, Color color) => Container(
  width: 38,
  height: 38,
  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  child: Icon(icon, color: Colors.white, size: 20),
);

Widget _group(BuildContext context, List<Widget> children) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
    child: GlassSurface(
      radius: 26,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(children: children),
    ),
  );
}

Widget _navRow(
  BuildContext context,
  IconData icon,
  Color color,
  String title,
  String subtitle,
  Widget page,
) {
  final pal = context.pal;
  return ListTile(
    contentPadding: EdgeInsets.zero,
    leading: _circleIcon(icon, color),
    title: Text(title, style: TextStyle(color: pal.text)),
    subtitle: Text(subtitle, style: TextStyle(color: pal.textMuted)),
    trailing: Icon(Icons.chevron_right, color: pal.textMuted),
    onTap: () =>
        Navigator.push(context, MaterialPageRoute(builder: (_) => page)),
  );
}

class _SubPage extends StatelessWidget {
  const _SubPage({required this.title, required this.children});
  final String title;
  final List<Widget> children;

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
        title: Text(title, style: TextStyle(color: pal.text)),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 50),
        children: children,
      ),
    );
  }
}

Widget _note(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.fromLTRB(24, 6, 24, 10),
  child: Text(
    text,
    style: TextStyle(color: context.pal.textMuted, fontSize: 13, height: 1.55),
  ),
);

Widget _switch(
  BuildContext context,
  String title,
  String subtitle,
  bool value,
  ValueChanged<bool> onChanged,
) {
  final pal = context.pal;
  return ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title, style: TextStyle(color: pal.text)),
    subtitle: subtitle.isEmpty
        ? null
        : Text(subtitle, style: TextStyle(color: pal.textMuted)),
    trailing: Switch(value: value, onChanged: onChanged),
  );
}

Widget _select(
  BuildContext context,
  String title,
  String currentLabel,
  List<(String, String)> options,
  ValueChanged<String> onPick, {
  String subtitle = '',
}) {
  final pal = context.pal;
  return ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title, style: TextStyle(color: pal.text)),
    subtitle: Text(
      subtitle.isEmpty ? currentLabel : '$currentLabel · $subtitle',
      style: TextStyle(color: pal.textMuted),
    ),
    trailing: Icon(Icons.chevron_right, color: pal.textMuted),
    onTap: () => showGlassSheet(
      context,
      title: title,
      builder: (ctx) => Column(
        children: [
          for (final (value, label) in options)
            SheetMenuItem(
              label: label,
              trailing: label == currentLabel
                  ? Icon(Icons.check, color: ctx.pal.accent)
                  : null,
              onTap: () {
                onPick(value);
                Navigator.pop(ctx);
              },
            ),
        ],
      ),
    ),
  );
}

String _labelOf(List<(String, String)> options, String value) =>
    options.where((e) => e.$1 == value).firstOrNull?.$2 ?? value;

// ---------------- 搜索与输入 ----------------

class SearchSettingsPage extends StatelessWidget {
  const SearchSettingsPage({super.key});
  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final s = store.settings;
    const layouts = [('topRow', '顶部横排'), ('grouped', '按平台分组')];
    const scopes = [('emby', 'Emby'), ('tvboxPy', 'TVBox·Py')];
    return _SubPage(
      title: '搜索与输入',
      children: [
        _group(context, [
          _select(
            context,
            '平台列表布局',
            _labelOf(layouts, s.platformListLayout),
            layouts,
            (v) async {
              s.platformListLayout = v;
              await store.saveSettings();
            },
            subtitle: '搜索结果按平台分组展示方式',
          ),
          _switch(context, '聚合搜索', '只聚合与当前资源同类的源', s.aggregateSearch, (
            v,
          ) async {
            s.aggregateSearch = v;
            await store.saveSettings();
          }),
          _select(context, '聚合范围', _labelOf(scopes, s.aggregateScope), scopes, (
            v,
          ) async {
            s.aggregateScope = v;
            await store.saveSettings();
          }, subtitle: '当前 Emby 搜全部 Emby；当前 TVBox/Py 搜全部 TVBox/Py'),
          _switch(
            context,
            '遥控器键盘',
            '已接通：搜索页自带键盘（拼音全拼/首字母、九宫格候选）',
            s.remoteKeyboard,
            (v) async {
              s.remoteKeyboard = v;
              await store.saveSettings();
            },
          ),
        ]),
        _note(context, '聚合搜索、平台布局与遥控器键盘均已在搜索页真生效；拼音搜索支持全拼与首字母。'),
      ],
    );
  }
}

// ---------------- 组件 ----------------

class ComponentsSettingsPage extends StatelessWidget {
  const ComponentsSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final s = store.settings;
    final pal = context.pal;
    final components = importedComponentsOf(store);
    final defs = customPageDefsOf(store);
    return _SubPage(
      title: '组件',
      children: [
        _group(context, [
          for (final repo in builtinRepos)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _circleIcon(
                Icons.widgets_rounded,
                const Color(0xFF7C6BD9),
              ),
              title: Text(repo.name, style: TextStyle(color: pal.text)),
              subtitle: Text(
                repo.description,
                style: TextStyle(color: pal.textMuted),
              ),
              trailing: Switch(
                value: s.componentReposEnabled[repo.id] ?? true,
                onChanged: (v) async {
                  s.componentReposEnabled[repo.id] = v;
                  await store.saveSettings();
                },
              ),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => BuiltinRepoPage(repo: repo)),
              ),
            ),
        ]),
        _note(
          context,
          '内置数据源已真接通：豆瓣/Bangumi/蜜柑走公开接口，TMDB 用设置里的 Key（无 Key 会明确提示）。点仓库看数据源清单并逐个启停。',
        ),
        _group(context, [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _circleIcon(Icons.link_rounded, const Color(0xFF3E8BFF)),
            title: Text('从地址导入组件', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '兼容 CapyPlayer/Forward 组件，沙箱运行但可访问网络',
              style: TextStyle(color: pal.textMuted),
            ),
            onTap: () => _importComponent(context, fromFile: false),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _circleIcon(
              Icons.folder_open_rounded,
              const Color(0xFF35C759),
            ),
            title: Text('从本地文件导入组件', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '只装可信来源，组件可访问网络',
              style: TextStyle(color: pal.textMuted),
            ),
            onTap: () => _importComponent(context, fromFile: true),
          ),
          for (final component in components)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _circleIcon(
                Icons.extension_rounded,
                const Color(0xFFF59E0B),
              ),
              title: Text(component.name, style: TextStyle(color: pal.text)),
              subtitle: Text(
                '${component.metadata.modules.length} 个数据源'
                '${component.metadata.version.isNotEmpty ? ' · v${component.metadata.version}' : ''}'
                ' · 点开浏览，长按删除',
                style: TextStyle(color: pal.textMuted),
              ),
              trailing: Switch(
                value: component.enabled,
                onChanged: (v) async {
                  final list = importedComponentsOf(store);
                  final index = list.indexWhere((c) => c.id == component.id);
                  if (index >= 0) {
                    list[index] = list[index].copyWith(enabled: v);
                    await saveImportedComponents(store, list);
                  }
                },
              ),
              onTap: () => _openComponentModules(context, component),
              onLongPress: () => _confirmDeleteComponent(context, component),
            ),
        ]),
        _group(context, [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _circleIcon(
              Icons.add_box_rounded,
              const Color(0xFFE5484D),
            ),
            title: Text('新建自定义页面', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '一个组件区域，在首页换源弹窗「自定义组件」分组切换',
              style: TextStyle(color: pal.textMuted),
            ),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const CustomPageEditorPage()),
            ),
          ),
          for (final def in defs)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _circleIcon(
                Icons.dashboard_customize_rounded,
                const Color(0xFF26A6B5),
              ),
              title: Text(def.name, style: TextStyle(color: pal.text)),
              subtitle: Text(
                '${def.builtinSourceIds.length + def.componentModules.length} 个数据源'
                '${s.homeComponentPageId == def.id ? ' · 首页显示中' : ''}',
                style: TextStyle(color: pal.textMuted),
              ),
              trailing: IconButton(
                icon: Icon(Icons.delete_outline, color: pal.red),
                onPressed: () async {
                  final list = customPageDefsOf(store)
                    ..removeWhere((d) => d.id == def.id);
                  await saveCustomPageDefs(store, list);
                },
              ),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CustomPageEditorPage(existing: def),
                ),
              ),
            ),
        ]),
      ],
    );
  }

  void _openComponentModules(
    BuildContext context,
    ImportedComponent component,
  ) {
    showGlassSheet(
      context,
      title: component.name,
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (component.metadata.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                component.metadata.description,
                style: TextStyle(color: ctx.pal.textMuted, height: 1.55),
              ),
            ),
          for (final module in component.metadata.modules)
            SheetMenuItem(
              label: module.title,
              subtitle: module.description,
              icon: Icons.dataset_rounded,
              onTap: () {
                Navigator.pop(ctx);
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        WidgetModulePage(component: component, module: module),
                  ),
                );
              },
            ),
          if (component.metadata.searchModule != null)
            SheetMenuItem(
              label: component.metadata.searchModule!.title.isEmpty
                  ? '搜索'
                  : component.metadata.searchModule!.title,
              icon: Icons.search_rounded,
              onTap: () {
                Navigator.pop(ctx);
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => WidgetModulePage(
                      component: component,
                      module: component.metadata.searchModule!,
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  void _confirmDeleteComponent(
    BuildContext context,
    ImportedComponent component,
  ) {
    final store = AppScope.of(context);
    showGlassSheet(
      context,
      title: '删除组件「${component.name}」？',
      builder: (ctx) => Row(
        children: [
          Expanded(
            child: GlassActionButton(
              label: '取消',
              onTap: () => Navigator.pop(ctx),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: GlassActionButton(
              label: '删除',
              danger: true,
              onTap: () async {
                final list = importedComponentsOf(store)
                  ..removeWhere((c) => c.id == component.id);
                await saveImportedComponents(store, list);
                if (ctx.mounted) Navigator.pop(ctx);
              },
            ),
          ),
        ],
      ),
    );
  }

  void _importComponent(BuildContext context, {required bool fromFile}) {
    final store = AppScope.of(context);
    final controller = TextEditingController();
    showGlassSheet(
      context,
      title: fromFile ? '从本地文件导入组件' : '从地址导入组件',
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '安全提示：组件在沙箱运行但可访问网络，只装可信来源。导入时会解析 WidgetMetadata，解析失败会明确报错。',
            style: TextStyle(color: ctx.pal.textMuted, height: 1.55),
          ),
          const SizedBox(height: 14),
          if (!fromFile) formField(ctx, '组件地址', controller),
          GlassActionButton(
            label: fromFile ? '选择文件并导入' : '导入组件',
            primary: true,
            onTap: () async {
              try {
                var location = controller.text.trim();
                String code;
                if (fromFile) {
                  final result = await FilePicker.platform.pickFiles(
                    type: FileType.custom,
                    allowedExtensions: ['js', 'txt'],
                  );
                  final file = result?.files.firstOrNull;
                  if (file?.path == null) return;
                  location = file!.path!;
                  code = await File(location).readAsString();
                } else {
                  if (location.isEmpty) return;
                  code = await fetchText(location);
                }
                final metadata = parseWidgetMetadata(code);
                final component = ImportedComponent(
                  id: metadata.id.isNotEmpty ? metadata.id : store.newId(),
                  name: metadata.title.isNotEmpty
                      ? metadata.title
                      : p.basenameWithoutExtension(location),
                  location: location,
                  code: code,
                  metadata: metadata,
                );
                final list = importedComponentsOf(store)
                  ..removeWhere((c) => c.id == component.id)
                  ..add(component);
                await saveImportedComponents(store, list);
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) {
                  showToast(
                    context,
                    '组件「${component.name}」已导入（${metadata.modules.length} 个数据源）',
                  );
                }
              } catch (e) {
                if (context.mounted) showToast(context, '导入失败：$e');
              }
            },
          ),
        ],
      ),
    );
  }
}

// ---------------- 外观 ----------------

class AppearanceSettingsPage extends StatelessWidget {
  const AppearanceSettingsPage({super.key});

  static const accentColors = [
    (0xFFE5484D, '红色'),
    (0xFF3E8BFF, '蓝色'),
    (0xFF35C759, '绿色'),
    (0xFFF59E0B, '橙色'),
    (0xFFB45BD6, '紫色'),
    (0xFF26A6B5, '青色'),
  ];

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final s = store.settings;
    final pal = context.pal;
    const modes = [('auto', '自动'), ('dark', '深色'), ('light', '浅色')];
    const languages = [('zh-CN', '简体中文'), ('zh-TW', '繁體中文'), ('en', 'English')];
    const tvModes = [('auto', '自动（非电视）'), ('on', '开启'), ('off', '关闭')];
    return _SubPage(
      title: '外观',
      children: [
        _group(context, [
          _select(context, '外观模式', _labelOf(modes, s.appearanceMode), modes, (
            v,
          ) async {
            s.appearanceMode = v;
            s.darkMode = v != 'light';
            await store.saveSettings();
          }),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('强调色', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '当前强调色用于胶囊、按钮与选中态',
              style: TextStyle(color: pal.textMuted),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (value, _) in accentColors)
                  GestureDetector(
                    onTap: () async {
                      s.accentColorValue = value;
                      await store.saveSettings();
                    },
                    child: Container(
                      width: 26,
                      height: 26,
                      margin: const EdgeInsets.only(left: 6),
                      decoration: BoxDecoration(
                        color: Color(value),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: s.accentColorValue == value
                              ? pal.text
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('自定义背景', style: TextStyle(color: pal.text)),
            subtitle: Text(
              s.customBackground.isEmpty
                  ? '未设置'
                  : p.basename(s.customBackground),
              style: TextStyle(color: pal.textMuted),
            ),
            trailing: Icon(Icons.chevron_right, color: pal.textMuted),
            onTap: () async {
              final result = await FilePicker.platform.pickFiles(
                type: FileType.image,
              );
              final file = result?.files.firstOrNull;
              if (file?.path != null) {
                s.customBackground = file!.path!;
                await store.saveSettings();
              }
            },
          ),
          if (s.customBackground.isNotEmpty)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('清除自定义背景', style: TextStyle(color: pal.red)),
              onTap: () async {
                s.customBackground = '';
                await store.saveSettings();
              },
            ),
          _select(context, '语言', _labelOf(languages, s.language), languages, (
            v,
          ) async {
            s.language = v;
            await store.saveSettings();
          }, subtitle: '主要界面文案立即切换（深层表单暂为简体）'),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('字体与字号', style: TextStyle(color: pal.text)),
            subtitle: Slider(
              value: s.fontScale,
              min: 0.85,
              max: 1.3,
              divisions: 9,
              label: '${(s.fontScale * 100).round()}%',
              onChanged: (v) async {
                s.fontScale = v;
                await store.saveSettings();
              },
            ),
            trailing: Text(
              '${(s.fontScale * 100).round()}%',
              style: TextStyle(color: pal.textMuted),
            ),
          ),
          _switch(context, '轮椅加载动画', '关 = 普通转圈', s.wheelchairLoading, (
            v,
          ) async {
            s.wheelchairLoading = v;
            await store.saveSettings();
          }),
          _switch(context, '自适应颜色', '已接通：首页强调色跟随轮播海报主色', s.adaptiveColor, (
            v,
          ) async {
            s.adaptiveColor = v;
            await store.saveSettings();
          }),
          _switch(context, '液态玻璃', '关 = 全局同布局实色蓝灰（不回白卡）', s.glassEnabled, (
            v,
          ) async {
            s.glassEnabled = v;
            await store.saveSettings();
          }),
        ]),
        _group(context, [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('我的界面顺序', style: TextStyle(color: pal.text)),
            subtitle: Text(
              s.myPageOrder.join(' · '),
              style: TextStyle(color: pal.textMuted),
            ),
          ),
          for (var i = 0; i < s.myPageOrder.length; i++)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(s.myPageOrder[i], style: TextStyle(color: pal.text)),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: Icon(Icons.arrow_upward, color: pal.textMuted),
                    onPressed: i == 0
                        ? null
                        : () async {
                            final item = s.myPageOrder.removeAt(i);
                            s.myPageOrder.insert(i - 1, item);
                            await store.saveSettings();
                          },
                  ),
                  IconButton(
                    icon: Icon(Icons.arrow_downward, color: pal.textMuted),
                    onPressed: i == s.myPageOrder.length - 1
                        ? null
                        : () async {
                            final item = s.myPageOrder.removeAt(i);
                            s.myPageOrder.insert(i + 1, item);
                            await store.saveSettings();
                          },
                  ),
                ],
              ),
            ),
          _select(context, '电视模式', _labelOf(tvModes, s.tvMode), tvModes, (
            v,
          ) async {
            s.tvMode = v;
            await store.saveSettings();
          }, subtitle: '已接通：开启后顶部导航 + 方向键焦点（手机可手动开启验证；自动=非电视）'),
          _switch(context, '跟随设备方向自动旋转', '', s.autoRotate, (v) async {
            s.autoRotate = v;
            await store.saveSettings();
          }),
          _switch(context, '隐藏状态栏', '', s.hideStatusBar, (v) async {
            s.hideStatusBar = v;
            await store.saveSettings();
          }),
        ]),
      ],
    );
  }
}

// ---------------- 首页与导航 ----------------

class HomeNavSettingsPage extends StatelessWidget {
  const HomeNavSettingsPage({super.key});

  static const entryLabels = {
    'home': '首页',
    'discover': '发现',
    'resources': '资源',
    'live': '直播',
    'settings': '设置',
  };

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final s = store.settings;
    final pal = context.pal;
    const styles = [('glass', '玻璃导航'), ('flat', '扁平胶囊')];
    const layouts = [
      ('categories', '分类'),
      ('resources', '资源'),
      ('platforms', '平台入口'),
    ];
    return _SubPage(
      title: '首页与导航',
      children: [
        _group(context, [
          _select(context, '导航栏样式', _labelOf(styles, s.navStyle), styles, (
            v,
          ) async {
            s.navStyle = v;
            await store.saveSettings();
          }, subtitle: '首页不显示左上角换源换平台'),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('导航栏入口', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '排序与显示真生效（首页/设置不可隐藏）',
              style: TextStyle(color: pal.textMuted),
            ),
          ),
          for (final id in entryLabels.keys)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(entryLabels[id]!, style: TextStyle(color: pal.text)),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: Icon(Icons.arrow_upward, color: pal.textMuted),
                    onPressed:
                        !s.navEntries.contains(id) ||
                            s.navEntries.indexOf(id) == 0
                        ? null
                        : () async {
                            final i = s.navEntries.indexOf(id);
                            s.navEntries.removeAt(i);
                            s.navEntries.insert(i - 1, id);
                            await store.saveSettings();
                          },
                  ),
                  Switch(
                    value: s.navEntries.contains(id),
                    onChanged: (id == 'home' || id == 'settings')
                        ? null
                        : (v) async {
                            if (v) {
                              s.navEntries.add(id);
                            } else {
                              s.navEntries.remove(id);
                            }
                            await store.saveSettings();
                          },
                  ),
                ],
              ),
            ),
          _select(context, '首页布局', _labelOf(layouts, s.homeLayout), layouts, (
            v,
          ) async {
            s.homeLayout = v;
            await store.saveSettings();
          }),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('首页平台字数限制', style: TextStyle(color: pal.text)),
            subtitle: Slider(
              value: s.homePlatformNameLimit.toDouble(),
              min: 4,
              max: 20,
              divisions: 16,
              label: '${s.homePlatformNameLimit} 字',
              onChanged: (v) async {
                s.homePlatformNameLimit = v.round();
                await store.saveSettings();
              },
            ),
            trailing: Text(
              '${s.homePlatformNameLimit} 字',
              style: TextStyle(color: pal.textMuted),
            ),
          ),
          _switch(context, '首页轮播海报', '关 = 直接内容分区', s.homeCarousel, (v) async {
            s.homeCarousel = v;
            await store.saveSettings();
          }),
          _switch(
            context,
            '第二媒体界面',
            '已接通：按住底栏上滑或首页左边缘右滑打开收藏/追剧/历史',
            s.secondMediaPage,
            (v) async {
              s.secondMediaPage = v;
              await store.saveSettings();
            },
          ),
        ]),
      ],
    );
  }
}

// ---------------- 播放 ----------------

class PlaybackSettingsPage extends StatelessWidget {
  const PlaybackSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final s = store.settings;
    final pal = context.pal;
    const buttonStyles = [('text', '文字'), ('icon', '图标')];
    const subtitles = [
      ('followSource', '跟随片源'),
      ('zh-Hans', '简体中文'),
      ('zh-Hant', '繁體中文'),
      ('zh', '中文简繁皆可'),
      ('en', 'English'),
      ('ja', '日本語'),
      ('ko', '한국어'),
      ('off', '关闭字幕'),
    ];
    const detailTap = [('smallWindow', '小窗播放'), ('fullscreen', '全屏播放')];
    const brightnessModes = [('system', '跟随系统'), ('perSource', '各资源记住')];
    return _SubPage(
      title: '播放',
      children: [
        _group(context, [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('默认内核', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '${s.defaultEngine.label} · ${s.defaultEngine.description}',
              style: TextStyle(color: pal.textMuted),
            ),
            trailing: Icon(Icons.chevron_right, color: pal.textMuted),
            onTap: () => _pickEngine(context),
          ),
          _switch(
            context,
            '硬件解码',
            '关 = 软件解码（MPV hwdec 真生效）',
            s.hardwareDecode,
            (v) async {
              s.hardwareDecode = v;
              await store.saveSettings();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('内核设置', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '各内核缓冲 / 磁盘缓存 / 渲染器 / 播放日志',
              style: TextStyle(color: pal.textMuted),
            ),
            trailing: Icon(Icons.chevron_right, color: pal.textMuted),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const _KernelSettingsPage()),
            ),
          ),
          _switch(
            context,
            '播放失败自动切换内核',
            '黑屏/失败按兜底顺序切换，下一集仍用默认',
            s.autoFallback,
            (v) async {
              s.autoFallback = v;
              await store.saveSettings();
            },
          ),
          _switch(
            context,
            '播放失败自动换线路换源',
            '先换线路，再去其它平台找同一部',
            s.autoSwitchLineSource,
            (v) async {
              s.autoSwitchLineSource = v;
              await store.saveSettings();
            },
          ),
          _switch(
            context,
            '去除 m3u8 插播广告',
            '异源片段（如赌场广告）自动去掉，去错可关',
            s.removeM3u8Ads,
            (v) async {
              s.removeM3u8Ads = v;
              await store.saveSettings();
            },
          ),
        ]),
        _group(context, [
          _select(
            context,
            '播放页按钮样式',
            _labelOf(buttonStyles, s.playerButtonStyle),
            buttonStyles,
            (v) async {
              s.playerButtonStyle = v;
              await store.saveSettings();
            },
            subtitle: '倍速 / 字幕 / 弹幕 / 内核',
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('播放页按钮布局', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '顺序 / 顶上 / 底下 / 不显示',
              style: TextStyle(color: pal.textMuted),
            ),
            trailing: Icon(Icons.chevron_right, color: pal.textMuted),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const _ButtonLayoutPage()),
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('浏览器 UA', style: TextStyle(color: pal.text)),
            subtitle: Text(
              s.browserUa.isEmpty ? '默认各内核自带' : s.browserUa,
              style: TextStyle(color: pal.textMuted),
            ),
            trailing: Icon(Icons.chevron_right, color: pal.textMuted),
            onTap: () => _editText(context, '浏览器 UA', s.browserUa, (v) async {
              s.browserUa = v;
              await store.saveSettings();
            }),
          ),
          _switch(
            context,
            '后台播放',
            '切后台继续播放，锁屏/控制中心可控制播放与上下集',
            s.backgroundPlay,
            (v) async {
              s.backgroundPlay = v;
              await store.saveSettings();
            },
          ),
          _switch(
            context,
            '交换手势位置',
            s.gestureSidesSwapped ? '左侧亮度 · 右侧音量' : '左侧音量 · 右侧亮度',
            s.gestureSidesSwapped,
            (v) async {
              s.gestureSidesSwapped = v;
              await store.saveSettings();
            },
          ),
          _switch(context, '上下滑动换集', '', s.swipeEpisode, (v) async {
            s.swipeEpisode = v;
            await store.saveSettings();
          }),
          _switch(
            context,
            '双指滑动换集',
            '已接通：双指上滑下一集、下滑上一集',
            s.twoFingerSwipeEpisode,
            (v) async {
              s.twoFingerSwipeEpisode = v;
              await store.saveSettings();
            },
          ),
        ]),
        _group(context, [
          _switch(
            context,
            '默认显示弹幕',
            '进播放器按片名+集数自动匹配弹幕源',
            s.danmakuDefaultShow,
            (v) async {
              s.danmakuDefaultShow = v;
              await store.saveSettings();
            },
          ),
          _slider(
            context,
            '弹幕透明度',
            s.danmakuOpacity,
            0.1,
            1,
            '${(s.danmakuOpacity * 100).round()}%',
            (v) async {
              s.danmakuOpacity = double.parse(v.toStringAsFixed(2));
              await store.saveSettings();
            },
          ),
          _slider(
            context,
            '弹幕字号',
            s.danmakuFontSize,
            12,
            32,
            '${s.danmakuFontSize.round()}',
            (v) async {
              s.danmakuFontSize = v.roundToDouble();
              await store.saveSettings();
            },
          ),
          _slider(context, '默认倍速', s.defaultRate, 0.5, 3, '${s.defaultRate}x', (
            v,
          ) async {
            s.defaultRate = double.parse(v.toStringAsFixed(2));
            await store.saveSettings();
          }),
          _slider(
            context,
            '屏显大小',
            s.osdScale,
            0.7,
            1.5,
            '${(s.osdScale * 100).round()}%',
            (v) async {
              s.osdScale = double.parse(v.toStringAsFixed(2));
              await store.saveSettings();
            },
          ),
          _slider(
            context,
            '长按倍速',
            s.longPressRate,
            1,
            4,
            '${s.longPressRate}x',
            (v) async {
              s.longPressRate = double.parse(v.toStringAsFixed(2));
              await store.saveSettings();
            },
          ),
          _select(
            context,
            '播放亮度',
            _labelOf(brightnessModes, s.playbackBrightnessMode),
            brightnessModes,
            (v) async {
              s.playbackBrightnessMode = v;
              await store.saveSettings();
            },
            subtitle: '各资源记住自己调过的',
          ),
          _select(
            context,
            '详情页点选集',
            _labelOf(detailTap, s.detailEpisodeTap),
            detailTap,
            (v) async {
              s.detailEpisodeTap = v;
              await store.saveSettings();
            },
            subtitle: '平板横屏/电视全屏',
          ),
          _select(
            context,
            '优先字幕',
            _labelOf(subtitles, s.preferredSubtitle),
            subtitles,
            (v) async {
              s.preferredSubtitle = v;
              await store.saveSettings();
            },
          ),
        ]),
        _group(context, [
          _switch(
            context,
            '短剧预载',
            '当前集时长小于预载上限时预读下一集前段分片，下一集从本地起播',
            s.shortDramaPreload,
            (v) async {
              s.shortDramaPreload = v;
              await store.saveSettings();
            },
          ),
          _slider(
            context,
            '预载时长上限',
            s.preloadLimitMinutes.toDouble(),
            1,
            15,
            '${s.preloadLimitMinutes} 分钟',
            (v) async {
              s.preloadLimitMinutes = v.round();
              await store.saveSettings();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('清理短剧预载缓存', style: TextStyle(color: pal.text)),
            subtitle: FutureBuilder<int>(
              future: DownloadManager.instance.preloadCacheSize(),
              builder: (_, snap) => Text(
                '当前 ${_fmtSize(snap.data ?? 0)}（预载分片缓存，不含手动下载）',
                style: TextStyle(color: pal.textMuted),
              ),
            ),
            trailing: Icon(Icons.chevron_right, color: pal.textMuted),
            onTap: () async {
              await DownloadManager.instance.clearPreloadCache();
              if (context.mounted) showToast(context, '预载缓存已清理');
            },
          ),
          _select(
            context,
            '进入播放器方向',
            _labelOf(const [
              ('landscape', '强制横屏'),
              ('auto', '自动'),
              ('portrait', '竖屏'),
            ], s.enterOrientation),
            const [('landscape', '强制横屏'), ('auto', '自动'), ('portrait', '竖屏')],
            (v) async {
              s.enterOrientation = v;
              await store.saveSettings();
            },
          ),
        ]),
      ],
    );
  }

  Widget _slider(
    BuildContext context,
    String title,
    double value,
    double min,
    double max,
    String label,
    ValueChanged<double> onChanged,
  ) {
    final pal = context.pal;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title, style: TextStyle(color: pal.text)),
      subtitle: Slider(
        value: value.clamp(min, max),
        min: min,
        max: max,
        onChanged: onChanged,
      ),
      trailing: Text(label, style: TextStyle(color: pal.textMuted)),
    );
  }

  void _pickEngine(BuildContext context) {
    final store = AppScope.of(context);
    showGlassSheet(
      context,
      title: '默认播放内核',
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final id in PlayerEngineId.values)
            SheetMenuItem(
              label: '${id.label}${id.isWired ? '' : '（待接通）'}',
              trailing: store.settings.defaultEngine == id
                  ? Icon(Icons.check, color: ctx.pal.accent)
                  : null,
              onTap: () async {
                if (!id.isWired) {
                  showToast(
                    context,
                    '${id.label} 内核尚未集成（离线依赖/许可证卡点见 docs/kernels.md）',
                  );
                  return;
                }
                store.settings.defaultEngine = id;
                store.settings.fallbackOrder = [
                  id,
                  ...PlayerEngineId.values.where((e) => e.isWired && e != id),
                ];
                await store.saveSettings();
                if (ctx.mounted) Navigator.pop(ctx);
              },
            ),
          const SizedBox(height: 8),
          Text(
            '从当前进度继续播放。杜比 P5 出现紫绿画面时用 AVPlayer + 硬解；不同内核的音轨、字幕能力可能不同。',
            style: TextStyle(color: ctx.pal.textMuted, height: 1.5),
          ),
        ],
      ),
    );
  }

  void _editText(
    BuildContext context,
    String title,
    String initial,
    ValueChanged<String> onSave,
  ) {
    final controller = TextEditingController(text: initial);
    showGlassSheet(
      context,
      title: title,
      builder: (ctx) => Column(
        children: [
          formField(ctx, title, controller, hint: '留空 = 默认'),
          GlassActionButton(
            label: '保存',
            primary: true,
            onTap: () {
              onSave(controller.text.trim());
              Navigator.pop(ctx);
            },
          ),
        ],
      ),
    );
  }
}

String _fmtSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

class _KernelSettingsPage extends StatelessWidget {
  const _KernelSettingsPage();
  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    return _SubPage(
      title: '内核设置',
      children: [
        _group(context, [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _circleIcon(
              Icons.article_rounded,
              const Color(0xFF5B7A99),
            ),
            title: Text('播放日志', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '查看/复制/清空内核日志（MPV 日志开关在下方）',
              style: TextStyle(color: pal.textMuted),
            ),
            trailing: Icon(Icons.chevron_right, color: pal.textMuted),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const PlaybackLogPage()),
            ),
          ),
        ]),
        for (final id in PlayerEngineId.values)
          _group(context, [
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                '${id.label}${id.isWired ? '' : '（待接通）'}',
                style: TextStyle(color: pal.text, fontWeight: FontWeight.w800),
              ),
              subtitle: Text(
                id.description,
                style: TextStyle(color: pal.textMuted),
              ),
            ),
            for (final (key, label, options) in [
              ('buffer', '缓冲时长', ['5 秒', '10 秒', '30 秒', '自动']),
              ('diskCache', '磁盘缓存', ['关', '256 MB', '1 GB', '自动']),
              ('renderer', '渲染器', ['自动', 'GPU', 'CPU']),
              ('log', '播放日志', ['关', '开']),
            ])
              _select(
                context,
                label,
                '${(store.settings.kernelSettings[id.name] as Map?)?[key] ?? options.last}',
                [for (final o in options) (o, o)],
                (v) async {
                  final map = Map<String, dynamic>.from(
                    (store.settings.kernelSettings[id.name] as Map?) ?? {},
                  );
                  map[key] = v;
                  store.settings.kernelSettings[id.name] = map;
                  await store.saveSettings();
                },
              ),
          ]),
        _note(
          context,
          '已真应用：MPV 缓冲时长/磁盘缓存（超限自动清理）/渲染器/播放日志全部生效；'
          'AVPlayer 应用缓冲时长，磁盘缓存与渲染器由系统托管；MDK/KSPlayer 未接通，参数只存不用。',
        ),
      ],
    );
  }
}

class _ButtonLayoutPage extends StatelessWidget {
  const _ButtonLayoutPage();
  static const labels = {
    'rate': '倍速',
    'episodes': '选集',
    'tracks': '字幕/音轨',
    'kernel': '内核',
  };

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final s = store.settings;
    final pal = context.pal;
    const positions = [('top', '顶上'), ('bottom', '底下'), ('hidden', '不显示')];
    return _SubPage(
      title: '播放页按钮布局',
      children: [
        _group(context, [
          for (var i = 0; i < s.playerButtonOrder.length; i++)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                labels[s.playerButtonOrder[i]] ?? s.playerButtonOrder[i],
                style: TextStyle(color: pal.text),
              ),
              subtitle: Text(
                _labelOf(
                  positions,
                  s.playerButtonPositions[s.playerButtonOrder[i]] ?? 'bottom',
                ),
                style: TextStyle(color: pal.textMuted),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: Icon(Icons.arrow_upward, color: pal.textMuted),
                    onPressed: i == 0
                        ? null
                        : () async {
                            final item = s.playerButtonOrder.removeAt(i);
                            s.playerButtonOrder.insert(i - 1, item);
                            await store.saveSettings();
                          },
                  ),
                  IconButton(
                    icon: Icon(Icons.tune_rounded, color: pal.textMuted),
                    onPressed: () {
                      final id = s.playerButtonOrder[i];
                      showGlassSheet(
                        context,
                        title: '${labels[id]}位置',
                        builder: (ctx) => Column(
                          children: [
                            for (final (value, label) in positions)
                              SheetMenuItem(
                                label: label,
                                onTap: () async {
                                  s.playerButtonPositions[id] = value;
                                  await store.saveSettings();
                                  if (ctx.mounted) Navigator.pop(ctx);
                                },
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
        ]),
        _note(context, '顺序与顶上/底下/不显示已在播放页真生效。'),
      ],
    );
  }
}

// ---------------- 弹幕源 ----------------

/// 弹幕源页实现在 danmaku_pages.dart（D 组真接）。
class DanmakuSettingsPage extends StatelessWidget {
  const DanmakuSettingsPage({super.key});
  @override
  Widget build(BuildContext context) => const DanmakuSourcesPage();
}

// ---------------- 媒体徽章 ----------------

class BadgeSettingsPage extends StatefulWidget {
  const BadgeSettingsPage({super.key});
  @override
  State<BadgeSettingsPage> createState() => _BadgeSettingsPageState();
}

class _BadgeSettingsPageState extends State<BadgeSettingsPage> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action, String ok) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) showToast(context, ok);
    } catch (e) {
      if (mounted) {
        showToast(context, '$e'.replaceFirst('FormatException: ', ''));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _selectPack(String id) async {
    final store = AppScope.of(context);
    store.settings.badgePack = id;
    await store.saveSettings();
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final s = store.settings;
    final pal = context.pal;
    return _SubPage(
      title: '媒体徽章',
      children: [
        _group(context, [
          _switch(context, '启用媒体徽章', '', s.badgeEnabled, (v) async {
            s.badgeEnabled = v;
            await store.saveSettings();
          }),
          _switch(context, '在播放器中显示', '', s.badgeInPlayer, (v) async {
            s.badgeInPlayer = v;
            await store.saveSettings();
          }),
          _switch(context, '随播放控件显示或隐藏', '关 = 一直留在画面', s.badgeFollowControls, (
            v,
          ) async {
            s.badgeFollowControls = v;
            await store.saveSettings();
          }),
          _switch(context, '在资源卡片中显示', '', s.badgeInCards, (v) async {
            s.badgeInCards = v;
            await store.saveSettings();
          }),
        ]),
        _group(context, [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('徽章包', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '分辨率 / HDR / 音频规格，点选立即切换预览与播放器',
              style: TextStyle(color: pal.textMuted),
            ),
          ),
          _packTile(context, id: 'builtin', name: '内置徽章', subtitle: '金色透明文字徽章'),
          _packTile(
            context,
            id: 'obsidian',
            name: 'Obsidian 内置离线徽章',
            subtitle: '内置冷白蓝文字样式（不含第三方图标素材）',
          ),
          FutureBuilder<List<BadgePack>>(
            future: BadgePackStore.instance.load(),
            builder: (context, snap) {
              final packs = snap.data ?? const <BadgePack>[];
              return Column(
                children: [
                  for (final pack in packs)
                    _packTile(
                      context,
                      id: pack.id,
                      name: pack.name,
                      subtitle:
                          '${pack.iconCount} 个图标 · 已离线缓存'
                          '${pack.sourceUrl.isNotEmpty ? ' · 可更新' : ''}',
                      pack: pack,
                    ),
                ],
              );
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _circleIcon(Icons.add_rounded, const Color(0xFFB45BD6)),
            title: Text('导入徽章包', style: TextStyle(color: pal.text)),
            subtitle: Text(
              _busy ? '处理中…' : 'zip / 文件夹 / 地址下载，导入后离线可用',
              style: TextStyle(color: pal.textMuted),
            ),
            onTap: _busy ? null : () => _importPack(context),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('徽章包离线缓存', style: TextStyle(color: pal.text)),
            subtitle: FutureBuilder<int>(
              future: BadgePackStore.instance.cacheSize(),
              builder: (_, snap) => Text(
                '已占用 ${_fmtSize(snap.data ?? 0)}（删除徽章包即释放）',
                style: TextStyle(color: pal.textMuted),
              ),
            ),
          ),
        ]),
        _note(
          context,
          '包格式：zip/文件夹里放图标图片，文件名即徽章词（如 4K.png、Dolby Vision.png、WEB-DL.png），'
          '或带 manifest.json 指定映射。选中导入包后，匹配到的徽章显示图标，其余仍透明文字。',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
          child: Text(
            '效果预览（透明无底 · 等级色粗字描边，不遮挡画面）',
            style: TextStyle(color: pal.textMuted, fontSize: 13),
          ),
        ),
        for (final preview in [
          'WEB-DL 28GB · 25Mbps · 4K · Dolby Vision · Dolby Digital+ Atmos · 5.1',
          'WEB-DL 720p',
          'BluRay Remux 76GB · 88Mbps · 4K · HDR10 · Dolby TrueHD Atmos · 7.1',
        ])
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
            child: Container(
              height: 92,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                gradient: const LinearGradient(
                  colors: [Color(0xFF2A4A6B), Color(0xFF0D1622)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              padding: const EdgeInsets.all(14),
              alignment: Alignment.bottomLeft,
              child: BadgeLine(text: preview, fontSize: 14),
            ),
          ),
      ],
    );
  }

  Widget _packTile(
    BuildContext context, {
    required String id,
    required String name,
    required String subtitle,
    BadgePack? pack,
  }) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final selected = store.settings.badgePack == id;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        color: selected ? pal.accent : pal.textMuted,
      ),
      title: Text(name, style: TextStyle(color: pal.text)),
      subtitle: Text(subtitle, style: TextStyle(color: pal.textMuted)),
      trailing: pack == null
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (pack.sourceUrl.isNotEmpty)
                  IconButton(
                    icon: Icon(Icons.refresh_rounded, color: pal.textMuted),
                    tooltip: '更新',
                    onPressed: _busy
                        ? null
                        : () => _run(() async {
                            await BadgePackStore.instance.update(
                              pack,
                              httpClient: store.injectedHttpClient,
                            );
                            setState(() {});
                          }, '徽章包已更新'),
                  ),
                IconButton(
                  icon: Icon(Icons.delete_outline, color: pal.red),
                  tooltip: '删除',
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                          await BadgePackStore.instance.delete(pack);
                          store.settings.importedBadgePacks.remove(pack.id);
                          if (store.settings.badgePack == pack.id) {
                            store.settings.badgePack = 'builtin';
                          }
                          await store.saveSettings();
                          setState(() {});
                        }, '徽章包已删除'),
                ),
              ],
            ),
      onTap: () => _selectPack(id),
    );
  }

  void _importPack(BuildContext context) {
    final store = AppScope.of(context);
    final controller = TextEditingController();
    showGlassSheet(
      context,
      title: '导入徽章包',
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GlassActionButton(
            label: '从 zip 文件导入',
            primary: true,
            onTap: () async {
              Navigator.pop(ctx);
              final result = await FilePicker.platform.pickFiles(
                type: FileType.custom,
                allowedExtensions: ['zip'],
                withData: true,
              );
              final file = result?.files.firstOrNull;
              if (file == null) return;
              await _run(() async {
                final bytes =
                    file.bytes ??
                    (file.path != null
                        ? await File(file.path!).readAsBytes()
                        : null);
                if (bytes == null) {
                  throw const FormatException('读不到所选文件');
                }
                final pack = await BadgePackStore.instance.importZipBytes(
                  bytes,
                  fallbackName: p.basenameWithoutExtension(file.name),
                );
                store.settings.importedBadgePacks.add(pack.id);
                await _selectPack(pack.id);
                setState(() {});
              }, '徽章包已导入并启用');
            },
          ),
          const SizedBox(height: 10),
          GlassActionButton(
            label: '从文件夹导入',
            onTap: () async {
              Navigator.pop(ctx);
              final path = await FilePicker.platform.getDirectoryPath();
              if (path == null) return;
              await _run(() async {
                final pack = await BadgePackStore.instance.importFolder(path);
                store.settings.importedBadgePacks.add(pack.id);
                await _selectPack(pack.id);
                setState(() {});
              }, '徽章包已导入并启用');
            },
          ),
          const SizedBox(height: 16),
          formField(ctx, '徽章包地址（zip 直链，可更新）', controller),
          GlassActionButton(
            label: '下载并导入',
            onTap: () async {
              final url = controller.text.trim();
              if (url.isEmpty) return;
              Navigator.pop(ctx);
              await _run(() async {
                final pack = await BadgePackStore.instance.importUrl(
                  url,
                  httpClient: store.injectedHttpClient,
                );
                store.settings.importedBadgePacks.add(pack.id);
                await _selectPack(pack.id);
                setState(() {});
              }, '徽章包已下载并启用');
            },
          ),
        ],
      ),
    );
  }
}

// ---------------- TMDB ----------------

class TmdbSettingsPage extends StatefulWidget {
  const TmdbSettingsPage({super.key});
  @override
  State<TmdbSettingsPage> createState() => _TmdbSettingsPageState();
}

class _TmdbSettingsPageState extends State<TmdbSettingsPage> {
  late final _apiBase = TextEditingController(text: _s.tmdbApiBase);
  late final _apiKey = TextEditingController(text: _s.tmdbApiKey);
  late final _apiProxy = TextEditingController(text: _s.tmdbApiProxy);
  late final _imageProxy = TextEditingController(text: _s.tmdbImageProxy);
  bool _testing = false;
  String? _testResult;

  AppSettings get _s => AppScope.of(context).settings;

  Future<void> _save() async {
    final store = AppScope.of(context);
    _s
      ..tmdbApiBase = _apiBase.text.trim()
      ..tmdbApiKey = _apiKey.text.trim()
      ..tmdbApiProxy = _apiProxy.text.trim()
      ..tmdbImageProxy = _imageProxy.text.trim();
    await store.saveSettings();
  }

  Future<void> _saveAndTest() async {
    await _save();
    if (!mounted) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      await AppScope.of(context).tmdbClient().testConnection();
      _testResult = '测试成功：TMDB 接口连通（Key 已存 Keychain）';
    } on TmdbException catch (e) {
      _testResult = e.message;
    } catch (e) {
      _testResult = '测试失败：$e';
    }
    if (mounted) setState(() => _testing = false);
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final s = store.settings;
    final pal = context.pal;
    const languages = [
      ('zh-CN', '简体中文（中国大陆）'),
      ('zh-TW', '繁體中文（台灣）'),
      ('en-US', 'English (US)'),
      ('ja-JP', '日本語'),
    ];
    const posterSources = [('tmdb', 'TMDB'), ('bilibili', 'Bilibili')];
    return _SubPage(
      title: 'TMDB',
      children: [
        _group(context, [
          formField(context, 'TMDB 接口地址', _apiBase),
          formField(context, 'API Key v3', _apiKey, obscure: true),
          formField(context, 'API 代理地址（可选）', _apiProxy),
          formField(context, '图片代理地址（可选）', _imageProxy),
          Text(
            '兼容 TMDB v3。代理留空直连；填域名自动补 /3 或 /t/p，完整路径原样用。配置 API 代理后 Key 会发给代理，只用可信地址。',
            style: TextStyle(color: pal.textMuted, fontSize: 13, height: 1.55),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: GlassActionButton(
                  label: '保存',
                  onTap: () async {
                    await _save();
                    if (context.mounted) showToast(context, '已保存');
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: GlassActionButton(
                  label: _testing ? '测试中…' : '保存并测试',
                  primary: true,
                  onTap: _testing ? null : _saveAndTest,
                ),
              ),
            ],
          ),
          if (_testResult != null) ...[
            const SizedBox(height: 12),
            Text(_testResult!, style: TextStyle(color: pal.textMuted)),
          ],
        ]),
        _group(context, [
          _switch(
            context,
            '详情元数据刮削',
            '已接通：可靠匹配才用高清海报补演员，不确定保留源信息；关时完全不请求',
            s.tmdbScrapeEnabled,
            (v) async {
              s.tmdbScrapeEnabled = v;
              await store.saveSettings();
            },
          ),
          _select(
            context,
            '资料语言/地区',
            _labelOf(languages, s.tmdbLanguageRegion),
            languages,
            (v) async {
              s.tmdbLanguageRegion = v;
              await store.saveSettings();
            },
          ),
          _select(
            context,
            '海报视频来源',
            _labelOf(posterSources, s.posterVideoSource),
            posterSources,
            (v) async {
              s.posterVideoSource = v;
              await store.saveSettings();
            },
            subtitle: '已接通：详情/首页轮播静音预告；Bilibili 搜不到自动回退 TMDB',
          ),
          _switch(
            context,
            '视频预览优先',
            '已接通：开 = 静音播放预告，失败保留海报；关 = 只显示海报',
            s.videoPreviewFirst,
            (v) async {
              s.videoPreviewFirst = v;
              await store.saveSettings();
            },
          ),
          _switch(
            context,
            '首页 TMDB 数据',
            '已接通：首页显示 TMDB 推荐，点击后在我的源里搜',
            s.homeTmdbData,
            (v) async {
              s.homeTmdbData = v;
              await store.saveSettings();
            },
          ),
        ]),
        _group(context, [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('刮削缓存', style: TextStyle(color: pal.text)),
            subtitle: FutureBuilder<int>(
              future: store.tmdbCacheSize(),
              builder: (_, snap) => Text(
                '已缓存 ${_fmtSize(snap.data ?? 0)}（刮削结果 + 海报剧照）',
                style: TextStyle(color: pal.textMuted),
              ),
            ),
            trailing: GlassActionButton(
              label: '清除',
              onTap: () async {
                await store.clearTmdbCache();
                if (context.mounted) showToast(context, '刮削缓存已清除');
                setState(() {});
              },
            ),
          ),
        ]),
        _note(
          context,
          '刮削结果会记住并缓存海报剧照；连载剧缓存过期后自动重新拉详情更新分集，详情页也可手动重新刮削。Key 只存 Keychain。',
        ),
      ],
    );
  }
}
