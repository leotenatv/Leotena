/**
 * Offers payload validation, serialization, and free-watch duration tests.
 * Run: node src/routes/offers.test.js  (from server/)
 */
process.env.DATABASE_URL = process.env.DATABASE_URL || 'postgresql://test:test@localhost:5432/test';

const { serializeOffer, formatOfferDuration } = require('../lib/serialize');
const { parseOfferPayload, computeGrantedUntil, UNIT_MS } = require('../lib/offers');

function assert(cond, msg) {
  if (!cond) throw new Error(`Assertion failed: ${msg}`);
}

// 1. Payload validation
const valid = parseOfferPayload({
  title: 'Ofa ya Wikendi 400',
  description: 'Tazama chaneli zote bure!',
  totalSlots: 400,
  durationAmount: 24,
  durationUnit: 'hours',
  expiresInHours: 12,
  active: true,
});
assert(!valid.error, `valid payload should pass: ${valid.error}`);
assert(valid.data.totalSlots === 400, 'totalSlots should be 400');
assert(valid.data.durationAmount === 24, 'durationAmount should be 24');
assert(valid.data.durationUnit === 'hours', 'durationUnit should be hours');
assert(valid.data.expiresAt instanceof Date, 'expiresAt should be Date');

// Invalid cases
assert(parseOfferPayload({ totalSlots: 400, expiresInHours: 12 }).error, 'missing title must fail');
assert(
  parseOfferPayload({ title: 'Test', totalSlots: 0, expiresInHours: 12 }).error,
  'totalSlots=0 must fail'
);
assert(
  parseOfferPayload({ title: 'Test', totalSlots: 400, durationUnit: 'years', expiresInHours: 12 }).error,
  'invalid durationUnit must fail'
);

// 2. Serialization
const future = new Date(Date.now() + 3 * UNIT_MS.hours);
const serialized = serializeOffer(
  {
    id: 'offer-1',
    title: 'Ofa 400',
    description: 'Bure',
    totalSlots: 400,
    claimedCount: 127,
    durationAmount: 3,
    durationUnit: 'days',
    expiresAt: future,
    active: true,
    createdAt: new Date(),
  },
  false
);
assert(serialized.remainingSlots === 273, 'remainingSlots should be 400 - 127 = 273');
assert(serialized.durationLabel === 'Siku 3', `durationLabel expected Siku 3, got ${serialized.durationLabel}`);
assert(serialized.remainingSeconds > 10000, 'remainingSeconds should reflect future expiry');
assert(serialized.claimedByMe === false, 'claimedByMe should be false');
assert(formatOfferDuration(24, 'hours') === 'Saa 24', 'hours formatting');

// 3. computeGrantedUntil stacks cleanly on active premium or starts from now
const now = Date.UTC(2026, 11, 19, 6, 0, 0);
const freshGrant = computeGrantedUntil(null, 24, 'hours', now);
assert(freshGrant.getTime() === now + 24 * UNIT_MS.hours, 'fresh grant should add 24h from now');

const existingFuture = new Date(now + 10 * UNIT_MS.hours);
const stackedGrant = computeGrantedUntil(existingFuture, 2, 'days', now);
assert(
  stackedGrant.getTime() === existingFuture.getTime() + 2 * UNIT_MS.days,
  'active premium grant should stack on top of existing expiry'
);

const expiredPast = new Date(now - 5 * UNIT_MS.hours);
const renewedGrant = computeGrantedUntil(expiredPast, 12, 'hours', now);
assert(
  renewedGrant.getTime() === now + 12 * UNIT_MS.hours,
  'expired premium should start from now'
);

console.log('offers.test.js: all assertions passed');
