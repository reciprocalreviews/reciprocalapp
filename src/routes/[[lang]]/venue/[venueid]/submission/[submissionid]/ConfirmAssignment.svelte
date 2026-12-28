<script lang="ts">
	import Alert from '#lib/components/Alert.svelte';
	import Button from '#lib/components/Button.svelte';
	import Prose from '#lib/components/Prose.svelte';
	import Row from '#lib/components/Row.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import Text from '#lib/locales/Text.svelte';
	import { handle } from '#routes/feedback.svelte.js';

	/** Asks someone whose offer to review was accepted what an invitation asks: that they have no
	 * conflict, and will keep the paper confidential. Until then its files stay closed to them. */
	let { submission, policies }: { submission: string; policies: string } = $props();

	const db = getDB();
</script>

<Alert tone="attention" text={(l) => l.page.submission.confirm.text} testid="confirm-assignment">
	{#if policies.trim()}
		<p><Text path={(l) => l.page.submission.confirm.policies} /></p>
		<Prose text={policies} under={2} />
	{/if}
	{#snippet action()}
		<Row>
			<Button
				strings={(l) => l.page.submission.confirm.agree}
				testid="confirm-agree"
				action={() => handle(db().confirmAssignment(submission, false))}
			/>
			<Button
				strings={(l) => l.page.submission.confirm.conflict}
				testid="confirm-conflict"
				action={() => handle(db().confirmAssignment(submission, true))}
			/>
		</Row>
	{/snippet}
</Alert>

<style>
	p {
		margin: 0;
	}
</style>
