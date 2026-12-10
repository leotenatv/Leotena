const express = require('express');
const prisma = require('../db');
const { asyncRoute } = require('../middleware/errorHandler');
const requireAdminAuth = require('../middleware/requireAdminAuth');
const { serializeChannel, gradientFieldsFromBody } = require('../lib/serialize');
const { defaultResolver } = require('../lib/streamResolver');
const streamRouter = require('./stream.routes');

const router = express.Router();

const DRM_VALUES = ['NONE', 'WIDEVINE', 'CLEARKEY'];
const ACTIVE_CHANNELS_CACHE_TTL_MS = 5_000;

let activeChannelsCache = null;

function invalidateChannelCaches(channelId) {
  activeChannelsCache = null;
  if (channelId) {
    defaultResolver.invalidateChannel(channelId);
    streamRouter.invalidateChannelLookup?.(channelId);
  } else {
    streamRouter.invalidateChannelLookup?.();
  }
}

async function getActiveChannels(category) {
  const now = Date.now();
  if (!activeChannelsCache || activeChannelsCache.expiresAt <= now) {
    const rows = await prisma.channel.findMany({
      where: { active: true },
      orderBy: { sortOrder: 'asc' },
    });
    activeChannelsCache = { rows, expiresAt: now + ACTIVE_CHANNELS_CACHE_TTL_MS };
  }
  if (category) {
    return activeChannelsCache.rows.filter((r) => r.category === category);
  }
  return activeChannelsCache.rows;
}

function resolvePublicBaseUrl(req) {
  const configured = String(process.env.PUBLIC_API_BASE_URL || '').trim().replace(/\/+$/, '');
  if (configured) return configured;
  const host = req.get('host');
  if (!host) return '';
  const forwardedProto = String(req.headers['x-forwarded-proto'] || '').split(',')[0].trim();
  const proto = forwardedProto || req.protocol || 'https';
  return `${proto}://${host}`;
}

function channelDataFromBody(body, existing) {
  const drm = DRM_VALUES.includes(body.drm) ? body.drm : existing ? existing.drm : 'NONE';
  return {
    name: body.name ?? existing?.name ?? '',
    category: body.category ?? existing?.category ?? 'football',
    url: body.url ?? existing?.url ?? '',
    drm,
    clearKey: drm === 'CLEARKEY' ? body.clearKey ?? existing?.clearKey ?? '' : '',
    premium: body.premium ?? existing?.premium ?? true,
    viewers: body.viewers ?? existing?.viewers ?? 0,
    live: body.live ?? existing?.live ?? false,
    active: body.active ?? existing?.active ?? true,
    imageUrl: body.imageUrl ?? existing?.imageUrl ?? '',
    ...gradientFieldsFromBody(body, existing?.gradientStart || '1D4A82', existing?.gradientEnd || '2C6DB5'),
    genre: body.genre ?? existing?.genre ?? null,
    year: body.year ?? existing?.year ?? null,
    rating: body.rating ?? existing?.rating ?? null,
    duration: body.duration ?? existing?.duration ?? null,
    resolution: body.resolution ?? existing?.resolution ?? null,
    language: body.language ?? existing?.language ?? null,
    director: body.director ?? existing?.director ?? null,
    description: body.description ?? existing?.description ?? null,
    genres: Array.isArray(body.genres) ? body.genres : existing?.genres ?? [],
  };
}

// Public: active channels, optional ?category= filter.
router.get(
  '/channels',
  asyncRoute(async (req, res) => {
    const rows = await getActiveChannels(req.query.category);
    const baseUrl = resolvePublicBaseUrl(req);
    res.set('Cache-Control', 'no-store');
    res.json(
      rows.map((row) => defaultResolver.accelerateChannelForClient(serializeChannel(row), row, baseUrl))
    );
  })
);

// Admin: full list (active + inactive).
router.get(
  '/admin/channels',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const rows = await prisma.channel.findMany({ orderBy: { sortOrder: 'asc' } });
    res.json(rows.map(serializeChannel));
  })
);

router.post(
  '/admin/channels',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    if (!req.body || !req.body.name || !req.body.name.trim()) {
      return res.status(400).json({ error: 'name is required' });
    }
    const count = await prisma.channel.count();
    const row = await prisma.channel.create({
      data: { ...channelDataFromBody(req.body, null), sortOrder: count },
    });
    invalidateChannelCaches(row.id);
    if (row.active) defaultResolver.prewarmChannel(row).catch(() => {});
    res.status(201).json(serializeChannel(row));
  })
);

router.put(
  '/admin/channels/:id',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const existing = await prisma.channel.findUnique({ where: { id: req.params.id } });
    if (!existing) return res.status(404).json({ error: 'Channel not found' });
    const row = await prisma.channel.update({
      where: { id: req.params.id },
      data: channelDataFromBody(req.body || {}, existing),
    });
    invalidateChannelCaches(row.id);
    if (row.active) defaultResolver.prewarmChannel(row).catch(() => {});
    res.json(serializeChannel(row));
  })
);

router.patch(
  '/admin/channels/:id/live',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const existing = await prisma.channel.findUnique({ where: { id: req.params.id } });
    if (!existing) return res.status(404).json({ error: 'Channel not found' });
    const row = await prisma.channel.update({ where: { id: req.params.id }, data: { live: !existing.live } });
    invalidateChannelCaches(row.id);
    res.json(serializeChannel(row));
  })
);

router.patch(
  '/admin/channels/:id/premium',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const existing = await prisma.channel.findUnique({ where: { id: req.params.id } });
    if (!existing) return res.status(404).json({ error: 'Channel not found' });
    const row = await prisma.channel.update({ where: { id: req.params.id }, data: { premium: !existing.premium } });
    invalidateChannelCaches(row.id);
    res.json(serializeChannel(row));
  })
);

router.patch(
  '/admin/channels/:id/active',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const existing = await prisma.channel.findUnique({ where: { id: req.params.id } });
    if (!existing) return res.status(404).json({ error: 'Channel not found' });
    const row = await prisma.channel.update({ where: { id: req.params.id }, data: { active: !existing.active } });
    invalidateChannelCaches(row.id);
    if (row.active) defaultResolver.prewarmChannel(row).catch(() => {});
    res.json(serializeChannel(row));
  })
);

router.patch(
  '/admin/channels/reorder',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const { orderedIds } = req.body || {};
    if (!Array.isArray(orderedIds) || orderedIds.length === 0) {
      return res.status(400).json({ error: 'orderedIds must be a non-empty array' });
    }
    await prisma.$transaction(
      orderedIds.map((id, index) => prisma.channel.update({ where: { id }, data: { sortOrder: index } }))
    );
    invalidateChannelCaches();
    const rows = await prisma.channel.findMany({ orderBy: { sortOrder: 'asc' } });
    res.json(rows.map(serializeChannel));
  })
);

router.delete(
  '/admin/channels/:id',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    await prisma.channel.delete({ where: { id: req.params.id } });
    invalidateChannelCaches(req.params.id);
    res.status(204).end();
  })
);

module.exports = router;
