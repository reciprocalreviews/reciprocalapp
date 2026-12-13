<script lang="ts">
	import type { RoleRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Form from '#lib/components/Form.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import type { RoleAnswers } from '#lib/data/CRUD.js';
	import { roleQuestion } from '#lib/data/expertisePrompts.js';

	/** What a scholar answers on joining a role, asked before the record exists rather than
	 * after: what they can evaluate in it, in the venue's own words if it has reworded the
	 * question, and the most assignments in it they will take on at a time.
	 *
	 * Both used to be optional fields shown after joining, and a scholar reading them found
	 * "topic, area, method, theory" to be categories rather than examples, and a bare "cap"
	 * meaningless without a period. It is a number of assignments at once, which is what
	 * editors compare it against when choosing reviewers, so the question says so. */
	let {
		role,
		prompt,
		accept = false,
		submit,
		cancel
	}: {
		role: RoleRow;
		/** The venue's wording of the expertise question, or null for the default. */
		prompt: string | null;
		/** Answering an invitation rather than joining an open role. */
		accept?: boolean;
		submit: (answers: RoleAnswers) => Promise<unknown>;
		cancel: () => void;
	} = $props();

	let expertise = $state('');
	let papers = $state('');

	const papersValue = $derived(/^\d+$/.test(papers.trim()) ? parseInt(papers.trim(), 10) : 0);
	const ready = $derived(expertise.trim().length > 0 && papersValue >= 1);
</script>

<Form>
	<TextField
		bind:text={expertise}
		strings={(l) => ({
			label: roleQuestion(prompt, l, role.name),
			placeholder: l.view.expertisePrompts.role.expertise.placeholder
		})}
		valid={(text) =>
			text.trim().length > 0 ? undefined : (l) => l.view.expertisePrompts.role.expertise.invalid}
		inline={false}
		stretch
		testid="role-answers-expertise"
	/>
	<TextField
		bind:text={papers}
		strings={(l) => ({
			label: l.view.expertisePrompts.role.papers.label.replaceAll('{role}', role.name),
			placeholder: l.view.expertisePrompts.role.papers.placeholder,
			note: l.view.expertisePrompts.role.papers.note
		})}
		valid={(text) =>
			/^\s*\d+\s*$/.test(text) && parseInt(text, 10) >= 1
				? undefined
				: (l) => l.view.expertisePrompts.role.papers.invalid}
		size={8}
		testid="role-answers-papers"
	/>
	<div class="actions">
		<Button
			strings={(l) => {
				const text = accept
					? l.view.expertisePrompts.role.accept
					: l.view.expertisePrompts.role.join;
				return { tip: text.tip, label: text.label.replaceAll('{role}', role.name) };
			}}
			active={ready}
			testid="role-answers-submit"
			action={() => submit({ expertise: expertise.trim(), papers: papersValue })}
		/>
		<Button
			strings={(l) => l.view.expertisePrompts.role.cancel}
			testid="role-answers-cancel"
			action={cancel}
		/>
	</div>
</Form>

<style>
	.actions {
		display: flex;
		gap: var(--spacing);
		flex-wrap: wrap;
	}
</style>
