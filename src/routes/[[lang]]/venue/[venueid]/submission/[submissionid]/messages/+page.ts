import { isUUID } from '#lib/validation.js';
import type { PageLoad } from './$types.js';

/** Every conversation the viewer is in, for someone sent here from a task, or whose review was
 * withheld and who can no longer open the paper itself. */
export const load: PageLoad = async ({ parent, params }) => {
	const { db, venue, scholar } = await parent();
	const none = { venue, submission: null, conversations: [] };
	if (scholar === null || venue === null || !isUUID(params.submissionid)) return none;
	const [{ data: submission }, { data: conversations }] = await Promise.all([
		db.getSubmission(params.submissionid),
		db.getConversations(params.submissionid)
	]);
	return { venue, submission, conversations: conversations ?? [] };
};
