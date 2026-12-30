<script lang="ts">
	import type { RoleRow, ScholarID, VenueRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import Loading from '#lib/components/Loading.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import { opens } from '#lib/components/opens.js';
	import TextField from '#lib/components/TextField.svelte';
	import VenueSend from '#lib/components/VenueSend.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import {
		consume,
		type Invitee,
		inviteeName,
		lookupable,
		offers,
		parseQueries,
		spokenFor,
		unanswered,
		unmatched
	} from '#lib/data/inviteList.js';
	import { roleInviteNotice, roleNotice } from '#lib/data/venueMail.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';
	import { SvelteMap } from 'svelte/reactivity';

	let {
		venue,
		role,
		scholar,
		already,
		invited
	}: {
		venue: VenueRow;
		role: RoleRow;
		/** The inviting admin. Non-optional: the caller already establishes that somebody
		 * is signed in before rendering this. */
		scholar: ScholarID;
		/** Scholars who already have a volunteer record for this role, in any state.
		 *
		 * Ids rather than the records, because the only question here is whether somebody
		 * can be added, and the database answers it from the (scholar, role) pair and the
		 * record's state. Taking the records would invite this component to start
		 * re-deciding that, and the decision belongs to the database. */
		already: ScholarID[];
		/** The subset of `already` whose invitation is still unanswered. These are the one
		 * exception to "cannot be added": with "They already agreed" checked, add_to_role
		 * accepts the invitation on their behalf. Without it, inviting them again is refused,
		 * so they stay out of reach and the form says how to reach them. */
		invited: ScholarID[];
	} = $props();

	const db = getDB();

	/** Whether the email is showing, before it is sent */
	let sending = $state(false);
	const locale = getLocaleContext();

	/** How long to wait after a keystroke before asking who the queries match, so a
	 * pasted list isn't a query per character. Matches ScholarSearch and WebAddress. */
	const DEBOUNCE_MS = 250;

	let text = $state('');

	/** Whether the admin says the chosen people already agreed to the role, so they are added
	 * directly rather than invited. Off by default, and the Add button still asks for
	 * confirmation: it puts a commitment on someone's profile without their clicking
	 * anything, which is only right when they have said yes some other way. */
	let agreed = $state(false);

	/** The scholars chosen from the matches, in the order they were chosen. This — not the
	 * field — is what the invitation sends. The field holds the questions still waiting on
	 * an answer; this holds the decision. */
	let staged = $state<Invitee[]>([]);

	/** What each query has matched so far, keyed by the query text. inviteList's `Answers`
	 * explains why by text and not by position.
	 *
	 * A cache across lookups rather than a snapshot of the last answer: typing a fourth
	 * query must not blank the three already answered, and re-asking about answered ones
	 * would be a query per keystroke.
	 *
	 * A SvelteMap, because a plain Map in `$state` is not proxied and the derivations
	 * below would never see a write. */
	let answers = new SvelteMap<string, Invitee[]>();

	/** Queries already asked about, whether or not the answer has landed; and queries seen
	 * but not yet asked about.
	 *
	 * Plain Sets, not SvelteSets, and deliberately so: the effect below both reads and
	 * writes these, and a reactive Set would re-trigger it on its own writes forever.
	 * Nothing renders from them either — they are bookkeeping about what has been asked,
	 * not about what the field says. `pending` accumulates across debounce resets; without
	 * it, typing a second query would clear the timer holding the first and the first
	 * would never be looked up at all — marked as asked, and left searching. */
	let requested = new Set<string>();
	let pending = new Set<string>();

	let timer: ReturnType<typeof setTimeout> | undefined = undefined;
	/** Set from this component's teardown, so a lookup that lands afterwards doesn't write
	 * into a component that's gone.
	 *
	 * No per-request sequence guard here, unlike ScholarSearch: that answers one question
	 * over and over, where a slow earlier answer really does overwrite a later one. Here
	 * every answer is written under the query it is about, so two of them landing out of
	 * order still put the right answer in the right place. */
	let gone = false;

	const queries = $derived(parseQueries(text));
	const waitingOn = $derived(new Set<string>(invited));
	/** Everybody who cannot be added: already on this role's list, or already chosen. Someone
	 * with an unanswered invitation can be added once the admin says they agreed. */
	const accounted = $derived(
		new Set<string>([
			...(agreed ? already.filter((id) => !waitingOn.has(id)) : already),
			...staged.map((s) => s.id)
		])
	);
	const matches = $derived(offers(queries, answers, accounted));
	const searching = $derived(unanswered(queries, answers).length > 0);
	const nobody = $derived(unmatched(queries, answers));
	/** Queries that name only people with an unanswered invitation, while they can't be added.
	 * Told apart from `taken` because these people CAN be added, by checking the box. */
	const waiting = $derived(agreed ? [] : spokenFor(queries, answers, waitingOn));
	const taken = $derived(
		spokenFor(queries, answers, accounted).filter((query) => !waiting.includes(query))
	);
	/** Chosen while "They already agreed" was on, then the box was cleared. Inviting them again
	 * would be refused, so the button waits for the box or their removal. */
	const stuck = $derived(agreed ? [] : staged.filter((s) => waitingOn.has(s.id)));

	$effect(() => {
		const fresh = unanswered(queries, answers).filter((query) => !requested.has(query));
		if (fresh.length === 0) return;
		for (const query of fresh) pending.add(query);

		clearTimeout(timer);
		timer = setTimeout(async () => {
			const asking = [...pending];
			pending.clear();
			for (const query of asking) requested.add(query);

			// Two passes, not one. Addresses and ORCID iDs go in a single batched lookup;
			// names go one query each, because scholarsByNameQuery's `limit(3)` is per
			// query — merged into one `or(...ilike...)` it would become a cap on the whole
			// round, and three matches for the first name would leave nothing for the rest.
			const addresses = asking.filter(lookupable);
			const names = asking.filter((query) => !lookupable(query));
			const [matched, searched] = await Promise.all([
				db().findScholarsByAddresses(addresses),
				Promise.all(names.map(async (n) => [n, await db().findScholarsByName(n)] as const))
			]);
			if (gone) return;

			// A failed lookup is not an answer. Caching an empty array would report everyone
			// as matching nobody, which is a claim about them rather than about the request;
			// forgetting we asked lets the next keystroke try again. Until then the query
			// reads as still searching, which is the safe direction to fail in.
			if (matched.error) for (const address of addresses) requested.delete(address);
			else
				for (const address of addresses) {
					const found = matched.data.get(address);
					answers.set(address, found ? [found] : []);
				}

			for (const [name, { data, error }] of searched) {
				if (error) requested.delete(name);
				else answers.set(name, data);
			}
		}, DEBOUNCE_MS);
	});

	$effect(() => () => {
		gone = true;
		clearTimeout(timer);
	});

	const sendable = $derived(staged.length > 0 && stuck.length === 0);
</script>

<Form>
	<Paragraph text={(l) => l.view.roles.paragraph.inviteDescription} />

	<div class="stretch">
		<TextField
			strings={(l) => l.view.roles.field.invite}
			stretch
			bind:text
			testid="role-invite-field-{role.name}"
		/>
	</div>

	{#if matches.length > 0 || searching}
		<fieldset data-testid="role-invite-matches-{role.name}">
			<legend>{locale().view.roles.fieldset.matches}</legend>
			{#each matches as match (match.id)}
				{@const name = inviteeName(match)}
				<Button
					small
					strings={(l) => ({
						// The name goes in the TIP as well as the label, because the tip is the
						// button's aria-label: a row of buttons all announcing "Choose" is
						// unusable by voice or screen reader. Same reasoning as ScholarMatches.
						tip: l.widget.scholarSearch.choose.tip.replace('{name}', name),
						label: name
					})}
					testid="role-invite-match-{role.name}-{match.id}"
					action={() => {
						staged = [...staged, match];
						text = consume(text, match.id, answers);
					}}
				>
					{name}
				</Button>
			{/each}
			<!-- Last, so matches that have already landed don't jump when another answer
			     arrives. Answers arrive independently — one batched address lookup and one
			     query per name — so this means "more may still come", not "nothing yet". -->
			{#if searching}<Loading />{/if}
		</fieldset>
	{/if}

	{#if staged.length > 0}
		<fieldset data-testid="role-invite-invites-{role.name}">
			<legend>{locale().view.roles.fieldset.invites}</legend>
			{#each staged as invitee (invitee.id)}
				{@const name = inviteeName(invitee)}
				<span class="invitee" data-testid="role-invite-invitee-{role.name}-{invitee.id}">
					<ScholarLink id={{ id: invitee.id, name }} />&nbsp;<Button
						strings={(l) => ({
							tip: l.view.roles.button.removeInvite.tip.replace('{name}', name),
							label: l.view.roles.button.removeInvite.label
						})}
						testid="role-invite-remove-{role.name}-{invitee.id}"
						action={() => (staged = staged.filter((s) => s.id !== invitee.id))}
					/>
				</span>
			{/each}
		</fieldset>
	{/if}

	{#if nobody.length > 0}
		<Feedback
			warning
			inline={false}
			text={(l) => l.view.roles.feedback.inviteUnmatched}
			inputs={{ queries: nobody.join(', ') }}
			testid="role-invite-unmatched-{role.name}"
		/>
	{/if}

	{#if waiting.length > 0}
		<Feedback
			inline={false}
			text={(l) => l.view.roles.feedback.inviteWaiting}
			inputs={{ queries: waiting.join(', ') }}
			testid="role-invite-waiting-{role.name}"
		/>
	{/if}

	{#if taken.length > 0}
		<Feedback
			inline={false}
			text={(l) => l.view.roles.feedback.inviteAlready}
			inputs={{ queries: taken.join(', ') }}
			testid="role-invite-already-{role.name}"
		/>
	{/if}

	<Checkbox
		bind:on={agreed}
		label={(l) => l.view.roles.checkbox.agreed}
		testid="role-invite-agreed-{role.name}"
	/>

	{#if stuck.length > 0}
		<Feedback
			warning
			inline={false}
			text={(l) => l.view.roles.feedback.inviteWaitingStaged}
			inputs={{ names: stuck.map(inviteeName).join(', ') }}
			testid="role-invite-waiting-staged-{role.name}"
		/>
	{/if}

	{#if sending && sendable}
		<VenueSend
			{venue}
			notices={(names) => {
				const to = staged.map((s) => s.id);
				return agreed
					? roleNotice('RoleEnrolled', names, role, to)
					: roleInviteNotice(names, role, to);
			}}
			strings={(l) => (agreed ? l.view.roles.button.addAgreed : l.view.roles.button.invite)}
			action={async (messages) => {
				const chosen = staged.map((s) => s.id);
				const result = await handle(
					agreed
						? db().addToRole(role, chosen, messages)
						: db().inviteToRole(scholar, role, venue, chosen, messages),
					agreed ? locale().view.roles.feedback.added : locale().view.roles.feedback.invited
				);
				// Only the chosen list is cleared. Choosing each of them already took their
				// query out of the field, so what is left there is unfinished work — a name
				// still being typed, or one that matched nobody — and discarding it because a
				// different invitation succeeded would be throwing away somebody else's
				// half-typed name. The answers cache is left alone too: handle() awaits
				// invalidateAll(), so `already` grows to include the people just invited and
				// they drop out of the matches on their own. The agreement was about the
				// people just added, so it does not carry over to whoever is chosen next.
				if (result) {
					staged = [];
					agreed = false;
				}
				return result;
			}}
			close={() => (sending = false)}
			testid="role-invite-{role.name}"
		/>
	{:else}
		<Button
			strings={opens((l) => (agreed ? l.view.roles.button.addAgreed : l.view.roles.button.invite))}
			testid="role-invite-button-{role.name}"
			active={sendable}
			action={() => (sending = true)}
		/>
	{/if}
</Form>

<style>
	/* Form is a column flex container with `align-items: flex-start`, so a block child
	   shrink-wraps to its content and a `flex-wrap` on it can never fire — the row grows
	   sideways instead of wrapping. Stretching is what gives these rows a width to wrap
	   inside. The venue proposal form solves the same problem the same way, with
	   `width: 100%` on its `.form-section`. */
	.stretch,
	fieldset {
		align-self: stretch;
	}

	fieldset {
		/* Overriding the global fieldset rule in app.html, which is a row that does not
		   wrap. Svelte's scoped selectors carry a class, so this wins on specificity and
		   needs no `!important`. */
		display: flex;
		flex-direction: row;
		flex-wrap: wrap;
		align-items: baseline;
		border: none;
		padding: 0;
		/* Row gap, then column gap. A Button's box-shadow reaches about 3px past its border
		   box, so a half-spacing column gap reads as almost no gap at all between two of
		   them; a wrapped row's vertical rhythm has no such problem. */
		gap: var(--spacing-half) var(--spacing);
	}

	legend {
		/* app.html already italicizes this. The size is what makes it read as a caption for
		   the row rather than as one of the things in it. */
		font-size: var(--small-font-size);
	}

	.invitee {
		/* One flex item, so a scholar's link and their remove button cannot be wrapped onto
		   different lines from one another. */
		white-space: nowrap;
	}
</style>
