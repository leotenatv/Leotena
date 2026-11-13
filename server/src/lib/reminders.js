/**
 * Subscription expiry reminders.
 *
 *  - expired:  premiumUntil is in the past
 *  - expiring: premiumUntil is within the next 3 days
 *
 * Admins can send either kind by hand. When `Setting.autoReminders` is on, a
 * scheduler sends each kind once per subscription cycle, in daytime EAT only.
 * A renewal changes `premiumUntil`, which starts a fresh cycle automatically.
 */

const DAY_MS = 24 * 60 * 60 * 1000;
const HOUR_MS = 60 * 60 * 1000;

const EXPIRING_WINDOW_MS = 3 * DAY_MS;
/** Never ping the same device twice inside this window, even when an admin retries. */
const COOLDOWN_MS = 20 * HOUR_MS;
/** Automatic "expired" reminders stop after this long so old churn is not nagged forever. */
const AUTO_EXPIRED_MAX_AGE_MS = 14 * DAY_MS;
/** Tanzania (EAT) is UTC+3 with no DST. Automatic sends happen 08:00-20:00 EAT. */
const EAT_OFFSET_MS = 3 * HOUR_MS;
const AUTO_START_HOUR = 8;
const AUTO_END_HOUR = 20;

const MAX_TITLE = 80;
const MAX_BODY = 300;

const KINDS = ['expired', 'expiring'];

const MESSAGES = {
  expired: {
    title: 'Kifurushi chako kimeisha',
    body:
      'Mpendwa mteja kifurushi chako kimeisha muda wake tafadhali fanya malipo yako uendelee kufurahia vipindi bomba bila kukwamakwama',
  },
  expiring: {
    title: 'Kifurushi chako kinakaribia kuisha',
    body:
      'Kifurushi chako kitaisha ndani ya siku tatu ongeza muda wako sasa ili usifungiwe huduma',
  },
};

function db() {
  return require('../db');
}

function push() {
  return require('./push');
}

function time(value) {
  if (!value) return null;
  const t = new Date(value).getTime();
  return Number.isFinite(t) ? t : null;
}

/** 'expired' | 'expiring' | 'active' | null (never had a timed subscription). */
function classifyDevice(device, now = Date.now()) {
  const until = time(device.premiumUntil);
  if (until == null) return null;
  if (until <= now) return 'expired';
  if (until - now <= EXPIRING_WINDOW_MS) return 'expiring';
  return 'active';
}

function markerField(kind) {
  return kind === 'expired' ? 'reminderExpiredFor' : 'reminderExpiringFor';
}

function describeDevice(device, now = Date.now()) {
  const kind = classifyDevice(device, now);
  const until = time(device.premiumUntil);
  const last = time(device.lastReminderAt);
  const token = String(device.fcmToken || '').trim();
  const remindedThisCycle =
    kind === 'expired' || kind === 'expiring' ? time(device[markerField(kind)]) === until : false;
  return {
    kind,
    until,
    daysLeft: until == null ? null : Math.ceil((until - now) / DAY_MS),
    daysAgo: until == null ? null : Math.floor((now - until) / DAY_MS),
    reachable: Boolean(token) && device.active !== false,
    lastReminderAt: last,
    cooldownActive: last != null && now - last < COOLDOWN_MS,
    remindedThisCycle,
  };
}

/**
 * Pick who should receive a reminder of `kind`.
 *  - ids:   restrict to these Device.id values (admin picked specific users)
 *  - force: ignore cooldown and once-per-cycle rules (admin pressed "send again")
 *  - auto:  scheduler mode - once per cycle, and skip very old expiries
 */
function selectTargets({ devices, kind, ids, force = false, auto = false, now = Date.now() }) {
  const wanted = Array.isArray(ids) && ids.length > 0 ? new Set(ids.map(String)) : null;
  const skipped = { noToken: 0, inactive: 0, cooldown: 0, alreadySent: 0, tooOld: 0 };
  const targets = [];
  const seenTokens = new Set();

  for (const device of devices) {
    if (wanted && !wanted.has(String(device.id))) continue;
    const info = describeDevice(device, now);
    if (info.kind !== kind) continue;
    if (device.active === false) {
      skipped.inactive += 1;
      continue;
    }
    const token = String(device.fcmToken || '').trim();
    if (!token) {
      skipped.noToken += 1;
      continue;
    }
    if (!force) {
      if (info.cooldownActive) {
        skipped.cooldown += 1;
        continue;
      }
      if (auto && info.remindedThisCycle) {
        skipped.alreadySent += 1;
        continue;
      }
      if (auto && kind === 'expired' && now - info.until > AUTO_EXPIRED_MAX_AGE_MS) {
        skipped.tooOld += 1;
        continue;
      }
    }
    // One install can appear twice (reinstall); one notification is enough.
    if (seenTokens.has(token)) continue;
    seenTokens.add(token);
    targets.push({ id: device.id, fcmToken: token, premiumUntil: device.premiumUntil });
  }

  return { targets, skipped };
}

/** True during 08:00-20:00 Tanzania time. */
function withinSendingHours(now = Date.now()) {
  const hour = new Date(now + EAT_OFFSET_MS).getUTCHours();
  return hour >= AUTO_START_HOUR && hour < AUTO_END_HOUR;
}

function resolveMessage(kind, overrides = {}) {
  const base = MESSAGES[kind];
  const title = String(overrides.title || '').trim() || base.title;
  const body = String(overrides.body || overrides.message || '').trim() || base.body;
  if (title.length > MAX_TITLE) {
    const err = new Error(`Kichwa kisizidi herufi ${MAX_TITLE}`);
    err.status = 400;
    throw err;
  }
  if (body.length > MAX_BODY) {
    const err = new Error(`Ujumbe usizidi herufi ${MAX_BODY}`);
    err.status = 400;
    throw err;
  }
  return { title, body };
}

let sending = false;

/**
 * Send reminders of one kind. Only devices that FCM actually accepted are marked
 * as reminded, so a failed batch is retried on the next run.
 */
async function sendReminders({ kind, ids, force = false, auto = false, message = {} }) {
  if (!KINDS.includes(kind)) {
    const err = new Error('kind must be expired or expiring');
    err.status = 400;
    throw err;
  }
  const { title, body } = resolveMessage(kind, message);

  if (sending) {
    const err = new Error('Vikumbusho vinatumwa tayari. Subiri kidogo kisha jaribu tena.');
    err.status = 409;
    throw err;
  }
  sending = true;
  try {
    const now = Date.now();
    const prisma = db();
    const devices = await prisma.device.findMany({
      where: { premiumUntil: { not: null }, active: true },
      select: {
        id: true,
        active: true,
        fcmToken: true,
        premiumUntil: true,
        lastReminderAt: true,
        reminderExpiringFor: true,
        reminderExpiredFor: true,
      },
    });

    const { targets, skipped } = selectTargets({ devices, kind, ids, force, auto, now });
    if (targets.length === 0) {
      return { kind, attempted: 0, successCount: 0, failureCount: 0, skipped, log: null };
    }

    const result = await push().sendToDeviceTokens(targets, {
      title,
      body,
      data: {
        kind: 'subscription_reminder',
        reminder: kind,
        action: 'extend',
        title,
        body,
        message: body,
        source: 'leotena',
        target: 'device',
      },
    });

    // Anyone who shares a reached device's token was reached too.
    const reachedTokens = new Set(
      targets.filter((t) => result.sentDeviceIds.includes(t.id)).map((t) => t.fcmToken)
    );
    const reached = targets.filter((t) => reachedTokens.has(t.fcmToken));
    const field = markerField(kind);
    const stamp = new Date(now);
    for (let i = 0; i < reached.length; i += 100) {
      const slice = reached.slice(i, i + 100);
      await prisma.$transaction(
        slice.map((t) =>
          prisma.device.update({
            where: { id: t.id },
            data: { [field]: t.premiumUntil, lastReminderAt: stamp },
          })
        )
      );
    }

    const log = await prisma.notificationLog.create({
      data: {
        title: `Kikumbusho: ${title}`,
        body,
        successCount: result.successCount,
        failureCount: result.failureCount,
      },
    });

    return {
      kind,
      attempted: targets.length,
      successCount: result.successCount,
      failureCount: result.failureCount,
      skipped,
      log,
    };
  } finally {
    sending = false;
  }
}

/** Everything the admin Vikumbusho screen needs in one call. */
async function reminderOverview(now = Date.now()) {
  const prisma = db();
  const [devices, settings] = await Promise.all([
    prisma.device.findMany({
      where: { premiumUntil: { not: null } },
      select: {
        id: true,
        deviceId: true,
        name: true,
        phone: true,
        active: true,
        fcmToken: true,
        premiumUntil: true,
        lastReminderAt: true,
        reminderExpiringFor: true,
        reminderExpiredFor: true,
      },
    }),
    prisma.setting.upsert({ where: { id: 'singleton' }, update: {}, create: { id: 'singleton' } }),
  ]);

  const counts = {
    expired: { total: 0, reachable: 0, reminded: 0 },
    expiring: { total: 0, reachable: 0, reminded: 0 },
  };
  const items = [];

  for (const device of devices) {
    const info = describeDevice(device, now);
    if (info.kind !== 'expired' && info.kind !== 'expiring') continue;
    const bucket = counts[info.kind];
    bucket.total += 1;
    if (info.reachable) bucket.reachable += 1;
    if (info.remindedThisCycle) bucket.reminded += 1;
    items.push({
      id: device.id,
      deviceId: device.deviceId,
      name: device.name || '',
      phone: device.phone || '',
      active: device.active !== false,
      kind: info.kind,
      premiumUntil: new Date(info.until).toISOString(),
      daysLeft: info.kind === 'expiring' ? Math.max(info.daysLeft, 0) : null,
      daysAgo: info.kind === 'expired' ? info.daysAgo : null,
      reachable: info.reachable,
      lastReminderAt: info.lastReminderAt ? new Date(info.lastReminderAt).toISOString() : null,
      remindedThisCycle: info.remindedThisCycle,
    });
  }

  // Expiring soonest first, then most recently expired first.
  items.sort((a, b) => {
    if (a.kind !== b.kind) return a.kind === 'expiring' ? -1 : 1;
    const ta = Date.parse(a.premiumUntil);
    const tb = Date.parse(b.premiumUntil);
    return a.kind === 'expiring' ? ta - tb : tb - ta;
  });

  return {
    auto: Boolean(settings.autoReminders),
    messages: MESSAGES,
    counts,
    items: items.slice(0, 500),
  };
}

async function setAutoReminders(enabled) {
  const row = await db().setting.upsert({
    where: { id: 'singleton' },
    update: { autoReminders: Boolean(enabled) },
    create: { id: 'singleton', autoReminders: Boolean(enabled) },
  });
  return Boolean(row.autoReminders);
}

async function runAutoReminders(now = Date.now()) {
  if (!withinSendingHours(now)) return null;
  const settings = await db().setting.findUnique({ where: { id: 'singleton' } });
  if (!settings || !settings.autoReminders) return null;

  const out = {};
  for (const kind of ['expiring', 'expired']) {
    try {
      const r = await sendReminders({ kind, auto: true });
      out[kind] = r.attempted;
      if (r.attempted > 0) {
        console.log(`reminders: ${kind} sent=${r.successCount} failed=${r.failureCount}`);
      }
    } catch (e) {
      console.error(`reminders: ${kind} run failed`, e && e.message ? e.message : e);
    }
  }
  return out;
}

let schedulerTimer = null;

function startReminderScheduler() {
  if (schedulerTimer) return;
  const tick = () => {
    runAutoReminders().catch((e) => console.error('reminders scheduler', e));
  };
  setTimeout(tick, 90 * 1000);
  schedulerTimer = setInterval(tick, 30 * 60 * 1000);
  if (typeof schedulerTimer.unref === 'function') schedulerTimer.unref();
}

module.exports = {
  KINDS,
  MESSAGES,
  COOLDOWN_MS,
  EXPIRING_WINDOW_MS,
  AUTO_EXPIRED_MAX_AGE_MS,
  classifyDevice,
  describeDevice,
  selectTargets,
  withinSendingHours,
  resolveMessage,
  sendReminders,
  reminderOverview,
  setAutoReminders,
  runAutoReminders,
  startReminderScheduler,
};
