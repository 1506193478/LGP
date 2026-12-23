/// 遥控器键盘：应用自带键盘（拼音全拼 / 首字母 / 九宫格），
/// 电视模式与搜索页共用。内置拼音映射表（pinyin_data.dart，
/// GB2312 一级常用字 3755 个），候选 = 同音字 + 片库标题匹配。
library;

import 'package:flutter/material.dart';

import 'glass.dart';
import 'pinyin_data.dart';

/// 拼音表解析（懒加载一次）：字 -> 拼音，拼音 -> 同音字串。
class PinyinTable {
  PinyinTable._() {
    for (final part in pinyinTableData.trim().split(RegExp(r'\s+'))) {
      final idx = part.indexOf(':');
      if (idx <= 0) continue;
      final py = part.substring(0, idx);
      final chars = part.substring(idx + 1);
      _byPinyin[py] = chars;
      for (final ch in chars.split('')) {
        _byChar.putIfAbsent(ch, () => py);
        (_byCharAll[ch] ??= []).add(py);
      }
    }
  }

  static final PinyinTable instance = PinyinTable._();
  final _byPinyin = <String, String>{};
  final _byChar = <String, String>{};
  final _byCharAll = <String, List<String>>{};

  String? pinyinOfChar(String ch) => _byChar[ch];

  /// 标题全拼（无空格小写）；表外字符原样保留（英文/数字）。
  String fullPinyin(String text) => text
      .split('')
      .map((ch) => _byChar[ch] ?? ch.toLowerCase())
      .join()
      .replaceAll(RegExp(r'\s+'), '');

  /// 标题首字母串，如「流浪地球」-> 'lldq'。
  String initials(String text) => text
      .split('')
      .map((ch) {
        final py = _byChar[ch];
        return py != null && py.isNotEmpty ? py[0] : ch.toLowerCase();
      })
      .join()
      .replaceAll(RegExp(r'\s+'), '');

  /// 拼音输入的同音字候选（全拼精确 + 前缀补全的音节）。
  List<String> candidatesFor(String input, {int limit = 24}) {
    final q = input.toLowerCase().trim();
    if (q.isEmpty) return const [];
    final out = <String>[];
    final exact = _byPinyin[q];
    if (exact != null) out.addAll(exact.split(''));
    if (out.length < limit) {
      for (final entry in _byPinyin.entries) {
        if (entry.key.startsWith(q) && entry.key != q) {
          out.addAll(entry.value.split('').take(4));
          if (out.length >= limit) break;
        }
      }
    }
    return out.take(limit).toList();
  }

  /// 标题是否匹配拼音查询：原文包含 / 全拼包含 / 首字母前缀。
  /// 多音字按全部读音组合匹配（如「地球」的地 di/de 都算）。
  bool titleMatches(String title, String query) {
    final q = query.toLowerCase().trim();
    if (q.isEmpty) return false;
    if (title.contains(query.trim())) return true;
    if (!RegExp(r'^[a-z]+$').hasMatch(q)) return false;
    // 全拼变体（组合数封顶防爆炸）。
    var variants = [''];
    var initialVariants = [''];
    for (final ch in title.split('')) {
      final options = _byCharAll[ch] ?? [ch.toLowerCase()];
      variants = [
        for (final v in variants)
          for (final o in options) '$v$o',
      ].take(128).toList();
      initialVariants = {
        for (final v in initialVariants)
          for (final o in options) '$v${o.isEmpty ? '' : o[0]}',
      }.take(128).toList();
    }
    return variants.any((v) => v.contains(q)) ||
        initialVariants.any((v) => v.startsWith(q));
  }
}

/// 九宫格按键 -> 字母（2=abc … 9=wxyz）。
const t9Keys = <String, String>{
  '2': 'abc',
  '3': 'def',
  '4': 'ghi',
  '5': 'jkl',
  '6': 'mno',
  '7': 'pqrs',
  '8': 'tuv',
  '9': 'wxyz',
};

/// 九宫格数字串 -> 可能的拼音音节（前缀匹配表内音节，纯函数）。
/// 例 '54' -> ['ji', 'li', ...]（5=jkl, 4=ghi 的组合里是真音节的）。
List<String> t9Syllables(String digits) {
  if (digits.isEmpty || digits.length > 6) return const [];
  var combos = [''];
  for (final d in digits.split('')) {
    final letters = t9Keys[d];
    if (letters == null) return const [];
    combos = [
      for (final c in combos)
        for (final l in letters.split('')) '$c$l',
    ];
    if (combos.length > 4096) break;
  }
  final table = PinyinTable.instance;
  return [
    for (final c in combos)
      if (table._byPinyin.containsKey(c) ||
          table._byPinyin.keys.any((py) => py.startsWith(c)))
        c,
  ];
}

/// 九宫格候选字：数字串对应音节的同音字，跨音节交错排列，
/// 避免第一个音节把候选条占满。
List<String> t9Candidates(String digits, {int limit = 24}) {
  final perSyllable = [
    for (final syllable in t9Syllables(digits))
      PinyinTable.instance.candidatesFor(syllable, limit: 12),
  ];
  final out = <String>[];
  for (var i = 0; out.length < limit; i++) {
    var added = false;
    for (final list in perSyllable) {
      if (i < list.length && !out.contains(list[i])) {
        out.add(list[i]);
        added = true;
        if (out.length >= limit) break;
      }
    }
    if (!added) break;
  }
  return out;
}

/// 自带键盘 UI：全键盘（拼音字母）/ 九宫格两种布局可切换，
/// 候选条显示同音字与匹配标题，点选上屏。方向键焦点可达（电视模式）。
class RemoteKeyboard extends StatefulWidget {
  const RemoteKeyboard({
    super.key,
    required this.onText,
    required this.onBackspace,
    required this.onClear,
    this.titles = const [],
    this.onPickTitle,
  });

  /// 输入一个字符（字母或候选汉字）时回调。
  final ValueChanged<String> onText;
  final VoidCallback onBackspace;
  final VoidCallback onClear;

  /// 片库标题：拼音匹配后作为候选，点选整名上屏。
  final List<String> titles;
  final ValueChanged<String>? onPickTitle;

  @override
  State<RemoteKeyboard> createState() => _RemoteKeyboardState();
}

class _RemoteKeyboardState extends State<RemoteKeyboard> {
  bool _t9 = false;
  String _composing = ''; // 正在拼的拼音字母 / 九宫格数字

  List<String> get _charCandidates => _t9
      ? t9Candidates(_composing)
      : PinyinTable.instance.candidatesFor(_composing);

  List<String> get _titleCandidates {
    if (_composing.isEmpty || _t9) return const [];
    return widget.titles
        .where((t) => PinyinTable.instance.titleMatches(t, _composing))
        .take(8)
        .toList();
  }

  void _press(String key) {
    setState(() => _composing += key);
  }

  void _pickChar(String ch) {
    widget.onText(ch);
    setState(() => _composing = '');
  }

  Widget _key(String label, VoidCallback onTap, {int flex = 1}) {
    final pal = context.pal;
    return Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: GlassSurface(
          radius: 14,
          padding: const EdgeInsets.symmetric(vertical: 12),
          onTap: onTap,
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: pal.text,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final chars = _charCandidates;
    final titles = _titleCandidates;
    return GlassSurface(
      radius: 24,
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                _composing.isEmpty ? (_t9 ? '九宫格拼音' : '拼音全拼/首字母') : _composing,
                style: TextStyle(
                  color: _composing.isEmpty ? pal.textMuted : pal.accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              GlassActionButton(
                label: _t9 ? '全键盘' : '九宫格',
                onTap: () => setState(() {
                  _t9 = !_t9;
                  _composing = '';
                }),
              ),
            ],
          ),
          if (titles.isNotEmpty || chars.isNotEmpty)
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final t in titles)
                    Padding(
                      padding: const EdgeInsets.only(right: 8, top: 6),
                      child: GlassActionButton(
                        label: t,
                        primary: true,
                        onTap: () {
                          widget.onPickTitle?.call(t);
                          setState(() => _composing = '');
                        },
                      ),
                    ),
                  for (final ch in chars)
                    Padding(
                      padding: const EdgeInsets.only(right: 8, top: 6),
                      child: GlassActionButton(
                        label: ch,
                        onTap: () => _pickChar(ch),
                      ),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 6),
          if (_t9)
            for (final row in [
              ['1', '2', '3'],
              ['4', '5', '6'],
              ['7', '8', '9'],
            ])
              Row(
                children: [
                  for (final d in row)
                    _key(
                      d == '1' ? '1' : '$d ${t9Keys[d]!.toUpperCase()}',
                      () => _press(d),
                    ),
                ],
              )
          else
            for (final row in ['qwertyuiop', 'asdfghjkl', 'zxcvbnm'])
              Row(
                children: [
                  for (final ch in row.split('')) _key(ch, () => _press(ch)),
                ],
              ),
          Row(
            children: [
              _key('清空', () {
                setState(() => _composing = '');
                widget.onClear();
              }),
              _key('空格', () => _pickChar(' '), flex: 3),
              _key('⌫', () {
                if (_composing.isNotEmpty) {
                  setState(
                    () => _composing = _composing.substring(
                      0,
                      _composing.length - 1,
                    ),
                  );
                } else {
                  widget.onBackspace();
                }
              }),
              _key('上屏字母', () {
                if (_composing.isNotEmpty && !_t9) {
                  widget.onText(_composing);
                  setState(() => _composing = '');
                }
              }, flex: 2),
            ],
          ),
        ],
      ),
    );
  }
}
