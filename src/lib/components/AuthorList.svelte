<script lang="ts">
	import type { ScholarID } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import ScholarField from '#lib/components/ScholarField.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import { ScholarSearch } from '#lib/components/ScholarSearch.svelte.js';
	import TextField from '#lib/components/TextField.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { DRAFT_LIMITS, linkedPerson, type DraftPerson } from '#lib/data/submissionDraft.js';
	import Text from '#lib/locales/Text.svelte';
	import { validEmail } from '#lib/validation.js';

	/** Who wrote a paper, in order, in a draft or in a request to change a submitted one. */
	let {
		people = $bindable(),
		viewer,
		fixed,
		tooLongFor
	}: {
		people: DraftPerson[];
		viewer: ScholarID;
		/** Whoever can't be removed: in a draft its writer, since only an author can submit it, and
		 * later anyone who was charged. */
		fixed: ScholarID[];
		tooLongFor: (limit: number) => (text: string) => (() => string) | undefined;
	} = $props();

	const db = getDB();
	const search = new ScholarSearch(db);
	let adding = $state('');

	const listed = $derived(
		search.id !== undefined && people.some((person) => person.scholar === search.id)
	);

	function add(person: DraftPerson) {
		people.push(person);
		adding = '';
		search.reset();
	}

	function move(index: number, by: -1 | 1) {
		const [person] = people.splice(index, 1);
		people.splice(index + by, 0, person);
	}

	/** Someone listed by an address that belongs to an account is listed by the account, so that
	 * they can pay and their conflicts are found. */
	async function link(person: DraftPerson) {
		if (!validEmail(person.email)) return;
		const email = person.email;
		const { data: scholar } = await db().findScholar(email.trim());
		if (scholar && person.email === email && !people.some((p) => p.scholar === scholar))
			Object.assign(person, linkedPerson(scholar));
	}
</script>

<ol>
	{#each people as person, index (person)}
		<li data-testid="draft-person-{index}">
			<div class="who">
				{#if person.scholar !== null}
					<ScholarLink id={person.scholar} />
					{#if person.scholar === viewer}
						<Text path={(l) => l.page.submissionDraft.authors.you} />
					{/if}
				{:else}
					<TextField
						strings={(l) => l.page.submissionDraft.field.name}
						bind:text={person.name}
						size={18}
						valid={tooLongFor(DRAFT_LIMITS.name)}
						testid="draft-person-name-{index}"
					/>
					<TextField
						strings={(l) => l.page.submissionDraft.field.email}
						bind:text={person.email}
						size={22}
						valid={(text) =>
							validEmail(text) ? undefined : (l) => l.page.submissionDraft.field.email.invalid}
						done={() => link(person)}
						testid="draft-person-email-{index}"
					/>
					<TextField
						strings={(l) => l.page.submissionDraft.field.affiliation}
						bind:text={person.affiliation}
						size={22}
						valid={tooLongFor(DRAFT_LIMITS.affiliation)}
						testid="draft-person-affiliation-{index}"
					/>
				{/if}
			</div>
			<div class="buttons">
				<Button
					small
					strings={(l) => l.page.submissionDraft.button.up}
					active={index > 0}
					testid="draft-person-up-{index}"
					action={() => move(index, -1)}
				/>
				<Button
					small
					strings={(l) => l.page.submissionDraft.button.down}
					active={index < people.length - 1}
					testid="draft-person-down-{index}"
					action={() => move(index, 1)}
				/>
				<Button
					small
					strings={(l) => l.page.submissionDraft.button.remove}
					active={person.scholar === null || !fixed.includes(person.scholar)}
					testid="draft-person-remove-{index}"
					action={() => {
						people.splice(index, 1);
					}}
				/>
			</div>
		</li>
	{/each}
</ol>

<div class="add">
	<ScholarField
		bind:text={adding}
		{search}
		size={24}
		strings={(l) => l.page.submissionDraft.field.author}
		testid="draft-add-person"
	/>
	<Button
		strings={(l) => l.page.submissionDraft.button.addAuthor}
		active={search.id !== undefined && !listed}
		testid="draft-add-author"
		action={() => {
			if (search.id !== undefined) add(linkedPerson(search.id));
		}}
	/>
	<Button
		strings={(l) => l.page.submissionDraft.button.addWithoutAccount}
		testid="draft-add-without-account"
		action={() =>
			add({
				scholar: null,
				name: '',
				// An address that was looked up and matched nobody is theirs.
				email: search.notFound && validEmail(adding) ? adding.trim() : '',
				affiliation: '',
				payment: 0
			})}
	/>
</div>
{#if listed}
	<Feedback error text={(l) => l.page.submissionDraft.problem.duplicates} />
{:else if search.notFound}
	<Feedback error text={(l) => l.page.newSubmission.field.authorOrcid.unknownScholar} />
{/if}

<style>
	ol {
		width: 100%;
		box-sizing: border-box;
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}

	li > div,
	.add {
		display: flex;
		flex-wrap: wrap;
		gap: var(--spacing);
	}

	li {
		border-bottom: var(--border-width) solid var(--border-color);
		padding-bottom: var(--spacing);
	}

	.who {
		align-items: baseline;
	}

	.buttons {
		margin-top: var(--spacing-half);
	}

	.add {
		align-items: flex-end;
	}
</style>
