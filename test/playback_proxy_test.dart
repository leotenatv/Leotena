import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:leotena/player/playback_http_headers.dart';
import 'package:leotena/player/playback_proxy.dart';

void main() {
  test('HTTP playback proxy uses mobile headers, IPTV panel referer and absolute playlist URLs', () async {
    String? seenUserAgent;
    String? seenReferer;
    String? seenOrigin;
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((request) async {
      seenUserAgent = request.headers.value(HttpHeaders.userAgentHeader);
      seenReferer = request.headers.value(HttpHeaders.refererHeader);
      seenOrigin = request.headers.value('origin');
      request.response.headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
      request.response.write('#EXTM3U\nseg.ts\n#EXT-X-KEY:METHOD=AES-128,URI="key.key"\n');
      await request.response.close();
    });

    final origin = await PlaybackProxy.instance.origin();
    final playlist = 'http://127.0.0.1:${upstream.port}/live/a.m3u8';
    final client = HttpClient();
    final req = await client.getUrl(Uri.parse('${origin}p?u=${Uri.encodeQueryComponent(playlist)}'));
    final res = await req.close();
    final body = utf8.decode(await res.fold<List<int>>(<int>[], (buf, chunk) {
      buf.addAll(chunk);
      return buf;
    }));

    expect(res.statusCode, 200);
    expect(seenUserAgent, playbackUserAgent);
    // Bare-IP IPTV panels 403 without a matching Referer/Origin (named CDNs get none).
    expect(seenReferer, 'http://127.0.0.1:${upstream.port}/');
    expect(seenOrigin, 'http://127.0.0.1:${upstream.port}');
    expect(body, contains('http://127.0.0.1:${upstream.port}/live/seg.ts'));
    expect(body, contains('http://127.0.0.1:${upstream.port}/live/key.key'));

    client.close(force: true);
    await upstream.close(force: true);
  });

  test('local playback proxy keeps playlist URLs on localhost', () {
    const origin = 'http://127.0.0.1:9';
    final pinned = pinPlaylistToProxy(
      '#EXTM3U\n'
      'http://cdn.example/live/seg.ts\n'
      '#EXT-X-KEY:METHOD=AES-128,URI="http://cdn.example/live/key.key"\n',
      origin,
    );
    expect(pinned, contains('$origin/p?u='));
    expect(pinned, contains(Uri.encodeQueryComponent('http://cdn.example/live/seg.ts')));
    expect(pinned, contains(Uri.encodeQueryComponent('http://cdn.example/live/key.key')));
    expect(pinned, isNot(contains('\nhttp://cdn.example/')));
  });

  test('playback proxy auto-recovers from 403 with fallback headers and caches winner per host', () async {
    PlaybackProxy.instance.resetSessionState(clearHeaderCache: true);
    var hits = 0;
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((request) async {
      hits++;
      // Reject requests that include Origin/Referer (simulating a strict Xtream/CDN server).
      if (request.headers.value('origin') != null ||
          request.headers.value(HttpHeaders.refererHeader) != null) {
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp2t');
      request.response.add(const [0x47, 0x40, 0x00, 0x10]);
      await request.response.close();
    });

    final origin = await PlaybackProxy.instance.origin();
    final seg1 = 'http://127.0.0.1:${upstream.port}/live/seg1.ts';
    final seg2 = 'http://127.0.0.1:${upstream.port}/live/seg2.ts';
    final client = HttpClient();

    // First segment hits 403 once, then succeeds via fallback profile.
    final res1 = await (await client.getUrl(Uri.parse('${origin}p?u=${Uri.encodeQueryComponent(seg1)}'))).close();
    final bytes1 = await res1.fold<List<int>>(<int>[], (b, c) => b..addAll(c));
    expect(res1.statusCode, 200);
    expect(bytes1, [0x47, 0x40, 0x00, 0x10]);
    final hitsAfterFirst = hits;
    expect(hitsAfterFirst, greaterThan(1));

    // Second segment to same host uses the cached winning header profile on try #1 (only +1 hit).
    final res2 = await (await client.getUrl(Uri.parse('${origin}p?u=${Uri.encodeQueryComponent(seg2)}'))).close();
    await res2.drain<void>();
    expect(res2.statusCode, 200);
    expect(hits, hitsAfterFirst + 1);

    client.close(force: true);
    await upstream.close(force: true);
  });

  test('playback proxy stitches reset HLS media-sequence smoothly', () async {
    PlaybackProxy.instance.resetSessionState(clearHeaderCache: true);
    var seqCall = 0;
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((request) async {
      seqCall++;
      request.response.headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
      if (seqCall == 1) {
        request.response.write('#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:500\n#EXTINF:4.0,\na.ts\n#EXTINF:4.0,\nb.ts\n');
      } else {
        // Simulated CDN host rotation resetting sequence back to 1.
        request.response.write('#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:1\n#EXTINF:4.0,\nc.ts\n#EXTINF:4.0,\nd.ts\n');
      }
      await request.response.close();
    });

    final origin = await PlaybackProxy.instance.origin();
    final url = 'http://127.0.0.1:${upstream.port}/live/ch.m3u8';
    final client = HttpClient();

    final res1 = await (await client.getUrl(Uri.parse('${origin}p?u=${Uri.encodeQueryComponent(url)}'))).close();
    final body1 = utf8.decode(await res1.fold<List<int>>(<int>[], (b, c) => b..addAll(c)));
    expect(body1, contains('#EXT-X-MEDIA-SEQUENCE:500'));

    final res2 = await (await client.getUrl(Uri.parse('${origin}p?u=${Uri.encodeQueryComponent(url)}'))).close();
    final body2 = utf8.decode(await res2.fold<List<int>>(<int>[], (b, c) => b..addAll(c)));
    expect(body2, contains('#EXT-X-MEDIA-SEQUENCE:502'));
    expect(body2, contains('#EXT-X-DISCONTINUITY'));

    client.close(force: true);
    await upstream.close(force: true);
  });
}
