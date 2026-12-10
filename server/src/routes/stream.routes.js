const express = require('express');
const { asyncRoute } = require('../middleware/errorHandler');
const {
  defaultResolver,
  isDirectHlsUrl,
  buildWebViewFastHandoffHtml,
} = require('../lib/streamResolver');

const CHANNEL_LOOKUP_TTL_MS = 10_000;

function isGatewayProbeRequest(req) {
  const accept = String(req.headers['accept'] || '').toLowerCase();
  const secFetchDest = String(req.headers['sec-fetch-dest'] || '').toLowerCase();
  if (accept.includes('application/json')) return true;
  if (!secFetchDest && (accept.includes('application/dash+xml') || accept.includes('application/vnd.apple.mpegurl'))) {
    return true;
  }
  return false;
}

function createStreamRouter({ prismaClient, resolver = defaultResolver } = {}) {
  const getPrisma = () => prismaClient || require('../db');
  const router = express.Router();
  const channelCache = new Map();

  async function findActiveChannel(channelId) {
    const id = String(channelId || '').trim();
    if (!id || id.length > 64) return null;
    const now = Date.now();
    const cached = channelCache.get(id);
    if (cached && cached.expiresAt > now) {
      return cached.row;
    }
    const row = await getPrisma().channel.findUnique({ where: { id } });
    const activeRow = row && row.active ? row : null;
    channelCache.set(id, { row: activeRow, expiresAt: now + CHANNEL_LOOKUP_TTL_MS });
    return activeRow;
  }

  function invalidateChannelLookup(channelId) {
    if (channelId) channelCache.delete(String(channelId));
    else channelCache.clear();
  }

  // Fast keep-alive preconnect target for OrizonStreamClient.preconnect().
  router.head('/', (_req, res) => {
    res.set('Cache-Control', 'no-store');
    res.status(204).end();
  });

  // Warm HLS master / media manifest proxy (manifests only — video segments load directly from CDN).
  router.get(
    '/stream/:channelId/index.m3u8',
    asyncRoute(async (req, res) => {
      const channel = await findActiveChannel(req.params.channelId);
      if (!channel || !channel.url) {
        return res.status(404).json({ error: 'Channel not found' });
      }

      const playlist = await resolver.fetchAndCacheMasterPlaylist(channel);
      if (playlist && playlist.text) {
        res.set('Access-Control-Allow-Origin', '*');
        res.set('Access-Control-Expose-Headers', 'Content-Length, Content-Range');
        res.set('Content-Type', 'application/vnd.apple.mpegurl; charset=utf-8');
        res.set('Cache-Control', 'no-cache, no-store, must-revalidate');
        res.set('X-Stream-Cache', 'hit');
        return res.status(200).send(playlist.text);
      }

      // Safe fallback: let the player try the resolved or direct HLS URL directly.
      const resolved = await resolver.resolveChannel(channel);
      const fallbackUrl = resolved?.resolved?.streamUrl || (isDirectHlsUrl(channel.url) ? channel.url : '');
      if (fallbackUrl) {
        res.set('Cache-Control', 'no-store');
        return res.redirect(302, fallbackUrl);
      }
      return res.status(502).json({ error: 'Stream temporarily unavailable' });
    })
  );

  // Warm HLS variant media playlist proxy (returns absolute CDN segment URLs).
  router.get(
    '/stream/:channelId/variant/:variantIndex.m3u8',
    asyncRoute(async (req, res) => {
      const channel = await findActiveChannel(req.params.channelId);
      if (!channel || !channel.url) {
        return res.status(404).json({ error: 'Channel not found' });
      }

      const idx = Number.parseInt(req.params.variantIndex, 10);
      if (!Number.isInteger(idx) || idx < 0 || idx > 64) {
        return res.status(400).json({ error: 'Invalid variant index' });
      }

      const playlist = await resolver.fetchAndCacheVariantPlaylist(channel, idx);
      if (playlist && playlist.text) {
        res.set('Access-Control-Allow-Origin', '*');
        res.set('Access-Control-Expose-Headers', 'Content-Length, Content-Range');
        res.set('Content-Type', 'application/vnd.apple.mpegurl; charset=utf-8');
        res.set('Cache-Control', 'no-cache, no-store, must-revalidate');
        return res.status(200).send(playlist.text);
      }

      const fallbackUrl = resolver.getCachedVariantUrl(channel.id, idx);
      if (fallbackUrl) {
        res.set('Cache-Control', 'no-store');
        return res.redirect(302, fallbackUrl);
      }
      return res.status(502).json({ error: 'Variant playlist temporarily unavailable' });
    })
  );

  // Fast gateway playback endpoint:
  // - Returns instant JSON to ExoPlayer's GatewayPlaybackResolver when resolved server-side.
  // - Short-circuits OkHttp retry loops (~100ms vs 8-120s) and hands straight off to WebView
  //   for browser-only gateways, with clean no-referrer navigation.
  router.get(
    '/api/playback/embed/player',
    asyncRoute(async (req, res) => {
      const channelId = req.query.id || req.query.channelId || '';
      const channel = await findActiveChannel(channelId);
      if (!channel || !channel.url) {
        return res.status(404).json({ error: 'Channel not found' });
      }

      const entry = await resolver.resolveChannel(channel);
      if (entry && entry.resolved && entry.mode !== 'webview' && isGatewayProbeRequest(req)) {
        res.set('Cache-Control', 'no-store');
        return res.json({
          ok: true,
          success: true,
          mpd: entry.resolved.streamUrl,
          mpdPath: entry.resolved.streamUrl,
          stream_url: entry.resolved.streamUrl,
          licenseUrl: entry.resolved.licenseUrl || '',
          authXmlToken: entry.resolved.authToken || '',
          clear_key: entry.resolved.clearKey || '',
          drmType: (entry.resolved.drmType || 'NONE').toLowerCase(),
        });
      }

      res.set('Content-Type', 'text/html; charset=utf-8');
      res.set('Cache-Control', 'no-store');
      return res.status(200).send(buildWebViewFastHandoffHtml(channel.url));
    })
  );

  router.invalidateChannelLookup = invalidateChannelLookup;
  return router;
}

const defaultStreamRouter = createStreamRouter();

module.exports = defaultStreamRouter;
module.exports.createStreamRouter = createStreamRouter;
module.exports.isGatewayProbeRequest = isGatewayProbeRequest;
