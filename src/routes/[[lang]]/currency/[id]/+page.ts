import type { PageLoad } from './$types';

export const load: PageLoad = async ({ parent, params }) => {
	const { db, scholar } = await parent();

	// Health is for signed-in scholars: the aggregates are as public as venue reserves, which
	// any signed-in scholar can read, and no more. Skipping the reads for a visitor keeps
	// them from posting a load error for something they were never going to be shown.
	const signedIn = scholar !== null && scholar !== undefined;

	// Total supply and holder counts, aggregated in the database. This used to
	// fetch every token row in the currency and derive all three here — `.length`
	// for the supply and two `Set`s for the holders — which PostgREST silently
	// truncated at `max_rows`. A currency serving a real community reported a
	// supply of exactly 1000, with holder counts drawn from an arbitrary thousand
	// of its tokens.
	const [currency, exchanges, currencies, venues, counts, health, flows, reserves, reciprocity] =
		await Promise.all([
			db.getCurrency(params.id),
			// Rates are as public as the supply; the names are for the other side of each.
			db.getCurrencyExchanges(params.id),
			db.getCurrencies(),
			db.getCurrencyVenues(params.id),
			db.getCurrencyHolderCounts(params.id),
			signedIn ? db.getCurrencyHealth(params.id) : undefined,
			signedIn ? db.getCurrencyFlows(params.id) : undefined,
			signedIn ? db.getCurrencyReserves(params.id) : undefined,
			signedIn ? db.getCurrencyReciprocity(params.id) : undefined
		]);

	// The largest holders are for the currency's minters alone, and the RPC refuses anyone
	// else, so it is only asked on a minter's behalf.
	const isMinter = signedIn && currency.data !== null && currency.data.minters.includes(scholar.id);
	const holders = isMinter ? await db.getCurrencyLargestHolders(params.id) : undefined;

	return {
		currency: currency.data,
		exchanges: exchanges.data ?? [],
		currencies: currencies.data ?? [],
		venues: venues.data,
		count: counts.data?.supply ?? null,
		scholarCount: counts.data?.scholars ?? null,
		venueCount: counts.data?.venues ?? null,
		health: health?.data ?? null,
		flows: flows?.data ?? null,
		reserves: reserves?.data ?? null,
		reciprocity: reciprocity?.data ?? null,
		holders: holders?.data ?? null,
		signedIn
	};
};
