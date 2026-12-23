/// 电视模式：顶部导航 + 方向键焦点框架。
/// 手机上在设置 → 外观 → 电视模式手动开启即可验证：
/// 底栏胶囊换成顶部导航，方向键（外接键盘/遥控器）在
/// 导航、海报、按钮之间移动焦点（高亮描边），回车/空格确认。
/// 「自动」在手机上 = 非电视（iOS 无电视形态检测接口，诚实标注）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'glass.dart';

/// 当前是否电视模式（手动开启才算；自动在手机上为关）。
bool tvModeOn(BuildContext context) =>
    AppScope.of(context).settings.tvMode == 'on';

/// 可聚焦点击包装：方向键移动到它时高亮描边，回车/空格触发 onTap。
/// 手机触摸行为不变。
class FocusableTap extends StatefulWidget {
  const FocusableTap({super.key, required this.child, required this.onTap});
  final Widget child;
  final VoidCallback onTap;

  @override
  State<FocusableTap> createState() => _FocusableTapState();
}

class _FocusableTapState extends State<FocusableTap> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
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
            widget.onTap();
            return null;
          },
        ),
      },
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _focused ? pal.accent : Colors.transparent,
              width: 2.5,
            ),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 电视模式顶部导航栏（替代底栏胶囊）。
class TvTopNav extends StatelessWidget {
  const TvTopNav({
    super.key,
    required this.index,
    required this.items,
    required this.onChanged,
  });

  final int index;
  final List<(IconData, String)> items;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 14, 28, 8),
        child: Row(
          children: [
            Icon(Icons.play_circle_fill_rounded, color: pal.accent, size: 30),
            const SizedBox(width: 10),
            Text(
              'LGP',
              style: TextStyle(
                color: pal.text,
                fontSize: 20,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(width: 28),
            for (var i = 0; i < items.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: FocusableTap(
                  onTap: () => onChanged(i),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: i == index
                          ? pal.accent.withValues(alpha: 0.30)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          items[i].$1,
                          size: 20,
                          color: i == index ? pal.accent : pal.textMuted,
                        ),
                        const SizedBox(width: 7),
                        Text(
                          items[i].$2,
                          style: TextStyle(
                            color: i == index ? pal.text : pal.textMuted,
                            fontSize: 16,
                            fontWeight: i == index
                                ? FontWeight.w800
                                : FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
