import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgp/danmaku.dart';
import 'package:lgp/danmaku_js_runner.dart';
import 'package:lgp/js_engine.dart';
import 'package:lgp/danmaku_overlay.dart';
import 'package:lgp/downloads.dart';
import 'package:lgp/epg.dart';
import 'package:lgp/models.dart';
import 'package:lgp/parsers.dart';

http.Response jsonResp(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Future<void> waitFor(bool Function() cond, {String what = ''}) async {
  for (var i = 0; i < 200; i++) {
    if (cond()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('等待超时：$what');
}

class _FakeJsRuntime implements JsRuntime {
  _FakeJsRuntime(this.result);
  final JsEvalResult result;
  final List<String> scripts = [];
  final List<String> created = [];
  final List<String> disposed = [];
  JsBridgeHandler? handler;

  @override
  Future<void> createSession(
    String sessionId, {
    required JsBridgeHandler handler,
  }) async {
    created.add(sessionId);
    this.handler = handler;
  }

  @override
  Future<JsEvalResult> evaluate(
    String sessionId,
    String script, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    scripts.add(script);
    await handler?.call('storageSet', {'key': 'k', 'value': 'v'});
    return result;
  }

  @override
  Future<void> disposeSession(String sessionId) async {
    disposed.add(sessionId);
  }
}

void main() {
  group('弹幕解析', () {
    test('XML：模式/颜色/实体/CDATA/排序', () {
      const xml = '''<?xml version="1.0"?><i>
<d p="12.5,1,25,16777215,1700000000,0,uid1,1">滚动&amp;弹幕</d>
<d p="3.0,5,25,16711680,1700000000,0,uid2,2">顶部红字</d>
<d p="3.0,4,25,255,1700000000,0,uid3,3"><![CDATA[底部<蓝>]]></d>
<d p="bad">坏行跳过</d>
</i>''';
      final list = parseDanmakuXml(xml);
      expect(list.length, 3);
      expect(list[0].kind, DanmakuKind.top);
      expect(list[0].colorRgb, 0xFF0000);
      expect(list[1].text, '底部<蓝>');
      expect(list[1].kind, DanmakuKind.bottom);
      expect(list[2].text, '滚动&弹幕');
      expect(list[2].timeSec, 12.5);
    });

    test('JSON：弹弹play p/m、DPlayer data、通用数组', () {
      final a = parseDanmakuJson({
        'count': 2,
        'comments': [
          {'cid': 1, 'p': '1.5,1,16777215,uid', 'm': '第一条'},
          {'cid': 2, 'p': '2.5,5,65280,uid', 'm': '顶部绿'},
        ],
      });
      expect(a.length, 2);
      expect(a[1].kind, DanmakuKind.top);
      expect(a[1].colorRgb, 0x00FF00);

      final b = parseDanmakuJson({
        'data': [
          [1.0, 0, 16777215, '作者', '右滚'],
          [2.0, 1, 16777215, '作者', '上'],
          [3.0, 2, 16777215, '作者', '下'],
        ],
      });
      expect(b.map((e) => e.kind), [
        DanmakuKind.scroll,
        DanmakuKind.top,
        DanmakuKind.bottom,
      ]);

      final c = parseDanmakuAuto(
        '[{"time":1,"text":"通用","mode":1,"color":255}]',
      );
      expect(c.single.colorRgb, 255);
    });

    test('集数提取与挑集/挑番', () {
      expect(extractEpisodeNumber('第12集'), 12);
      expect(extractEpisodeNumber('第十二话'), 12);
      expect(extractEpisodeNumber('第二十三集'), 23);
      expect(extractEpisodeNumber('S01E07'), 7);
      expect(extractEpisodeNumber('EP03'), 3);
      expect(extractEpisodeNumber('正片'), isNull);
      final eps = [
        const DanmakuEpisode(episodeId: 11, title: '第1集', episodeNumber: '1'),
        const DanmakuEpisode(episodeId: 12, title: '第2集', episodeNumber: '2'),
      ];
      expect(pickEpisode(eps, 2)?.episodeId, 12);
      expect(pickEpisode(eps, 9), isNull);
      final animes = [
        const DanmakuAnime(animeId: 1, title: '测试剧 第二季'),
        const DanmakuAnime(animeId: 2, title: '测试剧'),
      ];
      expect(pickAnime(animes, '测试剧')?.animeId, 2);
    });

    test('轨道分配防重叠：同刻滚动分轨、顶部满轨丢弃', () {
      final alloc = DanmakuLaneAllocator(
        viewWidth: 800,
        fontSize: 18,
        maxScrollLanes: 4,
        maxFixedLanes: 2,
      );
      final placed = alloc.allocate([
        for (var i = 0; i < 4; i++)
          DanmakuComment(timeSec: 1, text: '同一时刻弹幕$i号很长很长'),
        for (var i = 0; i < 4; i++)
          DanmakuComment(timeSec: 1, text: '顶部$i', mode: 5),
        const DanmakuComment(timeSec: 20, text: '后来的'),
      ]);
      final scroll = placed
          .where((e) => e.comment.kind == DanmakuKind.scroll)
          .toList();
      // 同一时刻的 4 条各占一轨；20 秒后的复用空轨。
      expect(scroll.take(4).map((e) => e.lane).toSet().length, 4);
      expect(scroll.length, 5);
      final top = placed.where((e) => e.comment.kind == DanmakuKind.top);
      expect(top.length, 2); // 2 轨满后丢弃，不重叠
    });
  });

  group('弹幕源客户端（mock）', () {
    test('SHA-256 向量与弹弹play 签名', () {
      expect(
        sha256Hex('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      final sig = dandanplaySignature(
        appId: 'app',
        timestamp: 1700000000,
        path: '/api/v2/search/anime',
        appSecret: 'secret',
      );
      expect(
        sig,
        base64Encode(
          sha256Bytes(utf8.encode('app1700000000/api/v2/search/animesecret')),
        ),
      );
    });

    test('LogVar：地址含 TOKEN 前缀，match 命中直接拉弹幕', () async {
      final seen = <String>[];
      final client = MockClient((req) async {
        seen.add('${req.method} ${req.url.path}');
        if (req.url.path.endsWith('/api/v2/match')) {
          final body = jsonDecode(req.body) as Map;
          expect(body['fileName'], contains('S01E02'));
          return jsonResp({
            'isMatched': true,
            'matches': [
              {'episodeId': 99, 'animeTitle': '测试剧', 'episodeTitle': '第2集'},
            ],
          });
        }
        if (req.url.path.endsWith('/api/v2/comment/99')) {
          return jsonResp({
            'count': 1,
            'comments': [
              {'cid': 1, 'p': '1.0,1,16777215,u', 'm': '来了'},
            ],
          });
        }
        return http.Response('not found', 404);
      });
      final api = DanmakuApiClient(
        baseUrl: 'https://danmu.example.com/mytoken',
        httpClient: client,
      );
      final r = await api.fetchForTitle(title: '测试剧', episodeName: '第2集');
      expect(r.comments.single.text, '来了');
      expect(seen.first, 'POST /mytoken/api/v2/match');
    });

    test('LogVar：match 无结果走 search→bangumi→comment', () async {
      final client = MockClient((req) async {
        final path = req.url.path;
        if (path.endsWith('/match')) {
          return jsonResp({'isMatched': false, 'matches': []});
        }
        if (path.endsWith('/search/anime')) {
          expect(req.url.queryParameters['keyword'], '测试剧');
          return jsonResp({
            'animes': [
              {'animeId': 7, 'animeTitle': '测试剧', 'episodeCount': 2},
            ],
          });
        }
        if (path.endsWith('/bangumi/7')) {
          return jsonResp({
            'bangumi': {
              'episodes': [
                {'episodeId': 71, 'episodeTitle': '第1集', 'episodeNumber': '1'},
                {'episodeId': 72, 'episodeTitle': '第2集', 'episodeNumber': '2'},
              ],
            },
          });
        }
        if (path.endsWith('/comment/72')) {
          return jsonResp({
            'comments': [
              {'p': '0.5,1,16777215,u', 'm': '第二集弹幕'},
            ],
          });
        }
        return http.Response('nf', 404);
      });
      final api = DanmakuApiClient(
        baseUrl: 'https://danmu.example.com',
        httpClient: client,
      );
      final r = await api.fetchForTitle(title: '测试剧', episode: 2);
      expect(r.episodeId, 72);
      expect(r.comments.single.text, '第二集弹幕');
    });

    test('弹弹play：签名头正确，401 人话报错', () async {
      var checked = false;
      final client = MockClient((req) async {
        final ts = int.parse(req.headers['x-timestamp']!);
        final expectSig = dandanplaySignature(
          appId: 'myapp',
          timestamp: ts,
          path: req.url.path,
          appSecret: 'mysecret',
        );
        expect(req.headers['x-appid'], 'myapp');
        expect(req.headers['x-signature'], expectSig);
        checked = true;
        return http.Response('unauthorized', 401);
      });
      final api = DanmakuApiClient(
        baseUrl: 'https://api.dandanplay.net',
        appId: 'myapp',
        appSecret: 'mysecret',
        httpClient: client,
      );
      await expectLater(
        api.searchAnime('测试'),
        throwsA(
          isA<DanmakuException>().having(
            (e) => e.message,
            'message',
            contains('鉴权失败'),
          ),
        ),
      );
      expect(checked, isTrue);
    });

    test('JS 插件协议：mock 沙盒三步；未注入沙盒明确报错', () async {
      final sandbox = MockJsSandbox({
        'search': jsonEncode({
          'animes': [
            {'id': 5, 'title': '插件剧'},
          ],
        }),
        'matchEpisode': jsonEncode({'episodeId': 51, 'episodeTitle': '第1集'}),
        'getDanmaku': jsonEncode([
          {'time': 1.0, 'text': '插件弹幕', 'mode': 1, 'color': 16777215},
        ]),
      });
      final plugin = DanmakuJsPlugin(code: '// plugin', sandbox: sandbox);
      final r = await plugin.fetchForTitle(title: '插件剧', episode: 1);
      expect(r.comments.single.text, '插件弹幕');
      expect(sandbox.calls.map((e) => e.$1), [
        'search',
        'matchEpisode',
        'getDanmaku',
      ]);

      final unavailable = DanmakuJsPlugin(
        code: '// plugin',
        sandbox: const UnavailableJsSandbox(),
      );
      await expectLater(
        unavailable.fetchForTitle(title: 'x'),
        throwsA(
          isA<DanmakuException>().having(
            (e) => e.message,
            'message',
            contains('未注入 JS 沙盒'),
          ),
        ),
      );
    });

    test('弹幕 JS runner：host.fetch 包装、方法调用、会话释放', () async {
      final runtime = _FakeJsRuntime(
        const JsEvalResult(ok: true, value: '{"animes":[]}'),
      );
      final bridge = JsBridge(storage: {});
      final runner = JavaScriptCoreDanmakuRunner(
        runtime: runtime,
        bridge: bridge,
      );
      final out = await runner.run(
        pluginCode: 'globalThis.danmakuPlugin = { async search(ctx) { return {animes: []}; } };',
        method: 'search',
        args: {'title': '测试剧', 'episode': 1},
      );
      expect(out, '{"animes":[]}');
      expect(runtime.created.length, 1);
      expect(runtime.disposed, runtime.created);
      expect(bridge.storage['k'], 'v');
      final script = runtime.scripts.single;
      expect(script, contains('host = {'));
      expect(script, contains('await req(url, options)'));
      expect(script, contains('status: r.code, body: r.content'));
      expect(script, contains('plugin["search"]'));
      expect(script, contains('"title":"测试剧"'));

      final failing = JavaScriptCoreDanmakuRunner(
        runtime: _FakeJsRuntime(const JsEvalResult(ok: false, error: 'boom')),
        bridge: JsBridge(storage: {}),
      );
      await expectLater(
        failing.run(pluginCode: '// x', method: 'search', args: const {}),
        throwsA(
          isA<DanmakuException>().having(
            (e) => e.message,
            'message',
            contains('search 执行失败：boom'),
          ),
        ),
      );
    });
  });

  group('EPG', () {
    const xmltv = '''<?xml version="1.0" encoding="UTF-8"?>
<tv>
<channel id="cctv1"><display-name>CCTV-1 综合</display-name></channel>
<channel id="hn"><display-name>湖南卫视</display-name></channel>
<programme start="20261224120000 +0800" stop="20261224123000 +0800" channel="cctv1">
<title>新闻30分</title><desc>午间&amp;新闻</desc><category>新闻</category>
</programme>
<programme start="20261224123000 +0800" stop="20261224130000 +0800" channel="cctv1">
<title>今日说法</title>
</programme>
<programme start="20261224120000" stop="20261224130000" channel="hn">
<title>无时区节目</title>
</programme>
</tv>''';

    test('XMLTV 解析：时区换算、实体、频道匹配、now/next', () {
      final guide = parseXmltv(
        xmltv,
        liveSourceId: 'live1',
        keepAfter: DateTime(2026, 1, 1),
      );
      expect(guide.channelCount, 2);
      final cctv = guide.programmes.firstWhere((e) => e.title == '新闻30分');
      // 12:00 +0800 = 04:00 UTC
      expect(cctv.start.toUtc(), DateTime.utc(2026, 12, 24, 4));
      expect(cctv.desc, '午间&新闻');
      final noTz = guide.programmes.firstWhere((e) => e.title == '无时区节目');
      expect(noTz.start.hour, 12); // 无时区按本地

      const channel = LiveChannel(
        name: 'CCTV1',
        url: 'http://x/1.m3u8',
        tvgId: 'cctv1',
        sourceId: 'live1',
      );
      final at = DateTime.utc(2026, 12, 24, 4, 15).toLocal();
      final (current, next) = guide.nowNext(channel, now: at);
      expect(current?.title, '新闻30分');
      expect(next?.title, '今日说法');
      // 名字匹配（无 tvg-id）
      const byName = LiveChannel(name: '湖南卫视', url: 'http://x/2');
      expect(guide.matchChannelId(byName), 'hn');
    });

    test('catchup 模板：TiviMate / utc / duration / 空模板', () {
      final start = DateTime(2026, 12, 24, 12, 0, 0);
      final stop = DateTime(2026, 12, 24, 12, 30, 0);
      expect(
        buildCatchupUrl(
          r'http://h/play?begin=${(b)yyyyMMddHHmmss}&end=${(e)yyyyMMddHHmmss}',
          start: start,
          stop: stop,
        ),
        'http://h/play?begin=20261224120000&end=20261224123000',
      );
      expect(
        buildCatchupUrl(
          'http://h/{utc}/{utcend}?d={duration}',
          start: start,
          stop: stop,
        ),
        'http://h/${start.millisecondsSinceEpoch ~/ 1000}/'
        '${stop.millisecondsSinceEpoch ~/ 1000}?d=1800',
      );
      expect(buildCatchupUrl('', start: start, stop: stop), isNull);
    });

    test('M3U catchup 属性与 x-tvg-url 解析', () {
      const m3u = '''#EXTM3U x-tvg-url="https://epg.example.com/epg.xml"
#EXTINF:-1 tvg-id="cctv1" group-title="央视" catchup="default" catchup-days="7" catchup-source="http://h/catchup?utc={utc}&end={utcend}",CCTV-1
http://h/cctv1.m3u8
#EXTINF:-1 tvg-id="hn",湖南卫视
http://h/hn.m3u8
''';
      expect(parseM3uEpgUrl(m3u), 'https://epg.example.com/epg.xml');
      final channels = parseLiveList(m3u);
      expect(channels.first.catchupDays, 7);
      expect(channels.first.catchupSource, contains('{utc}'));
      expect(channelSupportsCatchup(channels.first), isTrue);
      expect(channelSupportsCatchup(channels[1]), isFalse);
    });

    test('EpgManager：URL 导入落盘、刷新、删除（mock）', () async {
      final dir = await Directory.systemTemp.createTemp('epg_test');
      addTearDown(() => dir.delete(recursive: true));
      final now = DateTime.now();
      String ts(DateTime t) =>
          '${t.year}${t.month.toString().padLeft(2, '0')}${t.day.toString().padLeft(2, '0')}'
          '${t.hour.toString().padLeft(2, '0')}${t.minute.toString().padLeft(2, '0')}00';
      final xml =
          '<tv><channel id="a"><display-name>甲频道</display-name></channel>'
          '<programme start="${ts(now)}" stop="${ts(now.add(const Duration(hours: 1)))}" channel="a">'
          '<title>正在播的节目</title></programme></tv>';
      final manager = EpgManager(
        baseDir: dir,
        httpClient: MockClient(
          (_) async => http.Response.bytes(utf8.encode(xml), 200),
        ),
      );
      final guide = await manager.importFromUrl(
        'src1',
        'https://epg.example.com/epg.xml',
      );
      expect(guide.programmes.single.title, '正在播的节目');
      expect(await File('${dir.path}/epg_src1.json').exists(), isTrue);
      final refreshed = await manager.refresh('src1');
      expect(refreshed.channelCount, 1);
      await manager.remove('src1');
      expect(manager.guideFor('src1'), isNull);
      expect(await File('${dir.path}/epg_src1.json').exists(), isFalse);
    });
  });

  group('下载缓存（mock http）', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('dl_test');
    });
    tearDown(() => dir.delete(recursive: true));

    test('HLS 播放列表：主列表选最高码率、加密识别、MAP', () {
      const master = '''#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000
low.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2500000
hi.m3u8
''';
      final m = parseHlsPlaylist(master, baseUrl: 'https://h/v/master.m3u8');
      expect(m.isMaster, isTrue);
      expect(m.variantUrl, 'https://h/v/hi.m3u8');

      const media = '''#EXTM3U
#EXT-X-MAP:URI="init.mp4"
#EXTINF:6.0,
seg1.ts
#EXTINF:6.0,
https://cdn.example.com/seg2.ts
#EXT-X-ENDLIST
''';
      final p = parseHlsPlaylist(media, baseUrl: 'https://h/v/index.m3u8');
      expect(p.segments, [
        'https://h/v/seg1.ts',
        'https://cdn.example.com/seg2.ts',
      ]);
      expect(p.initSegment, 'https://h/v/init.mp4');
      expect(p.totalDuration, 12);

      const encrypted = '''#EXTM3U
#EXT-X-KEY:METHOD=AES-128,URI="key.bin"
#EXTINF:6.0,
seg1.ts
''';
      final e = parseHlsPlaylist(encrypted, baseUrl: 'https://h/v/i.m3u8');
      expect(e.encrypted, isTrue);
      expect(e.encryptionMethod, 'AES-128');
    });

    test('直链下载：中断保留 .part，Range 续传完成，离线请求', () async {
      final full = List<int>.generate(100, (i) => i);
      var attempt = 0;
      String? rangeSeen;
      final manager = DownloadManager(
        baseDir: dir,
        httpClient: MockClient.streaming((req, _) async {
          attempt++;
          rangeSeen = req.headers['range'];
          if (attempt == 1) {
            // 给 40 字节后连接中断。
            Stream<List<int>> broken() async* {
              yield full.sublist(0, 40);
              throw const SocketException('连接中断（模拟）');
            }

            return http.StreamedResponse(broken(), 200, contentLength: 100);
          }
          return http.StreamedResponse(
            Stream.value(full.sublist(40)),
            206,
            contentLength: 60,
          );
        }),
      );
      final task = await manager.addDownload(
        url: 'https://h.example.com/movie.mp4',
        title: '测试电影',
      );
      await waitFor(() => task.status == DownloadStatus.failed, what: '首次中断失败');
      expect(task.downloadedBytes, 40);

      await manager.resume(task);
      await waitFor(
        () => task.status == DownloadStatus.completed,
        what: '续传完成',
      );
      expect(rangeSeen, 'bytes=40-');
      final request = await manager.offlineRequest(task);
      expect(request, isNotNull);
      expect(await File(request!.url).readAsBytes(), full);
      expect(await manager.downloadsSize(), greaterThanOrEqualTo(100));

      await manager.delete(task);
      expect(await File(request.url).exists(), isFalse);
      expect(manager.tasks, isEmpty);
    });

    test('直链暂停/继续状态机', () async {
      final controller = StreamController<List<int>>();
      var resumed = false;
      final manager = DownloadManager(
        baseDir: dir,
        httpClient: MockClient.streaming((req, _) async {
          if (req.headers['range'] != null) {
            resumed = true;
            return http.StreamedResponse(
              Stream.value([4, 5, 6]),
              206,
              contentLength: 3,
            );
          }
          return http.StreamedResponse(
            controller.stream,
            200,
            contentLength: 6,
          );
        }),
      );
      final task = await manager.addDownload(
        url: 'https://h.example.com/a.mp4',
        title: '暂停测试',
      );
      await waitFor(
        () => task.status == DownloadStatus.downloading,
        what: '开始下载',
      );
      controller.add([1, 2, 3]);
      await waitFor(() => task.downloadedBytes == 3, what: '收到 3 字节');
      await manager.pause(task);
      await waitFor(() => task.status == DownloadStatus.paused, what: '已暂停');
      await controller.close();
      await manager.resume(task);
      await waitFor(
        () => task.status == DownloadStatus.completed,
        what: '续传完成',
      );
      expect(resumed, isTrue);
      final request = await manager.offlineRequest(task);
      expect(await File(request!.url).readAsBytes(), [1, 2, 3, 4, 5, 6]);
    });

    test('m3u8 下载合并分片；加密明确报错；分片续传不重复', () async {
      var failSeg2 = true;
      final manager = DownloadManager(
        baseDir: dir,
        httpClient: MockClient((req) async {
          final path = req.url.path;
          if (path.endsWith('index.m3u8')) {
            return http.Response(
              '#EXTM3U\n#EXTINF:6,\ns1.ts\n#EXTINF:6,\ns2.ts\n#EXTINF:6,\ns3.ts\n#EXT-X-ENDLIST\n',
              200,
            );
          }
          if (path.endsWith('enc.m3u8')) {
            return http.Response(
              '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="k"\n#EXTINF:6,\ns1.ts\n',
              200,
            );
          }
          if (path.endsWith('s2.ts') && failSeg2) {
            return http.Response('err', 500);
          }
          return http.Response.bytes(utf8.encode('[$path]'), 200);
        }),
      );
      final task = await manager.addDownload(
        url: 'https://h.example.com/v/index.m3u8',
        title: '剧集',
        episodeName: '第1集',
      );
      await waitFor(() => task.status == DownloadStatus.failed, what: '分片失败');
      expect(task.segmentsDone, 1);
      failSeg2 = false;
      await manager.resume(task);
      await waitFor(
        () => task.status == DownloadStatus.completed,
        what: 'm3u8 完成',
      );
      final request = await manager.offlineRequest(task);
      expect(request!.url.endsWith('.ts'), isTrue);
      expect(
        await File(request.url).readAsString(),
        '[/v/s1.ts][/v/s2.ts][/v/s3.ts]',
      );

      final enc = await manager.addDownload(
        url: 'https://h.example.com/v/enc.m3u8',
        title: '加密剧',
      );
      await waitFor(() => enc.status == DownloadStatus.failed, what: '加密报错');
      expect(enc.error, contains('加密'));
    });

    test('短剧预载：前段本地分片混合列表、大小统计、清理真删', () async {
      final manager = DownloadManager(
        baseDir: dir,
        httpClient: MockClient((req) async {
          final path = req.url.path;
          if (path.endsWith('next.m3u8')) {
            return http.Response(
              '#EXTM3U\n'
              '#EXTINF:30,\nn1.ts\n#EXTINF:30,\nn2.ts\n'
              '#EXTINF:30,\nn3.ts\n#EXTINF:30,\nn4.ts\n#EXT-X-ENDLIST\n',
              200,
            );
          }
          return http.Response.bytes(utf8.encode('data-$path'), 200);
        }),
      );
      // 上限 60 秒 → 预读前 2 个分片。
      final playlistPath = await manager.preloadNextEpisode(
        episodeUrl: 'https://h.example.com/v/next.m3u8',
        maxSeconds: 60,
      );
      expect(playlistPath, isNotNull);
      final text = await File(playlistPath!).readAsString();
      expect(text, contains('seg_0.ts'));
      expect(text, contains('seg_1.ts'));
      expect(text, contains('https://h.example.com/v/n3.ts'));
      expect(text, contains('#EXT-X-ENDLIST'));
      expect(
        await manager.preloadedPlaylistFor('https://h.example.com/v/next.m3u8'),
        playlistPath,
      );
      expect(await manager.preloadCacheSize(), greaterThan(0));

      await manager.clearPreloadCache();
      expect(await manager.preloadCacheSize(), 0);
      expect(await File(playlistPath).exists(), isFalse);
      expect(
        await manager.preloadedPlaylistFor('https://h.example.com/v/next.m3u8'),
        isNull,
      );

      // 非 HLS 不预载，原因明确。
      final none = await manager.preloadNextEpisode(
        episodeUrl: 'https://h.example.com/v/next.mp4',
        maxSeconds: 60,
      );
      expect(none, isNull);
      expect(manager.lastPreloadError, contains('HLS'));
    });

    test('任务状态恢复：下载中重启变暂停；请求头不落盘', () {
      final task = DownloadTask.fromJson({
        'id': 'x',
        'url': 'https://h/a.mp4',
        'title': 't',
        'status': 'downloading',
        'fileName': 'x_a.mp4',
      });
      expect(task.status, DownloadStatus.paused);
      final withHeaders = DownloadTask(
        id: 'y',
        url: 'https://h/a.mp4',
        title: 't',
        headers: const {'Authorization': 'Bearer secret'},
      );
      expect(jsonEncode(withHeaders.toJson()), isNot(contains('secret')));
    });
  });
}
