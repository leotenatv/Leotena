const express = require('express');
const prisma = require('../db');
const { comparePassword } = require('../lib/password');
const { signAdminToken } = require('../lib/jwt');
const { asyncRoute } = require('../middleware/errorHandler');
const requireAdminAuth = require('../middleware/requireAdminAuth');

const router = express.Router();

router.post(
  '/auth/login',
  asyncRoute(async (req, res) => {
    const { email, password } = req.body || {};
    if (!password || !String(password)) {
      return res.status(400).json({ error: 'password is required' });
    }

    const rawPassword = String(password);
    const trimmedEmail = email != null ? String(email).toLowerCase().trim() : '';

    let matchedAdmin = null;
    if (trimmedEmail) {
      const byEmail = await prisma.adminUser.findUnique({ where: { email: trimmedEmail } });
      if (byEmail && (await comparePassword(rawPassword, byEmail.passwordHash))) {
        matchedAdmin = byEmail;
      }
    }

    // Password-only login (or fallback if no matching email row): verify against admin accounts.
    if (!matchedAdmin && (!trimmedEmail || trimmedEmail === 'admin@leotena.com')) {
      const admins = await prisma.adminUser.findMany({ orderBy: { createdAt: 'asc' } });
      for (const candidate of admins) {
        if (await comparePassword(rawPassword, candidate.passwordHash)) {
          matchedAdmin = candidate;
          break;
        }
      }
    }

    if (!matchedAdmin) return res.status(401).json({ error: 'Invalid credentials' });

    const token = signAdminToken(matchedAdmin);
    res.json({ token, admin: { id: matchedAdmin.id, email: matchedAdmin.email } });
  })
);

router.get(
  '/auth/me',
  requireAdminAuth,
  asyncRoute(async (req, res) => {
    const admin = await prisma.adminUser.findUnique({ where: { id: req.admin.sub } });
    if (!admin) return res.status(401).json({ error: 'Invalid session' });
    res.json({ id: admin.id, email: admin.email });
  })
);

module.exports = router;
