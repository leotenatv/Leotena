/// Web builds have no local playback proxy.
Future<String?> localPlaybackProxyOrigin() async => null;

Future<String?> windowsPlaybackProxyOrigin() async => null;

Future<String?> windowsProxiedPlaybackUrl(String rawUrl) async => null;

String? publishLocalPlayer(String html) => null;

String? publishWindowsPlayer(String html) => null;

void preconnectLocalPlayback(String rawUrl) {}
