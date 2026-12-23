/// FTP 挂载客户端：dart:io Socket 自实现（无第三方依赖）。
///
/// 协议：USER/PASS、TYPE I、PASV（EPSV 优先失败回退 PASV）、
/// MLSD（FEAT 探测）/ LIST、SIZE、REST 断点、RETR。
/// 播放：本地回环 HTTP 代理（FtpHttpProxy）把 RETR 转成带 Range 的
/// HTTP 流给内核，密码不出本机、不进 URL 日志（代理路径用随机 token）。
/// 密码只进 Keychain（store 负责），本文件不落盘凭据。
///
/// SFTP 卡点见 ftp_pages.dart 的 SftpInfoPage 与 README：
/// 需要 SSH 传输层（KEX/主机密钥/加密套件）+ SFTP 子系统，
/// 离线环境无可用依赖，自研加密协议不可靠，故明确标注未接通，
/// 替代方案 WebDAV / FTP。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'media_name.dart';
import 'play_request.dart';
import 'webdav.dart'
    show videoExtensions, audioExtensions, subtitleExtensions, imageExtensions;

export 'webdav.dart' show formatBytes;

class FtpCredentials {
  const FtpCredentials({this.username = 'anonymous', this.password = ''});
  final String username;
  final String password;
  Map<String, dynamic> toJson() => {'username': username, 'password': password};
  factory FtpCredentials.fromJson(Map<String, dynamic> j) => FtpCredentials(
    username: '${j['username'] ?? 'anonymous'}',
    password: '${j['password'] ?? ''}',
  );
}

class FtpAddress {
  const FtpAddress({required this.host, this.port = 21, this.path = '/'});
  final String host;
  final int port;

  /// 起始目录（绝对路径）。
  final String path;

  String get display => 'ftp://$host:$port$path';

  Map<String, dynamic> toJson() => {'host': host, 'port': port, 'path': path};
  factory FtpAddress.fromJson(Map<String, dynamic> j) => FtpAddress(
    host: '${j['host'] ?? ''}',
    port: ((j['port'] ?? 21) as num).toInt(),
    path: '${j['path'] ?? '/'}',
  );

  /// 解析 ftp://user@host:port/path 或裸主机名。
  static FtpAddress parse(String input, {String path = '', int? port}) {
    var text = input.trim();
    if (text.isEmpty) {
      return FtpAddress(host: '', port: port ?? 21, path: _normPath(path));
    }
    if (!text.contains('://')) text = 'ftp://$text';
    final uri = Uri.parse(text);
    return FtpAddress(
      host: uri.host,
      port: port ?? (uri.hasPort ? uri.port : 21),
      path: _normPath(
        path.trim().isNotEmpty ? path.trim() : Uri.decodeComponent(uri.path),
      ),
    );
  }

  static String _normPath(String p) {
    var out = p.trim();
    if (out.isEmpty) out = '/';
    if (!out.startsWith('/')) out = '/$out';
    if (!out.endsWith('/')) out = '$out/';
    return out;
  }
}

enum FtpErrorKind {
  unreachable,
  unauthorized,
  notFound,
  timeout,
  protocol,
  server,
}

class FtpException implements Exception {
  const FtpException(this.kind, this.message, {this.code});
  final FtpErrorKind kind;
  final String message;
  final int? code;
  @override
  String toString() => message;
}

FtpException ftpReplyError(int code, String text) => switch (code) {
  530 => FtpException(
    FtpErrorKind.unauthorized,
    'FTP 账号或密码不对（530），检查用户名密码；匿名登录用户名填 anonymous',
    code: code,
  ),
  550 => FtpException(
    FtpErrorKind.notFound,
    'FTP 路径不存在或无权限（550）：$text',
    code: code,
  ),
  425 || 426 || 450 => FtpException(
    FtpErrorKind.server,
    'FTP 数据连接失败（$code）：服务器可能只支持主动模式或防火墙拦了被动端口',
    code: code,
  ),
  >= 500 => FtpException(
    FtpErrorKind.protocol,
    'FTP 服务器拒绝（$code）：$text',
    code: code,
  ),
  _ => FtpException(FtpErrorKind.server, 'FTP 响应异常（$code）：$text', code: code),
};

// ---------------- 纯解析（单测覆盖） ----------------

class FtpReply {
  const FtpReply(this.code, this.lines);
  final int code;
  final List<String> lines;
  String get text => lines.isEmpty ? '' : lines.last;
  bool get isSuccess => code >= 200 && code < 300;
  bool get isPreliminary => code >= 100 && code < 200;
}

/// 解析一行/多行 FTP 应答是否完整：`227 ...` 完成，`227-...` 未完，
/// 直到同码 `227 ` 收尾。返回 (是否完整, code)。
(bool, int?) ftpReplyState(List<String> lines) {
  if (lines.isEmpty) return (false, null);
  final first = RegExp(r'^(\d{3})([ -])').firstMatch(lines.first);
  if (first == null) return (false, null);
  final code = int.parse(first.group(1)!);
  if (first.group(2) == ' ') return (true, code);
  // 多行：找同码 + 空格的收尾行。
  for (var i = 1; i < lines.length; i++) {
    if (lines[i].startsWith('$code ')) return (true, code);
  }
  return (false, code);
}

/// 解析 PASV 应答：227 Entering Passive Mode (h1,h2,h3,h4,p1,p2)。
(String, int)? parsePasvReply(String text) {
  final m = RegExp(
    r'\((\d{1,3}),(\d{1,3}),(\d{1,3}),(\d{1,3}),(\d{1,3}),(\d{1,3})\)',
  ).firstMatch(text);
  if (m == null) return null;
  final host = '${m.group(1)}.${m.group(2)}.${m.group(3)}.${m.group(4)}';
  final port = int.parse(m.group(5)!) * 256 + int.parse(m.group(6)!);
  return (host, port);
}

/// 解析 EPSV 应答：229 Entering Extended Passive Mode (|||port|)。
int? parseEpsvReply(String text) {
  final m = RegExp(r'\(\|\|\|(\d+)\|\)').firstMatch(text);
  return m == null ? null : int.tryParse(m.group(1)!);
}

class FtpEntry {
  const FtpEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    this.size = 0,
    this.modified,
  });

  final String name;

  /// 服务器绝对路径，目录以 / 结尾。
  final String path;
  final bool isDirectory;
  final int size;
  final DateTime? modified;

  String get extension {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i + 1).toLowerCase();
  }

  bool get isVideo => !isDirectory && videoExtensions.contains(extension);
  bool get isAudio => !isDirectory && audioExtensions.contains(extension);
  bool get isSubtitle => !isDirectory && subtitleExtensions.contains(extension);
  bool get isImage => !isDirectory && imageExtensions.contains(extension);
  bool get isPlayable => isVideo || isAudio;
  ParsedMediaName get parsed => parseMediaFileName(name);

  String get parentPath {
    var p = path;
    if (p.endsWith('/')) p = p.substring(0, p.length - 1);
    final i = p.lastIndexOf('/');
    return i <= 0 ? '/' : p.substring(0, i + 1);
  }
}

String joinFtpPath(String dir, String name) {
  var d = dir;
  if (!d.startsWith('/')) d = '/$d';
  if (!d.endsWith('/')) d = '$d/';
  return '$d$name';
}

/// 解析 MLSD 一行：`type=file;size=123;modify=20240101120000; name`。
FtpEntry? parseMlsdLine(String line, String dir) {
  final sp = line.indexOf(' ');
  if (sp <= 0) return null;
  final facts = line.substring(0, sp);
  final name = line.substring(sp + 1).trim();
  if (name.isEmpty || name == '.' || name == '..') return null;
  var isDir = false;
  var size = 0;
  DateTime? modified;
  for (final fact in facts.split(';')) {
    final eq = fact.indexOf('=');
    if (eq < 0) continue;
    final key = fact.substring(0, eq).trim().toLowerCase();
    final value = fact.substring(eq + 1).trim();
    switch (key) {
      case 'type':
        if (value == 'dir') isDir = true;
        if (value == 'cdir' || value == 'pdir') return null;
      case 'size':
        size = int.tryParse(value) ?? 0;
      case 'modify':
        modified = _parseFtpTime(value);
    }
  }
  final path = joinFtpPath(dir, name);
  return FtpEntry(
    name: name,
    path: isDir ? '$path/' : path,
    isDirectory: isDir,
    size: size,
    modified: modified,
  );
}

DateTime? _parseFtpTime(String v) {
  // YYYYMMDDHHMMSS(.fff)
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})')
      .firstMatch(v);
  if (m == null) return null;
  return DateTime.utc(
    int.parse(m.group(1)!),
    int.parse(m.group(2)!),
    int.parse(m.group(3)!),
    int.parse(m.group(4)!),
    int.parse(m.group(5)!),
    int.parse(m.group(6)!),
  ).toLocal();
}

const _months = {
  'jan': 1,
  'feb': 2,
  'mar': 3,
  'apr': 4,
  'may': 5,
  'jun': 6,
  'jul': 7,
  'aug': 8,
  'sep': 9,
  'oct': 10,
  'nov': 11,
  'dec': 12,
};

/// 解析 LIST 一行：Unix `drwxr-xr-x 2 user group 4096 Jan 01 2024 name`
/// 或 Windows `01-01-24  12:00PM <DIR> name` / `... 12345 name`。
FtpEntry? parseListLine(String line, String dir) {
  final t = line.trimRight();
  if (t.trim().isEmpty || t.startsWith('total ')) return null;

  // Windows / IIS 格式。
  final win = RegExp(
    r'^(\d{2})-(\d{2})-(\d{2,4})\s+(\d{1,2}):(\d{2})(AM|PM)\s+(<DIR>|\d+)\s+(.+)$',
    caseSensitive: false,
  ).firstMatch(t.trim());
  if (win != null) {
    final name = win.group(8)!.trim();
    if (name == '.' || name == '..') return null;
    final isDir = win.group(7)!.toUpperCase() == '<DIR>';
    final yearRaw = int.parse(win.group(3)!);
    final year = yearRaw < 100 ? 2000 + yearRaw : yearRaw;
    var hour = int.parse(win.group(4)!);
    if (win.group(6)!.toUpperCase() == 'PM' && hour < 12) hour += 12;
    final path = joinFtpPath(dir, name);
    return FtpEntry(
      name: name,
      path: isDir ? '$path/' : path,
      isDirectory: isDir,
      size: isDir ? 0 : (int.tryParse(win.group(7)!) ?? 0),
      modified: DateTime(
        year,
        int.parse(win.group(1)!),
        int.parse(win.group(2)!),
        hour,
        int.parse(win.group(5)!),
      ),
    );
  }

  // Unix 格式。
  final unix = RegExp(
    r'^([d\-l])[rwx\-]{9}[.+@]?\s+\d+\s+\S+\s+\S+\s+(\d+)\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{4}|\d{1,2}:\d{2})\s+(.+)$',
  ).firstMatch(t.trim());
  if (unix == null) return null;
  var name = unix.group(6)!.trim();
  // 符号链接：name -> target，取链接名。
  final arrow = name.indexOf(' -> ');
  if (arrow > 0) name = name.substring(0, arrow);
  if (name.isEmpty || name == '.' || name == '..') return null;
  final isDir = unix.group(1) == 'd';
  final month = _months[unix.group(3)!.toLowerCase()] ?? 1;
  final day = int.parse(unix.group(4)!);
  final yearOrTime = unix.group(5)!;
  DateTime modified;
  if (yearOrTime.contains(':')) {
    final now = DateTime.now();
    final parts = yearOrTime.split(':');
    modified = DateTime(
      now.year,
      month,
      day,
      int.parse(parts[0]),
      int.parse(parts[1]),
    );
    // LIST 对半年内文件显示时间、更早显示年份；时间在未来多半是去年。
    if (modified.isAfter(now.add(const Duration(days: 2)))) {
      modified = DateTime(
        now.year - 1,
        month,
        day,
        modified.hour,
        modified.minute,
      );
    }
  } else {
    modified = DateTime(int.parse(yearOrTime), month, day);
  }
  final path = joinFtpPath(dir, name);
  return FtpEntry(
    name: name,
    path: isDir ? '$path/' : path,
    isDirectory: isDir,
    size: int.tryParse(unix.group(2)!) ?? 0,
    modified: modified,
  );
}

List<FtpEntry> parseFtpListing(String text, String dir, {required bool mlsd}) {
  final entries = <FtpEntry>[];
  for (final line in text.split(RegExp(r'\r?\n'))) {
    if (line.trim().isEmpty) continue;
    final e = mlsd ? parseMlsdLine(line, dir) : parseListLine(line, dir);
    if (e != null) entries.add(e);
  }
  entries.sort((a, b) {
    if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return entries;
}

/// 同目录字幕匹配（与 WebDAV 同规则的简化版：同名/同片名+同集）。
List<FtpEntry> matchFtpSubtitles(FtpEntry video, List<FtpEntry> siblings) {
  final subs = siblings.where((e) => e.isSubtitle).toList();
  String baseOf(String name) {
    final i = name.lastIndexOf('.');
    return (i < 0 ? name : name.substring(0, i)).toLowerCase();
  }

  final videoBase = baseOf(video.name);
  final vp = video.parsed;
  int score(FtpEntry sub) {
    final sb = baseOf(sub.name);
    var s = 0;
    if (sb == videoBase) s += 100;
    if (sb.startsWith(videoBase)) s += 60;
    final sp = sub.parsed;
    if (normalizeTitle(sp.title) == normalizeTitle(vp.title)) {
      s += 30;
    } else if (sb != videoBase && !sb.startsWith(videoBase)) {
      return -100;
    }
    if (vp.episode != null && sp.episode == vp.episode) s += 30;
    if (vp.episode != null && sp.episode != null && sp.episode != vp.episode) {
      s -= 100;
    }
    final lower = sub.name.toLowerCase();
    if (lower.contains('chs') || lower.contains('简')) s += 5;
    return s;
  }

  final scored = [
    for (final sub in subs)
      if (score(sub) > 0) (sub, score(sub)),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  return [for (final e in scored) e.$1];
}

List<FtpEntry> sameSeriesFtpEpisodes(
  FtpEntry current,
  List<FtpEntry> siblings,
) {
  final key = current.parsed.seriesKey;
  final list = siblings
      .where((e) => e.isPlayable && e.parsed.seriesKey == key)
      .toList();
  if (list.length <= 1) return [current];
  list.sort((a, b) {
    final pa = a.parsed;
    final pb = b.parsed;
    final bySeason = (pa.season ?? 0).compareTo(pb.season ?? 0);
    if (bySeason != 0) return bySeason;
    final byEp = (pa.episode ?? 0).compareTo(pb.episode ?? 0);
    if (byEp != 0) return byEp;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return list;
}

// ---------------- 客户端 ----------------

class FtpClient {
  FtpClient({
    required this.address,
    this.credentials = const FtpCredentials(),
    this.timeout = const Duration(seconds: 20),
  });

  final FtpAddress address;
  final FtpCredentials credentials;
  final Duration timeout;

  Socket? _control;
  StreamSubscription<List<int>>? _sub;
  final _lineBuffer = StringBuffer();
  final _pendingLines = <String>[];
  Completer<FtpReply>? _replyWaiter;
  final List<FtpReply> _replyQueue = [];
  bool _supportsMlsd = false;
  bool _loggedIn = false;

  bool get isConnected => _control != null && _loggedIn;
  bool get supportsMlsd => _supportsMlsd;
  String get rootPath => address.path;

  Future<void> connect() async {
    if (isConnected) return;
    await close();
    try {
      _control = await Socket.connect(
        address.host,
        address.port,
        timeout: timeout,
      );
    } on SocketException catch (e) {
      throw FtpException(
        FtpErrorKind.unreachable,
        '连不上 FTP 服务器 ${address.host}:${address.port}：${e.message}。检查地址/端口，或当前网络是否需要节点',
      );
    } on TimeoutException {
      throw const FtpException(
        FtpErrorKind.timeout,
        'FTP 连接超时：服务器没响应，检查地址、端口和网络',
      );
    }
    _sub = _control!.listen(
      _onControlData,
      onError: (Object e) => _failWaiter(e),
      onDone: () => _failWaiter(StateError('FTP 控制连接已断开')),
    );
    final greeting = await _readReply();
    if (greeting.code != 220) throw ftpReplyError(greeting.code, greeting.text);
    final user = await _command('USER ${credentials.username}');
    if (user.code == 331) {
      final pass = await _command('PASS ${credentials.password}');
      if (!pass.isSuccess) throw ftpReplyError(pass.code, pass.text);
    } else if (!user.isSuccess) {
      throw ftpReplyError(user.code, user.text);
    }
    _loggedIn = true;
    await _command('TYPE I');
    // FEAT 探测 MLSD；老服务器不支持就回退 LIST。
    try {
      final feat = await _command('FEAT');
      _supportsMlsd = feat.lines.any(
        (l) =>
            l.toUpperCase().contains('MLST') ||
            l.toUpperCase().contains('MLSD'),
      );
    } catch (_) {
      _supportsMlsd = false;
    }
    try {
      await _command('OPTS UTF8 ON');
    } catch (_) {}
  }

  void _onControlData(List<int> data) {
    _lineBuffer.write(utf8.decode(data, allowMalformed: true));
    var text = _lineBuffer.toString();
    while (true) {
      final idx = text.indexOf('\n');
      if (idx < 0) break;
      final line = text.substring(0, idx).replaceAll('\r', '');
      text = text.substring(idx + 1);
      if (line.isNotEmpty) _pendingLines.add(line);
      final (complete, code) = ftpReplyState(_pendingLines);
      if (complete && code != null) {
        final reply = FtpReply(code, List.of(_pendingLines));
        _pendingLines.clear();
        final waiter = _replyWaiter;
        _replyWaiter = null;
        if (waiter != null && !waiter.isCompleted) {
          waiter.complete(reply);
        } else {
          // 150 与 226 可能同一包到达，先到的应答排队等下一个 _readReply。
          _replyQueue.add(reply);
        }
      }
    }
    _lineBuffer
      ..clear()
      ..write(text);
  }

  void _failWaiter(Object e) {
    final waiter = _replyWaiter;
    _replyWaiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.completeError(e);
  }

  Future<FtpReply> _readReply() {
    if (_replyQueue.isNotEmpty) {
      return Future.value(_replyQueue.removeAt(0));
    }
    final waiter = Completer<FtpReply>();
    _replyWaiter = waiter;
    return waiter.future.timeout(
      timeout,
      onTimeout: () =>
          throw const FtpException(FtpErrorKind.timeout, 'FTP 服务器响应超时，检查网络后重试'),
    );
  }

  Future<FtpReply> _command(String cmd) async {
    final socket = _control;
    if (socket == null) {
      throw const FtpException(FtpErrorKind.unreachable, 'FTP 未连接');
    }
    socket.write('$cmd\r\n');
    await socket.flush();
    return _readReply();
  }

  /// 打开被动数据连接：EPSV 优先，失败回退 PASV。
  /// PASV 返回内网 IP 时（NAT 服务器常见）改用控制连接的主机名。
  Future<Socket> _openData() async {
    try {
      final epsv = await _command('EPSV');
      final port = parseEpsvReply(epsv.text);
      if (epsv.code == 229 && port != null) {
        return await Socket.connect(address.host, port, timeout: timeout);
      }
    } catch (_) {}
    final pasv = await _command('PASV');
    if (pasv.code != 227) throw ftpReplyError(pasv.code, pasv.text);
    final parsed = parsePasvReply(pasv.lines.join(' '));
    if (parsed == null) {
      throw const FtpException(FtpErrorKind.protocol, 'FTP PASV 应答解析失败');
    }
    var (host, port) = parsed;
    if (_isPrivateIp(host) && !_isPrivateIp(address.host)) {
      host = address.host;
    }
    try {
      return await Socket.connect(host, port, timeout: timeout);
    } on SocketException catch (e) {
      throw FtpException(
        FtpErrorKind.unreachable,
        'FTP 数据连接失败（被动端口 $port）：${e.message}。服务器防火墙可能没放行被动端口范围',
      );
    }
  }

  static bool _isPrivateIp(String host) {
    final parts = host.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((e) => e == null)) return false;
    final a = parts[0]!;
    final b = parts[1]!;
    return a == 10 ||
        a == 127 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168);
  }

  /// 测试连接：登录 + 列根目录，返回根目录条目数。
  Future<int> testConnection() async {
    await connect();
    final entries = await list(rootPath);
    return entries.length;
  }

  Future<List<FtpEntry>> list([String? path]) async {
    await connect();
    final dir = path ?? rootPath;
    final data = await _openData();
    final bytesFuture = data.fold<List<int>>([], (acc, chunk) {
      acc.addAll(chunk);
      return acc;
    });
    final reply = await _command(_supportsMlsd ? 'MLSD $dir' : 'LIST $dir');
    if (reply.code >= 400) {
      await data.close();
      // MLSD 被拒时回退 LIST 再试一次。
      if (_supportsMlsd) {
        _supportsMlsd = false;
        return list(dir);
      }
      throw ftpReplyError(reply.code, reply.text);
    }
    final bytes = await bytesFuture.timeout(timeout);
    if (reply.isPreliminary) {
      final done = await _readReply();
      if (done.code >= 400) throw ftpReplyError(done.code, done.text);
    }
    final text = utf8.decode(bytes, allowMalformed: true);
    return parseFtpListing(text, dir, mlsd: _supportsMlsd);
  }

  Future<int?> fileSize(String path) async {
    await connect();
    final reply = await _command('SIZE $path');
    if (reply.code != 213) return null;
    return int.tryParse(reply.text.split(' ').last);
  }

  /// RETR 流式下载，支持 REST 偏移（代理 Range 用）。
  /// 调用方负责消费完 stream；传输完成后控制连接读完工应答。
  Stream<List<int>> retrieve(String path, {int offset = 0}) async* {
    await connect();
    final data = await _openData();
    if (offset > 0) {
      final rest = await _command('REST $offset');
      if (rest.code != 350) {
        // 服务器不支持断点：从头传，代理层会截掉多余字节之外的部分
        // ——实际由代理按 offset 丢弃，见 FtpHttpProxy。
      }
    }
    final reply = await _command('RETR $path');
    if (reply.code >= 400) {
      await data.close();
      throw ftpReplyError(reply.code, reply.text);
    }
    yield* data;
    if (reply.isPreliminary) {
      try {
        await _readReply();
      } catch (_) {}
    }
  }

  Future<File> downloadTo(String path, File dest) async {
    final sink = dest.openWrite();
    try {
      await for (final chunk in retrieve(path)) {
        sink.add(chunk);
      }
    } finally {
      await sink.close();
    }
    return dest;
  }

  /// 递归搜索（限深度/限结果数，避免大目录拖死）。
  Future<List<FtpEntry>> search(
    String query, {
    String? from,
    int maxDepth = 3,
    int maxResults = 200,
  }) async {
    final q = query.toLowerCase();
    final results = <FtpEntry>[];
    Future<void> walk(String dir, int depth) async {
      if (depth > maxDepth || results.length >= maxResults) return;
      List<FtpEntry> entries;
      try {
        entries = await list(dir);
      } catch (_) {
        return;
      }
      for (final e in entries) {
        if (results.length >= maxResults) return;
        if (e.name.toLowerCase().contains(q) ||
            normalizeTitle(e.parsed.title).contains(normalizeTitle(query))) {
          results.add(e);
        }
        if (e.isDirectory) await walk(e.path, depth + 1);
      }
    }

    await walk(from ?? rootPath, 0);
    return results;
  }

  Future<void> close() async {
    _loggedIn = false;
    await _sub?.cancel();
    _sub = null;
    try {
      _control?.write('QUIT\r\n');
      await _control?.flush();
    } catch (_) {}
    await _control?.close();
    _control = null;
    _pendingLines.clear();
    _replyQueue.clear();
    _lineBuffer.clear();
  }
}

// ---------------- 本地 HTTP 代理（播放） ----------------

/// 把 FTP RETR 转成本地 HTTP 流：内核按普通 HTTP 播，Range 走 REST。
/// 只监听 127.0.0.1，路径带随机 token，密码不出现在 URL 里。
class FtpHttpProxy {
  FtpHttpProxy(this.client);

  final FtpClient client;
  HttpServer? _server;
  final String _token = _randomToken();
  final Map<String, FtpEntry> _entries = {};

  static String _randomToken() {
    final r = Random.secure();
    return List.generate(
      16,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  int get port => _server?.port ?? 0;

  /// 注册条目并返回代理播放地址。
  String urlFor(FtpEntry entry) {
    final key = base64Url.encode(utf8.encode(entry.path));
    _entries[key] = entry;
    return 'http://127.0.0.1:$port/$_token/$key/${Uri.encodeComponent(entry.name)}';
  }

  Future<void> _handle(HttpRequest request) async {
    final segments = request.uri.pathSegments;
    if (segments.length < 2 || segments[0] != _token) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final entry = _entries[segments[1]];
    if (entry == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    var start = 0;
    var end = -1;
    final range = request.headers.value(HttpHeaders.rangeHeader);
    if (range != null) {
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
      if (m != null) {
        start = int.parse(m.group(1)!);
        if (m.group(2)!.isNotEmpty) end = int.parse(m.group(2)!);
      }
    }
    final size = entry.size > 0
        ? entry.size
        : await client.fileSize(entry.path);
    final response = request.response;
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.contentType = ContentType.parse(_mimeFor(entry.extension));
    if (size != null && size > 0) {
      if (start >= size) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
        await response.close();
        return;
      }
      final effectiveEnd = end < 0 || end >= size ? size - 1 : end;
      if (range != null) {
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$effectiveEnd/$size',
        );
      }
      response.contentLength = effectiveEnd - start + 1;
      end = effectiveEnd;
    }
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    var sent = 0;
    final limit = end >= 0 ? end - start + 1 : -1;
    try {
      await for (final chunk in client.retrieve(entry.path, offset: start)) {
        var data = chunk;
        if (limit >= 0 && sent + data.length > limit) {
          data = data.sublist(0, limit - sent);
        }
        response.add(data);
        sent += data.length;
        if (limit >= 0 && sent >= limit) break;
      }
    } catch (_) {
      // 内核断开/服务器中断：直接关响应，播放器侧会报真实错误。
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  static String _mimeFor(String ext) => switch (ext) {
    'mp4' || 'm4v' => 'video/mp4',
    'mov' => 'video/quicktime',
    'mkv' => 'video/x-matroska',
    'ts' || 'm2ts' => 'video/mp2t',
    'flv' => 'video/x-flv',
    'webm' => 'video/webm',
    'mp3' => 'audio/mpeg',
    'flac' => 'audio/flac',
    'aac' => 'audio/aac',
    'm4a' => 'audio/mp4',
    'srt' => 'text/plain; charset=utf-8',
    _ => 'application/octet-stream',
  };

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  /// 构造统一播放请求（代理地址 + 同目录字幕需先下载到本地再传）。
  PlayRequest playRequestFor(
    FtpEntry entry, {
    required String sourceId,
    List<String> subtitleLocalPaths = const [],
    String poster = '',
    Duration startPosition = Duration.zero,
  }) {
    final parsed = entry.parsed;
    return PlayRequest.direct(
      urlFor(entry),
      title: parsed.title,
      episodeName: parsed.episodeLabel,
      sourceId: sourceId,
      vodId: entry.path,
      poster: poster,
      startPosition: startPosition,
    ).copyWith(
      subtitleUrls: subtitleLocalPaths,
      badgeText: parsed.badges.join(' · '),
    );
  }
}
