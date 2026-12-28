import type { PageLoad } from './$types';

// Only reads what the invitation says: mail scanners open links, so answering takes a button.
export const load: PageLoad = async ({ parent, params }) => {
	const { db, scholar } = await parent();
	const { data } = scholar === null ? { data: null } : await db.getReviewInvitation(params.key);
	return { key: params.key, invitation: data, scholar };
};
