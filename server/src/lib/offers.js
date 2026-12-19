const UNIT_MS = {
  minutes: 60 * 1000,
  hours: 60 * 60 * 1000,
  days: 24 * 60 * 60 * 1000,
  weeks: 7 * 24 * 60 * 60 * 1000,
};

function parseOfferPayload(body, existing = null) {
  const title = body.title != null ? String(body.title).trim() : existing?.title ?? '';
  const description =
    body.description != null ? String(body.description).trim() : existing?.description ?? '';
  const totalSlots =
    body.totalSlots != null ? Math.floor(Number(body.totalSlots)) : existing?.totalSlots ?? 0;
  const durationAmount =
    body.durationAmount != null
      ? Math.floor(Number(body.durationAmount))
      : existing?.durationAmount ?? 24;
  const durationUnit =
    body.durationUnit != null ? String(body.durationUnit).trim() : existing?.durationUnit ?? 'hours';

  let expiresAt = existing?.expiresAt ?? null;
  if (body.expiresAt != null && String(body.expiresAt).trim()) {
    const parsed = new Date(body.expiresAt);
    if (!Number.isNaN(parsed.getTime())) expiresAt = parsed;
  } else if (body.expiresInHours != null) {
    const hrs = Number(body.expiresInHours);
    if (Number.isFinite(hrs) && hrs > 0) {
      expiresAt = new Date(Date.now() + hrs * UNIT_MS.hours);
    }
  }

  const active =
    typeof body.active === 'boolean' ? body.active : existing ? existing.active : true;

  if (!title) {
    return { error: 'Kichwa cha ofa (title) kinahitajika' };
  }
  if (!Number.isFinite(totalSlots) || totalSlots < 1 || totalSlots > 1000000) {
    return { error: 'Idadi ya nafasi (totalSlots) lazima iwe kati ya 1 na 1,000,000' };
  }
  if (!Number.isFinite(durationAmount) || durationAmount < 1 || durationAmount > 3650) {
    return { error: 'Muda wa ofa (durationAmount) lazima uwe zaidi ya 0' };
  }
  if (!UNIT_MS[durationUnit]) {
    return { error: 'Kipimo cha muda hakifai (minutes, hours, days, weeks)' };
  }
  if (!expiresAt || Number.isNaN(expiresAt.getTime())) {
    return { error: 'Tarehe/muda wa kuisha kwa ofa (expiresAt) unahitajika' };
  }

  return {
    data: {
      title,
      description,
      totalSlots,
      durationAmount,
      durationUnit,
      expiresAt,
      active,
    },
  };
}

function computeGrantedUntil(existingPremiumUntil, durationAmount, durationUnit, nowMs = Date.now()) {
  const existingMs = existingPremiumUntil ? new Date(existingPremiumUntil).getTime() : 0;
  const base = existingMs > nowMs ? existingMs : nowMs;
  const addMs = Math.max(1, Number(durationAmount) || 1) * (UNIT_MS[durationUnit] || UNIT_MS.hours);
  return new Date(base + addMs);
}

module.exports = {
  UNIT_MS,
  parseOfferPayload,
  computeGrantedUntil,
};
