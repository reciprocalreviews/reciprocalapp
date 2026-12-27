import type { ScholarID, VenueRow } from '#data/types.js';
import type CRUD from './CRUD.js';
import { converted, maxBundles } from './exchange.js';

/** Another currency the submitter holds that converts into the venue's (#34), with how many of
 * the venue's tokens it would become. */
export type Conversion = { currency: string; name: string; held: number; gets: number };

export type SubmitterFunds = {
	/** How many of the venue's tokens the submitter has. */
	balance: number;
	conversions: Conversion[];
	/** The venue's currency's name, for offering those. */
	currencyName: string;
};

/** What the submitter could pay a venue with. Their own balances only: a co-author's are
 * private (#109), so a form can say this about nobody else. */
export async function submitterFunds(
	db: CRUD,
	venue: Pick<VenueRow, 'currency'>,
	submitter: ScholarID
): Promise<SubmitterFunds> {
	const [{ data: rates }, { data: balances }] = await Promise.all([
		db.getActiveExchanges(),
		db.getScholarBalances(submitter)
	]);
	const balance = balances[venue.currency] ?? 0;
	const usable = (rates ?? []).filter(
		(rate) =>
			rate.currency_to === venue.currency && maxBundles(rate, balances[rate.currency_from] ?? 0) > 0
	);
	if (usable.length === 0) return { balance, conversions: [], currencyName: '' };

	const { data: named } = await db.getCurrenciesByIDs([
		venue.currency,
		...usable.map((rate) => rate.currency_from)
	]);
	const name = (id: string) => named?.find((c) => c.id === id)?.name ?? '';
	return {
		balance,
		currencyName: name(venue.currency),
		conversions: usable.map((rate) => {
			const held = balances[rate.currency_from] ?? 0;
			return {
				currency: rate.currency_from,
				name: name(rate.currency_from),
				held,
				gets: converted(rate, maxBundles(rate, held)).get
			};
		})
	};
}
