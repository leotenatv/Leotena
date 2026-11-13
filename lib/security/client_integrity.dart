import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('com.ghettodevelopers.leotena/integrity');

/// Why the app is held back. [apps] lists detected capture apps by name.
class IntegrityResult {
  final bool blocked;
  final String reason;
  final List<DetectedApp> apps;

  const IntegrityResult({
    required this.blocked,
    this.reason = '',
    this.apps = const [],
  });

  static const clear = IntegrityResult(blocked: false);

  String get message {
    switch (reason) {
      case 'vpn':
        return 'Programu imegundua VPN inayotumika. Programu za kunasa mtandao '
            'kama HTTP Canary na Reqable hutumia VPN. Zima VPN, kisha ufungue Leotena tena.';
      case 'proxy':
        return 'Programu imegundua proxy kwenye mtandao wako. '
            'Zima proxy, kisha ufungue Leotena tena.';
      case 'tamper':
        return 'Programu imegundua zana ya kubadili programu au kuchunguza kifaa. '
            'Ondoa zana hiyo, kisha ufungue Leotena tena.';
      default:
        return 'Programu imegundua kisomaji cha mtandao au zana ya kubadili programu. '
            'Ondoa programu hizo, zima proxy na VPN, kisha ufungue Leotena tena.';
    }
  }
}

class DetectedApp {
  final String packageName;
  final String label;
  const DetectedApp(this.packageName, this.label);
}

/// Checks for a sniffer app, a system proxy, an active VPN, or a tamper tool.
Future<IntegrityResult> clientIntegrity() async {
  if (kIsWeb) return IntegrityResult.clear;
  try {
    if (!Platform.isAndroid && !Platform.isWindows) return IntegrityResult.clear;
  } catch (_) {
    return IntegrityResult.clear;
  }
  if (_environmentProxy()) return const IntegrityResult(blocked: true, reason: 'proxy');
  try {
    final raw = await _channel.invokeMethod<Object?>('inspect');
    if (raw is Map && raw['blocked'] == true) {
      final apps = <DetectedApp>[];
      final list = raw['apps'];
      if (list is List) {
        for (final item in list) {
          if (item is! Map) continue;
          final pkg = item['packageName']?.toString() ?? '';
          if (pkg.isEmpty) continue;
          apps.add(DetectedApp(pkg, item['label']?.toString() ?? pkg));
        }
      }
      return IntegrityResult(
        blocked: true,
        reason: raw['reason']?.toString() ?? '',
        apps: apps,
      );
    }
  } on MissingPluginException {
    return IntegrityResult.clear;
  } catch (_) {
    return IntegrityResult.clear;
  }
  return IntegrityResult.clear;
}

/// Opens the system settings page for a flagged app (Android only).
Future<void> openFlaggedAppSettings(String packageName) async {
  try {
    await _channel.invokeMethod<Object?>('openAppSettings', {'packageName': packageName});
  } catch (_) {
    // Keep the block screen visible if the settings page cannot open.
  }
}

bool _environmentProxy() {
  // Windows hotspot and shared Wi-Fi often set a proxy variable. That is a
  // network setting, not a sniffer, and must not block playback.
  try {
    if (Platform.isWindows) return false;
  } catch (_) {
    return false;
  }
  const keys = [
    'HTTP_PROXY',
    'HTTPS_PROXY',
    'ALL_PROXY',
    'http_proxy',
    'https_proxy',
    'all_proxy',
  ];
  for (final key in keys) {
    final value = Platform.environment[key];
    if (value != null && value.trim().isNotEmpty) return true;
  }
  return false;
}
