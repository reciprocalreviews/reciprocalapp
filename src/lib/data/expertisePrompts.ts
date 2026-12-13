/**
 * The questions RR asks about a scholar's expertise, and whether a volunteer has answered.
 *
 * A venue may reword either question in its own field's terms (`venues.role_expertise_prompt`,
 * `venues.offer_expertise_prompt`); null asks the default, which lives in the locale so it can
 * be translated. Kept out of the components so the choice between the two is tested once.
 */
import type Locale from '../locales/Locale';

/** The question asked on joining a role, with {role} replaced by the role's name. */
export function roleQuestion(prompt: string | null, locale: Locale, role: string): string {
	const question = prompt?.trim() || locale.view.expertisePrompts.role.question;
	return question.replaceAll('{role}', role);
}

/** The question asked on offering to review a submission. */
export function offerQuestion(prompt: string | null, locale: Locale): string {
	return prompt?.trim() || locale.view.expertisePrompts.offer.question;
}

/** Which of a role's two answers a volunteer has yet to give: what they can evaluate, how
 * many assignments they will take at a time, both, or neither. Joining asks both, but staff
 * seating someone else cannot answer for them, and volunteers from before the questions were
 * asked never did. */
export function missingRoleAnswers(volunteer: {
	expertise: string;
	papers: number | null;
}): 'both' | 'expertise' | 'papers' | undefined {
	const expertise = volunteer.expertise.trim().length === 0;
	const papers = volunteer.papers === null || volunteer.papers < 1;
	return expertise && papers ? 'both' : expertise ? 'expertise' : papers ? 'papers' : undefined;
}
