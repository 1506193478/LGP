/// EPG 页面（D 组）：节目单导入（URL/文件，关联直播源选择）、
/// 按频道时间轴节目单、catchup 回看播放（源不支持明确提示）。
library;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'd_pages_common.dart';
import 'epg.dart';
import 'glass.dart';
import 'models.dart';
import 'play_request.dart';
import 'player_page.dart';

/// 直播频道行副标题：当前节目 + 下一节目（无 EPG 时返回空串）。
String epgNowNextText(LiveChannel channel) {
  final guide = EpgManager.instance.guideFor(channel.sourceId);
  if (guide == null) return '';
  final (current, next) = guide.nowNext(channel);
  if (current == null && next == null) return '';
  final parts = <String>[
    if (current != null) '正在播 ${current.title}',
    if (next != null) '${fmtClock(next.start)} ${next.title}',
  ];
  return parts.join(' · ');
}

/// EPG 管理页：选直播源 → 填 XMLTV URL 或选文件导入 → 刷新/删除。
class EpgManagePage extends StatefulWidget {
  const EpgManagePage({super.key, this.initialSourceId});
  final String? initialSourceId;
  @override
  State<EpgManagePage> createState() => _EpgManagePageState();
}

class _EpgManagePageState extends State<EpgManagePage> {
  String? _sourceId;
  final _url = TextEditingController();
  bool _busy = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _sourceId = widget.initialSourceId;
    EpgManager.instance.ensureLoaded().then((_) {
      if (mounted) setState(_syncUrl);
    });
  }

  void _syncUrl() {
    final guide = _sourceId == null
        ? null
        : EpgManager.instance.guideFor(_sourceId!);
    _url.text = guide?.url ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final store = AppScope.of(context);
    final pal = context.pal;
    final liveSources = store.sources
        .where((s) => s.type == SourceType.live)
        .toList();
    _sourceId ??= liveSources.firstOrNull?.id;
    final guide = _sourceId == null
        ? null
        : EpgManager.instance.guideFor(_sourceId!);
    return DSubPage(
      title: 'EPG 节目单',
      children: [
        if (liveSources.isEmpty)
          dNote(context, '还没有直播源。先到资源页添加 M3U/TXT 直播列表，再回来关联节目单。')
        else ...[
          dGroup(context, [
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('关联直播源', style: TextStyle(color: pal.text)),
              subtitle: Text(
                '节目单按频道 tvg-id / 频道名匹配到这个源',
                style: TextStyle(color: pal.textMuted),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in liveSources)
                  GlassActionButton(
                    label: s.name,
                    primary: s.id == _sourceId,
                    onTap: () => setState(() {
                      _sourceId = s.id;
                      _error = '';
                      _syncUrl();
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 12),
          ]),
          dGroup(context, [
            if (guide != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '已导入 ${guide.channelCount} 个频道 · ${guide.programmes.length} 条节目',
                  style: TextStyle(color: pal.text),
                ),
                subtitle: Text(
                  guide.updatedAt == null
                      ? ''
                      : '更新于 ${guide.updatedAt!.month}/${guide.updatedAt!.day} ${fmtClock(guide.updatedAt!)}'
                            '${guide.url.isEmpty ? ' · 文件导入' : ''}',
                  style: TextStyle(color: pal.textMuted),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: dField(
                context,
                'XMLTV 节目单 URL',
                _url,
                hint: 'https://…/epg.xml',
              ),
            ),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                GlassActionButton(
                  label: _busy ? '导入中…' : '从 URL 导入',
                  primary: true,
                  onTap: _busy || _sourceId == null
                      ? null
                      : () {
                          if (_url.text.trim().isEmpty) {
                            setState(() => _error = '先填 XMLTV 节目单 URL');
                            return;
                          }
                          _run(
                            () => EpgManager.instance.importFromUrl(
                              _sourceId!,
                              _url.text.trim(),
                            ),
                          );
                        },
                ),
                GlassActionButton(
                  label: '从文件导入',
                  icon: Icons.folder_open_rounded,
                  onTap: _busy || _sourceId == null ? null : _importFile,
                ),
                if (guide != null && guide.url.isNotEmpty)
                  GlassActionButton(
                    label: '刷新节目单',
                    icon: Icons.refresh_rounded,
                    onTap: _busy
                        ? null
                        : () => _run(
                            () => EpgManager.instance.refresh(_sourceId!),
                          ),
                  ),
                if (guide != null)
                  GlassActionButton(
                    label: '删除节目单',
                    danger: true,
                    onTap: _busy
                        ? null
                        : () async {
                            await EpgManager.instance.remove(_sourceId!);
                            if (mounted) setState(_syncUrl);
                          },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (_error.isNotEmpty)
              Text(_error, style: TextStyle(color: pal.red, height: 1.5)),
          ]),
          dNote(
            context,
            '导入后直播列表每个频道显示正在播/下一节目，点频道右侧节目单图标看全天时间轴；'
            '已播节目可点回看（需要直播源带 catchup-source 模板，不支持会明确提示）。',
          ),
        ],
      ],
    );
  }

  Future<void> _importFile() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xml', 'txt'],
    );
    final path = picked?.files.firstOrNull?.path;
    if (path == null) return;
    await _run(() => EpgManager.instance.importFromFile(_sourceId!, path));
  }

  Future<void> _run(Future<EpgGuide> Function() action) async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final guide = await action();
      if (mounted) {
        setState(_syncUrl);
        showToast(
          context,
          '节目单已导入：${guide.channelCount} 频道 · ${guide.programmes.length} 条节目',
        );
      }
    } catch (e) {
      if (mounted) setState(() => _error = '导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

/// 单频道节目单（时间轴）：正在播高亮，已播可回看。
class ChannelGuidePage extends StatelessWidget {
  const ChannelGuidePage({super.key, required this.channel});
  final LiveChannel channel;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final guide = EpgManager.instance.guideFor(channel.sourceId);
    final programmes = guide?.programmesFor(channel) ?? const [];
    final now = DateTime.now();
    // 只显示今天起（昨天未播完的保留），按天分组标题。
    final visible = programmes
        .where((e) => e.stop.isAfter(now.subtract(const Duration(hours: 2))))
        .toList();
    return DSubPage(
      title: '${channel.name} 节目单',
      actions: [
        IconButton(
          icon: Icon(Icons.settings_rounded, color: pal.textMuted),
          tooltip: 'EPG 导入/关联',
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => EpgManagePage(initialSourceId: channel.sourceId),
            ),
          ),
        ),
      ],
      children: [
        if (guide == null)
          dNote(context, '这个直播源还没有关联节目单。点右上角去导入 XMLTV。')
        else if (visible.isEmpty)
          dNote(
            context,
            '节目单里没有匹配到「${channel.name}」的节目（tvg-id/频道名都对不上），或节目已全部过期，刷新节目单试试。',
          ),
        dGroup(context, [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('直播', style: TextStyle(color: pal.text)),
            subtitle: Text(
              channelSupportsCatchup(channel)
                  ? '支持回看${channel.catchupDays > 0 ? '（${channel.catchupDays} 天）' : ''}'
                  : '这个源不支持回看（无 catchup-source）',
              style: TextStyle(color: pal.textMuted),
            ),
            trailing: Icon(Icons.play_arrow_rounded, color: pal.accent),
            onTap: () => _playLive(context),
          ),
        ]),
        if (visible.isNotEmpty)
          dGroup(context, [
            for (final prog in visible) _programmeRow(context, prog, now),
          ]),
      ],
    );
  }

  Widget _programmeRow(BuildContext context, EpgProgramme prog, DateTime now) {
    final pal = context.pal;
    final live = prog.isLiveAt(now);
    final past = prog.stop.isBefore(now);
    final progress = live
        ? (now.difference(prog.start).inSeconds /
                  prog.duration.inSeconds.clamp(1, 1 << 30))
              .clamp(0.0, 1.0)
        : 0.0;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: SizedBox(
        width: 52,
        child: Text(
          fmtClock(prog.start),
          style: TextStyle(
            color: live ? pal.accent : pal.textMuted,
            fontWeight: live ? FontWeight.w800 : FontWeight.w500,
          ),
        ),
      ),
      title: Text(
        prog.title,
        style: TextStyle(
          color: past ? pal.textMuted : pal.text,
          fontWeight: live ? FontWeight.w800 : FontWeight.w600,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${fmtClock(prog.start)}–${fmtClock(prog.stop)}'
            '${live
                ? ' · 正在播'
                : past
                ? ' · 已播'
                : ''}'
            '${prog.category.isEmpty ? '' : ' · ${prog.category}'}',
            style: TextStyle(color: pal.textMuted, fontSize: 12),
          ),
          if (live) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: progress,
              color: pal.accent,
              backgroundColor: pal.surfaceAlt,
            ),
          ],
        ],
      ),
      trailing: past
          ? Icon(
              Icons.replay_rounded,
              color: channelSupportsCatchup(channel)
                  ? pal.accent
                  : pal.textMuted,
            )
          : null,
      onTap: () {
        if (live) {
          _playLive(context);
        } else if (past) {
          _playCatchup(context, prog);
        } else {
          showToast(context, '还没开播，${fmtClock(prog.start)} 开始');
        }
      },
    );
  }

  void _playLive(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          request: PlayRequest.direct(
            channel.url,
            title: channel.name,
            episodeName: channel.group,
            sourceId: channel.sourceId,
            isLive: true,
          ),
        ),
      ),
    );
  }

  void _playCatchup(BuildContext context, EpgProgramme prog) {
    final url = buildCatchupUrl(
      channel.catchupSource,
      start: prog.start,
      stop: prog.stop,
    );
    if (url == null) {
      showToast(context, '这个直播源不支持回看（M3U 里没有 catchup-source 模板）');
      return;
    }
    if (channel.catchupDays > 0 &&
        DateTime.now().difference(prog.start).inDays > channel.catchupDays) {
      showToast(context, '超出源声明的 ${channel.catchupDays} 天回看范围');
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          request: PlayRequest.direct(
            url,
            title: channel.name,
            episodeName: '回看 ${prog.title}',
            sourceId: channel.sourceId,
          ),
        ),
      ),
    );
  }
}
