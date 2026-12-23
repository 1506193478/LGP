import AVFoundation
import AVKit
import Flutter
import MediaPlayer
import UIKit
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var jsSandbox: JsSandboxPlugin?
  private var backgroundPlugin: BackgroundPlaybackPlugin?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // 后台音频：播放器切后台继续出声（Info.plist 已声明 audio 模式）。
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    try? AVAudioSession.sharedInstance().setActive(true)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // AVPlayer 内核 platform view（LGP四内核之一）。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AvPlayerViewPlugin") {
      registrar.register(
        AvPlayerViewFactory(messenger: registrar.messenger()),
        withId: "lgp/avplayer")
    }
    // JS 代码源 / 组件沙盒（JavaScriptCore，见 JsSandbox.swift）。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "JsSandboxPlugin") {
      jsSandbox = JsSandboxPlugin(messenger: registrar.messenger())
    }
    // WKWebView 网页源（window.fm/嗅探）+ 文件夹安全书签。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NativeBridgePlugin") {
      NativeBridge.register(with: registrar)
    }
    // 后台/锁屏控制：MPNowPlayingInfoCenter + MPRemoteCommandCenter。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BackgroundPlaybackPlugin") {
      backgroundPlugin = BackgroundPlaybackPlugin(messenger: registrar.messenger())
    }
    // 海报视频预览（静音预告嵌入播放）platform view。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PreviewViewPlugin") {
      registrar.register(
        PreviewViewFactory(messenger: registrar.messenger()),
        withId: "lgp/preview")
    }
  }
}

// MARK: - AVPlayer platform view

final class AvPlayerViewFactory: NSObject, FlutterPlatformViewFactory {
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
    return AvPlayerPlatformView(frame: frame, viewId: viewId, messenger: messenger)
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }
}

final class PlayerContainerView: UIView {
  weak var playerLayer: AVPlayerLayer?
  override func layoutSubviews() {
    super.layoutSubviews()
    playerLayer?.frame = bounds
  }
}

final class AvPlayerPlatformView: NSObject, FlutterPlatformView,
  AVPictureInPictureControllerDelegate
{
  private let containerView: PlayerContainerView
  private let playerLayer = AVPlayerLayer()
  private let player = AVPlayer()
  private let channel: FlutterMethodChannel
  private var timeObserver: Any?
  private var statusObservation: NSKeyValueObservation?
  private var sizeObservation: NSKeyValueObservation?
  private var rate: Float = 1.0
  private var pipController: AVPictureInPictureController?

  init(frame: CGRect, viewId: Int64, messenger: FlutterBinaryMessenger) {
    containerView = PlayerContainerView(frame: frame)
    containerView.backgroundColor = .black
    channel = FlutterMethodChannel(
      name: "lgp/avplayer_\(viewId)", binaryMessenger: messenger)
    super.init()

    playerLayer.player = player
    playerLayer.videoGravity = .resizeAspect
    // 画中画（iOS 16）：AVPictureInPictureController 绑 playerLayer；
    // Info.plist 已声明 audio 后台模式，切后台可继续。
    if AVPictureInPictureController.isPictureInPictureSupported() {
      pipController = AVPictureInPictureController(playerLayer: playerLayer)
      pipController?.delegate = self
      pipController?.canStartPictureInPictureAutomaticallyFromInline = true
    }
    playerLayer.frame = containerView.bounds
    containerView.playerLayer = playerLayer
    containerView.layer.addSublayer(playerLayer)

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "open":
        self.open(args)
        result(nil)
      case "play":
        self.player.play()
        self.player.rate = self.rate
        result(nil)
      case "pause":
        self.player.pause()
        result(nil)
      case "seek":
        let ms = (args["ms"] as? NSNumber)?.doubleValue ?? 0
        self.player.seek(
          to: CMTime(seconds: ms / 1000.0, preferredTimescale: 600),
          toleranceBefore: .zero, toleranceAfter: .zero)
        result(nil)
      case "setRate":
        self.rate = (args["rate"] as? NSNumber)?.floatValue ?? 1.0
        if self.player.timeControlStatus == .playing {
          self.player.rate = self.rate
        }
        result(nil)
      case "setVolume":
        self.player.volume = (args["volume"] as? NSNumber)?.floatValue ?? 1.0
        result(nil)
      case "selectAudioTrack":
        self.selectTrack(id: args["id"] as? String, characteristic: .audible)
        result(nil)
      case "selectSubtitleTrack":
        self.selectTrack(id: args["id"] as? String, characteristic: .legible)
        result(nil)
      case "startPiP":
        result(self.startPictureInPicture())
      case "stopPiP":
        self.pipController?.stopPictureInPicture()
        result(nil)
      case "dispose":
        self.teardown()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    timeObserver = player.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
      queue: .main
    ) { [weak self] time in
      guard let self = self else { return }
      let seconds = CMTimeGetSeconds(time)
      if seconds.isFinite {
        self.channel.invokeMethod("onPosition", arguments: ["ms": Int(seconds * 1000)])
      }
      if let item = self.player.currentItem {
        let duration = CMTimeGetSeconds(item.duration)
        if duration.isFinite && duration > 0 {
          self.channel.invokeMethod("onDuration", arguments: ["ms": Int(duration * 1000)])
        }
        self.channel.invokeMethod("onPlaying", arguments: [
          "playing": self.player.timeControlStatus == .playing,
          "buffering": item.isPlaybackBufferEmpty && !item.isPlaybackLikelyToKeepUp,
        ])
      }
    }
  }

  func view() -> UIView {
    return containerView
  }

  private func open(_ args: [String: Any]) {
    guard let urlString = args["url"] as? String, !urlString.isEmpty else { return }
    let headers = args["headers"] as? [String: String] ?? [:]
    rate = (args["rate"] as? NSNumber)?.floatValue ?? 1.0
    let startMs = (args["startMs"] as? NSNumber)?.doubleValue ?? 0

    let url: URL
    if urlString.hasPrefix("/") {
      url = URL(fileURLWithPath: urlString)
    } else if let parsed = URL(string: urlString) {
      url = parsed
    } else {
      channel.invokeMethod("onError", arguments: ["message": "无效的播放地址"])
      return
    }

    var options: [String: Any] = [:]
    if !headers.isEmpty {
      options["AVURLAssetHTTPHeaderFieldsKey"] = headers
    }
    let asset = AVURLAsset(url: url, options: options)
    let item = AVPlayerItem(asset: asset)
    // 内核设置「缓冲时长」真应用（0 = 系统自动）。
    let bufferSeconds = (args["bufferSeconds"] as? NSNumber)?.doubleValue ?? 0
    if bufferSeconds > 0 {
      item.preferredForwardBufferDuration = bufferSeconds
    }

    statusObservation?.invalidate()
    sizeObservation?.invalidate()
    statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      guard let self = self else { return }
      if item.status == .failed {
        self.channel.invokeMethod("onError", arguments: [
          "message": item.error?.localizedDescription ?? "AVPlayer 播放失败"
        ])
      } else if item.status == .readyToPlay {
        self.reportTracks(asset: asset)
      }
    }
    sizeObservation = item.observe(\.presentationSize, options: [.new]) { [weak self] item, _ in
      let size = item.presentationSize
      if size.width > 0 && size.height > 0 {
        self?.channel.invokeMethod("onVideoSize", arguments: [
          "width": Double(size.width), "height": Double(size.height),
        ])
      }
    }
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(itemFailed(_:)),
      name: .AVPlayerItemFailedToPlayToEndTime,
      object: item)

    player.replaceCurrentItem(with: item)
    if startMs > 0 {
      player.seek(to: CMTime(seconds: startMs / 1000.0, preferredTimescale: 600))
    }
    player.play()
    player.rate = rate
  }

  @objc private func itemFailed(_ note: Notification) {
    let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
    channel.invokeMethod("onError", arguments: [
      "message": error?.localizedDescription ?? "AVPlayer 播放中断"
    ])
  }

  private func reportTracks(asset: AVAsset) {
    func options(_ characteristic: AVMediaCharacteristic) -> [[String: Any]] {
      guard let group = asset.mediaSelectionGroup(forMediaCharacteristic: characteristic)
      else { return [] }
      return group.options.enumerated().map { index, option in
        ["id": "\(index)", "label": option.displayName]
      }
    }
    channel.invokeMethod("onTracks", arguments: [
      "audio": options(.audible),
      "subtitle": options(.legible),
    ])
  }

  private func selectTrack(id: String?, characteristic: AVMediaCharacteristic) {
    guard let id = id, let index = Int(id),
      let item = player.currentItem,
      let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: characteristic),
      group.options.indices.contains(index)
    else { return }
    item.select(group.options[index], in: group)
  }

  private func startPictureInPicture() -> [String: Any] {
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      return ["ok": false, "message": "这台设备不支持画中画"]
    }
    guard let pip = pipController else {
      return ["ok": false, "message": "画中画控制器未就绪"]
    }
    if pip.isPictureInPictureActive {
      return ["ok": true, "message": "已在画中画中"]
    }
    guard pip.isPictureInPicturePossible else {
      return ["ok": false, "message": "画面还没准备好，稍等开始播放后再试画中画"]
    }
    pip.startPictureInPicture()
    return ["ok": true, "message": ""]
  }

  // MARK: AVPictureInPictureControllerDelegate

  func pictureInPictureControllerDidStartPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    channel.invokeMethod("onPipChanged", arguments: ["active": true])
  }

  func pictureInPictureControllerDidStopPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    channel.invokeMethod("onPipChanged", arguments: ["active": false])
  }

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler:
      @escaping (Bool) -> Void
  ) {
    // 播放器页一直在导航栈里，直接恢复即可。
    completionHandler(true)
  }

  private func teardown() {
    pipController?.stopPictureInPicture()
    player.pause()
    player.replaceCurrentItem(with: nil)
    if let observer = timeObserver {
      player.removeTimeObserver(observer)
      timeObserver = nil
    }
    statusObservation?.invalidate()
    sizeObservation?.invalidate()
    NotificationCenter.default.removeObserver(self)
  }

  deinit {
    teardown()
  }
}


// MARK: - 后台播放 / 锁屏控制

/// MPNowPlayingInfoCenter（锁屏/控制中心显示）+ MPRemoteCommandCenter
/// （播放/暂停/进度/上下集）。命令经 channel 回 Dart 播放器执行，
/// MPV 与 AVPlayer 内核共用。Info.plist UIBackgroundModes 含 audio。
final class BackgroundPlaybackPlugin: NSObject {
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(
      name: "lgp/background", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "setNowPlaying":
        self.setNowPlaying(args)
        result(nil)
      case "clearNowPlaying":
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    registerRemoteCommands()
  }

  private func setNowPlaying(_ args: [String: Any]) {
    let title = args["title"] as? String ?? ""
    let episode = args["episodeName"] as? String ?? ""
    let positionMs = (args["positionMs"] as? NSNumber)?.doubleValue ?? 0
    let durationMs = (args["durationMs"] as? NSNumber)?.doubleValue ?? 0
    let playing = args["playing"] as? Bool ?? false
    let rate = (args["rate"] as? NSNumber)?.doubleValue ?? 1.0
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: episode.isEmpty ? title : "\(title) · \(episode)",
      MPNowPlayingInfoPropertyElapsedPlaybackTime: positionMs / 1000.0,
      MPNowPlayingInfoPropertyPlaybackRate: playing ? rate : 0.0,
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
    ]
    if durationMs > 0 {
      info[MPMediaItemPropertyPlaybackDuration] = durationMs / 1000.0
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
  }

  private func send(_ command: String, positionMs: Int? = nil) {
    var args: [String: Any] = ["command": command]
    if let positionMs = positionMs { args["positionMs"] = positionMs }
    channel.invokeMethod("remoteCommand", arguments: args)
  }

  private func registerRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()
    center.playCommand.isEnabled = true
    center.playCommand.addTarget { [weak self] _ in
      self?.send("play")
      return .success
    }
    center.pauseCommand.isEnabled = true
    center.pauseCommand.addTarget { [weak self] _ in
      self?.send("pause")
      return .success
    }
    center.togglePlayPauseCommand.isEnabled = true
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.send("toggle")
      return .success
    }
    center.nextTrackCommand.isEnabled = true
    center.nextTrackCommand.addTarget { [weak self] _ in
      self?.send("next")
      return .success
    }
    center.previousTrackCommand.isEnabled = true
    center.previousTrackCommand.addTarget { [weak self] _ in
      self?.send("previous")
      return .success
    }
    center.changePlaybackPositionCommand.isEnabled = true
    center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let event = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      self?.send("seek", positionMs: Int(event.positionTime * 1000))
      return .success
    }
  }
}

// MARK: - 海报视频预览 platform view（WKWebView 静音嵌入预告）

final class PreviewViewFactory: NSObject, FlutterPlatformViewFactory {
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
    let params = args as? [String: Any] ?? [:]
    return PreviewPlatformView(
      frame: frame, viewId: viewId, messenger: messenger,
      urlString: params["url"] as? String ?? "")
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }
}

final class PreviewPlatformView: NSObject, FlutterPlatformView, WKNavigationDelegate {
  private let webView: WKWebView
  private let channel: FlutterMethodChannel

  init(frame: CGRect, viewId: Int64, messenger: FlutterBinaryMessenger, urlString: String) {
    let config = WKWebViewConfiguration()
    // 允许静音自动播放（预告预览不抢声音）。
    config.mediaTypesRequiringUserActionForPlayback = []
    config.allowsInlineMediaPlayback = true
    webView = WKWebView(frame: frame, configuration: config)
    channel = FlutterMethodChannel(
      name: "lgp/preview_\(viewId)", binaryMessenger: messenger)
    super.init()
    webView.navigationDelegate = self
    webView.isOpaque = false
    webView.backgroundColor = .black
    webView.scrollView.isScrollEnabled = false
    webView.isUserInteractionEnabled = false
    if let url = URL(string: urlString) {
      webView.load(URLRequest(url: url))
    } else {
      channel.invokeMethod("onError", arguments: nil)
    }
  }

  func view() -> UIView {
    return webView
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    channel.invokeMethod("onLoaded", arguments: nil)
  }

  func webView(
    _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error
  ) {
    channel.invokeMethod("onError", arguments: nil)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    channel.invokeMethod("onError", arguments: nil)
  }

  deinit {
    webView.stopLoading()
    webView.navigationDelegate = nil
  }
}
