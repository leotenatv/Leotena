const express = require('express');
const { asyncRoute } = require('../middleware/errorHandler');
const requireAdminAuth = require('../middleware/requireAdminAuth');
const { serializeNotificationLog } = require('../lib/serialize');
const {
  KINDS,
  reminderOverview,
  sendReminders,
  setAutoReminders,
} = require('../lib/reminders');

const router = express.Router();

router.get(
  '/admin/reminders',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    res.set('Cache-Control', 'no-store');
    res.json(await reminderOverview());
  })
);

router.post(
  '/admin/reminders/send',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const b = req.body || {};
    const kind = String(b.kind || '').trim();
    if (!KINDS.includes(kind)) {
      return res.status(400).json({ error: 'kind must be expired or expiring' });
    }
    const ids = Array.isArray(b.ids) ? b.ids.map(String).filter(Boolean) : [];
    const result = await sendReminders({
      kind,
      ids,
      force: b.force === true,
      message: { title: b.title, body: b.message },
    });
    res.status(201).json({
      kind: result.kind,
      attempted: result.attempted,
      successCount: result.successCount,
      failureCount: result.failureCount,
      skipped: result.skipped,
      log: result.log ? serializeNotificationLog(result.log) : null,
    });
  })
);

router.put(
  '/admin/reminders/settings',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const v = (req.body || {}).auto;
    if (typeof v !== 'boolean') {
      return res.status(400).json({ error: 'auto must be true or false' });
    }
    res.json({ auto: await setAutoReminders(v) });
  })
);

module.exports = router;
