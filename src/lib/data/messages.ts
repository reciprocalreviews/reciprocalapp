import type {
	DiscussionOpening,
	PaperConversation,
	PaperMessage,
	ReviewRevision
} from '#data/types.js';
import type { LocaleText } from '#lib/locales/Locale.js';
import { reviewerName } from './reviewerLabels.js';

/** The longest a message can be. See public.paper_messages. */
export const LONGEST_MESSAGE = 20000;

/** When a venue's reviewers can talk to each other. See public.discussion_opening. */
export const DISCUSSION_OPENINGS = [
	'submitted',
	'complete',
	'editor',
	'never'
] as const satisfies DiscussionOpening[];

type Named = Pick<
	PaperConversation,
	'kind' | 'side' | 'role_name' | 'label_set' | 'label_item' | 'named'
>;

/** Whom a conversation is with, to the viewer. */
export function conversationName(l: LocaleText, conversation: Named): string {
	if (conversation.kind === 'editors') return l.page.messages.name.editors;
	if (conversation.kind === 'reviewers') return l.page.messages.name.reviewers;
	if (conversation.side !== 'editor') return l.page.messages.name.withEditors;
	return conversation.kind === 'authors'
		? l.page.messages.name.authors
		: reviewerName(l, { ...conversation, role_name: conversation.role_name ?? '' });
}

/** Who can read a conversation, in words. */
export function conversationAudience(l: LocaleText, conversation: Named): string {
	const {
		author,
		authors,
		editors,
		reviewer,
		private: withReviewer,
		discussion,
		discussionNamed,
		discussionEditors
	} = l.page.messages.audience;
	if (conversation.kind === 'editors') return editors;
	if (conversation.kind === 'authors') return conversation.side === 'author' ? author : authors;
	if (conversation.kind === 'reviewers') {
		if (conversation.side === 'editor') return discussionEditors;
		const me = reviewerName(l, { ...conversation, role_name: conversation.role_name ?? '' });
		return (conversation.named ? discussionNamed : discussion).replaceAll('{reviewer}', () => me);
	}
	return conversation.side === 'reviewer'
		? reviewer
		: withReviewer.replaceAll('{reviewer}', () => conversationName(l, conversation));
}

/** What was said and the reviews that were revised meanwhile, oldest first. */
export function withRevisions<M extends Pick<PaperMessage, 'created_at'>>(
	messages: M[],
	revisions: ReviewRevision[]
): ({ message: M; revision?: undefined } | { revision: ReviewRevision; message?: undefined })[] {
	return [
		...messages.map((message) => ({ message, at: Date.parse(message.created_at) })),
		...revisions.map((revision) => ({ revision, at: Date.parse(revision.submitted_at) }))
	].sort((a, b) => a.at - b.at);
}
