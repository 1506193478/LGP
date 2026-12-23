/// E 组单测：预告挑选/Bilibili mock、自适应取色、语言表、
/// 内核参数映射、双指换集、拼音键盘、徽章包导入/匹配。
/// 全部构造数据 + mock HTTP，不用真实账号/Key/地址。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgp/adaptive_color.dart';
import 'package:lgp/badge_pack.dart';
import 'package:lgp/bilibili.dart';
import 'package:lgp/kernel_params.dart';
import 'package:lgp/l10n.dart';
import 'package:lgp/remote_keyboard.dart';
import 'package:lgp/store.dart';
import 'package:lgp/tmdb.dart';
import 'package:lgp/two_finger.dart';

void main() {
  group('TMDB 预告挑选', () {
    test('解析 videos 并挑官方 Trailer，嵌入地址静音自动播放', () {
      final videos = parseTmdbVideos({
        'results': [
          {
            'key': 'teaser1',
            'site': 'YouTube',
            'type': 'Teaser',
            'official': true,
            'iso_639_1': 'zh',
          },
          {
            'key': 'trailer1',
            'site': 'YouTube',
            'type': 'Trailer',
            'official': true,
            'iso_639_1': 'en',
          },
          {
            'key': 'bili1',
            'site': 'Bilibili',
            'type': 'Trailer',
            'official': true,
          },
        ],
      });
      final pick = pickTmdbTrailer(videos);
      expect(pick?.key, 'trailer1');
      expect(pick!.embedUrl, contains('mute=1'));
      expect(pick.embedUrl, contains('autoplay=1'));
    });

    test('无可嵌入站点返回 null（保留海报）', () {
      expect(
        pickTmdbTrailer(const [
          TmdbVideo(key: 'x', site: 'Bilibili', type: 'Trailer'),
        ]),
        isNull,
      );
      expect(parseTmdbVideos(null), isEmpty);
    });

    test('videos 接口 mock：中文无预告时补拉英文', () async {
      final paths = <String>[];
      final client = TmdbClient(
        const TmdbConfig(apiKey: 'test-key'),
        httpClient: MockClient((req) async {
          paths.add('${req.url.path}?${req.url.query}');
          if (req.url.queryParameters['language'] == 'en-US') {
            return http.Response(
              jsonEncode({
                'results': [
                  {
                    'key': 'enTrailer',
                    'site': 'YouTube',
                    'type': 'Trailer',
                    'official': true,
                    'iso_639_1': 'en',
                  },
                ],
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'results': []}), 200);
        }),
      );
      final videos = await client.videos(42, 'movie');
      expect(pickTmdbTrailer(videos)?.key, 'enTrailer');
      expect(paths.length, 2);
    });
  });

  group('Bilibili 预告搜索（mock）', () {
    test('解析+挑选：预告优先，解说排除，标题去高亮标签', () {
      final list = parseBilibiliSearch({
        'data': {
          'result': [
            {'bvid': 'BV1', 'title': '流浪地球<em class="keyword">预告</em>片'},
            {'bvid': 'BV2', 'title': '流浪地球深度解说'},
            {'bvid': 'BV3', 'title': '别的电影预告'},
          ],
        },
      });
      expect(list.first.title, '流浪地球预告片');
      expect(pickBilibiliTrailer('流浪地球', list)?.bvid, 'BV1');
      expect(list.first.embedUrl, contains('player.bilibili.com'));
    });

    test('接口失败返回 null 以便回退 TMDB', () async {
      final client = BilibiliClient(
        httpClient: MockClient((_) async => http.Response('no', 500)),
      );
      expect(await client.searchTrailer('流浪地球'), isNull);
      final badCode = BilibiliClient(
        httpClient: MockClient(
          (_) async => http.Response(jsonEncode({'code': -412}), 200),
        ),
      );
      expect(await badCode.searchTrailer('流浪地球'), isNull);
    });

    test('请求带片名+预告关键词与 Referer', () async {
      Uri? seen;
      Map<String, String>? headers;
      final client = BilibiliClient(
        httpClient: MockClient((req) async {
          seen = req.url;
          headers = req.headers;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'code': 0,
                'data': {
                  'result': [
                    {'bvid': 'BV9', 'title': '测试片 正式预告'},
                  ],
                },
              }),
            ),
            200,
          );
        }),
      );
      final trailer = await client.searchTrailer('测试片');
      expect(trailer?.bvid, 'BV9');
      expect(seen?.queryParameters['keyword'], '测试片 预告');
      expect(headers?.values.join(' '), contains('bilibili.com'));
    });
  });

  group('自适应颜色取色', () {
    Uint8List rgba(List<(int, int, int)> pixels, int w, int h) {
      final data = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        final (r, g, b) = pixels[i % pixels.length];
        data[i * 4] = r;
        data[i * 4 + 1] = g;
        data[i * 4 + 2] = b;
        data[i * 4 + 3] = 255;
      }
      return data;
    }

    test('主导色胜出，黑白灰被跳过', () {
      // 3/4 红、1/4 黑边
      final data = rgba(
        [(200, 40, 40), (200, 40, 40), (200, 40, 40), (0, 0, 0)],
        8,
        8,
      );
      final dominant = dominantColorFromRgba(data, 8, 8, step: 1);
      expect(dominant, isNotNull);
      expect((dominant! >> 16) & 0xFF, greaterThan(150));
      expect((dominant >> 8) & 0xFF, lessThan(90));
    });

    test('全灰/全黑返回 null（保留用户强调色）', () {
      expect(
        dominantColorFromRgba(rgba([(128, 128, 128)], 4, 4), 4, 4, step: 1),
        isNull,
      );
      expect(
        dominantColorFromRgba(rgba([(0, 0, 0)], 4, 4), 4, 4, step: 1),
        isNull,
      );
    });

    test('强调色钳制饱和度与亮度', () {
      final accent = accentFromDominant(0xFFC82828);
      final r = (accent >> 16) & 0xFF;
      final g = (accent >> 8) & 0xFF;
      expect(r, greaterThan(g));
      expect(r, inInclusiveRange(90, 255));
    });
  });

  group('语言文案表', () {
    test('三语主要文案不同且齐全', () {
      for (final key in ['home', 'settings', 'favorites', 'search']) {
        final zh = AppStrings.of('zh-CN').t(key);
        final tw = AppStrings.of('zh-TW').t(key);
        final en = AppStrings.of('en').t(key);
        expect(zh, isNotEmpty);
        expect(tw, isNotEmpty);
        expect(en, isNotEmpty);
      }
      expect(AppStrings.of('en').t('home'), 'Home');
      expect(AppStrings.of('zh-TW').t('settings'), '設定');
      expect(AppStrings.of('xx').t('home'), '首页'); // 未知语言回退简中
    });
  });

  group('内核参数映射', () {
    test('中文选项解析为 MPV 属性', () {
      final params = parseKernelParams({
        'buffer': '30 秒',
        'diskCache': '256 MB',
        'renderer': 'CPU',
        'log': '开',
      });
      expect(params.bufferSeconds, 30);
      expect(params.diskCacheBytes, 256 * 1024 * 1024);
      expect(params.hardwareAcceleration, isFalse);
      expect(params.logEnabled, isTrue);
      final props = params.mpvProperties(cacheDir: '/tmp/cache');
      expect(props['cache-secs'], '30');
      expect(props['cache-on-disk'], 'yes');
      expect(props['cache-dir'], '/tmp/cache');
      expect(params.mpvBufferSizeBytes, greaterThan(32 * 1024 * 1024));
    });

    test('自动/关的默认值', () {
      final params = parseKernelParams({
        'buffer': '自动',
        'diskCache': '关',
        'renderer': '自动',
        'log': '关',
      });
      expect(params.bufferSeconds, isNull);
      expect(params.diskCacheOn, isFalse);
      expect(params.mpvProperties()['cache-on-disk'], 'no');
      expect(params.mpvBufferSizeBytes, 32 * 1024 * 1024);
    });

    test('从设置按内核读取', () {
      final settings = AppSettings();
      settings.kernelSettings['mpv'] = {'buffer': '5 秒', 'log': '开'};
      final params = kernelParamsFor(settings, PlayerEngineId.mpv);
      expect(params.bufferSeconds, 5);
      expect(params.logEnabled, isTrue);
      expect(
        kernelParamsFor(settings, PlayerEngineId.avplayer).bufferSeconds,
        isNull,
      );
    });
  });

  group('双指滑动换集', () {
    test('双指上滑下一集、下滑上一集，只触发一次', () {
      final d = TwoFingerSwipeDetector();
      d.pointerDown(1, 300);
      d.pointerDown(2, 320);
      expect(d.pointerMove(1, 260), isNull);
      expect(d.pointerMove(2, 200), TwoFingerSwipe.next);
      expect(d.pointerMove(2, 180), isNull); // 不连跳
      d.pointerUp(1);
      d.pointerUp(2);
      d.pointerDown(1, 200);
      d.pointerDown(2, 220);
      d.pointerMove(1, 300);
      expect(d.pointerMove(2, 340), TwoFingerSwipe.previous);
    });

    test('单指滑动不触发', () {
      final d = TwoFingerSwipeDetector();
      d.pointerDown(1, 300);
      expect(d.pointerMove(1, 100), isNull);
    });
  });

  group('遥控器键盘拼音', () {
    test('全拼/首字母匹配标题', () {
      final table = PinyinTable.instance;
      expect(table.fullPinyin('流浪'), 'liulang');
      expect(table.initials('流浪地球'), 'lldq');
      expect(table.titleMatches('流浪地球', 'liulang'), isTrue);
      expect(table.titleMatches('流浪地球', 'lldq'), isTrue);
      expect(table.titleMatches('流浪地球', '流浪'), isTrue);
      expect(table.titleMatches('流浪地球', 'abc'), isFalse);
    });

    test('同音字候选与九宫格', () {
      final table = PinyinTable.instance;
      expect(table.candidatesFor('liu'), contains('流'));
      expect(t9Syllables('548'), contains('liu'));
      expect(t9Candidates('548'), contains('流'));
      expect(t9Syllables(''), isEmpty);
    });
  });

  group('媒体徽章包', () {
    test('徽章文本拆词与归一', () {
      expect(
        splitBadgeText('WEB-DL 4K · Dolby Vision · 5.1'),
        containsAll(['WEB-DL', '4K', 'Dolby Vision', '5.1']),
      );
      expect(normalizeBadgeToken('Dolby Vision'), 'dolbyvision');
      expect(normalizeBadgeToken('dolby-vision'), 'dolbyvision');
      expect(normalizeBadgeToken('WEB-DL'), 'webdl');
    });

    test('zip 导入离线缓存、匹配、删除', () async {
      final tmp = await Directory.systemTemp.createTemp('badge_test');
      addTearDown(() => tmp.delete(recursive: true));
      BadgePackStore.instance.debugBaseDir = tmp;
      addTearDown(() => BadgePackStore.instance.debugBaseDir = null);

      final archive = Archive()
        ..addFile(ArchiveFile('4K.png', 3, [1, 2, 3]))
        ..addFile(ArchiveFile('icons/Dolby Vision.png', 3, [4, 5, 6]))
        ..addFile(ArchiveFile('readme.txt', 2, [7, 8]));
      final zipBytes = ZipEncoder().encode(archive);
      final pack = await BadgePackStore.instance.importZipBytes(
        zipBytes,
        fallbackName: '测试包',
      );
      expect(pack.iconCount, 2);
      expect(pack.icons.containsKey('4k'), isTrue);
      expect(pack.icons.containsKey('dolbyvision'), isTrue);
      expect(await File(pack.icons['4k']!).exists(), isTrue);
      expect(await BadgePackStore.instance.cacheSize(), greaterThan(0));

      await BadgePackStore.instance.delete(pack);
      expect(BadgePackStore.instance.byId(pack.id), isNull);
    });

    test('空包导入报错说明原因', () async {
      final tmp = await Directory.systemTemp.createTemp('badge_test2');
      addTearDown(() => tmp.delete(recursive: true));
      BadgePackStore.instance.debugBaseDir = tmp;
      addTearDown(() => BadgePackStore.instance.debugBaseDir = null);
      final archive = Archive()..addFile(ArchiveFile('a.txt', 1, [1]));
      expect(
        () => BadgePackStore.instance.importZipBytes(
          ZipEncoder().encode(archive),
          fallbackName: '空包',
        ),
        throwsFormatException,
      );
    });

    test('地址导入记住来源可更新（mock）', () async {
      final tmp = await Directory.systemTemp.createTemp('badge_test3');
      addTearDown(() => tmp.delete(recursive: true));
      BadgePackStore.instance.debugBaseDir = tmp;
      addTearDown(() => BadgePackStore.instance.debugBaseDir = null);
      List<int> makeZip(String icon) =>
          ZipEncoder().encode(Archive()..addFile(ArchiveFile(icon, 2, [1, 2])));
      var version = 1;
      final mock = MockClient((_) async {
        return http.Response.bytes(
          makeZip(version == 1 ? '4K.png' : '8K.png'),
          200,
        );
      });
      final pack = await BadgePackStore.instance.importUrl(
        'https://example.invalid/pack.zip',
        httpClient: mock,
      );
      expect(pack.icons.containsKey('4k'), isTrue);
      version = 2;
      final updated = await BadgePackStore.instance.update(
        pack,
        httpClient: mock,
      );
      expect(updated.id, pack.id);
      expect(updated.icons.containsKey('8k'), isTrue);
    });
  });
}
