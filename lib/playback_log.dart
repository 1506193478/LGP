/// 播放日志：内核日志环形缓冲 + 查看页。
/// MPV 在内核设置「播放日志 = 开」时把 libmpv 日志流写进来；
/// 引擎错误无论开关都记一条，方便排查黑屏/失败。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'glass.dart';

class PlaybackLog {
  PlaybackLog._();
  static final PlaybackLog instance = PlaybackLog._();

  static const _maxLines = 500;
  final List<String> _lines = [];
  final ValueNotifier<int> revision = ValueNotifier(0);

  List<String> get lines => List.unmodifiable(_lines);

  void add(String source, String message) {
    final now = DateTime.now();
    final stamp =
        '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}';
    _lines.add('[$stamp][$source] $message');
    if (_lines.length > _maxLines) {
      _lines.removeRange(0, _lines.length - _maxLines);
    }
    revision.value++;
  }

  void clear() {
    _lines.clear();
    revision.value++;
  }
}

class PlaybackLogPage extends StatelessWidget {
  const PlaybackLogPage({super.key});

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
        title: Text('播放日志', style: TextStyle(color: pal.text)),
        actions: [
          IconButton(
            icon: Icon(Icons.copy_rounded, color: pal.text),
            tooltip: '复制全部',
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: PlaybackLog.instance.lines.join('\n')),
              );
              if (context.mounted) showToast(context, '日志已复制');
            },
          ),
          IconButton(
            icon: Icon(Icons.delete_outline, color: pal.red),
            tooltip: '清空',
            onPressed: PlaybackLog.instance.clear,
          ),
        ],
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: PlaybackLog.instance.revision,
        builder: (context, _, _) {
          final lines = PlaybackLog.instance.lines;
          if (lines.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  '还没有日志。\n在设置 → 播放 → 内核设置里把 MPV「播放日志」打开后，\n播放时 libmpv 的日志会记到这里（最多 500 行）。',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: pal.textMuted, height: 1.65),
                ),
              ),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            itemCount: lines.length,
            itemBuilder: (_, i) => Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: SelectableText(
                lines[i],
                style: TextStyle(
                  color: pal.textMuted,
                  fontSize: 12,
                  fontFamily: 'monospace',
                  height: 1.4,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
