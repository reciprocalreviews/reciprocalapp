import { describe, expect, test } from 'vitest';
import {
	alertSentence,
	clampTargets,
	isCurrencyHealth,
	currencyAlerts,
	digestArgs,
	flowSentence,
	heldPerScholar,
	isDormant,
	isLargestHolder,
	returnRequest,
	type LargestHolder,
	lockedOut,
	MintMaximum,
	mintPlan,
	projectedPerScholar,
	runwayWeeks,
	supplyPerScholar,
	type CurrencyHealth,
	type CurrencyReserve,
	type Distribution
} from './currencyHealth';

const spread: Distribution = {
	buckets: { zero: 1, under_one: 1, one_to_two: 8, two_to_five: 10, five_plus: 0 },
	top10_share: 0.2,
	gini: 0.2
};

/** Twenty active scholars, a unit of 10, scholars holding 400 (2 each), reserves 100. */
const healthy: CurrencyHealth = {
	supply: 500,
	reserve: 100,
	circulating: 400,
	circulating_90d: 400,
	dormant: 0,
	active: 20,
	floor: 10,
	unit: 10,
	distribution: spread
};

const tok: CurrencyReserve = {
	venue: 'v',
	title: 'ToK',
	path: 'tok',
	reserve: 100,
	owed: 10,
	paid_out_90d: 130,
	charged_90d: 0,
	pending_mints: 0,
	pending_mint_tokens: 0
};

const targets = { min: 1, max: 3 };

describe('per-scholar figures', () => {
	test('are in submission units', () => {
		expect(heldPerScholar(healthy)).toBe(2);
		expect(supplyPerScholar(healthy)).toBe(2.5);
		expect(supplyPerScholar(healthy, 100)).toBe(3);
	});

	test('are unknown without a unit or without scholars', () => {
		expect(heldPerScholar({ ...healthy, unit: null })).toBeUndefined();
		expect(supplyPerScholar({ ...healthy, active: 0 })).toBeUndefined();
	});

	test('project the last 90 days forward', () => {
		expect(projectedPerScholar({ ...healthy, circulating_90d: 300 })).toBe(2.5);
		expect(projectedPerScholar({ ...healthy, circulating: 100, circulating_90d: 400 })).toBe(0);
	});

	test('count lockout only when the breakdown is shown', () => {
		expect(lockedOut(healthy)).toBe(2);
		expect(lockedOut({ ...healthy, distribution: null })).toBeUndefined();
	});
});

describe('runwayWeeks', () => {
	test('divides the reserve by its weekly net outflow', () => {
		expect(runwayWeeks(tok)).toBeCloseTo(100 / (130 / (90 / 7)));
	});

	test('is undefined for a reserve that is not emptying', () => {
		expect(runwayWeeks({ ...tok, charged_90d: 130 })).toBeUndefined();
		expect(runwayWeeks({ ...tok, paid_out_90d: 0 })).toBeUndefined();
	});

	test('counts a mint', () => {
		expect(runwayWeeks(tok, 100)).toBeCloseTo(2 * (runwayWeeks(tok) ?? 0));
	});
});

describe('currencyAlerts', () => {
	const kinds = (health: CurrencyHealth, reserves = [tok]) =>
		currencyAlerts(health, reserves, targets).map((a) => a.kind);

	test('says nothing about a healthy currency', () => {
		expect(kinds(healthy)).toEqual([]);
	});

	test('flags scarcity and abundance against the target', () => {
		expect(kinds({ ...healthy, circulating: 100, circulating_90d: 100 })).toContain('scarce');
		expect(kinds({ ...healthy, circulating: 800, circulating_90d: 800 })).toContain('abundant');
	});

	test('flags a trend toward abundance only while within the target', () => {
		expect(kinds({ ...healthy, circulating_90d: 100 })).toEqual(['trending']);
		expect(kinds({ ...healthy, circulating: 800, circulating_90d: 100 })).not.toContain('trending');
	});

	test('flags lockout at a quarter of active scholars', () => {
		const buckets = { zero: 3, under_one: 2, one_to_two: 5, two_to_five: 10, five_plus: 0 };
		expect(kinds({ ...healthy, distribution: { ...spread, buckets } })).toContain('lockout');
		const fewer = { ...buckets, under_one: 1, one_to_two: 6 };
		expect(kinds({ ...healthy, distribution: { ...spread, buckets: fewer } })).not.toContain(
			'lockout'
		);
	});

	test('flags hoarding at half', () => {
		expect(kinds({ ...healthy, distribution: { ...spread, top10_share: 0.5 } })).toContain(
			'hoarding'
		);
	});

	test('says nothing about the spread below the privacy floor', () => {
		expect(kinds({ ...healthy, distribution: null })).toEqual([]);
	});

	test('puts an underfunded reserve first, and does not also warn about its runway', () => {
		const short = { ...tok, owed: 200, paid_out_90d: 1000 };
		expect(kinds(healthy, [short])).toEqual(['underfunded']);
	});

	test('warns about a reserve emptying within four weeks', () => {
		expect(kinds(healthy, [{ ...tok, paid_out_90d: 400 }])).toEqual(['runway']);
	});

	test('totals pending mints across venues', () => {
		const alerts = currencyAlerts(
			healthy,
			[
				{ ...tok, pending_mints: 1, pending_mint_tokens: 7 },
				{ ...tok, venue: 'w', pending_mints: 2, pending_mint_tokens: 5 }
			],
			targets
		);
		expect(alerts).toEqual([{ kind: 'pendingMints', tone: 'attention', count: 3, tokens: 12 }]);
	});
});

describe('mintPlan', () => {
	test('projects supply per scholar and the venue runway', () => {
		const plan = mintPlan(healthy, [tok], targets, 20, 'v');
		expect(plan.before).toBe(2.5);
		expect(plan.after).toBe(2.6);
		expect(plan.runwayAfter).toBeGreaterThan(plan.runwayBefore ?? Infinity);
		expect(plan.exceeds).toBe(false);
	});

	test('suggests nothing when supply is within the target and the venue can pay', () => {
		expect(mintPlan(healthy, [tok], targets, 1, 'v').suggested).toBe(0);
	});

	test('suggests covering what a venue owes beyond its reserve', () => {
		const plan = mintPlan(healthy, [{ ...tok, reserve: 5, owed: 12 }], targets, 1, 'v');
		expect(plan.suggested).toBe(7);
	});

	test('suggests reaching the low end of the target, capped at the mint maximum', () => {
		const scarce = { ...healthy, supply: 150 };
		expect(mintPlan(scarce, [tok], targets, 1, 'v').suggested).toBe(MintMaximum);
		const nearly = { ...healthy, supply: 195 };
		expect(mintPlan(nearly, [tok], targets, 1, 'v').suggested).toBe(5);
	});

	test('covers what a venue owes even past the high end, and warns', () => {
		const full = { ...healthy, supply: 598 };
		const plan = mintPlan(full, [{ ...tok, reserve: 0, owed: 10 }], targets, 10, 'v');
		expect(plan.suggested).toBe(10);
		expect(plan.exceeds).toBe(true);
	});

	test('suggests nothing past the high end when nothing is owed', () => {
		expect(mintPlan({ ...healthy, supply: 700 }, [tok], targets, 1, 'v').suggested).toBe(0);
	});
});

describe('digest wording', () => {
	test('words each alert', () => {
		for (const alert of currencyAlerts(
			{
				...healthy,
				circulating: 100,
				circulating_90d: 100,
				distribution: {
					buckets: { zero: 10, under_one: 5, one_to_two: 5, two_to_five: 0, five_plus: 0 },
					top10_share: 0.6,
					gini: 0.5
				}
			},
			[{ ...tok, owed: 200, pending_mints: 1, pending_mint_tokens: 3 }],
			targets
		))
			expect(alertSentence(alert)).toMatch(/\.$/);
	});

	test('words a month of flows, leaving out what did not happen', () => {
		expect(
			flowSentence({
				month: '2026-10-01',
				minted: 0,
				welcomed: 0,
				paid_out: 40,
				charged: 25,
				gifted: 0,
				converted_in: 0,
				converted_out: 0,
				circulating_end: 0
			})
		).toBe('In October, venues paid out 40 tokens, and scholars paid 25 in charges.');
		expect(
			flowSentence({
				month: '2026-11-01',
				minted: 100,
				welcomed: 10,
				paid_out: 1,
				charged: 0,
				gifted: 0,
				converted_in: 0,
				converted_out: 0,
				circulating_end: 0
			})
		).toBe(
			'In November, venues paid out 1 token, granted 10 in welcomes, scholars paid 0 in charges, and 100 were minted into reserves.'
		);
	});

	test('says so when nothing moved in a month', () => {
		expect(
			flowSentence({
				month: '2026-09-01',
				minted: 0,
				welcomed: 0,
				paid_out: 0,
				charged: 0,
				gifted: 0,
				converted_in: 0,
				converted_out: 0,
				circulating_end: 5
			})
		).toBe('In September, no tokens moved.');
	});

	test('builds the six template arguments, leaving the last blank when nothing is wrong', () => {
		const args = digestArgs({
			currency: 'c',
			name: 'ToK tokens',
			target_min: 1,
			target_max: 3,
			health: healthy,
			flows: [],
			reserves: [tok]
		});
		expect(args).toEqual([
			'ToK tokens',
			'c',
			"2 submissions' worth per active scholar, against a target of 1–3",
			'400 tokens held by scholars, 100 in venue reserves',
			'',
			''
		]);
	});
});

describe('largest holders', () => {
	const now = new Date('2026-11-29T12:00:00Z');
	const holder: LargestHolder = {
		scholar: 'h',
		name: 'Ada Moss',
		balance: 300,
		last_activity: '2026-11-01T00:00:00Z',
		active: true,
		erased: false,
		requested_at: null
	};

	test('a recent, active holder is not dormant', () => {
		expect(isDormant(holder, now)).toBe(false);
	});

	test('a holder who stopped volunteering, or has not moved tokens in six months, is', () => {
		expect(isDormant({ ...holder, active: false }, now)).toBe(true);
		expect(isDormant({ ...holder, last_activity: '2026-05-01T00:00:00Z' }, now)).toBe(true);
		expect(isDormant({ ...holder, last_activity: null }, now)).toBe(true);
	});

	test('a minter may ask anyone else, unless they were erased or asked within 90 days', () => {
		expect(returnRequest(holder, 'm', now)).toEqual({ ok: true });
		expect(returnRequest(holder, 'h', now)).toEqual({ ok: false, reason: 'self' });
		expect(returnRequest({ ...holder, erased: true }, 'm', now)).toEqual({
			ok: false,
			reason: 'erased'
		});
		expect(returnRequest({ ...holder, requested_at: '2026-11-17T12:00:00Z' }, 'm', now)).toEqual({
			ok: false,
			reason: 'asked',
			days: 12
		});
		expect(returnRequest({ ...holder, requested_at: '2026-08-01T00:00:00Z' }, 'm', now)).toEqual({
			ok: true
		});
	});

	test('a request made after the page rendered counts as today', () => {
		expect(returnRequest({ ...holder, requested_at: '2026-11-29T12:05:00Z' }, 'm', now)).toEqual({
			ok: false,
			reason: 'asked',
			days: 0
		});
	});

	test('the guard accepts what the RPC returns', () => {
		expect(isLargestHolder(holder)).toBe(true);
		expect(isLargestHolder({ ...holder, balance: '300' })).toBe(false);
	});
});

describe('clampTargets', () => {
	test('moves the other end along when one is dragged past it', () => {
		expect(clampTargets('min', 3, { min: 1, max: 3 })).toEqual({ min: 3, max: 4 });
		expect(clampTargets('max', 2, { min: 2, max: 4 })).toEqual({ min: 1, max: 2 });
	});

	test('keeps a gap at the ends of the range', () => {
		expect(clampTargets('min', 5, { min: 1, max: 3 })).toEqual({ min: 4, max: 5 });
		expect(clampTargets('max', 1, { min: 1, max: 3 })).toEqual({ min: 1, max: 2 });
	});

	test('leaves the other end alone when there is room', () => {
		expect(clampTargets('min', 2, { min: 1, max: 4 })).toEqual({ min: 2, max: 4 });
	});
});

describe('the digest months', () => {
	const month = (m: string) => ({
		month: m,
		minted: 0,
		welcomed: 0,
		paid_out: 1,
		charged: 0,
		gifted: 0,
		converted_in: 0,
		converted_out: 0,
		circulating_end: 0
	});

	test('leave out the month just begun and keep the three that finished', () => {
		const args = digestArgs(
			{
				currency: 'c',
				name: 'ToK tokens',
				target_min: 1,
				target_max: 3,
				health: healthy,
				flows: [month('2026-09-01'), month('2026-10-01'), month('2026-11-01'), month('2026-12-01')],
				reserves: [tok]
			},
			new Date('2026-12-01T13:00:00Z')
		);
		expect(args[4]).toMatch(/^In September.*In October.*In November[^D]*$/);
	});
});

describe('isCurrencyHealth', () => {
	test('accepts a dormant count withheld below the floor', () => {
		expect(isCurrencyHealth({ ...healthy, dormant: null, distribution: null })).toBe(true);
	});

	test('requires the floor', () => {
		const { floor: _floor, ...without } = healthy;
		expect(isCurrencyHealth(without)).toBe(false);
	});
});
