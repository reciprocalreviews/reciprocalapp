<script lang="ts">
	import type { ScholarID } from '#data/types.js';
	import Action from '#lib/components/Action.svelte';
	import Alert from '#lib/components/Alert.svelte';
	import Button from '#lib/components/Button.svelte';
	import Card from '#lib/components/Card.svelte';
	import Cards from '#lib/components/Cards.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import Dashboard from '#lib/components/Dashboard.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Link from '#lib/components/Link.svelte';
	import Form from '#lib/components/Form.svelte';
	import {
		ExchangeLabel,
		HealthLabel,
		MinterLabel,
		plural,
		ScholarLabel,
		TokenLabel,
		VenueLabel
	} from '#lib/components/Labels.js';
	import Note from '#lib/components/Note.svelte';
	import Options from '#lib/components/Options.svelte';
	import Page from '#lib/components/Page.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import Slider from '#lib/components/Slider.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import ScholarField from '#lib/components/ScholarField.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import SourceLink from '#lib/components/VenueLink.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import {
		currencyAlerts,
		heldPerScholar,
		lockedOut,
		MintMaximum
	} from '#lib/data/currencyHealth.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import CurrencyAlerts from './CurrencyAlerts.svelte';
	import Distribution from './Distribution.svelte';
	import FlowChart from './FlowChart.svelte';
	import LargestHolders from './LargestHolders.svelte';
	import MintPlanner from './MintPlanner.svelte';
	import Reciprocity from './Reciprocity.svelte';
	import Reserves from './Reserves.svelte';
	import TargetBand from './TargetBand.svelte';
	import type LocaleText from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { validEmail, validORCID } from '#lib/validation.js';
	import { getAuth } from '#routes/Auth.svelte.js';
	import { handle } from '#routes/feedback.svelte.js';
	import type { PageData } from './$types';

	let { data }: { data: PageData } = $props();

	let {
		currency,
		exchanges,
		currencies,
		venues,
		count,
		scholarCount,
		venueCount,
		health,
		flows,
		reserves,
		reciprocity,
		holders,
		signedIn
	} = $derived(data);

	const db = getDB();
	const auth = getAuth();
	const locale = getLocaleContext();

	let user = $derived(auth().getUserID());
	/** Merged into another currency: its history stays, and nothing about it can change. */
	const merged = $derived(currency !== null && currency.merged_into !== null);
	/** The merger that retired it, or the one retiring it now. */
	const merger = $derived(
		exchanges.find(
			(x) =>
				x.kind === 'merger' &&
				x.currency_from === currency?.id &&
				(x.status === 'merged' || x.status === 'merging')
		)
	);
	/** Nobody mints a merged currency, so nobody is shown a minter's tools for one. */
	let isMinter = $derived(currency && user && !merged && currency.minters.includes(user));

	const targets = $derived(
		currency ? { min: currency.target_min, max: currency.target_max } : { min: 1, max: 3 }
	);
	const perScholar = $derived(health ? heldPerScholar(health) : undefined);
	const locked = $derived(health ? lockedOut(health) : undefined);
	/** Only minters can act on them, so only minters see them. */
	const alerts = $derived(
		isMinter && health && reserves ? currencyAlerts(health, reserves, targets) : []
	);

	/** The rates scholars can convert at now, into or out of this currency. */
	const rates = $derived(exchanges.filter((x) => x.kind === 'rate' && x.status === 'active'));
	/** Proposals this minter hasn't answered. Everyone's approval is needed, so each waits
	 * on them. */
	const awaiting = $derived(
		isMinter && user
			? exchanges.filter((x) => x.status === 'proposed' && !x.approvers.includes(user)).length
			: 0
	);
	function currencyName(id: string) {
		return currencies.find((c) => c.id === id)?.name ?? '';
	}

	let newMinter = $state('');
	let newTokenOwner = $state<string | undefined>(undefined);
	let newTokenCount = $state(1);
	let newTokenConsent = $state(false);
	let newTokenCreating = $state(false);
	let newTokenPurpose = $state('');

	/** A minter may also administer a venue using this currency: the overlap is disclosed on
	 * that venue's page rather than refused, so all this checks is the contact's shape. */
	function isValidMinter(text: string | ScholarID) {
		if (validEmail(text) || validORCID(text)) return undefined;
		return (l: LocaleText) => l.page.currency.field.minter.invalidContact;
	}
</script>

{#snippet alertsZone()}
	{#if currency && merger}
		{@const into = currencyName(merger.currency_to)}
		{#if merged}
			<Alert
				tone="info"
				testid="currency-merged"
				text={(l) => l.page.currency.alert.merged}
				inputs={{
					name: currency.name,
					into,
					date: new Date(
						currency.merged_at ?? merger.ended_at ?? merger.proposed
					).toLocaleDateString(undefined, {
						dateStyle: 'long'
					}),
					from: merger.amount_from.toString(),
					to: merger.amount_to.toString()
				}}
			>
				{#snippet action()}
					<Action
						to="/currency/{merger.currency_to}"
						label={(l) => l.page.currency.alert.openSurvivor}
					/>
				{/snippet}
			</Alert>
		{:else if currency.merging}
			<Alert
				tone="attention"
				testid="currency-merging"
				text={(l) => l.page.currency.alert.merging}
				inputs={{ into }}
			>
				{#snippet action()}
					<Action
						to="/currency/{merger.currency_to}"
						label={(l) => l.page.currency.alert.openSurvivor}
					/>
				{/snippet}
			</Alert>
		{/if}
	{/if}
	{#if currency}<CurrencyAlerts {alerts} currency={currency.id} proposals={awaiting} />{/if}
{/snippet}

<Page
	title={currency ? currency.name : 'Oops'}
	edit={isMinter && currency !== null
		? {
				placeholder: (l: LocaleText) => l.page.currency.field.name.placeholder,
				valid: (text) =>
					text.length === 0 ? (l: LocaleText) => l.page.currency.field.name.invalid : undefined,
				update: (text) => db().updateCurrencyName(currency.id, text)
			}
		: undefined}
	alerts={alerts.length > 0 || awaiting > 0 || merger !== undefined ? alertsZone : undefined}
>
	{#snippet subtitle()}<Text path={(l) => l.page.currency.subtitle} />{/snippet}
	{#if currency === null}
		<Feedback error text={(l) => l.page.currency.feedback.notLoaded} />
	{:else}
		{#if isMinter}
			<EditableText
				inline={false}
				text={currency.description}
				strings={(l) => l.page.currency.field.description}
				edit={(text) => db().updateCurrencyDescription(currency.id, text)}
			/>
		{:else}
			<Paragraph text={() => currency.description} />
		{/if}

		<Dashboard
			stats={[
				{
					icon: TokenLabel,
					number: count ?? undefined,
					title: 'tokens',
					link: `/currency/${currency.id}/transactions`
				},
				{
					icon: ScholarLabel,
					number: scholarCount ?? undefined,
					title: plural('scholar', scholarCount)
				},
				// A merged currency has no minters or venues left to count, or sections to link to.
				...(merged
					? []
					: [
							{
								icon: MinterLabel,
								number: currency.minters.length,
								title: plural('minter', currency.minters.length),
								link: `#minters`
							},
							{ number: venueCount ?? undefined, title: 'venues', link: `#venues` }
						]),
				...(perScholar !== undefined
					? [
							{
								number: perScholar,
								decimals: 1,
								title: locale().page.currency.health.stat.perScholar,
								link: '#health'
							}
						]
					: []),
				...(locked !== undefined
					? [
							{
								number: locked,
								title: locale().page.currency.health.stat.lockedOut,
								link: '#health'
							}
						]
					: [])
			]}
		/>

		<!-- A merged currency keeps its numbers above and its venues below, which are its
		     history. Rates, health, minting and minters are all about a currency in use. -->
		{#if !merged}
			<Subheader icon={ExchangeLabel} id="exchange" text={(l) => l.page.currency.header.exchange} />
			{#if rates.length === 0}
				<Paragraph text={(l) => l.page.currency.paragraph.noRates} />
			{:else}
				<Paragraph text={(l) => l.page.currency.paragraph.rates} />
				<ul>
					{#each rates as rate, index (rate.id)}
						<li data-testid="rate-{index}">
							<Text
								path={(l) => l.page.currencyExchange.rate}
								inputs={{
									from: rate.amount_from.toString(),
									fromName: currencyName(rate.currency_from),
									to: rate.amount_to.toString(),
									toName: currencyName(rate.currency_to)
								}}
							/>
						</li>
					{/each}
				</ul>
			{/if}
			<p>
				<Link to="/currency/{currency.id}/exchange" testid="exchange-link">
					<Text
						path={(l) =>
							rates.length > 0 ? l.page.currency.link.convert : l.page.currency.link.exchange}
					/>
				</Link>
			</p>

			<Subheader icon={HealthLabel} id="health" text={(l) => l.page.currency.health.header} />
			{#if health === null}
				<Feedback
					text={(l) =>
						signedIn ? l.page.currency.health.notLoaded : l.page.currency.health.signIn}
				/>
			{:else}
				<Paragraph text={(l) => l.page.currency.health.about} />
				<TargetBand currency={currency.id} {targets} editable={isMinter === true} />

				{#if flows}
					<Subheader sub icon={TokenLabel} text={(l) => l.page.currency.health.flows.header} />
					<Paragraph text={(l) => l.page.currency.health.flows.about} />
					{#if flows.some((f) => f.paid_out + f.welcomed + f.charged + f.converted_in + f.converted_out > 0)}
						<FlowChart {flows} {health} />
					{:else}
						<Feedback text={(l) => l.page.currency.health.flows.quiet} />
					{/if}
				{/if}

				<Subheader
					sub
					icon={ScholarLabel}
					text={(l) => l.page.currency.health.distribution.header}
				/>
				<Paragraph text={(l) => l.page.currency.health.distribution.about} />
				<Distribution {health} {targets} />

				<Subheader
					sub
					icon={ScholarLabel}
					text={(l) => l.page.currency.health.reciprocity.header}
				/>
				<Paragraph text={(l) => l.page.currency.health.reciprocity.about} />
				<Reciprocity {reciprocity} floor={health.floor} />

				{#if reserves && reserves.length > 0}
					<Subheader sub icon={VenueLabel} text={(l) => l.page.currency.health.reserves.header} />
					<Paragraph text={(l) => l.page.currency.health.reserves.about} />
					<Reserves {reserves} />
				{/if}
			{/if}

			<!-- Only minters have anything under this heading: the tokens themselves are listed
		     on the transactions page, which the actions row and the tokens tile both reach. -->
			{#if user && isMinter && venues}
				<Subheader icon={TokenLabel} id="tokens" text={(l) => l.page.currency.header.tokens} />
				<Cards>
					<Card
						subheader
						icon={TokenLabel}
						strings={(l) => l.page.currency.card.mint}
						testid="mint-card"
					>
						<Form>
							<Tip><Text path={(l) => l.page.currency.tip.mintWarning} /></Tip>
							<Options
								strings={(l) => l.page.currency.options.tokenOwner}
								options={venues.map((venue) => ({
									label: venue.title,
									value: venue.id
								}))}
								bind:value={newTokenOwner}
							/>
							<Slider
								min={1}
								max={MintMaximum}
								value={newTokenCount}
								step={1}
								strings={(l) => l.page.currency.slider.newTokenCount}
								change={(val) => (newTokenCount = val)}
								testid="mint-amount"
							/>
							{#if health && reserves}
								<MintPlanner
									{health}
									{reserves}
									{targets}
									amount={newTokenCount}
									venue={newTokenOwner}
									suggest={(amount) => (newTokenCount = amount)}
								/>
							{/if}
							<TextField
								strings={(l) => l.page.currency.field.mintPurpose}
								bind:text={newTokenPurpose}
								size={40}
								valid={(text) =>
									text.length === 0
										? (l) => l.page.currency.field.mintPurpose.invalid ?? ''
										: undefined}
								testid="mint-purpose"
							/>
							<Checkbox
								bind:on={newTokenConsent}
								label={(l) => l.page.currency.checkbox.mintConsent}
								testid="mint-consent"
							/>

							<Button
								strings={(l) => l.page.currency.button.mint}
								testid="mint-submit"
								active={!newTokenCreating &&
									newTokenConsent &&
									newTokenCount > 0 &&
									newTokenOwner !== undefined &&
									newTokenPurpose.length > 0}
								action={async () => {
									newTokenCreating = true;
									if (
										newTokenOwner !== undefined &&
										(await handle(
											db().mintTokens(
												user,
												currency.id,
												newTokenCount,
												newTokenOwner,
												newTokenPurpose
											)
										))
									) {
										newTokenCount = 0;
										newTokenCreating = false;
										newTokenConsent = false;
									}
								}}
							/>
						</Form>
					</Card>
					{#if holders && user}
						<LargestHolders
							currency={currency.id}
							{holders}
							unit={health?.unit ?? null}
							minter={user}
						/>
					{/if}
				</Cards>
			{/if}

			<Subheader icon={MinterLabel} id="minters" text={(l) => l.page.currency.header.minters} />

			<Paragraph text={(l) => l.page.currency.paragraph.mintersDescription} />

			<ul>
				{#each currency.minters as minter, index}
					<li data-testid="minter-{index}">
						<ScholarLink id={minter}></ScholarLink>
						{#if isMinter && currency.minters.length > 1}&nbsp;<Button
								strings={(l) => l.page.currency.button.removeMinter}
								active={currency.minters.length > 1}
								testid="remove-minter-{index}"
								action={() =>
									handle(
										db().editCurrencyMinters(
											currency.id,
											currency.minters.filter((m) => m !== minter)
										)
									)}
							/>{/if}
					</li>
				{/each}
			</ul>

			{#if isMinter}
				<Cards>
					<Card
						subheader
						icon={MinterLabel}
						strings={(l) => l.page.currency.card.addMinter}
						testid="add-minter-card"
					>
						<Form>
							<ScholarField
								strings={(l) => l.page.currency.field.minter}
								bind:text={newMinter}
								size={19}
								valid={isValidMinter}
								showResolved={false}
								testid="add-minter-field"
							/><Button
								strings={(l) => l.page.currency.button.addMinter}
								active={isValidMinter(newMinter) === undefined}
								testid="add-minter-button"
								action={async () => {
									if (
										await handle(db().addCurrencyMinter(currency.id, currency.minters, newMinter))
									) {
										newMinter = '';
									}
								}}
							/>
						</Form>
						<Note path={(l) => l.page.currency.note.minters} />
					</Card>
				</Cards>
			{/if}
			<Subheader icon={VenueLabel} id="venues" text={(l) => l.page.currency.header.venues} />
		{/if}

		{#if merged}
			<!-- Its venues moved to the surviving currency, which lists them. -->
		{:else if venues}
			<Paragraph text={(l) => l.page.currency.paragraph.venuesDescription} />
			<ul>
				{#each venues as venue, index}
					<li data-testid="venue-{index}">
						<SourceLink id={venue.id} name={venue.title}></SourceLink>
					</li>
				{/each}
			</ul>
		{:else}
			<Feedback error text={(l) => l.page.currency.feedback.notLoaded} />
		{/if}
	{/if}
</Page>
