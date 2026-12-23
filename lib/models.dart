/// 统一源模型与媒体模型。所有源类型都归一到 [SourceRecord]，
/// 历史/收藏/进度与源数据分离存储（见 store.dart 的 UserData）。
library;

enum SourceType {
  emby('Emby 服务器'),
  dbLibrary('db 片库'),
  tvbox('TVBox 影视源'),
  kazumi('Kazumi 规则'),
  webdav('WebDAV 挂载'),
  sftp('SFTP 挂载'),
  ftp('FTP 挂载'),
  live('直播频道'),
  pasteConfig('粘贴站点/配置'),
  html('HTML 网页'),
  localFile('本地文件'),
  localLiveFile('本地直播文件'),
  localFolder('本地文件夹'),
  zipPackage('ZIP 本地包'),
  codePy('Py 源'),
  codeJs('JS 源'),
  codePhp('PHP 源');

  const SourceType(this.label);
  final String label;

  static SourceType fromName(String? n) => SourceType.values.firstWhere(
    (e) => e.name == n,
    orElse: () => SourceType.pasteConfig,
  );
}

enum SourceOrigin {
  url('链接导入'),
  localFile('本地文件'),
  folderMount('文件夹挂载'),
  paste('粘贴文本');

  const SourceOrigin(this.label);
  final String label;

  static SourceOrigin fromName(String? n) => SourceOrigin.values.firstWhere(
    (e) => e.name == n,
    orElse: () => SourceOrigin.url,
  );
}

/// 源的接通状态：ready=已真接通可浏览/播放；draft=仅保存配置（如 SFTP 卡点草稿）。
enum SourceStatus { ready, draft, error }

class SourceRecord {
  SourceRecord({
    required this.id,
    required this.type,
    required this.name,
    required this.origin,
    this.location = '',
    this.enabled = true,
    this.isCurrent = false,
    this.autoUpdate = true,
    this.lastCheckedAt,
    this.latencyMs,
    this.itemCount = 0,
    this.categoryCount = 0,
    this.searchableCount = 0,
    this.status = SourceStatus.ready,
    this.statusNote = '',
    Map<String, dynamic>? config,
    DateTime? createdAt,
  }) : config = config ?? {},
       createdAt = createdAt ?? DateTime.now();

  final String id;
  SourceType type;
  String name;
  SourceOrigin origin;

  /// URL / 本地路径 / 粘贴文本摘要。凭据不放这里明文长期存（后续批次进 Keychain）。
  String location;
  bool enabled;
  bool isCurrent;
  bool autoUpdate;
  DateTime? lastCheckedAt;
  int? latencyMs;
  int itemCount;
  int categoryCount;
  int searchableCount;
  SourceStatus status;
  String statusNote;

  /// 类型专属配置：TVBox sites/lives、草稿表单字段、db 统计等。
  Map<String, dynamic> config;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.name,
    'name': name,
    'origin': origin.name,
    'location': location,
    'enabled': enabled,
    'isCurrent': isCurrent,
    'autoUpdate': autoUpdate,
    'lastCheckedAt': lastCheckedAt?.toIso8601String(),
    'latencyMs': latencyMs,
    'itemCount': itemCount,
    'categoryCount': categoryCount,
    'searchableCount': searchableCount,
    'status': status.name,
    'statusNote': statusNote,
    'config': config,
    'createdAt': createdAt.toIso8601String(),
  };

  factory SourceRecord.fromJson(Map<String, dynamic> j) => SourceRecord(
    id: j['id'] as String,
    type: SourceType.fromName(j['type'] as String?),
    name: (j['name'] ?? '') as String,
    origin: SourceOrigin.fromName(j['origin'] as String?),
    location: (j['location'] ?? '') as String,
    enabled: (j['enabled'] ?? true) as bool,
    isCurrent: (j['isCurrent'] ?? false) as bool,
    autoUpdate: (j['autoUpdate'] ?? true) as bool,
    lastCheckedAt: j['lastCheckedAt'] == null
        ? null
        : DateTime.tryParse(j['lastCheckedAt'] as String),
    latencyMs: (j['latencyMs'] as num?)?.toInt(),
    itemCount: ((j['itemCount'] ?? 0) as num).toInt(),
    categoryCount: ((j['categoryCount'] ?? 0) as num).toInt(),
    searchableCount: ((j['searchableCount'] ?? 0) as num).toInt(),
    status: SourceStatus.values.firstWhere(
      (e) => e.name == j['status'],
      orElse: () => SourceStatus.ready,
    ),
    statusNote: (j['statusNote'] ?? '') as String,
    config: Map<String, dynamic>.from((j['config'] ?? {}) as Map),
    createdAt: DateTime.tryParse((j['createdAt'] ?? '') as String),
  );

  SourceRecord copy() => SourceRecord.fromJson(toJson());
}

/// db 片库 / 通用影视条目。
class MediaItem {
  const MediaItem({
    required this.vodId,
    required this.title,
    this.pic = '',
    this.playUrl = '',
    this.vodPlayUrl = '',
    this.playFrom = '',
    this.content = '',
    this.typeName = '',
    this.year = '',
    this.remarks = '',
    this.contentType = 'video',
    this.sourceId = '',
    this.picHeaders = const {},
  });

  final String vodId;
  final String title;
  final String pic;

  /// 直达播放地址（db 里通常是第一集 m3u8）。
  final String playUrl;

  /// 选集串：name$url#name$url，$$$ 分线路。
  final String vodPlayUrl;

  /// 线路名串：vod_play_from，$$$ 分隔，与 vodPlayUrl 线路一一对应。
  final String playFrom;
  final String content;
  final String typeName;
  final String year;
  final String remarks;
  final String contentType;
  final String sourceId;

  /// 海报请求头（Emby 需要 token；不落盘）。
  final Map<String, String> picHeaders;

  String get userKey => '$sourceId:$vodId';

  Map<String, dynamic> toJson() => {
    'vod_id': vodId,
    'title': title,
    'vod_pic': pic,
    'play_url': playUrl,
    'vod_play_url': vodPlayUrl,
    'vod_play_from': playFrom,
    'vod_content': content,
    'type_name': typeName,
    'vod_year': year,
    'vod_remarks': remarks,
    'content_type': contentType,
    'source_id': sourceId,
  };

  factory MediaItem.fromRow(Map<String, Object?> r, {String sourceId = ''}) =>
      MediaItem(
        vodId: '${r['vod_id'] ?? ''}',
        title: '${r['title'] ?? ''}',
        pic: '${r['vod_pic'] ?? ''}',
        playUrl: '${r['play_url'] ?? ''}',
        vodPlayUrl: '${r['vod_play_url'] ?? ''}',
        playFrom: '${r['vod_play_from'] ?? ''}',
        content: '${r['vod_content'] ?? ''}',
        typeName: '${r['type_name'] ?? ''}',
        year: '${r['vod_year'] ?? ''}',
        remarks: '${r['vod_remarks'] ?? ''}',
        contentType: '${r['content_type'] ?? 'video'}',
        sourceId: sourceId.isNotEmpty ? sourceId : '${r['source_id'] ?? ''}',
      );

  factory MediaItem.fromJson(Map<String, dynamic> j) =>
      MediaItem.fromRow(j.cast<String, Object?>());

  bool sameContentAs(MediaItem o) =>
      title == o.title &&
      pic == o.pic &&
      playUrl == o.playUrl &&
      vodPlayUrl == o.vodPlayUrl &&
      remarks == o.remarks &&
      typeName == o.typeName;
}

class LiveChannel {
  const LiveChannel({
    required this.name,
    required this.url,
    this.group = '未分组',
    this.logo = '',
    this.tvgId = '',
    this.sourceId = '',
    this.catchupSource = '',
    this.catchupDays = 0,
  });
  final String name;
  final String url;
  final String group;
  final String logo;
  final String tvgId;
  final String sourceId;

  /// M3U catchup-source 回看模板（空 = 源不支持回看）。
  final String catchupSource;

  /// M3U catchup-days（可回看天数，0 = 未声明）。
  final int catchupDays;

  Map<String, dynamic> toJson() => {
    'name': name,
    'url': url,
    'group': group,
    'logo': logo,
    'tvgId': tvgId,
    'sourceId': sourceId,
    'catchupSource': catchupSource,
    'catchupDays': catchupDays,
  };
  factory LiveChannel.fromJson(Map<String, dynamic> j) => LiveChannel(
    name: (j['name'] ?? '') as String,
    url: (j['url'] ?? '') as String,
    group: (j['group'] ?? '未分组') as String,
    logo: (j['logo'] ?? '') as String,
    tvgId: (j['tvgId'] ?? '') as String,
    sourceId: (j['sourceId'] ?? '') as String,
    catchupSource: (j['catchupSource'] ?? '') as String,
    catchupDays: ((j['catchupDays'] ?? 0) as num).toInt(),
  );
}

class TvSite {
  const TvSite({
    required this.key,
    required this.name,
    required this.api,
    this.type = 1,
    this.searchable = true,
    this.quickSearch = false,
    this.ext = '',
    this.jar = '',
  });
  final String key;
  final String name;
  final String api;

  /// TVBox site type：0=XML CMS，1=JSON CMS，3=自定义 spider，4=远程。
  final int type;
  final bool searchable;
  final bool quickSearch;
  final String ext;

  /// 站点自带 spider jar（Android 字节码，iOS 不能运行，见 tvbox_cms）。
  final String jar;

  bool get isCms => type == 0 || type == 1;

  Map<String, dynamic> toJson() => {
    'key': key,
    'name': name,
    'api': api,
    'type': type,
    'searchable': searchable,
    'quickSearch': quickSearch,
    'ext': ext,
    'jar': jar,
  };
  factory TvSite.fromJson(Map<String, dynamic> j) => TvSite(
    key: '${j['key'] ?? ''}',
    name: '${j['name'] ?? j['key'] ?? ''}',
    api: '${j['api'] ?? ''}',
    type: ((j['type'] ?? 1) as num).toInt(),
    searchable: (j['searchable'] ?? 1) == 1 || j['searchable'] == true,
    quickSearch: (j['quickSearch'] ?? 0) == 1 || j['quickSearch'] == true,
    ext: j['ext'] is String ? j['ext'] as String : '',
    jar: j['jar'] is String ? j['jar'] as String : '',
  );
}

class HistoryEntry {
  HistoryEntry({
    required this.userKey,
    required this.title,
    required this.sourceId,
    this.vodId = '',
    this.episodeName = '',
    this.positionSec = 0,
    this.durationSec = 0,
    this.poster = '',
    this.locator = '',
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now();

  final String userKey;
  String title;
  final String sourceId;
  String vodId;
  String episodeName;
  int positionSec;
  int durationSec;
  String poster;

  /// 源内定位（WebDAV 文件 href 等），继续观看找回条目用。
  String locator;
  DateTime updatedAt;

  double get progress =>
      durationSec > 0 ? (positionSec / durationSec).clamp(0, 1) : 0;

  Map<String, dynamic> toJson() => {
    'userKey': userKey,
    'title': title,
    'sourceId': sourceId,
    'vodId': vodId,
    'episodeName': episodeName,
    'positionSec': positionSec,
    'durationSec': durationSec,
    'poster': poster,
    'locator': locator,
    'updatedAt': updatedAt.toIso8601String(),
  };
  factory HistoryEntry.fromJson(Map<String, dynamic> j) => HistoryEntry(
    userKey: (j['userKey'] ?? '') as String,
    title: (j['title'] ?? '') as String,
    sourceId: (j['sourceId'] ?? '') as String,
    vodId: (j['vodId'] ?? '') as String,
    episodeName: (j['episodeName'] ?? '') as String,
    positionSec: ((j['positionSec'] ?? 0) as num).toInt(),
    durationSec: ((j['durationSec'] ?? 0) as num).toInt(),
    poster: (j['poster'] ?? '') as String,
    locator: (j['locator'] ?? '') as String,
    updatedAt: DateTime.tryParse((j['updatedAt'] ?? '') as String),
  );
}
