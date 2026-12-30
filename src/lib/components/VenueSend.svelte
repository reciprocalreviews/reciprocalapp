<script lang="ts">
	import { page } from '$app/state';
	import type { VenueRow } from '#data/types.js';
	import { getDB } from '#lib/data/CRUD.js';
	import type { EmailMessages, Notice, PaperMail } from '#lib/data/paperMail.js';
	import type { VenueNames } from '#lib/data/venueMail.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import type { ButtonText, ConfirmButtonText } from '#lib/locales/Locale.js';
	import { onMount, type Snippet } from 'svelte';
	import Loading from './Loading.svelte';
	import SendEmail from './SendEmail.svelte';

	/** SendEmail for an action about a venue rather than one paper: it reads how the venue words its
	 * emails when it is opened, since most visits to a page never open one. */
	let {
		venue,
		notices,
		...rest
	}: {
		venue: VenueRow;
		/** The emails, given how they name the venue and whoever is sending them */
		notices: (names: VenueNames) => Notice[];
		strings: (locale: LocaleText) => ButtonText | ConfirmButtonText;
		ready?: boolean;
		children?: Snippet;
		action: (messages: EmailMessages) => Promise<unknown>;
		close: () => void;
		testid: string;
	} = $props();

	const db = getDB();
	const path = $derived(venuePath(venue));
	const names = $derived<VenueNames>({
		id: venue.id,
		title: venue.title,
		path,
		by: { name: page.data.scholar?.name ?? '', email: page.data.scholar?.email ?? '' }
	});

	let mail = $state.raw<PaperMail | null>();
	onMount(async () => {
		const { data } = await db().getVenueMail(venue.id);
		mail = data === null ? null : { ...data, paymentFree: venue.payment_free };
	});
</script>

{#if mail === undefined}
	<Loading />
{:else}
	<SendEmail
		{...rest}
		notices={notices(names)}
		{mail}
		venue={{
			title: venue.short_title || venue.title,
			url: `${page.url.origin}/venue/${path}`
		}}
	/>
{/if}
