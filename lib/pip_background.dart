/// 画中画 + 后台播放 Dart 侧（D 组）：
/// - PiP 走 AVPlayer platform view 的 channel（见 engines.dart
///   AvPlayerEngine.startPictureInPicture 与 AppDelegate.swift
///   AVPictureInPictureController）；
/// - 后台/锁屏控制走全局 channel `lgp/background`：
///   Dart → 原生 setNowPlaying/clearNowPlaying（MPNowPlayingInfoCenter），
///   原生 → Dart remoteCommand（MPRemoteCommandCenter：
///   play/pause/toggle/seek/next/previous）。
library;

import 'package:flutter/services.dart';

class RemoteCommand {
  const RemoteCommand(this.command, {this.position});
  final String command; // play/pause/toggle/seek/next/previous
  final Duration? position;
}

class BackgroundPlayback {
  BackgroundPlayback._();
  static final BackgroundPlayback instance = BackgroundPlayback._();

  static const _channel = MethodChannel('lgp/background');
  void Function(RemoteCommand)? _handler;
  bool _handlerInstalled = false;

  /// 注册锁屏/耳机远程命令回调（播放器页持有，退出时传 null）。
  void setRemoteCommandHandler(void Function(RemoteCommand)? handler) {
    _handler = handler;
    if (!_handlerInstalled) {
      _handlerInstalled = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'remoteCommand') {
          final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
          final ms = (args['positionMs'] as num?)?.toInt();
          _handler?.call(
            RemoteCommand(
              '${args['command'] ?? ''}',
              position: ms == null ? null : Duration(milliseconds: ms),
            ),
          );
        }
        return null;
      });
    }
  }

  Future<void> setNowPlaying({
    required String title,
    String episodeName = '',
    required Duration position,
    required Duration duration,
    required bool playing,
    double rate = 1,
  }) async {
    try {
      await _channel.invokeMethod('setNowPlaying', {
        'title': title,
        'episodeName': episodeName,
        'positionMs': position.inMilliseconds,
        'durationMs': duration.inMilliseconds,
        'playing': playing,
        'rate': rate,
      });
    } on MissingPluginException {
      // 非 iOS / 测试环境无原生实现，静默。
    } catch (_) {}
  }

  Future<void> clearNowPlaying() async {
    try {
      await _channel.invokeMethod('clearNowPlaying');
    } catch (_) {}
  }
}
