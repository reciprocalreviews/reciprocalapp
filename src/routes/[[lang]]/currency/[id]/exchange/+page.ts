import type { PageLoad } from './$types';

export const load: PageLoad = async ({ parent, params }) => {
	const { db, scholar } = await parent();

	const signedIn = scholar !== null && scholar !== undefined;

	// Rates and proposals are public, as a currency's supply is. What was converted at each,
	// the viewer's own balances, and the health figures the rate planner reads are for
	// signed-in scholars, and skipped for a visitor so they post no load error for
	// something they were never going to be shown.
	const [currency, exchanges, currencies, volumes, balances, health] = await Promise.all([
		db.getCurrency(params.id),
		db.getCurrencyExchanges(params.id),
		db.getCurrencies(),
		signedIn ? db.getExchangeVolumes(params.id) : undefined,
		signedIn ? db.getScholarBalances(scholar.id) : undefined,
		signedIn ? db.getCurrencyHealth(params.id) : undefined
	]);

	return {
		currency: currency.data,
		exchanges: exchanges.data,
		currencies: currencies.data,
		volumes: volumes?.data ?? {},
		balances: balances?.data ?? {},
		health: health?.data ?? null,
		signedIn
	};
};
