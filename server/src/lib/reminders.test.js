/**
 * Expiry reminder selection rules.
 * Run: node src/lib/reminders.test.js  (from server/)
 */
process.env.DATABASE_URL = process.env.DATABASE_URL || 'postgresql://test:test@localhost:5432/test';

const {
  MESSAGES,
  COOLDOWN_MS,
  classifyDevice,
  describeDevice,
  selectTargets,
  withinSendingHours,
  resolveMessage,
} = require('./reminders');

function assert(cond, msg) {
  if (!cond) throw new Error(msg);
}

const DAY = 24 * 60 * 60 * 1000;
const HOUR = 60 * 60 * 1000;
const NOW = Date.UTC(2026, 10, 13, 9, 0, 0); // 12:00 EAT

function dev(id, offsetMs, extra = {}) {
  return {
    id,
    active: true,
    fcmToken: `tok-${id}`,
    premiumUntil: new Date(NOW + offsetMs),
    lastReminderAt: null,
    reminderExpiringFor: null,
    reminderExpiredFor: null,
    ...extra,
  };
}

// Exact wording the admin asked for.
assert(
  MESSAGES.expired.body ===
    'Mpendwa mteja kifurushi chako kimeisha muda wake tafadhali fanya malipo yako uendelee kufurahia vipindi bomba bila kukwamakwama',
  'expired message wording'
);
assert(
  MESSAGES.expiring.body ===
    'Kifurushi chako kitaisha ndani ya siku tatu ongeza muda wako sasa ili usifungiwe huduma',
  'expiring message wording'
);

// Classification
assert(classifyDevice({ premiumUntil: null }, NOW) === null, 'never subscribed is not a reminder target');
assert(classifyDevice(dev('a', -1), NOW) === 'expired', 'past is expired');
assert(classifyDevice(dev('a', 1), NOW) === 'expiring', 'just ahead is expiring');
assert(classifyDevice(dev('a', 3 * DAY), NOW) === 'expiring', 'exactly 3 days is expiring');
assert(classifyDevice(dev('a', 3 * DAY + 1), NOW) === 'active', 'beyond 3 days is active');

// Selection by kind
const devices = [
  dev('exp1', -2 * DAY),
  dev('exp2', -1 * HOUR),
  dev('soon1', 2 * DAY),
  dev('far', 20 * DAY),
  dev('notoken', -DAY, { fcmToken: null }),
  dev('inactive', -DAY, { active: false }),
];
let r = selectTargets({ devices, kind: 'expired', now: NOW });
assert(r.targets.map((t) => t.id).sort().join() === 'exp1,exp2', 'expired targets');
assert(r.skipped.noToken === 1, 'counts devices without a token');
assert(r.skipped.inactive === 1, 'counts inactive devices');
r = selectTargets({ devices, kind: 'expiring', now: NOW });
assert(r.targets.length === 1 && r.targets[0].id === 'soon1', 'expiring targets');

// Admin picked specific people
r = selectTargets({ devices, kind: 'expired', ids: ['exp2'], now: NOW });
assert(r.targets.length === 1 && r.targets[0].id === 'exp2', 'ids filter');

// Cooldown protects against repeat taps; force overrides it
const recent = [dev('x', -DAY, { lastReminderAt: new Date(NOW - 2 * HOUR) })];
assert(selectTargets({ devices: recent, kind: 'expired', now: NOW }).targets.length === 0, 'cooldown blocks');
assert(selectTargets({ devices: recent, kind: 'expired', now: NOW }).skipped.cooldown === 1, 'cooldown counted');
assert(selectTargets({ devices: recent, kind: 'expired', force: true, now: NOW }).targets.length === 1, 'force overrides');
const old = [dev('y', -DAY, { lastReminderAt: new Date(NOW - COOLDOWN_MS - HOUR) })];
assert(selectTargets({ devices: old, kind: 'expired', now: NOW }).targets.length === 1, 'cooldown elapses');

// Auto mode: once per cycle
const done = dev('z', 2 * DAY, { lastReminderAt: new Date(NOW - 3 * DAY) });
done.reminderExpiringFor = done.premiumUntil;
assert(selectTargets({ devices: [done], kind: 'expiring', auto: true, now: NOW }).targets.length === 0, 'auto skips same cycle');
assert(selectTargets({ devices: [done], kind: 'expiring', auto: true, now: NOW }).skipped.alreadySent === 1, 'alreadySent counted');
assert(selectTargets({ devices: [done], kind: 'expiring', now: NOW }).targets.length === 1, 'manual may resend after cooldown');

// Renewal starts a new cycle: premiumUntil changed, so the old marker no longer matches
const renewed = dev('w', 2 * DAY, { lastReminderAt: new Date(NOW - 5 * DAY) });
renewed.reminderExpiringFor = new Date(NOW - 20 * DAY);
assert(describeDevice(renewed, NOW).remindedThisCycle === false, 'renewal resets the cycle');
assert(selectTargets({ devices: [renewed], kind: 'expiring', auto: true, now: NOW }).targets.length === 1, 'auto reminds new cycle');

// Auto mode ignores long-lapsed users
const lapsed = dev('l', -30 * DAY);
assert(selectTargets({ devices: [lapsed], kind: 'expired', auto: true, now: NOW }).skipped.tooOld === 1, 'auto skips old expiries');
assert(selectTargets({ devices: [lapsed], kind: 'expired', now: NOW }).targets.length === 1, 'manual still reaches them');

// Same token on two rows is one notification
const twin = [dev('t1', -DAY, { fcmToken: 'same' }), dev('t2', -DAY, { fcmToken: 'same' })];
assert(selectTargets({ devices: twin, kind: 'expired', now: NOW }).targets.length === 1, 'dedupes tokens');

// Quiet hours: 08:00-20:00 EAT only
assert(withinSendingHours(Date.UTC(2026, 10, 13, 5, 0)) === true, '08:00 EAT is allowed');
assert(withinSendingHours(Date.UTC(2026, 10, 13, 16, 59)) === true, '19:59 EAT is allowed');
assert(withinSendingHours(Date.UTC(2026, 10, 13, 17, 0)) === false, '20:00 EAT is quiet');
assert(withinSendingHours(Date.UTC(2026, 10, 13, 23, 0)) === false, '02:00 EAT is quiet');
assert(withinSendingHours(Date.UTC(2026, 10, 13, 4, 59)) === false, '07:59 EAT is quiet');

// Message overrides
assert(resolveMessage('expired').body === MESSAGES.expired.body, 'default body');
assert(resolveMessage('expired', { body: '  Habari  ' }).body === 'Habari', 'custom body trimmed');
let threw = false;
try {
  resolveMessage('expired', { body: 'x'.repeat(301) });
} catch (e) {
  threw = e.status === 400;
}
assert(threw, 'overlong body rejected');

// ---- sendReminders end to end, with the database and FCM stubbed ----
const path = require('path');

function stub(file, exports) {
  const resolved = require.resolve(path.join(__dirname, file));
  require.cache[resolved] = { id: resolved, filename: resolved, loaded: true, exports };
}

(async () => {
  const updates = [];
  const logs = [];
  let autoOn = false;
  let pushDelay = 0;
  let pushCalls = 0;
  let reachedIds = [];
  // sendReminders reads the real clock, so these are relative to it.
  const real = Date.now();
  const live = (id, offsetMs) => dev(id, offsetMs, { premiumUntil: new Date(real + offsetMs), fcmToken: `tok${id}` });
  const rows = [live('A', -DAY), live('B', -DAY), live('C', 2 * DAY)];

  stub('../db.js', {
    device: {
      findMany: async () => rows,
      update: (args) => {
        updates.push(args);
        return Promise.resolve(args);
      },
    },
    $transaction: async (ops) => Promise.all(ops),
    notificationLog: {
      create: async ({ data }) => {
        logs.push(data);
        return { id: 'log1', ...data, createdAt: new Date(NOW) };
      },
    },
    setting: {
      findUnique: async () => ({ autoReminders: autoOn }),
      upsert: async ({ update }) => ({ autoReminders: update.autoReminders }),
    },
  });
  stub('./push.js', {
    sendToDeviceTokens: async (targets, payload) => {
      pushCalls += 1;
      if (pushDelay) await new Promise((r) => setTimeout(r, pushDelay));
      assert(payload.data.kind === 'subscription_reminder', 'push carries the reminder kind');
      assert(payload.data.action === 'extend', 'push asks the app to open the add-time sheet');
      return {
        successCount: reachedIds.length,
        failureCount: targets.length - reachedIds.length,
        sentDeviceIds: reachedIds,
        deadTokenDeviceIds: [],
      };
    },
  });

  // Fresh copy so the stubs above are the ones it loads.
  delete require.cache[require.resolve('./reminders')];
  const reminders = require('./reminders');

  // Only devices FCM accepted are marked reminded; A reached, B failed.
  reachedIds = ['A'];
  let out = await reminders.sendReminders({ kind: 'expired' });
  assert(out.attempted === 2 && out.successCount === 1 && out.failureCount === 1, 'send counts');
  assert(updates.length === 1 && updates[0].where.id === 'A', 'only the reached device is marked');
  assert(updates[0].data.reminderExpiredFor === rows[0].premiumUntil, 'marks the expired cycle');
  assert(updates[0].data.lastReminderAt instanceof Date, 'stamps lastReminderAt');
  assert(logs.length === 1 && logs[0].title.startsWith('Kikumbusho:'), 'audit log written');
  assert(logs[0].successCount === 1 && logs[0].failureCount === 1, 'audit log counts');

  // The expiring kind never touches the expired marker
  updates.length = 0;
  reachedIds = ['C'];
  out = await reminders.sendReminders({ kind: 'expiring' });
  assert(out.attempted === 1 && updates[0].data.reminderExpiringFor === rows[2].premiumUntil, 'expiring marker');
  assert(!('reminderExpiredFor' in updates[0].data), 'expiring send leaves the expired marker alone');

  // Nothing to send: no push, no log
  const before = pushCalls;
  const logsBefore = logs.length;
  out = await reminders.sendReminders({ kind: 'expired', ids: ['nobody'] });
  assert(out.attempted === 0 && pushCalls === before && logs.length === logsBefore, 'empty selection sends nothing');

  // A second send while one is running is rejected, not doubled
  pushDelay = 60;
  reachedIds = ['A', 'B'];
  rows.forEach((d) => {
    d.lastReminderAt = null;
  });
  const first = reminders.sendReminders({ kind: 'expired' });
  let conflict = null;
  try {
    await reminders.sendReminders({ kind: 'expired' });
  } catch (e) {
    conflict = e;
  }
  await first;
  assert(conflict && conflict.status === 409, 'concurrent send is rejected with 409');
  pushDelay = 0;

  // Bad input
  let bad = null;
  try {
    await reminders.sendReminders({ kind: 'weekly' });
  } catch (e) {
    bad = e;
  }
  assert(bad && bad.status === 400, 'unknown kind is a 400');

  // Auto mode honours the switch and the clock
  const pushBefore = pushCalls;
  autoOn = false;
  assert((await reminders.runAutoReminders(NOW)) === null, 'auto off does nothing');
  autoOn = true;
  assert((await reminders.runAutoReminders(Date.UTC(2026, 10, 13, 23, 0))) === null, 'auto stays quiet at night');
  assert(pushCalls === pushBefore, 'no push while off or at night');
  rows.forEach((d) => {
    d.lastReminderAt = null;
  });
  reachedIds = ['A', 'B', 'C'];
  const ran = await reminders.runAutoReminders(NOW);
  assert(ran && ran.expiring === 1 && ran.expired === 2, 'auto sends both kinds in daytime');

  console.log('reminders.test.js ok');
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
