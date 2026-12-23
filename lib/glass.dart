/// 液态玻璃双材质系统：
/// - 玻璃开：liquid_glass_widgets 自绘蓝灰玻璃（iOS 16 可运行）；
/// - 玻璃关：同布局实色蓝灰，绝无 Pv 白卡；
/// - 深/浅模式都走蓝灰底卡。海报/详情沉浸少玻璃，
///   玻璃用在胶囊/搜索/按钮/底卡/弹层。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'adaptive_color.dart';
import 'store.dart';

class AppScope extends InheritedNotifier<AppStore> {
  const AppScope({super.key, required AppStore store, required super.child})
    : super(notifier: store);

  static AppStore of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
}

class Palette {
  const Palette(this.dark, {this.accentValue = 0xFF3E8BFF});
  final bool dark;
  final int accentValue;

  Color get bg => dark ? const Color(0xFF0A0E13) : const Color(0xFFD7E2EE);
  Color get bgDeep => dark ? const Color(0xFF05070A) : const Color(0xFFB9CCDF);

  /// 实色蓝灰底卡（玻璃关时用；浅色也不是白卡）。
  Color get surface => dark ? const Color(0xFF1B2531) : const Color(0xFFAFC6DB);
  Color get surfaceAlt =>
      dark ? const Color(0xFF232F3E) : const Color(0xFF9FB9D2);
  Color get glassTint =>
      dark ? const Color(0x9934465E) : const Color(0x998FB2D2);
  Color get border => dark ? const Color(0x33FFFFFF) : const Color(0x33455E78);
  Color get text => dark ? const Color(0xFFF2F6FB) : const Color(0xFF12202F);
  Color get textMuted =>
      dark ? const Color(0xFF9DB0C3) : const Color(0xFF40566C);
  Color get accent => Color(accentValue);
  Color get green => const Color(0xFF35C759);
  Color get red => const Color(0xFFFF453A);
  Color get orange => const Color(0xFFFF9F0A);
}

extension PaletteX on BuildContext {
  Palette get pal {
    final settings = AppScope.of(this).settings;
    final dark = switch (settings.appearanceMode) {
      'dark' => true,
      'light' => false,
      _ => MediaQuery.platformBrightnessOf(this) == Brightness.dark,
    };
    // 自适应颜色开启且已从海报取到主色时，强调色跟随海报。
    final accent = settings.adaptiveColor && adaptiveAccent.value != null
        ? adaptiveAccent.value!
        : settings.accentColorValue;
    return Palette(dark, accentValue: accent);
  }

  bool get glassOn => AppScope.of(this).settings.glassEnabled;
}

/// 统一表面：玻璃开走 GlassContainer，关走同布局实色蓝灰。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = 24,
    this.padding,
    this.margin,
    this.borderColor,
    this.borderWidth = 1,
    this.onTap,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final Color? borderColor;
  final double borderWidth;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final inner = Padding(padding: padding ?? EdgeInsets.zero, child: child);
    Widget surface;
    if (context.glassOn) {
      surface = GlassContainer(
        shape: LiquidRoundedSuperellipse(borderRadius: radius),
        color: pal.glassTint,
        clipBehavior: Clip.antiAlias,
        child: inner,
      );
      if (borderColor != null) {
        surface = Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: borderColor!, width: borderWidth),
          ),
          child: surface,
        );
      }
    } else {
      surface = Container(
        decoration: BoxDecoration(
          color: pal.surface,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: borderColor ?? pal.border,
            width: borderWidth,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: inner,
      );
    }
    if (margin != null) surface = Padding(padding: margin!, child: surface);
    if (onTap != null) {
      surface = GestureDetector(onTap: onTap, child: surface);
    }
    return surface;
  }
}

/// 液态按钮：玻璃开用 GlassButton.custom（果冻拉伸），关用实色蓝灰。
/// 方向键焦点可达（电视模式）：聚焦高亮描边，回车/空格触发。
class GlassActionButton extends StatefulWidget {
  const GlassActionButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.primary = false,
    this.danger = false,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool primary;
  final bool danger;

  @override
  State<GlassActionButton> createState() => _GlassActionButtonState();
}

class _GlassActionButtonState extends State<GlassActionButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final label = widget.label;
    final onTap = widget.onTap;
    final icon = widget.icon;
    final primary = widget.primary;
    final fg = widget.danger
        ? pal.red
        : primary
        ? Colors.white
        : pal.text;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: 6),
        ],
        Text(
          label,
          style: TextStyle(
            color: fg,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
    final Widget button;
    if (context.glassOn && onTap != null) {
      button = GlassButton.custom(
        onTap: onTap,
        height: 48,
        color: primary ? pal.accent.withValues(alpha: 0.75) : pal.glassTint,
        shape: const LiquidRoundedSuperellipse(borderRadius: 24),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: content,
        ),
      );
    } else {
      button = GestureDetector(
        onTap: onTap,
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            color: primary ? pal.accent : pal.surfaceAlt,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: pal.border),
          ),
          child: Center(child: content),
        ),
      );
    }
    if (onTap == null) return button;
    return FocusableActionDetector(
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onTap();
            return null;
          },
        ),
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          border: Border.all(
            color: _focused ? pal.accent : Colors.transparent,
            width: 2.5,
          ),
        ),
        child: button,
      ),
    );
  }
}

/// 底部五项液态胶囊，选中指示 morph 滑动。
class BottomCapsule extends StatelessWidget {
  const BottomCapsule({
    super.key,
    required this.index,
    required this.onChanged,
    this.items = defaultItems,
    this.flat = false,
    this.onLongPressSwipeUp,
  });

  final int index;
  final ValueChanged<int> onChanged;
  final List<(IconData, String)> items;

  /// 按住底栏上滑（第二媒体界面入口）；null 时不识别。
  final VoidCallback? onLongPressSwipeUp;

  /// 扁平胶囊样式（设置：导航栏样式）。
  final bool flat;

  static const defaultItems = <(IconData, String)>[
    (Icons.home_rounded, '首页'),
    (Icons.explore_rounded, '发现'),
    (Icons.layers_rounded, '资源'),
    (Icons.live_tv_rounded, '直播'),
    (Icons.settings_rounded, '设置'),
  ];

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    var swipeFired = false;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPressStart: (_) => swipeFired = false,
          onLongPressMoveUpdate: onLongPressSwipeUp == null
              ? null
              : (details) {
                  if (!swipeFired && details.offsetFromOrigin.dy < -45) {
                    swipeFired = true;
                    onLongPressSwipeUp!();
                  }
                },
          child: GlassSurface(
            radius: flat ? 22 : 34,
            padding: const EdgeInsets.all(6),
            child: LayoutBuilder(
              builder: (context, c) {
                final w = c.maxWidth / items.length;
                return SizedBox(
                  height: 56,
                  child: Stack(
                    children: [
                      AnimatedPositioned(
                        duration: const Duration(milliseconds: 380),
                        curve: Curves.easeOutBack,
                        left: w * index,
                        top: 0,
                        width: w,
                        height: 56,
                        child: Container(
                          decoration: BoxDecoration(
                            color: pal.accent.withValues(alpha: 0.28),
                            borderRadius: BorderRadius.circular(28),
                            border: Border.all(
                              color: pal.accent.withValues(alpha: 0.55),
                            ),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          for (var i = 0; i < items.length; i++)
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => onChanged(i),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      items[i].$1,
                                      size: 23,
                                      color: i == index
                                          ? pal.accent
                                          : pal.textMuted,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      items[i].$2,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: i == index
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: i == index
                                            ? pal.text
                                            : pal.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// 液态弹层（··· 面板 / 内核面板 / 筛选等统一走这里）。
Future<T?> showGlassSheet<T>(
  BuildContext context, {
  required String title,
  required Widget Function(BuildContext) builder,
}) {
  final store = AppScope.of(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => AppScope(
      store: store,
      child: Builder(
        builder: (ctx) {
          final pal = ctx.pal;
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(ctx).viewInsets.bottom,
            ),
            child: GlassSurface(
              radius: 30,
              margin: const EdgeInsets.fromLTRB(10, 0, 10, 12),
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 42,
                      height: 5,
                      decoration: BoxDecoration(
                        color: pal.textMuted.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            color: pal.text,
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => Navigator.pop(ctx),
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: pal.surfaceAlt,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.close, size: 18, color: pal.text),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Flexible(child: SingleChildScrollView(child: builder(ctx))),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

/// 弹层菜单行。
class SheetMenuItem extends StatelessWidget {
  const SheetMenuItem({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.danger = false,
    this.trailing,
    this.subtitle = '',
  });

  final String label;
  final VoidCallback onTap;
  final IconData? icon;
  final String subtitle;
  final bool danger;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final color = danger ? pal.red : pal.text;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 4),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 20, color: color),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: color,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      style: TextStyle(color: pal.textMuted, fontSize: 12),
                    ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

void showToast(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
  );
}

String timeAgo(DateTime? t) {
  if (t == null) return '未检测';
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return '刚刚';
  if (d.inMinutes < 60) return '${d.inMinutes} 分钟前';
  if (d.inHours < 24) return '${d.inHours} 小时前';
  return '${d.inDays} 天前';
}

/// 加载动画：轮椅加载动画开 = 旋转无障碍图标，关 = 普通转圈。
class AppLoading extends StatelessWidget {
  const AppLoading({super.key, this.size = 36});
  final double size;

  @override
  Widget build(BuildContext context) {
    final settings = AppScope.of(context).settings;
    if (!settings.wheelchairLoading) {
      return SizedBox(
        width: size,
        height: size,
        child: const CircularProgressIndicator(),
      );
    }
    return _WheelchairSpinner(size: size, color: context.pal.accent);
  }
}

class _WheelchairSpinner extends StatefulWidget {
  const _WheelchairSpinner({required this.size, required this.color});
  final double size;
  final Color color;
  @override
  State<_WheelchairSpinner> createState() => _WheelchairSpinnerState();
}

class _WheelchairSpinnerState extends State<_WheelchairSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RotationTransition(
      turns: _c,
      child: Icon(
        Icons.accessible_forward_rounded,
        size: widget.size,
        color: widget.color,
      ),
    );
  }
}
