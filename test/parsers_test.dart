import 'package:flutter_test/flutter_test.dart';
import 'package:lgp/models.dart';
import 'package:lgp/parsers.dart';
import 'package:lgp/play_request.dart';
import 'package:lgp/store.dart';

MediaItem fakeItem(
  String id,
  String title, {
  String type = '国产剧',
  String eps = '第1集\$https://example.com/a.m3u8',
}) => MediaItem(
  vodId: id,
  title: title,
  pic: 'https://example.com/p.jpg',
  playUrl: 'https://example.com/a.m3u8',
  vodPlayUrl: eps,
  typeName: type,
  year: '2026',
  remarks: '更新至第1集',
  sourceId: 'src1',
);

void main() {
  settingsAndAdsTests();
  group('选集串解析', () {
    test('db 单行 name\$url#... 解析', () {
      final lines = parsePlayLines(
        '第1集\$https://example.com/1.m3u8#第2集\$https://example.com/2.m3u8',
      );
      expect(lines.length, 1);
      expect(lines.first.episodes.length, 2);
      expect(lines.first.episodes[1].name, '第2集');
      expect(lines.first.episodes[1].url, 'https://example.com/2.m3u8');
    });

    test('TVBox 多线路 \$\$\$ 与线路名', () {
      final lines = parsePlayLines(
        '正片\$https://example.com/a.mp4\$\$\$正片\$https://example.com/b.mkv',
        lineNames: '线路A\$\$\$线路B',
      );
      expect(lines.length, 2);
      expect(lines[0].name, '线路A');
      expect(lines[1].name, '线路B');
      expect(lines[1].episodes.first.url, endsWith('b.mkv'));
    });

    test('无 \$ 的裸地址与空串', () {
      expect(parsePlayLines('').isEmpty, isTrue);
      final lines = parsePlayLines('https://example.com/x.m3u8');
      expect(lines.first.episodes.first.name, '正片');
    });

    test('100+ 集分组', () {
      final eps = [
        for (var i = 1; i <= 128; i++)
          Episode('第$i集', 'https://example.com/$i.m3u8'),
      ];
      final groups = groupEpisodes(eps);
      expect(groups.length, 3);
      expect(groups.first.$1, '1-50');
      expect(groups.last.$1, '101-128');
    });
  });

  group('格式识别', () {
    test('扩展名识别多格式', () {
      expect(detectStreamKind('https://e.com/a.m3u8'), StreamKind.hls);
      expect(detectStreamKind('https://e.com/a.mp4?token=1'), StreamKind.mp4);
      expect(detectStreamKind('https://e.com/a.mkv'), StreamKind.mkv);
      expect(detectStreamKind('https://e.com/a.ts'), StreamKind.ts);
      expect(detectStreamKind('https://e.com/a.flv'), StreamKind.flv);
      expect(detectStreamKind('https://e.com/a.webm'), StreamKind.webm);
      expect(detectStreamKind('https://e.com/a.flac'), StreamKind.audio);
      expect(detectStreamKind('https://e.com/a.mp3'), StreamKind.audio);
    });

    test('Content-Type 优先', () {
      expect(
        detectStreamKind(
          'https://e.com/play?id=1',
          contentType: 'application/vnd.apple.mpegurl',
        ),
        StreamKind.hls,
      );
      expect(
        detectStreamKind(
          'https://e.com/x',
          contentType: 'text/html; charset=utf-8',
        ),
        StreamKind.webPage,
      );
    });

    test('网页地址标 needsParse，PlayRequest 不假装能播', () {
      final req = PlayRequest.direct('https://e.com/vod/play/123.html');
      expect(req.needsParse, isTrue);
      expect(req.parseNote, isNotEmpty);
    });

    test('PlayRequest 构造保留 headers/进度/选集', () {
      final req = PlayRequest.direct(
        'https://e.com/a.m3u8',
        headers: const {'Referer': 'https://e.com/', 'User-Agent': 'UA'},
        title: '假片',
        episodeName: '第3集',
        sourceId: 's1',
        vodId: 'v1',
        startPosition: const Duration(minutes: 5),
      );
      expect(req.kind, StreamKind.hls);
      expect(req.headers['Referer'], 'https://e.com/');
      expect(req.startPosition, const Duration(minutes: 5));
      expect(req.userKey, 's1:v1');
      final switched = req.copyWith(
        url: 'https://e.com/b.m3u8',
        startPosition: const Duration(minutes: 6),
      );
      expect(switched.episodeName, '第3集');
      expect(switched.startPosition, const Duration(minutes: 6));
    });
  });

  group('直播解析', () {
    test('M3U 分组/台标', () {
      final channels = parseLiveList('''
#EXTM3U
#EXTINF:-1 tvg-id="cctv1" tvg-logo="https://e.com/l.png" group-title="央视",CCTV-1
https://example.com/cctv1.m3u8
#EXTINF:-1 group-title="卫视",湖南卫视
https://example.com/hunan.m3u8
''');
      expect(channels.length, 2);
      expect(channels.first.group, '央视');
      expect(channels.first.tvgId, 'cctv1');
      expect(groupChannels(channels).keys, containsAll(['央视', '卫视']));
    });

    test('TXT genre 格式与多地址', () {
      final channels = parseLiveList('''
央视,#genre#
CCTV-1,https://example.com/1.m3u8#https://example.com/1b.m3u8
卫视,#genre#
湖南卫视,https://example.com/h.m3u8
''');
      expect(channels.length, 3);
      expect(channels.last.group, '卫视');
    });
  });

  group('TVBox 配置', () {
    test('sites/lives/parses 解析', () {
      final config = parseTvBoxConfig('''
{
  "spider": "https://example.com/spider.jar",
  "sites": [
    {"key":"a","name":"站点A","type":1,"api":"https://example.com/api","searchable":1},
    {"key":"b","name":"站点B","type":3,"api":"csp_B","searchable":0}
  ],
  "lives": [{"name":"直播","url":"https://example.com/live.m3u"}],
  "parses": [{"name":"解析1","url":"https://example.com/parse?url="}]
}
''');
      expect(config.sites.length, 2);
      expect(config.sites.first.isCms, isTrue);
      expect(config.searchableCount, 1);
      expect(config.lives.length, 1);
      expect(config.parses.length, 1);
    });

    test('粘贴单个站点', () {
      final sites = parsePastedSites(
        '{"key":"x","name":"X站","type":1,"api":"https://e.com/api"}',
      );
      expect(sites.single.key, 'x');
    });
  });

  group('智能识别', () {
    test('各类输入路由', () {
      expect(detectSmartInput('https://e.com/lib.db').kind, SmartKind.dbFile);
      expect(
        detectSmartInput('https://e.com/config.json').kind,
        SmartKind.tvboxConfig,
      );
      expect(
        detectSmartInput('#EXTM3U\n#EXTINF:-1,频道\nhttps://e.com/1.m3u8').kind,
        SmartKind.liveList,
      );
      expect(
        detectSmartInput('http://192.168.1.2:8096').kind,
        SmartKind.embyServer,
      );
      expect(
        detectSmartInput('{"key":"a","api":"https://e.com"}').kind,
        SmartKind.pastedSite,
      );
      expect(
        detectSmartInput('https://e.com/movie.mp4').kind,
        SmartKind.directStream,
      );
      expect(detectSmartInput('随便一段话').kind, SmartKind.unknown);
    });
  });

  group('db 统计与差异合并', () {
    test('统计分类/多集/最大集数', () {
      final items = [
        fakeItem('1', '甲'),
        fakeItem(
          '2',
          '乙',
          type: '短剧',
          eps: '第1集\$https://e.com/1.m3u8#第2集\$https://e.com/2.m3u8#第3集\$https://e.com/3.m3u8',
        ),
      ];
      final stats = dbStats(items);
      expect(stats.total, 2);
      expect(stats.categories['短剧'], 1);
      expect(stats.multiEpisode, 1);
      expect(stats.maxEpisodes, 3);
    });

    test('按 vod_id 合并增改删', () {
      final old = [fakeItem('1', '甲'), fakeItem('2', '乙'), fakeItem('3', '丙')];
      final incoming = [
        fakeItem('1', '甲'),
        fakeItem('2', '乙改名'),
        fakeItem('4', '丁'),
      ];
      final result = mergeDbItems(old, incoming);
      expect(result.added, 1);
      expect(result.updated, 1);
      expect(result.removed, 1);
      expect(result.unchanged, 1);
      expect(result.items.length, 3);
    });

    test('MediaItem 行映射', () {
      final item = MediaItem.fromRow({
        'vod_id': '42',
        'title': '假片',
        'vod_pic': 'https://e.com/p.jpg',
        'play_url': 'https://e.com/a.m3u8',
        'vod_play_url': '正片\$https://e.com/a.m3u8',
        'vod_content': '简介',
        'type_name': '剧情片',
        'vod_year': '2025',
        'vod_remarks': 'HD',
        'content_type': 'video',
      }, sourceId: 'db1');
      expect(item.userKey, 'db1:42');
      expect(item.typeName, '剧情片');
    });
  });

  group('源模型', () {
    test('SourceRecord JSON 往返', () {
      final s = SourceRecord(
        id: 'id1',
        type: SourceType.dbLibrary,
        name: '片库',
        origin: SourceOrigin.localFile,
        location: '/tmp/x.db',
        itemCount: 10,
        categoryCount: 3,
        searchableCount: 10,
      );
      final back = SourceRecord.fromJson(s.toJson());
      expect(back.type, SourceType.dbLibrary);
      expect(back.itemCount, 10);
      expect(back.autoUpdate, isTrue);
    });
  });
}

void settingsAndAdsTests() {
  group('m3u8 去广告', () {
    test('异源 DISCONTINUITY 片段被去掉', () {
      const playlist = '''
#EXTM3U
#EXTINF:10,
https://main.example.com/1.ts
#EXT-X-DISCONTINUITY
#EXTINF:5,
https://ads.example.net/ad.ts
#EXT-X-DISCONTINUITY
#EXTINF:10,
https://main.example.com/2.ts
#EXT-X-ENDLIST
''';
      final filtered = filterHlsAds(
        playlist,
        baseUrl: 'https://main.example.com/list.m3u8',
      );
      expect(filtered.contains('ads.example.net'), isFalse);
      expect(filtered.contains('1.ts'), isTrue);
      expect(filtered.contains('2.ts'), isTrue);
    });

    test('同源列表原样返回', () {
      const playlist = '#EXTM3U\n#EXTINF:10,\nhttps://e.com/1.ts\n';
      expect(filterHlsAds(playlist), playlist);
    });
  });

  group('设置模型', () {
    test('默认值与截图一致', () {
      final s = AppSettings();
      expect(s.aggregateSearch, isFalse);
      expect(s.remoteKeyboard, isFalse);
      expect(s.appearanceMode, 'auto');
      expect(s.accentColorValue, 0xFFE5484D);
      expect(s.wheelchairLoading, isTrue);
      expect(s.adaptiveColor, isFalse);
      expect(s.glassEnabled, isTrue);
      expect(s.homeCarousel, isTrue);
      expect(s.homePlatformNameLimit, 10);
      expect(s.defaultEngine, PlayerEngineId.mpv);
      expect(s.hardwareDecode, isTrue);
      expect(s.autoFallback, isTrue);
      expect(s.autoSwitchLineSource, isFalse);
      expect(s.removeM3u8Ads, isTrue);
      expect(s.defaultRate, 1.0);
      expect(s.osdScale, 1.0);
      expect(s.longPressRate, 2.0);
      expect(s.badgeEnabled, isTrue);
      expect(s.tmdbScrapeEnabled, isTrue);
      expect(s.homeTmdbData, isFalse);
    });

    test('全量 JSON 往返', () {
      final s = AppSettings()
        ..aggregateSearch = true
        ..accentColorValue = 0xFF3E8BFF
        ..navEntries = ['home', 'live', 'settings']
        ..danmakuSources = [
          {'type': 'logvar', 'name': '自部署', 'address': 'https://e.com'},
        ]
        ..tmdbApiKey = 'test-key-not-real';
      final back = AppSettings.fromJson(s.toJson());
      expect(back.aggregateSearch, isTrue);
      expect(back.accentColorValue, 0xFF3E8BFF);
      expect(back.navEntries, ['home', 'live', 'settings']);
      expect(back.danmakuSources.single['name'], '自部署');
      expect(back.componentReposEnabled['douban'], isTrue);
      expect(back.playerButtonPositions['kernel'], 'top');
    });
  });
}
