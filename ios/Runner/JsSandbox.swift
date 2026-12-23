import Flutter
import Foundation
import JavaScriptCore

// JS 代码源 / 组件沙盒（B 组任务 1、3）。
//
// 每个会话一个独立 JSVirtualMachine + JSContext：
// - 无文件系统、无原生对象注入，只有下面几个桥函数；
// - request(url, options) 同步阻塞式网络桥（drpy 风格），
//   实际 HTTP 由 Dart 侧 http 执行后回传；
// - req(url, options) 返回 Promise（catvod / Forward 风格）；
// - getStorage/setStorage/deleteStorage 同步存储桥（Dart 落盘）；
// - __bridgeCall(method, args) 通用 Promise 桥（组件 Widget.tmdb 等）；
// - console.log/info/warn/error 与 log() 收集日志随结果返回；
// - JS 异常经 exceptionHandler 捕获，隔离成错误结果，不崩 App；
// - 每次 evaluate 带超时：超时返回 timedOut 并废弃会话。
//   注意：JavaScriptCore 没有公开的执行中断 API（iOS 16 亦然），
//   死循环的 JS 线程无法被强制终止；超时后 Dart 侧会丢弃该会话、
//   重开源时新建会话，旧线程最多空转一个核心，App 本身不受影响。
//
// 用到的 API 均为 iOS 16 可用：JSVirtualMachine/JSContext（iOS 7+）、
// JSValue(newPromiseIn:fromExecutor:)（iOS 13+）、
// @convention(block) 桥函数、FlutterMethodChannel 双向调用。
final class JsSandboxPlugin {
  private let channel: FlutterMethodChannel
  private var sessions: [String: JsSession] = [:]
  private let lock = NSLock()

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(
      name: "lgp/js_sandbox", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      let args = call.arguments as? [String: Any] ?? [:]
      let sessionId = args["sessionId"] as? String ?? ""
      switch call.method {
      case "createSession":
        self.lock.lock()
        if self.sessions[sessionId] == nil {
          self.sessions[sessionId] = JsSession(
            sessionId: sessionId, channel: self.channel)
        }
        self.lock.unlock()
        result(nil)
      case "evaluate":
        self.lock.lock()
        let session = self.sessions[sessionId]
        self.lock.unlock()
        guard let session = session else {
          result([
            "ok": false, "error": "JS 会话不存在（可能已超时废弃）",
            "logs": [String](), "timedOut": false,
          ])
          return
        }
        let script = args["script"] as? String ?? ""
        let timeoutMs = (args["timeoutMs"] as? NSNumber)?.intValue ?? 30000
        session.evaluate(script: script, timeoutMs: timeoutMs) {
          [weak self] payload in
          if (payload["timedOut"] as? Bool) == true {
            self?.lock.lock()
            self?.sessions.removeValue(forKey: sessionId)
            self?.lock.unlock()
          }
          DispatchQueue.main.async { result(payload) }
        }
      case "disposeSession":
        self.lock.lock()
        self.sessions.removeValue(forKey: sessionId)
        self.lock.unlock()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

final class JsSession {
  private let sessionId: String
  private weak var channel: FlutterMethodChannel?
  private let queue: DispatchQueue
  private var context: JSContext?
  private var logs: [String] = []
  private let logLock = NSLock()

  init(sessionId: String, channel: FlutterMethodChannel) {
    self.sessionId = sessionId
    self.channel = channel
    self.queue = DispatchQueue(label: "lgp.js.\(sessionId)")
  }

  // MARK: - 桥：Swift -> Dart（同步等待，JS 线程阻塞、主线程自由）

  /// 调用 Dart 桥并同步等待结果。只能在 JS 队列上调用，
  /// Flutter 通道消息在主线程投递，不会死锁。
  private func callBridgeSync(
    method: String, args: [String: Any], timeoutSec: TimeInterval = 25
  ) -> Any? {
    guard let channel = channel else { return nil }
    let semaphore = DispatchSemaphore(value: 0)
    var payload: Any?
    var bridgeError: String?
    var arguments = args
    arguments["sessionId"] = sessionId
    DispatchQueue.main.async {
      channel.invokeMethod(method, arguments: arguments) { value in
        if let error = value as? FlutterError {
          bridgeError = error.message ?? error.code
        } else {
          payload = value
        }
        semaphore.signal()
      }
    }
    if semaphore.wait(timeout: .now() + timeoutSec) == .timedOut {
      return ["__bridgeError": "桥调用超时（\(method)）"]
    }
    if let bridgeError = bridgeError {
      return ["__bridgeError": bridgeError]
    }
    return payload
  }

  private func appendLog(_ text: String) {
    logLock.lock()
    if logs.count < 200 {
      logs.append(String(text.prefix(500)))
    }
    logLock.unlock()
  }

  private func drainLogs() -> [String] {
    logLock.lock()
    let drained = logs
    logs = []
    logLock.unlock()
    return drained
  }

  // MARK: - 上下文构建

  private func makeContext() -> JSContext {
    let vm = JSVirtualMachine()
    let context = JSContext(virtualMachine: vm)!
    context.exceptionHandler = { [weak self] _, exception in
      let message = exception?.toString() ?? "未知 JS 异常"
      self?.appendLog("JS 异常：\(message)")
      // 异常同时通过 evaluate 的返回值/ Promise reject 暴露，
      // 这里只记录日志，避免未捕获异常悄悄消失。
      self?.lastException = message
    }
    installBridges(into: context)
    return context
  }

  private var lastException: String?

  private func installBridges(into context: JSContext) {
    // console + log
    let logBlock: @convention(block) (String) -> Void = { [weak self] text in
      self?.appendLog(text)
    }
    context.setObject(logBlock, forKeyedSubscript: "__nativeLog" as NSString)
    context.evaluateScript(
      """
      var console = {
        log: function () { __nativeLog(Array.prototype.map.call(arguments, function (a) {
          return typeof a === 'string' ? a : JSON.stringify(a); }).join(' ')); },
        info: function () { console.log.apply(null, arguments); },
        warn: function () { console.log.apply(null, arguments); },
        error: function () { console.log.apply(null, arguments); }
      };
      var log = console.log;
      var print = console.log;
      """)

    // request(url, options) 同步版（drpy）：返回正文字符串；
    // options.withHeaders 时返回 JSON 字符串 {body, headers, status}。
    let requestBlock: @convention(block) (String, JSValue?) -> String = {
      [weak self] url, options in
      guard let self = self else { return "" }
      var args: [String: Any] = ["url": url]
      var withHeaders = false
      if let options = options, !options.isUndefined, !options.isNull,
        let dict = options.toDictionary() as? [String: Any]
      {
        if let method = dict["method"] as? String { args["method"] = method }
        if let headers = dict["headers"] as? [String: Any] {
          args["headers"] = headers.mapValues { "\($0)" }
        }
        if let body = dict["body"] as? String {
          args["body"] = body
        } else if let data = dict["data"] {
          if let form = data as? [String: Any] {
            args["formData"] = form.mapValues { "\($0)" }
          } else {
            args["body"] = "\(data)"
          }
        }
        withHeaders = (dict["withHeaders"] as? Bool) == true
      }
      let response = self.callBridgeSync(method: "request", args: args)
      guard let map = response as? [String: Any] else { return "" }
      if let error = map["__bridgeError"] as? String {
        self.appendLog("request 失败：\(error)")
        return ""
      }
      let body = map["body"] as? String ?? ""
      if withHeaders {
        let payload: [String: Any] = [
          "body": body,
          "headers": map["headers"] as? [String: Any] ?? [:],
          "status": map["status"] as? NSNumber ?? 0,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload),
          let text = String(data: data, encoding: .utf8)
        {
          return text
        }
      }
      return body
    }
    context.setObject(requestBlock, forKeyedSubscript: "request" as NSString)

    // req(url, options) Promise 版（catvod）：resolve {content, code, headers}
    let reqBlock: @convention(block) (String, JSValue?) -> JSValue? = {
      [weak self] url, options in
      guard let self = self, let context = self.context else { return nil }
      var args: [String: Any] = ["url": url]
      if let options = options, !options.isUndefined, !options.isNull,
        let dict = options.toDictionary() as? [String: Any]
      {
        if let method = dict["method"] as? String { args["method"] = method }
        if let headers = dict["headers"] as? [String: Any] {
          args["headers"] = headers.mapValues { "\($0)" }
        }
        if let body = dict["body"] as? String {
          args["body"] = body
        } else if let data = dict["data"] {
          if let form = data as? [String: Any] {
            args["formData"] = form.mapValues { "\($0)" }
          } else {
            args["body"] = "\(data)"
          }
        }
      }
      return JSValue(newPromiseIn: context) { resolve, reject in
        // 桥任务走全局队列：evaluate 正在 JS 队列上等 Promise settle，
        // 若排回同一串行队列会死锁。resolve 是 JS 函数，
        // 从原生代码调用它会进入 JS 并在返回时排空微任务队列，
        // then 回调随之触发。
        DispatchQueue.global(qos: .userInitiated).async {
          let response = self.callBridgeSync(method: "request", args: args)
          if let map = response as? [String: Any],
            let error = map["__bridgeError"] as? String
          {
            reject?.call(withArguments: [error])
            return
          }
          let map = response as? [String: Any] ?? [:]
          let payload: [String: Any] = [
            "content": map["body"] as? String ?? "",
            "code": map["status"] as? NSNumber ?? 0,
            "headers": map["headers"] as? [String: Any] ?? [:],
          ]
          resolve?.call(withArguments: [payload])
        }
      }
    }
    context.setObject(reqBlock, forKeyedSubscript: "req" as NSString)

    // 存储桥（同步）
    let getStorageBlock: @convention(block) (String) -> String = {
      [weak self] key in
      guard let self = self else { return "" }
      let value = self.callBridgeSync(
        method: "storageGet", args: ["key": key], timeoutSec: 5)
      return value as? String ?? ""
    }
    context.setObject(
      getStorageBlock, forKeyedSubscript: "getStorage" as NSString)
    let setStorageBlock: @convention(block) (String, String) -> Void = {
      [weak self] key, value in
      _ = self?.callBridgeSync(
        method: "storageSet", args: ["key": key, "value": value],
        timeoutSec: 5)
    }
    context.setObject(
      setStorageBlock, forKeyedSubscript: "setStorage" as NSString)
    let deleteStorageBlock: @convention(block) (String) -> Void = {
      [weak self] key in
      _ = self?.callBridgeSync(
        method: "storageDelete", args: ["key": key], timeoutSec: 5)
    }
    context.setObject(
      deleteStorageBlock, forKeyedSubscript: "deleteStorage" as NSString)

    // 通用 Promise 桥（组件 Widget.tmdb 等）
    let bridgeCallBlock: @convention(block) (String, JSValue?) -> JSValue? = {
      [weak self] method, argsValue in
      guard let self = self, let context = self.context else { return nil }
      var args: [String: Any] = [:]
      if let argsValue = argsValue, !argsValue.isUndefined, !argsValue.isNull,
        let dict = argsValue.toDictionary() as? [String: Any]
      {
        args = dict
      }
      return JSValue(newPromiseIn: context) { resolve, reject in
        DispatchQueue.global(qos: .userInitiated).async {
          let response = self.callBridgeSync(method: method, args: args)
          if let map = response as? [String: Any],
            let error = map["__bridgeError"] as? String
          {
            reject?.call(withArguments: [error])
            return
          }
          resolve?.call(withArguments: [response ?? NSNull()])
        }
      }
    }
    context.setObject(
      bridgeCallBlock, forKeyedSubscript: "__bridgeCall" as NSString)
  }

  // MARK: - 执行

  func evaluate(
    script: String, timeoutMs: Int,
    completion: @escaping ([String: Any]) -> Void
  ) {
    let finishLock = NSLock()
    var finished = false
    func finish(_ payload: [String: Any]) {
      finishLock.lock()
      if finished {
        finishLock.unlock()
        return
      }
      finished = true
      finishLock.unlock()
      completion(payload)
    }

    // 超时看门狗：JSC 无公开中断 API，超时只返回错误并废弃会话。
    DispatchQueue.global().asyncAfter(
      deadline: .now() + .milliseconds(max(timeoutMs, 1000))
    ) { [weak self] in
      finish([
        "ok": false,
        "error": "JS 执行超时（\(timeoutMs / 1000) 秒，会话已废弃）",
        "logs": self?.drainLogs() ?? [],
        "timedOut": true,
      ])
    }

    queue.async { [weak self] in
      guard let self = self else { return }
      if self.context == nil {
        self.context = self.makeContext()
      }
      guard let context = self.context else {
        finish([
          "ok": false, "error": "JSContext 创建失败",
          "logs": self.drainLogs(), "timedOut": false,
        ])
        return
      }
      self.lastException = nil
      let value = context.evaluateScript(script)
      if let exception = self.lastException {
        finish([
          "ok": false, "error": exception,
          "logs": self.drainLogs(), "timedOut": false,
        ])
        return
      }
      guard let value = value, !value.isUndefined, !value.isNull else {
        finish([
          "ok": true, "value": "", "logs": self.drainLogs(),
          "timedOut": false,
        ])
        return
      }
      // Promise：等 settle（在 JS 队列上阻塞等待，桥调用走主线程）
      if value.hasProperty("then"),
        let then = value.forProperty("then"), then.isObject
      {
        let semaphore = DispatchSemaphore(value: 0)
        var resolved: String?
        var rejected: String?
        let onFulfilled: @convention(block) (JSValue?) -> Void = { result in
          resolved = JsSession.stringify(result)
          semaphore.signal()
        }
        let onRejected: @convention(block) (JSValue?) -> Void = { error in
          rejected = error?.toString() ?? "Promise rejected"
          semaphore.signal()
        }
        value.invokeMethod(
          "then",
          withArguments: [
            JSValue(object: onFulfilled, in: context) as Any,
            JSValue(object: onRejected, in: context) as Any,
          ])
        // 等待期间 JS 队列被占住：同步 request 的桥回调走主线程、
        // req/__bridgeCall 的桥任务走全局队列，均不依赖本队列，
        // 因此不会死锁；真正死循环时由看门狗超时返回。
        _ = semaphore.wait(
          timeout: .now() + .milliseconds(max(timeoutMs, 1000)))
        if let rejected = rejected {
          finish([
            "ok": false, "error": rejected,
            "logs": self.drainLogs(), "timedOut": false,
          ])
        } else if let resolved = resolved {
          finish([
            "ok": true, "value": resolved,
            "logs": self.drainLogs(), "timedOut": false,
          ])
        }
        // 超时情形由看门狗 finish，这里不重复。
        return
      }
      finish([
        "ok": true, "value": JsSession.stringify(value) ?? "",
        "logs": self.drainLogs(), "timedOut": false,
      ])
    }
  }

  private static func stringify(_ value: JSValue?) -> String? {
    guard let value = value, !value.isUndefined, !value.isNull else {
      return ""
    }
    if value.isString {
      return value.toString()
    }
    if value.isNumber || value.isBoolean {
      return value.toString()
    }
    if let context = value.context,
      let json = context.objectForKeyedSubscript("JSON"),
      let text = json.invokeMethod("stringify", withArguments: [value]),
      text.isString
    {
      return text.toString()
    }
    return value.toString()
  }
}
