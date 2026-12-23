/// 下载列表页（D 组）：任务进度、暂停/继续/删除、离线播放、
/// 粘贴链接新建下载、下载/预载缓存大小统计与真清理。
library;

import 'package:flutter/material.dart';

import 'd_pages_common.dart';
import 'downloads.dart';
import 'glass.dart';
import 'player_page.dart';

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});
  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  final _manager = DownloadManager.instance;

  @override
  void initState() {
    super.initState();
    _manager.ensureLoaded();
    _manager.addListener(_refresh);
  }

  @override
  void dispose() {
    _manager.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return DSubPage(
      title: '下载缓存',
      children: [
        dGroup(context, [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.add_link_rounded, color: pal.accent),
            title: Text('粘贴链接下载', style: TextStyle(color: pal.text)),
            subtitle: Text(
              '直链文件或 m3u8（分片合并为 ts 离线播）',
              style: TextStyle(color: pal.textMuted),
            ),
            trailing: Icon(Icons.chevron_right, color: pal.textMuted),
            onTap: _addByUrl,
          ),
          FutureBuilder<(int, int)>(
            future: () async {
              return (
                await _manager.downloadsSize(),
                await _manager.preloadCacheSize(),
              );
            }(),
            builder: (_, snap) {
              final (downloads, preload) = snap.data ?? (0, 0);
              return Column(
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('下载文件', style: TextStyle(color: pal.text)),
                    subtitle: Text(
                      '当前 ${fmtBytes(downloads)} · ${_manager.tasks.length} 个任务',
                      style: TextStyle(color: pal.textMuted),
                    ),
                    trailing: TextButton(
                      onPressed: downloads == 0
                          ? null
                          : () async {
                              await _manager.clearDownloads();
                              if (context.mounted) {
                                showToast(context, '下载文件已清理');
                              }
                            },
                      child: const Text('清理'),
                    ),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('短剧预载缓存', style: TextStyle(color: pal.text)),
                    subtitle: Text(
                      '当前 ${fmtBytes(preload)}',
                      style: TextStyle(color: pal.textMuted),
                    ),
                    trailing: TextButton(
                      onPressed: preload == 0
                          ? null
                          : () async {
                              await _manager.clearPreloadCache();
                              if (context.mounted) {
                                showToast(context, '预载缓存已清理');
                              }
                            },
                      child: const Text('清理'),
                    ),
                  ),
                ],
              );
            },
          ),
        ]),
        if (_manager.tasks.isEmpty)
          dNote(
            context,
            '还没有下载任务。播放页点「下载」可下当前集，'
            '或粘贴直链/m3u8 链接下载；下完在这里离线播放。',
          )
        else
          dGroup(context, [
            for (final task in _manager.tasks) _taskRow(context, task),
          ]),
        dNote(
          context,
          '直链支持断点续传；m3u8 按分片顺序合并为 ts 文件，'
          '加密分片（AES-128 等）会明确报错、不支持离线下载。'
          '下载请求头不落盘，重启后需鉴权的链接续传可能被服务器拒绝，届时重新从播放页下载。',
        ),
      ],
    );
  }

  Widget _taskRow(BuildContext context, DownloadTask task) {
    final pal = context.pal;
    final statusText = switch (task.status) {
      DownloadStatus.queued => '排队中',
      DownloadStatus.downloading =>
        task.isHls
            ? '下载中 ${task.segmentsDone}/${task.segmentsTotal} 分片 · ${fmtBytes(task.downloadedBytes)}'
            : '下载中 ${fmtBytes(task.downloadedBytes)}${task.totalBytes > 0 ? ' / ${fmtBytes(task.totalBytes)}' : ''}',
      DownloadStatus.paused =>
        '已暂停 · ${fmtBytes(task.downloadedBytes)}${task.isHls && task.segmentsTotal > 0 ? ' · ${task.segmentsDone}/${task.segmentsTotal} 分片' : ''}',
      DownloadStatus.completed => '已完成 · ${fmtBytes(task.downloadedBytes)}',
      DownloadStatus.failed => '失败：${task.error}',
    };
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        task.status == DownloadStatus.completed
            ? Icons.download_done_rounded
            : task.status == DownloadStatus.failed
            ? Icons.error_outline_rounded
            : Icons.downloading_rounded,
        color: task.status == DownloadStatus.failed ? pal.red : pal.accent,
      ),
      title: Text(
        '${task.title}${task.episodeName.isEmpty ? '' : ' · ${task.episodeName}'}',
        style: TextStyle(color: pal.text),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            statusText,
            style: TextStyle(
              color: task.status == DownloadStatus.failed
                  ? pal.red
                  : pal.textMuted,
              fontSize: 12,
            ),
          ),
          if (task.status == DownloadStatus.downloading ||
              task.status == DownloadStatus.paused) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: task.progress > 0 ? task.progress : null,
              color: pal.accent,
              backgroundColor: pal.surfaceAlt,
            ),
          ],
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (task.status == DownloadStatus.completed)
            IconButton(
              icon: Icon(Icons.play_arrow_rounded, color: pal.accent),
              tooltip: '离线播放',
              onPressed: () async {
                final request = await _manager.offlineRequest(task);
                if (request == null) {
                  if (context.mounted) {
                    showToast(context, '离线文件不见了，重新下载');
                  }
                  return;
                }
                if (context.mounted) {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => PlayerPage(request: request),
                    ),
                  );
                }
              },
            ),
          if (task.status == DownloadStatus.downloading)
            IconButton(
              icon: Icon(Icons.pause_rounded, color: pal.text),
              tooltip: '暂停',
              onPressed: () => _manager.pause(task),
            ),
          if (task.status == DownloadStatus.paused ||
              task.status == DownloadStatus.failed)
            IconButton(
              icon: Icon(Icons.play_arrow_rounded, color: pal.text),
              tooltip: '继续下载',
              onPressed: () => _manager.resume(task),
            ),
          IconButton(
            icon: Icon(Icons.delete_outline_rounded, color: pal.red),
            tooltip: '删除',
            onPressed: () => _manager.delete(task),
          ),
        ],
      ),
    );
  }

  void _addByUrl() {
    final url = TextEditingController();
    final title = TextEditingController();
    showGlassSheet(
      context,
      title: '粘贴链接下载',
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          dField(ctx, '下载链接（直链或 m3u8）', url, hint: 'https://…'),
          dField(ctx, '名称（可空）', title),
          GlassActionButton(
            label: '开始下载',
            primary: true,
            onTap: () async {
              final link = url.text.trim();
              if (!link.startsWith('http')) {
                showToast(ctx, '先填 http(s) 下载链接');
                return;
              }
              await _manager.addDownload(
                url: link,
                title: title.text.trim().isEmpty
                    ? (Uri.tryParse(link)?.pathSegments.lastOrNull ?? '下载')
                    : title.text.trim(),
              );
              if (ctx.mounted) Navigator.pop(ctx);
            },
          ),
        ],
      ),
    );
  }
}
