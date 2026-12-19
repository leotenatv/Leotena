const express = require('express');
const prisma = require('../db');
const { asyncRoute } = require('../middleware/errorHandler');
const requireAdminAuth = require('../middleware/requireAdminAuth');
const { serializeDevice, serializeOffer, formatOfferDuration } = require('../lib/serialize');
const { parseOfferPayload, computeGrantedUntil } = require('../lib/offers');

const router = express.Router();

// Public: returns active, non-expired offers for the consumer app popup.
router.get(
  '/offers/active',
  asyncRoute(async (req, res) => {
    const deviceId = String(req.query.deviceId || '').trim();
    const now = new Date();

    const rows = await prisma.offer.findMany({
      where: {
        active: true,
        expiresAt: { gt: now },
      },
      orderBy: [{ expiresAt: 'asc' }, { createdAt: 'desc' }],
    });

    const claimedIds = new Set();
    if (deviceId && rows.length > 0) {
      const claims = await prisma.offerClaim.findMany({
        where: {
          deviceId,
          offerId: { in: rows.map((r) => r.id) },
        },
        select: { offerId: true },
      });
      for (const c of claims) claimedIds.add(c.offerId);
    }

    const visible = rows
      .filter((r) => r.claimedCount < r.totalSlots || claimedIds.has(r.id))
      .map((r) => serializeOffer(r, claimedIds.has(r.id)));

    res.json(visible);
  })
);

// Public: atomically claim an offer for a device and grant free Premium watch time.
router.post(
  '/offers/:id/claim',
  asyncRoute(async (req, res) => {
    const offerId = String(req.params.id || '').trim();
    const deviceId = String((req.body && req.body.deviceId) || '').trim();
    const userNameInput = req.body && req.body.userName != null ? String(req.body.userName).trim() : '';

    if (!deviceId) {
      return res.status(400).json({ error: 'Kitambulisho cha kifaa hakipo.' });
    }

    const outcome = await prisma.$transaction(async (tx) => {
      const offer = await tx.offer.findUnique({ where: { id: offerId } });
      if (!offer) {
        return { status: 404, error: 'Ofa haipatikani.' };
      }

      const existingClaim = await tx.offerClaim.findUnique({
        where: { offerId_deviceId: { offerId, deviceId } },
      });
      if (existingClaim) {
        const device = await tx.device.findUnique({ where: { deviceId } });
        return {
          status: 409,
          error: 'Umeshachukua ofa hii tayari.',
          code: 'ALREADY_CLAIMED',
          offer: serializeOffer(offer, true),
          device: device ? serializeDevice(device) : null,
        };
      }

      if (!offer.active) {
        return { status: 410, error: 'Ofa hii imesitishwa kwa sasa.', code: 'INACTIVE' };
      }
      if (offer.expiresAt.getTime() <= Date.now()) {
        return { status: 410, error: 'Muda wa ofa hii umeisha.', code: 'EXPIRED' };
      }
      if (offer.claimedCount >= offer.totalSlots) {
        return { status: 410, error: 'Samahani, nafasi zote za ofa hii zimekwisha!', code: 'SOLD_OUT' };
      }

      // Atomic conditional increment prevents over-claiming under high concurrency.
      const affected = await tx.$executeRaw`
        UPDATE "Offer"
        SET "claimedCount" = "claimedCount" + 1, "updatedAt" = NOW()
        WHERE "id" = ${offerId}
          AND "active" = true
          AND "expiresAt" > NOW()
          AND "claimedCount" < "totalSlots"
      `;

      if (!affected) {
        return {
          status: 410,
          error: 'Samahani, ofa hii imeisha nafasi au muda wake umekwisha!',
          code: 'EXHAUSTED',
        };
      }

      const device = await tx.device.upsert({
        where: { deviceId },
        update: userNameInput ? { name: userNameInput } : {},
        create: { deviceId, name: userNameInput || '' },
      });

      const grantedUntil = computeGrantedUntil(
        device.premiumUntil,
        offer.durationAmount,
        offer.durationUnit
      );

      const updatedDevice = await tx.device.update({
        where: { id: device.id },
        data: {
          plan: 'PREMIUM',
          premiumUntil: grantedUntil,
        },
      });

      await tx.offerClaim.create({
        data: {
          offerId: offer.id,
          deviceRecordId: device.id,
          deviceId,
          userName: updatedDevice.name || deviceId,
          grantedUntil,
        },
      });

      await tx.subscriptionRecord.create({
        data: {
          deviceRecordId: device.id,
          userName: updatedDevice.name || deviceId,
          packageName: `Ofa: ${offer.title} (${formatOfferDuration(offer.durationAmount, offer.durationUnit)})`,
          amount: 'BURE',
          success: true,
        },
      });

      const refreshedOffer = await tx.offer.findUnique({ where: { id: offer.id } });
      return {
        status: 200,
        body: {
          ok: true,
          grantedUntil: grantedUntil.toISOString(),
          offer: serializeOffer(refreshedOffer || offer, true),
          device: serializeDevice(updatedDevice),
        },
      };
    });

    if (outcome.status !== 200) {
      return res.status(outcome.status).json({
        error: outcome.error,
        code: outcome.code,
        offer: outcome.offer,
        device: outcome.device,
      });
    }

    res.json(outcome.body);
  })
);

// Admin: list all offers (active, paused, sold-out, expired).
router.get(
  '/admin/offers',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const rows = await prisma.offer.findMany({
      orderBy: [{ active: 'desc' }, { createdAt: 'desc' }],
    });
    res.json(rows.map((r) => serializeOffer(r, false)));
  })
);

// Admin: create a new limited-slot free offer.
router.post(
  '/admin/offers',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const parsed = parseOfferPayload(req.body || {}, null);
    if (parsed.error) return res.status(400).json({ error: parsed.error });
    const row = await prisma.offer.create({ data: parsed.data });
    res.status(201).json(serializeOffer(row, false));
  })
);

// Admin: update an existing offer (slots, expiry, duration, copy, active).
router.put(
  '/admin/offers/:id',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const existing = await prisma.offer.findUnique({ where: { id: req.params.id } });
    if (!existing) return res.status(404).json({ error: 'Offer not found' });
    const parsed = parseOfferPayload(req.body || {}, existing);
    if (parsed.error) return res.status(400).json({ error: parsed.error });
    const safeTotal = Math.max(parsed.data.totalSlots, existing.claimedCount);
    const row = await prisma.offer.update({
      where: { id: existing.id },
      data: { ...parsed.data, totalSlots: safeTotal },
    });
    res.json(serializeOffer(row, false));
  })
);

// Admin: toggle offer active status.
router.patch(
  '/admin/offers/:id/active',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const existing = await prisma.offer.findUnique({ where: { id: req.params.id } });
    if (!existing) return res.status(404).json({ error: 'Offer not found' });
    const row = await prisma.offer.update({
      where: { id: existing.id },
      data: { active: !existing.active },
    });
    res.json(serializeOffer(row, false));
  })
);

// Admin: delete an offer.
router.delete(
  '/admin/offers/:id',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    await prisma.offer.delete({ where: { id: req.params.id } });
    res.status(204).end();
  })
);

module.exports = router;
