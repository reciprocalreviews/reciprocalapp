<script lang="ts">
	import type { VenueEmailTemplateRow, VenueRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import Options from '#lib/components/Options.svelte';
	import Row from '#lib/components/Row.svelte';
	import Tag from '#lib/components/Tag.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import WordingEditor from '#lib/components/WordingEditor.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { validBody, validSubject } from '#lib/data/paperMail.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';
	import { tick } from 'svelte';
	import {
		defaultWording,
		Emails,
		isVenueEmail,
		VenueEmailGroups,
		VenueEmailTopics,
		VenueEmails,
		type Email,
		type EmailType,
		type VenueEmail,
		type VenueEmailType,
		type Wording
	} from '../../../../../email/templates';

	interface Props {
		venue: VenueRow;
		templates: VenueEmailTemplateRow[];
		/** Where replies to the venue's emails go */
		replyTo: string[];
	}

	let { venue, templates, replyTo }: Props = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const text = $derived(locale().view.venueEmails);

	const about = (template: VenueEmailType): VenueEmail => VenueEmails[template];
	const reworded = $derived(new Set(templates.map((row) => row.template)));

	/** Whether this venue sends it. One it worded earlier is listed regardless, to be found. */
	const sends = (template: VenueEmailType) =>
		reworded.has(template) ||
		(about(template).topic === 'reviewing'
			? venue.hosting_enabled
			: about(template).topic !== 'payments' || !venue.payment_free);

	let onlyChanged = $state(false);
	/** Topics someone has opened or closed, apart for the whole list and the changed ones */
	let opened = $state<Record<string, boolean>>({});

	const listed = $derived(
		Object.keys(VenueEmails)
			.filter(isVenueEmail)
			// The one being worded stays, or saving our own wording back would take it away.
			.filter((template) =>
				onlyChanged ? reworded.has(template) || template === editing : sends(template)
			)
	);
	/** The emails in each topic, under who receives them */
	const groups = $derived(
		VenueEmailGroups.map((group) => ({
			group,
			topics: VenueEmailTopics.map((topic) => ({
				topic,
				emails: listed.filter(
					(template) => about(template).to === group && about(template).topic === topic
				)
			})).filter(({ emails }) => emails.length > 0)
		})).filter(({ topics }) => topics.length > 0)
	);

	const wordingOf = (template: VenueEmailType): Wording => {
		const row = templates.find((row) => row.template === template);
		return row
			? { subject: row.subject, body: row.body }
			: defaultWording(template, venue.payment_free);
	};

	/** The email being worded, and its wording so far, apart from `templates`, which any live
	 * update can replace meanwhile. */
	let editing = $state<VenueEmailType>();
	let subject = $state('');
	let body = $state('');
	let before = $state.raw<Wording>({ subject: '', body: '' });
	/** Which version of a shared wording to preview */
	let version = $state<EmailType>();

	let section = $state<HTMLElement>();

	const changed = $derived(subject !== before.subject || body !== before.body);

	function edit(template: VenueEmailType) {
		before = wordingOf(template);
		({ subject, body } = before);
		version = template;
		editing = template;
	}

	async function close() {
		const closed = editing;
		editing = undefined;
		await tick();
		section?.querySelector<HTMLElement>(`[data-testid="email-edit-${closed}"]`)?.focus();
	}

	const versions = (template: VenueEmailType): EmailType[] => [
		template,
		...(about(template).also ?? [])
	];
	/** Who a version goes to */
	function sentTo(event: EmailType): string {
		const labels: Record<string, string> = text.preview.sentTo;
		return labels[event] ?? '';
	}
	function hasUnpaidVersion(template: VenueEmailType): boolean {
		const { unpaidParagraphs }: Email = Emails[template];
		return unpaidParagraphs !== undefined;
	}

	/** Details for a preview, in the order the email takes them. */
	function sample(template: VenueEmailType, event: EmailType): string[] {
		const { names, links = {}, quotes = [], unsaid = [] } = about(template);
		const { urlArgs = [], compensationListArgs = [] }: Email = Emails[event];
		const known: Record<string, string> = { ...text.sample, venue: venue.title };
		const path = venuePath(venue);
		return Array.from({ length: 8 }, (_, index) => {
			const arg = index + 1;
			if (unsaid.includes(arg)) return '';
			if (urlArgs.includes(arg)) return window.location.origin;
			if (quotes.includes(arg)) return text.preview.quote;
			if (compensationListArgs.includes(arg))
				return JSON.stringify({
					path,
					more: 0,
					items: [
						{
							id: venue.id,
							externalid: known.manuscript,
							title: known.paper,
							requests: [{ scholar: known.scholar, role: known.role }]
						}
					]
				});
			const link = Object.values(links).find((link) => link.arg === arg);
			if (link) return link.to === 'venue' ? path : (replyTo[0] ?? 'editor@example.org');
			const name = names[index];
			// The rest are the parts of links, and numbers.
			return name ? (known[name] ?? '') : '10';
		});
	}
</script>

<div class="emails" bind:this={section} data-testid="venue-emails">
	{#if reworded.size > 0 || onlyChanged}
		<Checkbox
			bind:on={onlyChanged}
			label={(l) => l.view.venueEmails.onlyChanged}
			testid="emails-only-changed"
		/>
	{/if}
	{#each groups as { group, topics } (group)}
		<h3><Text path={(l) => l.view.venueEmails.group[group]} /></h3>
		{#each topics as { topic, emails } (topic)}
			{@const count = emails.filter((template) => reworded.has(template)).length}
			{@const key = `${onlyChanged}-${group}-${topic}`}
			<!-- Closed at first, since there are dozens, but not when only a few are asked for, or
			     around one being worded. -->
			<details
				bind:open={
					() => opened[key] ?? (onlyChanged || emails.some((template) => template === editing)),
					(open) => (opened[key] = open)
				}
				data-testid="emails-{group}-{topic}"
			>
				<summary>
					<h4>{text.topic[topic]}</h4>
					{#if count > 0}<Tag>{text.changedCount.replace('{count}', `${count}`)}</Tag>{/if}
				</summary>
				<ul>
					{#each emails as template (template)}
						{@render email(template)}
					{/each}
				</ul>
			</details>
		{/each}
	{:else}
		<p><Text path={(l) => l.view.venueEmails.noneChanged} /></p>
	{/each}
</div>

{#snippet email(template: VenueEmailType)}
	<li data-testid="email-{template}">
		<div class="about">
			<div class="what">
				<strong>{text.email[template].name}</strong>
				{#if reworded.has(template)}<Tag testid="email-changed-{template}">{text.changed}</Tag>{/if}
				<div class="when">{text.email[template].when}</div>
			</div>
			{#if editing !== template}
				<Button
					strings={(l) => ({
						...l.view.venueEmails.button.edit,
						tip: `${l.view.venueEmails.button.edit.tip}: ${text.email[template].name}`
					})}
					active={editing === undefined || !changed}
					action={() => edit(template)}
					testid="email-edit-{template}"
				/>
			{/if}
		</div>
		{#if editing === template}
			<div class="editor">
				{#if hasUnpaidVersion(template)}
					<Tip>{text.paying}</Tip>
				{/if}
				<WordingEditor
					{template}
					event={version ?? template}
					args={sample(template, version ?? template)}
					bind:subject
					bind:body
					venue={{ title: venue.short_title || venue.title, url: window.location.origin }}
					{replyTo}
					note={text.preview.note}
				>
					{#if versions(template).length > 1}
						<Options
							strings={(l) => l.view.venueEmails.preview.version}
							options={versions(template).map((value) => ({ value, label: sentTo(value) }))}
							value={version}
							onChange={(value) => (version = versions(template).find((event) => event === value))}
							testid="email-version"
						/>
					{/if}
				</WordingEditor>
				<Row>
					<Button
						strings={(l) => l.view.venueEmails.button.save}
						active={changed && validSubject(subject) === undefined && validBody(body) === undefined}
						action={async () => {
							// On failure, handle() says why, and the wording stays here to try again.
							if (await handle(db().saveVenueEmailTemplate(venue.id, template, { subject, body })))
								await close();
						}}
						testid="email-save"
					/>
					<Button
						strings={(l) => l.view.venueEmails.button[changed ? 'discard' : 'cancel']}
						background={changed}
						action={close}
						testid="email-close"
					/>
					{#if reworded.has(template)}
						<Button
							strings={(l) => l.view.venueEmails.button.reset}
							action={async () => {
								if (await handle(db().resetVenueEmailTemplate(venue.id, template))) await close();
							}}
							testid="email-reset"
						/>
					{/if}
				</Row>
			</div>
		{/if}
	</li>
{/snippet}

<style>
	.emails,
	.editor {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}

	h3,
	h4,
	p {
		margin: 0;
	}

	summary {
		cursor: pointer;
	}

	summary h4 {
		display: inline;
	}

	ul {
		list-style: none;
		margin: 0;
		padding: 0;
	}

	li {
		padding: var(--spacing-half) 0;
		border-bottom: 1px solid var(--border-color);
	}

	.about {
		display: flex;
		align-items: baseline;
		gap: var(--spacing);
	}

	.what {
		flex: 1;
		min-width: 0;
	}

	.when {
		font-size: var(--small-font-size);
	}

	.editor {
		padding: var(--spacing) 0;
	}
</style>
