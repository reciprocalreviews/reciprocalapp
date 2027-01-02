/**
 * The steps of the venue settings page, which shows one at a time.
 *
 * Each step is addressed by the URL's hash, so it can be linked, bookmarked and returned to.
 * The rules live here rather than in the page so a unit test can reach them.
 */

/** In display order. `anchor` is the id of the step's heading, and so its hash. Roles comes
 * before tokens because the token planner has nothing to plan until roles exist. */
export const SETUP_STEPS = [
	{ id: 'name', anchor: 'web-address' },
	{ id: 'plan', anchor: 'policies' },
	{ id: 'roles', anchor: 'roles' },
	{ id: 'tokens', anchor: 'compensation' },
	{ id: 'reviewing', anchor: 'reviewing' },
	{ id: 'forms', anchor: 'review-forms' },
	{ id: 'decisions', anchor: 'decisions' },
	{ id: 'emails', anchor: 'emails' },
	{ id: 'connect', anchor: 'connect' },
	{ id: 'activate', anchor: 'status' }
] as const;

export type SetupStep = (typeof SETUP_STEPS)[number]['id'];

/** Headings within a step. Several were steps of their own once, so links to them exist. */
const SECTIONS: Record<string, SetupStep> = {
	'default-editor': 'roles',
	hosting: 'reviewing',
	'submission-questions': 'reviewing',
	'file-kinds': 'reviewing',
	'check-items': 'reviewing',
	invitations: 'reviewing',
	'between-reviewers': 'forms',
	'who-decides': 'decisions',
	'after-a-decision': 'decisions',
	visibility: 'reviewing',
	'preference-levels': 'reviewing',
	'decline-reasons': 'reviewing',
	'expertise-questions': 'reviewing',
	'relevant-venues': 'reviewing',
	'review-system': 'connect',
	templates: 'connect',
	'bulk-import': 'connect'
};

/** The step a hash (with or without its `#`) belongs to: the first, for an empty or unknown one. */
export function stepForHash(hash: string): SetupStep {
	const anchor = hash.replace(/^#/, '');
	const step = SETUP_STEPS.find((s) => s.anchor === anchor);
	if (step) return step.id;
	return Object.hasOwn(SECTIONS, anchor) ? SECTIONS[anchor] : SETUP_STEPS[0].id;
}

/** The steps for a venue. Only one that can review papers here has forms to write and decisions to name. */
export const setupSteps = (hosting: boolean) =>
	SETUP_STEPS.filter(({ id }) => hosting || (id !== 'forms' && id !== 'decisions'));

/** The hash that opens a step. */
export function hashForStep(id: SetupStep): string {
	return `#${SETUP_STEPS.find((s) => s.id === id)?.anchor ?? SETUP_STEPS[0].anchor}`;
}
