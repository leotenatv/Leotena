import 'package:leotena/player/cdn_token_headers.dart';
import 'package:leotena/player/stream_url_utils.dart';

const playbackUserAgent =
    'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

/// Native player User-Agent used when a CDN/IPTV panel blocks browser UAs.
const playbackExoUserAgent = 'ExoPlayer/2.19.1 (Linux;Android 13)';

/// Standard IPTV User-Agent used as a last-resort fallback on strict Xtream panels.
const playbackVlcUserAgent = 'VLC/3.0.20 LibVLC/3.0.20';

/// This app's own package id, sent as `X-Requested-With` to embed / gateway pages.
const playbackAppPackage = 'com.ghettodevelopers.leotena';

const _browserOnlyHeaders = {
  'sec-fetch-dest',
  'sec-fetch-mode',
  'sec-fetch-site',
  'sec-fetch-user',
  'upgrade-insecure-requests',
  'sec-ch-ua',
  'sec-ch-ua-mobile',
  'sec-ch-ua-platform',
};

const _hopByHopHeaders = {
  'connection',
  'keep-alive',
  'proxy-connection',
  'transfer-encoding',
  'upgrade',
  'host',
  'content-length',
};

final _bareIpHost = RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$');
final _manifestPhp = RegExp(r'/manifest\.php(\?|#|$)', caseSensitive: false);
final _streamPhp = RegExp(r'/stream\.php(\?|#|$)', caseSensitive: false);

/// Direct HLS/DASH/file URLs and IPTV panel links.
/// Browser page headers (`Origin`, `Sec-Fetch-Dest: document`) make these
/// servers answer 403. Token CDNs and `.php` gateways still need those headers.
///
/// Same rules as the native `PlaybackHttpHeaders.isDirectMediaUrl`: extension,
/// `?format=` hints, `;params`, trailing `/`, upper-case / %-encoded names and
/// raw IPTV links (`http://ip:port/live/user/pass/1`) all count as direct media.
bool isDirectMediaUrl(String rawUrl) {
  final u = rawUrl.trim();
  if (u.isEmpty) return false;
  if (u.toLowerCase().contains('.php')) return false;
  if (CdnTokenHeaders.isTokenizedCdnUrl(u)) return false;
  final uri = Uri.tryParse(u);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  if (hasMediaSignature(u)) return true;
  // Extension-less plain-HTTP links (Xtream / raw TS) that are not gateway pages.
  // HTTPS pages keep browser headers.
  return scheme == 'http' && !isGatewayUrl(u);
}

bool _isManifestPhpUrl(String url) => _manifestPhp.hasMatch(url.trim());

bool _isStreamPhpUrl(String url) => _streamPhp.hasMatch(url.trim());

bool _isMediaPhpUrl(String url) => _isManifestPhpUrl(url) || _isStreamPhpUrl(url);

bool _isPageLikeUrl(String rawUrl) {
  if (_isMediaPhpUrl(rawUrl)) return false;
  if (CdnTokenHeaders.isTokenizedCdnUrl(rawUrl)) return false;
  final lowerUrl = rawUrl.toLowerCase();
  return lowerUrl.contains('.php') ||
      lowerUrl.contains('.html') ||
      lowerUrl.contains('.htm') ||
      lowerUrl.contains('/embed/') ||
      lowerUrl.contains('/gateway/') ||
      lowerUrl.contains('/watch/') ||
      lowerUrl.contains('/player/') ||
      lowerUrl.contains('/play/');
}

/// CDNs / `.php` gateways often reject players without browser-like headers.
/// Tokenized Azam/Nagra URLs (`tok_<jwt>`) require Referer/Origin from the JWT `url` field.
/// Direct media (HTTP and HTTPS `.m3u8` / `.mpd` / files, IPTV links) uses player headers only.
Map<String, String> playbackHttpHeaders(String rawUrl) {
  final u = rawUrl.trim();
  if (u.isEmpty) return const {};
  Uri parsed;
  try {
    parsed = Uri.parse(u);
  } catch (_) {
    return const {};
  }
  if (!parsed.hasScheme || !parsed.hasAuthority) return const {};
  if (parsed.scheme != 'http' && parsed.scheme != 'https') return const {};

  final cdnOrigin = '${parsed.scheme}://${parsed.authority}';

  if (isDirectMediaUrl(u)) {
    final headers = <String, String>{
      'User-Agent': playbackUserAgent,
      'Accept': '*/*',
      'Accept-Language': 'en-US,en;q=0.9,sw;q=0.8',
      'Connection': 'keep-alive',
    };
    // Bare-IP IPTV panels often 403 without a matching Referer.
    if (_bareIpHost.hasMatch(parsed.host)) {
      headers['Referer'] = '$cdnOrigin/';
      headers['Origin'] = cdnOrigin;
    }
    return headers;
  }

  // Tokenized CDN media URLs (`tok_<jwt>`) and `manifest.php` / `stream.php` endpoints are
  // media requests, not HTML navigations: send Referer/Origin + clean media Accept,
  // never `Sec-Fetch-Dest: document` / `Upgrade-Insecure-Requests` / `X-Requested-With`.
  if (CdnTokenHeaders.isTokenizedCdnUrl(u) || _isMediaPhpUrl(u)) {
    final tokenHeaders = CdnTokenHeaders.refererOriginForUrl(u);
    final referer = tokenHeaders?['referer'] ?? '$cdnOrigin/';
    final origin = tokenHeaders?['origin'] ?? cdnOrigin;
    return <String, String>{
      'Referer': referer,
      'Origin': origin,
      'User-Agent': playbackUserAgent,
      'Accept': _isMediaPhpUrl(u)
          ? 'application/dash+xml,application/vnd.apple.mpegurl,*/*;q=0.8'
          : '*/*',
      'Accept-Language': 'en-US,en;q=0.9,sw;q=0.8',
      'Connection': 'keep-alive',
    };
  }

  final tokenHeaders = CdnTokenHeaders.refererOriginForUrl(u);
  final referer = tokenHeaders?['referer'] ?? '$cdnOrigin/';
  final origin = tokenHeaders?['origin'] ?? cdnOrigin;

  final headers = <String, String>{
    'Referer': referer,
    'Origin': origin,
    'User-Agent': playbackUserAgent,
    'Connection': 'keep-alive',
    'Accept-Language': 'en-US,en;q=0.9,sw;q=0.8',
    'Accept':
        'text/html,application/xhtml+xml,application/xml;q=0.9,application/dash+xml,application/vnd.apple.mpegurl;q=0.8,*/*;q=0.7',
    'Sec-Fetch-Dest': 'document',
    'Sec-Fetch-Mode': 'navigate',
    'Sec-Fetch-Site': 'same-origin',
    'Sec-Fetch-User': '?1',
    'Upgrade-Insecure-Requests': '1',
  };
  if (_isPageLikeUrl(u)) {
    headers['X-Requested-With'] = playbackAppPackage;
  }
  return headers;
}

/// Merges API-provided headers over URL-derived defaults (playback API wins).
Map<String, String> mergePlaybackHeaders(
  String streamUrl, [
  Map<String, dynamic>? fromApi,
]) {
  final merged = <String, String>{};
  void putHeader(String rawName, String rawValue) {
    final name = _canonicalHeaderName(rawName.trim());
    final value = rawValue.trim();
    if (name.isEmpty || value.isEmpty) return;
    merged.removeWhere((key, _) => key.toLowerCase() == name.toLowerCase());
    merged[name] = value;
  }

  playbackHttpHeaders(streamUrl).forEach(putHeader);
  if (fromApi != null) {
    fromApi.forEach((key, value) {
      putHeader(key.toString(), value?.toString() ?? '');
    });
  }
  final direct = isDirectMediaUrl(streamUrl);
  final tokenizedOrManifest =
      CdnTokenHeaders.isTokenizedCdnUrl(streamUrl) || _isMediaPhpUrl(streamUrl);
  if (direct || tokenizedOrManifest) {
    // CDNs 403 an app marker or HTML navigation headers on media requests.
    merged.removeWhere((key, _) => key.toLowerCase() == 'x-requested-with');
    merged.removeWhere((key, _) => _browserOnlyHeaders.contains(key.toLowerCase()));
  }
  if (direct) {
    final host = Uri.tryParse(streamUrl.trim())?.host.toLowerCase() ?? '';
    // Keep Referer/Origin for bare-IP IPTV panels (they 403 without it).
    if (host.isNotEmpty && !_bareIpHost.hasMatch(host)) {
      final origin = _headerIgnoreCase(merged, 'origin');
      final referer = _headerIgnoreCase(merged, 'referer');
      if (origin != null && origin.toLowerCase().contains(host)) {
        merged.removeWhere((key, _) => key.toLowerCase() == 'origin');
      }
      if (referer != null && referer.toLowerCase().contains(host)) {
        merged.removeWhere((key, _) => key.toLowerCase() == 'referer');
      }
    }
    merged['Accept'] = '*/*';
  }
  return merged;
}

/// Strips hop-by-hop headers before applying to HTTP/2-capable clients.
Map<String, String> sanitizeTransportHeaders(Map<String, String> headers) {
  final out = <String, String>{};
  headers.forEach((key, value) {
    final lower = key.trim().toLowerCase();
    if (lower.isEmpty || value.trim().isEmpty) return;
    if (_hopByHopHeaders.contains(lower)) return;
    out[key] = value.trim();
  });
  return out;
}

/// Clean navigation headers for `InAppWebView` / `WKWebView` / `WebView2` `URLRequest`.
///
/// Never passes hop-by-hop (`Connection`), browser-managed (`Sec-Fetch-*`,
/// `Upgrade-Insecure-Requests`, `sec-ch-ua*`), `Origin` (invalid on GET document
/// loads), or `User-Agent` (configured via WebView settings). Preserves `Referer`,
/// `Accept-Language`, `X-Requested-With`, and auth headers so app-gated embed/watch
/// pages authorize cleanly on Android, iOS, macOS, and Windows.
Map<String, String> webViewNavigationHeaders(
  String rawUrl, [
  Map<String, dynamic>? fromApi,
]) {
  final merged = mergePlaybackHeaders(rawUrl, fromApi);
  final out = <String, String>{};
  merged.forEach((key, value) {
    final lower = key.trim().toLowerCase();
    final trimmed = value.trim();
    if (lower.isEmpty || trimmed.isEmpty) return;
    if (_hopByHopHeaders.contains(lower) || _browserOnlyHeaders.contains(lower)) return;
    if (lower == 'origin' || lower == 'user-agent' || lower == 'accept') return;
    out[key] = trimmed;
  });
  if (_isPageLikeUrl(rawUrl) &&
      !out.keys.any((k) => k.toLowerCase() == 'x-requested-with')) {
    out['X-Requested-With'] = playbackAppPackage;
  }
  return out;
}

/// Alternate clean header sets tried automatically when an upstream stream
/// returns HTTP 401/403/406/451. The winning profile is cached per host so
/// subsequent playlist refreshes and segments succeed on the first try.
List<Map<String, String>> fallbackPlaybackHeaderProfiles(
  String streamUrl, {
  Map<String, String>? baseHeaders,
}) {
  final parsed = Uri.tryParse(streamUrl.trim());
  if (parsed == null ||
      !parsed.hasScheme ||
      !parsed.hasAuthority ||
      (parsed.scheme != 'http' && parsed.scheme != 'https')) {
    return const [];
  }

  final origin = '${parsed.scheme}://${parsed.authority}';
  final tokenHeaders = CdnTokenHeaders.refererOriginForUrl(streamUrl);
  final ref = tokenHeaders?['referer'] ?? '$origin/';
  final org = tokenHeaders?['origin'] ?? origin;

  // Preserve auth/cookie headers if the caller supplied any.
  final preserved = <String, String>{};
  if (baseHeaders != null) {
    for (final entry in baseHeaders.entries) {
      final lower = entry.key.toLowerCase();
      if (lower == 'authorization' ||
          lower == 'nv-authorizations' ||
          lower == 'cookie') {
        preserved[entry.key] = entry.value;
      }
    }
  }

  Map<String, String> build(Map<String, String> core) => {
        ...preserved,
        ...core,
      };

  final candidates = <Map<String, String>>[
    // 1. Same-origin (or JWT) Referer + Origin with mobile browser UA.
    build({
      'User-Agent': playbackUserAgent,
      'Referer': ref,
      'Origin': org,
      'Accept': '*/*',
      'Accept-Language': 'en-US,en;q=0.9,sw;q=0.8',
    }),
    // 2. Clean mobile browser UA without Referer/Origin (fixes bare-IP panels that reject Origin).
    build({
      'User-Agent': playbackUserAgent,
      'Accept': '*/*',
      'Accept-Language': 'en-US,en;q=0.9,sw;q=0.8',
    }),
    // 3. Native ExoPlayer UA (with JWT Referer/Origin only if tokenized).
    build({
      'User-Agent': playbackExoUserAgent,
      'Accept': '*/*',
      if (tokenHeaders != null) 'Referer': ref,
      if (tokenHeaders != null) 'Origin': org,
    }),
    // 4. Standard IPTV VLC UA (fixes strict Xtream / Flussonic panels).
    build({
      'User-Agent': playbackVlcUserAgent,
      'Accept': '*/*',
      if (tokenHeaders != null) 'Referer': ref,
      if (tokenHeaders != null) 'Origin': org,
    }),
    // 5. Native ExoPlayer UA + same-origin Referer (panels that require both).
    build({
      'User-Agent': playbackExoUserAgent,
      'Referer': ref,
      'Origin': org,
      'Accept': '*/*',
    }),
    // 6. Mobile browser UA + Referer + app marker (app-gated media/watch endpoints).
    build({
      'User-Agent': playbackUserAgent,
      'Referer': ref,
      'X-Requested-With': playbackAppPackage,
      'Accept': '*/*',
      'Accept-Language': 'en-US,en;q=0.9,sw;q=0.8',
    }),
  ];

  // Deduplicate profiles and skip anything identical to the initial headers.
  String signature(Map<String, String> h) {
    final clean = sanitizeTransportHeaders(h);
    final keys = clean.keys.map((k) => k.toLowerCase()).toList()..sort();
    return keys
        .map((k) {
          final v = clean.entries
              .firstWhere((e) => e.key.toLowerCase() == k)
              .value;
          return '$k=$v';
        })
        .join('|');
  }

  final seen = <String>{};
  if (baseHeaders != null) seen.add(signature(baseHeaders));
  final unique = <Map<String, String>>[];
  for (final c in candidates) {
    final sig = signature(c);
    if (seen.add(sig)) unique.add(c);
  }
  return unique;
}

String? _headerIgnoreCase(Map<String, String> headers, String name) {
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == name) return entry.value;
  }
  return null;
}

String _canonicalHeaderName(String name) {
  switch (name.toLowerCase()) {
    case 'referer':
      return 'Referer';
    case 'origin':
      return 'Origin';
    case 'user-agent':
      return 'User-Agent';
    case 'accept':
      return 'Accept';
    case 'accept-language':
      return 'Accept-Language';
    case 'authorization':
      return 'Authorization';
    case 'content-type':
      return 'Content-Type';
    case 'connection':
      return 'Connection';
    case 'x-requested-with':
      return 'X-Requested-With';
    case 'nv-authorizations':
      return 'nv-authorizations';
    default:
      return name;
  }
}
