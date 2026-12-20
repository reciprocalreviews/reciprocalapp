// The arithmetic of exchange rates (#34), shared by the app and the edge functions, and
// mirrored by public.convert_tokens in supabase/schemas/exchange_functions.sql. Pure: no
// database, no locale.

/** The most tokens one conversion may destroy, and the most it may create. Mirrors
 * convert_tokens (RR040) and the bound on a rate's amounts, so the form never offers a
 * conversion the database will refuse. */
export const ConversionMaximum = 100;

/** The largest amount on either side of a rate (exchanges_amounts_check). */
export const RateMaximum = 100;

/** `amount_from` tokens of one currency buy `amount_to` of another. */
export type Rate = { amount_from: number; amount_to: number };

/** What `bundles` bundles at a rate cost and yield. */
export function converted(rate: Rate, bundles: number): { give: number; get: number } {
	return { give: bundles * rate.amount_from, get: bundles * rate.amount_to };
}

/** How many whole bundles someone holding `balance` can convert at once: limited by what
 * they hold and by the 100-token bound on each side. */
export function maxBundles(rate: Rate, balance: number): number {
	return Math.max(
		0,
		Math.min(
			Math.floor(balance / rate.amount_from),
			Math.floor(ConversionMaximum / rate.amount_from),
			Math.floor(ConversionMaximum / rate.amount_to)
		)
	);
}

function gcd(a: number, b: number): number {
	return b === 0 ? a : gcd(b, a % b);
}

/** A rate in lowest terms: 6 for 4 is 3 for 2. */
export function reduced(rate: Rate): Rate {
	const d = gcd(rate.amount_from, rate.amount_to);
	return { amount_from: rate.amount_from / d, amount_to: rate.amount_to / d };
}

/** The rate at which one typical submission costs the same in both currencies: if a
 * submission costs `unitFrom` tokens in the first and `unitTo` in the second, then
 * `unitFrom` of the first should buy `unitTo` of the second. Null when either currency
 * has no venue that charges, or the result would not fit a rate's bounds. */
export function parityRate(unitFrom: number | null, unitTo: number | null): Rate | null {
	if (unitFrom === null || unitTo === null) return null;
	// A unit is a median, so it can be a half; doubling both keeps the ratio.
	const from = Math.round(unitFrom * 2);
	const to = Math.round(unitTo * 2);
	if (from < 1 || to < 1) return null;
	const rate = reduced({ amount_from: from, amount_to: to });
	return rate.amount_from <= RateMaximum && rate.amount_to <= RateMaximum ? rate : null;
}

/** Is this a rate the database will accept? */
export function isValidRate(rate: Rate): boolean {
	return [rate.amount_from, rate.amount_to].every(
		(n) => Number.isInteger(n) && n >= 1 && n <= RateMaximum
	);
}

/** The minters who have not yet approved a proposal: every current minter of either
 * currency who is not among its approvers. Mirrors public._settle_exchange. */
export function outstandingApprovers(approvers: string[], minters: string[]): string[] {
	return [...new Set(minters)].filter((m) => !approvers.includes(m));
}

// ---- Mergers (#35) ---------------------------------------------------------------

/** What `amount` tokens of a currency become when it is merged into another at `rate`:
 * rounded up, so nobody loses a token and no price falls to zero. Zero stays zero.
 * Mirrors public._rescale. */
export function rescale(amount: number, rate: Rate): number {
	return amount <= 0 ? amount : Math.ceil((amount * rate.amount_to) / rate.amount_from);
}

/** One of a venue's prices, before and after a merger. */
export type MergerPrice = {
	/** A submission type's cost, a role's pay for a type, or the welcome for new volunteers. */
	kind: 'cost' | 'pay' | 'welcome';
	/** The submission type for a cost, the role for pay, empty for the welcome. */
	label: string;
	/** The submission type a role is paid for. */
	type: string | null;
	before: number;
	after: number;
};

/** What public.merger_preview says a merger would do. */
export type MergerPreview = {
	/** Scholars holding the currency to be retired. */
	holders: number;
	supplyFrom: number;
	supplyTo: number;
	/** Tokens of the surviving currency created in its place. */
	created: number;
	/** Proposed transactions that would be re-priced. */
	openTransactions: number;
	/** Who would mint the surviving currency. */
	minters: string[];
	venues: { id: string; title: string; prices: MergerPrice[] }[];
};

function isRecord(value: unknown): value is Record<string, unknown> {
	return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function parsePrice(value: unknown): MergerPrice | null {
	if (!isRecord(value)) return null;
	const { kind, label, type, before, after } = value;
	if (kind !== 'cost' && kind !== 'pay' && kind !== 'welcome') return null;
	if (typeof label !== 'string' || typeof before !== 'number' || typeof after !== 'number')
		return null;
	return { kind, label, type: typeof type === 'string' ? type : null, before, after };
}

/** The preview as the database returns it, which is untyped JSON. Null if it is not the
 * shape this expects, so a change to the function shows as a failed preview and not as a
 * table of blanks. */
export function parseMergerPreview(value: unknown): MergerPreview | null {
	if (!isRecord(value)) return null;
	const { holders, supply_from, supply_to, created, open_transactions, minters, venues } = value;
	if (
		typeof holders !== 'number' ||
		typeof supply_from !== 'number' ||
		typeof supply_to !== 'number' ||
		typeof created !== 'number' ||
		typeof open_transactions !== 'number' ||
		!Array.isArray(minters) ||
		!Array.isArray(venues)
	)
		return null;
	const parsedVenues: MergerPreview['venues'] = [];
	for (const venue of venues) {
		if (!isRecord(venue) || typeof venue.id !== 'string' || typeof venue.title !== 'string')
			return null;
		if (!Array.isArray(venue.prices)) return null;
		const prices: MergerPrice[] = [];
		for (const raw of venue.prices) {
			const price = parsePrice(raw);
			if (price === null) return null;
			prices.push(price);
		}
		parsedVenues.push({ id: venue.id, title: venue.title, prices });
	}
	return {
		holders,
		supplyFrom: supply_from,
		supplyTo: supply_to,
		created,
		openTransactions: open_transactions,
		minters: minters.filter((m) => typeof m === 'string'),
		venues: parsedVenues
	};
}
