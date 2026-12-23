/// B 组单测：JS 协议（fake runtime）+ 网络/存储桥（mock http）+
/// Py/PHP 子集样例 + 组件解析/内置数据源 mock。
/// 全部构造数据，不用真实账号/Key/地址。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgp/code_source.dart';
import 'package:lgp/components.dart';
import 'package:lgp/js_engine.dart';
import 'package:lgp/py_php_engine.dart';
import 'package:lgp/tmdb.dart';

/// 模拟 Swift 沙盒的 Dart 协议：记录脚本，按 __dispatch 动作回罐装 JSON，
/// 并可模拟桥调用（request/storage）验证 Dart 侧桥实现。
class FakeJsRuntime implements JsRuntime {
  FakeJsRuntime(this.responses, {this.bridgeProbe});
  final Map<String, Object?> responses;
  final Future<void> Function(JsBridgeHandler handler)? bridgeProbe;
  JsBridgeHandler? handler;
  final List<String> scripts = [];
  bool disposed = false;

  @override
  Future<void> createSession(
    String sessionId, {
    required JsBridgeHandler handler,
  }) async {
    this.handler = handler;
    if (bridgeProbe != null) await bridgeProbe!(handler);
  }

  @override
  Future<JsEvalResult> evaluate(
    String sessionId,
    String script, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    scripts.add(script);
    final match = RegExp(r'__dispatch\("(\w+)"').firstMatch(script);
    if (match == null) {
      // 加载脚本：检查预置脚本与源代码都进去了
      return const JsEvalResult(ok: true, value: '', logs: ['loaded']);
    }
    final action = match.group(1)!;
    final response = responses[action];
    if (response is String && response.startsWith('ERROR:')) {
      return JsEvalResult(ok: false, error: response.substring(6));
    }
    return JsEvalResult(
      ok: true,
      value: response is String ? response : jsonEncode(response),
    );
  }

  @override
  Future<void> disposeSession(String sessionId) async {
    disposed = true;
  }
}

http.Response utf8Response(
  String body,
  int status, {
  Map<String, String> headers = const {},
}) => http.Response.bytes(utf8.encode(body), status, headers: headers);

void main() {
  group('JS 引擎 Dart 协议', () {
    test('drpy 识别与 spider 识别', () {
      expect(detectJsSourceKind('var rule = {title:"x"}'), JsSourceKind.drpy);
      expect(
        detectJsSourceKind('function __jsEvalReturn(){return {}}'),
        JsSourceKind.spider,
      );
      expect(detectJsSourceKind('var x = 1;'), JsSourceKind.unknown);
    });

    test('ESM import 明确报错，export 转换', () {
      expect(
        () => transformJsModule("import x from './a.js';"),
        throwsA(isA<CodeSourceException>()),
      );
      expect(
        transformJsModule('export function __jsEvalReturn() {}'),
        contains('function __jsEvalReturn()'),
      );
    });

    test('home/category/search/detail/play 归一', () async {
      final runtime = FakeJsRuntime({
        'home': {
          'class': [
            {'type_id': '1', 'type_name': '电影'},
          ],
          'list': [
            {
              'vod_id': 'a1',
              'vod_name': '片一',
              'vod_pic': 'https://img.example/1.jpg',
            },
          ],
        },
        'category': {
          'list': [
            {'vod_id': 'a2', 'vod_name': '片二'},
          ],
          'page': 1,
          'pagecount': 3,
        },
        'search': {
          'list': [
            {'vod_id': 'a3', 'vod_name': '片三'},
          ],
        },
        'detail': {
          'list': [
            {
              'vod_id': 'a1',
              'vod_name': '片一',
              'vod_play_from': '线路A\$\$\$线路B',
              'vod_play_url': '第1集\$https://cdn.example/1.m3u8#第2集\$https://cdn.example/2.m3u8\$\$\$正片\$https://cdn.example/b.mp4',
            },
          ],
        },
        'play': {
          'parse': 0,
          'url': 'https://cdn.example/real.m3u8',
          'header': {'Referer': 'https://site.example/'},
        },
      });
      final engine = JsSourceEngine(
        sourceId: 's1',
        displayName: '测试JS',
        code: 'var rule = {title:"x", host:"https://site.example"};',
        runtime: runtime,
      );
      final home = await engine.home();
      expect(home.categories.single.name, '电影');
      expect(home.items.single.title, '片一');
      // 加载脚本包含预置选择器与分发器
      expect(runtime.scripts.first, contains('function pdfh'));
      expect(runtime.scripts.first, contains('__dispatch'));
      expect(runtime.scripts.first, contains('var rule'));

      final category = await engine.category('1');
      expect(category.items.single.title, '片二');
      expect(category.hasMore, isTrue);

      final search = await engine.search('片');
      expect(search.items.single.vodId, 'a3');

      final detail = await engine.detail('a1');
      expect(detail.lines.length, 2);
      expect(detail.lines.first.episodes.length, 2);
      expect(detail.lines[1].name, '线路B');

      final play = await engine.play(
        flag: '线路A',
        episodeUrl: 'https://site.example/play/1',
        title: '片一',
        episodeName: '第1集',
        vodId: 'a1',
      );
      expect(play.url, 'https://cdn.example/real.m3u8');
      expect(play.headers['Referer'], 'https://site.example/');
      expect(play.needsParse, isFalse);
    });

    test('JS 异常隔离成 CodeSourceException', () async {
      final engine = JsSourceEngine(
        sourceId: 's1',
        displayName: '坏JS',
        code: 'var rule = {};',
        runtime: FakeJsRuntime({'home': 'ERROR:rule.host 未定义'}),
      );
      await expectLater(
        engine.home(),
        throwsA(
          isA<CodeSourceException>().having(
            (e) => e.message,
            'message',
            contains('rule.host'),
          ),
        ),
      );
    });

    test('网络桥：headers/POST/formData 由 Dart http 执行', () async {
      http.Request? captured;
      final bridge = JsBridge(
        httpBridge: CodeHttpBridge(
          httpClient: MockClient((request) async {
            captured = request;
            return utf8Response(
              '{"ok":true}',
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        ),
      );
      final result = await bridge.handle('request', {
        'url': 'https://api.example/submit',
        'method': 'POST',
        'headers': {'X-Test': '1'},
        'formData': {'wd': '片名'},
      }) as Map<String, dynamic>;
      expect(result['status'], 200);
      expect(result['body'], '{"ok":true}');
      expect(captured!.method, 'POST');
      expect(captured!.headers['X-Test'], '1');
      expect(captured!.body, contains('wd='));
    });

    test('存储桥：get/set/delete 与回写回调', () async {
      Map<String, String>? saved;
      final bridge = JsBridge(
        storage: {'token': 'abc'},
        onStorageChanged: (s) => saved = s,
      );
      expect(await bridge.handle('storageGet', {'key': 'token'}), 'abc');
      await bridge.handle('storageSet', {'key': 'k', 'value': 'v'});
      expect(saved, {'token': 'abc', 'k': 'v'});
      await bridge.handle('storageDelete', {'key': 'token'});
      expect(await bridge.handle('storageGet', {'key': 'token'}), '');
    });
  });

  group('Py 子集', () {
    const pyCode = '''
import re
import json
import requests
from base.spider import Spider

class Spider(Spider):
    def init(self, extend=""):
        self.host = "https://api.example"
        self.extend = extend
    def homeContent(self, filter):
        classes = [{"type_id": "1", "type_name": "电影"}]
        resp = requests.get(self.host + "/home", headers={"X-A": "1"})
        data = resp.json()
        return {"class": classes, "list": data["list"]}
    def categoryContent(self, tid, pg, filter, extend):
        html = self.fetch(self.host + "/cat/" + tid + "/" + pg).text
        items = []
        for m in re.finditer(r'<a href="(/v/(\\d+))" title="([^"]+)">', html):
            items.append({"vod_id": m.group(1), "vod_name": m.group(3)})
        return {"list": items, "page": int(pg), "pagecount": 2}
    def searchContent(self, key, quick, pg):
        return {"list": [{"vod_id": "s1", "vod_name": key + "结果"}]}
    def detailContent(self, ids):
        vod = {"vod_id": ids[0], "vod_name": "片一",
               "vod_play_from": "线路A",
               "vod_play_url": "第1集\$https://site.example/play/1"}
        return {"list": [vod]}
    def playerContent(self, flag, id, vipFlags):
        resp = requests.post(self.host + "/parse", data={"url": id})
        return {"parse": 0, "url": resp.json()["url"], "header": {"Referer": self.host}}
''';

    PySourceEngine makeEngine() => PySourceEngine(
      sourceId: 'py1',
      displayName: '测试Py',
      code: pyCode,
      httpBridge: CodeHttpBridge(
        httpClient: MockClient((request) async {
          if (request.url.path == '/home') {
            return utf8Response(
              jsonEncode({
                'list': [
                  {'vod_id': 'h1', 'vod_name': '首页片'},
                ],
              }),
              200,
            );
          }
          if (request.url.path.startsWith('/cat/')) {
            return utf8Response(
              '<a href="/v/11" title="甲片">x</a><a href="/v/22" title="乙片">y</a>',
              200,
            );
          }
          if (request.url.path == '/parse') {
            expect(request.method, 'POST');
            return utf8Response(
              jsonEncode({'url': 'https://cdn.example/py.m3u8'}),
              200,
            );
          }
          return utf8Response('not found', 404);
        }),
      ),
    );

    test('Spider 全链路 home/category/search/detail/play', () async {
      final engine = makeEngine();
      final home = await engine.home();
      expect(home.categories.single.name, '电影');
      expect(home.items.single.title, '首页片');

      final category = await engine.category('1', page: 1);
      expect(category.items.map((e) => e.title), ['甲片', '乙片']);
      expect(category.items.first.vodId, '/v/11');
      expect(category.hasMore, isTrue);

      final search = await engine.search('关键词');
      expect(search.items.single.title, '关键词结果');

      final detail = await engine.detail('h1');
      expect(detail.lines.single.episodes.single.name, '第1集');

      final play = await engine.play(
        flag: '线路A',
        episodeUrl: 'https://site.example/play/1',
        title: '片一',
        episodeName: '第1集',
        vodId: 'h1',
      );
      expect(play.url, 'https://cdn.example/py.m3u8');
      expect(play.headers['Referer'], 'https://api.example');
    });

    test('语法/库子集：推导式、f-string、md5、字符串方法', () async {
      const code = '''
import hashlib
from base.spider import Spider
class Spider(Spider):
    def homeContent(self, filter):
        names = [f"片{i}" for i in range(3) if i != 1]
        sign = hashlib.md5("abc".encode()).hexdigest()
        title = "  Hello ".strip().lower()
        return {"class": [], "list": [
            {"vod_id": sign, "vod_name": title + ",".join(names)}]}
''';
      final engine = PySourceEngine(
        sourceId: 'py2',
        displayName: 'x',
        code: code,
      );
      final home = await engine.home();
      expect(home.items.single.vodId, '900150983cd24fb0d6963f7d28e17f72');
      expect(home.items.single.title, 'hello片0,片2');
    });

    test('不支持库明确报错', () async {
      const code = '''
from bs4 import BeautifulSoup
from base.spider import Spider
class Spider(Spider):
    def homeContent(self, filter):
        soup = BeautifulSoup("<html></html>", "html.parser")
        return {"list": []}
''';
      final engine = PySourceEngine(
        sourceId: 'py3',
        displayName: 'x',
        code: code,
      );
      await expectLater(
        engine.home(),
        throwsA(
          isA<CodeSourceException>().having(
            (e) => e.message,
            'message',
            contains('不支持'),
          ),
        ),
      );
    });

    test('语法检查带行号', () {
      expect(checkPySyntax('def broken(:\n  pass'), isNotNull);
      expect(checkPySyntax('x = 1\n'), isNull);
    });
  });

  group('PHP 子集', () {
    test('echo json 顶层模板：home/category/detail/play', () async {
      const code = r'''
<?php
$api = "https://api.example/vod";
$ac = $_GET['ac'] ?? '';
if ($ac == 'videolist' && isset($_GET['t'])) {
    $html = file_get_contents($api . "?t=" . $_GET['t'] . "&pg=" . $_GET['pg']);
    preg_match_all('/<a href="(\/v\/\d+)" title="([^"]+)">/', $html, $m);
    $list = [];
    foreach ($m[1] as $i => $href) {
        $list[] = ["vod_id" => $href, "vod_name" => $m[2][$i]];
    }
    echo json_encode(["list" => $list, "page" => intval($_GET['pg']), "pagecount" => 2]);
} elseif ($ac == 'detail') {
    echo json_encode(["list" => [[
        "vod_id" => $_GET['ids'], "vod_name" => "片一",
        "vod_play_from" => "线路A",
        "vod_play_url" => '第1集$https://cdn.example/php.m3u8',
    ]]]);
} elseif ($ac == 'play') {
    echo json_encode(["parse" => 0, "url" => $_GET['id']]);
} else {
    echo json_encode([
        "class" => [["type_id" => "1", "type_name" => "电影"]],
        "list" => [["vod_id" => "h1", "vod_name" => "首页片"]],
    ]);
}
''';
      final engine = PhpSourceEngine(
        sourceId: 'php1',
        displayName: '测试PHP',
        code: code,
        httpBridge: CodeHttpBridge(
          httpClient: MockClient((request) async {
            return utf8Response(
              '<a href="/v/11" title="甲片">x</a><a href="/v/22" title="乙片">y</a>',
              200,
            );
          }),
        ),
      );
      final home = await engine.home();
      expect(home.categories.single.name, '电影');
      expect(home.items.single.title, '首页片');

      final category = await engine.category('1');
      expect(category.items.map((e) => e.title), ['甲片', '乙片']);
      expect(category.hasMore, isTrue);

      final detail = await engine.detail('h1');
      expect(
        detail.lines.single.episodes.single.url,
        'https://cdn.example/php.m3u8',
      );

      final play = await engine.play(
        flag: '线路A',
        episodeUrl: 'https://cdn.example/php.m3u8',
        title: '片一',
        episodeName: '第1集',
        vodId: 'h1',
      );
      expect(play.url, 'https://cdn.example/php.m3u8');
      expect(play.needsParse, isFalse);
    });

    test('Spider 类模板 + curl 子集 + md5', () async {
      const code = r'''
<?php
require_once 'lib/spider.php';
class Spider extends BaseSpider {
    public $host = "https://api.example";
    public function homeContent($filter) {
        $ch = curl_init();
        curl_setopt($ch, CURLOPT_URL, $this->host . "/home?sign=" . md5("abc"));
        curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
        $body = curl_exec($ch);
        curl_close($ch);
        $data = json_decode($body, true);
        return ["class" => [], "list" => $data["list"]];
    }
    public function searchContent($key, $quick, $pg) {
        return ["list" => [["vod_id" => "s1", "vod_name" => $key . "结果"]]];
    }
}
''';
      String? requestedUrl;
      final engine = PhpSourceEngine(
        sourceId: 'php2',
        displayName: 'x',
        code: code,
        httpBridge: CodeHttpBridge(
          httpClient: MockClient((request) async {
            requestedUrl = request.url.toString();
            return utf8Response(
              jsonEncode({
                'list': [
                  {'vod_id': 'h1', 'vod_name': '首页片'},
                ],
              }),
              200,
            );
          }),
        ),
      );
      final home = await engine.home();
      expect(home.items.single.title, '首页片');
      expect(requestedUrl, contains('sign=900150983cd24fb0d6963f7d28e17f72'));
      final search = await engine.search('词');
      expect(search.items.single.title, '词结果');
    });

    test('不支持语法明确报错', () {
      expect(checkPhpSyntax('<?php namespace Foo;'), contains('不支持'));
      expect(
        checkPhpSyntax(
          r'<?php $x = <<<EOT'
          '\nhi\nEOT;',
        ),
        contains('不支持'),
      );
      expect(checkPhpSyntax(r'<?php $x = 1;'), isNull);
    });
  });

  group('组件', () {
    test('内置清单数量与启停 id 唯一', () {
      expect(dataSourcesOfRepo('douban').length, 16);
      expect(dataSourcesOfRepo('tmdb').length, 8);
      expect(dataSourcesOfRepo('bangumi').length, 5);
      expect(dataSourcesOfRepo('mikan').length, 4);
      final ids = builtinDataSources.map((e) => e.id).toSet();
      expect(ids.length, builtinDataSources.length);
    });

    test('豆瓣/Bangumi/蜜柑解析 mock', () {
      final douban = parseDoubanSubjects(
        jsonEncode({
          'subjects': [
            {
              'id': '1',
              'title': '豆瓣片',
              'rate': '8.5',
              'cover': 'https://img.example/d.jpg',
              'url': 'https://movie.douban.com/subject/1/',
            },
          ],
        }),
      );
      expect(douban.single.title, '豆瓣片');
      expect(douban.single.rating, 8.5);
      expect(douban.single.type, 'douban');

      final bangumi = parseBangumiSubjects(
        jsonEncode({
          'data': [
            {
              'id': 2,
              'name': 'Anime',
              'name_cn': '番剧名',
              'images': {'large': 'https://img.example/b.jpg'},
              'rating': {'score': 7.9},
              'date': '2026-01-01',
              'summary': '简介',
            },
          ],
        }),
      );
      expect(bangumi.single.title, '番剧名');
      expect(bangumi.single.year, '2026');

      final mikan = parseMikanRss('''
<rss><channel>
<item><title>[字幕组] 番剧 - 01</title><link>https://mikanani.me/Home/Episode/1</link>
<guid>guid-1</guid><pubDate>Thu, 01 Jan 2026</pubDate></item>
</channel></rss>''');
      expect(mikan.single.title, contains('番剧'));
      expect(mikan.single.type, 'mikan');
    });

    test('TMDB 组件无 Key 明确提示', () async {
      final client = BuiltinComponentClient(
        tmdbClient: TmdbClient(const TmdbConfig()),
        tmdbConfig: const TmdbConfig(),
      );
      await expectLater(
        client.load(builtinDataSourceById('tmdb_trending')!),
        throwsA(
          isA<CodeSourceException>().having(
            (e) => e.message,
            'message',
            contains('API Key'),
          ),
        ),
      );
    });

    test('豆瓣请求层 mock 全链路', () async {
      final client = BuiltinComponentClient(
        httpBridge: CodeHttpBridge(
          httpClient: MockClient((request) async {
            expect(request.url.host, 'movie.douban.com');
            expect(request.url.queryParameters['tag'], '热门');
            return utf8Response(
              jsonEncode({
                'subjects': [
                  {'id': '9', 'title': '热门片', 'rate': '9.0', 'cover': ''},
                ],
              }),
              200,
            );
          }),
        ),
      );
      final items = await client.load(
        builtinDataSourceById('douban_hot_movie')!,
      );
      expect(items.single.title, '热门片');
    });

    test('WidgetMetadata 解析（无引号键/单引号/尾逗号/注释）', () {
      const code = '''
// Forward 组件样例
var WidgetMetadata = {
  id: "sample.widget",
  title: '样例组件',
  description: "演示",
  author: "tester",
  version: "1.0.0",
  modules: [
    {
      title: "热门",
      functionName: "loadHot",
      params: [
        { name: "page", title: "页码", type: "page" },
        { name: "sort", title: "排序", type: "enumeration",
          enumOptions: [
            { title: "热度", value: "hot" },
            { title: "时间", value: "time" },
          ] },
      ],
    },
  ],
  search: { title: "搜索", functionName: "search", params: [
    { name: "keyword", title: "关键词", type: "input" },
  ] },
};
async function loadHot(params) { return []; }
''';
      final metadata = parseWidgetMetadata(code);
      expect(metadata.id, 'sample.widget');
      expect(metadata.title, '样例组件');
      expect(metadata.modules.single.functionName, 'loadHot');
      expect(metadata.modules.single.params[1].enumOptions.length, 2);
      expect(metadata.searchModule!.functionName, 'search');
      // 往返序列化
      final restored = WidgetMetadata.fromJson(metadata.toJson());
      expect(restored.modules.single.params.first.name, 'page');
    });

    test('组件条目归一与自定义页面往返', () {
      final items = normalizeWidgetItems([
        {
          'id': '1',
          'type': 'url',
          'title': '可播条目',
          'posterPath': 'https://img.example/p.jpg',
          'link': 'https://cdn.example/v.m3u8',
          'rating': 8.0,
          'releaseDate': '2025-05-01',
        },
        {'id': '2', 'type': 'douban', 'title': '豆瓣条目'},
      ]);
      expect(items.first.playable, isTrue);
      expect(items.first.year, '2025');
      expect(items[1].playable, isFalse);

      const def = CustomPageDef(
        id: 'p1',
        name: '我的页面',
        builtinSourceIds: ['douban_hot_movie'],
        componentModules: ['sample.widget:loadHot'],
      );
      final restored = CustomPageDef.fromJson(def.toJson());
      expect(restored.name, '我的页面');
      expect(restored.componentModules.single, 'sample.widget:loadHot');
    });
  });
}
