/// Bilibili 预告搜索（海报视频来源 = Bilibili 时用）。
/// 走公开搜索接口按片名找预告片，拿 bvid 后用官方嵌入播放器
/// 静音自动播放预览；搜不到/接口失败由调用方回退 TMDB 预告，
/// 再失败保留海报。请求层可注入 http client，单测全 mock。
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class BilibiliTrailer {
  const BilibiliTrailer({required this.bvid, required this.title});
  final String bvid;
  final String title;

  /// 官方嵌入播放器地址：自动播放、关弹幕；静音由嵌入页参数尽力
  /// （muted=1 并非官方保证，个别浏览器策略下可能仍出声，见设置说明）。
  String get embedUrl =>
      'https://player.bilibili.com/player.html?bvid=$bvid'
      '&autoplay=1&muted=1&danmaku=0&high_quality=0';
}

/// 清掉搜索结果标题里的高亮标签与实体。
String cleanBilibiliTitle(String raw) => raw
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll('&quot;', '"')
    .replaceAll('&amp;', '&')
    .replaceAll('&#39;', "'")
    .trim();

/// 预告挑选打分（纯函数）：标题含片名 +2，含「预告/trailer/先导」+3，
/// 含「解说/盘点/混剪」等非预告内容 −3。最高分且 >0 才用。
BilibiliTrailer? pickBilibiliTrailer(
  String title,
  List<BilibiliTrailer> candidates,
) {
  BilibiliTrailer? best;
  var bestScore = 0;
  for (final c in candidates) {
    var score = 0;
    if (title.isNotEmpty && c.title.contains(title)) score += 2;
    final lower = c.title.toLowerCase();
    if (c.title.contains('预告') ||
        c.title.contains('先导') ||
        lower.contains('trailer') ||
        lower.contains('teaser')) {
      score += 3;
    }
    if (c.title.contains('解说') ||
        c.title.contains('盘点') ||
        c.title.contains('混剪') ||
        c.title.contains('影评')) {
      score -= 3;
    }
    if (score > bestScore) {
      bestScore = score;
      best = c;
    }
  }
  return best;
}

/// 解析搜索接口 JSON（纯函数，可单测）。
List<BilibiliTrailer> parseBilibiliSearch(dynamic data) {
  if (data is! Map) return const [];
  final result = (data['data'] as Map?)?['result'];
  if (result is! List) return const [];
  return [
    for (final e in result)
      if (e is Map && '${e['bvid'] ?? ''}'.isNotEmpty)
        BilibiliTrailer(
          bvid: '${e['bvid']}',
          title: cleanBilibiliTitle('${e['title'] ?? ''}'),
        ),
  ];
}

class BilibiliClient {
  BilibiliClient({http.Client? httpClient})
    : _http = httpClient ?? http.Client();
  final http.Client _http;

  /// 按片名搜预告；任何失败都返回 null（调用方回退 TMDB/海报）。
  Future<BilibiliTrailer?> searchTrailer(String title) async {
    final query = title.trim();
    if (query.isEmpty) return null;
    final uri = Uri.https('api.bilibili.com', '/x/web-interface/search/type', {
      'search_type': 'video',
      'keyword': '$query 预告',
      'page': '1',
    });
    try {
      final resp = await _http
          .get(
            uri,
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) '
                  'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 '
                  'Mobile/15E148 Safari/604.1',
              'Referer': 'https://www.bilibili.com/',
            },
          )
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) return null;
      final data = jsonDecode(utf8.decode(resp.bodyBytes));
      if (data is Map && data['code'] != 0) return null;
      return pickBilibiliTrailer(query, parseBilibiliSearch(data));
    } catch (_) {
      return null;
    }
  }
}
