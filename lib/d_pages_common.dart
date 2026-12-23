/// D 组页面共用脚手架（弹幕源 / EPG / 下载），蓝灰液态玻璃无白卡。
library;

import 'package:flutter/material.dart';

import 'glass.dart';

class DSubPage extends StatelessWidget {
  const DSubPage({
    super.key,
    required this.title,
    required this.children,
    this.actions,
  });
  final String title;
  final List<Widget> children;
  final List<Widget>? actions;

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
        title: Text(
          title,
          style: TextStyle(color: pal.text, fontWeight: FontWeight.w800),
        ),
        actions: actions,
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 50),
        children: children,
      ),
    );
  }
}

Widget dGroup(BuildContext context, List<Widget> children) => Padding(
  padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
  child: GlassSurface(
    radius: 26,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    child: Column(children: children),
  ),
);

Widget dNote(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
  child: Text(
    text,
    style: TextStyle(color: context.pal.textMuted, height: 1.6, fontSize: 13),
  ),
);

Widget dField(
  BuildContext context,
  String label,
  TextEditingController controller, {
  String hint = '',
  int maxLines = 1,
  bool obscure = false,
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
            obscureText: obscure,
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

String fmtBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

String fmtClock(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
