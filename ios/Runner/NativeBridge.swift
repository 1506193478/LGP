import Flutter
import UIKit
import UniformTypeIdentifiers
import WebKit

// 原生桥（C 组）：
// 1. WKWebView platform view（HTML 网页源 / window.fm）
// 2. 文件夹安全书签（本地文件夹挂载重启后恢复访问）
// 全部使用 iOS 16 可用 API，人工核对：
// - WKWebViewConfiguration.websiteDataStore = .nonPersistent()（iOS 9+）
// - WKUserScript / WKScriptMessageHandler（iOS 8+）
// - WKNavigationDelegate decidePolicyFor（iOS 8+）
// - UIDocumentPickerViewController(forOpeningContentTypes:) + UTType.folder（iOS 14+）
// - URL.bookmarkData / URL(resolvingBookmarkData:)（iOS 8+，security scope iOS 8+）

enum NativeBridge {
  // 必须强持有：channel handler 弱引用 self，临时对象释放后书签通道失效。
  private static var folderBookmarkChannel: FolderBookmarkChannel?

  static func register(with registrar: FlutterPluginRegistrar) {
    registrar.register(
      WebViewFactory(messenger: registrar.messenger()),
      withId: "lgp/webview")
    folderBookmarkChannel = FolderBookmarkChannel(
      messenger: registrar.messenger())
    folderBookmarkChannel?.register()
  }
}

// MARK: - WKWebView platform view

final class WebViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return WebPlatformView(frame: frame, viewId: viewId, messenger: messenger)
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }
}

final class WebPlatformView: NSObject, FlutterPlatformView, WKNavigationDelegate,
  WKUIDelegate, WKScriptMessageHandler
{
  private let webView: WKWebView
  private let channel: FlutterMethodChannel
  private var bridgeScript = ""

  private static let mediaExtensions: Set<String> = [
    "m3u8", "mp4", "mov", "m4v", "mkv", "ts", "m2ts", "flv", "webm", "mpd",
  ]

  init(frame: CGRect, viewId: Int64, messenger: FlutterBinaryMessenger) {
    let config = WKWebViewConfiguration()
    // 沙箱：非持久化数据存储，Cookie/缓存/localStorage 关掉页面即清，
    // 网页拿不到 App 的任何数据（凭据、源配置都在原生侧）。
    config.websiteDataStore = .nonPersistent()
    config.allowsInlineMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []
    config.defaultWebpagePreferences.allowsContentJavaScript = true
    webView = WKWebView(frame: frame, configuration: config)
    webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    webView.allowsBackForwardNavigationGestures = true
    channel = FlutterMethodChannel(
      name: "lgp/webview_\(viewId)", binaryMessenger: messenger)
    super.init()

    webView.navigationDelegate = self
    webView.uiDelegate = self
    let controller = webView.configuration.userContentController
    controller.add(self, name: "fm")
    controller.add(self, name: "sniff")
    controller.add(self, name: "fmLog")

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "load":
        self.load(args)
        result(nil)
      case "reload":
        self.webView.reload()
        result(nil)
      case "goBack":
        if self.webView.canGoBack { self.webView.goBack() }
        result(nil)
      case "goForward":
        if self.webView.canGoForward { self.webView.goForward() }
        result(nil)
      case "evaluate":
        let js = args["js"] as? String ?? ""
        self.webView.evaluateJavaScript(js) { value, _ in
          result(value as? String)
        }
      case "dispose":
        self.teardown()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func view() -> UIView {
    return webView
  }

  private func load(_ args: [String: Any]) {
    bridgeScript = args["bridgeScript"] as? String ?? ""
    if let ua = args["userAgent"] as? String, !ua.isEmpty {
      webView.customUserAgent = ua
    }
    // 注入 window.fm 桥 + 嗅探脚本：documentStart 保证页面脚本之前就绪，
    // forMainFrameOnly=false 让 iframe 里的播放器也能回传。
    let controller = webView.configuration.userContentController
    controller.removeAllUserScripts()
    if !bridgeScript.isEmpty {
      controller.addUserScript(
        WKUserScript(
          source: bridgeScript,
          injectionTime: .atDocumentStart,
          forMainFrameOnly: false))
    }
    guard let urlString = args["url"] as? String, !urlString.isEmpty else { return }
    if (args["isLocalFile"] as? Bool) == true {
      let fileURL = URL(fileURLWithPath: urlString)
      webView.loadFileURL(
        fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
      return
    }
    guard let url = URL(string: urlString) else {
      channel.invokeMethod("onError", arguments: ["message": "无效的网页地址"])
      return
    }
    webView.load(URLRequest(url: url))
  }

  // MARK: WKScriptMessageHandler（window.fm / 嗅探回传）

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    let body = (message.body as? String) ?? ""
    let pageUrl = webView.url?.absoluteString ?? ""
    switch message.name {
    case "fm":
      channel.invokeMethod(
        "onFmPlay", arguments: ["payload": body, "pageUrl": pageUrl])
    case "sniff":
      channel.invokeMethod(
        "onSniff", arguments: ["payload": body, "pageUrl": pageUrl])
    case "fmLog":
      channel.invokeMethod("onFmLog", arguments: ["message": body])
    default:
      break
    }
  }

  // MARK: WKNavigationDelegate（导航拦截嗅探 + 状态回传）

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    if let url = navigationAction.request.url {
      reportIfMedia(url)
    }
    decisionHandler(.allow)
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
  ) {
    if let url = navigationResponse.response.url {
      reportIfMedia(url)
    }
    // 媒体响应不让 WebView 自己播，候选已回传嗅探列表点播。
    if let mime = navigationResponse.response.mimeType,
      mime.hasPrefix("video/") || mime == "application/vnd.apple.mpegurl"
        || mime == "application/x-mpegurl"
    {
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  private func reportIfMedia(_ url: URL) {
    let ext = url.pathExtension.lowercased()
    guard WebPlatformView.mediaExtensions.contains(ext) else { return }
    channel.invokeMethod(
      "onSniff",
      arguments: [
        "payload": "{\"url\":\"\(url.absoluteString)\"}",
        "pageUrl": webView.url?.absoluteString ?? "",
        "from": "navigation",
      ])
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    channel.invokeMethod(
      "onPageStarted", arguments: ["url": webView.url?.absoluteString ?? ""])
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    channel.invokeMethod(
      "onPageFinished",
      arguments: [
        "url": webView.url?.absoluteString ?? "",
        "title": webView.title ?? "",
        "canGoBack": webView.canGoBack,
        "canGoForward": webView.canGoForward,
      ])
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    // -999 是被后续导航取消，不算错误。
    if (error as NSError).code == NSURLErrorCancelled { return }
    channel.invokeMethod(
      "onError", arguments: ["message": error.localizedDescription])
  }

  func webView(
    _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error
  ) {
    if (error as NSError).code == NSURLErrorCancelled { return }
    channel.invokeMethod(
      "onError", arguments: ["message": error.localizedDescription])
  }

  // 弹窗（target=_blank）在同一 WebView 打开，避免丢页面。
  func webView(
    _ webView: WKWebView,
    createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if navigationAction.targetFrame == nil {
      webView.load(navigationAction.request)
    }
    return nil
  }

  private func teardown() {
    webView.stopLoading()
    let controller = webView.configuration.userContentController
    controller.removeScriptMessageHandler(forName: "fm")
    controller.removeScriptMessageHandler(forName: "sniff")
    controller.removeScriptMessageHandler(forName: "fmLog")
    controller.removeAllUserScripts()
  }

  deinit {
    teardown()
  }
}

// MARK: - 文件夹安全书签

final class FolderBookmarkChannel: NSObject, UIDocumentPickerDelegate {
  private let channel: FlutterMethodChannel
  private var pickResult: FlutterResult?
  // 已开始 security-scoped 访问的 URL，进程生命周期内保持，
  // 保证 Dart 侧 scanFolder / 播放本地文件期间权限有效。
  private var accessedURLs: [URL] = []

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(
      name: "lgp/bookmark", binaryMessenger: messenger)
    super.init()
  }

  func register() {
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "pickFolder":
        self.pickFolder(result: result)
      case "createBookmark":
        result(self.createBookmark(path: args["path"] as? String ?? ""))
      case "resolveBookmark":
        result(self.resolveBookmark(base64: args["bookmark"] as? String ?? ""))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func rootViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
      ?? scenes.first?.windows.first
    var vc = window?.rootViewController
    while let presented = vc?.presentedViewController {
      vc = presented
    }
    return vc
  }

  private func pickFolder(result: @escaping FlutterResult) {
    guard let presenter = rootViewController() else {
      result(nil)
      return
    }
    pickResult = result
    let picker = UIDocumentPickerViewController(
      forOpeningContentTypes: [.folder], asCopy: false)
    picker.delegate = self
    picker.allowsMultipleSelection = false
    presenter.present(picker, animated: true)
  }

  func documentPicker(
    _ controller: UIDocumentPickerViewController,
    didPickDocumentsAt urls: [URL]
  ) {
    guard let url = urls.first else {
      pickResult?(nil)
      pickResult = nil
      return
    }
    _ = url.startAccessingSecurityScopedResource()
    accessedURLs.append(url)
    let bookmark = (try? url.bookmarkData(
      options: .minimalBookmark,
      includingResourceValuesForKeys: nil,
      relativeTo: nil))?.base64EncodedString() ?? ""
    pickResult?(["path": url.path, "bookmark": bookmark])
    pickResult = nil
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pickResult?(nil)
    pickResult = nil
  }

  private func createBookmark(path: String) -> String {
    guard !path.isEmpty else { return "" }
    let url = URL(fileURLWithPath: path)
    let data = try? url.bookmarkData(
      options: .minimalBookmark,
      includingResourceValuesForKeys: nil,
      relativeTo: nil)
    return data?.base64EncodedString() ?? ""
  }

  private func resolveBookmark(base64: String) -> String? {
    guard let data = Data(base64Encoded: base64) else { return nil }
    var stale = false
    guard
      let url = try? URL(
        resolvingBookmarkData: data,
        options: .withoutUI,
        relativeTo: nil,
        bookmarkDataIsStale: &stale)
    else { return nil }
    _ = url.startAccessingSecurityScopedResource()
    accessedURLs.append(url)
    return url.path
  }
}
