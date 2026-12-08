import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../net/direct_http.dart';
import 'playback_http_headers.dart';

class _CachedHostProfile {
  final Map<String, String> headers;
  final DateTime expiresAt;
  const _CachedHostProfile(this.headers, this.expiresAt);
}

class _UpstreamFetchResult {
  final HttpClientResponse response;
  final Uri finalUrl;
  const _UpstreamFetchResult(this.response, this.finalUrl);
}

class _PlaylistSnapshot {
  final int serverSequence;
  final int publishedSequence;
  final int segmentCount;
  final int discontinuitySequence;
  const _PlaylistSnapshot({
    required this.serverSequence,
    required this.publishedSequence,
    required this.segmentCount,
    required this.discontinuitySequence,
  });
}

/// Local proxy used by Windows, macOS, and iOS playback.
///
/// - Injects clean, device-compatible HTTP headers (bypassing WebView/WKWebView
///   CORS and forbidden-header restrictions).
/// - Follows cross-host redirects manually so stale `Origin`/`Referer` headers
///   from a redirector never poison the target CDN.
/// - Automatically retries HTTP 401/403/406/451 with alternate header profiles
///   and caches the winning profile per host so subsequent segments load on the
///   first try with zero extra round trips.
/// - Streams binary video/audio chunks with `bufferOutput = false` for zero
///   proxy buffering latency and stitches reset HLS `#EXT-X-MEDIA-SEQUENCE` tags.
class PlaybackProxy {
  PlaybackProxy._();

  static final PlaybackProxy instance = PlaybackProxy._();

  static const _retryableAuthCodes = {401, 403, 406, 451};
  static const _redirectCodes = {301, 302, 303, 307, 308};
  static const _maxRedirects = 6;
  static const _hostCacheTtl = Duration(minutes: 30);
  static const _binaryExtensions = {
    'ts', 'm4s', 'm4v', 'm4a', 'mp4', 'aac', 'mp3', 'mkv', 'webm', 'key',
    'cmfv', 'cmfa',
  };

  static final _mediaSeqRe = RegExp(r'#EXT-X-MEDIA-SEQUENCE:(\d+)');
  static final _discSeqRe = RegExp(r'#EXT-X-DISCONTINUITY-SEQUENCE:(\d+)');
  static final _extInfRe = RegExp(r'#EXTINF:');

  HttpServer? _server;
  HttpClient? _client;
  Future<String>? _starting;
  String _playerHtml = '';

  final Map<String, _CachedHostProfile> _hostHeaderCache = {};
  final Map<String, _PlaylistSnapshot> _hlsSnapshots = {};

  /// Clears cached per-host profiles and HLS stitch state (used by tests / channel reset).
  void resetSessionState({bool clearHeaderCache = false}) {
    _hlsSnapshots.clear();
    if (clearHeaderCache) _hostHeaderCache.clear();
  }

  Future<String> origin() {
    return _starting ??= _bind();
  }

  String publishPlayer(String html) {
    _playerHtml = html;
    final port = _server?.port;
    if (port == null) return '';
    return 'http://127.0.0.1:$port/player';
  }

  /// Warms DNS + TCP + TLS connection to [rawUrl]'s host in the background.
  void preconnect(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return;
    }
    unawaited(_warmHost(uri));
  }

  Future<void> _warmHost(Uri uri) async {
    try {
      await origin();
      await warmDirectDns(uri.host);
      final client = _client;
      if (client == null) return;
      final root = uri.replace(path: '/', query: null, fragment: null);
      final req = await client.openUrl('HEAD', root).timeout(const Duration(seconds: 4));
      req.followRedirects = false;
      _applyHeaderMap(req, mergePlaybackHeaders(uri.toString()), isBinary: false);
      final res = await req.close().timeout(const Duration(seconds: 3));
      await res.drain<void>();
    } catch (_) {
      // Best effort only.
    }
  }

  Future<String> _bind() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = directHttpClient(
      maxConnectionsPerHost: 24,
      idleTimeout: const Duration(seconds: 60),
    );
    client.userAgent = playbackUserAgent;
    _server = server;
    _client = client;
    server.listen(_onRequest, onError: (_) {});
    return 'http://127.0.0.1:${server.port}/';
  }

  Future<void> _onRequest(HttpRequest request) async {
    final response = request.response;
    _cors(response);
    try {
      if (request.method == 'OPTIONS') {
        response.statusCode = HttpStatus.noContent;
        await response.close();
        return;
      }
      if (request.uri.path == '/player') {
        response.headers.set(HttpHeaders.contentTypeHeader, 'text/html; charset=utf-8');
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.write(_playerHtml);
        await response.close();
        return;
      }
      if (request.uri.path != '/p') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final raw = request.uri.queryParameters['u']?.trim() ?? '';
      final upstream = Uri.tryParse(raw);
      if (upstream == null ||
          (upstream.scheme != 'http' && upstream.scheme != 'https') ||
          upstream.host.isEmpty ||
          _isSelf(upstream)) {
        response.statusCode = HttpStatus.badRequest;
        await response.close();
        return;
      }
      await _forward(
        request,
        response,
        upstream,
        pinLocal: request.uri.queryParameters['local'] == '1',
      );
    } catch (_) {
      try {
        response.statusCode = HttpStatus.badGateway;
        await response.close();
      } catch (_) {}
    }
  }

  bool _isSelf(Uri upstream) {
    final port = _server?.port;
    if (port == null) return false;
    final host = upstream.host.toLowerCase();
    final loopback = host == '127.0.0.1' || host == 'localhost' || host == '::1';
    return loopback && upstream.port == port;
  }

  String _hostKey(Uri uri) {
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:$port';
  }

  Map<String, String>? _cachedHeadersFor(Uri uri) {
    final key = _hostKey(uri);
    final entry = _hostHeaderCache[key];
    if (entry == null) return null;
    if (entry.expiresAt.isBefore(DateTime.now())) {
      _hostHeaderCache.remove(key);
      return null;
    }
    return entry.headers;
  }

  void _rememberHeadersFor(Uri uri, Map<String, String> headers) {
    _hostHeaderCache[_hostKey(uri)] = _CachedHostProfile(
      Map<String, String>.unmodifiable(headers),
      DateTime.now().add(_hostCacheTtl),
    );
  }

  bool _isBinaryUrl(Uri uri) {
    final path = uri.path.toLowerCase();
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return false;
    final ext = path.substring(dot + 1);
    return _binaryExtensions.contains(ext);
  }

  Future<_UpstreamFetchResult> _fetchWithRedirectsAndFallback(
    HttpClient client,
    String method,
    Uri initialUrl,
    String? rangeHeader,
  ) async {
    var currentUrl = initialUrl;
    Map<String, String> activeHeaders =
        _cachedHeadersFor(currentUrl) ?? mergePlaybackHeaders(currentUrl.toString());

    for (var hop = 0; hop <= _maxRedirects; hop++) {
      final response = await _sendOnce(
        client,
        method,
        currentUrl,
        activeHeaders,
        rangeHeader,
      );

      if (_redirectCodes.contains(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null || location.trim().isEmpty || hop == _maxRedirects) {
          return _UpstreamFetchResult(response, currentUrl);
        }
        final nextUrl = currentUrl.resolve(location.trim());
        if (_isSelf(nextUrl) ||
            (nextUrl.scheme != 'http' && nextUrl.scheme != 'https')) {
          return _UpstreamFetchResult(response, currentUrl);
        }
        // Recompute clean headers for the new host so stale Referer/Origin
        // from a redirector never causes a 403 on the target CDN.
        final sameHost = _hostKey(nextUrl) == _hostKey(currentUrl);
        currentUrl = nextUrl;
        if (!sameHost) {
          activeHeaders = _cachedHeadersFor(currentUrl) ??
              mergePlaybackHeaders(currentUrl.toString());
        }
        continue;
      }

      if (_retryableAuthCodes.contains(response.statusCode)) {
        // Evict stale cached profile if we used one.
        _hostHeaderCache.remove(_hostKey(currentUrl));
        final fallbacks = fallbackPlaybackHeaderProfiles(
          currentUrl.toString(),
          baseHeaders: activeHeaders,
        );
        if (fallbacks.isEmpty) {
          return _UpstreamFetchResult(response, currentUrl);
        }
        var lastResponse = response;
        var redirected = false;
        for (final profile in fallbacks) {
          await lastResponse.drain<void>();
          final attempt = await _sendOnce(
            client,
            method,
            currentUrl,
            profile,
            rangeHeader,
          );
          if (attempt.statusCode >= 200 && attempt.statusCode < 300) {
            _rememberHeadersFor(currentUrl, profile);
            return _UpstreamFetchResult(attempt, currentUrl);
          }
          if (_redirectCodes.contains(attempt.statusCode)) {
            // Follow redirect cleanly from this winning profile.
            final location = attempt.headers.value(HttpHeaders.locationHeader);
            await attempt.drain<void>();
            if (location != null && location.trim().isNotEmpty) {
              _rememberHeadersFor(currentUrl, profile);
              final nextUrl = currentUrl.resolve(location.trim());
              if (!_isSelf(nextUrl) &&
                  (nextUrl.scheme == 'http' || nextUrl.scheme == 'https')) {
                currentUrl = nextUrl;
                activeHeaders = _cachedHeadersFor(currentUrl) ??
                    mergePlaybackHeaders(currentUrl.toString());
                redirected = true;
                break;
              }
            }
          }
          lastResponse = attempt;
          if (!_retryableAuthCodes.contains(attempt.statusCode)) {
            return _UpstreamFetchResult(attempt, currentUrl);
          }
        }
        if (redirected) continue;
        return _UpstreamFetchResult(lastResponse, currentUrl);
      }

      return _UpstreamFetchResult(response, currentUrl);
    }

    throw const HttpException('Too many redirects');
  }

  Future<HttpClientResponse> _sendOnce(
    HttpClient client,
    String method,
    Uri url,
    Map<String, String> headers,
    String? rangeHeader,
  ) async {
    final req = await client.openUrl(method, url).timeout(const Duration(seconds: 12));
    req.followRedirects = false;
    _applyHeaderMap(req, headers, isBinary: _isBinaryUrl(url));
    if (rangeHeader != null && rangeHeader.isNotEmpty) {
      try {
        req.headers.set(HttpHeaders.rangeHeader, rangeHeader);
      } catch (_) {}
    }
    return req.close().timeout(const Duration(seconds: 30));
  }

  Future<void> _forward(
    HttpRequest inbound,
    HttpResponse outbound,
    Uri upstream, {
    required bool pinLocal,
  }) async {
    final client = _client;
    if (client == null) {
      outbound.statusCode = HttpStatus.badGateway;
      await outbound.close();
      return;
    }
    final method = inbound.method.toUpperCase() == 'HEAD' ? 'HEAD' : 'GET';
    final range = inbound.headers.value(HttpHeaders.rangeHeader);

    final fetched = await _fetchWithRedirectsAndFallback(
      client,
      method,
      upstream,
      range,
    );
    final upstreamResponse = fetched.response;
    final finalUrl = fetched.finalUrl;
    final contentType = upstreamResponse.headers.value(HttpHeaders.contentTypeHeader);

    outbound.statusCode = upstreamResponse.statusCode;
    final contentRange = upstreamResponse.headers.value(HttpHeaders.contentRangeHeader);
    if (contentRange != null) {
      outbound.headers.set(HttpHeaders.contentRangeHeader, contentRange);
    }
    final acceptRanges = upstreamResponse.headers.value('accept-ranges');
    if (acceptRanges != null) {
      outbound.headers.set('accept-ranges', acceptRanges);
    }

    if (method == 'HEAD') {
      if (contentType != null && contentType.isNotEmpty) {
        outbound.headers.set(HttpHeaders.contentTypeHeader, contentType);
      }
      if (upstreamResponse.contentLength >= 0) {
        outbound.headers.set(HttpHeaders.contentLengthHeader, upstreamResponse.contentLength);
      }
      await upstreamResponse.drain<void>();
      await outbound.close();
      return;
    }

    final declaredHls = _declaredHls(finalUrl, contentType);
    final isKnownBinary = !declaredHls &&
        (_isBinaryUrl(finalUrl) ||
            _isBinaryContentType(contentType) ||
            upstreamResponse.contentLength > 2 * 1024 * 1024);

    if (isKnownBinary) {
      outbound.bufferOutput = false;
      if (contentType != null && contentType.isNotEmpty) {
        outbound.headers.set(HttpHeaders.contentTypeHeader, contentType);
      }
      if (upstreamResponse.contentLength >= 0) {
        outbound.headers.set(HttpHeaders.contentLengthHeader, upstreamResponse.contentLength);
      }
      await _pipeStream(upstreamResponse, outbound);
      return;
    }

    final iterator = StreamIterator<List<int>>(upstreamResponse);
    try {
      if (!await iterator.moveNext()) {
        await outbound.close();
        return;
      }
      final first = iterator.current;
      final playlist = upstreamResponse.statusCode >= 200 &&
          upstreamResponse.statusCode < 300 &&
          (declaredHls || _bodyIsHls(first));
      if (!playlist) {
        outbound.bufferOutput = false;
        if (contentType != null && contentType.isNotEmpty) {
          outbound.headers.set(HttpHeaders.contentTypeHeader, contentType);
        }
        outbound.add(first);
        while (await iterator.moveNext()) {
          outbound.add(iterator.current);
        }
        await outbound.close();
        return;
      }

      final bytes = <int>[...first];
      while (await iterator.moveNext()) {
        bytes.addAll(iterator.current);
      }
      final text = utf8.decode(bytes, allowMalformed: true);
      final stitched = _stitchHlsPlaylist(finalUrl, text);
      final absolute = absolutizeHls(stitched, finalUrl);
      final pinned = pinLocal
          ? pinPlaylistToProxy(absolute, 'http://127.0.0.1:${_server?.port}')
          : absolute;
      final rewritten = utf8.encode(pinned);
      outbound.headers.set(
        HttpHeaders.contentTypeHeader,
        (contentType == null || contentType.isEmpty)
            ? 'application/vnd.apple.mpegurl'
            : contentType,
      );
      outbound.headers.set(HttpHeaders.contentLengthHeader, rewritten.length);
      outbound.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      outbound.add(rewritten);
      await outbound.close();
    } catch (_) {
      try {
        await iterator.cancel();
      } catch (_) {}
      try {
        await outbound.close();
      } catch (_) {}
    }
  }

  Future<void> _pipeStream(
    HttpClientResponse upstream,
    HttpResponse outbound,
  ) async {
    try {
      await outbound.addStream(upstream);
      await outbound.close();
    } catch (_) {
      try {
        await outbound.close();
      } catch (_) {}
    }
  }

  /// Smooths `#EXT-X-MEDIA-SEQUENCE` resets when a live CDN rotates hosts,
  /// mirroring Android's `HlsPlaylistStitcher`.
  String _stitchHlsPlaylist(Uri url, String playlist) {
    if (playlist.length > 1500000) return playlist;
    final seqMatch = _mediaSeqRe.firstMatch(playlist);
    if (seqMatch == null) return playlist;
    final sequence = int.tryParse(seqMatch.group(1) ?? '');
    if (sequence == null) return playlist;
    final segmentCount = _extInfRe.allMatches(playlist).length;
    if (segmentCount <= 0) return playlist;
    final discMatch = _discSeqRe.firstMatch(playlist);
    final discontinuity = int.tryParse(discMatch?.group(1) ?? '') ?? 0;
    final key = '${_hostKey(url)}${url.path}';

    final previous = _hlsSnapshots[key];
    if (previous == null) {
      _hlsSnapshots[key] = _PlaylistSnapshot(
        serverSequence: sequence,
        publishedSequence: sequence,
        segmentCount: segmentCount,
        discontinuitySequence: discontinuity,
      );
      return playlist;
    }

    final overlaps = sequence + segmentCount >= previous.serverSequence &&
        sequence >= previous.serverSequence - previous.segmentCount;
    final offset = previous.publishedSequence - previous.serverSequence;
    if (overlaps) {
      final projected = sequence + offset;
      if (sequence >= previous.serverSequence) {
        _hlsSnapshots[key] = _PlaylistSnapshot(
          serverSequence: sequence,
          publishedSequence: projected,
          segmentCount: segmentCount,
          discontinuitySequence: previous.discontinuitySequence,
        );
      }
      if (projected == sequence) return playlist;
      return playlist.replaceFirst(seqMatch.group(0)!, '#EXT-X-MEDIA-SEQUENCE:$projected');
    }

    final nextSequence = previous.publishedSequence + previous.segmentCount;
    final nextDisc = previous.discontinuitySequence + 1;
    var updated = playlist.replaceFirst(
      seqMatch.group(0)!,
      '#EXT-X-MEDIA-SEQUENCE:$nextSequence',
    );
    final updatedDiscMatch = _discSeqRe.firstMatch(updated);
    if (updatedDiscMatch != null) {
      updated = updated.replaceFirst(
        updatedDiscMatch.group(0)!,
        '#EXT-X-DISCONTINUITY-SEQUENCE:$nextDisc',
      );
    } else {
      updated = updated.replaceFirst(
        '#EXT-X-MEDIA-SEQUENCE:$nextSequence',
        '#EXT-X-DISCONTINUITY-SEQUENCE:$nextDisc\n#EXT-X-MEDIA-SEQUENCE:$nextSequence',
      );
    }
    final firstSeg = updated.indexOf('#EXTINF:');
    if (firstSeg >= 0 &&
        !updated.substring(0, firstSeg).trimRight().endsWith('#EXT-X-DISCONTINUITY')) {
      updated = updated.replaceFirst('#EXTINF:', '#EXT-X-DISCONTINUITY\n#EXTINF:');
    }
    _hlsSnapshots[key] = _PlaylistSnapshot(
      serverSequence: sequence,
      publishedSequence: nextSequence,
      segmentCount: segmentCount,
      discontinuitySequence: nextDisc,
    );
    return updated;
  }

  void _applyHeaderMap(
    HttpClientRequest req,
    Map<String, String> headers, {
    required bool isBinary,
  }) {
    final clean = sanitizeTransportHeaders(headers);
    for (final entry in clean.entries) {
      try {
        req.headers.set(entry.key, entry.value);
      } catch (_) {}
    }
    // Avoid gzip negotiation overhead on already-compressed binary video/audio segments.
    if (isBinary) {
      try {
        req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      } catch (_) {}
    }
  }

  bool _isBinaryContentType(String? contentType) {
    final type = (contentType ?? '').toLowerCase();
    if (type.isEmpty) return false;
    return type.startsWith('video/') ||
        type.startsWith('audio/') ||
        type.contains('mp2t') ||
        type.contains('octet-stream');
  }

  bool _declaredHls(Uri url, String? contentType) {
    final path = url.path.toLowerCase();
    if (path.endsWith('.m3u8') || path.endsWith('.m3u')) return true;
    final type = (contentType ?? '').toLowerCase();
    return type.contains('mpegurl') || type.contains('m3u8');
  }

  bool _bodyIsHls(List<int> bytes) {
    if (bytes.length < 7) return false;
    final take = bytes.length < 64 ? bytes.length : 64;
    final start = utf8.decode(bytes.sublist(0, take), allowMalformed: true).trimLeft();
    return start.startsWith('#EXTM3U');
  }

  void _cors(HttpResponse response) {
    response.headers.set('Access-Control-Allow-Origin', '*');
    response.headers.set('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS');
    response.headers.set('Access-Control-Allow-Headers', '*');
    response.headers.set('Access-Control-Expose-Headers', '*');
  }
}

/// Turns playlist references into absolute upstream URLs so the player can
/// request each one with the mobile/fallback header set.
String absolutizeHls(String text, Uri base) {
  final lines = text.split(RegExp(r'\r?\n'));
  final out = <String>[];
  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      out.add(line);
      continue;
    }
    if (trimmed.startsWith('#')) {
      out.add(line.replaceAllMapped(RegExp('''URI=(["'])(.*?)\\1'''), (match) {
        final quote = match[1]!;
        final absolute = base.resolve(match[2]!.trim()).toString();
        return 'URI=$quote$absolute$quote';
      }));
      continue;
    }
    out.add(base.resolve(trimmed).toString());
  }
  return out.join('\n');
}

/// Keeps every playlist URL on the local proxy.
String pinPlaylistToProxy(String absolutePlaylist, String proxyOrigin) {
  final origin = proxyOrigin.endsWith('/')
      ? proxyOrigin.substring(0, proxyOrigin.length - 1)
      : proxyOrigin;
  String wrap(String target) {
    final trimmed = target.trim();
    if (trimmed.isEmpty || trimmed.startsWith(origin)) return trimmed;
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || (parsed.scheme != 'http' && parsed.scheme != 'https')) {
      return trimmed;
    }
    return '$origin/p?u=${Uri.encodeQueryComponent(trimmed)}&local=1';
  }

  final lines = absolutePlaylist.split(RegExp(r'\r?\n'));
  final out = <String>[];
  for (final line in lines) {
    final trimmed = line.trim();
    if (!trimmed.startsWith('#')) {
      out.add(trimmed.isEmpty ? line : wrap(trimmed));
      continue;
    }
    out.add(line.replaceAllMapped(RegExp('''URI=(["'])(.*?)\\1'''), (match) {
      final quote = match[1]!;
      return 'URI=$quote${wrap(match[2]!)}$quote';
    }));
  }
  return out.join('\n');
}

bool get _supportsLocalProxy =>
    Platform.isWindows || Platform.isMacOS || Platform.isIOS;

/// Starts and returns the local playback proxy origin on Windows, macOS, and iOS.
Future<String?> localPlaybackProxyOrigin() async {
  if (!_supportsLocalProxy) return null;
  return PlaybackProxy.instance.origin();
}

Future<String?> windowsPlaybackProxyOrigin() async {
  if (!Platform.isWindows) return null;
  return PlaybackProxy.instance.origin();
}

/// Plays a remote stream through the local proxy so the Windows player only
/// talks to this PC. The proxy then reaches the stream on IPv4 or IPv6
/// directly, with full header adaptation and without the hotspot proxy.
Future<String?> windowsProxiedPlaybackUrl(String rawUrl) async {
  if (!Platform.isWindows) return null;
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
    return null;
  }
  PlaybackProxy.instance.resetSessionState();
  final origin = await PlaybackProxy.instance.origin();
  final base = origin.endsWith('/') ? origin.substring(0, origin.length - 1) : origin;
  return '$base/p?u=${Uri.encodeQueryComponent(uri.toString())}&local=1';
}

String? publishLocalPlayer(String html) {
  if (!_supportsLocalProxy || PlaybackProxy.instance._server == null) return null;
  final page = PlaybackProxy.instance.publishPlayer(html);
  return page.isEmpty ? null : page;
}

String? publishWindowsPlayer(String html) => publishLocalPlayer(html);

void preconnectLocalPlayback(String rawUrl) {
  if (!_supportsLocalProxy) return;
  PlaybackProxy.instance.preconnect(rawUrl);
}
