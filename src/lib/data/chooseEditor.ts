import type { ConflictRow, ScholarID, SubmissionID } from '#data/types.js';

/** Someone who could be seated as a submission's editor: an accepted, active volunteer in
 * one of the venue's top-priority roles. */
export type EditorCandidate = { id: ScholarID; name: string | null };

/** The editors who could take this submission: not one of its authors, and not conflicted
 * with it.
 *
 * Mirrors the eligibility half of `public._choose_editor`, the enforcing copy, which seats
 * new submissions and hands one on when its editor declares a conflict. This side only
 * presets the pickers on the submissions list; `public.assign_submissions` checks every
 * choice again, so a stale preset is refused there rather than seated. */
export function eligibleEditors<Editor extends EditorCandidate>(
	editors: Editor[],
	submission: { id: SubmissionID; authors: ScholarID[] },
	conflicts: Pick<ConflictRow, 'submissionid' | 'scholarid'>[]
): Editor[] {
	return editors.filter(
		(editor) =>
			!submission.authors.includes(editor.id) &&
			!conflicts.some(
				(conflict) => conflict.submissionid === submission.id && conflict.scholarid === editor.id
			)
	);
}

/** Who `public._choose_editor` would seat from these eligible editors: the venue's default
 * editor when they are among them, otherwise the only one, otherwise nobody. */
export function presetEditor(
	defaultEditor: ScholarID | null,
	eligible: EditorCandidate[]
): ScholarID | undefined {
	if (defaultEditor !== null && eligible.some((editor) => editor.id === defaultEditor))
		return defaultEditor;
	return eligible.length === 1 ? eligible[0].id : undefined;
}
