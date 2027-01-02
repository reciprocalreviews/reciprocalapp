import { isUUID } from '#lib/validation.js';
import type { PageLoad } from './$types.js';

export const load: PageLoad = async ({ parent, params }) => {
	const { db, venue, scholar } = await parent();
	const none = {
		venue,
		submission: null,
		written: null,
		recommendations: [],
		released: [],
		decisions: [],
		types: [],
		mail: null,
		reviews: [],
		assignments: [],
		roles: []
	};
	if (scholar === null || venue === null || !isUUID(params.submissionid)) return none;

	const [
		{ data: submission },
		{ data: written },
		{ data: recommendations },
		{ data: released },
		{ data: decisions },
		{ data: types },
		{ data: mail },
		{ data: reviews },
		{ data: assignments },
		{ data: roles }
	] = await Promise.all([
		db.getSubmission(params.submissionid),
		db.getMyDecision(params.submissionid),
		db.getRecommendations(params.submissionid),
		db.getPaperDecisions(params.submissionid),
		db.getVenueDecisions(venue.id),
		db.getVenueSubmissionTypes(venue.id),
		db.getPaperMail(params.submissionid),
		db.getPaperReviews(params.submissionid),
		db.getSubmissionAssignments(params.submissionid),
		db.getVenueRoles(venue.id)
	]);

	// Null for a paper that isn't there and for one they have no part in deciding, without saying
	// which.
	if (submission === null || written === null) return none;

	return {
		venue,
		submission,
		written,
		recommendations: recommendations ?? [],
		released: released ?? [],
		decisions: decisions ?? [],
		types: types ?? [],
		mail,
		reviews: reviews ?? [],
		assignments: assignments ?? [],
		roles: roles ?? []
	};
};
