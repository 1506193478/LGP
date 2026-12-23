/// 本机弹幕 JS 插件的真实沙盒实现：复用 B 组 JavaScriptCore 引擎。
/// 插件约定见 danmaku.dart：全局 `danmakuPlugin` 对象含
/// search/matchEpisode/getDanmaku，宿主注入 host.fetch/host.log。
library;

import 'dart:convert';

import 'code_source.dart';
import 'danmaku.dart';
import 'js_engine.dart';

class JavaScriptCoreDanmakuRunner implements JsSandboxRunner {
  JavaScriptCoreDanmakuRunner({JsRuntime? runtime, JsBridge? bridge})
    : _runtime = runtime ?? MethodChannelJsRuntime(),
      _bridge = bridge ?? JsBridge();

  final JsRuntime _runtime;
  final JsBridge _bridge;
  int _seq = 0;

  /// 拼装执行脚本：注入 host，再调用插件方法，返回 JSON 字符串。
  /// 纯函数，便于单测协议形态。
  static String buildScript({
    required String pluginCode,
    required String method,
    required Map<String, dynamic> args,
  }) {
    final argsJson = jsonEncode(args);
    return '''
var host = {
  fetch: async function(url, options) {
    options = options || {};
    var r = await req(url, options);
    return { status: r.code, body: r.content, headers: r.headers };
  },
  log: function(msg) { console.log(String(msg)); }
};
$pluginCode
(async function() {
  var plugin = (typeof danmakuPlugin !== 'undefined') ? danmakuPlugin
    : (typeof __defaultExport !== 'undefined' ? __defaultExport : null);
  if (!plugin || typeof plugin[${jsonEncode(method)}] !== 'function') {
    throw new Error('弹幕插件没有 $method 方法（需全局 danmakuPlugin 对象）');
  }
  var result = await plugin[${jsonEncode(method)}]($argsJson);
  return (typeof result === 'string') ? result : JSON.stringify(result);
})()
''';
  }

  @override
  Future<String> run({
    required String pluginCode,
    required String method,
    required Map<String, dynamic> args,
  }) async {
    final sessionId =
        'danmaku-${DateTime.now().microsecondsSinceEpoch}-${_seq++}';
    try {
      await _runtime.createSession(sessionId, handler: _bridge.handle);
    } on CodeSourceException catch (e) {
      throw DanmakuException(e.message);
    }
    try {
      final result = await _runtime.evaluate(
        sessionId,
        buildScript(pluginCode: pluginCode, method: method, args: args),
        timeout: const Duration(seconds: 30),
      );
      if (!result.ok) {
        throw DanmakuException('弹幕插件 $method 执行失败：${result.error ?? '未知错误'}');
      }
      return result.value ?? '';
    } finally {
      await _runtime.disposeSession(sessionId);
    }
  }
}
