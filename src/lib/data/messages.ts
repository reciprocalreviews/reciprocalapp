import type { PaperConversation } from '#data/types.js';
import type { LocaleText } from '#lib/locales/Locale.js';
import { reviewerName } from './reviewerLabels.js';

/** The longest a message can be. See public.paper_messages. */
export const LONGEST_MESSAGE = 20000;

type Named = Pick<PaperConversation, 'kind' | 'side' | 'role_name' | 'label_set' | 'label_item'>;

/** Whom a conversation is with, to the viewer. */
export function conversationName(l: LocaleText, conversation: Named): string {
	if (conversation.kind === 'editors') return l.page.messages.name.editors;
	if (conversation.side !== 'editor') return l.page.messages.name.withEditors;
	return conversation.kind === 'authors'
		? l.page.messages.name.authors
		: reviewerName(l, { ...conversation, role_name: conversation.role_name ?? '' });
}

/** Who can read a conversation, in words. */
export function conversationAudience(l: LocaleText, conversation: Named): string {
	const { author, authors, editors, reviewer, private: withReviewer } = l.page.messages.audience;
	if (conversation.kind === 'editors') return editors;
	if (conversation.kind === 'authors') return conversation.side === 'author' ? author : authors;
	return conversation.side === 'reviewer'
		? reviewer
		: withReviewer.replaceAll('{reviewer}', () => conversationName(l, conversation));
}
