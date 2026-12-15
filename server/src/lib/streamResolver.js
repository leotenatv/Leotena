const crypto = require('node:crypto');

const DEFAULT_PACKAGE = 'com.ghettodevelopers.leotena';
const PAGE_USER_AGENT =
  'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

const FETCH_TIMEOUT_MS = Number(process.env.STREAM_FETCH_TIMEOUT_MS) || 5000;
const RESOLVED_TTL_MS = Number(process.env.STREAM_RESOLVED_TTL_MS) || 45_000;
const WEBVIEW_TTL_MS = Number(process.env.STREAM_WEBVIEW_TTL_MS) || 5 * 60_000;
const MASTER_M3U8_TTL_MS = Number(process.env.STREAM_MASTER_TTL_MS) || 15_000;
const MEDIA_M3U8_TTL_MS = Number(process.env.STREAM_MEDIA_TTL_MS) || 2_500;
const STALE_GRACE_MS = Number(process.env.STREAM_STALE_GRACE_MS) || 15_000;
const PREWARM_INTERVAL_MS = Number(process.env.STREAM_PREWARM_INTERVAL_MS) || 25_000;
const PREWARM_CONCURRENCY = Number(process.env.STREAM_PREWARM_CONCURRENCY) || 6;

const HLS_EXT = new Set(['m3u8', 'm3u', 'm3u8x']);
const DASH_EXT = new Set(['mpd']);
const PROGRESSIVE_EXT = new Set([
  'mp4', 'm4v', 'm4s', 'm4a', 'mov', 'webm', 'mkv', 'ts', 'm2ts', 'mts', '3gp', 'flv', 'avi',
  'mp3', 'aac', 'ogg', 'oga', 'ogv', 'opus', 'flac', 'wav',
]);

const BARE_IP_RE = /^\d{1,3}(?:\.\d{1,3}){3}$/;
const GATEWAY_SCRIPT_RE = /\.(php|asp|aspx|cgi|jsp|html?)(\?|#|\/|$)/i;
const MANIFEST_PHP_RE = /\/manifest\.php(\?|#|$)/i;
const STREAM_PHP_RE = /\/stream\.php(\?|#|$)/i;
const BEIN_V4_WATCH_RE = /^https?:\/\/([^/]*mpilalivetv\.com)\/v4\/watch\.php\?/i;
const IPTV_PORT_PATH_RE = /^https?:\/\/[^/]+:\d{2,5}\/(live|stream|play|hls|iptv|channel|ch)\//i;
const IPTV_PORT_TRIPLE_RE = /^https?:\/\/[^/]+:\d{2,5}\/[^/]+\/[^/]+\/[^/?#]+$/i;

function isAccelerationEnabled() {
  const raw = String(process.env.STREAM_ACCELERATION_ENABLED ?? 'true').trim().toLowerCase();
  return raw !== 'false' && raw !== '0' && raw !== 'off';
}

function pathExtension(rawUrl) {
  const trimmed = String(rawUrl || '').trim();
  if (!trimmed) return '';
  let path = trimmed.split('#')[0].split('?')[0];
  try {
    path = decodeURIComponent(path);
  } catch (_) {}
  path = path.split(';')[0].replace(/\/+$/, '').toLowerCase();
  const afterScheme = path.includes('://') ? path.split('://').slice(1).join('://') : path;
  const slash = afterScheme.indexOf('/');
  if (slash < 0) return '';
  const name = afterScheme.slice(slash + 1).split('/').pop() || '';
  const dot = name.lastIndexOf('.');
  if (dot < 0 || dot === name.length - 1) return '';
  return name.slice(dot + 1);
}

function isHttpUrl(rawUrl) {
  const u = String(rawUrl || '').trim().toLowerCase();
  return u.startsWith('http://') || u.startsWith('https://');
}

function isOwnAcceleratedUrl(rawUrl) {
  const u = String(rawUrl || '').trim().toLowerCase();
  return u.includes('/api/playback/embed/player') || /\/stream\/[^/]+\/(index|manifest|variant)/.test(u);
}

function hasVodPath(rawUrl) {
  return String(rawUrl || '').toLowerCase().includes('/vod/');
}

function isBareIpHost(rawUrl) {
  try {
    return BARE_IP_RE.test(new URL(rawUrl).hostname);
  } catch (_) {
    return false;
  }
}

function isDirectHlsUrl(rawUrl) {
  const trimmed = String(rawUrl || '').trim();
  if (!isHttpUrl(trimmed)) return false;
  const ext = pathExtension(trimmed);
  if (HLS_EXT.has(ext)) return true;
  if (STREAM_PHP_RE.test(trimmed)) return true;
  return false;
}

function isDirectDashUrl(rawUrl) {
  const trimmed = String(rawUrl || '').trim();
  if (!isHttpUrl(trimmed)) return false;
  const ext = pathExtension(trimmed);
  if (DASH_EXT.has(ext)) return true;
  if (MANIFEST_PHP_RE.test(trimmed)) return true;
  return false;
}

function isDirectProgressiveUrl(rawUrl) {
  const trimmed = String(rawUrl || '').trim();
  if (!isHttpUrl(trimmed)) return false;
  return PROGRESSIVE_EXT.has(pathExtension(trimmed));
}

function isIptvUrl(rawUrl) {
  const trimmed = String(rawUrl || '').trim().split('#')[0];
  if (!isHttpUrl(trimmed)) return false;
  if (isDirectHlsUrl(trimmed) || isDirectDashUrl(trimmed) || isDirectProgressiveUrl(trimmed)) {
    return false;
  }
  return IPTV_PORT_PATH_RE.test(trimmed) || IPTV_PORT_TRIPLE_RE.test(trimmed) || isBareIpHost(trimmed);
}

function isBeinV4WatchUrl(rawUrl) {
  return BEIN_V4_WATCH_RE.test(String(rawUrl || '').trim());
}

function buildBeinV4StreamUrl(watchUrl) {
  try {
    const u = new URL(watchUrl.trim());
    const channel = u.searchParams.get('channel') || u.searchParams.get('ch') || u.searchParams.get('id') || '';
    const key = u.searchParams.get('key') || '';
    if (!channel || !key) return null;
    const t = Math.floor(Date.now() / 1000);
    return `https://${u.host}/v4/stream.php?channel=${encodeURIComponent(channel)}&package=${encodeURIComponent(
      DEFAULT_PACKAGE
    )}&key=${encodeURIComponent(key)}&t=${t}`;
  } catch (_) {
    return null;
  }
}

function isGatewayLikeUrl(rawUrl) {
  const trimmed = String(rawUrl || '').trim();
  if (!isHttpUrl(trimmed)) return false;
  if (isDirectHlsUrl(trimmed) || isDirectDashUrl(trimmed) || isDirectProgressiveUrl(trimmed)) {
    return false;
  }
  if (isIptvUrl(trimmed)) return false;
  if (GATEWAY_SCRIPT_RE.test(trimmed)) return true;
  const u = trimmed.toLowerCase();
  if (
    u.includes('/embed/') ||
    u.includes('/gateway/') ||
    u.includes('/watch/') ||
    u.includes('/player/') ||
    u.includes('/play/') ||
    u.includes('/stream/')
  ) {
    return true;
  }
  // Bare HTTPS site root like https://two.mpilalivetv.com (HTML page, not a direct stream).
  try {
    const parsed = new URL(trimmed);
    const p = parsed.pathname.replace(/\/+$/, '');
    if (parsed.protocol === 'https:' && p === '' && !parsed.search) return true;
  } catch (_) {}
  return false;
}

function originOf(rawUrl) {
  try {
    return new URL(rawUrl).origin;
  } catch (_) {
    return '';
  }
}

function absolutize(baseUrl, maybeRelative) {
  const s = String(maybeRelative || '').trim();
  if (!s) return '';
  if (s.startsWith('http://') || s.startsWith('https://')) return s;
  try {
    if (s.startsWith('//')) {
      const proto = new URL(baseUrl).protocol || 'https:';
      return `${proto}${s}`;
    }
    return new URL(s, baseUrl).href;
  } catch (_) {
    return s;
  }
}

function unescapeUrl(raw) {
  return String(raw || '')
    .trim()
    .replace(/\\u0026/gi, '&')
    .replace(/&amp;/gi, '&')
    .replace(/\\\//g, '/');
}

function xorDecrypt(encBase64, key) {
  if (!encBase64 || !key) return '';
  try {
    const raw = Buffer.from(encBase64, 'base64');
    const out = Buffer.alloc(raw.length);
    for (let i = 0; i < raw.length; i++) {
      out[i] = raw[i] ^ key.charCodeAt(i % key.length);
    }
    return out.toString('utf8').trim();
  } catch (_) {
    return '';
  }
}

function pickQuotedField(html, names) {
  for (const name of names) {
    const esc = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const patterns = [
      new RegExp(`${esc}[\\s=:]+["']([^"']+)["']`, 'i'),
      new RegExp(`["']${esc}["']\\s*:\\s*["']([^"']+)["']`, 'i'),
      new RegExp(`${esc}\\s*=\\s*\`([^\`]+)\``, 'i'),
    ];
    for (const re of patterns) {
      const m = html.match(re);
      if (m && m[1] && m[1].trim()) return m[1].trim();
    }
  }
  return '';
}

function extractXorPayload(html) {
  if (!html) return null;
  const keyPart = pickQuotedField(html, ['keyPart', 'key', 'xorKey', 'decryptKey']);
  if (!keyPart) return null;

  const streamFields = [
    'encryptedMpd',
    'encryptedStream',
    'encryptedUrl',
    'encryptedHls',
    'encryptedDash',
    'encryptedManifest',
  ];
  let streamUrl = '';
  for (const f of streamFields) {
    const enc = pickQuotedField(html, [f]);
    if (!enc) continue;
    const dec = xorDecrypt(enc, keyPart);
    if (isHttpUrl(dec)) {
      streamUrl = dec;
      break;
    }
  }
  if (!streamUrl) return null;

  const licenseFields = [
    'encryptedLicense',
    'encryptedLicence',
    'encryptedDrm',
    'encryptedWidevine',
    'encryptedLicenseUrl',
    'encryptedLic',
    'encryptedWV',
    'encryptedWidevineUrl',
    'licUrl',
    'license_url',
  ];
  let licenseUrl = '';
  for (const f of licenseFields) {
    const enc = pickQuotedField(html, [f]);
    if (!enc) continue;
    const dec = isHttpUrl(enc) ? enc : xorDecrypt(enc, keyPart);
    if (isHttpUrl(dec)) {
      licenseUrl = dec;
      break;
    }
  }

  let authToken = '';
  for (const f of ['encryptedToken', 'encryptedAuth', 'encryptedAuthToken']) {
    const enc = pickQuotedField(html, [f]);
    if (!enc) continue;
    const dec = xorDecrypt(enc, keyPart);
    if (dec) {
      authToken = dec;
      break;
    }
  }

  let clearKey = '';
  for (const f of ['encryptedClearKey', 'encryptedClearKeys', 'encryptedKeys']) {
    const enc = pickQuotedField(html, [f]);
    if (!enc) continue;
    const dec = xorDecrypt(enc, keyPart);
    if (dec) {
      clearKey = dec;
      break;
    }
  }

  return normalizeResolved({
    streamUrl,
    licenseUrl,
    authToken,
    clearKey,
    drmType: clearKey ? 'CLEARKEY' : licenseUrl ? 'WIDEVINE' : 'NONE',
  });
}

function isNurV2HandshakePage(html) {
  const s = String(html || '');
  return s.includes('__PLAYER_CONFIG__') && /stream_handshake\.php/i.test(s);
}

function requiresForeignOrigin(rawUrl) {
  try {
    const host = new URL(String(rawUrl || '').trim()).hostname.toLowerCase();
    return (
      host.endsWith('.vps.ovh.net') ||
      host.endsWith('.b-cdn.net') ||
      host === 'edge.mpilalivetv.com'
    );
  } catch (_) {
    return false;
  }
}

function extractManifestFromHtml(html, baseUrl) {
  if (!html || !baseUrl) return null;
  if (isNurV2HandshakePage(html)) return null;
  const slice = html.length > 524_288 ? html.slice(0, 524_288) : html;
  const found = new Set();

  const push = (raw) => {
    const clean = unescapeUrl(String(raw || '').replace(/^['"`]|['"`]$/g, ''));
    if (!clean || clean.startsWith('data:') || clean.startsWith('javascript:')) return;
    const abs = absolutize(baseUrl, clean);
    if (isHttpUrl(abs)) found.add(abs);
  };

  for (const m of slice.matchAll(/["'`](https?:\/\/[^"'`\s<>]+)["'`]/gi)) push(m[1]);
  for (const m of slice.matchAll(/https?:\/\/[^\s"'<>()]+?\.(?:m3u8|mpd)(?:[?#][^\s"'<>()]*)?/gi)) push(m[0]);
  for (const m of slice.matchAll(
    /(?:src|href|file|url|source|streamUrl|playlistUrl|manifestUrl|hlsUrl|dashUrl)\s*[:=]\s*["']([^"']+)["']/gi
  )) {
    push(m[1]);
  }

  for (const u of found) {
    if (/\.m3u8(\?|$|#)/i.test(u)) return normalizeResolved({ streamUrl: u, format: 'hls' });
  }
  for (const u of found) {
    if (/\.mpd(\?|$|#)/i.test(u)) return normalizeResolved({ streamUrl: u, format: 'dash' });
  }
  for (const u of found) {
    if (/\/stream\.php(\?|$|#)/i.test(u)) return normalizeResolved({ streamUrl: u, format: 'hls' });
  }
  for (const u of found) {
    if (/\/manifest\.php(\?|$|#)/i.test(u)) return normalizeResolved({ streamUrl: u, format: 'dash' });
  }
  return null;
}

function parseApiJson(body) {
  const trimmed = String(body || '').trim();
  if (!trimmed.startsWith('{')) return null;
  let json;
  try {
    json = JSON.parse(trimmed);
  } catch (_) {
    return null;
  }
  if (
    json.success === false &&
    !json.ok &&
    !json.mpd &&
    !json.mpdPath &&
    !json.stream_url &&
    !json.streamUrl
  ) {
    return null;
  }
  const streamUrl = unescapeUrl(
    json.mpdPath || json.mpd || json.stream_url || json.streamUrl || json.manifestUrl || json.url || ''
  );
  if (!isHttpUrl(streamUrl)) return null;

  const licenseUrl = unescapeUrl(json.licenseUrl || json.license_url || '');
  const authToken = String(json.authXmlToken || json.authToken || '').trim();
  const clearKey = String(json.clear_key || json.clearKey || json.ck || '').trim();
  const drmRaw = String(json.drmType || json.drm_type || '').toLowerCase();

  let drmType = 'NONE';
  if (clearKey || drmRaw.includes('clearkey') || drmRaw.includes('clear_key')) {
    drmType = clearKey ? 'CLEARKEY' : 'NONE';
  } else if (licenseUrl || drmRaw.includes('widevine')) {
    drmType = licenseUrl ? 'WIDEVINE' : 'NONE';
  }

  return normalizeResolved({ streamUrl, licenseUrl, authToken, clearKey, drmType });
}

function normalizeResolved({ streamUrl, licenseUrl = '', authToken = '', clearKey = '', drmType = 'NONE', format }) {
  const url = String(streamUrl || '').trim();
  if (!isHttpUrl(url)) return null;
  const detectedFormat =
    format ||
    (isDirectHlsUrl(url) ? 'hls' : isDirectDashUrl(url) ? 'dash' : url.toLowerCase().includes('.m3u8') ? 'hls' : 'dash');
  return {
    streamUrl: url,
    format: detectedFormat,
    licenseUrl: String(licenseUrl || '').trim(),
    authToken: String(authToken || '').trim(),
    clearKey: String(clearKey || '').trim(),
    drmType: clearKey ? 'CLEARKEY' : licenseUrl ? 'WIDEVINE' : drmType === 'CLEARKEY' || drmType === 'WIDEVINE' ? drmType : 'NONE',
  };
}

/**
 * Rewrites an HLS playlist (#EXTM3U) so relative URIs become absolute upstream URLs
 * (or, for master playlists with `variantUrlBuilder`, points variants at our warm proxy).
 * Returns `{ text, isMaster, variants, defaultVariantIndex }`.
 */
function rewriteHlsPlaylist(body, baseUrl, variantUrlBuilder = null) {
  const lines = String(body || '').replace(/\r\n/g, '\n').split('\n');
  const isMaster = lines.some((l) => l.startsWith('#EXT-X-STREAM-INF'));
  const variants = [];
  const variantHeights = [];
  const out = [];
  let pendingHeight = 0;

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const trimmed = line.trim();
    if (!trimmed) {
      out.push(line);
      continue;
    }
    if (trimmed.startsWith('#')) {
      if (trimmed.startsWith('#EXT-X-STREAM-INF')) {
        const resMatch = trimmed.match(/RESOLUTION=\d+x(\d+)/i);
        pendingHeight = resMatch ? Number(resMatch[1]) || 0 : 0;
      }
      // Rewrite URI="..." attributes inside #EXT-X-MEDIA, #EXT-X-KEY, #EXT-X-MAP, etc.
      const rewrittenTag = line.replace(/URI="([^"]+)"/gi, (_m, rawUri) => {
        const abs = absolutize(baseUrl, rawUri);
        return `URI="${abs}"`;
      });
      out.push(rewrittenTag);
      continue;
    }
    const abs = absolutize(baseUrl, trimmed);
    if (isMaster) {
      const idx = variants.length;
      variants.push(abs);
      variantHeights.push(pendingHeight);
      pendingHeight = 0;
      if (typeof variantUrlBuilder === 'function') {
        out.push(variantUrlBuilder(idx, abs));
      } else {
        out.push(abs);
      }
    } else {
      out.push(abs);
    }
  }

  // Pick the variant closest to 360p (the app's default startup quality) for pre-warming.
  let defaultVariantIndex = 0;
  if (variants.length > 1) {
    let bestScore = Infinity;
    for (let i = 0; i < variantHeights.length; i++) {
      const h = variantHeights[i];
      if (!h) continue;
      // Prefer <= 360p closest to 360, otherwise smallest above 360.
      const score = h <= 360 ? 360 - h : 1000 + (h - 360);
      if (score < bestScore) {
        bestScore = score;
        defaultVariantIndex = i;
      }
    }
  }

  return {
    text: out.join('\n'),
    isMaster,
    variants,
    defaultVariantIndex,
  };
}

function buildWebViewFastHandoffHtml(upstreamUrl) {
  const b64 = Buffer.from(String(upstreamUrl || ''), 'utf8').toString('base64');
  // The HTML comment contains the blocked-page marker so app 11.7.12+68's
  // GatewayPlaybackResolver (OkHttp) aborts immediately (~100ms instead of
  // 8-120s of 403/timeout retries) and hands straight off to WebViewEngine.
  // WebView executes the inline script and performs a clean native browser
  // navigation with no foreign Referer and Android's native X-Requested-With.
  return [
    '<!DOCTYPE html>',
    '<html lang="en">',
    '<head>',
    '<meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width,initial-scale=1">',
    '<meta name="referrer" content="no-referrer">',
    '<title>Loading</title>',
    '<style>html,body{margin:0;padding:0;width:100%;height:100%;background:#000;overflow:hidden}</style>',
    '<!-- App Haijatambuliwa -->',
    `<script>(function(){try{var u=atob("${b64}");if(u&&/^https?:\\/\\//i.test(u)){window.location.replace(u);}}catch(e){}})();</script>`,
    '</head>',
    '<body></body>',
    '</html>',
  ].join('');
}

function createStreamResolver({ fetchImpl = globalThis.fetch, nowFn = Date.now } = {}) {
  // channelId -> { url, mode: 'hls'|'dash'|'widevine'|'webview', resolved, expiresAt, fetchedAt }
  const resolveCache = new Map();
  // cacheKey -> { text, isMaster, variants, upstreamUrl, expiresAt, staleUntil, fetchedAt }
  const playlistCache = new Map();
  // dedupKey -> Promise
  const inFlight = new Map();

  function singleFlight(key, fn) {
    const existing = inFlight.get(key);
    if (existing) return existing;
    const p = Promise.resolve()
      .then(fn)
      .finally(() => {
        if (inFlight.get(key) === p) inFlight.delete(key);
      });
    inFlight.set(key, p);
    return p;
  }

  async function safeFetch(url, options = {}) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), options.timeoutMs || FETCH_TIMEOUT_MS);
    try {
      const res = await fetchImpl(url, {
        method: options.method || 'GET',
        redirect: 'follow',
        headers: options.headers || {},
        body: options.body,
        signal: controller.signal,
      });
      const text = await res.text();
      const setCookies =
        typeof res.headers?.getSetCookie === 'function'
          ? res.headers.getSetCookie()
          : res.headers?.get?.('set-cookie')
            ? [res.headers.get('set-cookie')]
            : [];
      return {
        ok: res.ok,
        status: res.status,
        url: res.url || url,
        contentType: res.headers?.get?.('content-type') || '',
        setCookies,
        text,
      };
    } catch (_) {
      return null;
    } finally {
      clearTimeout(timer);
    }
  }

  function mergeCookies(cookieMap, setCookies) {
    for (const raw of setCookies || []) {
      const pair = String(raw || '').split(';')[0].trim();
      const eq = pair.indexOf('=');
      if (eq > 0) {
        cookieMap.set(pair.slice(0, eq).trim(), pair.slice(eq + 1).trim());
      }
    }
  }

  function cookieHeader(cookieMap) {
    if (!cookieMap || cookieMap.size === 0) return '';
    return Array.from(cookieMap.entries())
      .map(([k, v]) => `${k}=${v}`)
      .join('; ');
  }

  const stableDeviceId = `k2d_${crypto.randomBytes(16).toString('hex')}`;
  const stableFingerprint = crypto
    .createHash('sha256')
    .update(`leotena|server|${DEFAULT_PACKAGE}|${stableDeviceId}`)
    .digest('hex');

  async function tryResolveNurV2Handshake(gatewayUrl, html, cookies) {
    if (!isNurV2HandshakePage(html)) return null;
    const cfgMatch = html.match(/__PLAYER_CONFIG__\s*=\s*["']([^"']+)["']/);
    const keyMatch = html.match(/(?:var|let|const)\s+key\s*=\s*["']([^"']+)["']/);
    if (!cfgMatch || !keyMatch) return null;

    const cfgText = xorDecrypt(cfgMatch[1], keyMatch[1]);
    if (!cfgText.startsWith('{')) return null;
    let cfg;
    try {
      cfg = JSON.parse(cfgText);
    } catch (_) {
      return null;
    }
    if (!cfg.challengeId || !cfg.challengeSig) return null;

    const pathMatch = html.match(/fetch\(\s*['"]([^'"]*stream_handshake\.php[^'"]*)['"]/i);
    const handshakeUrl = absolutize(gatewayUrl, (pathMatch && pathMatch[1]) || '/v2/api/stream_handshake.php');
    const origin = originOf(gatewayUrl);
    const pkgName = String(cfg.packageName || DEFAULT_PACKAGE).trim() || DEFAULT_PACKAGE;
    const proof = crypto
      .createHash('sha256')
      .update(`${cfg.challengeSig}|${stableDeviceId}|${stableFingerprint}`)
      .digest('hex');

    const headers = {
      'User-Agent': PAGE_USER_AGENT,
      Accept: 'application/json',
      'Content-Type': 'application/json; charset=utf-8',
      'X-Device-Id': stableDeviceId,
      'X-Device-Fingerprint': stableFingerprint,
      'X-App-Package': pkgName,
      'X-Requested-With': DEFAULT_PACKAGE,
      Referer: gatewayUrl,
    };
    if (origin) headers.Origin = origin;
    const ck = cookieHeader(cookies);
    if (ck) headers.Cookie = ck;

    const resp = await safeFetch(handshakeUrl, {
      method: 'POST',
      headers,
      body: JSON.stringify({
        challengeId: cfg.challengeId,
        challengeExp: cfg.challengeExp || 0,
        challengeSig: cfg.challengeSig,
        channelId: cfg.channelId,
        packageName: pkgName,
        device_id: stableDeviceId,
        fingerprint: stableFingerprint,
        hsToken: cfg.hsToken || '',
        proof,
      }),
    });
    if (!resp || !resp.ok || !resp.text) return null;
    let hs;
    try {
      hs = JSON.parse(resp.text.trim());
    } catch (_) {
      return null;
    }
    if (!hs || !hs.success || !hs.keyPart || !hs.payload) return null;

    const streamUrl = xorDecrypt(hs.payload, hs.keyPart);
    if (!isHttpUrl(streamUrl)) return null;
    const clearKey = hs.keys ? xorDecrypt(hs.keys, hs.keyPart) : '';
    const rawLicense = hs.licenseUrl ? xorDecrypt(hs.licenseUrl, hs.keyPart) : '';
    const licenseUrl = rawLicense ? absolutize(gatewayUrl, rawLicense) : '';
    const authToken = hs.authToken ? xorDecrypt(hs.authToken, hs.keyPart) : '';

    return normalizeResolved({
      streamUrl,
      licenseUrl,
      authToken,
      clearKey,
      drmType: clearKey ? 'CLEARKEY' : licenseUrl ? 'WIDEVINE' : 'NONE',
    });
  }

  async function tryResolveV5Handshake(gatewayUrl, html, cookies) {
    if (!/handshake\.php/i.test(html)) return null;
    const cfgMatch = html.match(/var\s+CFG\s*=\s*\{([\s\S]*?)\}/);
    if (!cfgMatch) return null;
    const payload = {};
    for (const m of cfgMatch[1].matchAll(/([A-Za-z0-9_]+)\s*:\s*(?:"([^"]*)"|'([^']*)'|(\d+))/g)) {
      const k = m[1];
      if (m[4]) {
        const n = Number(m[4]);
        payload[k] = Number.isSafeInteger(n) ? n : m[4];
      } else {
        payload[k] = m[2] ?? m[3] ?? '';
      }
    }
    if (Object.keys(payload).length === 0) return null;

    const pathMatch = html.match(/fetch\(\s*['"]([^'"]*handshake\.php[^'"]*)['"]/i);
    const handshakeUrl = absolutize(gatewayUrl, (pathMatch && pathMatch[1]) || '/v5/api/handshake.php');
    const origin = originOf(gatewayUrl);
    const headers = {
      'User-Agent': PAGE_USER_AGENT,
      Accept: 'application/json',
      'Content-Type': 'application/json; charset=utf-8',
      'X-Requested-With': DEFAULT_PACKAGE,
      Referer: gatewayUrl,
    };
    if (origin) headers.Origin = origin;
    const ck = cookieHeader(cookies);
    if (ck) headers.Cookie = ck;

    const resp = await safeFetch(handshakeUrl, {
      method: 'POST',
      headers,
      body: JSON.stringify(payload),
    });
    if (!resp || !resp.text) return null;
    return parseApiJson(resp.text);
  }

  async function tryResolveEmbedApi(gatewayUrl, html, cookies) {
    try {
      const u = new URL(gatewayUrl);
      const app = u.searchParams.get('app') || '';
      const key = u.searchParams.get('key') || '';
      if (!app || !key) return null;
      const apiPath = u.pathname.replace(/embed\.php/i, 'player.php');
      const apiUrl = `${u.origin}${apiPath}?app=${encodeURIComponent(app)}&key=${encodeURIComponent(key)}&api=1&t=${nowFn()}`;
      const headers = {
        'User-Agent': PAGE_USER_AGENT,
        Accept: 'application/json, text/plain, */*',
        'X-Requested-With': DEFAULT_PACKAGE,
        Referer: gatewayUrl,
        Origin: u.origin,
      };
      const ck = cookieHeader(cookies);
      if (ck) headers.Cookie = ck;
      const resp = await safeFetch(apiUrl, { headers });
      if (!resp || !resp.text) return null;
      return parseApiJson(resp.text);
    } catch (_) {
      return null;
    }
  }

  async function resolveGatewayUpstream(gatewayUrl) {
    // Fast-path: bein.mpilalivetv.com/v4/watch.php -> direct /v4/stream.php (1-hop, ~300ms).
    if (isBeinV4WatchUrl(gatewayUrl)) {
      const direct = buildBeinV4StreamUrl(gatewayUrl);
      if (direct) {
        const probe = await safeFetch(direct, {
          headers: { 'User-Agent': PAGE_USER_AGENT, Accept: '*/*' },
        });
        if (probe && probe.ok && probe.text.trimStart().startsWith('#EXTM3U')) {
          return {
            resolved: normalizeResolved({ streamUrl: direct, format: 'hls' }),
            prefetchedPlaylist: { text: probe.text, finalUrl: probe.url || direct },
          };
        }
      }
    }

    const cookies = new Map();
    const origin = originOf(gatewayUrl);
    const headers = {
      'User-Agent': PAGE_USER_AGENT,
      Accept: 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'sw-TZ,sw;q=0.9,en;q=0.8',
      'X-Requested-With': DEFAULT_PACKAGE,
    };
    if (origin) headers.Referer = `${origin}/`;

    const resp = await safeFetch(gatewayUrl, { headers });
    if (!resp || !resp.ok || !resp.text) {
      return { resolved: null };
    }
    mergeCookies(cookies, resp.setCookies);
    const html = resp.text;

    // 1. Direct JSON response
    const fromJson = parseApiJson(html);
    if (fromJson) return { resolved: fromJson };

    // 2. v5/watch handshake
    const fromV5 = await tryResolveV5Handshake(gatewayUrl, html, cookies);
    if (fromV5) return { resolved: fromV5 };

    // 2b. nur v2/player.php handshake (never fall through to keyless preload link)
    if (isNurV2HandshakePage(html)) {
      const fromNurV2 = await tryResolveNurV2Handshake(gatewayUrl, html, cookies);
      return { resolved: fromNurV2 || null };
    }

    // 3. embed.php?app=...&key=... -> player.php?api=1
    const fromApi = await tryResolveEmbedApi(gatewayUrl, html, cookies);
    if (fromApi) return { resolved: fromApi };

    // 4. XOR encrypted payload
    const fromXor = extractXorPayload(html);
    if (fromXor) return { resolved: fromXor };

    // 5. Inline manifest URL (.m3u8 / .mpd / stream.php / manifest.php)
    const fromManifest = extractManifestFromHtml(html, resp.url || gatewayUrl);
    if (fromManifest) return { resolved: fromManifest };

    return { resolved: null };
  }

  function classifyResolvedMode(resolved) {
    if (!resolved) return 'webview';
    if (resolved.format === 'hls' && !resolved.licenseUrl && !resolved.authToken) return 'hls';
    if (resolved.licenseUrl || resolved.authToken) return 'widevine';
    return 'dash';
  }

  function storePlaylistEntry(cacheKey, body, upstreamUrl, variantUrlBuilder) {
    const rewritten = rewriteHlsPlaylist(body, upstreamUrl, variantUrlBuilder);
    const now = nowFn();
    const ttl = rewritten.isMaster ? MASTER_M3U8_TTL_MS : MEDIA_M3U8_TTL_MS;
    const entry = {
      text: rewritten.text,
      isMaster: rewritten.isMaster,
      variants: rewritten.variants,
      defaultVariantIndex: rewritten.defaultVariantIndex,
      upstreamUrl,
      fetchedAt: now,
      expiresAt: now + ttl,
      staleUntil: now + ttl + STALE_GRACE_MS,
    };
    playlistCache.set(cacheKey, entry);
    return entry;
  }

  function getCachedVariantUrl(channelId, variantIndex) {
    const master = playlistCache.get(`master:${channelId}`);
    if (!master || !Array.isArray(master.variants)) return null;
    return master.variants[Number(variantIndex)] || null;
  }

  async function resolveChannel(channel, { force = false } = {}) {
    if (!channel || !channel.id || !isHttpUrl(channel.url)) return null;
    const now = nowFn();
    const existing = resolveCache.get(channel.id);
    if (!force && existing && existing.url === channel.url && existing.expiresAt > now) {
      return existing;
    }

    return singleFlight(`resolve:${channel.id}`, async () => {
      const again = resolveCache.get(channel.id);
      if (!force && again && again.url === channel.url && again.expiresAt > nowFn()) {
        return again;
      }

      const rawUrl = channel.url.trim();
      if (isDirectHlsUrl(rawUrl)) {
        const entry = {
          url: rawUrl,
          mode: 'hls',
          resolved: normalizeResolved({ streamUrl: rawUrl, format: 'hls' }),
          fetchedAt: nowFn(),
          expiresAt: nowFn() + RESOLVED_TTL_MS,
        };
        resolveCache.set(channel.id, entry);
        return entry;
      }

      if (!isGatewayLikeUrl(rawUrl)) {
        return null;
      }

      const { resolved, prefetchedPlaylist } = await resolveGatewayUpstream(rawUrl);
      const mode = classifyResolvedMode(resolved);
      const ttl = mode === 'webview' ? WEBVIEW_TTL_MS : RESOLVED_TTL_MS;
      const entry = {
        url: rawUrl,
        mode,
        resolved,
        fetchedAt: nowFn(),
        expiresAt: nowFn() + ttl,
      };
      resolveCache.set(channel.id, entry);

      if (prefetchedPlaylist && mode === 'hls') {
        storePlaylistEntry(
          `master:${channel.id}`,
          prefetchedPlaylist.text,
          prefetchedPlaylist.finalUrl,
          (idx) => `variant/${idx}.m3u8`
        );
      }
      return entry;
    });
  }

  async function fetchAndCacheMasterPlaylist(channel, { force = false } = {}) {
    const cacheKey = `master:${channel.id}`;
    const now = nowFn();
    const cached = playlistCache.get(cacheKey);
    if (!force && cached && cached.expiresAt > now) {
      return cached;
    }
    if (!force && cached && cached.staleUntil > now) {
      // Stale-while-revalidate: serve immediately and refresh in background.
      refreshMasterPlaylist(channel).catch(() => {});
      return cached;
    }
    const fresh = await refreshMasterPlaylist(channel);
    return fresh || cached || null;
  }

  async function refreshMasterPlaylist(channel) {
    const cacheKey = `master:${channel.id}`;
    return singleFlight(cacheKey, async () => {
      let targetUrl = channel.url.trim();
      if (!isDirectHlsUrl(targetUrl)) {
        const resolvedEntry = await resolveChannel(channel);
        if (!resolvedEntry || resolvedEntry.mode !== 'hls' || !resolvedEntry.resolved?.streamUrl) {
          return null;
        }
        targetUrl = resolvedEntry.resolved.streamUrl;
      }

      const headers = { 'User-Agent': PAGE_USER_AGENT, Accept: '*/*' };
      const resp = await safeFetch(targetUrl, { headers });
      if (!resp || !resp.ok || !resp.text.trimStart().startsWith('#EXTM3U')) {
        // If a cached gateway URL expired, force one fresh gateway resolve and retry once.
        if (!isDirectHlsUrl(channel.url)) {
          const freshEntry = await resolveChannel(channel, { force: true });
          const retryUrl = freshEntry?.resolved?.streamUrl;
          if (retryUrl && retryUrl !== targetUrl) {
            const retryResp = await safeFetch(retryUrl, { headers });
            if (retryResp && retryResp.ok && retryResp.text.trimStart().startsWith('#EXTM3U')) {
              return storePlaylistEntry(
                cacheKey,
                retryResp.text,
                retryResp.url || retryUrl,
                (idx) => `variant/${idx}.m3u8`
              );
            }
          }
        }
        return null;
      }

      return storePlaylistEntry(
        cacheKey,
        resp.text,
        resp.url || targetUrl,
        (idx) => `variant/${idx}.m3u8`
      );
    });
  }

  async function fetchAndCacheVariantPlaylist(channel, variantIndex, { force = false } = {}) {
    const idx = Number(variantIndex);
    if (!Number.isInteger(idx) || idx < 0) return null;

    let master = playlistCache.get(`master:${channel.id}`);
    if (!master || !master.isMaster || !master.variants[idx]) {
      master = await fetchAndCacheMasterPlaylist(channel);
    }
    if (!master || !master.isMaster || !master.variants[idx]) return null;

    const cacheKey = `variant:${channel.id}:${idx}`;
    const now = nowFn();
    const cached = playlistCache.get(cacheKey);
    if (!force && cached && cached.expiresAt > now) {
      return cached;
    }
    if (!force && cached && cached.staleUntil > now) {
      refreshVariantPlaylist(channel, idx, master.variants[idx]).catch(() => {});
      return cached;
    }
    const fresh = await refreshVariantPlaylist(channel, idx, master.variants[idx]);
    return fresh || cached || null;
  }

  async function refreshVariantPlaylist(channel, idx, variantUrl) {
    const cacheKey = `variant:${channel.id}:${idx}`;
    return singleFlight(cacheKey, async () => {
      const headers = { 'User-Agent': PAGE_USER_AGENT, Accept: '*/*' };
      let resp = await safeFetch(variantUrl, { headers });
      if (!resp || !resp.ok || !resp.text.trimStart().startsWith('#EXTM3U')) {
        // Variant token may have rotated — refresh master once and retry.
        const freshMaster = await refreshMasterPlaylist(channel);
        const nextUrl = freshMaster?.variants?.[idx];
        if (nextUrl && nextUrl !== variantUrl) {
          resp = await safeFetch(nextUrl, { headers });
          variantUrl = nextUrl;
        }
      }
      if (!resp || !resp.ok || !resp.text.trimStart().startsWith('#EXTM3U')) {
        return null;
      }
      return storePlaylistEntry(cacheKey, resp.text, resp.url || variantUrl, null);
    });
  }

  /**
   * Maps a serialized public channel object to its accelerated playback fields
   * without blocking on network I/O. Only rewrites channels whose upstream
   * stream was actually resolved and verified; unresolved/geo-gated gateways
   * (e.g. hosts returning 403 to Railway's cloud IP) keep their original URL
   * so the client device can resolve/open them directly with its own IP and Referer.
   */
  function accelerateChannelForClient(serialized, row, baseUrl) {
    if (!isAccelerationEnabled() || !baseUrl) return serialized;
    const rawUrl = String(row?.url || serialized?.url || '').trim();
    if (!isHttpUrl(rawUrl) || isOwnAcceleratedUrl(rawUrl)) return serialized;

    // Preserve /vod/ URLs (client uses '/vod/' to classify VOD rows) and direct DASH/progressive/IPTV links.
    if (hasVodPath(rawUrl)) return serialized;
    if (isDirectDashUrl(rawUrl) || isDirectProgressiveUrl(rawUrl) || isIptvUrl(rawUrl)) {
      return serialized;
    }

    const origin = baseUrl.replace(/\/+$/, '');

    // Direct live HLS (.m3u8, excluding IP-bound /stream.php): serve through warm manifest cache only once proven valid.
    if (isDirectHlsUrl(rawUrl) && !STREAM_PHP_RE.test(rawUrl)) {
      const master = playlistCache.get(`master:${row.id}`);
      if (master && master.text && !/\/seg\.php\?/i.test(master.text)) {
        return {
          ...serialized,
          url: `${origin}/stream/${row.id}/index.m3u8`,
        };
      }
      return serialized;
    }

    // Bein v4 watch.php: resolve directly to stream.php so seg.php HMAC tokens bind to the user's own IP
    // (skipping watch.php completely -> instant ExoPlayer HLS startup with zero 403s).
    if (isBeinV4WatchUrl(rawUrl)) {
      const directStream = buildBeinV4StreamUrl(rawUrl);
      if (directStream) {
        return {
          ...serialized,
          url: directStream,
          drm: 'NONE',
          clearKey: '',
        };
      }
    }

    // Gateways: only accelerate when server-side resolution succeeded.
    if (isGatewayLikeUrl(rawUrl)) {
      const cached = resolveCache.get(row.id);
      if (!cached || cached.url !== rawUrl || !cached.resolved?.streamUrl) {
        return serialized;
      }
      if (cached.mode === 'hls') {
        const master = playlistCache.get(`master:${row.id}`);
        // Only proxy HLS manifests through Railway if segments are NOT IP-bound PHP proxies (seg.php / stream.php).
        if (
          master &&
          master.text &&
          !STREAM_PHP_RE.test(cached.resolved.streamUrl) &&
          !/\/seg\.php\?/i.test(master.text)
        ) {
          return {
            ...serialized,
            url: `${origin}/stream/${row.id}/index.m3u8`,
            drm: 'NONE',
            clearKey: '',
          };
        }
        return {
          ...serialized,
          url: cached.resolved.streamUrl,
          drm: 'NONE',
          clearKey: '',
        };
      }
      if (cached.mode === 'dash') {
        // Foreign-origin edge hosts (OVH / Bunny) 403 unless the client attaches the
        // gateway's Origin header; keep the gateway URL so clients resolve with Origin.
        if (requiresForeignOrigin(cached.resolved.streamUrl)) {
          return serialized;
        }
        return {
          ...serialized,
          url: cached.resolved.streamUrl,
          drm: cached.resolved.clearKey ? 'CLEARKEY' : 'NONE',
          clearKey: cached.resolved.clearKey || '',
        };
      }
      if (cached.mode === 'widevine') {
        return {
          ...serialized,
          url: `${origin}/api/playback/embed/player?id=${encodeURIComponent(row.id)}`,
        };
      }
    }

    return serialized;
  }

  async function prewarmChannel(channel) {
    if (!channel || !channel.active || !isHttpUrl(channel.url) || hasVodPath(channel.url)) return;
    const rawUrl = channel.url.trim();
    if (isDirectHlsUrl(rawUrl)) {
      const master = await fetchAndCacheMasterPlaylist(channel);
      if (master && master.isMaster && master.variants.length > 0) {
        const defaultIdx = master.defaultVariantIndex ?? 0;
        await fetchAndCacheVariantPlaylist(channel, defaultIdx);
      }
      return;
    }
    if (isGatewayLikeUrl(rawUrl)) {
      const entry = await resolveChannel(channel);
      if (entry && entry.mode === 'hls') {
        const master = await fetchAndCacheMasterPlaylist(channel);
        if (master && master.isMaster && master.variants.length > 0) {
          const defaultIdx = master.defaultVariantIndex ?? 0;
          await fetchAndCacheVariantPlaylist(channel, defaultIdx);
        }
      }
    }
  }

  async function prewarmChannels(channels) {
    if (!isAccelerationEnabled() || !Array.isArray(channels) || channels.length === 0) return;
    const queue = channels.filter(
      (c) => c && c.active && isHttpUrl(c.url) && !hasVodPath(c.url) && (isDirectHlsUrl(c.url) || isGatewayLikeUrl(c.url))
    );
    let cursor = 0;
    const workers = Array.from({ length: Math.min(PREWARM_CONCURRENCY, queue.length) }, async () => {
      while (cursor < queue.length) {
        const item = queue[cursor++];
        try {
          await prewarmChannel(item);
        } catch (_) {}
      }
    });
    await Promise.all(workers);
  }

  function invalidateChannel(channelId) {
    resolveCache.delete(channelId);
    for (const key of playlistCache.keys()) {
      if (key === `master:${channelId}` || key.startsWith(`variant:${channelId}:`)) {
        playlistCache.delete(key);
      }
    }
  }

  function getStats() {
    const modes = {};
    for (const entry of resolveCache.values()) {
      modes[entry.mode] = (modes[entry.mode] || 0) + 1;
    }
    return {
      accelerationEnabled: isAccelerationEnabled(),
      resolvedEntries: resolveCache.size,
      playlistEntries: playlistCache.size,
      modes,
    };
  }

  let prewarmTimer = null;
  function startPrewarmer(loadActiveChannels) {
    if (!isAccelerationEnabled() || prewarmTimer) return;
    const tick = async () => {
      try {
        const rows = await loadActiveChannels();
        await prewarmChannels(rows);
      } catch (_) {}
    };
    // Kick off immediately after startup (non-blocking).
    setTimeout(tick, 1000).unref?.();
    prewarmTimer = setInterval(tick, PREWARM_INTERVAL_MS);
    prewarmTimer.unref?.();
  }

  function stopPrewarmer() {
    if (prewarmTimer) {
      clearInterval(prewarmTimer);
      prewarmTimer = null;
    }
  }

  return {
    resolveChannel,
    fetchAndCacheMasterPlaylist,
    fetchAndCacheVariantPlaylist,
    getCachedVariantUrl,
    accelerateChannelForClient,
    prewarmChannel,
    prewarmChannels,
    invalidateChannel,
    getStats,
    startPrewarmer,
    stopPrewarmer,
  };
}

const defaultResolver = createStreamResolver();

module.exports = {
  createStreamResolver,
  defaultResolver,
  isAccelerationEnabled,
  hasVodPath,
  isDirectHlsUrl,
  isDirectDashUrl,
  isDirectProgressiveUrl,
  isIptvUrl,
  isBeinV4WatchUrl,
  buildBeinV4StreamUrl,
  isGatewayLikeUrl,
  rewriteHlsPlaylist,
  extractXorPayload,
  extractManifestFromHtml,
  parseApiJson,
  buildWebViewFastHandoffHtml,
};
