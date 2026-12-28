import type { DeskRejectRefund } from '#data/types.js';
import type { RejectionShare } from './CRUD.js';

/** What a venue can return to the authors of a paper it rejects without review. */
export const DESK_REJECT_REFUNDS = [
	'partial',
	'full',
	'none'
] as const satisfies DeskRejectRefund[];

/** What an author gets back of what they paid. A partial refund's shares are the database's
 * (public._kept_shares), so that what an editor is shown is what happens. */
export function returnedTo(share: RejectionShare, refund: DeskRejectRefund): number {
	const paid = share.amount ?? 0;
	return refund === 'full' ? paid : refund === 'none' ? 0 : paid - (share.kept ?? 0);
}
