/// 界面语言框架（简体中文 / 繁體中文 / English）。
/// 主要界面（底栏/顶栏导航、首页、发现、直播、搜索、设置根页与
/// 外观/播放等高频文案）走文案表，设置里切换立即真生效；
/// 深层表单与错误提示暂为简体中文，后续逐页补齐（不假装全量翻译）。
library;

import 'package:flutter/widgets.dart';

import 'glass.dart';

class AppStrings {
  const AppStrings(this._table);
  final Map<String, String> _table;

  String t(String key) => _table[key] ?? _zhCn[key] ?? key;

  static AppStrings of(String language) => switch (language) {
    'zh-TW' => const AppStrings(_zhTw),
    'en' => const AppStrings(_en),
    _ => const AppStrings(_zhCn),
  };

  static const _zhCn = <String, String>{
    'home': '首页',
    'discover': '发现',
    'resources': '资源',
    'live': '直播',
    'settings': '设置',
    'searchHint': '搜索片名、频道、站点',
    'continueWatching': '继续观看',
    'myResources': '我的资源',
    'platforms': '平台入口',
    'favorites': '收藏',
    'following': '追剧',
    'history': '历史',
    'search': '搜索',
    'play': '播放',
    'episodes': '选集',
    'overview': '简介',
    'cast': '演员',
    'language': '语言',
    'appearance': '外观',
    'playback': '播放',
    'searchAndInput': '搜索与输入',
    'components': '组件',
    'homeAndNav': '首页与导航',
    'danmakuSources': '弹幕源',
    'mediaBadges': '媒体徽章',
    'importedSources': '已导入源',
    'noSourcesYet': '还没有导入任何源。\n导入 db 片库、TVBox 配置或直播列表后，\n这里会显示你的片单。',
    'goAddResources': '去添加资源',
    'searchPlaceholder': '搜片名 / 频道 / 站点',
    'searchEmptyHint': '搜索已导入的 db 片库、Emby、直播频道与 TVBox 站点。',
    'searchNoResult': '没有搜到，换个关键词试试。',
    'movies': '影视',
    'liveChannels': '直播频道',
    'secondMedia': '我的媒体',
    'close': '关闭',
    'fullscreen': '全屏',
    'miniPlayer': '小窗播放',
  };

  static const _zhTw = <String, String>{
    'home': '首頁',
    'discover': '發現',
    'resources': '資源',
    'live': '直播',
    'settings': '設定',
    'searchHint': '搜尋片名、頻道、站點',
    'continueWatching': '繼續觀看',
    'myResources': '我的資源',
    'platforms': '平台入口',
    'favorites': '收藏',
    'following': '追劇',
    'history': '歷史',
    'search': '搜尋',
    'play': '播放',
    'episodes': '選集',
    'overview': '簡介',
    'cast': '演員',
    'language': '語言',
    'appearance': '外觀',
    'playback': '播放',
    'searchAndInput': '搜尋與輸入',
    'components': '組件',
    'homeAndNav': '首頁與導航',
    'danmakuSources': '彈幕源',
    'mediaBadges': '媒體徽章',
    'importedSources': '已匯入源',
    'noSourcesYet': '還沒有匯入任何源。\n匯入 db 片庫、TVBox 設定或直播清單後，\n這裡會顯示你的片單。',
    'goAddResources': '去新增資源',
    'searchPlaceholder': '搜片名 / 頻道 / 站點',
    'searchEmptyHint': '搜尋已匯入的 db 片庫、Emby、直播頻道與 TVBox 站點。',
    'searchNoResult': '沒有搜到，換個關鍵字試試。',
    'movies': '影視',
    'liveChannels': '直播頻道',
    'secondMedia': '我的媒體',
    'close': '關閉',
    'fullscreen': '全螢幕',
    'miniPlayer': '小窗播放',
  };

  static const _en = <String, String>{
    'home': 'Home',
    'discover': 'Discover',
    'resources': 'Sources',
    'live': 'Live',
    'settings': 'Settings',
    'searchHint': 'Search titles, channels, sites',
    'continueWatching': 'Continue Watching',
    'myResources': 'My Sources',
    'platforms': 'Platforms',
    'favorites': 'Favorites',
    'following': 'Following',
    'history': 'History',
    'search': 'Search',
    'play': 'Play',
    'episodes': 'Episodes',
    'overview': 'Overview',
    'cast': 'Cast',
    'language': 'Language',
    'appearance': 'Appearance',
    'playback': 'Playback',
    'searchAndInput': 'Search & Input',
    'components': 'Components',
    'homeAndNav': 'Home & Navigation',
    'danmakuSources': 'Danmaku Sources',
    'mediaBadges': 'Media Badges',
    'importedSources': 'Imported Sources',
    'noSourcesYet': 'No sources imported yet.\nImport a db library, TVBox config or live list\nand your titles will show up here.',
    'goAddResources': 'Add Sources',
    'searchPlaceholder': 'Search titles / channels / sites',
    'searchEmptyHint':
        'Search your db library, Emby, live channels and TVBox sites.',
    'searchNoResult': 'Nothing found. Try another keyword.',
    'movies': 'Titles',
    'liveChannels': 'Live Channels',
    'secondMedia': 'My Media',
    'close': 'Close',
    'fullscreen': 'Fullscreen',
    'miniPlayer': 'Mini Player',
  };
}

extension StringsX on BuildContext {
  AppStrings get str => AppStrings.of(AppScope.of(this).settings.language);
}
