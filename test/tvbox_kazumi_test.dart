// TVBox CMS（JSON/XML）/ parse 解析层 / Kazumi 规则引擎单测。
// 全部 mock HTTP 构造数据，不使用任何真实站点/账号/播放地址。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgp/kazumi.dart';
import 'package:lgp/models.dart';
import 'package:lgp/play_request.dart';
import 'package:lgp/store.dart';
import 'package:lgp/tvbox_cms.dart';

http.Response jsonResp(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response htmlResp(String body, [int status = 200]) => http.Response.bytes(
  utf8.encode(body),
  status,
  headers: {'content-type': 'text/html; charset=utf-8'},
);

const cmsSite = TvSite(
  key: 'cms1',
  name: '示例CMS',
  api: 'https://cms.example.com/api.php/provide/vod/',
  type: 1,
);

Map<String, dynamic> cmsListJson() => {
  'code': 1,
  'page': 1,
  'pagecount': 3,
  'total': 60,
  'class': [
    {'type_id': 1, 'type_name': '电影'},
    {'type_id': 2, 'type_name': '剧集'},
  ],
  'list': [
    {
      'vod_id': 101,
      'vod_name': '示例影片',
      'vod_pic': 'https://img.example.com/a.jpg',
      'vod_remarks': '更新至第2集',
      'vod_year': '2026',
      'type_name': '剧集',
    },
  ],
};

Map<String, dynamic> cmsDetailJson() => {
  'code': 1,
  'page': 1,
  'pagecount': 1,
  'total': 1,
  'list': [
    {
      'vod_id': 101,
      'vod_name': '示例影片',
      'vod_pic': 'https://img.example.com/a.jpg',
      'vod_content': '<p>简介内容</p>',
      'vod_actor': '演员甲',
      'vod_play_from': r'直链线$$$网页线',
      'vod_play_url':
          r'第1集$https://cdn.example.com/1.m3u8#第2集$https://cdn.example.com/2.m3u8'
          r'$$$第1集$https://play.example.com/watch/1.html#第2集$https://play.example.com/watch/2.html',
    },
  ],
};

void main() {
  group('站点类型识别', () {
    test('type1/0 是 CMS（api 带 .php 也不误判）', () {
      expect(siteKindOf(cmsSite), TvSiteKind.cmsJson);
      expect(
        siteKindOf(
          const TvSite(
            key: 'x',
            name: 'x',
            api: 'https://a.example.com/x',
            type: 0,
          ),
        ),
        TvSiteKind.cmsXml,
      );
    });

    test('js/py/php/jar 按后缀与 csp_ 识别并标注原因', () {
      TvSite site(String api, {int type = 3, String jar = ''}) =>
          TvSite(key: 'k', name: 'n', api: api, type: type, jar: jar);
      expect(siteKindOf(site('https://a.example.com/s.js')), TvSiteKind.js);
      expect(siteKindOf(site('https://a.example.com/s.py')), TvSiteKind.py);
      expect(siteKindOf(site('https://a.example.com/s.php')), TvSiteKind.php);
      expect(siteKindOf(site('csp_Demo')), TvSiteKind.jar);
      expect(
        siteKindOf(site('csp_Demo', jar: 'https://a.example.com/spider.jar')),
        TvSiteKind.jar,
      );
      expect(TvSiteKind.jar.unavailableReason, contains('iOS 不能运行'));
      expect(TvSiteKind.jar.canBrowse, isFalse);
    });
  });

  group('CMS JSON 站点', () {
    test('首页 ac=list 返回分类与列表', () async {
      late Uri seen;
      final client = CmsClient(
        cmsSite,
        sourceId: 'src1',
        httpClient: MockClient((req) async {
          seen = req.url;
          return jsonResp(cmsListJson());
        }),
      );
      final page = await client.home();
      expect(seen.queryParameters['ac'], 'list');
      expect(page.categories.map((c) => c.name), ['电影', '剧集']);
      expect(page.pageCount, 3);
      expect(page.items.single.title, '示例影片');
      expect(page.items.single.sourceId, 'src1');
    });

    test('分类 t + 分页 pg 参数正确', () async {
      late Uri seen;
      final client = CmsClient(
        cmsSite,
        httpClient: MockClient((req) async {
          seen = req.url;
          return jsonResp(cmsListJson());
        }),
      );
      await client.category('2', page: 2);
      expect(seen.queryParameters, containsPair('t', '2'));
      expect(seen.queryParameters, containsPair('pg', '2'));
    });

    test('搜索 wd 参数；list 空时兼容 ac=detail', () async {
      final acs = <String>[];
      final client = CmsClient(
        cmsSite,
        httpClient: MockClient((req) async {
          acs.add(req.url.queryParameters['ac'] ?? '');
          expect(req.url.queryParameters['wd'], '示例');
          if (acs.length == 1) {
            return jsonResp({'code': 1, 'list': []});
          }
          return jsonResp(cmsListJson());
        }),
      );
      final page = await client.search('示例');
      expect(acs, ['list', 'detail']);
      expect(page.items, hasLength(1));
    });

    test('详情 ids 多线路选集，网页线标 needsParse', () async {
      final client = CmsClient(
        cmsSite,
        sourceId: 'src1',
        httpClient: MockClient((req) async {
          expect(req.url.queryParameters['ac'], 'detail');
          expect(req.url.queryParameters['ids'], '101');
          return jsonResp(cmsDetailJson());
        }),
      );
      final item = await client.detail('101');
      expect(item, isNotNull);
      final lines = playLinesOf(item!);
      expect(lines.map((l) => l.name), ['直链线', '网页线']);
      expect(lines[0].episodes, hasLength(2));
      final direct = PlayRequest.direct(lines[0].episodes.first.url);
      expect(direct.needsParse, isFalse);
      expect(direct.kind, StreamKind.hls);
      final web = PlayRequest.direct(lines[1].episodes.first.url);
      expect(web.needsParse, isTrue);
      expect(item.content, contains('简介内容'));
      expect(item.content, contains('演员甲'));
    });

    test('非 JSON 响应给人话错误', () async {
      final client = CmsClient(
        cmsSite,
        httpClient: MockClient((req) async => htmlResp('<html>hi</html>')),
      );
      expect(client.home(), throwsA(isA<CmsException>()));
    });
  });

  group('CMS XML 站点（type0）', () {
    const xmlBody = '''
<?xml version="1.0" encoding="utf-8"?>
<rss version="5.0"><list page="1" pagecount="2" pagesize="20" recordcount="21">
<video><id>7</id><name>XML影片</name><type>电影</type>
<pic>https://img.example.com/x.jpg</pic><year>2025</year><note>HD</note>
<actor>演员乙</actor><director>导演甲</director><des>XML简介</des>
<dl><dd flag="线路A">正片\$https://cdn.example.com/x.m3u8</dd>
<dd flag="线路B">正片\$https://play.example.com/x.html</dd></dl>
</video></list>
<class><ty id="1">电影</ty><ty id="2">剧集</ty></class></rss>''';

    test('XML 解析分类/列表/多线路 flag 线路名', () {
      final page = parseCmsXml(xmlBody, sourceId: 'src2');
      expect(page.categories.map((c) => c.name), ['电影', '剧集']);
      expect(page.pageCount, 2);
      expect(page.total, 21);
      final item = page.items.single;
      expect(item.title, 'XML影片');
      final lines = playLinesOf(item);
      expect(lines.map((l) => l.name), ['线路A', '线路B']);
      expect(lines[0].episodes.single.url, 'https://cdn.example.com/x.m3u8');
    });

    test('XML 客户端走同一参数约定', () async {
      const site = TvSite(
        key: 'xml1',
        name: 'XML站',
        api: 'https://xml.example.com/api',
        type: 0,
      );
      final client = CmsClient(
        site,
        httpClient: MockClient((req) async {
          expect(req.url.queryParameters['wd'], 'XML');
          return http.Response.bytes(
            utf8.encode(xmlBody),
            200,
            headers: {'content-type': 'text/xml; charset=utf-8'},
          );
        }),
      );
      final page = await client.search('XML');
      expect(page.items.single.title, 'XML影片');
    });
  });

  group('parse 解析层', () {
    const parse = TvParse(
      name: '解析甲',
      url: 'https://parse.example.com/?url=',
      type: 1,
      flags: ['网页线'],
    );

    test('type1 JSON 解析取 url 与 headers', () async {
      late Uri seen;
      final client = ParseClient(
        httpClient: MockClient((req) async {
          seen = req.url;
          return jsonResp({
            'code': 200,
            'url': 'https://cdn.example.com/real.m3u8',
            'header': {'Referer': 'https://play.example.com/'},
          });
        }),
      );
      final result = await client.resolve(
        parse,
        'https://play.example.com/watch/1.html',
      );
      expect(
        seen.queryParameters['url'],
        'https://play.example.com/watch/1.html',
      );
      expect(result.url, 'https://cdn.example.com/real.m3u8');
      expect(result.headers['Referer'], 'https://play.example.com/');
    });

    test('响应兼容 data.url 与 headers 字符串', () {
      final result = parseParseResponse(
        jsonEncode({
          'data': {
            'url': 'https://cdn.example.com/a.mp4',
            'headers': '{"User-Agent":"UA-X"}',
          },
        }),
        parseName: '解析甲',
      );
      expect(result.url, endsWith('a.mp4'));
      expect(result.headers['User-Agent'], 'UA-X');
    });

    test('解析返回网页/空地址明确失败', () {
      expect(
        () => parseParseResponse(
          jsonEncode({'code': 200, 'url': 'https://play.example.com/x.html'}),
          parseName: '解析甲',
        ),
        throwsA(isA<ParseException>()),
      );
      expect(
        () => parseParseResponse(
          jsonEncode({'code': 500, 'msg': '源站失效'}),
          parseName: '解析甲',
        ),
        throwsA(predicate<ParseException>((e) => e.message.contains('源站失效'))),
      );
    });

    test('resolveAny 适配线路优先、失败依次换、全部失败汇总', () async {
      const bad = TvParse(
        name: '坏解析',
        url: 'https://bad.example.com/?url=',
        type: 0,
      );
      const sniff = TvParse(name: '嗅探', url: 'https://s.example.com/', type: 3);
      final client = ParseClient(
        httpClient: MockClient((req) async {
          if (req.url.host == 'bad.example.com') {
            return jsonResp({'code': 500, 'msg': '挂了'});
          }
          return jsonResp({'url': 'https://cdn.example.com/ok.m3u8'});
        }),
      );
      final ok = await client.resolveAny(
        [bad, sniff, parse],
        'https://play.example.com/watch/1.html',
        lineName: '网页线',
      );
      expect(ok.parseName, '解析甲');

      final failing = ParseClient(
        httpClient: MockClient(
          (req) async => jsonResp({'code': 500, 'msg': '挂了'}),
        ),
      );
      expect(
        failing.resolveAny([bad], 'https://play.example.com/watch/1.html'),
        throwsA(predicate<ParseException>((e) => e.message.contains('换线路'))),
      );
      expect(
        failing.resolveAny([sniff], 'https://play.example.com/watch/1.html'),
        throwsA(
          predicate<ParseException>((e) => e.message.contains('没有可用的解析器')),
        ),
      );
    });

    test('resolvePlayRequest 把网页请求换成直链保留进度', () async {
      final request = PlayRequest.direct(
        'https://play.example.com/watch/1.html',
        title: '示例影片',
        episodeName: '第1集',
        startPosition: const Duration(seconds: 42),
      );
      expect(request.needsParse, isTrue);
      final resolved = await resolvePlayRequest(
        request,
        [parse],
        httpClient: MockClient(
          (req) async => jsonResp({'url': 'https://cdn.example.com/r.m3u8'}),
        ),
      );
      expect(resolved.needsParse, isFalse);
      expect(resolved.kind, StreamKind.hls);
      expect(resolved.startPosition, const Duration(seconds: 42));
      expect(resolved.title, '示例影片');
    });
  });

  group('Kazumi 规则解析与导入', () {
    test('单条规则字段兼容解析', () {
      final parsed = parseKazumiImport(
        jsonEncode({
          'name': '示例规则',
          'version': '1.2',
          'baseURL': 'https://anime.example.com',
          'searchURL': 'https://anime.example.com/search?wd=@keyword',
          'searchList': "//div[@class='item']",
          'searchName': '//a',
          'searchResult': '//a',
          'chapterRoads': "//div[@class='road']",
          'chapterResult': '//a',
          'muliSources': true,
          'useWebview': false,
        }),
      );
      expect(parsed.index, isEmpty);
      final rule = parsed.rules.single;
      expect(rule.name, '示例规则');
      expect(rule.isUsable, isTrue);
      expect(
        KazumiClient(rule).searchUrlFor('测试 番'),
        'https://anime.example.com/search?wd=${Uri.encodeComponent('测试 番')}',
      );
    });

    test('仓库 index 推导规则文件地址', () {
      final parsed = parseKazumiImport(
        jsonEncode([
          {'name': '规则甲', 'version': '1.0'},
          {'name': '规则乙', 'version': '2.0', 'url': 'rules/yi.json'},
          '规则丙',
        ]),
        baseUrl: 'https://rules.example.com/repo/index.json',
      );
      expect(parsed.rules, isEmpty);
      expect(parsed.index.map((e) => e.ruleUrl), [
        'https://rules.example.com/repo/${Uri.encodeComponent('规则甲')}.json',
        'https://rules.example.com/repo/rules/yi.json',
        'https://rules.example.com/repo/${Uri.encodeComponent('规则丙')}.json',
      ]);
    });

    test('非规则 JSON 明确报错', () {
      expect(
        () => parseKazumiImport('{"foo":1}'),
        throwsA(isA<KazumiException>()),
      );
    });
  });

  group('Kazumi XPath 搜索/选集/播放提取', () {
    const rule = KazumiRule(
      name: '示例规则',
      baseUrl: 'https://anime.example.com',
      searchUrl: 'https://anime.example.com/search?wd=@keyword',
      searchList: "//div[@class='item']",
      searchName: '//a',
      searchResult: '//a',
      chapterRoads: "//div[@class='road']",
      chapterResult: '//a',
    );
    const searchHtml = '''
<html><body>
<div class="item"><a href="/detail/1.html">示例番剧</a><img src="/img/1.jpg"></div>
<div class="item"><a href="/detail/2.html">另一部番</a></div>
</body></html>''';
    const detailHtml = '''
<html><body>
<div class="road"><a href="/play/1-1.html">第1集</a><a href="/play/1-2.html">第2集</a></div>
<div class="road"><a href="/play/2-1.html">第1集</a></div>
</body></html>''';

    test('搜索真通：XPath 提取标题/详情链接/封面', () async {
      final client = KazumiClient(
        rule,
        httpClient: MockClient((req) async {
          expect(req.url.queryParameters['wd'], '示例');
          return htmlResp(searchHtml);
        }),
      );
      final hits = await client.search('示例');
      expect(hits, hasLength(2));
      expect(hits.first.title, '示例番剧');
      expect(hits.first.detailUrl, 'https://anime.example.com/detail/1.html');
      expect(hits.first.pic, 'https://anime.example.com/img/1.jpg');
    });

    test('详情选集多线路', () async {
      final client = KazumiClient(
        rule,
        httpClient: MockClient((req) async => htmlResp(detailHtml)),
      );
      final lines = await client.chapters(
        'https://anime.example.com/detail/1.html',
      );
      expect(lines, hasLength(2));
      expect(lines[0].episodes.map((e) => e.name), ['第1集', '第2集']);
      expect(
        lines[0].episodes.first.url,
        'https://anime.example.com/play/1-1.html',
      );
    });

    test('播放页提取 m3u8（含转义），iframe 跟随一层', () async {
      final client = KazumiClient(
        rule,
        httpClient: MockClient((req) async {
          if (req.url.path == '/play/1-1.html') {
            return htmlResp(
              r'<script>var u="https:\/\/cdn.example.com\/v\/1.m3u8?token=a&amp;b=1";</script>',
              200,
            );
          }
          if (req.url.path == '/play/2-1.html') {
            return htmlResp('<iframe src="/embed/9.html"></iframe>', 200);
          }
          return htmlResp(
            '<video src="https://cdn.example.com/v/9.mp4"></video>',
            200,
          );
        }),
      );
      final a = await client.resolvePlay(
        episodeUrl: 'https://anime.example.com/play/1-1.html',
        title: '示例番剧',
        episodeName: '第1集',
      );
      expect(a.url, 'https://cdn.example.com/v/1.m3u8?token=a&b=1');
      expect(a.kind, StreamKind.hls);
      expect(a.headers['Referer'], contains('/play/1-1.html'));
      final b = await client.resolvePlay(
        episodeUrl: 'https://anime.example.com/play/2-1.html',
        title: '示例番剧',
        episodeName: '第1集',
      );
      expect(b.url, 'https://cdn.example.com/v/9.mp4');
    });

    test('播放页无直链明确报错可换线', () async {
      final client = KazumiClient(
        rule,
        httpClient: MockClient((req) async => htmlResp('<html>没有流</html>')),
      );
      expect(
        client.resolvePlay(
          episodeUrl: 'https://anime.example.com/play/x.html',
          title: 't',
          episodeName: '第1集',
        ),
        throwsA(predicate<KazumiException>((e) => e.message.contains('换一条线路'))),
      );
    });

    test('正则选择器提取', () {
      const regexRule = KazumiRule(
        name: '正则规则',
        baseUrl: 'https://anime.example.com',
        searchUrl: 'https://anime.example.com/search?wd=@keyword',
        searchList: r'<div class="item">(.*?)</div>',
        searchName: r'title="([^"]+)"',
        searchResult: r'href="([^"]+)"',
      );
      final hits = KazumiClient(regexRule).parseSearchBody(
        '<div class="item"><a title="正则番" href="/d/3.html">x</a></div>',
        pageUrl: 'https://anime.example.com/search?wd=x',
      );
      expect(hits.single.title, '正则番');
      expect(hits.single.detailUrl, 'https://anime.example.com/d/3.html');
    });

    test('JSONPath API 型规则搜索与选集', () {
      const apiRule = KazumiRule(
        name: 'API规则',
        baseUrl: 'https://api.example.com',
        searchUrl: 'https://api.example.com/search?wd=@keyword',
        searchList: r'$.data[*]',
        searchName: r'$.name',
        searchResult: r'$.id',
        chapterRoads: r'$.roads[*]',
        chapterResult: r'$.eps[*]',
      );
      final client = KazumiClient(apiRule);
      final hits = client.parseSearchBody(
        jsonEncode({
          'data': [
            {'name': 'API番', 'id': '/detail/5'},
          ],
        }),
        pageUrl: 'https://api.example.com/search?wd=x',
      );
      expect(hits.single.title, 'API番');
      expect(hits.single.detailUrl, 'https://api.example.com/detail/5');
      final lines = client.parseChaptersBody(
        jsonEncode({
          'roads': [
            {
              'eps': [
                {'name': '第1集', 'url': 'https://cdn.example.com/5.m3u8'},
              ],
            },
          ],
        }),
        pageUrl: 'https://api.example.com/detail/5',
      );
      expect(
        lines.single.episodes.single.url,
        'https://cdn.example.com/5.m3u8',
      );
      expect(
        jsonPathValues({
          'a': [1, 2],
        }, r'$.a[1]'),
        [2],
      );
    });
  });

  group('Store 集成（启停/聚合搜索/规则更新）', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tvbox_kazumi_test');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('站点启停影响聚合搜索，CMS 真参与', () async {
      final store = AppStore(
        baseDir: dir,
        httpClient: MockClient((req) async => jsonResp(cmsListJson())),
      );
      final source = SourceRecord(
        id: 'tv1',
        type: SourceType.tvbox,
        name: '配置甲',
        origin: SourceOrigin.url,
        location: 'https://cfg.example.com/c.json',
        searchableCount: 1,
        config: {
          'sites': [cmsSite.toJson()],
          'parses': [
            const TvParse(
              name: '解析甲',
              url: 'https://parse.example.com/?url=',
              type: 1,
            ).toJson(),
          ],
        },
      );
      store.sources = [source];
      expect(store.parsesOf(source).single.name, '解析甲');
      var hits = await store.searchTvBoxCms('示例');
      expect(hits.single.item.title, '示例影片');
      expect(hits.single.site.name, '示例CMS');

      await store.setSiteEnabled(source, cmsSite, false);
      expect(store.isSiteEnabled(source, cmsSite), isFalse);
      expect(source.searchableCount, 0);
      hits = await store.searchTvBoxCms('示例');
      expect(hits, isEmpty);

      await store.setSiteEnabled(source, cmsSite, true);
      hits = await store.searchTvBoxCms('示例');
      expect(hits, hasLength(1));
    });

    test('Kazumi 规则导入合并/启停/更新/聚合搜索', () async {
      var version = '1.0';
      final store = AppStore(
        baseDir: dir,
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/rule.json')) {
            return jsonResp({
              'name': '示例规则',
              'version': version,
              'baseURL': 'https://anime.example.com',
              'searchURL': 'https://anime.example.com/search?wd=@keyword',
              'searchList': "//div[@class='item']",
              'searchName': '//a',
              'searchResult': '//a',
              'chapterRoads': "//div[@class='road']",
              'chapterResult': '//a',
            });
          }
          return htmlResp(
            '<div class="item"><a href="/detail/1.html">示例番剧</a></div>',
          );
        }),
      );
      const rule = KazumiRule(
        name: '示例规则',
        version: '1.0',
        baseUrl: 'https://anime.example.com',
        searchUrl: 'https://anime.example.com/search?wd=@keyword',
        searchList: "//div[@class='item']",
        searchName: '//a',
        searchResult: '//a',
        chapterRoads: "//div[@class='road']",
        chapterResult: '//a',
      );
      final entry = KazumiRuleEntry(
        rule: rule,
        originUrl: 'https://rules.example.com/rule.json',
      );
      final (source, added, updated) = await store.importKazumiRules([
        entry,
      ], location: 'https://rules.example.com/index.json');
      expect((added, updated), (1, 0));
      expect(source.itemCount, 1);
      expect(store.kazumiRulesOf(source).single.rule.name, '示例规则');

      // 同名再导入 = 更新本体、保留启停。
      await store.setKazumiRuleEnabled(source, '示例规则', false);
      final (_, added2, updated2) = await store.importKazumiRules([entry]);
      expect((added2, updated2), (0, 1));
      expect(store.kazumiRulesOf(source).single.enabled, isFalse);
      expect(await store.searchKazumi('示例'), isEmpty);

      await store.setKazumiRuleEnabled(source, '示例规则', true);
      final hits = await store.searchKazumi('示例');
      expect(hits.single.hit.title, '示例番剧');

      // 更新：重新拉取 originUrl 替换本体。
      version = '2.0';
      final fresh = await store.updateKazumiRule(
        source,
        store.kazumiRulesOf(source).single,
      );
      expect(fresh.rule.version, '2.0');
      expect(store.kazumiRulesOf(source).single.rule.version, '2.0');

      // 粘贴导入无 originUrl 时更新明确报错。
      final pasted = entry.copyWith(originUrl: '');
      expect(
        store.updateKazumiRule(source, pasted),
        throwsA(isA<KazumiException>()),
      );
    });
  });
}
