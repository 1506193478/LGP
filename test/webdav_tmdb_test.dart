import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgp/emby.dart' show MemorySecretStore;
import 'package:lgp/media_name.dart';
import 'package:lgp/parsers.dart';
import 'package:lgp/store.dart';
import 'package:lgp/tmdb.dart';
import 'package:lgp/webdav.dart';

http.Response jsonResp(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

const propfindXml = '''<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/%E5%BD%B1%E8%A7%86/</d:href>
    <d:propstat><d:prop>
      <d:displayname>影视</d:displayname>
      <d:resourcetype><d:collection/></d:resourcetype>
    </d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>https://dav.example.com/dav/%E5%BD%B1%E8%A7%86/%E6%B5%8B%E8%AF%95%E7%89%87.2026.1080p.WEB-DL.x265.mkv</d:href>
    <d:propstat><d:prop>
      <d:displayname>测试片.2026.1080p.WEB-DL.x265.mkv</d:displayname>
      <d:getcontentlength>1073741824</d:getcontentlength>
      <d:getlastmodified>Wed, 24 Dec 2026 02:00:00 GMT</d:getlastmodified>
      <d:getcontenttype>video/x-matroska</d:getcontenttype>
      <d:resourcetype/>
    </d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/%E5%BD%B1%E8%A7%86/%E5%89%A7%E9%9B%86/</d:href>
    <d:propstat><d:prop>
      <d:resourcetype><d:collection/></d:resourcetype>
    </d:prop></d:propstat>
  </d:response>
</d:multistatus>''';

WebDavEntry entry(String name, {int size = 0, bool dir = false}) =>
    WebDavEntry(name: name, href: '/dav/$name', isCollection: dir, size: size);

void main() {
  group('文件名解析', () {
    test('英文剧集 S01E02 + 规格噪音剥离 + 徽章', () {
      final p = parseMediaFileName(
        'Example.Show.S01E02.2026.1080p.WEB-DL.x265-GROUP.mkv',
      );
      expect(p.title, 'Example Show');
      expect(p.season, 1);
      expect(p.episode, 2);
      expect(p.year, 2026);
      expect(p.badges, containsAll(['1080p', 'WEB-DL', 'x265']));
      expect(p.episodeLabel, 'S01E02');
    });

    test('中文第02集 + [1080p] + 国语中字噪音', () {
      final p = parseMediaFileName('[1080p] 测试剧 第02集 国语中字.mp4');
      expect(p.title, '测试剧');
      expect(p.episode, 2);
      expect(p.badges, contains('1080p'));
    });

    test('EP02 与电影年份', () {
      expect(parseMediaFileName('测试番 EP02.mkv').episode, 2);
      final movie = parseMediaFileName('测试电影 (2025) 2160p BluRay HDR.mkv');
      expect(movie.title, '测试电影');
      expect(movie.year, 2025);
      expect(movie.episode, isNull);
      expect(movie.badges, containsAll(['4K', 'BluRay', 'HDR']));
    });

    test('normalizeTitle 去标点空格大小写', () {
      expect(normalizeTitle('Example Show: 2026!'), 'exampleshow2026');
      expect(normalizeTitle('测试 剧'), '测试剧');
    });
  });

  group('PROPFIND XML 解析', () {
    test('命名空间、完整 URL href、中文解码、排除目录自身', () {
      final entries = parsePropfindXml(propfindXml, '/dav/影视/');
      expect(entries.length, 2);
      final file = entries.first;
      expect(file.name, '测试片.2026.1080p.WEB-DL.x265.mkv');
      expect(file.href, '/dav/影视/测试片.2026.1080p.WEB-DL.x265.mkv');
      expect(file.isVideo, isTrue);
      expect(file.size, 1073741824);
      expect(file.modified, isNotNull);
      expect(file.contentType, 'video/x-matroska');
      final folder = entries.last;
      expect(folder.isCollection, isTrue);
      expect(folder.name, '剧集');
    });

    test('排序目录永远在前，大小/名称排序', () {
      final sorted = sortWebDavEntries([
        entry('b.mkv', size: 10),
        entry('a.mkv', size: 99),
        entry('文件夹', dir: true),
      ], WebDavSort.size);
      expect(sorted.first.isCollection, isTrue);
      expect(sorted[1].name, 'b.mkv');
      expect(sorted[2].name, 'a.mkv');
    });

    test('字幕同名优先、异集排除；同剧选集排序', () {
      final ep2 = entry('测试剧.S01E02.mkv');
      final siblings = [
        entry('测试剧.S01E01.mkv'),
        ep2,
        entry('测试剧.S01E03.mkv'),
        entry('测试剧.S01E02.srt'),
        entry('测试剧.S01E02.简体.ass'),
        entry('测试剧.S01E01.srt'),
        entry('别的剧.S01E02.srt'),
      ];
      final subs = matchSubtitles(ep2, siblings);
      expect(subs.map((e) => e.name), contains('测试剧.S01E02.srt'));
      expect(subs.any((e) => e.name.contains('E01')), isFalse);
      expect(subs.any((e) => e.name.contains('别的剧')), isFalse);
      final eps = sameSeriesEpisodes(ep2, siblings);
      expect(eps.map((e) => e.parsed.episode), [1, 2, 3]);
    });
  });

  group('WebDAV 客户端 mock', () {
    WebDavClient client(MockClientHandler handler) => WebDavClient(
      address: WebDavAddress.parse(
        'dav.example.com',
        path: '/dav/影视',
        https: true,
      ),
      credentials: const WebDavCredentials(
        username: 'user',
        password: 'fake-pw',
      ),
      httpClient: MockClient(handler),
    );

    test('地址拼装与智能识别路由', () {
      final a = WebDavAddress.parse('https://dav.example.com:8443/dav/影视');
      expect(a.host, 'dav.example.com');
      expect(a.port, 8443);
      expect(a.path, '/dav/影视');
      expect(a.baseUrl, 'https://dav.example.com:8443/dav/影视/');
      expect(
        detectSmartInput('https://dav.example.com/dav/影视').kind,
        SmartKind.webdav,
      );
    });

    test('PROPFIND Depth 0/1 + Basic Auth，testConnection 返回根目录数', () async {
      final seen = <(String, String?, String?)>[];
      final c = client((req) async {
        seen.add((
          req.method,
          req.headers['Depth'],
          req.headers['Authorization'],
        ));
        return http.Response.bytes(utf8.encode(propfindXml), 207);
      });
      final count = await c.testConnection();
      expect(count, 2);
      expect(seen.map((e) => e.$1), ['PROPFIND', 'PROPFIND']);
      expect(seen.map((e) => e.$2), ['0', '1']);
      expect(
        seen.first.$3,
        'Basic ${base64Encode(utf8.encode('user:fake-pw'))}',
      );
    });

    test('401/404/405 错误人话', () async {
      for (final (code, kind) in [
        (401, WebDavErrorKind.unauthorized),
        (404, WebDavErrorKind.notFound),
        (405, WebDavErrorKind.notWebDav),
      ]) {
        final c = client((req) async => http.Response('x', code));
        await expectLater(
          c.list(),
          throwsA(isA<WebDavException>().having((e) => e.kind, 'kind', kind)),
        );
      }
      expect(
        mapWebDavError(const SocketException('refused')).kind,
        WebDavErrorKind.unreachable,
      );
    });

    test('播放请求带 Authorization、字幕 URL、徽章与 href 定位', () {
      final c = client((req) async => http.Response('', 200));
      final ep = entry('测试剧.S01E02.1080p.mkv');
      final req = c.playRequestFor(
        ep,
        sourceId: 'src-webdav',
        siblings: [ep, entry('测试剧.S01E02.srt')],
      );
      expect(req.headers['Authorization'], startsWith('Basic '));
      expect(req.subtitleUrls.length, 1);
      expect(req.subtitleUrls.single, contains('.srt'));
      expect(req.vodId, ep.href);
      expect(req.badgeText, contains('1080p'));
      expect(req.title, '测试剧');
    });
  });

  group('TMDB 代理拼装与置信度', () {
    test('纯域名补 /3 与 /t/p，完整路径原样', () {
      expect(
        resolveTmdbBase('proxy.example.com', '/3'),
        'https://proxy.example.com/3',
      );
      expect(
        resolveTmdbBase('https://proxy.example.com/custom/', '/3'),
        'https://proxy.example.com/custom',
      );
      const cfg = TmdbConfig(
        apiKey: 'fake-key',
        apiProxy: 'proxy.example.com',
        imageProxy: 'img.example.com',
        languageRegion: 'zh-TW',
      );
      expect(cfg.resolvedApiBase, 'https://proxy.example.com/3');
      expect(cfg.imageUrl('/p.jpg'), 'https://img.example.com/t/p/w500/p.jpg');
      expect(cfg.language, 'zh-TW');
      expect(cfg.region, 'TW');
    });

    TmdbTitle t(int id, String title, int? year, {String type = 'movie'}) =>
        TmdbTitle(id: id, mediaType: type, title: title, year: year);

    test('完全匹配+年份一致可靠；同名年份差太远不可靠', () {
      final good = matchConfidence(
        '测试电影',
        queryYear: 2026,
        candidates: [t(1, '测试电影', 2026), t(2, '别的', 2026)],
      );
      expect(good!.reliable, isTrue);
      final bad = matchConfidence(
        '测试电影',
        queryYear: 2026,
        candidates: [t(1, '测试电影', 1990)],
      );
      expect(bad!.reliable, isFalse);
      expect(bad.reason, contains('保留源信息'));
    });

    test('第二名太接近不可靠；类型提示生效', () {
      final close = matchConfidence(
        '测试剧',
        queryYear: 2026,
        candidates: [
          t(1, '测试剧', 2026, type: 'tv'),
          t(2, '测试剧', 2026, type: 'tv'),
        ],
      );
      expect(close!.reliable, isFalse);
      final hinted = matchConfidence(
        '测试剧',
        queryYear: 2026,
        mediaTypeHint: 'tv',
        candidates: [
          t(1, '测试剧', 2026, type: 'movie'),
          t(2, '测试剧', 2026, type: 'tv'),
        ],
      );
      expect(hinted!.title.id, 2);
    });
  });

  group('TMDB 客户端 mock', () {
    test('无 Key 不发请求', () async {
      var called = false;
      final client = TmdbClient(
        const TmdbConfig(),
        httpClient: MockClient((req) async {
          called = true;
          return jsonResp({});
        }),
      );
      await expectLater(
        client.trending(),
        throwsA(
          isA<TmdbException>().having(
            (e) => e.kind,
            'kind',
            TmdbErrorKind.noKey,
          ),
        ),
      );
      expect(called, isFalse);
    });

    test('401 Key 无效、429 限流、代理不通分别提示', () async {
      TmdbClient make(MockClientHandler h) => TmdbClient(
        const TmdbConfig(apiKey: 'fake-key', apiProxy: 'proxy.example.com'),
        httpClient: MockClient(h),
      );
      await expectLater(
        make((req) async => jsonResp({}, 401)).testConnection(),
        throwsA(
          isA<TmdbException>().having(
            (e) => e.kind,
            'kind',
            TmdbErrorKind.invalidKey,
          ),
        ),
      );
      await expectLater(
        make((req) async => jsonResp({}, 429)).trending(),
        throwsA(
          isA<TmdbException>().having(
            (e) => e.kind,
            'kind',
            TmdbErrorKind.rateLimited,
          ),
        ),
      );
      await expectLater(
        make((req) async => throw const SocketException('refused')).trending(),
        throwsA(
          isA<TmdbException>().having(
            (e) => e.kind,
            'kind',
            TmdbErrorKind.proxyUnreachable,
          ),
        ),
      );
    });

    test('搜索带 api_key/language/region，刮削可靠时拉详情', () async {
      final paths = <String>[];
      final client = TmdbClient(
        const TmdbConfig(apiKey: 'fake-key', languageRegion: 'zh-CN'),
        httpClient: MockClient((req) async {
          paths.add('${req.url.path}?${req.url.query}');
          if (req.url.path.endsWith('/search/multi')) {
            return jsonResp({
              'results': [
                {
                  'id': 7,
                  'media_type': 'tv',
                  'name': '测试剧',
                  'first_air_date': '2026-01-01',
                  'overview': '简介',
                  'poster_path': '/p.jpg',
                  'popularity': 50,
                },
              ],
            });
          }
          return jsonResp({
            'id': 7,
            'name': '测试剧',
            'first_air_date': '2026-01-01',
            'overview': '完整简介',
            'poster_path': '/p.jpg',
            'number_of_episodes': 12,
            'number_of_seasons': 1,
            'credits': {
              'cast': [
                {'name': '演员甲'},
              ],
            },
          });
        }),
      );
      final match = await client.scrape('测试剧', year: 2026, mediaTypeHint: 'tv');
      expect(match!.reliable, isTrue);
      expect(match.title.cast, ['演员甲']);
      expect(match.title.episodeCount, 12);
      expect(paths.first, contains('api_key=fake-key'));
      expect(paths.first, contains('language=zh-CN'));
      expect(paths.first, contains('region=CN'));
    });
  });

  group('store：WebDAV/TMDB 凭据与刮削缓存', () {
    test('密码与 TMDB Key 不落盘；缓存命中不重复请求；关刮削不请求；清除缓存', () async {
      final dir = await Directory.systemTemp.createTemp('webdav_tmdb_test');
      addTearDown(() => dir.delete(recursive: true));
      final secrets = MemorySecretStore();
      var tmdbCalls = 0;
      final mock = MockClient((req) async {
        if (req.url.host.contains('themoviedb') ||
            req.url.path.contains('/search/') ||
            req.url.path.contains('/tv/')) {
          tmdbCalls++;
          if (req.url.path.endsWith('/search/multi')) {
            return jsonResp({
              'results': [
                {
                  'id': 7,
                  'media_type': 'tv',
                  'name': '测试剧',
                  'first_air_date': '2026-01-01',
                  'poster_path': '/p.jpg',
                  'popularity': 50,
                },
              ],
            });
          }
          if (req.url.path.contains('/tv/7')) {
            return jsonResp({
              'id': 7,
              'name': '测试剧',
              'first_air_date': '2026-01-01',
              'poster_path': '/p.jpg',
              'number_of_episodes': 12,
            });
          }
          // 海报图下载
          return http.Response.bytes([1, 2, 3], 200);
        }
        return http.Response.bytes(utf8.encode(propfindXml), 207);
      });
      final store = AppStore(
        baseDir: dir,
        secretStore: secrets,
        httpClient: mock,
      );
      await store.load();
      final client = WebDavClient(
        address: WebDavAddress.parse('dav.example.com', path: '/dav'),
        credentials: const WebDavCredentials(
          username: 'user',
          password: 'fake-pw',
        ),
        httpClient: mock,
      );
      final source = await store.saveWebDavSource(
        name: '家里 NAS',
        client: client,
        allowSelfSigned: false,
        rootEntryCount: 2,
      );
      final sourcesJson = await File('${dir.path}/sources.json').readAsString();
      expect(sourcesJson.contains('fake-pw'), isFalse);
      expect(secrets.data['webdav_${source.id}'], contains('fake-pw'));

      store.settings.tmdbApiKey = 'fake-key';
      await store.saveSettings();
      final settingsJson = await File('${dir.path}/settings.json')
          .readAsString();
      expect(settingsJson.contains('fake-key'), isFalse);
      expect(secrets.data['tmdb_api_key'], 'fake-key');

      final first = await store.scrapeTitle(
        '测试剧',
        year: 2026,
        mediaTypeHint: 'tv',
      );
      expect(first!.reliable, isTrue);
      final callsAfterFirst = tmdbCalls;
      expect(callsAfterFirst, greaterThan(0));
      final second = await store.scrapeTitle(
        '测试剧',
        year: 2026,
        mediaTypeHint: 'tv',
      );
      expect(second!.reliable, isTrue);
      expect(tmdbCalls, callsAfterFirst, reason: '缓存命中不应重复请求');
      expect(await store.tmdbCacheSize(), greaterThan(0));

      // 手动刷新：按 id 拉详情。
      await store.scrapeTitle(
        '测试剧',
        year: 2026,
        mediaTypeHint: 'tv',
        force: true,
      );
      expect(tmdbCalls, greaterThan(callsAfterFirst));

      // 刮削开关关：完全不请求。
      store.settings.tmdbScrapeEnabled = false;
      final before = tmdbCalls;
      expect(await store.scrapeTitle('另一部', year: 2026), isNull);
      expect(tmdbCalls, before);
      store.settings.tmdbScrapeEnabled = true;

      await store.clearTmdbCache();
      expect(await store.tmdbCacheSize(), 0);
      expect(
        store.cachedScrape('测试剧', year: 2026, mediaTypeHint: 'tv'),
        isNull,
      );

      await store.deleteSource(source.id);
      expect(secrets.data.containsKey('webdav_${source.id}'), isFalse);
      expect(store.webDavClientFor(source.id), isNull);
    });
  });
}
