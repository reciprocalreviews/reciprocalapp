import { isEmailedKey } from '#lib/data/invitation.js';
import type { PageLoad } from './$types';

// Only reads what the invitation says: mail scanners open links, so answering takes a button.
export const load: PageLoad = async ({ parent, params }) => {
	const { db, scholar } = await parent();
	const emailed = isEmailedKey(params.key);
	const { data } = emailed
		? await db.getEmailedInvitation(params.key)
		: scholar === null
			? { data: null }
			: await db.getReviewInvitation(params.key);
	return { key: params.key, emailed, invitation: data, scholar };
};
