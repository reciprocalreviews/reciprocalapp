<script lang="ts">
	import type { ScholarID, VenueRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Card from '#lib/components/Card.svelte';
	import Form from '#lib/components/Form.svelte';
	import { DeleteLabel } from '#lib/components/Labels.js';
	import { opens } from '#lib/components/opens.js';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import ScholarField from '#lib/components/ScholarField.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import VenueSend from '#lib/components/VenueSend.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { adminAddedNotice, adminRemovedNotice } from '#lib/data/venueMail.js';
	import type { LocaleText } from '#lib/locales/Locale.js';
	import { validEmail, validORCID } from '#lib/validation.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	let {
		venue,
		isAdmin
	}: {
		venue: VenueRow;
		isAdmin: boolean;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	let newEditor: string = $state('');

	/** Which email is showing, before it is sent: adding someone, or removing this admin */
	let sending = $state<'add' | { remove: ScholarID }>();
	const close = () => (sending = undefined);

	/** An admin may also mint this venue's currency: the overlap is disclosed on the venue
	 * page rather than refused, so all this checks is that the contact is well-formed. */
	function validAdmin(scholar: string | ScholarID): ((l: LocaleText) => string) | undefined {
		if (validEmail(scholar) || validORCID(scholar)) return undefined;
		return (l) => l.view.roles.field.adminScholar.invalid;
	}
</script>

<Card
	icon={venue.admins.length}
	subheader
	strings={(l) => l.view.roles.card.admins}
	expand={isAdmin}
>
	<p>
		{locale().view.roles.paragraph.administeredBy}
		{#each venue.admins as adminID, index}
			{#if index > 0 && venue.admins.length > 2},{/if}
			{#if index === venue.admins.length - 1 && venue.admins.length > 1}and{/if}
			<ScholarLink id={adminID} />{#if isAdmin && venue.admins.length > 1}
				&nbsp;<Button
					strings={opens((l) => l.view.roles.button.removeAdmin)}
					active={venue.admins.length > 1}
					testid="remove-admin-{index}"
					action={() => (sending = { remove: adminID })}
				>
					{DeleteLabel}
				</Button>{/if}
		{/each}.
	</p>
	{#if isAdmin && typeof sending === 'object' && venue.admins.includes(sending.remove)}
		{@const removing = sending.remove}
		{#key removing}
			<VenueSend
				{venue}
				notices={(names) => adminRemovedNotice(names, removing)}
				strings={(l) => l.view.roles.button.removeAdminConfirm}
				action={(messages) =>
					handle(
						db().editVenueAdmins(
							venue.id,
							venue.admins.filter((admin) => admin !== removing),
							messages
						)
					)}
				{close}
				testid="remove-admin"
			>
				<p><ScholarLink id={removing} /></p>
			</VenueSend>
		{/key}
	{/if}
	<Paragraph text={(l) => l.view.roles.paragraph.adminsDescription} />

	{#if isAdmin}
		<Form>
			<Paragraph text={(l) => l.view.roles.paragraph.addAdmin} />
			<ScholarField
				strings={(l) => l.view.roles.field.adminScholar}
				bind:text={newEditor}
				size={19}
				valid={(text) => validAdmin(text)}
				showResolved={false}
				testid="add-admin-field"
			/><Button
				strings={opens((l) => l.view.roles.button.addAdmin)}
				active={sending !== 'add' && validAdmin(newEditor) === undefined}
				testid="add-admin-button"
				action={() => (sending = 'add')}
			/>
			{#if sending === 'add'}
				<VenueSend
					{venue}
					notices={adminAddedNotice}
					strings={(l) => l.view.roles.button.addAdmin}
					ready={validAdmin(newEditor) === undefined}
					action={async (messages) => {
						const result = await handle(db().addVenueAdmin(venue.id, newEditor, messages));
						if (result) newEditor = '';
						return result;
					}}
					{close}
					testid="add-admin"
				/>
			{/if}
		</Form>
	{/if}
</Card>
