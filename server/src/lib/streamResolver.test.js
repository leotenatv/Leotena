/**
 * Stream resolver, HLS rewriter, warm cache, and route tests.
 * Run: node src/lib/streamResolver.test.js (from server/)
 */
const assert = require('node:assert/strict');
const express = require('express');
const http = require('node:http');

const {
  createStreamResolver,
  isDirectHlsUrl,
  isDirectDashUrl,
  isGatewayLikeUrl,
  isBeinV4WatchUrl,
  buildBeinV4StreamUrl,
  rewriteHlsPlaylist,
  extractXorPayload,
  extractManifestFromHtml,
  parseApiJson,
  buildWebViewFastHandoffHtml,
} = require('./streamResolver');
const { createStreamRouter, isGatewayProbeRequest } = require('../routes/stream.routes');

function mockResponse({ ok = true, status = 200, text = '', url = '', contentType = 'text/plain', cookies = [] }) {
  return {
    ok,
    status,
    url,
    headers: {
      get: (k) => (k.toLowerCase() === 'content-type' ? contentType : null),
      getSetCookie: () => cookies,
    },
    text: async () => text,
  };
}

async function runTests() {
  // 1. URL classification
  assert.equal(isDirectHlsUrl('https://cdn.example.com/live/playlist.m3u8'), true);
  assert.equal(isDirectHlsUrl('https://bein.mpilalivetv.com/v4/stream.php?channel=1&key=abc'), true);
  assert.equal(isDirectDashUrl('https://otte.cache.aiv-cdn.net/bom-nitro/cenc.mpd'), true);
  assert.equal(isBeinV4WatchUrl('http://bein.mpilalivetv.com/v4/watch.php?channel=1&key=K2TV-697B'), true);
  assert.equal(isGatewayLikeUrl('https://nur.mpilalivetv.com/v2/player.php?channel=1'), true);
  assert.equal(isGatewayLikeUrl('https://nur.mpilalivetv.com/v5/watch/78520ee4fc/azamone'), true);
  assert.equal(isGatewayLikeUrl('https://sokamax.live/embed.php?app=192&key=abc'), true);
  assert.equal(isGatewayLikeUrl('https://two.mpilalivetv.com'), true);
  assert.equal(isGatewayLikeUrl('https://cdn.example.com/live/playlist.m3u8'), false);
  assert.equal(isGatewayLikeUrl('https://otte.cache.aiv-cdn.net/bom-nitro/cenc.mpd'), false);
  assert.equal(isGatewayLikeUrl('http://203.0.113.9:8080/live/u/p/1'), false);

  // 2. Bein v4 stream URL builder
  const beinDirect = buildBeinV4StreamUrl('http://bein.mpilalivetv.com/v4/watch.php?channel=3&key=K2TV-697B');
  assert.match(
    beinDirect,
    /^https:\/\/bein\.mpilalivetv\.com\/v4\/stream\.php\?channel=3&package=com\.ghettodevelopers\.leotena&key=K2TV-697B&t=\d+$/
  );

  // 3. HLS master playlist rewriting + 360p default variant selection
  const masterBody = [
    '#EXTM3U',
    '#EXT-X-VERSION:3',
    '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",URI="../../../sub/en.m3u8"',
    '#EXT-X-STREAM-INF:BANDWIDTH=2373000,RESOLUTION=1280x720',
    '720p/index.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=1427999,RESOLUTION=852x480',
    '480p/index.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=630000,RESOLUTION=640x360',
    '360p/index.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=230000,RESOLUTION=284x160',
    '160p/index.m3u8',
  ].join('\n');
  const rewrittenMaster = rewriteHlsPlaylist(
    masterBody,
    'https://cdn.example.com/a/b/c/master.m3u8',
    (idx) => `variant/${idx}.m3u8`
  );
  assert.equal(rewrittenMaster.isMaster, true);
  assert.equal(rewrittenMaster.variants.length, 4);
  assert.equal(rewrittenMaster.defaultVariantIndex, 2); // 360p
  assert.equal(rewrittenMaster.variants[2], 'https://cdn.example.com/a/b/c/360p/index.m3u8');
  assert.ok(rewrittenMaster.text.includes('URI="https://cdn.example.com/sub/en.m3u8"'));
  assert.ok(rewrittenMaster.text.includes('\nvariant/2.m3u8\n'));

  // 4. HLS media playlist rewriting (segments stay direct absolute CDN URLs)
  const mediaBody = [
    '#EXTM3U',
    '#EXT-X-TARGETDURATION:6',
    '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"',
    '#EXTINF:6.0,',
    'seg_101.ts',
    '#EXTINF:6.0,',
    'seg_102.ts',
  ].join('\n');
  const rewrittenMedia = rewriteHlsPlaylist(mediaBody, 'https://cdn.example.com/live/ch1/index.m3u8');
  assert.equal(rewrittenMedia.isMaster, false);
  assert.ok(rewrittenMedia.text.includes('URI="https://cdn.example.com/live/ch1/key.bin"'));
  assert.ok(rewrittenMedia.text.includes('https://cdn.example.com/live/ch1/seg_101.ts'));
  assert.ok(rewrittenMedia.text.includes('https://cdn.example.com/live/ch1/seg_102.ts'));

  // 5. XOR extraction
  const key = 'secretkey';
  const xorEnc = (plain) => {
    const src = Buffer.from(plain, 'utf8');
    const out = Buffer.alloc(src.length);
    for (let i = 0; i < src.length; i++) out[i] = src[i] ^ key.charCodeAt(i % key.length);
    return out.toString('base64');
  };
  const xorHtml = `
    <script>
      var keyPart = "${key}";
      var encryptedMpd = "${xorEnc('https://cdn.example.com/live/stream.mpd')}";
      var encryptedClearKey = "${xorEnc('11112222333344445555666677778888:aaaabbbbccccddddeeeeffff00001111')}";
    </script>
  `;
  const xorRes = extractXorPayload(xorHtml);
  assert.equal(xorRes.streamUrl, 'https://cdn.example.com/live/stream.mpd');
  assert.equal(xorRes.drmType, 'CLEARKEY');
  assert.equal(xorRes.clearKey, '11112222333344445555666677778888:aaaabbbbccccddddeeeeffff00001111');

  // 6. Manifest extraction from HTML (bein v4 watch.php style)
  const beinHtml = `<script>const streamUrl = "https:\\/\\/bein.mpilalivetv.com\\/v4\\/stream.php?channel=1&key=K2TV-697B&t=123";</script>`;
  const extRes = extractManifestFromHtml(beinHtml, 'http://bein.mpilalivetv.com/v4/watch.php?channel=1&key=K2TV-697B');
  assert.equal(extRes.streamUrl, 'https://bein.mpilalivetv.com/v4/stream.php?channel=1&key=K2TV-697B&t=123');
  assert.equal(extRes.format, 'hls');

  // 6b. Handshake-protected v2 page must NOT extract keyless <link rel="preload"> manifest
  const nurV2PreloadHtml = `
    <link rel="preload" href="https://vps-52804348.vps.ovh.net/e/abc/1799999999/stream/live/1/manifest.mpd" as="fetch">
    <script>window.__PLAYER_CONFIG__ = "abc"; fetch('/v2/api/stream_handshake.php');</script>
  `;
  assert.equal(
    extractManifestFromHtml(nurV2PreloadHtml, 'https://nur.mpilalivetv.com/v2/player.php?channel=1'),
    null
  );

  // 7. JSON API parsing
  const apiRes = parseApiJson(
    JSON.stringify({
      ok: true,
      mpd: 'https://cdn.example.com/live/index.mpd',
      ck: 'abcd:ef01',
    })
  );
  assert.equal(apiRes.streamUrl, 'https://cdn.example.com/live/index.mpd');
  assert.equal(apiRes.drmType, 'CLEARKEY');
  assert.equal(apiRes.clearKey, 'abcd:ef01');

  // 8. WebView fast handoff HTML: has abort marker for OkHttp, no raw http:// URL for ManifestUrlExtractor, and JS redirect
  const handoffHtml = buildWebViewFastHandoffHtml('https://nur.mpilalivetv.com/v2/player.php?channel=1');
  assert.ok(handoffHtml.includes('App Haijatambuliwa'));
  assert.ok(handoffHtml.includes('name="referrer" content="no-referrer"'));
  assert.equal(extractManifestFromHtml(handoffHtml, 'https://api.example.com/api/playback/embed/player?id=1'), null);
  assert.ok(!handoffHtml.includes('nur.mpilalivetv.com'));

  // 9. Resolver: Bein v4 fast-path + single-flight dedup + warm cache + v5 handshake + WebView fallback
  let fetchCalls = 0;
  let clock = 1_700_000_000_000;
  const fakeFetch = async (url, init = {}) => {
    fetchCalls += 1;
    if (url.startsWith('https://bein.mpilalivetv.com/v4/stream.php')) {
      return mockResponse({
        url,
        contentType: 'application/vnd.apple.mpegurl',
        text: [
          '#EXTM3U',
          '#EXT-X-STREAM-INF:BANDWIDTH=630000,RESOLUTION=640x360',
          'https://bein.mpilalivetv.com/v4/seg.php?u=variant0',
        ].join('\n'),
      });
    }
    if (url.startsWith('https://bein.mpilalivetv.com/v4/seg.php')) {
      return mockResponse({
        url,
        contentType: 'application/vnd.apple.mpegurl',
        text: [
          '#EXTM3U',
          '#EXT-X-TARGETDURATION:6',
          '#EXTINF:6.0,',
          'https://edge.cloudfront.net/v1/segment/chunk1.ts',
        ].join('\n'),
      });
    }
    if (url.startsWith('https://nur.mpilalivetv.com/v5/watch/')) {
      return mockResponse({
        url,
        contentType: 'text/html',
        text: `<script>var CFG = { cid: 6, slug: "azamone", exp: 12345 }; fetch('/v5/api/handshake.php');</script>`,
      });
    }
    if (url === 'https://nur.mpilalivetv.com/v5/api/handshake.php' && init.method === 'POST') {
      return mockResponse({
        url,
        contentType: 'application/json',
        text: JSON.stringify({
          ok: true,
          mpd: 'https://cdn.example.com/azamone/manifest.mpd',
          ck: '00112233445566778899aabbccddeeff:ffeeddccbbaa99887766554433221100',
        }),
      });
    }
    if (url.startsWith('https://nur.mpilalivetv.com/v2/player.php')) {
      return mockResponse({ ok: false, status: 403, url, text: '<html>403 Forbidden</html>' });
    }
    return mockResponse({ ok: false, status: 404, url, text: 'Not found' });
  };

  const resolver = createStreamResolver({ fetchImpl: fakeFetch, nowFn: () => clock });
  const beinCh = {
    id: 'ch_bein1',
    name: 'Bein Sports 1',
    category: 'football',
    url: 'http://bein.mpilalivetv.com/v4/watch.php?channel=1&key=K2TV-697B',
    drm: 'WIDEVINE',
    clearKey: '',
    active: true,
  };
  const v5Ch = {
    id: 'ch_azam1',
    name: 'Azam One',
    category: 'burudani',
    url: 'https://nur.mpilalivetv.com/v5/watch/78520ee4fc/azamone',
    drm: 'WIDEVINE',
    clearKey: '',
    active: true,
  };
  const nurV2Ch = {
    id: 'ch_as1',
    name: 'Azam Sports 1 HD',
    category: 'football',
    url: 'https://nur.mpilalivetv.com/v2/player.php?channel=1',
    drm: 'WIDEVINE',
    clearKey: '',
    active: true,
  };
  const dashCh = {
    id: 'ch_tnt',
    name: 'TNT SPORTS 1 HD',
    category: 'football',
    url: 'https://a96aivottlinear-a.akamaihd.net/cenc.mpd',
    drm: 'CLEARKEY',
    clearKey: 'aaaa:bbbb',
    active: true,
  };
  const vodCh = {
    id: 'ch_vod',
    name: 'Some Movie',
    category: 'movies',
    url: 'https://cdn.example.com/vod/movie.m3u8',
    drm: 'NONE',
    clearKey: '',
    active: true,
  };

  // Single-flight: 5 parallel calls trigger only 1 upstream fetch for bein
  fetchCalls = 0;
  const parallel = await Promise.all([
    resolver.resolveChannel(beinCh),
    resolver.resolveChannel(beinCh),
    resolver.resolveChannel(beinCh),
    resolver.resolveChannel(beinCh),
    resolver.resolveChannel(beinCh),
  ]);
  assert.equal(fetchCalls, 1);
  assert.equal(parallel[0].mode, 'hls');

  // Pre-fetched master playlist is already warm in cache (0 extra fetches!)
  const master = await resolver.fetchAndCacheMasterPlaylist(beinCh);
  assert.equal(fetchCalls, 1);
  assert.ok(master.text.includes('variant/0.m3u8'));

  // Variant playlist returns direct CloudFront segment URLs
  const variant = await resolver.fetchAndCacheVariantPlaylist(beinCh, 0);
  assert.equal(fetchCalls, 2);
  assert.ok(variant.text.includes('https://edge.cloudfront.net/v1/segment/chunk1.ts'));

  // v5 handshake resolves directly to DASH + ClearKey!
  const v5Entry = await resolver.resolveChannel(v5Ch);
  assert.equal(v5Entry.mode, 'dash');
  assert.equal(v5Entry.resolved.streamUrl, 'https://cdn.example.com/azamone/manifest.mpd');
  assert.equal(v5Entry.resolved.drmType, 'CLEARKEY');

  // 403 gateway resolves to webview mode and caches negative result
  const callsBeforeNur = fetchCalls;
  const nurEntry1 = await resolver.resolveChannel(nurV2Ch);
  const nurEntry2 = await resolver.resolveChannel(nurV2Ch);
  assert.equal(nurEntry1.mode, 'webview');
  assert.equal(nurEntry2.mode, 'webview');
  assert.equal(fetchCalls, callsBeforeNur + 1); // cached!

  // Channel acceleration mapping
  const base = 'https://leotena-api-production.up.railway.app';
  const accBein = resolver.accelerateChannelForClient({ ...beinCh }, beinCh, base);
  assert.match(
    accBein.url,
    /^https:\/\/bein\.mpilalivetv\.com\/v4\/stream\.php\?channel=1&package=com\.ghettodevelopers\.leotena&key=K2TV-697B&t=\d+$/
  );
  assert.equal(accBein.drm, 'NONE');

  const accV5 = resolver.accelerateChannelForClient({ ...v5Ch }, v5Ch, base);
  assert.equal(accV5.url, 'https://cdn.example.com/azamone/manifest.mpd');
  assert.equal(accV5.drm, 'CLEARKEY');
  assert.equal(accV5.clearKey, '00112233445566778899aabbccddeeff:ffeeddccbbaa99887766554433221100');

  const accNur = resolver.accelerateChannelForClient({ ...nurV2Ch }, nurV2Ch, base);
  assert.equal(accNur.url, nurV2Ch.url);

  // Direct DASH and /vod/ URLs remain untouched, and unresolved gateways keep original URL
  const accDash = resolver.accelerateChannelForClient({ ...dashCh }, dashCh, base);
  assert.equal(accDash.url, dashCh.url);
  assert.equal(accDash.drm, 'CLEARKEY');

  const accVod = resolver.accelerateChannelForClient({ ...vodCh }, vodCh, base);
  assert.equal(accVod.url, vodCh.url);

  const mbc2Ch = {
    id: 'ch_mbc2',
    name: 'MBC2',
    category: 'movies',
    url: 'https://nur.mpilalivetv.com/v2/player.php?channel=53',
    drm: 'WIDEVINE',
    clearKey: '',
    active: true,
  };
  const accMbc2 = resolver.accelerateChannelForClient({ ...mbc2Ch }, mbc2Ch, base);
  assert.equal(accMbc2.url, mbc2Ch.url);
  assert.equal(accMbc2.category, 'movies');

  // 9b. nur v2 handshake resolution (extracts DASH + ClearKey and keeps foreign-origin OVH URL on gateway for client)
  const v2Xor = (plain, k) => {
    const src = Buffer.from(plain, 'utf8');
    const out = Buffer.alloc(src.length);
    for (let i = 0; i < src.length; i++) out[i] = src[i] ^ k.charCodeAt(i % k.length);
    return out.toString('base64');
  };
  const cfgKey = 'TestXorKey123';
  const cfgEnc = v2Xor(
    JSON.stringify({
      channelId: 1,
      packageName: 'com.ghettodevelopers.leotena',
      challengeId: 'cid1',
      challengeExp: 1799999999,
      challengeSig: 'sig123',
      hsToken: 'tok123',
    }),
    cfgKey
  );
  const hsKey = 'RespKey456';
  const v2Resolver = createStreamResolver({
    nowFn: () => clock,
    fetchImpl: async (url, init = {}) => {
      if (url === 'https://nur.mpilalivetv.com/v2/player.php?channel=1') {
        return mockResponse({
          url,
          cookies: ['k2_hs_sid=abc123; path=/v2/'],
          text: `<link rel="preload" href="https://vps-111.vps.ovh.net/e/x/1/manifest.mpd"><script>window.__PLAYER_CONFIG__ = "${cfgEnc}"; var key = "${cfgKey}"; fetch('/v2/api/stream_handshake.php');</script>`,
        });
      }
      if (url === 'https://nur.mpilalivetv.com/v2/api/stream_handshake.php' && init.method === 'POST') {
        return mockResponse({
          url,
          contentType: 'application/json',
          text: JSON.stringify({
            success: true,
            keyPart: hsKey,
            payload: v2Xor('https://vps-111.vps.ovh.net/e/x/1/manifest.mpd', hsKey),
            keys: v2Xor('11112222333344445555666677778888:aaaabbbbccccddddeeeeffff00001111', hsKey),
          }),
        });
      }
      return mockResponse({ ok: false, status: 404, url, text: '' });
    },
  });
  const v2Entry = await v2Resolver.resolveChannel(nurV2Ch);
  assert.equal(v2Entry.mode, 'dash');
  assert.equal(v2Entry.resolved.streamUrl, 'https://vps-111.vps.ovh.net/e/x/1/manifest.mpd');
  assert.equal(v2Entry.resolved.drmType, 'CLEARKEY');
  assert.equal(v2Entry.resolved.clearKey, '11112222333344445555666677778888:aaaabbbbccccddddeeeeffff00001111');
  // Foreign-origin OVH URL must not be emitted bare to clients that cannot attach Origin: https://nur.mpilalivetv.com
  const accNurV2 = v2Resolver.accelerateChannelForClient({ ...nurV2Ch }, nurV2Ch, base);
  assert.equal(accNurV2.url, nurV2Ch.url);

  // 10. HTTP route integration tests
  const channelMap = new Map([
    [beinCh.id, beinCh],
    [v5Ch.id, v5Ch],
    [nurV2Ch.id, nurV2Ch],
  ]);
  const mockPrisma = {
    channel: {
      findUnique: async ({ where }) => channelMap.get(where.id) || null,
    },
  };
  const app = express();
  app.use(createStreamRouter({ prismaClient: mockPrisma, resolver }));

  const server = await new Promise((resolve) => {
    const s = app.listen(0, '127.0.0.1', () => resolve(s));
  });
  const port = server.address().port;

  function reqLocal(path, { method = 'GET', headers = {} } = {}) {
    return new Promise((resolve, reject) => {
      const req = http.request({ host: '127.0.0.1', port, path, method, headers }, (res) => {
        let body = '';
        res.on('data', (c) => (body += c));
        res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body }));
      });
      req.on('error', reject);
      req.end();
    });
  }

  try {
    // HEAD / preconnect returns 204
    const headRes = await reqLocal('/', { method: 'HEAD' });
    assert.equal(headRes.status, 204);

    // Master HLS playlist
    const m3u8Res = await reqLocal('/stream/ch_bein1/index.m3u8');
    assert.equal(m3u8Res.status, 200);
    assert.match(m3u8Res.headers['content-type'], /application\/vnd\.apple\.mpegurl/);
    assert.ok(m3u8Res.body.startsWith('#EXTM3U'));
    assert.ok(m3u8Res.body.includes('variant/0.m3u8'));

    // Variant HLS playlist
    const varRes = await reqLocal('/stream/ch_bein1/variant/0.m3u8');
    assert.equal(varRes.status, 200);
    assert.ok(varRes.body.includes('https://edge.cloudfront.net/v1/segment/chunk1.ts'));

    // Fast embed endpoint: GatewayPlaybackResolver (OkHttp) on resolved channel gets instant JSON
    const okHttpHeaders = {
      Accept: 'text/html,application/xhtml+xml,application/xml;q=0.9,application/dash+xml,application/vnd.apple.mpegurl;q=0.8,*/*;q=0.7',
    };
    const v5JsonRes = await reqLocal('/api/playback/embed/player?id=ch_azam1', { headers: okHttpHeaders });
    assert.equal(v5JsonRes.status, 200);
    const parsedV5 = JSON.parse(v5JsonRes.body);
    assert.equal(parsedV5.ok, true);
    assert.equal(parsedV5.mpd, 'https://cdn.example.com/azamone/manifest.mpd');

    // Fast embed endpoint: Real WebView (with Sec-Fetch-Dest: document) gets clean HTML redirect (never raw JSON)
    const webViewHeaders = {
      Accept: 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Sec-Fetch-Dest': 'document',
    };
    const v5HtmlRes = await reqLocal('/api/playback/embed/player?id=ch_azam1', { headers: webViewHeaders });
    assert.equal(v5HtmlRes.status, 200);
    assert.match(v5HtmlRes.headers['content-type'], /text\/html/);
    assert.ok(v5HtmlRes.body.includes('window.location.replace'));

    // Fast embed endpoint: WebView-only channel (nur v2) returns fast-handoff HTML with OkHttp abort marker
    const nurRes = await reqLocal('/api/playback/embed/player?id=ch_as1', { headers: okHttpHeaders });
    assert.equal(nurRes.status, 200);
    assert.match(nurRes.headers['content-type'], /text\/html/);
    assert.ok(nurRes.body.includes('App Haijatambuliwa'));
    assert.ok(nurRes.body.includes('window.location.replace'));

    // Probe request classifier
    assert.equal(isGatewayProbeRequest({ headers: { accept: 'application/json' } }), true);
    assert.equal(isGatewayProbeRequest({ headers: { accept: 'text/html,application/dash+xml' } }), true);
    assert.equal(
      isGatewayProbeRequest({ headers: { accept: 'text/html,application/dash+xml', 'sec-fetch-dest': 'document' } }),
      false
    );
  } finally {
    server.close();
  }

  console.log('ALL streamResolver tests passed!');
}

runTests().catch((err) => {
  console.error(err);
  process.exit(1);
});
