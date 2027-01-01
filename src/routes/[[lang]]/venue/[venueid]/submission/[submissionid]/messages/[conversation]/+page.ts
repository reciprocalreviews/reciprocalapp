import { isUUID } from '#lib/validation.js';
import type { PageLoad } from './$types.js';

export const load: PageLoad = async ({ parent, params, depends }) => {
	// The page asks for this again every minute, without everything around it.
	depends('paper:messages');
	const { db, venue, scholar } = await parent();
	const none = {
		venue,
		submission: null,
		conversation: null,
		messages: [],
		revisions: [],
		reviews: [],
		myReviews: []
	};
	if (
		scholar === null ||
		venue === null ||
		!isUUID(params.submissionid) ||
		!isUUID(params.conversation)
	)
		return none;

	const [{ data: submission }, { data: conversations }, { data: messages }] = await Promise.all([
		// Null for someone no longer on the paper who can still write about their withheld review.
		db.getSubmission(params.submissionid),
		db.getConversations(params.submissionid),
		db.getMessages(params.conversation)
	]);

	// Null for a conversation that doesn't exist and for one the viewer isn't in: the database
	// doesn't say which, and neither does the page.
	const conversation = conversations?.find(({ id }) => id === params.conversation) ?? null;
	if (conversation === null) return none;

	// What a discussion is about, to read alongside.
	const [{ data: revisions }, { data: reviews }, { data: myReviews }] =
		conversation.kind === 'reviewers'
			? await Promise.all([
					db.getReviewRevisions(conversation.id),
					db.getPaperReviews(params.submissionid),
					db.getMyReviews(params.submissionid)
				])
			: [{ data: null }, { data: null }, { data: null }];
	return {
		venue,
		submission,
		conversation,
		messages: messages ?? [],
		revisions: revisions ?? [],
		reviews: reviews ?? [],
		myReviews: myReviews ?? []
	};
};
