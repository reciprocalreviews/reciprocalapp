import { NO_VENUE_ID } from '#lib/data/venuePath.js';
import { converted, maxBundles } from '#lib/data/exchange.js';
import type { PageLoad } from './$types.js';

export const load: PageLoad = async ({ parent, params }) => {
	const { db, venue, scholar } = await parent();

	// The URL segment may be the venue's web address, so the id comes from the venue the
	// layout resolved, never from the param — every query below is keyed on a uuid column.
	const venueid = venue?.id ?? NO_VENUE_ID;

	// Find all of the submissions types for the venue.
	const { data: submissionTypes } = await db.getVenueSubmissionTypes(venueid);

	// Find the submissions in this venue the authenticated scholar authored, so
	// they can link a new submission to an on-platform predecessor (#124).
	const { data: priorSubmissions } = scholar?.id
		? await db.getMyPriorSubmissions(venueid)
		: { data: [] };

	// Where papers are reviewed here, this page starts one instead, or picks one back up.
	const { data: drafts } =
		venue?.hosts_reviews && scholar ? await db.getMySubmissionDrafts(venueid) : { data: [] };

	// What the submitter could convert into this venue's currency (#34): each other
	// currency they hold enough of, with an active rate into this one. Their own balances
	// only: a co-author's are private (#109), so the form can offer this to nobody else.
	const conversions: { currency: string; name: string; held: number; gets: number }[] = [];
	let currencyName = '';
	if (venue && !venue.payment_free && scholar?.id) {
		const [{ data: rates }, { data: balances }] = await Promise.all([
			db.getActiveExchanges(),
			db.getScholarBalances(scholar.id)
		]);
		const usable = (rates ?? []).filter(
			(rate) =>
				rate.currency_to === venue.currency &&
				maxBundles(rate, balances[rate.currency_from] ?? 0) > 0
		);
		if (usable.length > 0) {
			const { data: named } = await db.getCurrenciesByIDs([
				venue.currency,
				...usable.map((rate) => rate.currency_from)
			]);
			const name = (id: string) => named?.find((c) => c.id === id)?.name ?? '';
			currencyName = name(venue.currency);
			for (const rate of usable) {
				const held = balances[rate.currency_from] ?? 0;
				conversions.push({
					currency: rate.currency_from,
					name: name(rate.currency_from),
					held,
					gets: converted(rate, maxBundles(rate, held)).get
				});
			}
		}
	}

	return {
		venue,
		submissionTypes,
		drafts,
		conversions,
		currencyName,
		priorSubmissions: priorSubmissions ?? [],
		// The submitter's own ORCID, so the form can list them as an author
		// rather than making them type an identifier they may not have memorized.
		scholarORCID: scholar?.orcid ?? null
	};
};
