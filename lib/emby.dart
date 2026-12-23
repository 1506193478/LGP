/// Emby 全链路客户端（第二批真接）。
///
/// 设计要点（借鉴 LU 播放踩坑经验，自己实现）：
/// - 地址支持反代拼法：代理地址 + 路径 `/<原域名>` + HTTPS + 端口可空；
///   API 前缀自动探测（根路径 / `/emby`），探测结果存源 config。
/// - 登录 AuthenticateByName + Quick Connect；密码/token 只进安全存储，
///   禁止明文落盘、禁止进日志。
/// - 播放走 PlaybackInfo 协商：优先服务器返回的 DirectStreamUrl /
///   TranscodingUrl，带 MediaSourceId / PlaySessionId，不手拼丢会话；
///   播放请求带与 API 一致的 token 与 UA。
/// - 进度上报 Sessions/Playing、Progress、Stopped。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'play_request.dart';

// ---------------- 安全存储 ----------------

/// 凭据安全存储抽象：生产走 Keychain（flutter_secure_storage），
/// 测试注入内存实现。密码/token 永远只经这里读写。
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class KeychainSecretStore implements SecretStore {
  const KeychainSecretStore();
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
  );

  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class MemorySecretStore implements SecretStore {
  final Map<String, String> data = {};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> delete(String key) async => data.remove(key);
}

/// 一个 Emby 源的凭据（只存安全存储，序列化进 Keychain）。
class EmbyCredentials {
  const EmbyCredentials({
    this.username = '',
    this.password = '',
    this.accessToken = '',
    this.userId = '',
    this.serverId = '',
  });
  final String username;
  final String password;
  final String accessToken;
  final String userId;
  final String serverId;

  bool get hasSession => accessToken.isNotEmpty && userId.isNotEmpty;

  EmbyCredentials copyWith({
    String? username,
    String? password,
    String? accessToken,
    String? userId,
    String? serverId,
  }) => EmbyCredentials(
    username: username ?? this.username,
    password: password ?? this.password,
    accessToken: accessToken ?? this.accessToken,
    userId: userId ?? this.userId,
    serverId: serverId ?? this.serverId,
  );

  Map<String, dynamic> toJson() => {
    'username': username,
    'password': password,
    'accessToken': accessToken,
    'userId': userId,
    'serverId': serverId,
  };
  factory EmbyCredentials.fromJson(Map<String, dynamic> j) => EmbyCredentials(
    username: '${j['username'] ?? ''}',
    password: '${j['password'] ?? ''}',
    accessToken: '${j['accessToken'] ?? ''}',
    userId: '${j['userId'] ?? ''}',
    serverId: '${j['serverId'] ?? ''}',
  );
}

// ---------------- 地址拼装 ----------------

/// Emby 服务器地址：Clara 的反代拼法 = 代理地址 + 路径 `/<原域名>`，
/// HTTPS 开关、端口可空（空 = 协议默认端口）。
class EmbyAddress {
  const EmbyAddress({
    required this.host,
    this.path = '',
    this.https = true,
    this.port,
  });

  /// 主机名或 IP（可含用户直接粘贴的完整地址，normalize 时拆解）。
  final String host;

  /// 反代路径，如 `/emby.example.com`；直连留空。
  final String path;
  final bool https;

  /// null = 不写端口（协议默认）。
  final int? port;

  String get scheme => https ? 'https' : 'http';

  /// 服务器根地址（不含 /emby API 前缀）。
  String get baseUrl {
    final p = path.isEmpty
        ? ''
        : (path.startsWith('/') ? path : '/$path').replaceAll(
            RegExp(r'/+$'),
            '',
          );
    final portPart = port == null ? '' : ':$port';
    return '$scheme://$host$portPart$p';
  }

  /// 展示用完整地址。
  String get display => baseUrl;

  Map<String, dynamic> toJson() => {
    'host': host,
    'path': path,
    'https': https,
    'port': port,
  };
  factory EmbyAddress.fromJson(Map<String, dynamic> j) => EmbyAddress(
    host: '${j['host'] ?? ''}',
    path: '${j['path'] ?? ''}',
    https: (j['https'] ?? true) as bool,
    port: (j['port'] as num?)?.toInt(),
  );

  /// 宽容解析用户输入：
  /// - 粘贴完整地址 `https://host:8096/emby` / `https://proxy.example.com/原域名`
  /// - 只填主机 `host` / `host:8096`，配合表单的 HTTPS/端口/路径字段
  /// 表单字段（path/https/port）非空时覆盖粘贴地址里拆出的值。
  static EmbyAddress parse(
    String input, {
    String path = '',
    bool? https,
    int? port,
  }) {
    var text = input.trim();
    if (text.isEmpty) {
      return EmbyAddress(
        host: '',
        path: path,
        https: https ?? true,
        port: port,
      );
    }
    if (!text.contains('://')) {
      text = '${(https ?? true) ? 'https' : 'http'}://$text';
    }
    final uri = Uri.parse(text);
    var parsedPath = uri.path;
    // 用户粘贴的 /emby 是 API 前缀不是反代路径，去掉它，探测时自动加回。
    if (parsedPath == '/emby' || parsedPath.endsWith('/emby')) {
      parsedPath = parsedPath.substring(0, parsedPath.length - 5);
    }
    if (parsedPath == '/') parsedPath = '';
    return EmbyAddress(
      host: uri.host,
      path: path.trim().isNotEmpty ? path.trim() : parsedPath,
      https: https ?? (uri.scheme == 'https'),
      port: port ?? (uri.hasPort ? uri.port : null),
    );
  }
}

// ---------------- 错误 ----------------

enum EmbyErrorKind {
  unreachable,
  unauthorized,
  forbidden,
  notFound,
  certificate,
  timeout,
  server,
  badResponse,
  quickConnectDisabled,
  unknown,
}

class EmbyException implements Exception {
  const EmbyException(this.kind, this.message, {this.statusCode});
  final EmbyErrorKind kind;

  /// 给用户看的人话（不含凭据）。
  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

EmbyException mapHttpError(Object e) {
  if (e is EmbyException) return e;
  if (e is TimeoutException) {
    return const EmbyException(
      EmbyErrorKind.timeout,
      '连接超时：服务器没响应，检查地址、端口和网络（反代线路可能需要换一个）',
    );
  }
  if (e is HandshakeException || e is TlsException) {
    return const EmbyException(
      EmbyErrorKind.certificate,
      '证书错误：HTTPS 证书校验没通过。自签证书的服务器可在编辑里打开「允许自签证书」（有风险，默认关）',
    );
  }
  if (e is SocketException) {
    return EmbyException(
      EmbyErrorKind.unreachable,
      '连不上服务器：${e.message}。检查地址/端口，或当前网络是否需要节点',
    );
  }
  if (e is http.ClientException) {
    final msg = e.message;
    if (msg.contains('CERTIFICATE') || msg.contains('Handshake')) {
      return const EmbyException(
        EmbyErrorKind.certificate,
        '证书错误：HTTPS 证书校验没通过。自签证书可在编辑里打开「允许自签证书」（有风险，默认关）',
      );
    }
    return EmbyException(EmbyErrorKind.unreachable, '连不上服务器：$msg');
  }
  if (e is FormatException) {
    return const EmbyException(
      EmbyErrorKind.badResponse,
      '服务器返回的不是 Emby 数据：地址可能填错，或反代路径不对（反代要填代理地址 + 路径 /原域名）',
    );
  }
  return EmbyException(EmbyErrorKind.unknown, '出错了：$e');
}

EmbyException statusError(int code, String body) {
  final snippet = body.length > 120 ? body.substring(0, 120) : body;
  return switch (code) {
    401 => const EmbyException(
      EmbyErrorKind.unauthorized,
      '登录失效或账号密码不对（401），请重新登录',
      statusCode: 401,
    ),
    403 => const EmbyException(
      EmbyErrorKind.forbidden,
      '服务器拒绝访问（403）：账号可能被禁用，或反代限制了当前网络',
      statusCode: 403,
    ),
    404 => const EmbyException(
      EmbyErrorKind.notFound,
      '找不到这个接口（404）：地址或反代路径可能填错',
      statusCode: 404,
    ),
    >= 500 => EmbyException(
      EmbyErrorKind.server,
      '服务器内部错误（$code），稍后再试',
      statusCode: code,
    ),
    _ => EmbyException(
      EmbyErrorKind.badResponse,
      '服务器响应异常（$code）$snippet',
      statusCode: code,
    ),
  };
}

// ---------------- 数据模型 ----------------

class EmbyServerInfo {
  const EmbyServerInfo({
    this.serverName = '',
    this.version = '',
    this.id = '',
    this.localAddress = '',
  });
  final String serverName;
  final String version;
  final String id;
  final String localAddress;

  factory EmbyServerInfo.fromJson(Map<String, dynamic> j) => EmbyServerInfo(
    serverName: '${j['ServerName'] ?? ''}',
    version: '${j['Version'] ?? ''}',
    id: '${j['Id'] ?? ''}',
    localAddress: '${j['LocalAddress'] ?? ''}',
  );
}

/// 媒体库分类（按 CollectionType 与名称检索；无此类资源不显示入口）。
enum EmbyLibraryKind {
  movies('电影'),
  tvshows('剧集'),
  livetv('直播'),
  radio('电台'),
  music('音乐'),
  audiobooks('有声书'),
  mixed('媒体库');

  const EmbyLibraryKind(this.label);
  final String label;
}

EmbyLibraryKind libraryKindOf(String collectionType, String name) {
  final lower = name.toLowerCase();
  // 电台靠名称检索（广播/电台/radio/FM），与 LU 规则一致。
  if (lower.contains('电台') ||
      lower.contains('广播') ||
      lower.contains('radio') ||
      RegExp(r'\bfm\b').hasMatch(lower)) {
    return EmbyLibraryKind.radio;
  }
  return switch (collectionType.toLowerCase()) {
    'movies' => EmbyLibraryKind.movies,
    'tvshows' => EmbyLibraryKind.tvshows,
    'livetv' => EmbyLibraryKind.livetv,
    'music' => EmbyLibraryKind.music,
    'audiobooks' => EmbyLibraryKind.audiobooks,
    _ => EmbyLibraryKind.mixed,
  };
}

class EmbyView {
  const EmbyView({
    required this.id,
    required this.name,
    this.collectionType = '',
    this.imageTag = '',
  });
  final String id;
  final String name;
  final String collectionType;
  final String imageTag;

  EmbyLibraryKind get kind => libraryKindOf(collectionType, name);

  factory EmbyView.fromJson(Map<String, dynamic> j) => EmbyView(
    id: '${j['Id'] ?? ''}',
    name: '${j['Name'] ?? ''}',
    collectionType: '${j['CollectionType'] ?? ''}',
    imageTag: '${(j['ImageTags'] as Map?)?['Primary'] ?? ''}',
  );
}

class EmbyPerson {
  const EmbyPerson({
    required this.name,
    this.role = '',
    this.id = '',
    this.imageTag = '',
  });
  final String name;
  final String role;
  final String id;
  final String imageTag;
  factory EmbyPerson.fromJson(Map<String, dynamic> j) => EmbyPerson(
    name: '${j['Name'] ?? ''}',
    role: '${j['Role'] ?? j['Type'] ?? ''}',
    id: '${j['Id'] ?? ''}',
    imageTag: '${j['PrimaryImageTag'] ?? ''}',
  );
}

class EmbyMediaStream {
  const EmbyMediaStream({
    required this.index,
    required this.type,
    this.codec = '',
    this.language = '',
    this.title = '',
    this.isDefault = false,
    this.isExternal = false,
    this.deliveryUrl = '',
    this.channels = 0,
    this.width = 0,
    this.height = 0,
    this.videoRange = '',
    this.profile = '',
  });
  final int index;

  /// Video / Audio / Subtitle
  final String type;
  final String codec;
  final String language;
  final String title;
  final bool isDefault;
  final bool isExternal;
  final String deliveryUrl;
  final int channels;
  final int width;
  final int height;
  final String videoRange;
  final String profile;

  String get label {
    final parts = [
      if (title.isNotEmpty) title,
      if (language.isNotEmpty) language,
      if (codec.isNotEmpty) codec.toUpperCase(),
      if (channels > 0) channelLabel(channels),
      if (isExternal) '外挂',
    ];
    return parts.isEmpty ? '$type $index' : parts.join(' · ');
  }

  factory EmbyMediaStream.fromJson(Map<String, dynamic> j) => EmbyMediaStream(
    index: ((j['Index'] ?? 0) as num).toInt(),
    type: '${j['Type'] ?? ''}',
    codec: '${j['Codec'] ?? ''}',
    language: '${j['Language'] ?? ''}',
    title: '${j['DisplayTitle'] ?? j['Title'] ?? ''}',
    isDefault: (j['IsDefault'] ?? false) as bool,
    isExternal: (j['IsExternal'] ?? false) as bool,
    deliveryUrl: '${j['DeliveryUrl'] ?? ''}',
    channels: ((j['Channels'] ?? 0) as num).toInt(),
    width: ((j['Width'] ?? 0) as num).toInt(),
    height: ((j['Height'] ?? 0) as num).toInt(),
    videoRange: '${j['VideoRange'] ?? ''}',
    profile: '${j['Profile'] ?? ''}',
  );
}

String channelLabel(int channels) => switch (channels) {
  1 => '单声道',
  2 => '2.0',
  6 => '5.1',
  8 => '7.1',
  _ => '$channels 声道',
};

class EmbyMediaSource {
  const EmbyMediaSource({
    required this.id,
    this.name = '',
    this.container = '',
    this.path = '',
    this.size = 0,
    this.bitrate = 0,
    this.supportsDirectPlay = false,
    this.supportsDirectStream = false,
    this.supportsTranscoding = false,
    this.transcodingUrl = '',
    this.directStreamUrl = '',
    this.streams = const [],
    this.runTimeTicks = 0,
  });
  final String id;
  final String name;
  final String container;
  final String path;
  final int size;
  final int bitrate;
  final bool supportsDirectPlay;
  final bool supportsDirectStream;
  final bool supportsTranscoding;
  final String transcodingUrl;
  final String directStreamUrl;
  final List<EmbyMediaStream> streams;
  final int runTimeTicks;

  EmbyMediaStream? get videoStream =>
      streams.where((s) => s.type == 'Video').firstOrNull;
  List<EmbyMediaStream> get audioStreams =>
      streams.where((s) => s.type == 'Audio').toList();
  List<EmbyMediaStream> get subtitleStreams =>
      streams.where((s) => s.type == 'Subtitle').toList();

  /// 媒体徽章文字（透明无底、等级色描边由 UI 负责）：
  /// 分辨率 / HDR·杜比视界 / 音频规格 / 来源类型。
  List<String> get badges {
    final out = <String>[];
    final v = videoStream;
    if (v != null && v.width > 0) {
      out.add(
        v.width >= 3800
            ? '4K'
            : v.width >= 1900
            ? '1080p'
            : v.width >= 1200
            ? '720p'
            : '${v.height}p',
      );
      final range = v.videoRange.toLowerCase();
      if (range.contains('dolby') || range.contains('dovi')) {
        out.add('Dolby Vision');
      } else if (range.contains('hdr')) {
        out.add('HDR');
      }
    }
    final a =
        audioStreams.where((s) => s.isDefault).firstOrNull ??
        audioStreams.firstOrNull;
    if (a != null) {
      final codec = a.codec.toLowerCase();
      final atmos =
          a.title.toLowerCase().contains('atmos') ||
          a.profile.toLowerCase().contains('atmos');
      if (atmos) {
        out.add('Dolby Atmos');
      } else if (codec == 'truehd') {
        out.add('TrueHD');
      } else if (codec == 'dts') {
        out.add('DTS');
      } else if (codec.isNotEmpty) {
        out.add(codec.toUpperCase());
      }
      if (a.channels >= 6) out.add(channelLabel(a.channels));
    }
    final lower = '$name $path'.toLowerCase();
    if (lower.contains('remux')) {
      out.insert(0, 'BluRay Remux');
    } else if (lower.contains('web-dl') || lower.contains('webdl')) {
      out.insert(0, 'WEB-DL');
    } else if (lower.contains('bluray') || lower.contains('blu-ray')) {
      out.insert(0, 'BluRay');
    }
    return out;
  }

  String get sizeLabel {
    if (size <= 0) return '';
    final gb = size / (1024 * 1024 * 1024);
    if (gb >= 1) return '${gb.toStringAsFixed(2)} GB';
    return '${(size / (1024 * 1024)).toStringAsFixed(0)} MB';
  }

  String get bitrateLabel =>
      bitrate > 0 ? '${(bitrate / 1000000).toStringAsFixed(1)} Mbps' : '';

  factory EmbyMediaSource.fromJson(Map<String, dynamic> j) => EmbyMediaSource(
    id: '${j['Id'] ?? ''}',
    name: '${j['Name'] ?? ''}',
    container: '${j['Container'] ?? ''}',
    path: '${j['Path'] ?? ''}',
    size: ((j['Size'] ?? 0) as num).toInt(),
    bitrate: ((j['Bitrate'] ?? 0) as num).toInt(),
    supportsDirectPlay: (j['SupportsDirectPlay'] ?? false) as bool,
    supportsDirectStream: (j['SupportsDirectStream'] ?? false) as bool,
    supportsTranscoding: (j['SupportsTranscoding'] ?? false) as bool,
    transcodingUrl: '${j['TranscodingUrl'] ?? ''}',
    directStreamUrl: '${j['DirectStreamUrl'] ?? ''}',
    streams: [
      for (final e in (j['MediaStreams'] as List? ?? const []))
        if (e is Map) EmbyMediaStream.fromJson(e.cast<String, dynamic>()),
    ],
    runTimeTicks: ((j['RunTimeTicks'] ?? 0) as num).toInt(),
  );
}

class EmbyItem {
  const EmbyItem({
    required this.id,
    required this.name,
    this.type = '',
    this.overview = '',
    this.productionYear,
    this.communityRating,
    this.officialRating = '',
    this.runTimeTicks = 0,
    this.primaryImageTag = '',
    this.backdropImageTag = '',
    this.seriesId = '',
    this.seriesName = '',
    this.seasonId = '',
    this.parentIndexNumber,
    this.indexNumber,
    this.genres = const [],
    this.people = const [],
    this.mediaSources = const [],
    this.isFavorite = false,
    this.played = false,
    this.playbackPositionTicks = 0,
    this.playCount = 0,
    this.childCount,
    this.collectionType = '',
    this.channelNumber = '',
    this.album = '',
    this.albumArtist = '',
    this.sourceId = '',
  });

  final String id;
  final String name;

  /// Movie / Series / Season / Episode / Audio / MusicAlbum / LiveTvChannel …
  final String type;
  final String overview;
  final int? productionYear;
  final double? communityRating;
  final String officialRating;
  final int runTimeTicks;
  final String primaryImageTag;
  final String backdropImageTag;
  final String seriesId;
  final String seriesName;
  final String seasonId;
  final int? parentIndexNumber;
  final int? indexNumber;
  final List<String> genres;
  final List<EmbyPerson> people;
  final List<EmbyMediaSource> mediaSources;
  final bool isFavorite;
  final bool played;
  final int playbackPositionTicks;
  final int playCount;
  final int? childCount;
  final String collectionType;
  final String channelNumber;
  final String album;
  final String albumArtist;

  /// 本地源 id（哪个 Emby 服务器），非服务器字段。
  final String sourceId;

  bool get isSeries => type == 'Series';
  bool get isEpisode => type == 'Episode';
  bool get isLiveChannel => type == 'LiveTvChannel';
  bool get isAudio => type == 'Audio' || type == 'AudioBook';
  Duration get duration => Duration(microseconds: runTimeTicks ~/ 10);
  Duration get resumePosition =>
      Duration(microseconds: playbackPositionTicks ~/ 10);
  double get progress =>
      runTimeTicks > 0 ? (playbackPositionTicks / runTimeTicks).clamp(0, 1) : 0;

  String get episodeLabel {
    if (parentIndexNumber != null && indexNumber != null) {
      return 'S$parentIndexNumber E$indexNumber';
    }
    if (indexNumber != null) return '第 $indexNumber 集';
    return '';
  }

  String get metaLine => [
    if (productionYear != null) '$productionYear',
    if (communityRating != null) '★ ${communityRating!.toStringAsFixed(1)}',
    if (officialRating.isNotEmpty) officialRating,
    if (duration > Duration.zero) '${duration.inMinutes} 分钟',
    ...genres.take(3),
  ].join(' · ');

  EmbyItem withSource(String sourceId) => EmbyItem(
    id: id,
    name: name,
    type: type,
    overview: overview,
    productionYear: productionYear,
    communityRating: communityRating,
    officialRating: officialRating,
    runTimeTicks: runTimeTicks,
    primaryImageTag: primaryImageTag,
    backdropImageTag: backdropImageTag,
    seriesId: seriesId,
    seriesName: seriesName,
    seasonId: seasonId,
    parentIndexNumber: parentIndexNumber,
    indexNumber: indexNumber,
    genres: genres,
    people: people,
    mediaSources: mediaSources,
    isFavorite: isFavorite,
    played: played,
    playbackPositionTicks: playbackPositionTicks,
    playCount: playCount,
    childCount: childCount,
    collectionType: collectionType,
    channelNumber: channelNumber,
    album: album,
    albumArtist: albumArtist,
    sourceId: sourceId,
  );

  factory EmbyItem.fromJson(Map<String, dynamic> j, {String sourceId = ''}) {
    final userData = (j['UserData'] as Map?)?.cast<String, dynamic>() ?? {};
    final imageTags = (j['ImageTags'] as Map?)?.cast<String, dynamic>() ?? {};
    final backdropTags = (j['BackdropImageTags'] as List?) ?? const [];
    return EmbyItem(
      id: '${j['Id'] ?? ''}',
      name: '${j['Name'] ?? ''}',
      type: '${j['Type'] ?? ''}',
      overview: '${j['Overview'] ?? ''}',
      productionYear: (j['ProductionYear'] as num?)?.toInt(),
      communityRating: (j['CommunityRating'] as num?)?.toDouble(),
      officialRating: '${j['OfficialRating'] ?? ''}',
      runTimeTicks: ((j['RunTimeTicks'] ?? 0) as num).toInt(),
      primaryImageTag: '${imageTags['Primary'] ?? ''}',
      backdropImageTag: backdropTags.isEmpty ? '' : '${backdropTags.first}',
      seriesId: '${j['SeriesId'] ?? ''}',
      seriesName: '${j['SeriesName'] ?? ''}',
      seasonId: '${j['SeasonId'] ?? ''}',
      parentIndexNumber: (j['ParentIndexNumber'] as num?)?.toInt(),
      indexNumber: (j['IndexNumber'] as num?)?.toInt(),
      genres: [for (final e in (j['Genres'] as List? ?? const [])) '$e'],
      people: [
        for (final e in (j['People'] as List? ?? const []))
          if (e is Map) EmbyPerson.fromJson(e.cast<String, dynamic>()),
      ],
      mediaSources: [
        for (final e in (j['MediaSources'] as List? ?? const []))
          if (e is Map) EmbyMediaSource.fromJson(e.cast<String, dynamic>()),
      ],
      isFavorite: (userData['IsFavorite'] ?? false) as bool,
      played: (userData['Played'] ?? false) as bool,
      playbackPositionTicks: ((userData['PlaybackPositionTicks'] ?? 0) as num)
          .toInt(),
      playCount: ((userData['PlayCount'] ?? 0) as num).toInt(),
      childCount: (j['ChildCount'] as num?)?.toInt(),
      collectionType: '${j['CollectionType'] ?? ''}',
      channelNumber: '${j['Number'] ?? ''}',
      album: '${j['Album'] ?? ''}',
      albumArtist: '${j['AlbumArtist'] ?? ''}',
      sourceId: sourceId,
    );
  }
}

class EmbyItemsPage {
  const EmbyItemsPage(this.items, this.totalRecordCount);
  final List<EmbyItem> items;
  final int totalRecordCount;
}

/// PlaybackInfo 协商结果 → 统一 PlayRequest + 转码兜底 + 上报上下文。
class EmbyPlayback {
  const EmbyPlayback({
    required this.request,
    required this.itemId,
    required this.mediaSourceId,
    required this.playSessionId,
    required this.playMethod,
    this.transcodeRequest,
    this.mediaSource,
  });

  /// 首选请求（直链优先）。
  final PlayRequest request;

  /// 直链失败/黑屏时的转码 HLS 兜底请求（可能为 null）。
  final PlayRequest? transcodeRequest;
  final String itemId;
  final String mediaSourceId;
  final String playSessionId;

  /// DirectPlay / DirectStream / Transcode
  final String playMethod;
  final EmbyMediaSource? mediaSource;
}

class QuickConnectSession {
  const QuickConnectSession({required this.code, required this.secret});
  final String code;
  final String secret;
}

// ---------------- 客户端 ----------------

const embyUserAgent =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 LGP/1.0';

/// Emby API 客户端。一个源一个实例；凭据变化时由 store 重建。
class EmbyClient {
  EmbyClient({
    required this.address,
    required this.deviceId,
    this.credentials = const EmbyCredentials(),
    this.apiPrefix,
    this.allowSelfSigned = false,
    http.Client? httpClient,
    this.onCredentialsChanged,
  }) : injectedHttpClient = httpClient,
       _http = httpClient ?? _defaultClient(allowSelfSigned);

  /// 测试注入的 HTTP client（生产为 null）；重绑 client 时透传。
  final http.Client? injectedHttpClient;

  final EmbyAddress address;
  final String deviceId;
  EmbyCredentials credentials;

  /// API 前缀探测结果：''（根路径）或 '/emby'；null = 未探测。
  String? apiPrefix;
  final bool allowSelfSigned;
  final http.Client _http;

  /// token 刷新/登录成功后回调（store 写回安全存储）。
  final Future<void> Function(EmbyCredentials)? onCredentialsChanged;

  static http.Client _defaultClient(bool allowSelfSigned) {
    if (!allowSelfSigned) return http.Client();
    // 自签证书：仅用户在编辑里明确打开时（默认关、UI 有风险提示）。
    final inner = HttpClient()
      ..badCertificateCallback = (cert, host, port) => true;
    return IOClient(inner);
  }

  String get baseUrl => address.baseUrl;
  String get apiBase => '$baseUrl${apiPrefix ?? ''}';
  bool get hasSession => credentials.hasSession;

  Map<String, String> _headers({bool auth = true, bool json = false}) {
    final token = credentials.accessToken;
    final authValue = StringBuffer(
      'MediaBrowser Client="LGP", Device="iPhone", '
      'DeviceId="$deviceId", Version="1.0.0"',
    );
    if (auth && token.isNotEmpty) authValue.write(', Token="$token"');
    return {
      'User-Agent': embyUserAgent,
      'X-Emby-Authorization': authValue.toString(),
      if (auth && token.isNotEmpty) 'X-Emby-Token': token,
      'Accept': 'application/json',
      if (json) 'Content-Type': 'application/json',
    };
  }

  /// 播放请求头：与 API 一致的身份/token/UA（LU 教训：不一致会被拒/黑屏）。
  Map<String, String> get playbackHeaders => {
    'User-Agent': embyUserAgent,
    if (credentials.accessToken.isNotEmpty)
      'X-Emby-Token': credentials.accessToken,
    'X-Emby-Authorization':
        'MediaBrowser Client="LGP", Device="iPhone", '
        'DeviceId="$deviceId", Version="1.0.0"'
        '${credentials.accessToken.isEmpty ? '' : ', Token="${credentials.accessToken}"'}',
  };

  Uri _uri(String path, [Map<String, String>? query]) {
    final uri = Uri.parse('$apiBase$path');
    return query == null || query.isEmpty
        ? uri
        : uri.replace(queryParameters: {...uri.queryParameters, ...query});
  }

  /// 把服务器返回的相对地址（DirectStreamUrl/TranscodingUrl/DeliveryUrl）
  /// 解析成绝对地址：相对路径挂在服务器根（反代路径内），并补 api_key。
  String resolveServerUrl(String url) {
    if (url.isEmpty) return url;
    String absolute;
    if (url.startsWith('http://') || url.startsWith('https://')) {
      absolute = url;
    } else if (url.startsWith('/')) {
      // 服务器返回的绝对路径通常已含 /emby；反代时要挂在反代路径下。
      final base = Uri.parse(baseUrl);
      final prefix = base.path; // 反代路径，如 /原域名
      absolute = url.startsWith('$prefix/')
          ? '${base.scheme}://${base.host}${base.hasPort ? ':${base.port}' : ''}$url'
          : '$baseUrl$url';
    } else {
      absolute = '$apiBase/$url';
    }
    final uri = Uri.parse(absolute);
    if (credentials.accessToken.isNotEmpty &&
        !uri.queryParameters.containsKey('api_key')) {
      return uri
          .replace(
            queryParameters: {
              ...uri.queryParameters,
              'api_key': credentials.accessToken,
            },
          )
          .toString();
    }
    return absolute;
  }

  String imageUrl(
    String itemId, {
    String type = 'Primary',
    int maxWidth = 500,
    String tag = '',
  }) {
    final q = <String, String>{
      'maxWidth': '$maxWidth',
      'quality': '90',
      if (tag.isNotEmpty) 'tag': tag,
    };
    return _uri('/Items/$itemId/Images/$type', q).toString();
  }

  Map<String, String> get imageHeaders => playbackHeaders;

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    bool auth = true,
    bool retryOn401 = true,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    http.Response resp;
    try {
      final uri = _uri(path, query);
      final headers = _headers(auth: auth, json: body != null);
      resp = switch (method) {
        'POST' =>
          await _http
              .post(uri, headers: headers, body: jsonEncode(body ?? {}))
              .timeout(timeout),
        'DELETE' => await _http.delete(uri, headers: headers).timeout(timeout),
        _ => await _http.get(uri, headers: headers).timeout(timeout),
      };
    } catch (e) {
      throw mapHttpError(e);
    }
    if (resp.statusCode == 401 && auth && retryOn401 && _canRelogin) {
      // token 过期：用安全存储里的密码自动重登一次再重试。
      await login(credentials.username, credentials.password);
      return _request(
        method,
        path,
        query: query,
        body: body,
        auth: auth,
        retryOn401: false,
        timeout: timeout,
      );
    }
    if (resp.statusCode >= 400) {
      throw statusError(resp.statusCode, resp.body);
    }
    if (resp.body.trim().isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(resp.bodyBytes));
    } on FormatException {
      throw const EmbyException(
        EmbyErrorKind.badResponse,
        '服务器返回的不是 Emby 数据：地址可能填错，或反代路径不对（反代要填代理地址 + 路径 /原域名）',
      );
    }
  }

  bool get _canRelogin =>
      credentials.username.isNotEmpty && credentials.password.isNotEmpty;

  Future<Map<String, dynamic>> _getMap(
    String path, {
    Map<String, String>? query,
    bool auth = true,
  }) async {
    final data = await _request('GET', path, query: query, auth: auth);
    if (data is Map) return data.cast<String, dynamic>();
    throw const EmbyException(EmbyErrorKind.badResponse, '服务器返回格式不对');
  }

  // ---- 连通 / 登录 ----

  /// 测试连接：探测 API 前缀（根路径优先，404/非 JSON 再试 /emby），
  /// 返回公开服务器信息。探测结果写入 [apiPrefix]。
  Future<EmbyServerInfo> testConnection() async {
    final candidates = apiPrefix != null ? [apiPrefix!] : ['', '/emby'];
    EmbyException? lastError;
    for (final prefix in candidates) {
      apiPrefix = prefix;
      try {
        final data = await _getMap('/System/Info/Public', auth: false);
        return EmbyServerInfo.fromJson(data);
      } on EmbyException catch (e) {
        lastError = e;
        // 连不上/证书/超时换前缀也没用，直接报。
        if (e.kind == EmbyErrorKind.unreachable ||
            e.kind == EmbyErrorKind.certificate ||
            e.kind == EmbyErrorKind.timeout) {
          rethrow;
        }
      }
    }
    apiPrefix = null;
    throw lastError ??
        const EmbyException(EmbyErrorKind.badResponse, '这不是 Emby 服务器');
  }

  Future<EmbyServerInfo> systemInfo() async =>
      EmbyServerInfo.fromJson(await _getMap('/System/Info'));

  /// 账号密码登录。密码只进安全存储（由回调落盘），不进日志。
  Future<EmbyCredentials> login(String username, String password) async {
    if (apiPrefix == null) await testConnection();
    final data = await _request(
      'POST',
      '/Users/AuthenticateByName',
      body: {'Username': username, 'Pw': password},
      auth: false,
      retryOn401: false,
    );
    return _applyAuthResult(data, username: username, password: password);
  }

  Future<EmbyCredentials> _applyAuthResult(
    dynamic data, {
    String username = '',
    String password = '',
  }) async {
    if (data is! Map) {
      throw const EmbyException(EmbyErrorKind.badResponse, '登录返回格式不对');
    }
    final j = data.cast<String, dynamic>();
    final user = (j['User'] as Map?)?.cast<String, dynamic>() ?? {};
    final token = '${j['AccessToken'] ?? ''}';
    final userId = '${user['Id'] ?? ''}';
    if (token.isEmpty || userId.isEmpty) {
      throw const EmbyException(
        EmbyErrorKind.unauthorized,
        '登录失败：服务器没返回会话，检查账号密码',
      );
    }
    credentials = credentials.copyWith(
      username: username.isNotEmpty ? username : '${user['Name'] ?? ''}',
      password: password.isNotEmpty ? password : credentials.password,
      accessToken: token,
      userId: userId,
      serverId: '${j['ServerId'] ?? credentials.serverId}',
    );
    await onCredentialsChanged?.call(credentials);
    return credentials;
  }

  // ---- Quick Connect ----

  Future<QuickConnectSession> quickConnectInitiate() async {
    if (apiPrefix == null) await testConnection();
    try {
      final data = await _request(
        'POST',
        '/QuickConnect/Initiate',
        body: {},
        auth: false,
        retryOn401: false,
      );
      if (data is Map) {
        final code = '${data['Code'] ?? ''}';
        final secret = '${data['Secret'] ?? ''}';
        if (code.isNotEmpty && secret.isNotEmpty) {
          return QuickConnectSession(code: code, secret: secret);
        }
      }
      throw const EmbyException(
        EmbyErrorKind.quickConnectDisabled,
        '服务器没开启 Quick Connect，请用账号密码登录',
      );
    } on EmbyException catch (e) {
      if (e.statusCode == 404 || e.statusCode == 403) {
        throw const EmbyException(
          EmbyErrorKind.quickConnectDisabled,
          '服务器没开启 Quick Connect，请用账号密码登录',
        );
      }
      rethrow;
    }
  }

  /// 轮询 Quick Connect 是否已在另一台设备确认；确认后换会话。
  /// 返回 true 表示登录完成。超时/取消由调用方控制。
  Future<bool> quickConnectPoll(String secret) async {
    final data = await _request(
      'GET',
      '/QuickConnect/Connect',
      query: {'secret': secret},
      auth: false,
      retryOn401: false,
    );
    final authenticated =
        data is Map && (data['Authenticated'] ?? false) == true;
    if (!authenticated) return false;
    final auth = await _request(
      'POST',
      '/Users/AuthenticateWithQuickConnect',
      body: {'Secret': secret},
      auth: false,
      retryOn401: false,
    );
    await _applyAuthResult(auth);
    return true;
  }

  Future<void> logout() async {
    try {
      await _request('POST', '/Sessions/Logout', body: {}, retryOn401: false);
    } catch (_) {
      // 登出失败不阻塞本地清理。
    }
    credentials = credentials.copyWith(accessToken: '', userId: '');
    await onCredentialsChanged?.call(credentials);
  }

  // ---- 媒体库浏览 ----

  String get _userId => credentials.userId;

  Future<List<EmbyView>> views() async {
    final data = await _getMap('/Users/$_userId/Views');
    return [
      for (final e in (data['Items'] as List? ?? const []))
        if (e is Map) EmbyView.fromJson(e.cast<String, dynamic>()),
    ];
  }

  static const _itemFields =
      'Overview,Genres,People,PrimaryImageAspectRatio,'
      'MediaSources,ChildCount,ProductionYear,CommunityRating,OfficialRating';

  Future<EmbyItemsPage> items({
    String? parentId,
    List<String>? includeTypes,
    String? searchTerm,
    String sortBy = 'SortName',
    bool sortDescending = false,
    int startIndex = 0,
    int limit = 60,
    bool? unplayedOnly,
    bool? favoriteOnly,
    int? year,
    double? minRating,
    bool recursive = true,
    String sourceId = '',
  }) async {
    final query = <String, String>{
      'Recursive': '$recursive',
      'SortBy': sortBy,
      'SortOrder': sortDescending ? 'Descending' : 'Ascending',
      'StartIndex': '$startIndex',
      'Limit': '$limit',
      'Fields': _itemFields,
      'EnableUserData': 'true',
      if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
      if (includeTypes != null && includeTypes.isNotEmpty)
        'IncludeItemTypes': includeTypes.join(','),
      if (searchTerm != null && searchTerm.isNotEmpty) 'SearchTerm': searchTerm,
      if (unplayedOnly == true) 'Filters': 'IsUnplayed',
      if (favoriteOnly == true) 'Filters': 'IsFavorite',
      if (year != null) 'Years': '$year',
      if (minRating != null) 'MinCommunityRating': '$minRating',
    };
    final data = await _getMap('/Users/$_userId/Items', query: query);
    return EmbyItemsPage([
      for (final e in (data['Items'] as List? ?? const []))
        if (e is Map)
          EmbyItem.fromJson(e.cast<String, dynamic>(), sourceId: sourceId),
    ], ((data['TotalRecordCount'] ?? 0) as num).toInt());
  }

  Future<List<EmbyItem>> resume({int limit = 20, String sourceId = ''}) async {
    final data = await _getMap(
      '/Users/$_userId/Items/Resume',
      query: {
        'Limit': '$limit',
        'MediaTypes': 'Video,Audio',
        'Fields': _itemFields,
        'EnableUserData': 'true',
      },
    );
    return _itemList(data, sourceId);
  }

  Future<List<EmbyItem>> nextUp({int limit = 20, String sourceId = ''}) async {
    final data = await _getMap(
      '/Shows/NextUp',
      query: {
        'UserId': _userId,
        'Limit': '$limit',
        'Fields': _itemFields,
        'EnableUserData': 'true',
      },
    );
    return _itemList(data, sourceId);
  }

  Future<List<EmbyItem>> latest({
    String? parentId,
    int limit = 16,
    String sourceId = '',
  }) async {
    final data = await _request(
      'GET',
      '/Users/$_userId/Items/Latest',
      query: {
        'Limit': '$limit',
        'Fields': _itemFields,
        'EnableUserData': 'true',
        if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
      },
    );
    if (data is List) {
      return [
        for (final e in data)
          if (e is Map)
            EmbyItem.fromJson(e.cast<String, dynamic>(), sourceId: sourceId),
      ];
    }
    return const [];
  }

  List<EmbyItem> _itemList(Map<String, dynamic> data, String sourceId) => [
    for (final e in (data['Items'] as List? ?? const []))
      if (e is Map)
        EmbyItem.fromJson(e.cast<String, dynamic>(), sourceId: sourceId),
  ];

  Future<EmbyItem> itemDetail(String itemId, {String sourceId = ''}) async {
    final data = await _getMap(
      '/Users/$_userId/Items/$itemId',
      query: {'Fields': _itemFields},
    );
    return EmbyItem.fromJson(data, sourceId: sourceId);
  }

  Future<List<EmbyItem>> seasons(
    String seriesId, {
    String sourceId = '',
  }) async {
    final data = await _getMap(
      '/Shows/$seriesId/Seasons',
      query: {
        'UserId': _userId,
        'Fields': _itemFields,
        'EnableUserData': 'true',
      },
    );
    return _itemList(data, sourceId);
  }

  Future<List<EmbyItem>> episodes(
    String seriesId, {
    String? seasonId,
    String sourceId = '',
  }) async {
    final data = await _getMap(
      '/Shows/$seriesId/Episodes',
      query: {
        'UserId': _userId,
        'Fields': _itemFields,
        'EnableUserData': 'true',
        if (seasonId != null && seasonId.isNotEmpty) 'SeasonId': seasonId,
      },
    );
    return _itemList(data, sourceId);
  }

  /// 直播频道（LiveTv 库）。电台频道同走这里，按分组名区分。
  Future<List<EmbyItem>> liveChannels({String sourceId = ''}) async {
    final data = await _getMap(
      '/LiveTv/Channels',
      query: {
        'UserId': _userId,
        'Fields': _itemFields,
        'EnableUserData': 'true',
      },
    );
    return _itemList(data, sourceId);
  }

  Future<EmbyItemsPage> search(
    String term, {
    int limit = 40,
    String sourceId = '',
  }) => items(
    searchTerm: term,
    includeTypes: const [
      'Movie',
      'Series',
      'Episode',
      'Audio',
      'MusicAlbum',
      'AudioBook',
      'LiveTvChannel',
    ],
    limit: limit,
    sourceId: sourceId,
  );

  Future<int> totalItemCount() async {
    final page = await items(
      includeTypes: const ['Movie', 'Series', 'Episode', 'Audio'],
      limit: 0,
    );
    return page.totalRecordCount;
  }

  // ---- 收藏 / 已看（真同步回服务器）----

  Future<void> setFavorite(String itemId, bool favorite) async {
    await _request(
      favorite ? 'POST' : 'DELETE',
      '/Users/$_userId/FavoriteItems/$itemId',
      body: favorite ? {} : null,
    );
  }

  Future<void> setPlayed(String itemId, bool played) async {
    await _request(
      played ? 'POST' : 'DELETE',
      '/Users/$_userId/PlayedItems/$itemId',
      body: played ? {} : null,
    );
  }

  // ---- 播放协商 ----

  Map<String, dynamic> _deviceProfile() => {
    'MaxStreamingBitrate': 120000000,
    'MaxStaticBitrate': 120000000,
    'MusicStreamingTranscodingBitrate': 320000,
    'DirectPlayProfiles': [
      {
        'Container': 'mp4,m4v,mov,mkv,webm,ts,m2ts,avi,flv,wmv',
        'Type': 'Video',
        'VideoCodec': 'h264,hevc,mpeg4,vp9,av1,mpeg2video',
        'AudioCodec': 'aac,mp3,ac3,eac3,dts,flac,opus,vorbis,pcm',
      },
      {'Container': 'mp3,flac,aac,m4a,ogg,wav,opus', 'Type': 'Audio'},
    ],
    'TranscodingProfiles': [
      {
        'Container': 'ts',
        'Type': 'Video',
        'Protocol': 'hls',
        'VideoCodec': 'h264',
        'AudioCodec': 'aac,mp3,ac3',
        'MaxAudioChannels': '6',
        'MinSegments': '1',
        'BreakOnNonKeyFrames': true,
      },
      {
        'Container': 'mp3',
        'Type': 'Audio',
        'Protocol': 'http',
        'AudioCodec': 'mp3',
        'MaxAudioChannels': '2',
      },
    ],
    'SubtitleProfiles': [
      {'Format': 'srt', 'Method': 'External'},
      {'Format': 'ass', 'Method': 'External'},
      {'Format': 'vtt', 'Method': 'External'},
      {'Format': 'srt', 'Method': 'Embed'},
      {'Format': 'ass', 'Method': 'Embed'},
      {'Format': 'pgssub', 'Method': 'Embed'},
    ],
  };

  /// PlaybackInfo 协商 → PlayRequest。
  /// 优先服务器返回的 DirectStreamUrl；其次 Static 直链（带会话 id）；
  /// 转码 TranscodingUrl 作兜底。字幕按优先语言选外挂轨。
  Future<EmbyPlayback> negotiatePlayback(
    EmbyItem item, {
    required String sourceId,
    String? mediaSourceId,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    String preferredSubtitle = 'followSource',
    Duration startPosition = Duration.zero,
  }) async {
    final data = await _request(
      'POST',
      '/Items/${item.id}/PlaybackInfo',
      query: {'UserId': _userId},
      body: {
        'DeviceProfile': _deviceProfile(),
        'MaxStreamingBitrate': 120000000,
        'StartTimeTicks': startPosition.inMicroseconds * 10,
        'EnableDirectPlay': true,
        'EnableDirectStream': true,
        'EnableTranscoding': true,
        'AllowVideoStreamCopy': true,
        'AllowAudioStreamCopy': true,
        'MediaSourceId': ?mediaSourceId,
        'AudioStreamIndex': ?audioStreamIndex,
        'SubtitleStreamIndex': ?subtitleStreamIndex,
      },
    );
    if (data is! Map) {
      throw const EmbyException(EmbyErrorKind.badResponse, '播放协商返回格式不对');
    }
    final j = data.cast<String, dynamic>();
    final playSessionId = '${j['PlaySessionId'] ?? ''}';
    final sources = [
      for (final e in (j['MediaSources'] as List? ?? const []))
        if (e is Map) EmbyMediaSource.fromJson(e.cast<String, dynamic>()),
    ];
    if (sources.isEmpty) {
      throw const EmbyException(
        EmbyErrorKind.notFound,
        '服务器没有给出可播放的媒体源（文件可能已离线）',
      );
    }
    final source = mediaSourceId == null
        ? sources.first
        : sources.where((s) => s.id == mediaSourceId).firstOrNull ??
              sources.first;

    // 外挂字幕：优先语言匹配，其次默认轨。
    final externalSubs = source.subtitleStreams
        .where((s) => s.isExternal && s.deliveryUrl.isNotEmpty)
        .toList();
    EmbyMediaStream? chosenSub;
    if (subtitleStreamIndex != null) {
      chosenSub = externalSubs
          .where((s) => s.index == subtitleStreamIndex)
          .firstOrNull;
    }
    chosenSub ??= pickPreferredSubtitle(externalSubs, preferredSubtitle);
    final subtitleUrls = [
      if (chosenSub != null && preferredSubtitle != 'off')
        resolveServerUrl(chosenSub.deliveryUrl),
    ];

    PlayRequest build(String url, String method) =>
        PlayRequest.direct(
          url,
          headers: playbackHeaders,
          title: item.isEpisode && item.seriesName.isNotEmpty
              ? item.seriesName
              : item.name,
          episodeName: item.isEpisode
              ? '${item.episodeLabel} ${item.name}'.trim()
              : item.name,
          sourceId: sourceId,
          vodId: item.id,
          poster: imageUrl(item.id, tag: item.primaryImageTag),
          isLive: item.isLiveChannel,
          startPosition: item.isLiveChannel ? Duration.zero : startPosition,
        ).copyWith(
          subtitleUrls: subtitleUrls,
          badgeText: source.badges.join(' · '),
          posterHeaders: imageHeaders,
        );

    // 直链：服务器返回优先；否则 Static 直链（带 MediaSourceId/PlaySessionId/api_key）。
    String? directUrl;
    var method = 'Transcode';
    if (source.directStreamUrl.isNotEmpty) {
      directUrl = resolveServerUrl(source.directStreamUrl);
      method = source.supportsDirectPlay ? 'DirectPlay' : 'DirectStream';
    } else if (source.supportsDirectPlay || source.supportsDirectStream) {
      final container = source.container.isEmpty ? 'mp4' : source.container;
      final isAudio = item.isAudio;
      directUrl = _uri(
        isAudio
            ? '/Audio/${item.id}/stream.$container'
            : '/Videos/${item.id}/stream.$container',
        {
          'Static': 'true',
          'MediaSourceId': source.id,
          if (playSessionId.isNotEmpty) 'PlaySessionId': playSessionId,
          'api_key': credentials.accessToken,
        },
      ).toString();
      method = source.supportsDirectPlay ? 'DirectPlay' : 'DirectStream';
    }

    PlayRequest? transcodeRequest;
    if (source.transcodingUrl.isNotEmpty) {
      transcodeRequest = build(
        resolveServerUrl(source.transcodingUrl),
        'Transcode',
      );
    }

    if (directUrl == null && transcodeRequest == null) {
      throw const EmbyException(
        EmbyErrorKind.notFound,
        '服务器不允许直链也没有给出转码地址，无法播放',
      );
    }
    return EmbyPlayback(
      request: directUrl != null ? build(directUrl, method) : transcodeRequest!,
      transcodeRequest: directUrl != null ? transcodeRequest : null,
      itemId: item.id,
      mediaSourceId: source.id,
      playSessionId: playSessionId,
      playMethod: directUrl != null ? method : 'Transcode',
      mediaSource: source,
    );
  }

  // ---- 进度上报 ----

  Future<void> reportPlaying(
    EmbyPlayback playback, {
    required Duration position,
    required bool isPaused,
    String? playMethod,
  }) => _report('/Sessions/Playing', playback, position, isPaused, playMethod);

  Future<void> reportProgress(
    EmbyPlayback playback, {
    required Duration position,
    required bool isPaused,
    String eventName = 'timeupdate',
    String? playMethod,
  }) => _report(
    '/Sessions/Playing/Progress',
    playback,
    position,
    isPaused,
    playMethod,
    eventName: eventName,
  );

  Future<void> reportStopped(
    EmbyPlayback playback, {
    required Duration position,
  }) async {
    try {
      await _request(
        'POST',
        '/Sessions/Playing/Stopped',
        body: {
          'ItemId': playback.itemId,
          'MediaSourceId': playback.mediaSourceId,
          'PlaySessionId': playback.playSessionId,
          'PositionTicks': position.inMicroseconds * 10,
        },
        retryOn401: false,
        timeout: const Duration(seconds: 8),
      );
    } catch (_) {
      // 停止上报失败不阻塞退出；本地历史已保存。
    }
  }

  Future<void> _report(
    String path,
    EmbyPlayback playback,
    Duration position,
    bool isPaused,
    String? playMethod, {
    String? eventName,
  }) async {
    try {
      await _request(
        'POST',
        path,
        body: {
          'ItemId': playback.itemId,
          'MediaSourceId': playback.mediaSourceId,
          'PlaySessionId': playback.playSessionId,
          'PositionTicks': position.inMicroseconds * 10,
          'CanSeek': true,
          'IsPaused': isPaused,
          'PlayMethod': playMethod ?? playback.playMethod,
          'EventName': ?eventName,
        },
        retryOn401: false,
        timeout: const Duration(seconds: 8),
      );
    } catch (_) {
      // 进度上报失败静默：不打断播放，本地历史兜底。
    }
  }
}

/// 按优先字幕设置挑外挂字幕轨（followSource=默认轨；off=不挑）。
EmbyMediaStream? pickPreferredSubtitle(
  List<EmbyMediaStream> subs,
  String preferred,
) {
  if (subs.isEmpty || preferred == 'off') return null;
  if (preferred == 'followSource') {
    return subs.where((s) => s.isDefault).firstOrNull ?? subs.first;
  }
  final keywords = switch (preferred) {
    'zh-Hans' => ['简', 'chs', 'zh-hans', 'zho', 'chi', 'simplified'],
    'zh-Hant' => ['繁', 'cht', 'zh-hant', 'traditional'],
    'zh' => ['中', 'zh', 'chs', 'cht', 'chi', 'zho'],
    'en' => ['en', 'eng', 'english'],
    'ja' => ['ja', 'jpn', 'japanese', '日'],
    'ko' => ['ko', 'kor', 'korean', '韩'],
    _ => <String>[],
  };
  for (final s in subs) {
    final hay = '${s.language} ${s.title}'.toLowerCase();
    if (keywords.any(hay.contains)) return s;
  }
  return subs.where((s) => s.isDefault).firstOrNull;
}
