import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgp/emby.dart';
import 'package:lgp/play_request.dart';
import 'package:lgp/store.dart';

http.Response jsonResp(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

EmbyClient makeClient(
  MockClientHandler handler, {
  EmbyAddress address = const EmbyAddress(host: 'emby.example.com'),
  EmbyCredentials credentials = const EmbyCredentials(
    username: 'clara',
    password: 'secret-pw',
    accessToken: 'token-123',
    userId: 'user-1',
  ),
  String? apiPrefix = '',
  Future<void> Function(EmbyCredentials)? onCredentialsChanged,
}) => EmbyClient(
  address: address,
  deviceId: 'device-1',
  credentials: credentials,
  apiPrefix: apiPrefix,
  httpClient: MockClient(handler),
  onCredentialsChanged: onCredentialsChanged,
);

void main() {
  group('地址拼装（反代拼法）', () {
    test('代理地址 + 路径 /原域名 + HTTPS + 端口空', () {
      final a = EmbyAddress.parse(
        'proxy.example.com',
        path: '/emby.example.com',
        https: true,
      );
      expect(a.baseUrl, 'https://proxy.example.com/emby.example.com');
      expect(a.port, isNull);
    });

    test('粘贴完整地址拆解，/emby 前缀不算反代路径', () {
      final a = EmbyAddress.parse('https://emby.example.com:8920/emby');
      expect(a.host, 'emby.example.com');
      expect(a.port, 8920);
      expect(a.path, '');
      expect(a.baseUrl, 'https://emby.example.com:8920');
    });

    test('直连主机+端口', () {
      final a = EmbyAddress.parse('192.168.1.10', https: false, port: 8096);
      expect(a.baseUrl, 'http://192.168.1.10:8096');
    });
  });

  group('连通探测与相对地址解析', () {
    test('根路径 404 时自动探测 /emby 前缀', () async {
      final paths = <String>[];
      final client = makeClient(
        (req) async {
          paths.add(req.url.path);
          if (req.url.path == '/System/Info/Public') {
            return http.Response('<html>not emby</html>', 404);
          }
          return jsonResp({
            'ServerName': '家里 Emby',
            'Version': '4.8.0',
            'Id': 'srv1',
          });
        },
        apiPrefix: null,
        credentials: const EmbyCredentials(),
      );
      final info = await client.testConnection();
      expect(info.serverName, '家里 Emby');
      expect(client.apiPrefix, '/emby');
      expect(paths, ['/System/Info/Public', '/emby/System/Info/Public']);
    });

    test('反代下服务器相对地址挂回反代路径并补 api_key', () {
      final client = makeClient(
        (req) async => jsonResp({}),
        address: const EmbyAddress(
          host: 'proxy.example.com',
          path: '/emby.example.com',
        ),
        apiPrefix: '/emby',
      );
      final url = client.resolveServerUrl(
        '/emby/Videos/item1/stream.mkv?Static=true',
      );
      expect(
        url,
        'https://proxy.example.com/emby.example.com/emby/Videos/item1/stream.mkv?Static=true&api_key=token-123',
      );
    });
  });

  group('登录与 Quick Connect', () {
    test('AuthenticateByName 带身份头，凭据回调保存', () async {
      EmbyCredentials? saved;
      late http.Request seen;
      final client = makeClient(
        (req) async {
          seen = req;
          return jsonResp({
            'AccessToken': 'new-token',
            'ServerId': 'srv1',
            'User': {'Id': 'user-9', 'Name': 'clara'},
          });
        },
        credentials: const EmbyCredentials(),
        onCredentialsChanged: (c) async => saved = c,
      );
      final cred = await client.login('clara', 'secret-pw');
      expect(seen.url.path, '/Users/AuthenticateByName');
      expect(
        seen.headers['x-emby-authorization'],
        contains('DeviceId="device-1"'),
      );
      expect(jsonDecode(seen.body), {'Username': 'clara', 'Pw': 'secret-pw'});
      expect(cred.accessToken, 'new-token');
      expect(cred.userId, 'user-9');
      expect(saved?.password, 'secret-pw');
    });

    test('401 给人话提示', () async {
      final client = makeClient(
        (req) async => http.Response('unauthorized', 401),
        credentials: const EmbyCredentials(),
      );
      expect(
        () => client.login('clara', 'wrong'),
        throwsA(
          isA<EmbyException>().having(
            (e) => e.kind,
            'kind',
            EmbyErrorKind.unauthorized,
          ),
        ),
      );
    });

    test('Quick Connect 发起→确认→换会话', () async {
      final calls = <String>[];
      final client = makeClient((req) async {
        calls.add(req.url.path);
        return switch (req.url.path) {
          '/QuickConnect/Initiate' => jsonResp({
            'Code': '123456',
            'Secret': 'qc-secret',
          }),
          '/QuickConnect/Connect' => jsonResp({'Authenticated': true}),
          '/Users/AuthenticateWithQuickConnect' => jsonResp({
            'AccessToken': 'qc-token',
            'User': {'Id': 'user-2', 'Name': 'clara'},
          }),
          _ => http.Response('nf', 404),
        };
      }, credentials: const EmbyCredentials());
      final session = await client.quickConnectInitiate();
      expect(session.code, '123456');
      expect(await client.quickConnectPoll(session.secret), isTrue);
      expect(client.credentials.accessToken, 'qc-token');
      expect(calls.length, 3);
    });

    test('Quick Connect 未开启明确提示', () async {
      final client = makeClient(
        (req) async => http.Response('nf', 404),
        credentials: const EmbyCredentials(),
      );
      expect(
        () => client.quickConnectInitiate(),
        throwsA(
          isA<EmbyException>().having(
            (e) => e.kind,
            'kind',
            EmbyErrorKind.quickConnectDisabled,
          ),
        ),
      );
    });

    test('token 过期 401 自动用存的密码重登重试', () async {
      var viewsCalls = 0;
      final client = makeClient((req) async {
        if (req.url.path == '/Users/AuthenticateByName') {
          return jsonResp({
            'AccessToken': 'fresh-token',
            'User': {'Id': 'user-1', 'Name': 'clara'},
          });
        }
        viewsCalls++;
        if (viewsCalls == 1) return http.Response('expired', 401);
        expect(req.headers['x-emby-token'], 'fresh-token');
        return jsonResp({'Items': []});
      });
      expect(await client.views(), isEmpty);
      expect(viewsCalls, 2);
    });
  });

  group('媒体库与条目解析', () {
    test('Views 分类：电台靠名称检索，无此类不出现', () async {
      final client = makeClient(
        (req) async => jsonResp({
          'Items': [
            {'Id': 'v1', 'Name': '电影', 'CollectionType': 'movies'},
            {'Id': 'v2', 'Name': '剧集', 'CollectionType': 'tvshows'},
            {'Id': 'v3', 'Name': '直播', 'CollectionType': 'livetv'},
            {'Id': 'v4', 'Name': '音乐', 'CollectionType': 'music'},
            {'Id': 'v5', 'Name': '有声书', 'CollectionType': 'audiobooks'},
            {'Id': 'v6', 'Name': '广播电台', 'CollectionType': 'livetv'},
          ],
        }),
      );
      final views = await client.views();
      expect(views.map((v) => v.kind), [
        EmbyLibraryKind.movies,
        EmbyLibraryKind.tvshows,
        EmbyLibraryKind.livetv,
        EmbyLibraryKind.music,
        EmbyLibraryKind.audiobooks,
        EmbyLibraryKind.radio,
      ]);
    });

    test('条目解析：评分/进度/收藏/季集', () {
      final item = EmbyItem.fromJson({
        'Id': 'ep1',
        'Name': '第一集',
        'Type': 'Episode',
        'SeriesName': '某剧',
        'ParentIndexNumber': 2,
        'IndexNumber': 3,
        'ProductionYear': 2026,
        'CommunityRating': 8.64,
        'RunTimeTicks': 27000000000,
        'UserData': {
          'IsFavorite': true,
          'Played': false,
          'PlaybackPositionTicks': 13500000000,
        },
      });
      expect(item.episodeLabel, 'S2 E3');
      expect(item.progress, 0.5);
      expect(item.isFavorite, isTrue);
      expect(item.metaLine, contains('★ 8.6'));
    });

    test('收藏/已看同步方法与路径', () async {
      final calls = <String>[];
      final client = makeClient((req) async {
        calls.add('${req.method} ${req.url.path}');
        return http.Response('', 204);
      });
      await client.setFavorite('item1', true);
      await client.setFavorite('item1', false);
      await client.setPlayed('item1', true);
      expect(calls, [
        'POST /Users/user-1/FavoriteItems/item1',
        'DELETE /Users/user-1/FavoriteItems/item1',
        'POST /Users/user-1/PlayedItems/item1',
      ]);
    });

    test('媒体徽章：4K 杜比视界 Atmos 7.1 WEB-DL', () {
      final source = EmbyMediaSource.fromJson({
        'Id': 'ms1',
        'Name': 'Movie.WEB-DL',
        'Container': 'mkv',
        'MediaStreams': [
          {
            'Index': 0,
            'Type': 'Video',
            'Codec': 'hevc',
            'Width': 3840,
            'Height': 2160,
            'VideoRange': 'DolbyVision',
          },
          {
            'Index': 1,
            'Type': 'Audio',
            'Codec': 'eac3',
            'Channels': 8,
            'IsDefault': true,
            'DisplayTitle': 'Dolby Atmos',
          },
        ],
      });
      expect(source.badges, [
        'WEB-DL',
        '4K',
        'Dolby Vision',
        'Dolby Atmos',
        '7.1',
      ]);
    });
  });

  group('播放协商', () {
    Map<String, dynamic> playbackInfo({
      String directStreamUrl = '',
      bool directPlay = true,
      String transcodingUrl = '',
    }) => {
      'PlaySessionId': 'session-1',
      'MediaSources': [
        {
          'Id': 'ms1',
          'Container': 'mkv',
          'SupportsDirectPlay': directPlay,
          'SupportsDirectStream': true,
          'SupportsTranscoding': transcodingUrl.isNotEmpty,
          'DirectStreamUrl': directStreamUrl,
          'TranscodingUrl': transcodingUrl,
          'MediaStreams': [
            {
              'Index': 0,
              'Type': 'Video',
              'Codec': 'hevc',
              'Width': 1920,
              'Height': 1080,
            },
            {
              'Index': 2,
              'Type': 'Subtitle',
              'Codec': 'srt',
              'Language': 'eng',
              'IsExternal': true,
              'DeliveryUrl': '/Videos/item1/ms1/Subtitles/2/Stream.srt',
            },
            {
              'Index': 3,
              'Type': 'Subtitle',
              'Codec': 'ass',
              'Language': 'chs',
              'DisplayTitle': '简体中文',
              'IsExternal': true,
              'DeliveryUrl': '/Videos/item1/ms1/Subtitles/3/Stream.ass',
            },
          ],
        },
      ],
    };

    final item = EmbyItem.fromJson({
      'Id': 'item1',
      'Name': '某电影',
      'Type': 'Movie',
    });

    test('优先服务器 DirectStreamUrl，转码作兜底，带 token 头与优先字幕', () async {
      late Map<String, dynamic> sentBody;
      final client = makeClient((req) async {
        sentBody = (jsonDecode(req.body) as Map).cast<String, dynamic>();
        return jsonResp(
          playbackInfo(
            directStreamUrl: '/Videos/item1/stream.mkv?MediaSourceId=ms1&PlaySessionId=session-1',
            transcodingUrl: '/Videos/item1/master.m3u8?PlaySessionId=session-1',
          ),
        );
      });
      final playback = await client.negotiatePlayback(
        item,
        sourceId: 'src1',
        preferredSubtitle: 'zh-Hans',
        startPosition: const Duration(minutes: 10),
      );
      expect(playback.playMethod, 'DirectPlay');
      expect(playback.request.url, contains('/Videos/item1/stream.mkv'));
      expect(playback.request.url, contains('api_key=token-123'));
      expect(playback.request.headers['X-Emby-Token'], 'token-123');
      expect(playback.request.startPosition, const Duration(minutes: 10));
      expect(playback.transcodeRequest?.url, contains('master.m3u8'));
      expect(playback.request.subtitleUrls.single, contains('Stream.ass'));
      expect(sentBody['EnableDirectPlay'], isTrue);
      expect(sentBody['StartTimeTicks'], 6000000000);
      expect(playback.playSessionId, 'session-1');
    });

    test('无 DirectStreamUrl 时 Static 直链带会话 id', () async {
      final client = makeClient((req) async => jsonResp(playbackInfo()));
      final playback = await client.negotiatePlayback(item, sourceId: 'src1');
      expect(playback.request.url, contains('/Videos/item1/stream.mkv'));
      expect(playback.request.url, contains('Static=true'));
      expect(playback.request.url, contains('MediaSourceId=ms1'));
      expect(playback.request.url, contains('PlaySessionId=session-1'));
      expect(playback.transcodeRequest, isNull);
    });

    test('不支持直链时用转码地址', () async {
      // 协商结果只有转码：supportsDirectPlay/Stream 均为 false。
      final client2 = makeClient((req) async {
        final info = playbackInfo(
          directPlay: false,
          transcodingUrl: '/Videos/item1/master.m3u8?PlaySessionId=session-1',
        );
        ((info['MediaSources'] as List).first as Map)['SupportsDirectStream'] =
            false;
        return jsonResp(info);
      });
      final playback = await client2.negotiatePlayback(item, sourceId: 'src1');
      expect(playback.playMethod, 'Transcode');
      expect(playback.request.url, contains('master.m3u8'));
    });
  });

  group('进度上报', () {
    test('Playing/Progress/Stopped 带 ticks 与会话', () async {
      final calls = <(String, Map<String, dynamic>)>[];
      final client = makeClient((req) async {
        calls.add((
          req.url.path,
          (jsonDecode(req.body) as Map).cast<String, dynamic>(),
        ));
        return http.Response('', 204);
      });
      final playback = EmbyPlayback(
        request: PlayRequest(
          url: 'https://emby.example.com/Videos/item1/stream.mkv',
          title: '某电影',
          sourceId: 'src1',
          vodId: 'item1',
        ),
        itemId: 'item1',
        mediaSourceId: 'ms1',
        playSessionId: 'session-1',
        playMethod: 'DirectPlay',
      );
      await client.reportPlaying(
        playback,
        position: const Duration(seconds: 90),
        isPaused: false,
      );
      await client.reportProgress(
        playback,
        position: const Duration(seconds: 120),
        isPaused: true,
        eventName: 'pause',
      );
      await client.reportStopped(
        playback,
        position: const Duration(seconds: 121),
      );
      expect(calls.map((c) => c.$1), [
        '/Sessions/Playing',
        '/Sessions/Playing/Progress',
        '/Sessions/Playing/Stopped',
      ]);
      expect(calls[0].$2['PositionTicks'], 900000000);
      expect(calls[0].$2['PlayMethod'], 'DirectPlay');
      expect(calls[1].$2['EventName'], 'pause');
      expect(calls[1].$2['IsPaused'], isTrue);
      expect(calls[2].$2['PlaySessionId'], 'session-1');
    });
  });

  group('错误映射', () {
    test('证书/超时/连不上分别人话', () {
      expect(
        mapHttpError(HandshakeException('bad cert')).kind,
        EmbyErrorKind.certificate,
      );
      expect(mapHttpError(TimeoutException('t')).kind, EmbyErrorKind.timeout);
      expect(
        mapHttpError(const SocketException('refused')).kind,
        EmbyErrorKind.unreachable,
      );
      expect(statusError(403, '').kind, EmbyErrorKind.forbidden);
      expect(statusError(500, '').kind, EmbyErrorKind.server);
    });
  });

  group('store 凭据落盘安全', () {
    test('密码/token 只进安全存储，不进 sources.json；删除清理', () async {
      final dir = await Directory.systemTemp.createTemp('emby_store_test');
      addTearDown(() => dir.delete(recursive: true));
      final secrets = MemorySecretStore();
      final store = AppStore(baseDir: dir, secretStore: secrets);
      final client = makeClient((req) async {
        return switch (req.url.path) {
          '/System/Info' => jsonResp({
            'ServerName': '家里 Emby',
            'Version': '4.8.0',
            'Id': 'srv1',
          }),
          '/Users/user-1/Views' => jsonResp({
            'Items': [
              {'Id': 'v1', 'Name': '电影', 'CollectionType': 'movies'},
            ],
          }),
          '/Users/user-1/Items' => jsonResp({
            'Items': [],
            'TotalRecordCount': 42,
          }),
          _ => http.Response('nf', 404),
        };
      });
      final source = await store.saveEmbySource(
        name: '',
        client: client,
        allowSelfSigned: false,
      );
      expect(source.name, '家里 Emby');
      expect(source.categoryCount, 1);
      expect(source.itemCount, 42);
      final sourcesJson = await File('${dir.path}/sources.json').readAsString();
      expect(sourcesJson.contains('secret-pw'), isFalse);
      expect(sourcesJson.contains('token-123'), isFalse);
      expect(secrets.data['emby_${source.id}'], contains('token-123'));
      expect(store.embyClientFor(source.id)?.hasSession, isTrue);

      await store.deleteSource(source.id);
      expect(secrets.data.containsKey('emby_${source.id}'), isFalse);
      expect(store.embyClientFor(source.id), isNull);
    });
  });
}
