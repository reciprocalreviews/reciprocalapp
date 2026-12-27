import type { PageLoad } from './$types';

// Only reads what the link says: mail scanners open links, so answering takes a button.
export const load: PageLoad = async ({ parent, params }) => {
	const { db, scholar } = await parent();
	const { data } = await db.getAuthorshipInvitation(params.token);
	return { token: params.token, invitation: data, scholar };
};
