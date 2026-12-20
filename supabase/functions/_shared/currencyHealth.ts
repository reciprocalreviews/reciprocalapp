/**
 * Currency health: what the aggregates in supabase/schemas/currency_health.sql mean, and what
 * needs a minter's attention. Shared by the currency page (through src/lib/data/currencyHealth.ts)
 * and the monthly minter digest in the `remind` function, so the page and the email cannot
 * disagree about what is wrong. Pure: no imports, so Deno and Vite can both load it.
 *
 * Per-scholar figures are in submission units: tokens ÷ the median submission cost, i.e. how
 * many submissions a scholar could pay for. The target band is in the same units.
 */

/** Active scholars per balance bucket, in submission units. */
export type Buckets = {
	zero: number;
	under_one: number;
	one_to_two: number;
	two_to_five: number;
	five_plus: number;
};

export const BucketKeys = ['zero', 'under_one', 'one_to_two', 'two_to_five', 'five_plus'] as const;

export type Distribution = {
	/** Null when no venue charges, so there is no unit to bucket by. */
	buckets: Buckets | null;
	/** The share of active scholars' holdings held by the top tenth of them. */
	top10_share: number | null;
	gini: number | null;
};

/** What public.currency_health returns. */
export type CurrencyHealth = {
	supply: number;
	reserve: number;
	circulating: number;
	/** What scholars held 90 days ago. */
	circulating_90d: number;
	/** Tokens held by people no longer active, or untouched for DormantDays. Null below the
	 * floor, where one lapsed holder's dormant tokens would be their balance. */
	dormant: number | null;
	active: number;
	/** The privacy floor: below this many active scholars, per-scholar figures are withheld.
	 * Read from the database rather than copied here, so the two cannot drift. */
	floor: number;
	/** The median submission cost, or null when no venue using the currency charges. */
	unit: number | null;
	/** Null below the privacy floor. */
	distribution: Distribution | null;
};

/** One row of public.currency_flows. */
export type CurrencyFlow = {
	/** The first day of the month, YYYY-MM-DD. */
	month: string;
	minted: number;
	welcomed: number;
	paid_out: number;
	charged: number;
	gifted: number;
	/** Tokens created in scholars' hands by conversion from another currency. */
	converted_in: number;
	/** Tokens scholars gave up to convert into another currency. */
	converted_out: number;
	circulating_end: number;
};

/** One row of public.currency_reserves. */
export type CurrencyReserve = {
	venue: string;
	title: string;
	path: string;
	reserve: number;
	owed: number;
	paid_out_90d: number;
	charged_90d: number;
	pending_mints: number;
	pending_mint_tokens: number;
};

/** What public.currency_reciprocity returns: active scholars by earned vs. spent. */
export type Reciprocity = {
	neither: number;
	only_earned: number;
	earned_more: number;
	balanced: number;
	spent_more: number;
	only_spent: number;
};

export const ReciprocityKeys = [
	'only_spent',
	'spent_more',
	'balanced',
	'earned_more',
	'only_earned',
	'neither'
] as const;

/** The healthy range of submissions affordable per active scholar, set by the minters. */
export type Targets = { min: number; max: number };

/** The target band's bounds, in whole submissions; currencies_target_check enforces them. */
export const TargetMinimum = 1;
export const TargetMaximum = 5;

/**
 * The target after one end is set to `value`, keeping the low end below the high end by moving
 * the end that was not touched, and both within TargetMinimum..TargetMaximum.
 */
export function clampTargets(end: 'min' | 'max', value: number, current: Targets): Targets {
	if (end === 'min') {
		const min = Math.max(TargetMinimum, Math.min(value, TargetMaximum - 1));
		return { min, max: Math.max(current.max, min + 1) };
	}
	const max = Math.min(TargetMaximum, Math.max(value, TargetMinimum + 1));
	return { min: Math.min(current.min, max - 1), max };
}

/** The largest single mint; mint_tokens refuses more (RR029) and the mint form's slider stops here. */
export const MintMaximum = 20;
/** A quarter or more of active scholars unable to pay for a submission is a lockout. */
export const LockoutShare = 0.25;
/** The top tenth holding half or more of what scholars hold is hoarding. */
export const HoardingShare = 0.5;
/** A reserve that empties within this many weeks at its recent rate needs a mint. */
export const RunwayWeeks = 4;
/** The 90 days the trend figures look back over, in weeks. */
const TrendWeeks = 90 / 7;

/** Submissions affordable per active scholar from what scholars hold, if it can be known. */
export function heldPerScholar(health: CurrencyHealth): number | undefined {
	if (health.active === 0 || health.unit === null || health.unit <= 0) return undefined;
	return health.circulating / health.active / health.unit;
}

/**
 * Submissions affordable per active scholar if every token, reserves included, were held by
 * scholars. Minting lands in reserves, so this is the figure a mint moves: the ceiling
 * circulation heads toward as reserves pay out.
 */
export function supplyPerScholar(health: CurrencyHealth, extra = 0): number | undefined {
	if (health.active === 0 || health.unit === null || health.unit <= 0) return undefined;
	return (health.supply + extra) / health.active / health.unit;
}

/** Where held-per-scholar would be in 90 days if the last 90 days' net inflow repeated. */
export function projectedPerScholar(health: CurrencyHealth): number | undefined {
	if (health.active === 0 || health.unit === null || health.unit <= 0) return undefined;
	const growth = health.circulating - health.circulating_90d;
	return Math.max(0, health.circulating + growth) / health.active / health.unit;
}

/** Active scholars who cannot pay for one submission, when that may be shown. */
export function lockedOut(health: CurrencyHealth): number | undefined {
	const buckets = health.distribution?.buckets;
	return buckets ? buckets.zero + buckets.under_one : undefined;
}

/** Weeks until the reserve empties at its last 90 days' net outflow; undefined if it is not emptying. */
export function runwayWeeks(reserve: CurrencyReserve, extra = 0): number | undefined {
	const outflow = (reserve.paid_out_90d - reserve.charged_90d) / TrendWeeks;
	if (outflow <= 0) return undefined;
	return (reserve.reserve + extra) / outflow;
}

export type CurrencyAlert =
	| { kind: 'scarce'; tone: 'attention'; perScholar: number; min: number }
	| { kind: 'abundant'; tone: 'attention'; perScholar: number; max: number }
	| { kind: 'trending'; tone: 'info'; projected: number; max: number }
	| { kind: 'lockout'; tone: 'attention'; count: number; active: number }
	| { kind: 'hoarding'; tone: 'attention'; share: number }
	| {
			kind: 'underfunded';
			tone: 'problem';
			venue: string;
			title: string;
			path: string;
			reserve: number;
			owed: number;
	  }
	| {
			kind: 'runway';
			tone: 'attention';
			venue: string;
			title: string;
			path: string;
			weeks: number;
	  }
	| { kind: 'pendingMints'; tone: 'attention'; count: number; tokens: number };

/**
 * What is wrong with a currency right now, worst first. Each alert is true because of the
 * state and goes when the state does (DESIGN.md § Interface: an alert zone that cries wolf
 * stops being read).
 *
 * These read the target against what scholars HOLD, because that is what people can spend
 * today. mintPlan reads it against SUPPLY, reserves included, because a mint lands in a
 * reserve and only reaches scholars as the reserve pays out; supply is where holdings head.
 * The two can differ by a reserve's worth, and that is the point of each.
 */
export function currencyAlerts(
	health: CurrencyHealth,
	reserves: CurrencyReserve[],
	targets: Targets
): CurrencyAlert[] {
	const alerts: CurrencyAlert[] = [];

	for (const r of reserves) {
		if (r.owed > r.reserve)
			alerts.push({
				kind: 'underfunded',
				tone: 'problem',
				venue: r.venue,
				title: r.title,
				path: r.path,
				reserve: r.reserve,
				owed: r.owed
			});
	}

	const pending = reserves.filter((r) => r.pending_mints > 0);
	if (pending.length > 0)
		alerts.push({
			kind: 'pendingMints',
			tone: 'attention',
			count: pending.reduce((sum, r) => sum + r.pending_mints, 0),
			tokens: pending.reduce((sum, r) => sum + r.pending_mint_tokens, 0)
		});

	const held = heldPerScholar(health);
	if (held !== undefined) {
		if (held < targets.min)
			alerts.push({ kind: 'scarce', tone: 'attention', perScholar: held, min: targets.min });
		else if (held > targets.max)
			alerts.push({ kind: 'abundant', tone: 'attention', perScholar: held, max: targets.max });
		else {
			const projected = projectedPerScholar(health);
			if (projected !== undefined && projected > targets.max)
				alerts.push({ kind: 'trending', tone: 'info', projected, max: targets.max });
		}
	}

	const locked = lockedOut(health);
	if (locked !== undefined && health.active > 0 && locked / health.active >= LockoutShare)
		alerts.push({ kind: 'lockout', tone: 'attention', count: locked, active: health.active });

	const share = health.distribution?.top10_share;
	if (share !== null && share !== undefined && share >= HoardingShare)
		alerts.push({ kind: 'hoarding', tone: 'attention', share });

	for (const r of reserves) {
		if (r.owed > r.reserve) continue;
		const weeks = runwayWeeks(r);
		if (weeks !== undefined && weeks < RunwayWeeks)
			alerts.push({
				kind: 'runway',
				tone: 'attention',
				venue: r.venue,
				title: r.title,
				path: r.path,
				weeks
			});
	}

	return alerts;
}

export type MintPlan = {
	/** Supply per scholar now and after the mint, in submission units; undefined without a unit. */
	before: number | undefined;
	after: number | undefined;
	/** The receiving venue's runway in weeks now and after; undefined if it is not emptying. */
	runwayBefore: number | undefined;
	runwayAfter: number | undefined;
	/**
	 * A mint size that covers what the venue owes beyond its reserve, or brings supply per
	 * scholar up to the low end of the target, whichever is more; capped at the mint maximum.
	 * Zero when neither is needed. A shortfall is suggested even past the target, because the
	 * work it pays for is already done; `exceeds` warns about that separately.
	 */
	suggested: number;
	/** Whether this mint would take supply per scholar past the high end of the target. */
	exceeds: boolean;
};

export function mintPlan(
	health: CurrencyHealth,
	reserves: CurrencyReserve[],
	targets: Targets,
	amount: number,
	venue: string | undefined
): MintPlan {
	const reserve = reserves.find((r) => r.venue === venue);
	const before = supplyPerScholar(health);
	const after = supplyPerScholar(health, amount);

	const perUnit = health.unit !== null && health.active > 0 ? health.active * health.unit : 0;
	const toTarget = perUnit > 0 ? Math.ceil(targets.min * perUnit - health.supply) : 0;
	const shortfall = reserve ? reserve.owed - reserve.reserve : 0;
	// Work already done is owed whatever the supply, so the shortfall is covered even past
	// the target; reaching the target's low end never asks for more than that.
	const suggested = Math.max(0, Math.min(Math.max(toTarget, shortfall), MintMaximum));

	return {
		before,
		after,
		runwayBefore: reserve ? runwayWeeks(reserve) : undefined,
		runwayAfter: reserve ? runwayWeeks(reserve, amount) : undefined,
		suggested,
		exceeds: after !== undefined && after > targets.max
	};
}

/** One decimal, dropping a trailing ".0". */
export function oneDecimal(n: number): string {
	const fixed = n.toFixed(1);
	return fixed.endsWith('.0') ? fixed.slice(0, -2) : fixed;
}

function count(n: number, noun: string): string {
	return `${n.toLocaleString('en-US')} ${noun}${n === 1 ? '' : 's'}`;
}

/** An alert as an English sentence, for the digest email. The page words them from the locale. */
export function alertSentence(alert: CurrencyAlert): string {
	switch (alert.kind) {
		case 'scarce':
			return `Scholars hold ${oneDecimal(alert.perScholar)} submissions' worth each, below the target of ${oneDecimal(alert.min)}; people may not be able to submit.`;
		case 'abundant':
			return `Scholars hold ${oneDecimal(alert.perScholar)} submissions' worth each, above the target of ${oneDecimal(alert.max)}; people can publish without reviewing.`;
		case 'trending':
			return `At the last 90 days' rate, scholars will hold ${oneDecimal(alert.projected)} submissions' worth each in 90 days, above the target of ${oneDecimal(alert.max)}.`;
		case 'lockout':
			return `${count(alert.count, 'active scholar')} of ${alert.active.toLocaleString('en-US')} cannot afford a submission.`;
		case 'hoarding':
			return `The top tenth of scholars hold ${Math.round(alert.share * 100)}% of the tokens scholars hold.`;
		case 'underfunded':
			return `${alert.title} owes ${count(alert.owed, 'token')} for work in progress but its reserve holds ${alert.reserve.toLocaleString('en-US')}.`;
		case 'runway':
			return `${alert.title}'s reserve will run out in about ${count(Math.max(1, Math.round(alert.weeks)), 'week')} at its recent rate.`;
		case 'pendingMints':
			return `Proposed mints waiting for a minter: ${alert.count.toLocaleString('en-US')}, for ${count(alert.tokens, 'token')} in all.`;
	}
}

const Months = [
	'January',
	'February',
	'March',
	'April',
	'May',
	'June',
	'July',
	'August',
	'September',
	'October',
	'November',
	'December'
];

/** One month of flows as an English sentence, for the digest email. */
export function flowSentence(flow: CurrencyFlow): string {
	const month = Months[Number(flow.month.slice(5, 7)) - 1] ?? flow.month;
	if (flow.paid_out + flow.welcomed + flow.charged + flow.minted + flow.gifted === 0)
		return `In ${month}, no tokens moved.`;
	const parts = [
		`venues paid out ${count(flow.paid_out, 'token')}`,
		flow.welcomed > 0 ? `granted ${flow.welcomed.toLocaleString('en-US')} in welcomes` : '',
		`scholars paid ${flow.charged.toLocaleString('en-US')} in charges`,
		flow.minted > 0 ? `${flow.minted.toLocaleString('en-US')} were minted into reserves` : ''
	].filter((part) => part !== '');
	const last = parts.pop();
	return `In ${month}, ${parts.join(', ')}${parts.length > 0 ? ', and ' : ''}${last}.`;
}

/**
 * The six arguments of the CurrencyDigest template (see templates.ts), from one row of
 * public.currency_digest_candidates.
 */
export function digestArgs(
	candidate: {
		currency: string;
		name: string;
		target_min: number;
		target_max: number;
		health: CurrencyHealth;
		flows: CurrencyFlow[];
		reserves: CurrencyReserve[];
	},
	now?: Date
): string[] {
	const { health, reserves } = candidate;
	// The digest is sent on the 1st, so the newest month is the one just begun: leave it out and
	// report the months that have finished.
	const current = (now ?? new Date()).toISOString().slice(0, 7);
	const flows = candidate.flows.filter((flow) => flow.month.slice(0, 7) !== current).slice(-3);
	const targets = { min: Number(candidate.target_min), max: Number(candidate.target_max) };
	const held = heldPerScholar(health);
	const headline =
		held === undefined
			? health.active === 0
				? 'No scholars are active at its venues yet'
				: `${count(health.active, 'active scholar')}, and no venue charges for submissions yet`
			: `${oneDecimal(held)} submissions' worth per active scholar, against a target of ${oneDecimal(targets.min)}–${oneDecimal(targets.max)}`;
	const where = `${count(health.circulating, 'token')} held by scholars, ${health.reserve.toLocaleString('en-US')} in venue reserves`;
	const months = flows.map(flowSentence).join(' ');
	const alerts = currencyAlerts(health, reserves, targets).map(alertSentence).join(' ');
	return [candidate.name, candidate.currency, headline, where, months, alerts];
}

// ---- Guards for what the RPCs return as JSON --------------------------------------------

function isRecord(value: unknown): value is Record<string, unknown> {
	return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function hasNumbers(value: Record<string, unknown>, keys: readonly string[]): boolean {
	return keys.every((key) => typeof value[key] === 'number');
}

function isNumberOrNull(value: unknown): boolean {
	return value === null || typeof value === 'number';
}

export function isCurrencyHealth(value: unknown): value is CurrencyHealth {
	if (!isRecord(value)) return false;
	if (
		!hasNumbers(value, ['supply', 'reserve', 'circulating', 'circulating_90d', 'active', 'floor'])
	)
		return false;
	if (!isNumberOrNull(value.unit) || !isNumberOrNull(value.dormant)) return false;
	const distribution = value.distribution;
	if (distribution === null) return true;
	if (!isRecord(distribution)) return false;
	if (!isNumberOrNull(distribution.top10_share) || !isNumberOrNull(distribution.gini)) return false;
	return (
		distribution.buckets === null ||
		(isRecord(distribution.buckets) && hasNumbers(distribution.buckets, BucketKeys))
	);
}

export function isReciprocity(value: unknown): value is Reciprocity {
	return isRecord(value) && hasNumbers(value, ReciprocityKeys);
}

export function isCurrencyFlow(value: unknown): value is CurrencyFlow {
	return (
		isRecord(value) &&
		typeof value.month === 'string' &&
		hasNumbers(value, ['minted', 'welcomed', 'paid_out', 'charged', 'gifted', 'circulating_end'])
	);
}

export function isCurrencyReserve(value: unknown): value is CurrencyReserve {
	return (
		isRecord(value) &&
		typeof value.venue === 'string' &&
		typeof value.title === 'string' &&
		typeof value.path === 'string' &&
		hasNumbers(value, [
			'reserve',
			'owed',
			'paid_out_90d',
			'charged_90d',
			'pending_mints',
			'pending_mint_tokens'
		])
	);
}

// ---- Largest holders (#70) -----------------------------------------------------------

/** One row of public.currency_largest_holders. Timestamps are ISO strings. */
export type LargestHolder = {
	scholar: string;
	name: string;
	balance: number;
	last_activity: string | null;
	active: boolean;
	erased: boolean;
	requested_at: string | null;
};

/** Days a holder is left alone after being asked to give tokens back; request_token_return enforces it. */
export const ReturnRequestDays = 90;
/** Days without a transaction after which held tokens count as dormant, as in currency_health. */
export const DormantDays = 180;

const Day = 24 * 60 * 60 * 1000;

/** Whole days from an ISO timestamp to `now`, never negative: a page holds `now` from when it
 * rendered, and a request made since then is dated after it. */
export function daysSince(iso: string, now: Date): number {
	return Math.max(0, Math.floor((now.getTime() - new Date(iso).getTime()) / Day));
}

/** Whether a holder's tokens are dormant: they no longer volunteer here, or have not moved any in six months. */
export function isDormant(holder: LargestHolder, now: Date): boolean {
	return (
		!holder.active ||
		holder.last_activity === null ||
		daysSince(holder.last_activity, now) >= DormantDays
	);
}

/**
 * Whether a minter may ask this holder to give tokens back now, and if not, why: the same
 * rules request_token_return enforces, so the button can say why it is disabled.
 */
export function returnRequest(
	holder: LargestHolder,
	minter: string,
	now: Date
): { ok: true } | { ok: false; reason: 'self' | 'erased' | 'asked'; days?: number } {
	if (holder.scholar === minter) return { ok: false, reason: 'self' };
	if (holder.erased) return { ok: false, reason: 'erased' };
	if (holder.requested_at !== null) {
		const days = daysSince(holder.requested_at, now);
		if (days < ReturnRequestDays) return { ok: false, reason: 'asked', days };
	}
	return { ok: true };
}

export function isLargestHolder(value: unknown): value is LargestHolder {
	return (
		isRecord(value) &&
		typeof value.scholar === 'string' &&
		typeof value.name === 'string' &&
		typeof value.balance === 'number' &&
		(value.last_activity === null || typeof value.last_activity === 'string') &&
		typeof value.active === 'boolean' &&
		typeof value.erased === 'boolean' &&
		(value.requested_at === null || typeof value.requested_at === 'string')
	);
}
