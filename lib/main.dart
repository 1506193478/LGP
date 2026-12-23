/// LGP：多格式 iOS 播放器。
/// iOS 16 优先；液态玻璃自绘组件 liquid_glass_widgets 1.22.0。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:media_kit/media_kit.dart';

import 'adaptive_color.dart';
import 'glass.dart';
import 'l10n.dart';
import 'pages_main.dart';
import 'pages_resources.dart';
import 'second_media.dart';
import 'settings_pages.dart';
import 'store.dart';
import 'tv_mode.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassWidgets.initialize();
  MediaKit.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  final store = AppStore();
  await store.load();
  runApp(LiquidGlassWidgets.wrap(child: LgpApp(store: store)));
}

class LgpApp extends StatelessWidget {
  const LgpApp({super.key, required this.store});
  final AppStore store;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      store: store,
      child: ValueListenableBuilder<int?>(
        // 自适应颜色取到新主色时整树重建，强调色立即跟随海报。
        valueListenable: adaptiveAccent,
        builder: (context, _, _) {
          final pal = context.pal;
          return MaterialApp(
            title: 'LGP',
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              useMaterial3: true,
              brightness: store.settings.darkMode
                  ? Brightness.dark
                  : Brightness.light,
              scaffoldBackgroundColor: pal.bg,
              colorScheme: ColorScheme.fromSeed(
                seedColor: pal.accent,
                brightness: store.settings.darkMode
                    ? Brightness.dark
                    : Brightness.light,
              ),
            ),
            builder: (context, child) {
              // 字体与字号真生效；隐藏状态栏真生效。
              SystemChrome.setEnabledSystemUIMode(
                store.settings.hideStatusBar
                    ? SystemUiMode.immersiveSticky
                    : SystemUiMode.edgeToEdge,
              );
              return MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(store.settings.fontScale),
                ),
                child: child ?? const SizedBox.shrink(),
              );
            },
            home: const RootShell(),
          );
        },
      ),
    );
  }
}

class RootShell extends StatefulWidget {
  const RootShell({super.key});
  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  int _index = 0;
  double _edgeSwipeDx = 0;
  bool _edgeSwipeArmed = false;

  static const _pageIcons = <String, IconData>{
    'home': Icons.home_rounded,
    'discover': Icons.explore_rounded,
    'resources': Icons.layers_rounded,
    'live': Icons.live_tv_rounded,
    'settings': Icons.settings_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final store = AppScope.of(context);
    final str = context.str;
    // 导航栏入口排序/显示真生效（至少保留首页与设置）；文案跟随语言。
    var entries = store.settings.navEntries
        .where(_pageIcons.containsKey)
        .toList();
    if (!entries.contains('home')) entries = ['home', ...entries];
    if (!entries.contains('settings')) entries = [...entries, 'settings'];
    final index = _index.clamp(0, entries.length - 1);
    final navItems = [for (final id in entries) (_pageIcons[id]!, str.t(id))];
    Widget pageFor(String id) => switch (id) {
      'discover' => const DiscoverPage(),
      'resources' => const ResourcesPage(),
      'live' => const LivePage(),
      'settings' => const SettingsPage(),
      _ => HomePage(
        onGoResources: () =>
            setState(() => _index = entries.indexOf('resources').clamp(0, 99)),
      ),
    };
    final pages = [for (final id in entries) pageFor(id)];
    final tv = tvModeOn(context);
    final secondMedia = store.settings.secondMediaPage;
    final onHome = entries[index] == 'home';
    Widget content = IndexedStack(index: index, children: pages);
    if (secondMedia && onHome && !tv) {
      // 首页左边缘右滑 -> 第二媒体界面（收藏/追剧/历史）。
      content = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (d) {
          _edgeSwipeArmed = d.globalPosition.dx < 28;
          _edgeSwipeDx = 0;
        },
        onHorizontalDragUpdate: (d) {
          if (!_edgeSwipeArmed) return;
          _edgeSwipeDx += d.delta.dx;
          if (_edgeSwipeDx > 72) {
            _edgeSwipeArmed = false;
            openSecondMedia(context);
          }
        },
        child: content,
      );
    }
    return Scaffold(
      backgroundColor: pal.bg,
      body: Stack(
        children: [
          if (store.settings.customBackground.isNotEmpty &&
              File(store.settings.customBackground).existsSync())
            Positioned.fill(
              child: Image.file(
                File(store.settings.customBackground),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [pal.bg, pal.bgDeep],
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                ),
              ),
            ),
          ),
          if (tv)
            Column(
              children: [
                TvTopNav(
                  index: index,
                  items: navItems,
                  onChanged: (i) => setState(() => _index = i),
                ),
                Expanded(child: content),
              ],
            )
          else
            content,
        ],
      ),
      // 电视模式用顶部导航，底栏胶囊隐藏；方向键焦点走默认遍历。
      bottomNavigationBar: tv
          ? null
          : BottomCapsule(
              index: index,
              items: navItems,
              flat: store.settings.navStyle == 'flat',
              onChanged: (i) => setState(() => _index = i),
              // 按住底栏上滑 -> 第二媒体界面。
              onLongPressSwipeUp: secondMedia
                  ? () => openSecondMedia(context)
                  : null,
            ),
    );
  }
}
