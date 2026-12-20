import type { PageLoad } from './$types';

export const load: PageLoad = async ({ parent }) => {
	const { db } = await parent();

	const [currencies, venues, rates] = await Promise.all([
		db.getCurrencies(),
		db.getVenues(),
		db.getActiveExchanges()
	]);

	// Supply and holders are aggregated in the database, one call per currency. There are
	// as many currencies as there are communities, so a handful, and a merged currency
	// holds nothing and is not asked about.
	const live = currencies.data?.filter((c) => c.merged_into === null) ?? [];
	const counts = await Promise.all(live.map((c) => db.getCurrencyHolderCounts(c.id)));

	return {
		currencies: currencies.data,
		venues: venues.data ?? [],
		rates: rates.data ?? [],
		counts: Object.fromEntries(live.map((c, index) => [c.id, counts[index].data]))
	};
};
