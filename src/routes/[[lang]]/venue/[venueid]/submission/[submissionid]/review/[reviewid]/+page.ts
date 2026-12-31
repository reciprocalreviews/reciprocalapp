import { isUUID } from '#lib/validation.js';
import type { PageLoad } from './$types.js';

export const load: PageLoad = async ({ parent, params }) => {
	const { db, venue, scholar } = await parent();
	const none = {
		venue,
		submission: null,
		review: null,
		submitted: null,
		due: null,
		conversation: null
	};
	if (scholar === null || !isUUID(params.submissionid)) return none;

	const [
		{ data: submission },
		{ data: mine },
		{ data: reviews },
		{ data: assignments },
		{ data: conversations }
	] = await Promise.all([
		// Null once they are no longer on the paper, though what they wrote is still theirs.
		db.getSubmission(params.submissionid),
		db.getMyReviews(params.submissionid),
		db.getPaperReviews(params.submissionid),
		db.getSubmissionAssignments(params.submissionid),
		db.getConversations(params.submissionid)
	]);

	// Null for a review that is gone and for one that is somebody else's: the database doesn't say
	// which, and neither does the page.
	const review = mine?.find(({ id }) => id === params.reviewid) ?? null;
	if (review === null || venue === null) return none;

	return {
		venue,
		submission,
		review,
		/** What they last submitted, which may not be what they have written since */
		submitted: reviews?.find(({ id }) => id === review.id) ?? null,
		due: assignments?.find(({ id }) => id === review.assignment)?.due_at ?? null,
		/** Theirs with the editors, which outlasts being on the paper if the review was withheld */
		conversation: conversations?.find(({ side }) => side === 'reviewer')?.id ?? null
	};
};
