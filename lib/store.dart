/// 应用状态与本地持久化。
/// - 源记录 sources.json；db 片库条目 items_ID.json；
///   直播频道 channels_ID.json；TVBox 站点存源 config。
/// - 用户数据 userdata.json（历史/收藏/进度）与源数据完全分离，
///   源更新合并不会丢记录。
/// - 设置 settings.json（玻璃开关/深浅/默认内核/兜底顺序/播放方向）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'emby.dart';
import 'ftp.dart';
import 'html_source.dart';
import 'local_import.dart';
import 'tmdb.dart';
import 'webdav.dart';
import 'models.dart';
import 'parsers.dart';

enum PlayerEngineId {
  mpv('MPV', '兼容格式最广，支持 PGS/ASS 字幕'),
  avplayer('AVPlayer', 'Apple 原生，HDR/杜比视界'),
  mdk('MDK', 'libmdk，低开销 FFmpeg 软解'),
  ksplayer('KSPlayer', 'FFmpeg，MKV/多音轨/内封字幕，硬/软解可切换');

  const PlayerEngineId(this.label, this.description);
  final String label;
  final String description;

  /// 已真接通的内核；MDK/KSPlayer 为接口占位，面板标注待接通。
  bool get isWired => this == mpv || this == avplayer;

  static PlayerEngineId fromName(String? n) => PlayerEngineId.values.firstWhere(
    (e) => e.name == n,
    orElse: () => PlayerEngineId.mpv,
  );
}

/// 全量设置模型（Clara 14 张设置截图逐项落盘，见 docs/settings-spec.md）。
/// 所有字段持久化；受限未接的项在 UI 明确标注原因，不做假开关。
class AppSettings {
  AppSettings({
    this.glassEnabled = true,
    this.darkMode = true,
    this.defaultEngine = PlayerEngineId.mpv,
    List<PlayerEngineId>? fallbackOrder,
    this.autoFallback = true,
    this.enterOrientation = 'landscape',
    this.hardwareDecode = true,
    // 搜索与输入
    this.platformListLayout = 'topRow',
    this.aggregateSearch = false,
    this.aggregateScope = 'tvboxPy',
    this.remoteKeyboard = false,
    // 组件
    Map<String, bool>? componentReposEnabled,
    Map<String, bool>? componentDataSourcesEnabled,
    List<String>? customPages,
    List<Map<String, dynamic>>? customPageDefs,
    List<Map<String, dynamic>>? importedComponents,
    this.homeComponentPageId = '',
    // 外观
    this.appearanceMode = 'auto',
    this.accentColorValue = 0xFFE5484D,
    this.customBackground = '',
    this.language = 'zh-CN',
    this.fontScale = 1.0,
    this.wheelchairLoading = true,
    this.adaptiveColor = false,
    List<String>? myPageOrder,
    this.tvMode = 'auto',
    this.autoRotate = true,
    this.hideStatusBar = false,
    // 首页与导航
    this.navStyle = 'glass',
    List<String>? navEntries,
    this.homeLayout = 'categories',
    this.homePlatformNameLimit = 10,
    this.homeCarousel = true,
    this.secondMediaPage = true,
    // 播放
    Map<String, dynamic>? kernelSettings,
    this.autoSwitchLineSource = false,
    this.removeM3u8Ads = true,
    this.playerButtonStyle = 'text',
    List<String>? playerButtonOrder,
    Map<String, String>? playerButtonPositions,
    this.browserUa = '',
    this.backgroundPlay = true,
    this.gestureSidesSwapped = false,
    this.swipeEpisode = false,
    this.twoFingerSwipeEpisode = false,
    this.danmakuDefaultShow = true,
    this.danmakuOpacity = 0.85,
    this.danmakuFontSize = 18.0,
    this.defaultRate = 1.0,
    this.osdScale = 1.0,
    this.longPressRate = 2.0,
    this.playbackBrightnessMode = 'system',
    Map<String, double>? brightnessBySource,
    this.detailEpisodeTap = 'smallWindow',
    this.preferredSubtitle = 'followSource',
    this.shortDramaPreload = false,
    this.preloadLimitMinutes = 5,
    // 弹幕源
    List<Map<String, dynamic>>? danmakuSources,
    // 媒体徽章
    this.badgeEnabled = true,
    this.badgeInPlayer = true,
    this.badgeFollowControls = true,
    this.badgeInCards = true,
    this.badgePack = 'builtin',
    List<String>? importedBadgePacks,
    // TMDB
    this.tmdbApiBase = 'https://api.themoviedb.org/3',
    this.tmdbApiKey = '',
    this.tmdbApiProxy = '',
    this.tmdbImageProxy = '',
    this.tmdbScrapeEnabled = true,
    this.tmdbLanguageRegion = 'zh-CN',
    this.posterVideoSource = 'tmdb',
    this.videoPreviewFirst = true,
    this.homeTmdbData = false,
  }) : fallbackOrder =
           fallbackOrder ?? [PlayerEngineId.mpv, PlayerEngineId.avplayer],
       componentReposEnabled =
           componentReposEnabled ??
           {'douban': true, 'tmdb': true, 'bangumi': true, 'mikan': true},
       componentDataSourcesEnabled = componentDataSourcesEnabled ?? {},
       customPages = customPages ?? [],
       customPageDefs = customPageDefs ?? [],
       importedComponents = importedComponents ?? [],
       myPageOrder = myPageOrder ?? ['收藏', '追剧', '历史'],
       navEntries =
           navEntries ?? ['home', 'discover', 'resources', 'live', 'settings'],
       kernelSettings = kernelSettings ?? {},
       playerButtonOrder =
           playerButtonOrder ?? ['rate', 'episodes', 'tracks', 'kernel'],
       playerButtonPositions =
           playerButtonPositions ??
           {
             'rate': 'bottom',
             'episodes': 'bottom',
             'tracks': 'bottom',
             'kernel': 'top',
           },
       brightnessBySource = brightnessBySource ?? {},
       danmakuSources = danmakuSources ?? [],
       importedBadgePacks = importedBadgePacks ?? [];

  bool glassEnabled;
  bool darkMode;
  PlayerEngineId defaultEngine;
  List<PlayerEngineId> fallbackOrder;

  /// 播放失败/无画面自动切换内核（下一集仍用默认内核）。
  bool autoFallback;
  String enterOrientation;
  bool hardwareDecode;

  // 搜索与输入
  String platformListLayout;
  bool aggregateSearch;

  /// emby / tvboxPy：只聚合与当前资源同类。
  String aggregateScope;
  bool remoteKeyboard;

  // 组件
  Map<String, bool> componentReposEnabled;

  /// 内置数据源逐个启停（key 为数据源 id，缺省启用）。
  Map<String, bool> componentDataSourcesEnabled;
  List<String> customPages;

  /// 自定义页面定义（CustomPageDef 的 JSON，见 components.dart）。
  List<Map<String, dynamic>> customPageDefs;
  List<Map<String, dynamic>> importedComponents;

  /// 首页当前渲染的自定义组件页面 id（空 = 不渲染组件区）。
  String homeComponentPageId;

  // 外观
  String appearanceMode;
  int accentColorValue;
  String customBackground;
  String language;
  double fontScale;
  bool wheelchairLoading;
  bool adaptiveColor;
  List<String> myPageOrder;
  String tvMode;
  bool autoRotate;
  bool hideStatusBar;

  // 首页与导航
  String navStyle;
  List<String> navEntries;
  String homeLayout;
  int homePlatformNameLimit;
  bool homeCarousel;
  bool secondMediaPage;

  // 播放
  Map<String, dynamic> kernelSettings;
  bool autoSwitchLineSource;
  bool removeM3u8Ads;
  String playerButtonStyle;
  List<String> playerButtonOrder;
  Map<String, String> playerButtonPositions;
  String browserUa;
  bool backgroundPlay;
  bool gestureSidesSwapped;
  bool swipeEpisode;
  bool twoFingerSwipeEpisode;
  bool danmakuDefaultShow;
  double danmakuOpacity;
  double danmakuFontSize;
  double defaultRate;
  double osdScale;
  double longPressRate;
  String playbackBrightnessMode;
  Map<String, double> brightnessBySource;
  String detailEpisodeTap;
  String preferredSubtitle;
  bool shortDramaPreload;
  int preloadLimitMinutes;

  // 弹幕源
  List<Map<String, dynamic>> danmakuSources;

  // 媒体徽章
  bool badgeEnabled;
  bool badgeInPlayer;
  bool badgeFollowControls;
  bool badgeInCards;
  String badgePack;
  List<String> importedBadgePacks;

  // TMDB（Key 只进 Keychain，禁止写进代码/文档/汇报/settings.json）
  String tmdbApiBase;
  String tmdbApiKey;
  String tmdbApiProxy;
  String tmdbImageProxy;
  bool tmdbScrapeEnabled;
  String tmdbLanguageRegion;
  String posterVideoSource;
  bool videoPreviewFirst;
  bool homeTmdbData;

  Map<String, dynamic> toJson() => {
    'glassEnabled': glassEnabled,
    'darkMode': darkMode,
    'defaultEngine': defaultEngine.name,
    'fallbackOrder': fallbackOrder.map((e) => e.name).toList(),
    'autoFallback': autoFallback,
    'enterOrientation': enterOrientation,
    'hardwareDecode': hardwareDecode,
    'platformListLayout': platformListLayout,
    'aggregateSearch': aggregateSearch,
    'aggregateScope': aggregateScope,
    'remoteKeyboard': remoteKeyboard,
    'componentReposEnabled': componentReposEnabled,
    'componentDataSourcesEnabled': componentDataSourcesEnabled,
    'customPages': customPages,
    'customPageDefs': customPageDefs,
    'importedComponents': importedComponents,
    'homeComponentPageId': homeComponentPageId,
    'appearanceMode': appearanceMode,
    'accentColorValue': accentColorValue,
    'customBackground': customBackground,
    'language': language,
    'fontScale': fontScale,
    'wheelchairLoading': wheelchairLoading,
    'adaptiveColor': adaptiveColor,
    'myPageOrder': myPageOrder,
    'tvMode': tvMode,
    'autoRotate': autoRotate,
    'hideStatusBar': hideStatusBar,
    'navStyle': navStyle,
    'navEntries': navEntries,
    'homeLayout': homeLayout,
    'homePlatformNameLimit': homePlatformNameLimit,
    'homeCarousel': homeCarousel,
    'secondMediaPage': secondMediaPage,
    'kernelSettings': kernelSettings,
    'autoSwitchLineSource': autoSwitchLineSource,
    'removeM3u8Ads': removeM3u8Ads,
    'playerButtonStyle': playerButtonStyle,
    'playerButtonOrder': playerButtonOrder,
    'playerButtonPositions': playerButtonPositions,
    'browserUa': browserUa,
    'backgroundPlay': backgroundPlay,
    'gestureSidesSwapped': gestureSidesSwapped,
    'swipeEpisode': swipeEpisode,
    'twoFingerSwipeEpisode': twoFingerSwipeEpisode,
    'danmakuDefaultShow': danmakuDefaultShow,
    'danmakuOpacity': danmakuOpacity,
    'danmakuFontSize': danmakuFontSize,
    'defaultRate': defaultRate,
    'osdScale': osdScale,
    'longPressRate': longPressRate,
    'playbackBrightnessMode': playbackBrightnessMode,
    'brightnessBySource': brightnessBySource,
    'detailEpisodeTap': detailEpisodeTap,
    'preferredSubtitle': preferredSubtitle,
    'shortDramaPreload': shortDramaPreload,
    'preloadLimitMinutes': preloadLimitMinutes,
    'danmakuSources': danmakuSources,
    'badgeEnabled': badgeEnabled,
    'badgeInPlayer': badgeInPlayer,
    'badgeFollowControls': badgeFollowControls,
    'badgeInCards': badgeInCards,
    'badgePack': badgePack,
    'importedBadgePacks': importedBadgePacks,
    'tmdbApiBase': tmdbApiBase,
    // tmdbApiKey 只进 Keychain，不写 settings.json。
    'tmdbApiProxy': tmdbApiProxy,
    'tmdbImageProxy': tmdbImageProxy,
    'tmdbScrapeEnabled': tmdbScrapeEnabled,
    'tmdbLanguageRegion': tmdbLanguageRegion,
    'posterVideoSource': posterVideoSource,
    'videoPreviewFirst': videoPreviewFirst,
    'homeTmdbData': homeTmdbData,
  };

  factory AppSettings.fromJson(Map<String, dynamic> j) {
    List<String> strList(String key, List<String> fallback) =>
        j[key] is List ? [for (final e in j[key] as List) '$e'] : fallback;
    List<Map<String, dynamic>> mapList(String key) => j[key] is List
        ? [
            for (final e in j[key] as List)
              if (e is Map) e.cast<String, dynamic>(),
          ]
        : [];
    return AppSettings(
      glassEnabled: (j['glassEnabled'] ?? true) as bool,
      darkMode: (j['darkMode'] ?? true) as bool,
      defaultEngine: PlayerEngineId.fromName(j['defaultEngine'] as String?),
      fallbackOrder: [
        for (final e in (j['fallbackOrder'] as List? ?? const []))
          PlayerEngineId.fromName('$e'),
      ],
      autoFallback: (j['autoFallback'] ?? true) as bool,
      enterOrientation: (j['enterOrientation'] ?? 'landscape') as String,
      hardwareDecode: (j['hardwareDecode'] ?? true) as bool,
      platformListLayout: (j['platformListLayout'] ?? 'topRow') as String,
      aggregateSearch: (j['aggregateSearch'] ?? false) as bool,
      aggregateScope: (j['aggregateScope'] ?? 'tvboxPy') as String,
      remoteKeyboard: (j['remoteKeyboard'] ?? false) as bool,
      componentReposEnabled: j['componentReposEnabled'] is Map
          ? (j['componentReposEnabled'] as Map).map(
              (k, v) => MapEntry('$k', v == true),
            )
          : null,
      componentDataSourcesEnabled: j['componentDataSourcesEnabled'] is Map
          ? (j['componentDataSourcesEnabled'] as Map).map(
              (k, v) => MapEntry('$k', v == true),
            )
          : null,
      customPages: strList('customPages', []),
      customPageDefs: mapList('customPageDefs'),
      importedComponents: mapList('importedComponents'),
      homeComponentPageId: (j['homeComponentPageId'] ?? '') as String,
      appearanceMode: (j['appearanceMode'] ?? 'auto') as String,
      accentColorValue: ((j['accentColorValue'] ?? 0xFFE5484D) as num).toInt(),
      customBackground: (j['customBackground'] ?? '') as String,
      language: (j['language'] ?? 'zh-CN') as String,
      fontScale: ((j['fontScale'] ?? 1.0) as num).toDouble(),
      wheelchairLoading: (j['wheelchairLoading'] ?? true) as bool,
      adaptiveColor: (j['adaptiveColor'] ?? false) as bool,
      myPageOrder: strList('myPageOrder', ['收藏', '追剧', '历史']),
      tvMode: (j['tvMode'] ?? 'auto') as String,
      autoRotate: (j['autoRotate'] ?? true) as bool,
      hideStatusBar: (j['hideStatusBar'] ?? false) as bool,
      navStyle: (j['navStyle'] ?? 'glass') as String,
      navEntries: strList('navEntries', [
        'home',
        'discover',
        'resources',
        'live',
        'settings',
      ]),
      homeLayout: (j['homeLayout'] ?? 'categories') as String,
      homePlatformNameLimit: ((j['homePlatformNameLimit'] ?? 10) as num)
          .toInt(),
      homeCarousel: (j['homeCarousel'] ?? true) as bool,
      secondMediaPage: (j['secondMediaPage'] ?? true) as bool,
      kernelSettings: j['kernelSettings'] is Map
          ? (j['kernelSettings'] as Map).cast<String, dynamic>()
          : null,
      autoSwitchLineSource: (j['autoSwitchLineSource'] ?? false) as bool,
      removeM3u8Ads: (j['removeM3u8Ads'] ?? true) as bool,
      playerButtonStyle: (j['playerButtonStyle'] ?? 'text') as String,
      playerButtonOrder: strList('playerButtonOrder', [
        'rate',
        'episodes',
        'tracks',
        'kernel',
      ]),
      playerButtonPositions: j['playerButtonPositions'] is Map
          ? (j['playerButtonPositions'] as Map).map(
              (k, v) => MapEntry('$k', '$v'),
            )
          : null,
      browserUa: (j['browserUa'] ?? '') as String,
      backgroundPlay: (j['backgroundPlay'] ?? true) as bool,
      gestureSidesSwapped: (j['gestureSidesSwapped'] ?? false) as bool,
      swipeEpisode: (j['swipeEpisode'] ?? false) as bool,
      twoFingerSwipeEpisode: (j['twoFingerSwipeEpisode'] ?? false) as bool,
      danmakuDefaultShow: (j['danmakuDefaultShow'] ?? true) as bool,
      danmakuOpacity: ((j['danmakuOpacity'] ?? 0.85) as num).toDouble(),
      danmakuFontSize: ((j['danmakuFontSize'] ?? 18.0) as num).toDouble(),
      defaultRate: ((j['defaultRate'] ?? 1.0) as num).toDouble(),
      osdScale: ((j['osdScale'] ?? 1.0) as num).toDouble(),
      longPressRate: ((j['longPressRate'] ?? 2.0) as num).toDouble(),
      playbackBrightnessMode:
          (j['playbackBrightnessMode'] ?? 'system') as String,
      brightnessBySource: j['brightnessBySource'] is Map
          ? (j['brightnessBySource'] as Map).map(
              (k, v) => MapEntry('$k', (v as num).toDouble()),
            )
          : null,
      detailEpisodeTap: (j['detailEpisodeTap'] ?? 'smallWindow') as String,
      preferredSubtitle: (j['preferredSubtitle'] ?? 'followSource') as String,
      shortDramaPreload: (j['shortDramaPreload'] ?? false) as bool,
      preloadLimitMinutes: ((j['preloadLimitMinutes'] ?? 5) as num).toInt(),
      danmakuSources: mapList('danmakuSources'),
      badgeEnabled: (j['badgeEnabled'] ?? true) as bool,
      badgeInPlayer: (j['badgeInPlayer'] ?? true) as bool,
      badgeFollowControls: (j['badgeFollowControls'] ?? true) as bool,
      badgeInCards: (j['badgeInCards'] ?? true) as bool,
      badgePack: (j['badgePack'] ?? 'builtin') as String,
      importedBadgePacks: strList('importedBadgePacks', []),
      tmdbApiBase:
          (j['tmdbApiBase'] ?? 'https://api.themoviedb.org/3') as String,
      tmdbApiKey: (j['tmdbApiKey'] ?? '') as String,
      tmdbApiProxy: (j['tmdbApiProxy'] ?? '') as String,
      tmdbImageProxy: (j['tmdbImageProxy'] ?? '') as String,
      tmdbScrapeEnabled: (j['tmdbScrapeEnabled'] ?? true) as bool,
      tmdbLanguageRegion: (j['tmdbLanguageRegion'] ?? 'zh-CN') as String,
      posterVideoSource: (j['posterVideoSource'] ?? 'tmdb') as String,
      videoPreviewFirst: (j['videoPreviewFirst'] ?? true) as bool,
      homeTmdbData: (j['homeTmdbData'] ?? false) as bool,
    );
  }
}

class UserData {
  UserData({Set<String>? favorites, List<HistoryEntry>? history})
    : favorites = favorites ?? {},
      history = history ?? [];

  /// userKey = sourceId:vodId。
  final Set<String> favorites;
  final List<HistoryEntry> history;

  Map<String, dynamic> toJson() => {
    'favorites': favorites.toList(),
    'history': history.map((e) => e.toJson()).toList(),
  };
  factory UserData.fromJson(Map<String, dynamic> j) => UserData(
    favorites: {for (final e in (j['favorites'] as List? ?? const [])) '$e'},
    history: [
      for (final e in (j['history'] as List? ?? const []))
        if (e is Map) HistoryEntry.fromJson(e.cast<String, dynamic>()),
    ],
  );
}

class AppStore extends ChangeNotifier {
  AppStore({this._baseDir, SecretStore? secretStore, http.Client? httpClient})
    : secretStore = secretStore ?? const KeychainSecretStore(),
      injectedHttpClient = httpClient;

  /// 测试注入的 HTTP client（WebDAV/TMDB mock 用；生产为 null）。
  final http.Client? injectedHttpClient;

  /// 凭据安全存储（Keychain）；测试可注入内存实现。
  final SecretStore secretStore;

  /// Emby 客户端缓存（sourceId → client），凭据只在内存与 Keychain。
  final Map<String, EmbyClient> _embyClients = {};

  /// WebDAV 客户端缓存，凭据只在内存与 Keychain。
  final Map<String, WebDavClient> _webDavClients = {};

  /// FTP 客户端缓存，密码只在内存与 Keychain。
  final Map<String, FtpClient> _ftpClients = {};

  /// FTP 本地播放代理缓存（sourceId → proxy）。
  final Map<String, FtpHttpProxy> _ftpProxies = {};

  /// TMDB 刮削缓存（key 见 tmdbCacheKey），落盘 tmdb_cache.json。
  final Map<String, TmdbCacheEntry> tmdbCache = {};

  Directory? _baseDir;
  bool loaded = false;
  AppSettings settings = AppSettings();
  UserData userData = UserData();
  List<SourceRecord> sources = [];

  /// sourceId 对应 db 片库条目（内存缓存，落盘 items_ID.json）。
  final Map<String, List<MediaItem>> libraryItems = {};

  /// sourceId 对应直播频道。
  final Map<String, List<LiveChannel>> liveChannels = {};

  Future<Directory> _dir() async {
    _baseDir ??= await getApplicationDocumentsDirectory();
    return _baseDir!;
  }

  Future<File> _file(String name) async =>
      File(p.join((await _dir()).path, name));

  /// 应用文档目录（本地导入/ZIP 解压/FTP 字幕缓存落这里）。
  Future<Directory> appDocsDir() => _dir();

  Future<void> load() async {
    try {
      final s = await _readJson('settings.json');
      if (s != null) settings = AppSettings.fromJson(s);
      // TMDB Key 迁移：旧版 settings.json 里的 Key 搬进 Keychain 后清掉。
      final storedKey = await secretStore.read('tmdb_api_key');
      if (storedKey != null && storedKey.isNotEmpty) {
        settings.tmdbApiKey = storedKey;
      } else if (settings.tmdbApiKey.isNotEmpty) {
        await secretStore.write('tmdb_api_key', settings.tmdbApiKey);
      }
      if (s != null && (s['tmdbApiKey'] as String? ?? '').isNotEmpty) {
        await _writeJson('settings.json', settings.toJson());
      }
      final cache = await _readJson('tmdb_cache.json');
      if (cache != null) {
        for (final e in cache.values) {
          if (e is Map) {
            final entry = TmdbCacheEntry.fromJson(e.cast<String, dynamic>());
            tmdbCache[entry.key] = entry;
          }
        }
      }
      final u = await _readJson('userdata.json');
      if (u != null) userData = UserData.fromJson(u);
      final src = await _readJsonList('sources.json');
      sources = [
        for (final e in src)
          if (e is Map) SourceRecord.fromJson(e.cast<String, dynamic>()),
      ];
      for (final source in sources) {
        if (source.type == SourceType.dbLibrary) {
          final items = await _readJsonList('items_${source.id}.json');
          libraryItems[source.id] = [
            for (final e in items)
              if (e is Map) MediaItem.fromJson(e.cast<String, dynamic>()),
          ];
        }
        if (source.type == SourceType.live) {
          final ch = await _readJsonList('channels_${source.id}.json');
          liveChannels[source.id] = [
            for (final e in ch)
              if (e is Map) LiveChannel.fromJson(e.cast<String, dynamic>()),
          ];
        }
      }
      for (final source in sources.where((e) => e.type == SourceType.emby)) {
        await _restoreEmbyClient(source);
      }
      for (final source in sources.where((e) => e.type == SourceType.webdav)) {
        await _restoreWebDavClient(source);
      }
      for (final source in sources.where((e) => e.type == SourceType.ftp)) {
        await _restoreFtpClient(source);
      }
      // 本地文件夹挂载：用安全书签恢复访问（书签存 config，路径可能已变）。
      for (final source in sources.where(
        (e) => e.type == SourceType.localFolder,
      )) {
        final bookmark = source.config['bookmark'] as String? ?? '';
        if (bookmark.isNotEmpty) {
          final resolved = await FolderBookmark.resolve(bookmark);
          if (resolved != null && resolved.isNotEmpty) {
            source.location = resolved;
          }
        }
      }
    } catch (e) {
      debugPrint('AppStore.load failed: $e');
    }
    loaded = true;
    notifyListeners();
  }

  Future<Map<String, dynamic>?> _readJson(String name) async {
    final f = await _file(name);
    if (!await f.exists()) return null;
    final decoded = jsonDecode(await f.readAsString());
    return decoded is Map ? decoded.cast<String, dynamic>() : null;
  }

  Future<List<dynamic>> _readJsonList(String name) async {
    final f = await _file(name);
    if (!await f.exists()) return const [];
    final decoded = jsonDecode(await f.readAsString());
    return decoded is List ? decoded : const [];
  }

  Future<void> _writeJson(String name, Object data) async {
    final f = await _file(name);
    await f.writeAsString(jsonEncode(data));
  }

  Future<void> saveSettings() async {
    await _writeJson('settings.json', settings.toJson());
    if (settings.tmdbApiKey.trim().isEmpty) {
      await secretStore.delete('tmdb_api_key');
    } else {
      await secretStore.write('tmdb_api_key', settings.tmdbApiKey.trim());
    }
    notifyListeners();
  }

  Future<void> saveUserData() async {
    await _writeJson('userdata.json', userData.toJson());
    notifyListeners();
  }

  Future<void> saveSources() async {
    await _writeJson('sources.json', sources.map((e) => e.toJson()).toList());
    notifyListeners();
  }

  String newId() => DateTime.now().microsecondsSinceEpoch.toRadixString(36);

  // ---------------- 源管理 ----------------

  Future<SourceRecord> addSource(SourceRecord source) async {
    if (sources.isEmpty) source.isCurrent = true;
    sources = [source, ...sources];
    await saveSources();
    return source;
  }

  Future<void> setCurrent(String id) async {
    for (final s in sources) {
      s.isCurrent = s.id == id;
    }
    await saveSources();
  }

  Future<void> deleteSource(String id) async {
    final removed = sources.where((s) => s.id == id).firstOrNull;
    sources.removeWhere((s) => s.id == id);
    if (removed?.type == SourceType.emby) {
      _embyClients.remove(id);
      await secretStore.delete('emby_$id');
    }
    if (removed?.type == SourceType.webdav) {
      _webDavClients.remove(id);
      await secretStore.delete('webdav_$id');
    }
    if (removed?.type == SourceType.ftp) {
      await _ftpProxies.remove(id)?.stop();
      await _ftpClients.remove(id)?.close();
      await secretStore.delete('ftp_$id');
    }
    if (removed?.type == SourceType.sftp) {
      await secretStore.delete('sftp_$id');
    }
    // ZIP 解压目录 / 本地导入副本随源删除（文件夹挂载只删记录不动原文件）。
    if (removed != null &&
        (removed.type == SourceType.zipPackage ||
            removed.type == SourceType.localFile ||
            removed.type == SourceType.html ||
            removed.type == SourceType.codePy ||
            removed.type == SourceType.codeJs ||
            removed.type == SourceType.codePhp)) {
      final copyDir = removed.config['copyDir'] as String? ?? '';
      if (copyDir.isNotEmpty) {
        final dir = Directory(copyDir);
        // 只删应用文档目录内的副本，防止误删用户原文件。
        final docs = (await _dir()).path;
        if (p.isWithin(docs, copyDir) && await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }
    }
    libraryItems.remove(id);
    liveChannels.remove(id);
    for (final name in ['items_$id.json', 'channels_$id.json']) {
      final f = await _file(name);
      if (await f.exists()) await f.delete();
    }
    if (sources.isNotEmpty && !sources.any((s) => s.isCurrent)) {
      sources.first.isCurrent = true;
    }
    await saveSources();
  }

  Future<void> setEnabled(String id, bool enabled) async {
    final s = sources.where((e) => e.id == id).firstOrNull;
    if (s == null) return;
    s.enabled = enabled;
    await saveSources();
  }

  /// 重新检测：URL 源测真实请求延迟；本地源测文件可读与条目数；
  /// 草稿源（如 SFTP）只验证地址可达性并保留未接通说明。
  Future<void> recheck(SourceRecord source) async {
    final sw = Stopwatch()..start();
    try {
      if (source.type == SourceType.emby) {
        await _recheckEmby(source, sw);
      } else if (source.type == SourceType.codeJs ||
          source.type == SourceType.codePy ||
          source.type == SourceType.codePhp) {
        // 代码源自动更新：URL 拉新版 / 本地文件重读，合并保留 jsStorage。
        if (source.autoUpdate &&
            source.origin == SourceOrigin.url &&
            source.location.startsWith('http')) {
          final code = await fetchText(source.location);
          source.config['code'] = code;
        } else if (source.autoUpdate &&
            source.origin == SourceOrigin.localFile) {
          final file = File(source.location);
          if (await file.exists()) {
            source.config['code'] = await file.readAsString();
          }
        }
        sw.stop();
        source.latencyMs = sw.elapsedMilliseconds.clamp(1, 9999);
        source.status = (source.config['code'] as String? ?? '').isEmpty
            ? SourceStatus.draft
            : SourceStatus.ready;
        if (source.status == SourceStatus.ready) source.statusNote = '';
      } else if (source.type == SourceType.webdav) {
        await _recheckWebDav(source, sw);
      } else if (source.type == SourceType.ftp) {
        await _recheckFtp(source, sw);
      } else if (source.type == SourceType.html) {
        await _recheckHtml(source, sw);
      } else if (source.type == SourceType.localFolder ||
          source.type == SourceType.zipPackage ||
          source.type == SourceType.localFile) {
        await _recheckLocal(source, sw);
      } else if (source.origin == SourceOrigin.url &&
          source.location.startsWith('http')) {
        final resp = await http
            .get(
              Uri.parse(source.location),
              headers: const {'User-Agent': 'LGP/1.0'},
            )
            .timeout(const Duration(seconds: 12));
        sw.stop();
        source.latencyMs = sw.elapsedMilliseconds;
        if (resp.statusCode >= 400) {
          source.status = SourceStatus.error;
          source.statusNote = 'HTTP ${resp.statusCode}';
        } else if (source.status == SourceStatus.error) {
          source.status = SourceStatus.ready;
          source.statusNote = '';
        }
      } else if (source.type == SourceType.dbLibrary) {
        final items = libraryItems[source.id] ?? const [];
        source.itemCount = items.length;
        source.categoryCount = dbStats(items).categories.length;
        sw.stop();
        source.latencyMs = sw.elapsedMilliseconds.clamp(1, 9999);
        source.status = SourceStatus.ready;
        source.statusNote = '';
      } else {
        sw.stop();
        source.latencyMs = sw.elapsedMilliseconds.clamp(1, 9999);
      }
    } catch (e) {
      sw.stop();
      source.latencyMs = null;
      source.status = SourceStatus.error;
      source.statusNote = '检测失败：$e';
    }
    source.lastCheckedAt = DateTime.now();
    await saveSources();
  }

  Future<void> recheckAll() async {
    for (final s in sources.where((e) => e.enabled)) {
      await recheck(s);
    }
  }

  // ---------------- Emby ----------------

  List<SourceRecord> get embySources =>
      sources.where((s) => s.type == SourceType.emby && s.enabled).toList();

  SourceRecord? get currentSource =>
      sources.where((s) => s.isCurrent).firstOrNull;

  EmbyClient? embyClientFor(String sourceId) => _embyClients[sourceId];

  EmbyAddress embyAddressOf(SourceRecord source) {
    final raw = source.config['address'];
    if (raw is Map) {
      return EmbyAddress.fromJson(raw.cast<String, dynamic>());
    }
    return EmbyAddress.parse(source.location);
  }

  String _deviceIdFor(SourceRecord source) {
    final existing = source.config['deviceId'] as String?;
    if (existing != null && existing.isNotEmpty) return existing;
    final id = 'newplayer-${newId()}';
    source.config['deviceId'] = id;
    return id;
  }

  Future<EmbyClient> _restoreEmbyClient(SourceRecord source) async {
    var credentials = const EmbyCredentials();
    try {
      final raw = await secretStore.read('emby_${source.id}');
      if (raw != null && raw.isNotEmpty) {
        credentials = EmbyCredentials.fromJson(
          (jsonDecode(raw) as Map).cast<String, dynamic>(),
        );
      }
    } catch (_) {
      // Keychain 读取失败时按未登录处理，编辑页可重新登录。
    }
    final client = EmbyClient(
      address: embyAddressOf(source),
      deviceId: _deviceIdFor(source),
      credentials: credentials,
      apiPrefix: source.config['apiPrefix'] as String?,
      allowSelfSigned: (source.config['allowSelfSigned'] ?? false) as bool,
      onCredentialsChanged: (c) => _saveEmbyCredentials(source.id, c),
    );
    _embyClients[source.id] = client;
    return client;
  }

  Future<void> _saveEmbyCredentials(String sourceId, EmbyCredentials c) =>
      secretStore.write('emby_$sourceId', jsonEncode(c.toJson()));

  /// 新建/更新 Emby 源：client 已完成登录（或 Quick Connect）。
  /// 密码/token 只写安全存储；sources.json 只存地址与服务器信息。
  Future<SourceRecord> saveEmbySource({
    SourceRecord? existing,
    required String name,
    required EmbyClient client,
    required bool allowSelfSigned,
  }) async {
    final source =
        existing ??
        SourceRecord(
          id: newId(),
          type: SourceType.emby,
          name: name,
          origin: SourceOrigin.url,
        );
    source
      ..name = name.isEmpty ? 'Emby 服务器' : name
      ..location = client.address.display
      ..status = SourceStatus.ready
      ..statusNote = ''
      ..lastCheckedAt = DateTime.now();
    source.config = {
      ...source.config,
      'address': client.address.toJson(),
      'apiPrefix': client.apiPrefix,
      'allowSelfSigned': allowSelfSigned,
      'username': client.credentials.username,
      'deviceId': client.deviceId,
    };
    // 重新绑定凭据回调到正式 sourceId。
    final bound = EmbyClient(
      address: client.address,
      deviceId: client.deviceId,
      credentials: client.credentials,
      apiPrefix: client.apiPrefix,
      allowSelfSigned: allowSelfSigned,
      httpClient: client.injectedHttpClient,
      onCredentialsChanged: (c) => _saveEmbyCredentials(source.id, c),
    );
    _embyClients[source.id] = bound;
    await _saveEmbyCredentials(source.id, bound.credentials);
    // 服务器名/版本/库数量（失败不阻塞保存，卡片显示已有信息）。
    try {
      final info = await bound.systemInfo();
      final views = await bound.views();
      source.config['serverName'] = info.serverName;
      source.config['version'] = info.version;
      source.categoryCount = views.length;
      source.searchableCount = views.length;
      source.itemCount = await bound.totalItemCount();
      if (name.isEmpty && info.serverName.isNotEmpty) {
        source.name = info.serverName;
      }
    } catch (_) {}
    if (existing == null) {
      await addSource(source);
    } else {
      await saveSources();
    }
    return source;
  }

  Future<void> _recheckEmby(SourceRecord source, Stopwatch sw) async {
    var client = _embyClients[source.id];
    client ??= await _restoreEmbyClient(source);
    try {
      final info = client.hasSession
          ? await client.systemInfo()
          : await client.testConnection();
      final views = client.hasSession ? await client.views() : const [];
      sw.stop();
      source.latencyMs = sw.elapsedMilliseconds.clamp(1, 99999);
      source.config['serverName'] = info.serverName;
      source.config['version'] = info.version;
      source.config['apiPrefix'] = client.apiPrefix;
      if (views.isNotEmpty) {
        source.categoryCount = views.length;
        source.searchableCount = views.length;
      }
      source.status = SourceStatus.ready;
      source.statusNote = client.hasSession ? '' : '未登录，编辑里重新登录';
    } on EmbyException catch (e) {
      sw.stop();
      source.latencyMs = null;
      source.status = SourceStatus.error;
      source.statusNote = e.message;
    }
  }

  /// Emby 搜索：聚合开启且范围=Emby 时搜全部 Emby 服务器；
  /// 否则搜全部已启用 Emby（全局搜索）。单台失败不拖垮整体。
  Future<List<EmbyItem>> searchEmby(String term) async {
    final targets = embySources;
    final results = await Future.wait([
      for (final source in targets)
        () async {
          final client =
              _embyClients[source.id] ?? await _restoreEmbyClient(source);
          if (!client.hasSession) return const <EmbyItem>[];
          try {
            final page = await client.search(term, sourceId: source.id);
            return page.items;
          } catch (_) {
            return const <EmbyItem>[];
          }
        }(),
    ]);
    return [for (final list in results) ...list];
  }

  // ---------------- db 片库导入 ----------------

  /// 只读打开 db 文件并读出条目（不落盘，等确认页确认后再 commit）。
  Future<List<MediaItem>> inspectDbFile(String path) async {
    final db = await openDatabase(path, readOnly: true);
    try {
      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='videos'",
      );
      if (tables.isEmpty) {
        throw const FormatException('db 里没有 videos 表，不是片库格式');
      }
      final rows = await db.query('videos');
      return rows.map((r) => MediaItem.fromRow(r)).toList();
    } finally {
      await db.close();
    }
  }

  /// 确认导入：同名 db 源已存在则按 vod_id 差异合并更新，否则新建源卡。
  Future<(SourceRecord, MergeResult?)> commitDbImport({
    required String name,
    required String originPath,
    required List<MediaItem> items,
  }) async {
    final existing = sources
        .where((s) => s.type == SourceType.dbLibrary && s.name == name)
        .firstOrNull;
    if (existing != null) {
      final withSource = [
        for (final i in items)
          MediaItem.fromRow(
            i.toJson().cast<String, Object?>(),
            sourceId: existing.id,
          ),
      ];
      final merge = mergeDbItems(
        libraryItems[existing.id] ?? const [],
        withSource,
      );
      libraryItems[existing.id] = merge.items;
      await _writeJson(
        'items_${existing.id}.json',
        merge.items.map((e) => e.toJson()).toList(),
      );
      final stats = dbStats(merge.items);
      existing
        ..itemCount = stats.total
        ..categoryCount = stats.categories.length
        ..searchableCount = stats.total
        ..location = originPath
        ..lastCheckedAt = DateTime.now()
        ..status = SourceStatus.ready
        ..statusNote = '已合并更新：${merge.summary}';
      await saveSources();
      return (existing, merge);
    }
    final id = newId();
    final withSource = [
      for (final i in items)
        MediaItem.fromRow(i.toJson().cast<String, Object?>(), sourceId: id),
    ];
    final stats = dbStats(withSource);
    final source = SourceRecord(
      id: id,
      type: SourceType.dbLibrary,
      name: name,
      origin: SourceOrigin.localFile,
      location: originPath,
      itemCount: stats.total,
      categoryCount: stats.categories.length,
      searchableCount: stats.total,
      lastCheckedAt: DateTime.now(),
      config: {
        'categories': stats.categories,
        'multiEpisode': stats.multiEpisode,
        'maxEpisodes': stats.maxEpisodes,
      },
    );
    libraryItems[id] = withSource;
    await _writeJson(
      'items_$id.json',
      withSource.map((e) => e.toJson()).toList(),
    );
    await addSource(source);
    return (source, null);
  }

  // ---------------- 直播导入 ----------------

  Future<SourceRecord> importLive({
    required String name,
    required SourceOrigin origin,
    required String location,
    required List<LiveChannel> channels,
  }) async {
    final id = newId();
    final withSource = [
      for (final c in channels)
        LiveChannel(
          name: c.name,
          url: c.url,
          group: c.group,
          logo: c.logo,
          tvgId: c.tvgId,
          sourceId: id,
          catchupSource: c.catchupSource,
          catchupDays: c.catchupDays,
        ),
    ];
    final source = SourceRecord(
      id: id,
      type: SourceType.live,
      name: name,
      origin: origin,
      location: location,
      itemCount: withSource.length,
      categoryCount: groupChannels(withSource).length,
      searchableCount: withSource.length,
      lastCheckedAt: DateTime.now(),
    );
    liveChannels[id] = withSource;
    await _writeJson(
      'channels_$id.json',
      withSource.map((e) => e.toJson()).toList(),
    );
    await addSource(source);
    return source;
  }

  // ---------------- TVBox / 粘贴配置导入 ----------------

  Future<SourceRecord> importTvBox({
    required String name,
    required SourceOrigin origin,
    required String location,
    required TvBoxConfig config,
  }) async {
    final source = SourceRecord(
      id: newId(),
      type: SourceType.tvbox,
      name: name,
      origin: origin,
      location: location,
      itemCount: config.sites.length,
      categoryCount: config.lives.length,
      searchableCount: config.searchableCount,
      lastCheckedAt: DateTime.now(),
      statusNote: '',
      config: {
        'sites': config.sites.map((e) => e.toJson()).toList(),
        'lives': config.lives,
        'parses': config.parses,
        'spider': config.spider,
      },
    );
    await addSource(source);
    return source;
  }

  List<TvSite> sitesOf(SourceRecord source) => [
    for (final e in (source.config['sites'] as List? ?? const []))
      if (e is Map) TvSite.fromJson(e.cast<String, dynamic>()),
  ];

  // ---------------- 聚合数据 ----------------

  List<MediaItem> get allItems => [
    for (final s in sources)
      if (s.enabled && s.type == SourceType.dbLibrary)
        ...(libraryItems[s.id] ?? const <MediaItem>[]),
  ];

  List<LiveChannel> get allChannels => [
    for (final s in sources)
      if (s.enabled && s.type == SourceType.live)
        ...(liveChannels[s.id] ?? const <LiveChannel>[]),
  ];

  Map<String, List<MediaItem>> itemsByCategory() {
    final map = <String, List<MediaItem>>{};
    for (final item in allItems) {
      map
          .putIfAbsent(item.typeName.isEmpty ? '未分类' : item.typeName, () => [])
          .add(item);
    }
    return map;
  }

  String sourceName(String id) =>
      sources.where((s) => s.id == id).firstOrNull?.name ?? '未知源';

  // ---------------- WebDAV ----------------

  List<SourceRecord> get webDavSources =>
      sources.where((s) => s.type == SourceType.webdav && s.enabled).toList();

  WebDavClient? webDavClientFor(String sourceId) => _webDavClients[sourceId];

  WebDavAddress webDavAddressOf(SourceRecord source) {
    final raw = source.config['address'];
    if (raw is Map) {
      return WebDavAddress.fromJson(raw.cast<String, dynamic>());
    }
    return WebDavAddress.parse(source.location);
  }

  Future<WebDavClient> _restoreWebDavClient(SourceRecord source) async {
    var credentials = const WebDavCredentials();
    try {
      final raw = await secretStore.read('webdav_${source.id}');
      if (raw != null && raw.isNotEmpty) {
        credentials = WebDavCredentials.fromJson(
          (jsonDecode(raw) as Map).cast<String, dynamic>(),
        );
      }
    } catch (_) {}
    final client = WebDavClient(
      address: webDavAddressOf(source),
      credentials: credentials,
      allowSelfSigned: (source.config['allowSelfSigned'] ?? false) as bool,
      httpClient: injectedHttpClient,
    );
    _webDavClients[source.id] = client;
    return client;
  }

  Future<WebDavClient> webDavClient(SourceRecord source) async =>
      _webDavClients[source.id] ?? await _restoreWebDavClient(source);

  /// 新建/更新 WebDAV 挂载：client 已测通。密码只写安全存储。
  Future<SourceRecord> saveWebDavSource({
    SourceRecord? existing,
    required String name,
    required WebDavClient client,
    required bool allowSelfSigned,
    required int rootEntryCount,
  }) async {
    final source =
        existing ??
        SourceRecord(
          id: newId(),
          type: SourceType.webdav,
          name: name,
          origin: SourceOrigin.url,
        );
    source
      ..name = name.isEmpty ? 'WebDAV 挂载' : name
      ..location = client.address.display
      ..status = SourceStatus.ready
      ..statusNote = ''
      ..itemCount = rootEntryCount
      ..searchableCount = rootEntryCount
      ..lastCheckedAt = DateTime.now();
    source.config = {
      ...source.config,
      'address': client.address.toJson(),
      'allowSelfSigned': allowSelfSigned,
      'username': client.credentials.username,
    };
    _webDavClients[source.id] = client;
    await secretStore.write(
      'webdav_${source.id}',
      jsonEncode(client.credentials.toJson()),
    );
    if (existing == null) {
      await addSource(source);
    } else {
      await saveSources();
    }
    return source;
  }

  Future<void> _recheckWebDav(SourceRecord source, Stopwatch sw) async {
    final client = await webDavClient(source);
    try {
      final count = await client.testConnection();
      sw.stop();
      source.latencyMs = sw.elapsedMilliseconds.clamp(1, 99999);
      source.itemCount = count;
      source.searchableCount = count;
      source.status = SourceStatus.ready;
      source.statusNote = '';
    } on WebDavException catch (e) {
      sw.stop();
      source.latencyMs = null;
      source.status = SourceStatus.error;
      source.statusNote = e.message;
    }
  }

  // ---------------- HTML 网页源 ----------------

  HtmlSourceConfig htmlConfigOf(SourceRecord source) {
    final raw = source.config['html'];
    if (raw is Map) {
      return HtmlSourceConfig.fromJson(raw.cast<String, dynamic>());
    }
    return HtmlSourceConfig(url: source.location);
  }

  /// 新建/更新网页源（CRUD 的 C/U；删除走 deleteSource，打开走 HtmlBrowserPage）。
  Future<SourceRecord> saveHtmlSource({
    SourceRecord? existing,
    required String name,
    required HtmlSourceConfig config,
  }) async {
    final source =
        existing ??
        SourceRecord(
          id: newId(),
          type: SourceType.html,
          name: name,
          origin: config.isLocalFile
              ? SourceOrigin.localFile
              : SourceOrigin.url,
        );
    source
      ..name = name.isEmpty ? 'HTML 网页' : name
      ..location = config.url
      ..status = SourceStatus.ready
      ..statusNote = ''
      ..lastCheckedAt = DateTime.now();
    source.config = {...source.config, 'html': config.toJson()};
    if (existing == null) {
      await addSource(source);
    } else {
      await saveSources();
    }
    return source;
  }

  Future<void> _recheckHtml(SourceRecord source, Stopwatch sw) async {
    final config = htmlConfigOf(source);
    if (config.isLocalFile) {
      final exists = await File(config.url).exists();
      sw.stop();
      source.latencyMs = sw.elapsedMilliseconds.clamp(1, 9999);
      source.status = exists ? SourceStatus.ready : SourceStatus.error;
      source.statusNote = exists ? '' : '本地 HTML 文件已不存在';
      return;
    }
    final resp = await http
        .get(
          Uri.parse(config.url),
          headers: {
            'User-Agent': config.userAgent.isEmpty
                ? 'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) LGP/1.0'
                : config.userAgent,
          },
        )
        .timeout(const Duration(seconds: 12));
    sw.stop();
    source.latencyMs = sw.elapsedMilliseconds;
    source.status = resp.statusCode >= 400
        ? SourceStatus.error
        : SourceStatus.ready;
    source.statusNote = resp.statusCode >= 400 ? 'HTTP ${resp.statusCode}' : '';
  }

  // ---------------- FTP / SFTP ----------------

  FtpAddress ftpAddressOf(SourceRecord source) {
    final raw = source.config['address'];
    if (raw is Map) return FtpAddress.fromJson(raw.cast<String, dynamic>());
    return FtpAddress.parse(source.location);
  }

  Future<FtpClient> _restoreFtpClient(SourceRecord source) async {
    var credentials = const FtpCredentials();
    try {
      final raw = await secretStore.read('ftp_${source.id}');
      if (raw != null && raw.isNotEmpty) {
        credentials = FtpCredentials.fromJson(
          (jsonDecode(raw) as Map).cast<String, dynamic>(),
        );
      }
    } catch (_) {}
    final client = FtpClient(
      address: ftpAddressOf(source),
      credentials: credentials,
    );
    _ftpClients[source.id] = client;
    return client;
  }

  Future<FtpClient> ftpClient(SourceRecord source) async =>
      _ftpClients[source.id] ?? await _restoreFtpClient(source);

  /// FTP 本地播放代理（每源一个，懒启动）。
  Future<FtpHttpProxy> ftpProxy(SourceRecord source) async {
    final existing = _ftpProxies[source.id];
    if (existing != null) return existing;
    final proxy = FtpHttpProxy(await ftpClient(source));
    await proxy.start();
    _ftpProxies[source.id] = proxy;
    return proxy;
  }

  /// 新建/更新 FTP 挂载：client 已测通。密码只写安全存储。
  Future<SourceRecord> saveFtpSource({
    SourceRecord? existing,
    required String name,
    required FtpClient client,
    required int rootEntryCount,
  }) async {
    final source =
        existing ??
        SourceRecord(
          id: newId(),
          type: SourceType.ftp,
          name: name,
          origin: SourceOrigin.url,
        );
    source
      ..name = name.isEmpty ? 'FTP 挂载' : name
      ..location = client.address.display
      ..status = SourceStatus.ready
      ..statusNote = ''
      ..itemCount = rootEntryCount
      ..searchableCount = rootEntryCount
      ..lastCheckedAt = DateTime.now();
    source.config = {
      ...source.config,
      'address': client.address.toJson(),
      'username': client.credentials.username,
    };
    // 地址/凭据变了，旧连接与代理作废。
    await _ftpProxies.remove(source.id)?.stop();
    await _ftpClients.remove(source.id)?.close();
    _ftpClients[source.id] = client;
    await secretStore.write(
      'ftp_${source.id}',
      jsonEncode(client.credentials.toJson()),
    );
    if (existing == null) {
      await addSource(source);
    } else {
      await saveSources();
    }
    return source;
  }

  Future<void> _recheckFtp(SourceRecord source, Stopwatch sw) async {
    final client = await ftpClient(source);
    try {
      await client.close();
      final count = await client.testConnection();
      sw.stop();
      source.latencyMs = sw.elapsedMilliseconds.clamp(1, 99999);
      source.itemCount = count;
      source.searchableCount = count;
      source.status = SourceStatus.ready;
      source.statusNote = '';
    } on FtpException catch (e) {
      sw.stop();
      source.latencyMs = null;
      source.status = SourceStatus.error;
      source.statusNote = e.message;
    }
  }

  /// SFTP 草稿：协议未接通（卡点见 ftp_pages），密码进 Keychain 不明文。
  Future<SourceRecord> saveSftpDraft({
    SourceRecord? existing,
    required String name,
    required String host,
    required int port,
    required String path,
    required String username,
    required String password,
  }) async {
    final source =
        existing ??
        SourceRecord(
          id: newId(),
          type: SourceType.sftp,
          name: name,
          origin: SourceOrigin.url,
        );
    source
      ..name = name.isEmpty ? 'SFTP 挂载' : name
      ..location = 'sftp://$host:$port$path'
      ..status = SourceStatus.draft
      ..statusNote = 'SFTP 未接通：缺 SSH 传输层依赖，替代用 WebDAV/FTP'
      ..lastCheckedAt = DateTime.now();
    source.config = {
      ...source.config,
      'host': host,
      'port': port,
      'path': path,
      'username': username,
    };
    if (password.isNotEmpty || existing == null) {
      await secretStore.write(
        'sftp_${source.id}',
        jsonEncode({'username': username, 'password': password}),
      );
    }
    if (existing == null) {
      await addSource(source);
    } else {
      await saveSources();
    }
    return source;
  }

  // ---------------- 本地导入 ----------------

  /// 本地源条目清单（文件夹/ZIP/本地文件源 config 里存的快照；
  /// 文件夹浏览时实时重扫，不只靠快照）。
  List<LocalMediaEntry> localEntriesOf(SourceRecord source) => [
    for (final e in (source.config['entries'] as List? ?? const []))
      if (e is Map) LocalMediaEntry.fromJson(e.cast<String, dynamic>()),
  ];

  Future<void> _recheckLocal(SourceRecord source, Stopwatch sw) async {
    if (source.type == SourceType.localFolder) {
      final bookmark = source.config['bookmark'] as String? ?? '';
      if (bookmark.isNotEmpty) {
        final resolved = await FolderBookmark.resolve(bookmark);
        if (resolved != null && resolved.isNotEmpty) {
          source.location = resolved;
        }
      }
      final entries = await scanFolder(source.location);
      sw.stop();
      source.latencyMs = sw.elapsedMilliseconds.clamp(1, 99999);
      source.itemCount = entries.length;
      source.searchableCount = entries.where((e) => e.isPlayable).length;
      source.categoryCount = entries.map((e) => e.kind).toSet().length;
      source.config = {
        ...source.config,
        'entries': entries.map((e) => e.toJson()).toList(),
      };
      source.status = entries.isEmpty ? SourceStatus.error : SourceStatus.ready;
      source.statusNote = entries.isEmpty ? '文件夹里没扫到可识别文件（或书签失效，重新挂载）' : '';
      return;
    }
    final entries = localEntriesOf(source);
    final alive = entries.where((e) => File(e.path).existsSync()).length;
    sw.stop();
    source.latencyMs = sw.elapsedMilliseconds.clamp(1, 9999);
    source.itemCount = alive;
    source.status = alive > 0 ? SourceStatus.ready : SourceStatus.error;
    source.statusNote = alive > 0 ? '' : '本地文件副本已不存在';
  }

  // ---------------- TMDB ----------------

  TmdbConfig get tmdbConfig => TmdbConfig(
    apiBase: settings.tmdbApiBase,
    apiKey: settings.tmdbApiKey,
    apiProxy: settings.tmdbApiProxy,
    imageProxy: settings.tmdbImageProxy,
    languageRegion: settings.tmdbLanguageRegion,
  );

  TmdbClient tmdbClient() =>
      TmdbClient(tmdbConfig, httpClient: injectedHttpClient);

  Future<void> _saveTmdbCache() async {
    await _writeJson('tmdb_cache.json', {
      for (final e in tmdbCache.entries) e.key: e.value.toJson(),
    });
  }

  Future<Directory> _tmdbImageDir() async {
    final dir = Directory(p.join((await _dir()).path, 'tmdb_images'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// 刮削缓存总大小（JSON + 海报/剧照文件）。
  Future<int> tmdbCacheSize() async {
    var total = 0;
    final f = await _file('tmdb_cache.json');
    if (await f.exists()) total += await f.length();
    final dir = Directory(p.join((await _dir()).path, 'tmdb_images'));
    if (await dir.exists()) {
      await for (final e in dir.list()) {
        if (e is File) total += await e.length();
      }
    }
    return total;
  }

  Future<void> clearTmdbCache() async {
    tmdbCache.clear();
    final f = await _file('tmdb_cache.json');
    if (await f.exists()) await f.delete();
    final dir = Directory(p.join((await _dir()).path, 'tmdb_images'));
    if (await dir.exists()) await dir.delete(recursive: true);
    notifyListeners();
  }

  Future<String> _cacheTmdbImage(String url, String fileName) async {
    if (url.isEmpty) return '';
    try {
      final resp = await (injectedHttpClient ?? http.Client())
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode >= 400 || resp.bodyBytes.isEmpty) return '';
      final dir = await _tmdbImageDir();
      final file = File(p.join(dir.path, fileName));
      await file.writeAsBytes(resp.bodyBytes);
      return file.path;
    } catch (_) {
      return '';
    }
  }

  /// 刮削一条片名。刮削开关关或没填 Key 时完全不请求、返回 null。
  /// 命中缓存直接用（连载剧集过期或 force 时重新拉详情更新分集）。
  /// 不可靠匹配也缓存结论（reliable=false），调用方保留源信息。
  Future<TmdbCacheEntry?> scrapeTitle(
    String title, {
    int? year,
    String? mediaTypeHint,
    bool force = false,
  }) async {
    if (!settings.tmdbScrapeEnabled) return null;
    if (!tmdbConfig.hasKey) return null;
    final key = tmdbCacheKey(title, year: year, mediaTypeHint: mediaTypeHint);
    final cached = tmdbCache[key];
    if (cached != null && !force && !cached.isStale) return cached;
    final client = tmdbClient();
    ScrapeMatch? match;
    if (cached != null && cached.reliable && (force || cached.isStale)) {
      // 手动刷新/连载过期：按已匹配 id 拉详情更新分集与简介。
      try {
        final full = await client.detail(
          cached.title.id,
          cached.title.mediaType,
        );
        match = ScrapeMatch(
          title: full,
          confidence: cached.confidence,
          reliable: true,
          reason: '手动刷新',
        );
      } on TmdbException {
        if (!force) return cached;
        rethrow;
      }
    } else {
      match = await client.scrape(
        title,
        year: year,
        mediaTypeHint: mediaTypeHint,
      );
    }
    if (match == null) return null;
    final entry = TmdbCacheEntry(
      key: key,
      title: match.title,
      confidence: match.confidence,
      reliable: match.reliable,
    );
    if (match.reliable) {
      entry.posterFile = await _cacheTmdbImage(
        tmdbConfig.imageUrl(match.title.posterPath),
        '${match.title.mediaType}_${match.title.id}_poster.jpg',
      );
      entry.backdropFile = await _cacheTmdbImage(
        tmdbConfig.imageUrl(match.title.backdropPath, size: 'w780'),
        '${match.title.mediaType}_${match.title.id}_backdrop.jpg',
      );
    }
    tmdbCache[key] = entry;
    await _saveTmdbCache();
    notifyListeners();
    return entry;
  }

  /// 已缓存的刮削结果（不发请求，列表海报替换用）。
  TmdbCacheEntry? cachedScrape(
    String title, {
    int? year,
    String? mediaTypeHint,
  }) {
    final entry =
        tmdbCache[tmdbCacheKey(
          title,
          year: year,
          mediaTypeHint: mediaTypeHint,
        )];
    return (entry != null && entry.reliable) ? entry : null;
  }

  // ---------------- 用户数据 ----------------

  bool isFavorite(String userKey) => userData.favorites.contains(userKey);

  Future<void> toggleFavorite(String userKey) async {
    if (!userData.favorites.remove(userKey)) {
      userData.favorites.add(userKey);
    }
    await saveUserData();
  }

  Future<void> recordHistory(HistoryEntry entry) async {
    userData.history.removeWhere((e) => e.userKey == entry.userKey);
    userData.history.insert(0, entry);
    if (userData.history.length > 100) {
      userData.history.removeRange(100, userData.history.length);
    }
    await saveUserData();
  }
}

/// 拉取 URL 文本（TVBox 配置 / 直播列表），带超时与 UA。
Future<String> fetchText(String url) async {
  final resp = await http
      .get(
        Uri.parse(url),
        headers: const {
          'User-Agent':
              'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) LGP/1.0',
        },
      )
      .timeout(const Duration(seconds: 20));
  if (resp.statusCode >= 400) {
    throw HttpException('HTTP ${resp.statusCode}', uri: Uri.parse(url));
  }
  return utf8.decode(resp.bodyBytes, allowMalformed: true);
}
