import 'package:flutter_test/flutter_test.dart';
import 'package:leotena/player/playback_http_headers.dart';
import 'package:leotena/player/stream_url_utils.dart';

void main() {
  group('detectStreamFormat', () {
    final hls = <String>[
      'https://cdn.example.com/live/index.m3u8',
      'https://cdn.example.com/live/INDEX.M3U8?token=abc',
      'https://cdn.example.com/live/index.m3u8;jsessionid=1',
      'https://cdn.example.com/live/index.m3u8/',
      'https://cdn.example.com/live/index%2Em3u8',
      'https://cdn.example.com/get?id=7&format=m3u8',
      'https://cdn.example.com/get?type=hls',
      'http://203.0.113.9:8080/live/user/pass/1',
      'http://203.0.113.9:8080/user/pass/1',
      'https://iptv.example.com/live/12345',
    ];
    for (final url in hls) {
      test('HLS: $url', () => expect(detectStreamFormat(url), StreamFormat.hls));
    }

    final dash = <String>[
      'https://cdn.example.com/a/manifest.mpd',
      'https://cdn.example.com/a/MANIFEST.MPD?x=1',
      'https://cdn.example.com/get?format=mpd',
      'https://cdn.example.com/get?output=dash',
      'https://cdn.example.com/api/manifest.php?channel=3',
    ];
    for (final url in dash) {
      test('DASH: $url', () => expect(detectStreamFormat(url), StreamFormat.dash));
    }

    final progressive = <String>[
      'https://cdn.example.com/movie.mp4',
      'https://cdn.example.com/movie.MKV?dl=1',
      'https://cdn.example.com/clip.webm',
      'https://cdn.example.com/seg.ts',
      'https://cdn.example.com/radio.mp3',
      'https://cdn.example.com/get?format=mp4',
    ];
    for (final url in progressive) {
      test(
        'progressive: $url',
        () => expect(detectStreamFormat(url), StreamFormat.progressive),
      );
    }

    final gateway = <String>[
      'https://site.example.com/embed.php?app=1&key=abc',
      'https://site.example.com/player.php?channel=9',
      'https://site.example.com/v5/watch/f229efc901/azamsport1',
      'https://site.example.com/watch.html',
      'https://site.example.com/embed/xyz',
    ];
    for (final url in gateway) {
      test('gateway: $url', () => expect(detectStreamFormat(url), StreamFormat.gateway));
    }

    test('a gateway whose query mentions m3u8 is still a gateway', () {
      const url = 'https://site.example.com/embed.php?url=https://x/a.m3u8';
      expect(isGatewayUrl(url), isTrue);
      expect(hasMediaSignature(url), isFalse);
    });

    test('manifest.php and stream.php are media, not gateways', () {
      const mpd = 'https://cdn.example.com/manifest.php?channel=3';
      expect(isGatewayUrl(mpd), isFalse);
      expect(useWebViewForUrl(mpd), isFalse);
      expect(detectStreamFormat(mpd), StreamFormat.dash);

      const hls = 'https://cdn.example.com/v4/stream.php?channel=1&key=abc';
      expect(isGatewayUrl(hls), isFalse);
      expect(useWebViewForUrl(hls), isFalse);
      expect(detectStreamFormat(hls), StreamFormat.hls);
    });

    test('/watch/ pages route to WebView gateway', () {
      const watchUrl = 'https://nur.example.com/v5/watch/f229efc901/azamsport1';
      expect(isGatewayUrl(watchUrl), isTrue);
      expect(useWebViewForUrl(watchUrl), isTrue);
      expect(isDirectMediaUrl(watchUrl), isFalse);
    });

    test('empty is unknown', () => expect(detectStreamFormat(''), StreamFormat.unknown));
  });

  group('isDirectMediaUrl', () {
    test('playlists, files, IPTV and extension-less http are direct', () {
      expect(isDirectMediaUrl('https://cdn.example.com/a/index.m3u8'), isTrue);
      expect(isDirectMediaUrl('https://cdn.example.com/a/index.M3U8;x=1'), isTrue);
      expect(isDirectMediaUrl('https://cdn.example.com/get?format=m3u8'), isTrue);
      expect(isDirectMediaUrl('http://203.0.113.9:8080/live/u/p/1'), isTrue);
      expect(isDirectMediaUrl('http://cdn.example.com/raw/stream-id'), isTrue);
    });

    test('gateways and tokenised CDNs are not direct', () {
      expect(isDirectMediaUrl('https://site.example.com/embed.php?app=1&key=2'), isFalse);
      expect(isDirectMediaUrl('http://site.example.com/embed/abc'), isFalse);
      expect(isDirectMediaUrl('https://cdn.example.com/get-id/abc'), isFalse);
    });
  });

  group('playback headers', () {
    test('direct media gets player headers, no page headers or app marker', () {
      final h = mergePlaybackHeaders('https://cdn.example.com/a/index.m3u8', {
        'Origin': 'https://cdn.example.com',
        'Sec-Fetch-Dest': 'document',
        'X-Requested-With': 'com.example.other',
      });
      expect(h['Accept'], '*/*');
      expect(h.keys.map((k) => k.toLowerCase()), isNot(contains('origin')));
      expect(h.keys.map((k) => k.toLowerCase()), isNot(contains('sec-fetch-dest')));
      expect(h.keys.map((k) => k.toLowerCase()), isNot(contains('x-requested-with')));
    });

    test('bare-IP IPTV keeps Referer and Origin', () {
      final h = mergePlaybackHeaders('http://203.0.113.9:8080/live/u/p/1');
      expect(h['Referer'], 'http://203.0.113.9:8080/');
      expect(h['Origin'], 'http://203.0.113.9:8080');
    });

    test('gateway pages and /watch/ routes identify as this app', () {
      final h = mergePlaybackHeaders('https://site.example.com/embed.php?app=1&key=2');
      expect(h['X-Requested-With'], playbackAppPackage);
      expect(h['Referer'], 'https://site.example.com/');

      final w = mergePlaybackHeaders('https://nur.example.com/v5/watch/f229efc901/azamsport1');
      expect(w['X-Requested-With'], playbackAppPackage);
      expect(w['Referer'], 'https://nur.example.com/');
    });

    test('webViewNavigationHeaders keeps X-Requested-With/Referer and strips HTTP/2 + forbidden headers', () {
      final h = webViewNavigationHeaders('https://nur.example.com/v5/watch/f229efc901/azamsport1');
      expect(h['X-Requested-With'], playbackAppPackage);
      expect(h['Referer'], 'https://nur.example.com/');
      final lowerKeys = h.keys.map((k) => k.toLowerCase()).toSet();
      expect(lowerKeys, isNot(contains('connection')));
      expect(lowerKeys, isNot(contains('origin')));
      expect(lowerKeys, isNot(contains('user-agent')));
      expect(lowerKeys, isNot(contains('sec-fetch-dest')));
      expect(lowerKeys, isNot(contains('upgrade-insecure-requests')));
    });

    test('API headers win and are de-duplicated case-insensitively', () {
      final h = mergePlaybackHeaders(
        'https://site.example.com/embed.php?app=1&key=2',
        {'referer': 'https://other.example.com/', 'x-requested-with': 'custom.pkg'},
      );
      expect(h.keys.where((k) => k.toLowerCase() == 'referer').length, 1);
      expect(h['Referer'], 'https://other.example.com/');
      expect(h['X-Requested-With'], 'custom.pkg');
    });

    test('tokenized CDN URLs send JWT Referer/Origin without HTML nav headers', () {
      // JWT payload: {"url":"https://player.example.org/watch"}
      const tokUrl =
          'https://cdn.example.net/tok_eyJhbGciOiJub25lIn0.eyJ1cmwiOiJodHRwczovL3BsYXllci5leGFtcGxlLm9yZy93YXRjaCJ9.sig/live/index.mpd';
      final h = mergePlaybackHeaders(tokUrl);
      expect(h['Referer'], 'https://player.example.org/');
      expect(h['Origin'], 'https://player.example.org');
      expect(h['Accept'], '*/*');
      expect(h.keys.map((k) => k.toLowerCase()), isNot(contains('sec-fetch-dest')));
      expect(h.keys.map((k) => k.toLowerCase()), isNot(contains('sec-fetch-mode')));
      expect(h.keys.map((k) => k.toLowerCase()), isNot(contains('upgrade-insecure-requests')));
      expect(h.keys.map((k) => k.toLowerCase()), isNot(contains('x-requested-with')));
    });

    test('manifest.php gets DASH media headers without HTML nav headers', () {
      final h = mergePlaybackHeaders('https://cdn.example.com/api/manifest.php?channel=3');
      expect(h['Referer'], 'https://cdn.example.com/');
      expect(h['Origin'], 'https://cdn.example.com');
      expect(h['Accept'], contains('application/dash+xml'));
      expect(h.keys.map((k) => k.toLowerCase()), isNot(contains('sec-fetch-dest')));
      expect(h.keys.map((k) => k.toLowerCase()), isNot(contains('x-requested-with')));
    });

    test('sanitizeTransportHeaders removes hop-by-hop headers', () {
      final clean = sanitizeTransportHeaders({
        'User-Agent': playbackUserAgent,
        'Connection': 'keep-alive',
        'Host': 'example.com',
        'Transfer-Encoding': 'chunked',
        'Accept': '*/*',
      });
      expect(clean.containsKey('User-Agent'), isTrue);
      expect(clean.containsKey('Accept'), isTrue);
      expect(clean.containsKey('Connection'), isFalse);
      expect(clean.containsKey('Host'), isFalse);
      expect(clean.containsKey('Transfer-Encoding'), isFalse);
    });

    test('fallbackPlaybackHeaderProfiles provides distinct fallbacks and preserves auth', () {
      const url = 'https://cdn.example.com/live/index.m3u8';
      final base = mergePlaybackHeaders(url, {'Authorization': 'Bearer tok123'});
      final profiles = fallbackPlaybackHeaderProfiles(url, baseHeaders: base);
      expect(profiles.length, greaterThanOrEqualTo(3));
      // Should include an Origin+Referer profile, an ExoPlayer UA profile, a VLC UA profile, and X-Requested-With.
      expect(profiles.any((p) => p['Referer'] == 'https://cdn.example.com/'), isTrue);
      expect(profiles.any((p) => p['User-Agent'] == playbackExoUserAgent), isTrue);
      expect(profiles.any((p) => p['User-Agent'] == playbackVlcUserAgent), isTrue);
      expect(profiles.any((p) => p['X-Requested-With'] == playbackAppPackage), isTrue);
      for (final p in profiles) {
        expect(p['Authorization'], 'Bearer tok123');
      }
    });
  });
}
