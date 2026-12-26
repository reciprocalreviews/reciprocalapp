import { NO_VENUE_ID } from '#lib/data/venuePath.js';
import { isUUID } from '#lib/validation.js';
import type { PageLoad } from './$types.js';

export const load: PageLoad = async ({ parent, params }) => {
	const { db, venue, scholar } = await parent();
	const venueid = venue?.id ?? NO_VENUE_ID;

	// Null for a draft that is gone and for one that is somebody else's: the database doesn't
	// say which, and neither does the page.
	const { data: found } =
		scholar && isUUID(params.draftid)
			? await db.getSubmissionDraft(params.draftid)
			: { data: null };
	const draft = found?.venue === venueid ? found : null;
	if (draft === null)
		return { venue, draft, submissionTypes: [], priorSubmissions: [], questions: [] };

	const [{ data: submissionTypes }, { data: priorSubmissions }, { data: questions }] =
		await Promise.all([
			db.getVenueSubmissionTypes(venueid),
			db.getMyPriorSubmissions(venueid),
			db.getVenueSubmissionQuestions(venueid)
		]);

	return {
		venue,
		draft,
		submissionTypes: submissionTypes ?? [],
		priorSubmissions: priorSubmissions ?? [],
		questions: questions ?? []
	};
};
