/// C 组单测：HTML/window.fm 协议、本地导入识别/ZIP 安全、FTP 解析与
/// 假服务器全链路（登录/LIST/MLSD/RETR/代理 Range）。全部假数据。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgp/ftp.dart';
import 'package:lgp/html_source.dart';
import 'package:lgp/local_import.dart';
import 'package:lgp/parsers.dart';
import 'package:path/path.dart' as p;

void main() {
  group('window.fm 协议', () {
    test('字符串直链与 JSON 字符串', () {
      expect(
        parseFmPayload('https://cdn.example.com/a/b.m3u8?token=1').single.url,
        'https://cdn.example.com/a/b.m3u8?token=1',
      );
      final fromJson = parseFmPayload(
        '{"url":"https://cdn.example.com/v.mp4","title":"正片"}',
      );
      expect(fromJson.single.title, '正片');
      expect(fromJson.single.from, 'window.fm');
    });

    test('对象形态：playUrl/headers/referer 归一为 PlayRequest', () {
      final streams = parseFmPayload({
        'playUrl': 'https://cdn.example.com/ep1.m3u8',
        'name': '第1集',
        'headers': {'Cookie': 'sid=abc'},
        'referer': 'https://site.example.com/play/1',
      }, pageUrl: 'https://site.example.com/play/1');
      final req = streams.single.toPlayRequest(sourceId: 's1');
      expect(req.url, 'https://cdn.example.com/ep1.m3u8');
      expect(req.title, '第1集');
      expect(req.headers['Cookie'], 'sid=abc');
      expect(req.headers['Referer'], 'https://site.example.com/play/1');
      expect(req.needsParse, isFalse);
    });

    test('选集数组与嵌套 list', () {
      final streams = parseFmPayload({
        'title': '某剧',
        'list': [
          {'name': '第1集', 'url': 'https://cdn.example.com/1.m3u8'},
          'https://cdn.example.com/2.mp4',
          {'name': '网页集', 'url': 'https://site.example.com/watch/3'},
        ],
      });
      expect(streams.length, 2);
      expect(streams.first.title, '第1集');
    });

    test('非媒体直链不收，埋在文本里的直链能抽', () {
      expect(parseFmPayload('https://site.example.com/watch/1'), isEmpty);
      final embedded = parseFmPayload(
        r'{"data":"https:\/\/cdn.example.com\/x.m3u8?a=1&amp;b=2"}',
      );
      // data 是字符串且非直链时走文本抽取。
      expect(embedded.single.url, 'https://cdn.example.com/x.m3u8?a=1&b=2');
    });

    test('嗅探去重保留信息更全的一条', () {
      final deduped = dedupeSniffed(const [
        SniffedStream(url: 'https://cdn.example.com/a.m3u8'),
        SniffedStream(url: 'https://cdn.example.com/a.m3u8', title: '正片'),
      ]);
      expect(deduped.single.title, '正片');
    });

    test('extractMediaUrls 处理转义与尾标点', () {
      final urls = extractMediaUrls(
        r'src="https:\/\/cdn.example.com\/a.mp4", other https://cdn.example.com/b.m3u8?x=1.',
      );
      expect(urls, [
        'https://cdn.example.com/a.mp4',
        'https://cdn.example.com/b.m3u8?x=1',
      ]);
    });

    test('桥脚本包含 window.fm 与嗅探 hook', () {
      expect(fmBridgeScript, contains('window.fm'));
      expect(fmBridgeScript, contains('messageHandlers'));
      expect(fmBridgeScript, contains('XMLHttpRequest'));
      expect(fmBridgeScript, contains('PerformanceObserver'));
    });
  });

  group('本地导入识别', () {
    test('扩展名+内容路由', () {
      expect(classifyLocalFile('a.py'), LocalFileKind.codePy);
      expect(classifyLocalFile('a.php'), LocalFileKind.codePhp);
      expect(classifyLocalFile('a.js'), LocalFileKind.codeJs);
      expect(classifyLocalFile('lib.db'), LocalFileKind.dbLibrary);
      expect(classifyLocalFile('page.html'), LocalFileKind.htmlPage);
      expect(classifyLocalFile('pack.zip'), LocalFileKind.zipPackage);
      expect(classifyLocalFile('movie.mkv'), LocalFileKind.video);
      expect(classifyLocalFile('sub.srt'), LocalFileKind.subtitle);
      expect(
        classifyLocalFile('cfg.json', sample: '{"sites":[{"key":"a"}]}'),
        LocalFileKind.tvboxConfig,
      );
      expect(
        classifyLocalFile('cfg.json', sample: '{"name":"x"}'),
        LocalFileKind.jsonConfig,
      );
      expect(
        classifyLocalFile('live.txt', sample: '央视,#genre#\nCCTV1,http://x/1'),
        LocalFileKind.liveList,
      );
      expect(
        classifyLocalFile(
          'live.m3u',
          sample: '#EXTM3U\n#EXTINF:-1,A\nhttp://x',
        ),
        LocalFileKind.liveList,
      );
      expect(classifyLocalFile('readme.md'), LocalFileKind.unknown);
    });

    test('文件夹递归扫描跳过隐藏目录', () async {
      final dir = await Directory.systemTemp.createTemp('scan_test');
      addTearDown(() => dir.delete(recursive: true));
      await File(p.join(dir.path, '剧集 S01E01.mkv')).writeAsBytes([1]);
      await File(p.join(dir.path, '剧集 S01E01.srt')).writeAsString('x');
      final sub = Directory(p.join(dir.path, 'sub'))..createSync();
      await File(p.join(sub.path, 'src.py')).writeAsString('x');
      final hidden = Directory(p.join(dir.path, '.hidden'))..createSync();
      await File(p.join(hidden.path, 'secret.mkv')).writeAsBytes([1]);
      final entries = await scanFolder(dir.path);
      expect(entries.length, 3);
      final video = entries.firstWhere((e) => e.isPlayable);
      final subs = matchLocalSubtitles(video, entries);
      expect(subs.single.name, '剧集 S01E01.srt');
      final req = video.toPlayRequest(sourceId: 's', siblings: entries);
      expect(req.subtitleUrls.single, endsWith('.srt'));
    });
  });

  group('ZIP 安全与包识别', () {
    test('zip slip 路径被拒绝', () {
      expect(
        () => safeZipEntryPath('/tmp/dest', '../evil.txt'),
        throwsA(isA<ZipSlipException>()),
      );
      expect(
        () => safeZipEntryPath('/tmp/dest', '/etc/passwd'),
        throwsA(isA<ZipSlipException>()),
      );
      expect(
        () => safeZipEntryPath('/tmp/dest', r'..\..\evil.txt'),
        throwsA(isA<ZipSlipException>()),
      );
      expect(safeZipEntryPath('/tmp/dest', 'a/b.txt'), '/tmp/dest/a/b.txt');
    });

    test('包类型识别', () {
      expect(
        classifyZipPackage(['package.json', 'index.js', 'rules/a.js']),
        ZipPackageKind.drpyNode,
      );
      expect(
        classifyZipPackage(['index.php', 'lib/util.php']),
        ZipPackageKind.php,
      );
      expect(classifyZipPackage(['a.py']), ZipPackageKind.mixed);
      expect(classifyZipPackage(['readme.txt']), ZipPackageKind.unknown);
    });

    test('解压 TVBox 包并识别站点；恶意包整包拒绝', () async {
      final dir = await Directory.systemTemp.createTemp('zip_test');
      addTearDown(() => dir.delete(recursive: true));

      ArchiveFile file(String name, String content) =>
          ArchiveFile.bytes(name, utf8.encode(content));

      final archive = Archive()
        ..addFile(
          file(
            'config.json',
            '{"sites":[{"key":"a","name":"站A","api":"https://x/api","type":1}]}',
          ),
        )
        ..addFile(file('movie.mp4', 'fake'));
      final zipPath = p.join(dir.path, 'pack.zip');
      await File(zipPath).writeAsBytes(ZipEncoder().encode(archive));
      final inventory = await extractZipPackage(
        zipPath,
        p.join(dir.path, 'out'),
      );
      expect(inventory.kind, ZipPackageKind.tvbox);
      expect(inventory.siteCount, 1);
      expect(inventory.entries.length, 2);

      final evil = Archive()..addFile(file('../evil.txt', 'x'));
      final evilPath = p.join(dir.path, 'evil.zip');
      await File(evilPath).writeAsBytes(ZipEncoder().encode(evil));
      await expectLater(
        extractZipPackage(evilPath, p.join(dir.path, 'evil_out')),
        throwsA(isA<ZipSlipException>()),
      );
      expect(await File(p.join(dir.path, 'evil.txt')).exists(), isFalse);
    });
  });

  group('FTP 解析', () {
    test('PASV/EPSV 应答', () {
      expect(
        parsePasvReply('227 Entering Passive Mode (192,168,1,2,19,136).'),
        ('192.168.1.2', 19 * 256 + 136),
      );
      expect(
        parseEpsvReply('229 Entering Extended Passive Mode (|||6446|)'),
        6446,
      );
      expect(parsePasvReply('227 nope'), isNull);
    });

    test('多行应答完整性', () {
      expect(ftpReplyState(['220-Welcome']).$1, isFalse);
      expect(ftpReplyState(['220-Welcome', 'more', '220 Ready']), (true, 220));
      expect(ftpReplyState(['230 Logged in']), (true, 230));
    });

    test('MLSD 行解析', () {
      final file = parseMlsdLine(
        'type=file;size=12345;modify=20240101120000; 某剧 S01E01.mkv',
        '/影视/',
      );
      expect(file!.isDirectory, isFalse);
      expect(file.size, 12345);
      expect(file.path, '/影视/某剧 S01E01.mkv');
      expect(file.parsed.episode, 1);
      final dirEntry = parseMlsdLine(
        'type=dir;modify=20240101120000; 子目录',
        '/',
      );
      expect(dirEntry!.isDirectory, isTrue);
      expect(dirEntry.path, '/子目录/');
      expect(parseMlsdLine('type=cdir;modify=20240101120000; .', '/'), isNull);
    });

    test('LIST Unix 与 Windows 行解析', () {
      final unix = parseListLine(
        '-rw-r--r-- 1 user group 1048576 Jan 02 2024 Movie.2024.1080p.mkv',
        '/movies/',
      );
      expect(unix!.size, 1048576);
      expect(unix.path, '/movies/Movie.2024.1080p.mkv');
      final unixDir = parseListLine(
        'drwxr-xr-x 2 user group 4096 Feb 03 12:30 剧集',
        '/',
      );
      expect(unixDir!.isDirectory, isTrue);
      final win = parseListLine('01-02-24  03:04PM <DIR>          Shows', '/');
      expect(win!.isDirectory, isTrue);
      expect(win.name, 'Shows');
      final winFile = parseListLine(
        '01-02-24  03:04PM            999 ep1.mp4',
        '/',
      );
      expect(winFile!.size, 999);
      expect(parseListLine('total 42', '/'), isNull);
    });

    test('地址解析与智能识别 ftp', () {
      final addr = FtpAddress.parse('ftp://nas.local:2121/影视');
      expect(addr.host, 'nas.local');
      expect(addr.port, 2121);
      expect(addr.path, '/影视/');
      expect(detectSmartInput('ftp://nas.local/').kind, SmartKind.ftpServer);
    });
  });

  group('FTP 假服务器全链路', () {
    late _FakeFtpServer server;
    late FtpClient client;

    setUp(() async {
      server = _FakeFtpServer();
      await server.start();
      client = FtpClient(
        address: FtpAddress(host: '127.0.0.1', port: server.port, path: '/'),
        credentials: const FtpCredentials(username: 'u', password: 'p'),
      );
    });

    tearDown(() async {
      await client.close();
      await server.stop();
    });

    test('登录 + MLSD 列表 + 搜索', () async {
      final count = await client.testConnection();
      expect(count, 3);
      expect(client.supportsMlsd, isTrue);
      final entries = await client.list('/');
      expect(entries.where((e) => e.isDirectory).length, 1);
      final results = await client.search('S01E01');
      expect(results.map((e) => e.name), contains(contains('S01E01')));
    });

    test('RETR 全量与 REST 偏移', () async {
      final full = await client
          .retrieve('/某剧 S01E01.mkv')
          .fold<List<int>>([], (a, c) => a..addAll(c));
      expect(utf8.decode(full), '0123456789ABCDEF');
      final tail = await client
          .retrieve('/某剧 S01E01.mkv', offset: 10)
          .fold<List<int>>([], (a, c) => a..addAll(c));
      expect(utf8.decode(tail), 'ABCDEF');
    });

    test('本地代理 Range 播放请求', () async {
      final entries = await client.list('/');
      final video = entries.firstWhere((e) => e.isPlayable);
      final proxy = FtpHttpProxy(client);
      await proxy.start();
      addTearDown(proxy.stop);
      final url = proxy.urlFor(video);
      expect(url, startsWith('http://127.0.0.1:'));
      expect(url, isNot(contains('p@'))); // 密码不进 URL

      final httpClient = HttpClient();
      addTearDown(httpClient.close);
      final req = await httpClient.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=4-7');
      final resp = await req.close();
      expect(resp.statusCode, HttpStatus.partialContent);
      expect(
        resp.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 4-7/16',
      );
      final body = await utf8.decodeStream(resp);
      expect(body, '4567');

      final badReq = await httpClient.getUrl(
        Uri.parse(url.replaceFirst(RegExp(r'/\w{32}/'), '/badtoken/')),
      );
      final badResp = await badReq.close();
      expect(badResp.statusCode, HttpStatus.notFound);
      await badResp.drain<void>();
    });

    test('密码错误报人话', () async {
      final bad = FtpClient(
        address: FtpAddress(host: '127.0.0.1', port: server.port),
        credentials: const FtpCredentials(username: 'u', password: 'wrong'),
      );
      await expectLater(
        bad.testConnection(),
        throwsA(
          isA<FtpException>().having(
            (e) => e.kind,
            'kind',
            FtpErrorKind.unauthorized,
          ),
        ),
      );
      await bad.close();
    });
  });
}

/// 最小假 FTP 服务器：USER/PASS/TYPE/FEAT/EPSV/PASV/MLSD/SIZE/REST/RETR。
class _FakeFtpServer {
  ServerSocket? _server;
  final List<Socket> _sockets = [];
  int get port => _server!.port;

  static const _fileContent = '0123456789ABCDEF';

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handleControl);
  }

  Future<void> stop() async {
    for (final s in _sockets) {
      await s.close();
    }
    await _server?.close();
  }

  void _reply(Socket socket, String text) {
    try {
      socket.write(text);
    } catch (_) {}
  }

  void _handleControl(Socket control) {
    _sockets.add(control);
    _reply(control, '220 Fake FTP ready\r\n');
    ServerSocket? dataServer;
    Socket? dataSocket;
    var restOffset = 0;
    var buffer = '';

    Future<void> openPassive(bool epsv) async {
      await dataServer?.close();
      dataServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      dataServer!.listen((s) {
        dataSocket = s;
        _sockets.add(s);
      });
      final p = dataServer!.port;
      if (epsv) {
        _reply(control, '229 Entering Extended Passive Mode (|||$p|)\r\n');
      } else {
        _reply(
          control,
          '227 Entering Passive Mode (127,0,0,1,${p ~/ 256},${p % 256})\r\n',
        );
      }
    }

    Future<Socket> waitData() async {
      for (var i = 0; i < 100 && dataSocket == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final s = dataSocket!;
      dataSocket = null;
      return s;
    }

    control.listen((data) async {
      buffer += utf8.decode(data);
      while (buffer.contains('\n')) {
        final idx = buffer.indexOf('\n');
        final line = buffer.substring(0, idx).trim();
        buffer = buffer.substring(idx + 1);
        final parts = line.split(' ');
        final cmd = parts.first.toUpperCase();
        final arg = parts.length > 1 ? line.substring(cmd.length + 1) : '';
        switch (cmd) {
          case 'USER':
            _reply(control, '331 Password required\r\n');
          case 'PASS':
            _reply(
              control,
              arg == 'p' ? '230 Logged in\r\n' : '530 Login incorrect\r\n',
            );
          case 'TYPE':
            _reply(control, '200 Type set\r\n');
          case 'FEAT':
            _reply(
              control,
              '211-Features:\r\n MLST type*;size*;modify*;\r\n211 End\r\n',
            );
          case 'OPTS':
            _reply(control, '200 OK\r\n');
          case 'EPSV':
            await openPassive(true);
          case 'PASV':
            await openPassive(false);
          case 'MLSD':
            _reply(control, '150 Opening data connection\r\n');
            final s = await waitData();
            if (arg.contains('子目录')) {
              await s.close();
              _reply(control, '226 Transfer complete\r\n');
              break;
            }
            s.write(
              'type=dir;modify=20240101120000; 子目录\r\n'
              'type=file;size=16;modify=20240101120000; 某剧 S01E01.mkv\r\n'
              'type=file;size=4;modify=20240101120000; 某剧 S01E01.srt\r\n',
            );
            await s.flush();
            await s.close();
            _reply(control, '226 Transfer complete\r\n');
          case 'SIZE':
            _reply(control, '213 ${_fileContent.length}\r\n');
          case 'REST':
            restOffset = int.parse(arg);
            _reply(control, '350 Restarting at $restOffset\r\n');
          case 'RETR':
            _reply(control, '150 Opening data connection\r\n');
            final s = await waitData();
            s.write(_fileContent.substring(restOffset));
            restOffset = 0;
            await s.flush();
            await s.close();
            _reply(control, '226 Transfer complete\r\n');
          case 'QUIT':
            _reply(control, '221 Bye\r\n');
            await control.close();
          default:
            _reply(control, '502 Not implemented\r\n');
        }
      }
    }, onError: (_) {});
  }
}
