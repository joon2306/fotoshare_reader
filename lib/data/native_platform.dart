import 'dart:io';

import 'package:flutter/services.dart';

/// What happened in the share sheet.
enum ShareOutcome { sent, notSent, help }

/// Calls the iOS side of the app (ios/Runner/AppDelegate.swift).
///
/// Every method has a safe default when the platform code is missing, such as
/// in unit tests or on another platform.
class NativePlatform {
  static const _channel = MethodChannel('com.fotoshare.reader/platform');

  Future<String> appVersion() async {
    try {
      return await _channel.invokeMethod<String>('appVersion') ?? 'unknown';
    } on MissingPluginException {
      return 'unknown';
    } on PlatformException {
      return 'unknown';
    }
  }

  /// Finds the booth server on the local network by its Bonjour service and
  /// server id. Returns its `http://address:port`, or null if it was not found.
  Future<String?> discoverServer(String serverId) async {
    if (!Platform.isIOS) return null;
    try {
      final address = await _channel
          .invokeMethod<String>('discoverServer', {'serverId': serverId})
          .timeout(const Duration(seconds: 8), onTimeout: () => null);
      return (address == null || address.isEmpty) ? null : address;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Opens the iOS share sheet with the files. The sheet has a "Help" action
  /// besides the usual ones; choosing it returns [ShareOutcome.help].
  Future<ShareOutcome> shareFiles(List<String> paths) async {
    final result = await _channel.invokeMapMethod<String, Object?>('shareFiles', {'paths': paths});
    if (result == null) return ShareOutcome.notSent;
    if (result['activity'] == helpActivityType) return ShareOutcome.help;
    return result['completed'] == true ? ShareOutcome.sent : ShareOutcome.notSent;
  }

  /// The activity type of the Help action. Must match AppDelegate.swift.
  static const helpActivityType = 'com.fotoshare.reader.help';

  /// Free space on the device in bytes, or -1 when it is unknown.
  Future<int> freeDiskBytes() async {
    if (!Platform.isIOS) return -1;
    try {
      return await _channel.invokeMethod<int>('freeDiskBytes') ?? -1;
    } on PlatformException {
      return -1;
    } on MissingPluginException {
      return -1;
    }
  }

  /// Turns the screen brightness up and keeps the screen awake, for QR codes.
  /// Turning it off restores the previous brightness.
  Future<void> setBoostBrightness(bool enabled) async {
    if (!Platform.isIOS) return;
    try {
      await _channel.invokeMethod<void>('setBoostBrightness', {'enabled': enabled});
    } on PlatformException {
      // Brightness is a convenience; the QR code still works without it.
    } on MissingPluginException {
      // Same as above, for builds without the native side.
    }
  }
}
