import type { ToolName } from '#lib/markdown/tools.js';
import type { VenueEmail, VenueEmailType } from '../../email/templates';
export type ButtonText = {
	/** The tooltip and ARIA label for a button */
	tip: string;
	/** The button label to show */
	label: string;
	warn?: string;
};

export type TextFieldText = {
	/** The placeholder to show in the text field */
	placeholder: string;
	/** The optional label to show above the text feild */
	label?: string;
	/** The optional validation error message */
	invalid?: string;
};

export type NotedTextFieldText = TextFieldText & {
	/** The note to show below the text field */
	note: string;
};

/** An optional warning text for confirm buttons */
/** A problem with a PDF, which can say `{pages}` or `{names}`, and how to fix it in the tools
 * papers are written in. Markdown, apart from `found`. */
export type PDFFix = { found: string; word?: string; latex?: string; other: string };

export type ConfirmButtonText = ButtonText & { warn: string };

/** Text for the Options (select) component */
export type OptionsText = {
	/** The optional label to show above the select */
	label?: string;
	/** An optional note to show below the select */
	note?: string;
};

/** Text for the Slider component */
export type SliderText = {
	/** The label describing the slider's purpose */
	label?: string;
	/** Optional suffix text to display after the current value */
	suffix?: string;
};

/** Text for the Card component */
export type CardText = {
	/** The header at the top of the card */
	header: string;
	/** The note below the header */
	note: string;
};

export type LocaleText = {
	$schema: string;
	lang: string;
	shorthand: {
		delete: string;
		confirm: string;
		edit: string;
		filter: string;
		admin: string;
		/** Tags an action meant for a venue's editors, beside admin, minter and steward. */
		editor: string;
		minter: string;
		steward: string;
		orcid: string;
		empty: string;
	};
	header: {
		/** The accessible name of the brand mark, which links home. It is no longer visible
		 * text: the mark replaced the word (#176). */
		home: string;
		venues: string;
		/** Names the control that holds the header links that do not fit on a narrow screen. */
		menu: ButtonText;
		saved: string;
		/** Accessible name for the header's total token balance. */
		balance: string;
		/** The emoji switch at the end of the nav row. Each is the accessible name and
		 * tooltip while that setting is in force, so it says both what is on and what a
		 * click does, since the emoji alone says only the first. */
		theme: {
			light: string;
			dark: string;
			auto: string;
		};
		link: {
			login: string;
			profile: string;
		};
		feedback: {
			testWarning: string;
		};
		/** The teal bar under the nav on every page outside a venue (contextBar.ts). */
		context: {
			/** Names the control holding the bar's links that do not fit on a narrow screen. */
			menu: ButtonText;
		};
	};
	footer: {
		link: {
			brand: string;
			about: string;
			terms: string;
			updates: string;
			/** Knowledge base articles. */
			help: string;
			/** The steward inbox and the people behind it. */
			contact: string;
		};
	};
	banner: {
		beta: {
			/** Lead text explaining that the platform is in beta and wants feedback. */
			lead: string;
			/** Puts the notice away for good. Its own string rather than the notification
			 * dismisser's, whose tip says "notification" — and the tip is what a screen
			 * reader announces. */
			dismiss: ButtonText;
		};
		update: {
			/** Message shown when a new version has been deployed. */
			message: string;
			/** Label for the link to the updates page. */
			updates: string;
			/** Button to reload the page and load the new version. */
			refresh: ButtonText;
		};
		email: {
			/** Warning shown when a logged-in scholar has no verified contact email. */
			message: string;
			/** Label for the link to the scholar's profile where they can add one. */
			settings: string;
		};
	};
	notification: {
		emailed: string;
		/** `emailed`, said of a whole batch: the plural form used when one send reached more
		 * people than are worth listing. `{count}` is the REST of them, so a send to 307 reads
		 * as one name and "306 others". Written as its own sentence rather than assembled from
		 * the singular, because "was emailed" has to become "were emailed" and editing a verb
		 * inside already-translated prose is not something a substitution can do. */
		emailedMany: string;
		/** One banner for a batch whose recipients each got their own copy of one message, when
		 * listing them would fill the screen: `{count}` people, then `{subject}`. */
		emailedCount: string;
		/** The fallback when a batch collapsed but its producer supplied no plural form: wraps
		 * the ALREADY-LOCALIZED first notification and counts the rest. Reads less well than a
		 * purpose-written plural, and exists so that a producer which groups without writing one
		 * still reports the true size rather than silently speaking for people it does not
		 * mention. `{count}` is again the rest of the batch. */
		andOthers: string;
		/** Shown after notifying the shared steward inbox, which is one recipient
		 * rather than a named person. Takes {subject}. */
		emailedStewards: string;
		/** Shown after volunteering or accepting a role invitation. Which one
		 * applies depends on whether a welcome grant actually happened, which
		 * only the database can say — so the RPC reports the amount and the
		 * data layer picks. {amount} is the number of tokens granted. */
		volunteered: string;
		volunteeredWithTokens: string;
		inviteAccepted: string;
		inviteAcceptedWithTokens: string;
		inviteDeclined: string;
	};
	widget: {
		card: {
			expand: string;
			collapse: string;
		};
		tokens: {
			single: string;
			plural: string;
			/** Plain text after a token chip showing a scholar's current holdings, whose unit
			 * is then `single` ("★ 25 token balance"), so a bare count beside an Assign
			 * button doesn't read as what assigning pays (#217). */
			balance: string;
		};
		subheader: {
			link: string;
		};
		/** Navigation for a page that shows one of its steps at a time. */
		steps: {
			/** Names the navigation for screen readers. */
			label: string;
			/** Takes `{step}` and `{total}`. */
			position: string;
			/** Followed by the step's name where there is room: "Previous: Plan". */
			previous: string;
			next: string;
		};
		/** The field that resolves typed text to a scholar, by ORCID iD, email
		 * address, or a search of names. Shared by every place one scholar names
		 * another: authors on a submission, venue admins, currency minters, and
		 * role invitations. */
		scholarSearch: {
			/** Searched, and matched nobody. Distinct from having typed nothing. */
			noMatches: string;
			/** Looked up an ORCID iD or email address that belongs to no one here. */
			unknown: string;
			/** Picks one of the offered matches. The scholar's name becomes the label,
			 * and `{name}` in the tip is replaced with it — the tip is the button's
			 * aria-label, and a column of identically-named buttons is unusable. */
			choose: ButtonText;
		};
		/** A scholar's name, linked to their profile, with the email address and ORCID iD
		 * someone needs to reach or invite them elsewhere. Shared by the volunteering tables,
		 * the volunteer roster, and the import pickers. */
		scholarPreview: {
			/** In place of an email the viewer may see but the scholar has not verified, so
			 * the viewer knows to find another way rather than wondering if it failed to load. */
			noEmail: string;
			/** In place of a missing ORCID iD, so two previews line up when compared. */
			noORCID: string;
		};
		/** Choosing one of a role's volunteers for a name written somewhere else, such
		 * as an import. Shared by the unmatched assignments page and the bulk import
		 * table. `{role}` is the role's name throughout. */
		volunteerPicker: {
			/** Above the volunteers whose names are closest to the written one. */
			suggestions: string;
			/** Above the volunteers who match the written name equally well. `{name}`. */
			ambiguous: string;
			/** No volunteer's name is close to the written one. */
			noSuggestions: string;
			/** Opens the search, which stays closed until asked for so a long list of
			 * names is not a long list of search boxes. `{role}`, and `{count}` in the
			 * tip. */
			openSearch: ButtonText;
			/** Searches the role's volunteers. `{count}` in the label is how many there are. */
			search: TextFieldText;
			/** More results than are shown. `{shown}` of `{count}`. */
			more: string;
			/** The search found nobody. `{query}`. */
			noResults: string;
			/** Clears a choice to pick someone else. */
			change: ButtonText;
		};
	};
	page: {
		error: {
			/** Header for a request that failed. */
			title: string;
			/** Header for a request that named something that does not exist. Distinct
			 * from `title` because "we broke" and "there is nothing here" are different
			 * news, and a reader who mistyped a link should not be told the site is
			 * down. */
			missing: string;
			/** Body for a 404. */
			notFound: string;
			/** Body for any other status. */
			unexpected: string;
		};
		brand: {
			title: string;
			lead: string;
			header: {
				mark: string;
				color: string;
				type: string;
			};
			paragraph: {
				mark: string;
				/** Takes {repo}, a link to the asset folder on GitHub. */
				usage: string;
				color: string;
				type: string;
			};
			/** Labels for the downloadable files. */
			file: {
				logo: string;
				logoWhite: string;
				favicon: string;
				touch: string;
				social: string;
			};
			label: {
				heading: string;
				body: string;
			};
		};
		home: {
			title: string;
			lead: string;
			/** The argument for the platform. Takes {cost}, a rendered token chip. */
			call: string[];
			tip: {
				browse: string;
				/** Takes {newsletter}, the newsletter's URL. */
				about: string;
				track: string;
			};
		};
		/** Every currency on the platform, and every exchange rate between them. */
		currencies: {
			title: string;
			description: string;
			/** Under the rates heading: who agrees a rate and where to convert. */
			ratesDescription: string;
			header: { currencies: string; rates: string; merged: string };
			headers: { currency: string; venues: string; tokens: string; scholars: string };
			/** Beside a currency that is being merged into another. */
			merging: string;
			/** In the venues column of a currency no open venue uses. */
			noVenues: string;
			/** Between a merged currency and the one it was merged into. */
			mergedInto: string;
			feedback: { notLoaded: string; noCurrencies: string; noRates: string };
			/** The link to this page from a currency's bar. */
			all: string;
		};
		venues: {
			title: string;
			description: string;
			header: {
				proposed: string;
				active: string;
				/** Above the venues whose admins have switched them off, listed last with each
				 * one's inactive message. Covers both a venue not yet launched and one that has
				 * closed, since the flag and its message serve both. */
				inactive: string;
			};
			link: {
				propose: string;
			};
			feedback: {
				noVenues: string;
				venuesNotLoaded: string;
				noProposals: string;
				proposalsNotLoaded: string;
			};
			field: {
				title: TextFieldText & { invalid: string };
				editors: TextFieldText & { invalid: string };
				minters: TextFieldText & { invalid: string };
				census: TextFieldText & { invalid: string };
				url: TextFieldText & { invalid: string };
			};
			card: {
				settings: CardText;
			};
		};
		proposal: {
			title: string;
			subtitle: { proposal: string; approved: string };
			feedback: {
				/** Listed editors no account uses: approval proceeds without them, so they
				 * simply aren't made admins. Takes {addresses}. */
				unknownEditors: string;
				/** Listed minters no account uses: the approving steward ends up holding the
				 * new currency until the venue names someone. Takes {addresses}. */
				unknownMinters: string;
				alreadySupported: string;
				logIn: string;
				notFound: string;
			};
			button: {
				deleteSupport: ButtonText;
				deleteProposal: ConfirmButtonText;
				approve: ConfirmButtonText;
				submitSupport: ButtonText;
			};
			note: {
				delete: string;
				editors: string;
			};

			field: {
				support: TextFieldText;
			};
			paragraph: {
				editorsDescription: string;
				approved: string;
				proposed: string;
				census: string;
			};
		};
		volunteers: {
			title: string;
			unavailableTitle: string;
			feedback: {
				unknownVenue: string;
				volunteersNotLoaded: string;
				noVolunteers: string;
				/** Shown when the search and the expertise keywords together match nobody. */
				noneMatching: string;
				/** How many of a role's volunteers this venue does not list publicly. Named
				 * rather than left as a shorter list, because a roster that is quietly
				 * partial reads as a complete one. Compared against the role's UNFILTERED
				 * rows, so searching never reads as withholding. Takes `{count}`. */
				withheld: string;
				/** The whole roster is withheld for this role: there is no shorter list to
				 * show, only a count. Takes `{count}`. */
				withheldAll: string;
				/** Warns that the CSV carries only the rows this viewer may see. A partial
				 * export that looks complete is worse than none. */
				partialExport: string;
				/** Under a role in the Suggested view: how many matching volunteers it hides,
				 * so the pool never looks smaller than it is. Takes `{count}`. */
				hiddenBySuggestion: string;
			};
			button: {
				exportCSV: ButtonText;
				/** Leaves the Suggested view for every volunteer. */
				showEveryone: ButtonText;
				/** Unselects every expertise keyword. */
				clearTags: ButtonText;
				/** Unfolds the expertise keywords past the most common ones. */
				moreTags: ButtonText;
				/** Folds them back. */
				fewerTags: ButtonText;
				/** Marks another volunteer inactive in the role, for the venue's admins and
				 * top role. Confirms first, because the volunteer is emailed. */
				remove: ButtonText;
			};
			field: {
				filter: TextFieldText;
			};
			label: {
				/** Accessible name for the group of expertise filter keywords. */
				expertiseFilter: string;
				/** A name with a count after it, for a role's section heading and for an
				 * expertise keyword. Takes {name} and {count}. */
				count: string;
				/** Accessible name for the Suggested / Everyone choice. */
				view: string;
				/** The two views, for those who assign. Each takes `{count}`. */
				suggested: string;
				everyone: string;
				/** Badge: a vetted role held now, or once, at this venue. Each takes `{role}`,
				 * the venue's own name for it. */
				currentRole: string;
				formerRole: string;
				/** Badge: one of the venue's admins. */
				admin: string;
				/** Badge: approved, completed assignments at this venue. Takes `{count}`. */
				reviewedHere: string;
				/** Badge: works in the venue's relevant venues, per ORCID. Takes `{count}`. */
				publishedRelevant: string;
				/** Heads the list of journal titles a relevant-venues badge matched. */
				matchedTitles: string;
				/** Says the titles come from ORCID and RR does not check them. */
				matchedSource: string;
				/** Divides the rows with a track record from those without, in Everyone. */
				noTrackRecord: string;
			};
			status: {
				active: string;
				/** Held the role and has stopped. */
				inactive: string;
				/** Invited and has not answered, so does not hold the role yet. The
				 * database stores this as inactive too, which is why it needs its own label:
				 * shown as inactive, it read as someone who had stopped. */
				invited: string;
				/** Turned the invitation down. */
				declined: string;
			};
			headers: {
				active: string;
				name: string;
				expertise: string;
				papers: string;
				/** Active assignments against the cap, shown to the venue's approvers. */
				assigned: string;
			};
			paragraph: {
				intro: string;
				/** For those who assign: what the Suggested view keeps. */
				suggested: string;
			};
		};
		venueTransactions: {
			title: string;
			feedback: {
				transactionsNotLoaded: string;
				/** Shown instead of the error to a visitor who isn't signed in, since that is why nothing loaded. */
				logIn: string;
			};
			paragraph: {
				count: string;
			};
			card: {
				reminders: CardText;
			};
			slider: {
				frequency: SliderText;
			};
			tip: {
				remindersOff: string;
			};
		};
		/** Writing up a paper for a venue that reviews papers here (#59). */
		/** Writing a decision about a paper, to release or to recommend. */
		decision: {
			title: { decides: string; recommends: string; corrects: string };
			/** Who can see it, and that it saves itself. Each takes `{title}`. */
			intro: { decides: string; recommends: string; corrects: string };
			/** To someone whose recommendation was sent, and can be changed. */
			recommended: string;
			paper: string;
			choice: OptionsText & { none: string };
			noChoices: string;
			/** Decisions that ask for a revision without saying its type. Takes `{names}`. */
			unusable: string;
			/** What a request to revise gives the authors. Takes `{days}` and `{cost}`. */
			terms: { days: string; noDays: string };
			field: {
				letter: NotedTextFieldText & { invalid: string };
				note: NotedTextFieldText & { invalid: string };
				/** To the authors, for a correction. */
				reason: NotedTextFieldText & { invalid: string };
			};
			/** The whole of it, before it is released or recommended. */
			check: {
				header: { decides: string; recommends: string; corrects: string };
				note: { decides: string; recommends: string; corrects: string };
				/** Whose work releasing it accepts, and for what. */
				settles: { paid: string; unpaid: string; review: string; recommendation: string };
				unpriced: string;
				/** Closing the paper out in the same step. */
				close: { label: string; note: string };
				/** Takes `{count}`. */
				improving: string;
				/** Before the warnings, each of which takes `{count}`. */
				unusual: string;
				warning: Record<
					| 'unrecommended'
					| 'too_few'
					| 'unsubmitted'
					| 'invited'
					| 'messages'
					| 'conflicted'
					| 'nothing'
					| 'author_changes',
					string
				>;
				/** That reviews nobody has answered go too. */
				unanswered: string;
				authorsRead: string;
				editorsRead: string;
			};
			button: {
				check: { decides: ButtonText; recommends: ButtonText; corrects: ButtonText };
				release: ConfirmButtonText;
				correct: ConfirmButtonText;
				recommend: ConfirmButtonText;
				back: ButtonText;
			};
			remaining: string;
			chooseFirst: string;
			writeFirst: string;
			/** For a correction. */
			reasonFirst: string;
			changeFirst: string;
			notFound: string;
			closed: string;
			notLoggedIn: string;
			leave: string;
			feedback: {
				released: string;
				recommended: string;
				closed: string;
				short: string;
				unpriced: string;
				corrected: string;
			};
		};
		/** A reviewer writing their review of a paper. */
		review: {
			title: string;
			/** Who can see it, and that it saves itself. Takes `{title}`. */
			intro: string;
			/** Instead, once it has been submitted. */
			revising: string;
			/** Takes `{role}`. */
			asRole: string;
			/** How other reviewers will see the writer. Takes `{label}`, such as "Reviewer Otter". */
			seen: { label: string; named: string };
			/** And how the paper's authors will, likewise. */
			authors: { label: string; named: string };
			/** When reviewers can read each other's. */
			when: {
				submitted: string;
				separate: string;
				/** After the first, where the venue has discussions */ discuss: string;
			};
			/** Each takes `{date}`. */
			due: string;
			pastDue: string;
			paper: string;
			policies: string;
			/** Each takes `{date}`. */
			submitted: string;
			changed: string;
			/** In place of the form, once it can't be submitted or revised. */
			closed: string;
			notSubmitted: string;
			notFound: string;
			notLoggedIn: string;
			/** Asked when leaving with words that could not be saved. */
			leave: string;
			remaining: string;
			/** Each takes `{question}`. */
			problem: { unanswered: string; tooLong: string; notAChoice: string };
			empty: string;
			unchanged: string;
			/** The whole review, before it is submitted. */
			check: { header: string; note: string };
			button: { check: ButtonText; submit: ButtonText; resubmit: ButtonText; back: ButtonText };
			feedback: { submitted: string; revised: string };
		};
		messages: {
			title: string;
			notFound: string;
			notLoggedIn: string;
			/** What a conversation is called, on its own page and in a paper's list. */
			name: {
				editors: string;
				/** A private one, as its reviewer sees it, or the authors', as they do */
				withEditors: string;
				/** The authors', as the editors see it */
				authors: string;
				reviewers: string;
			};
			/** Who can read it. Shown above the messages, and again where one is written. */
			audience: {
				editors: string;
				/** The authors', to them and to the editors */
				author: string;
				authors: string;
				/** To the reviewer */
				reviewer: string;
				/** To the editors. Takes `{reviewer}`, such as "Reviewer Otter". */
				private: string;
				/** The reviewers', to one of them. Each takes `{reviewer}`, what the others call the
				 * reader; the second is for when they see their name too. */
				discussion: string;
				discussionNamed: string;
				/** The same, to the editors */
				discussionEditors: string;
			};
			/** Who wrote a message. */
			by: {
				you: string;
				/** An editor, to a reviewer or an author. Takes `{role}`. */
				editor: string;
				author: string;
				/** A venue's admin who has no role on the paper */
				admin: string;
				/** Someone who erased their account */
				erased: string;
			};
			edited: string;
			/** In place of a withdrawn message, or above it for whoever can still read it. */
			withdrawn: string;
			withdrawnVisible: string;
			/** In place of a message an editor hid, then above it for its writer and for editors */
			hidden: string;
			hiddenMine: string;
			hiddenVisible: string;
			/** In the discussion, when a review changes. Takes `{reviewer}`; the second is the
			 * reader's own. */
			revised: string;
			revisedMine: string;
			/** The reviews, which can be opened above the discussion */
			reviews: string;
			empty: string;
			closed: string;
			/** The same, of the authors' */
			closedAuthors: string;
			/** The same, of the reviewers' */
			closedReviewers: string;
			/** To a paper's editors, while its reviewers have no discussion yet: what it is waiting
			 * for, or that they can open it. */
			discussion: {
				ready: string;
				waiting: { submitted: string; complete: string; editor: string };
				separate: string;
			};
			/** Longer than a message can be */
			tooLong: string;
			/** From a review to its writer's conversation with the editors */
			ask: string;
			field: { message: NotedTextFieldText; edit: TextFieldText };
			/** Beneath the message box. */
			told: string;
			leave: string;
			button: {
				send: ButtonText;
				edit: ButtonText;
				save: ButtonText;
				cancel: ButtonText;
				withdraw: ConfirmButtonText;
				hide: ButtonText;
				show: ButtonText;
				openDiscussion: ButtonText;
			};
			/** The list on a paper's page. */
			list: {
				header: string;
				none: string;
				/** Each takes `{count}`; the last takes `{date}`. */
				count: string;
				one: string;
				unread: string;
				latest: string;
			};
		};
		submissionDraft: {
			title: string;
			/** Who can see a draft, and that it saves itself. */
			intro: string;
			/** In a list, a draft whose paper has no title yet. */
			untitled: string;
			/** In a list, before the date a draft was last changed. */
			edited: string;
			/** After a question that can be left unanswered. */
			optional: string;
			/** The empty choice in a list of answers. */
			choose: string;
			/** A field is over its length. Takes `{limit}`. */
			tooLong: string;
			/** Asked when leaving with words that could not be saved. */
			leave: string;
			header: {
				drafts: string;
				details: string;
				authors: string;
				files: string;
				questions: string;
				payment: string;
				submit: string;
			};
			authors: {
				/** Who to list, and what an account lets a co-author do. */
				note: string;
				/** After the submitter's own name. */
				you: string;
				/** Beside an author without an account. */
				noAccount: string;
			};
			payment: {
				/** Takes `{type}` and `{cost}`. */
				cost: string;
				/** Nobody else with an account is listed. */
				sole: string;
				/** Takes `{count}`. */
				balance: string;
			};
			/** What is left to do before submitting, by DraftProblem. */
			problem: {
				type: string;
				title: string;
				abstract: string;
				people: string;
				duplicates: string;
				/** Takes `{count}`. */
				tooMany: string;
				files: string;
				reports: string;
				/** A file is still on its way. */
				uploading: string;
				questions: string;
				/** Takes `{sum}` and `{cost}`. */
				payments: string;
				tokens: string;
				length: string;
			};
			field: {
				title: TextFieldText;
				abstract: TextFieldText;
				expertise: NotedTextFieldText;
				note: TextFieldText;
				author: TextFieldText;
				name: TextFieldText;
				email: TextFieldText & { invalid: string };
				affiliation: TextFieldText;
			};
			/** The files the venue takes. */
			files: {
				/** What a kind takes. Takes `{formats}` and `{size}`. */
				takes: string;
				/** Who will open it. */
				audience: { editors: string; assigned: string };
				/** The control that chooses a file, and replaces one. */
				choose: string;
				replace: string;
				/** Takes `{name}` and `{percent}`. */
				uploading: string;
				/** Everything is sent, and the server is reading it. Takes `{name}`. */
				checking: string;
				/** The venue changed what it takes since this was uploaded. */
				outdated: string;
				/** Why a chosen file wasn't sent. `large` takes `{size}`. */
				problem: { format: string; large: string; empty: string };
				/** Asked when leaving during an upload. */
				leave: string;
				/** That files aren't given to anyone else. */
				kept: string;
				/** The box saying a PDF's report was read, at a venue that asks. */
				read: string;
				/** The place for a version of a PDF for people who can't read it. */
				accessible: {
					/** Takes `{name}`, the kind of file. */
					header: string;
					about: string;
					/** That other formats store names too, which the report doesn't cover. */
					names: string;
				};
			};
			/** Under each question: who will read the answer. */
			audience: { editors: string; assigned: string };
			/** The line that follows the form, saying whether it is saved. `saved` takes `{time}`. */
			status: { saved: string; saving: string; failed: string; stale: string; tooLong: string };
			button: {
				start: ButtonText;
				retry: ButtonText;
				reload: ButtonText;
				delete: ConfirmButtonText;
				addAuthor: ButtonText;
				addWithoutAccount: ButtonText;
				up: ButtonText;
				down: ButtonText;
				remove: ButtonText;
				download: ButtonText;
				checkFile: ButtonText;
				removeFile: ConfirmButtonText;
				/** The confirmation takes `{payment}`. */
				submit: ConfirmButtonText;
				/** When the submitter pays nothing. */
				submitFree: ConfirmButtonText;
			};
			feedback: {
				notLoggedIn: string;
				/** The draft is gone, or is somebody else's; the page can't tell which. */
				notFound: string;
				notLoaded: string;
				/** The venue has stopped reviewing papers here since this was begun. */
				notHosting: string;
				/** What is left to do, before the list of `problem`s. */
				remaining: string;
				ready: string;
				/** Others are paying, and the venue's review waits for them. */
				waits: string;
				/** The venue's questions changed while the form was open. */
				questionsChanged: string;
			};
		};
		newSubmission: {
			title: string;
			/** The title in a payment-free venue, where nobody pays. */
			titleFree: string;
			header: {
				details: string;
				payment: string;
				authors: string;
				submit: string;
			};
			paragraph: {
				intro: string;
			};
			feedback: {
				notLoaded: string;
				notLoggedIn: string;
				duplicateScholars: string;
				incompletePayment: string;
				/** The submitter can pay, and nobody else is paying. */
				sufficientBalance: string;
				/** The submitter can pay their share; co-authors pay the rest. */
				sufficientShare: string;
				/** The submitter pays nothing; others pay it all. */
				othersPay: string;
				onlyAuthors: string;
			};
			button: {
				removeAuthor: ButtonText;
				addAuthor: ButtonText;
				checkPayments: ButtonText;
				submit: ButtonText;
				/** The submit button in a payment-free venue. */
				submitFree: ButtonText;
			};
			note: {
				payment: string;
				authors: string;
				/** Shown to a venue admin, who may record a submission on behalf of its
				 * authors: the author rows are theirs to fill in, not the admin's. */
				onBehalf: string;
				balance: string;
				/** Shown whenever someone other than the submitter pays, whatever they hold: the
				 * submitter isn't told whether a co-author can. */
				othersShort: string;
				approve: string;
				/** Shown when a balance check fails: how to earn the tokens.
				 * {venue} is the venue's URL. */
				earnTokens: string;
				/** The submitter holds another currency that converts into this venue's: `{held}`
				 * `{name}`, `{gets}` `{currency}`, `{link}`. */
				convert: string;
			};
			field: {
				authorOrcid: TextFieldText & {
					unknownScholar: string;
					/** Shown on the row that repeats an author named above it. */
					duplicate: string;
				};
			};
			slider: {
				payment: SliderText;
			};
			table: {
				orcid: string;
				name: string;
				payment: string;
				removeAuthor: string;
			};
			options: {
				submissionType: OptionsText;
				previous: OptionsText;
			};
			/** Cost message above the authors form; "{type}" and "{cost}" are substituted. */
			cost: string;
			/** A sole author's payment, which is the whole cost. Takes `{cost}`. */
			fixedPayment: string;
			error: {
				balanceCheck: string;
				insufficentFunds: string;
			};
		};
		bulkImport: {
			title: string;
			header: {
				csv: string;
				mapping: string;
				rows: string;
				submit: string;
			};
			paragraph: {
				intro: string;
				mintSummary: string;
				/** Says how many rows are already at this venue and so will not be
				 * written, so the size of the batch is a decision rather than a
				 * discovery. `{count}` rows. */
				skipping: string;
				/** Shown instead of `skipping` (and the mint summary) when every row is
				 * already at this venue, so there is nothing to import -- the reason the
				 * submit button is inactive. */
				allSkipped: string;
				/** One name in a role's column matched no volunteer and will be kept as an
				 * unmatched assignment. `{role}` is the venue's own name for the role. */
				unseatedOne: string;
				/** Several names in a role's column matched no volunteer. `{count}` names,
				 * `{role}` the venue's own name for the role. */
				unseatedMany: string;
			};
			note: {
				csv: string;
				/** Explains the column mapping panel: the importer reads any CSV with
				 * a header row, and these menus say which of its columns feeds which
				 * field. */
				mapping: string;
			};
			feedback: {
				notLoaded: string;
				notAdmin: string;
				/** Shown when parsed records had a different number of cells than the
				 * header, which means columns shifted and data was dropped. `{lines}`
				 * is the list of lines those records start on. */
				raggedRows: string;
				/** Names the CSV columns no field is reading, so they are visibly
				 * ignored rather than silently dropped. `{columns}` is the list. */
				ignoredColumns: string;
				/** Shown when the CSV has no column feeding a field the importer
				 * cannot do without. `{fields}` is the list. */
				missingRequired: string;
				/** Announced when a file parses, since the native file control goes
				 * back to saying nothing is chosen. `{count}` rows, `{name}` file. */
				loaded: string;
				/** Names the file the current rows came from. `{name}`, `{count}`. */
				loadedFrom: string;
				/** Stands in for a file name when the CSV was pasted rather than
				 * uploaded, so both paths can say where the rows came from. */
				pastedSource: string;
				/** Warns that two of the venue's top-priority roles both have a
				 * column, which the database refuses. `{roles}` is the list. */
				twoTopRoles: string;
				/** Reports a partial import: `{imported}` submissions written and
				 * `{skipped}` left out because they were already at the venue. Uses the
				 * database's count, so it also names rows the form did not know about. */
				skipped: string;
			};
			field: {
				title: TextFieldText;
				externalID: TextFieldText;
				expertise: TextFieldText;
				previousID: TextFieldText;
				note: TextFieldText;
				person: TextFieldText;
				csvUpload: { label: string };
				csvPaste: NotedTextFieldText;
				importNote: NotedTextFieldText;
			};
			options: {
				defaultSubmissionType: OptionsText;
				submissionType: OptionsText;
				/** One menu per import field, choosing which CSV column feeds it. */
				mapField: {
					title: OptionsText;
					externalID: OptionsText;
					expertise: OptionsText;
					submissionType: OptionsText;
					previousID: OptionsText;
					note: OptionsText;
					/** The column naming who to seat on each submission. */
					person: OptionsText;
				};
				/** The choice offered when a field should read no column at all. */
				unmapped: string;
				/** Which column names the holder of one venue role. `{role}` is the
				 * venue's own name for it. */
				roleColumn: OptionsText;
				/** Which submission type one value in the file's type column becomes. */
				typeValue: OptionsText;
			};
			button: {
				addRow: ButtonText;
				removeRow: ButtonText;
				applyDefault: ButtonText;
				parseCSV: ButtonText;
				submit: ButtonText;
				/** Used in place of `submit` when any row names a person in a role
				 * column, so the importer confirms that everyone named agreed to the
				 * work before they are seated. */
				submitNamed: ConfirmButtonText;
			};
			column: {
				title: string;
				externalID: string;
				expertise: string;
				submissionType: string;
				previousID: string;
				note: string;
				person: string;
			};
			row: {
				invalid: {
					title: string;
					externalID: string;
					duplicateRow: string;
				};
				/** Marks a row whose manuscript is already at this venue. Not an error:
				 * that row is left out and the rest of the file still imports. A link to
				 * that manuscript follows the message, so keep it one whole sentence that
				 * introduces it: which paper is already here is what tells a re-exported
				 * queue apart from two papers sharing one ID. */
				skipped: string;
			};
			type: {
				/** Heading for matching the file's own type names to the venue's. */
				header: string;
				/** Explains that each distinct value becomes one submission type. */
				note: string;
				/** Shown instead when the file has no type column, so one type
				 * applies to every row. */
				noColumn: string;
				/** One value and how many rows carry it. `{value}`, `{count}`. Written
				 * so it reads correctly at a count of one without pluralizing, since
				 * nothing in this app pluralizes. */
				value: string;
				/** Flags values matching no submission type by name, which take the
				 * default. `{values}` is the list. */
				unmatched: string;
			};
			person: {
				/** Shown beside a name matching nobody who holds that role. Kept very
				 * short: it sits in a table cell barely wider than one word, and the
				 * consequence is explained once above the table instead of once per
				 * row. Says what is true of the name rather than naming the role,
				 * which the column heading already does. */
				unmatched: string;
				/** Explains, above the table, what an unmatched name means — that the
				 * submission imports with nobody in that role rather than failing. */
				unmatchedNote: string;
				/** Shown in place of the person column when no role has anyone in it. */
				noRole: string;
				/** Explains that a row naming nobody falls back to the venue's sole
				 * editor, when it has one. */
				note: string;
				/** Heading for matching columns of names to the venue's roles. */
				header: string;
				/** Warns that one row seats the same person in two roles, which is
				 * allowed but paid twice. */
				doubleSeated: string;
			};
		};
		submissions: {
			title: string;
			tip: {
				/** The volunteering prompt, once for every role that takes offers the viewer can see: volunteer for
				 * what you are most qualified to evaluate. */
				offer: string;
				/** One line per role with an offer limit, below the prompt: {role}, then {used} of
				 * {limit} offers. */
				offerBudget: string;
				/** Follows the budget: what counts toward it, and how to move an offer. */
				offerBudgetNote: string;
			};
			cell: {
				you: string;
				assigned: string;
				conflicted: string;
				offers: string;
				offersClosed: string;
				/** Shown in place of the offer buttons when the submission's editor has closed
				 * volunteering for it, whether or not seats remain. */
				notOpenToVolunteers: string;
				/** Shown to a volunteer in place of the withdraw button once an approver has declined
				 * their offer; the approver's reason follows it. */
				declined: string;
				/** Shown in place of the offer buttons when the scholar has used their whole
				 * offer limit for the role. */
				offerLimitReached: string;
				/** Hover text on the lock that stands in for an author list or a
				 * manuscript ID withheld from a role that cannot see author
				 * information. */
				anonymized: string;
			};
			feedback: {
				notLoaded: string;
				noSubmissions: string;
				/** Shown instead of noSubmissions to a visitor who isn't signed in: they see none because they aren't, not because there are none. */
				logIn: string;
				noneFiltered: string;
				/** A search, which covers active and done submissions, matched none of them. */
				noneMatch: string;
				/** The list is reloading after a mode switch, or fetching done submissions for a search. */
				loading: string;
				/** Done mode, when the venue has no done submissions visible to the viewer. */
				noneDone: string;
				/** No scholar matched the email or ORCID typed into the batch form. */
				scholarNotFound: string;
				/** A scholar and role are resolved; the selection bar can assign them. */
				batchReady: string;
			};
			options: {
				batchRole: OptionsText;
				/** The per-row choice of editor for a submission with none. `later` leaves it
				 * unassigned; `default` marks the venue's default editor, taking `{name}`. */
				editorPick: OptionsText & { later: string; default: string };
			};
			checkbox: {
				/** Narrows the list to submissions with no editor. */
				needsEditor: string;
				/** Narrows it to papers reviewed here that need something. Takes `{count}`. */
				attention: string;
			};
			/** The list shows one state at a time: submissions still being reviewed
			 * (the default), or done ones. */
			mode: {
				active: string;
				done: string;
			};
			/** Beside the mode choice while the search box has text: a search ignores it. */
			note: {
				searchesAll: string;
			};
			button: {
				batchFind: ButtonText;
				sortPaymentFirst: ButtonText;
				sortPaymentLast: ButtonText;
				sortTitleAsc: ButtonText;
				sortTitleDesc: ButtonText;
				sortIDAsc: ButtonText;
				sortIDDesc: ButtonText;
				sortCreatedNewest: ButtonText;
				sortCreatedOldest: ButtonText;
				declareConflict: ButtonText;
				offer: ButtonText;
				withdraw: ButtonText;
				/** Take on a submission nobody is editing yet. */
				claimEditor: ButtonText;
			};
			headers: {
				payment: string;
				title: string;
				authors: string;
				expertise: string;
				id: string;
				created: string;
				progress: string;
			};
			field: {
				title: NotedTextFieldText & { invalid: string };
				expertise: NotedTextFieldText;
				manuscriptID: NotedTextFieldText & { invalid: string };
				previousID: NotedTextFieldText;
				note: NotedTextFieldText;
				filter: TextFieldText;
				batchAssign: TextFieldText & { invalid: string };
			};
			status: {
				/** Every charge on the submission is approved. Says nothing about a
				 * submission that was never charged — see `free`. */
				paid: string;
				/** Charges not yet approved, including a co-author's still waiting for
				 * their approval. `{count}` of them. */
				pending: string;
				/** Nothing was ever charged for this submission: it was imported, or
				 * its venue is payment-free. Distinct from `paid`, which the column
				 * used to claim for these too. */
				free: string;
				/** Submission is still in review. */
				reviewing: string;
				/** Submission has been marked done. */
				done: string;
				/** Its authors took it out of review. */
				withdrawn: string;
				/** An editor rejected it without review. */
				rejected: string;
				/** Its authors were sent a decision. */
				decided: string;
				/** In place of `reviewing` on a paper whose review is over but whose pay isn't settled. */
				toClose: string;
				/** Reviewed here, and waiting for an editor to check it. */
				unchecked: string;
				/** With its authors, to correct. */
				returned: string;
				/** Nobody holds the venue's editor role on this submission, so no assignment
				 * on it can be approved and it cannot be marked done. */
				needsEditor: string;
			};
			/** The page's actions row. */
			action: {
				/** Start a submission at a venue that charges for one. */
				newSubmission: string;
				/** The same, at a payment-free venue, where nothing is paid. */
				newSubmissionFree: string;
				/** Admins and editors: bring in submissions that pre-date the venue's launch. */
				import: string;
				/** Match the names an import could not, with the count waiting as a badge. */
				match: string;
				/** Admins: look up whether a list of manuscript IDs has been paid for. */
				checkPayments: string;
				/** Admins and editors: seat people on existing submissions from a pasted list. */
				assignList: string;
			};
			/** Narrowing the list to (or away from) manuscript IDs pasted from the venue's
			 * reviewing system. */
			/** Under the search box when it holds a pasted list of manuscript IDs. */
			search: {
				/** How the box was read. Takes `{count}`, the IDs pasted, and `{found}`, how many
				 * match a submission here. */
				list: string;
				/** The IDs matching nothing here. Takes `{count}` and `{ids}`. */
				notFound: string;
				/** Show only the pasted IDs, active or done. */
				only: string;
				/** Show everything but the pasted IDs, in the state chosen above: with the reviewing
				 * system's open list, what is left was decided there. */
				except: string;
			};
			/** Selecting submissions and acting on them all at once: admins and editors may do
			 * anything here, approvers may assign in the roles they approve. */
			bulk: {
				/** Above the table while nothing is selected. */
				hint: string;
				/** Screen-reader label of the header checkbox. */
				selectAll: string;
				/** Screen-reader label of a row's checkbox. Takes `{id}`. */
				selectRow: string;
				/** Above the actions. Takes `{count}`. */
				selected: string;
				options: OptionsText;
				/** The choices, by action. */
				action: {
					assignEditors: string;
					assignRole: string;
					closePayEditors: string;
					closePayNobody: string;
					closeToVolunteers: string;
					openToVolunteers: string;
					refund: string;
					delete: string;
				};
				/** The button for each action. Each takes `{count}`; the assigning ones also take
				 * `{role}`. */
				button: {
					assignEditors: ConfirmButtonText;
					/** Seating someone else: asks whether they agreed. */
					assignRole: ConfirmButtonText;
					/** Seating yourself: nothing to confirm. */
					assignRoleSelf: ButtonText;
					/** Seating someone at their cap. */
					assignRoleOverCap: ConfirmButtonText;
					closePayEditors: ConfirmButtonText;
					closePayNobody: ConfirmButtonText;
					closeToVolunteers: ConfirmButtonText;
					openToVolunteers: ConfirmButtonText;
					refund: ConfirmButtonText;
					delete: ConfirmButtonText;
				};
				/** The editor-assigning action's instructions, about choosing in each row.
				 * Takes `{role}`. */
				assignEditorsNote: string;
				/** What an action did. Each `{ids}` is a list of manuscript IDs. */
				result: {
					/** Closed, with editors paid. Takes `{ids}`, `{tokens}`. */
					closedPaid: string;
					/** Closed paying editors, but none was seated. Takes `{ids}`. */
					closedNoEditors: string;
					/** Closed, paying no one. Takes `{ids}`. */
					closedUnpaid: string;
					/** Unpaid assignments a close removed. Takes `{count}`. */
					removed: string;
					/** The same, for one. */
					removedOne: string;
					/** Takes `{ids}`. */
					offersClosed: string;
					/** Takes `{ids}`. */
					openedToVolunteers: string;
					/** Takes `{ids}`. */
					deleted: string;
					/** Takes `{ids}`. */
					refunded: string;
					/** Takes `{role}`, `{ids}`. */
					editorsAssigned: string;
					/** Takes `{name}`, `{role}`, `{ids}`. */
					roleAssigned: string;
					/** Nothing selected could be changed. */
					none: string;
					/** After the first IDs of a long list. Takes `{count}`. */
					more: string;
				};
				/** Why the page itself left a selected submission alone. */
				skip: {
					/** Takes `{role}`. */
					hasEditor: string;
					/** Takes `{role}`. */
					noPick: string;
					notYours: string;
					already: string;
				};
				feedback: {
					/** Before the submissions an action left alone, with why. */
					skipped: string;
					/** A close the reserve could not cover. Takes `{shortfall}`. */
					insufficient: string;
				};
				/** Why a submission was or was not acted on, by verdict. */
				verdict: {
					missing: string;
					recused: string;
					/** Its authors haven't all paid, so it can't be opened. */
					unpaid: string;
					/** Reviewed here, and no editor has checked it. */
					unchecked: string;
					/** Reviewed here, and not decided, withdrawn or rejected. */
					undecided: string;
					/** Its authors withdrew it, which settled its payments. */
					withdrawn: string;
					/** Likewise when an editor rejected it without review. */
					rejected: string;
					/** Its authors were sent a decision. */
					decided: string;
					done: string;
					unpriced: string;
					unanswered: string;
					closed: string;
					updated: string;
					charged: string;
					paid: string;
					deleted: string;
					/** The reserve cannot cover a refund, so nothing changed. */
					short: string;
					refunded: string;
				};
			};
		};
		/** The admin page that takes a list of manuscript IDs from the venue's reviewing
		 * system and says which have been paid for here, and who to write to about the
		 * rest. */
		submissionPayments: {
			title: string;
			/** Markdown. What to paste and what comes back. */
			intro: string;
			/** Only a venue admin can read the charges made to the venue. */
			notAdmin: string;
			/** The venue charges nothing, so there is nothing to check. */
			paymentFree: string;
			/** The venue could not be loaded. */
			notLoaded: string;
			field: { ids: NotedTextFieldText };
			button: {
				check: ButtonText;
				/** Copies the address of every author with an unpaid charge, comma-separated,
				 * to paste into one message. */
				copyEmails: ButtonText;
			};
			/** Above the results. `{count}` IDs checked, then one count per state. */
			summary: string;
			headers: { id: string; submission: string; status: string; contact: string };
			/** One per state, matching `PaymentCheck` in submissionPayment.ts. */
			status: {
				/** No submission at the venue has this ID. */
				missing: string;
				/** At least one charge is not approved. */
				outstanding: string;
				/** Bulk-imported, so nobody was charged here. */
				imported: string;
				/** Every charge approved. */
				paid: string;
				/** Submitted at no cost. */
				free: string;
			};
			/** What the "Write to" column says. */
			contact: {
				/** Nobody here knows who the authors are, so the reviewing system is where
				 * to find them. */
				missing: string;
				/** Same, for a submission that was imported rather than paid for. */
				imported: string;
				/** Follows an author's name: their charge awaits their approval. */
				proposed: string;
				/** Follows an author's name: they declined their charge. */
				declined: string;
				/** Follows an author's name: their charge could not be read. */
				unknown: string;
				/** In place of an email for an author who has not given one. */
				noEmail: string;
			};
		};
		/** The page that seats people in one role on submissions the venue already has, from
		 * a pasted list of manuscript IDs and names, as made in the venue's reviewing system. */
		assignList: {
			title: string;
			/** Markdown. What to paste, and that nothing is assigned until confirmed. */
			intro: string;
			/** Only admins and the venue's top-role holders may use it. */
			notAllowed: string;
			notLoaded: string;
			options: { role: OptionsText };
			field: { list: NotedTextFieldText };
			button: {
				check: ButtonText;
				/** `{count}` lines will be assigned or kept; confirms the people agreed. */
				assign: ConfirmButtonText;
				/** The same, when assigning puts someone past the papers cap they set. */
				assignOverCap: ConfirmButtonText;
				/** Clears the list after an assignment, for the next one. */
				another: ButtonText;
			};
			headers: { id: string; submission: string; written: string; who: string; status: string };
			/** After checking: `{ready}` to assign, `{keep}` kept for matching, `{problems}` that
			 * will be skipped. */
			summary: string;
			/** After assigning: `{seated}`, `{kept}`, `{skipped}`. */
			result: string;
			/** The list, role or a choice changed since it was checked. */
			stale: string;
			/** Some lines name somebody several volunteers could be; choose first. */
			unresolved: string;
			/** Beneath a person past their cap: `{used}` papers, plus this list's, of `{cap}`. */
			overCap: string;
			/** Before `holder` on a line whose seat someone else holds. */
			heldBy: string;
			/** Why a line will send nothing, decided before checking. */
			local: {
				noID: string;
				nobody: string;
				ambiguous: string;
				/** An email address belonging to none of the role's volunteers. */
				emailUnmatched: string;
				repeated: string;
				/** Not checked yet. */
				unchecked: string;
			};
			/** One per verdict of public.assign_submissions. */
			verdict: {
				missing: string;
				duplicate: string;
				done: string;
				recused: string;
				not_volunteer: string;
				author: string;
				conflicted: string;
				already: string;
				held: string;
				unpaid: string;
				/** Reviewed here, and no editor has checked it, its authors withdrew it or an editor rejected it. */
				unchecked: string;
				/** Reviewed here, where reviewers are invited instead. */
				invite: string;
				waiting: string;
				ready: string;
				keep: string;
				seated: string;
				kept: string;
			};
		};
		/** The page listing assignments an import could not match to a scholar. */
		unmatched: {
			title: string;
			note: string;
			/** Nothing the viewer could match is waiting. */
			empty: string;
			headers: { name: string; role: string; count: string; scholar: string };
			/** Nobody holds the role yet, so there is no one to match. `{role}`. */
			noCandidates: string;
			/** For admins only: adding someone who is not in the role yet, once they have
			 * agreed to it, and matching them in the same step. */
			add: {
				/** Reveals the scholars whose name has the same words as the imported one. */
				find: ButtonText;
				/** Nobody on the platform has that name. `{name}`. */
				nobody: string;
				/** Seats the chosen scholar and matches them. `{name}` and `{role}` in the
				 * label, tip and warning, because confirming that the RIGHT person agreed to the
				 * RIGHT role is the whole point of the confirmation. */
				button: ConfirmButtonText;
			};
			button: { match: ButtonText; dismiss: ButtonText };
			feedback: {
				/** `{name}` matched to exactly one assignment. */
				matchedOne: string;
				/** `{name}` matched to `{count}` assignments. */
				matchedMany: string;
				/** Appended when rows were left: `{skipped}`. */
				skipped: string;
			};
		};
		submission: {
			title: string;
			subtitle: string;
			tip: {
				newAssignment: string;
				/** Instead, on a paper reviewed here. */
				invite: string;
			};
			/** To someone whose offer to review was accepted, before its files open to them. */
			confirm: { text: string; policies: string; agree: ButtonText; conflict: ConfirmButtonText };
			/** Reviews of a paper reviewed here. */
			reviews: {
				header: string;
				/** To a reviewer who hasn't started. Takes `{role}`, and `{date}` if there is one. */
				write: string;
				writeDue: string;
				/** To one who has, likewise. */
				continue: string;
				continueDue: string;
				/** To one who never submitted theirs, and no longer can. Takes `{role}`. */
				unsent: string;
				/** To someone who has reviewed the paper, whether or not anyone else has. */
				others: string;
				othersSeparate: string;
				/** Beneath another reviewer's review that says more to the editors. */
				partial: string;
				/** After a review's role: whose it is. */
				yours: string;
				by: string;
				erased: string;
				/** Each takes `{date}`. */
				submitted: string;
				revised: string;
				button: { start: ButtonText; continue: ButtonText; revise: ButtonText; read: ButtonText };
				/** To a reviewer asked to improve theirs. Takes `{role}`, and `{date}` if it has one. */
				improve: string;
				improveDue: string;
				/** Where a review stands, to whoever answers it. */
				waiting: string;
				/** Each takes `{date}`. */
				answered: Record<'accepted' | 'returned' | 'withheld', string>;
				/** The same, to its writer. */
				answeredYours: Record<'accepted' | 'returned' | 'withheld', string>;
				paid: string;
				unpaid: string;
				paidYou: string;
				unpaidYou: string;
				/** Beneath an accepted review that was submitted again. */
				revisedSince: string;
				/** Its writer has declared a conflict, or become an author, since. */
				conflicted: string;
				accept: ConfirmButtonText;
				acceptAndPay: ConfirmButtonText;
				return: ConfirmButtonText;
				withhold: ConfirmButtonText;
				message: NotedTextFieldText & { invalid: string };
				reason: NotedTextFieldText & { invalid: string };
				due: TextFieldText & { invalid: string };
				/** Whether a withheld review is paid for. `{amount}` is the tokens. */
				payQuestion: string;
				payYes: string;
				payNo: string;
				history: ButtonText;
				hideHistory: ButtonText;
				/** Heads an earlier version. Takes `{version}` and `{date}`. */
				version: string;
				/** From someone's row to their review. */
				answerIt: string;
			};
			cell: {
				proposesToPay: string;
				paid: string;
				declinedToPay: string;
				nonPaying: string;
				/** Beside an author without an account. */
				noAccount: string;
				/** What became of their invitation. `{date}` is when it was sent. */
				invited: string;
				inviteExpired: string;
				inviteFailed: string;
				notInvited: string;
				/** Beside an author who said they aren't one. */
				disowned: string;
				anonymized: string;
				you: string;
				/** Precedes the approver who declined an offer, in the declined offer's row. */
				declinedBy: string;
				/** Under the buttons of any row with an Assign button: assign in the venue's
				 * reviewing system first, and only once the scholar has agreed. */
				compensationOnly: string;
				/** Takes `{date}`. */
				dueBy: string;
				/** After whether someone's request for more time was answered. Takes `{date}`. */
				askedUntil: string;
				answerBy: string;
				/** Takes `{date}`. After `answerBy`. */
				reminded: string;
				/** Takes `{date}`. In place of `reminded` until then. */
				remindOn: string;
				remindOff: string;
				/** The same for the reminders about a review: before it is due, and once it is late */
				dueSoonOff: string;
				overdueOn: string;
				overdueOff: string;
				/** Marks a reminder someone changed. */
				reworded: string;
				/** Who an emailed invitation was sent to, once accepted. Takes `{name}`. */
				invitedAs: string;
			};
			/** An editor checking a paper before anyone reviews it. */
			check: {
				header: string;
				/** What passing it does, and what to do if it doesn't. */
				intro: string;
				noItems: string;
				pass: ButtonText;
				/** In place of `pass` while something isn't ticked. */
				passAnyway: ConfirmButtonText;
				/** Opens the letter. */
				return: ButtonText;
				letter: NotedTextFieldText & { invalid: string };
				send: ConfirmButtonText;
				close: ButtonText;
				/** In place of `close` once something is written. */
				discard: ConfirmButtonText;
				/** Takes `{date}`; the editor's name follows. */
				passed: string;
				/** Instead, to an editor whose authors have the paper. */
				returned: string;
				sent: string;
				/** Rejecting the paper without review: opens the letter. */
				reject: ButtonText;
				rejectLetter: NotedTextFieldText & { invalid: string };
				rejectSend: ConfirmButtonText;
				/** What authors get back, with the venue's choice selected. */
				refund: OptionsText;
				/** Heads the list of who gets what. */
				shares: string;
				/** After an author's name. Takes `{back}` and `{paid}`. */
				getsBack: string;
				/** In place of the name of an author the editor may not see. */
				anAuthor: string;
				/** After the editor's name. Takes `{amount}`. */
				isPaid: string;
				/** After the editor's name, when the venue hasn't said what they are paid. */
				payUnset: string;
				/** Returning or rejecting it cancels invitations nobody has answered. Takes `{count}`. */
				cancels: string;
				noneHavePaid: string;
				/** Once rejected, what happened to the tokens. */
				rejected: Record<'returned' | 'waiting' | 'kept' | 'none', string>;
				/** Also, when the venue can't pay its editor yet. */
				rejectedUnpaid: string;
			};
			letters: {
				header: string;
				/** Takes `{date}`. */
				returned: string;
				rejected: string;
				/** One the venue has a name for; takes `{decision}` and `{date}`. */
				decision: string;
				/** Before the name of who wrote it, which only editors see. */
				by: string;
				/** Takes `{count}`. */
				earlier: string;
			};
			/** What was decided about it, and what was recommended before. */
			decision: {
				header: string;
				/** Takes `{decision}` and `{date}`. */
				released: string;
				by: string;
				/** For a request to revise. `due` takes `{date}`, and `cost` `{cost}`. */
				due: string;
				noDue: string;
				cost: string;
				/** The reviews, to authors, and when there are none for them. */
				reviews: string;
				noReviews: string;
				/** The same, to an editor, who has read the reviews in full. */
				authorsRead: string;
				/** What someone recommended. Takes `{role}`, `{decision}` and `{date}`. */
				recommended: string;
				note: string;
				erased: string;
				/** Why a decision replaced the one before it, and that one. Takes `{decision}` and `{date}`. */
				reason: string;
				replaced: string;
				earlierLetter: string;
				button: {
					decide: ButtonText;
					continue: ButtonText;
					correct: ButtonText;
					continueCorrection: ButtonText;
					recommend: ButtonText;
					change: ButtonText;
					use: ConfirmButtonText;
				};
			};
			/** An author correcting a paper its editor returned. */
			corrections: {
				header: string;
				intro: string;
				save: ButtonText;
				send: ConfirmButtonText;
				unsaved: string;
				saved: string;
				sent: string;
				/** Before what is left to do. */
				remaining: string;
				/** Another author saved first. */
				stale: string;
				reload: ButtonText;
				leave: string;
			};
			/** Changes to who wrote a paper after it was submitted. */
			authorChanges: {
				/** Opens the form, and what the form is for. */
				open: ButtonText;
				note: string;
				/** What a change means for messages already sent */
				readers: string;
				reason: TextFieldText;
				propose: ButtonText;
				close: ButtonText;
				sent: string;
				/** Why the request can't be sent yet. */
				problem: {
					people: string;
					duplicates: string;
					tooMany: string;
					unchanged: string;
					reason: string;
				};
				/** Introduces a request: `{name}` proposed it on `{date}`. */
				proposed: string;
				/** The same for a change an editor made to answer someone who disowned the paper. */
				settled: string;
				/** Beside someone the request adds, and before those it removes. */
				added: string;
				removed: string;
				why: string;
				answer: string;
				/** To authors, on an open request. */
				waiting: string;
				/** To an editor the request would make an author. */
				ownAuthorship: string;
				response: TextFieldText;
				approve: ConfirmButtonText;
				decline: ConfirmButtonText;
				cancel: ConfirmButtonText;
				status: { proposed: string; approved: string; declined: string; cancelled: string };
				/** Heads the settled requests. Takes `{count}`. */
				past: string;
			};
			/** Above the reason field when declining an offer. Declining is optional, so this says
			 * so, and that the reason goes to the volunteer. */
			declineOfferPrompt: string;
			/** Above the reason field when declining a compensation claim. */
			declineClaimPrompt: string;
			/** The last choice beside the venue's decline reasons: none of them fits, so the
			 * approver writes the reason themselves. */
			declineOwnReason: string;
			answers: {
				/** An author agreed to a statement. */
				agreed: string;
				/** Who can read an answer, shown to those who read them all. */
				audience: { editors: string; assigned: string };
			};
			files: {
				/** Under the section's heading. */
				recorded: string;
				/** Beside each version. Takes `{version}` and `{date}`. */
				version: string;
				/** Marks one that arrived after the viewer was assigned. */
				isNew: string;
				/** Opens the versions before the latest. Takes `{count}`. */
				earlier: string;
				/** Beside a ZIP. */
				zip: string;
				/** The authors' controls to add a version, and a file they didn't send at first. */
				replace: string;
				choose: string;
				uploaded: string;
				/** What each group is told about whether files can change. */
				author: { open: string; locked: string; allowed: string };
				editor: { locked: string; allowed: string };
				download: ButtonText;
				check: ButtonText;
				allow: ConfirmButtonText;
				stop: ButtonText;
				/** A version of a PDF for people who can't read it, and asking for one. Nobody is
				 * told who asked, so nothing here may suggest it. */
				accessible: {
					/** Takes `{name}`, the kind of file. */
					header: string;
					/** That someone asked, to each group. Takes `{date}`. */
					asked: { author: string; editor: string; assigned: string };
					/** Beside an author's control to add one. */
					adding: string;
					/** To someone assigned, after the editor closed the last request. */
					closed: string;
					/** Opens what asking shares, and the button to ask. */
					cannot: string;
					sharing: string;
					ask: ButtonText;
					close: ConfirmButtonText;
				};
			};
			header: {
				abstract: string;
				files: string;
				answers: string;
				authors: string;
				venue: string;
				assignments: string;
				expertise: string;
				note: string;
				/** The section where authors and the editor correct the manuscript IDs. */
				manuscript: string;
			};
			feedback: {
				notLoaded: string;
				/** After the editor steps down: where the submission went. */
				steppedDown: string;
				/** Shown instead of notLoaded to a visitor who isn't signed in, who is usually following a link from an email. */
				logIn: string;
				/** The viewer may not see this submission. */
				confidential: string;
				/** Shown to a venue admin or editor who wrote this submission or declared a conflict with it, explaining why its assignments and controls are missing. */
				recused: string;
				missingAuthors: string;
				noAuthors: string;
				noExpertise: string;
				noNote: string;
				invalidRole: string;
				scholarNotFound: string;
				alreadyAssigned: string;
				/** Shown to the editor while assignments are still uncompensated, above the
				 * close-out choices for each one. {count} is substituted. */
				completionBlocked: string;
				/** Shown when the venue lacks the tokens to pay everyone marking done or closing out pays. */
				completionInsufficient: string;
				/** Shown when the caller isn't an approved priority-0 editor. */
				completionNotEditor: string;
				/** After asking for more time. */
				askedForTime: string;
				/** Shown after a successful completion before notifications. */
				completionSucceeded: string;
				/** Nobody holds the venue's editor role on this submission yet, so nothing on it
				 * can be approved and it cannot be marked done. */
				needsEditor: string;
				/** The import's names for this submission that match no scholar yet: `{list}` of
				 * "name (role)", and `{venue}` the venue's path for the link. */
				unmatched: string;
				/** Above wherever an approver assigns someone: assigning in RR only records the
				 * work for compensation, so they must also assign the person in the venue's own
				 * reviewing system. `{venue}` is the venue's short name. */
				compensationOnly: string;
				/** The same, when the venue has given its reviewing system's address:
				 * `{system}` is that URL, linked. */
				compensationOnlyLinked: string;
				/** To someone assigned to this submission and not yet paid: the manuscript is in
				 * the venue's own reviewing system, not here. `{venue}` is its short name. */
				/** A paper reviewed here waits for its authors to pay. For its editors, then its authors. */
				awaitingPayment: string;
				awaitingPaymentAuthor: string;
				/** To its editors, above each person listed as an author who says they aren't, and
				 * beside one who can't be removed. */
				disowned: string;
				disownedCharged: string;
				/** To its editors: `{names}` wrote it and are assigned to it. */
				authorsAssigned: string;
				/** To the author who said so. */
				youDisowned: string;
				/** To an author whose paper was returned. */
				returned: string;
				/** After inviting someone. */
				invited: string;
				/** On a withdrawn paper: to anyone, then to its editor while it needs closing out. */
				withdrawn: string;
				withdrawnToClose: string;
				/** On a paper rejected without review, likewise. */
				rejected: string;
				rejectedToClose: string;
				/** To its editor, on a paper that has a decision and isn't closed out. */
				decidedToClose: string;
				/** To an author who has just withdrawn it: what happens to the tokens. */
				withdrew: { returned: string; waiting: string; kept: string; none: string };
				/** To its editors: an author asked to change who wrote it. */
				authorChange: string;
				invitedAuthor: string;
				/** Takes `{email}`. */
				inviteByEmail: string;
				invitedAgain: string;
				manuscriptElsewhere: string;
				/** The same, when the venue has given its reviewing system's address, `{system}`. */
				manuscriptElsewhereLinked: string;
				/** `manuscriptElsewhere` at a venue that pays nothing for reviewing. */
				manuscriptElsewhereUnpaid: string;
				/** `manuscriptElsewhereLinked` at a venue that pays nothing for reviewing. */
				manuscriptElsewhereUnpaidLinked: string;
				/** Above the assignment form once the submission is done, in place of
				 * `compensationOnly`: the review is over, but someone whose work was never
				 * recorded can still be paid. */
				missedWork: string;
				/** Above the assignment form when its role's holders share pay and one of them
				 * was already paid: that one was paid in full, so a new holder splits less. */
				splitPaid: string;
				/** After refunding and removing this submission. */
				refunded: string;
				/** Beside a share of a role's pay. Takes `{count}`, how many share it. */
				sharedBy: string;
				/** What paying someone new in a sharing role pays when a coin toss decides it; {min}, {max}. */
				payRange: string;
			};
			button: {
				/** On a done submission: record the chosen scholar's work in the role and pay
				 * them, in one confirmed step. */
				payMissedWork: ConfirmButtonText;
				/** `payMissedWork` at a payment-free venue, where nothing is paid. */
				recordMissedWork: ConfirmButtonText;
				/** Return what the authors paid and delete the submission. */
				refund: ConfirmButtonText;
				/** Confirms the scholar agreed before seating them: approvers were
				 * assigning people who had not yet said yes. */
				createAssignment: ConfirmButtonText;
				/** `createAssignment` without the confirmation, for seating oneself. */
				createAssignmentSelf: ButtonText;
				/** `createAssignment` when the scholar is at their papers cap: one
				 * confirmation asks both whether they agreed and whether to exceed it. */
				createAssignmentOverCap: ConfirmButtonText;
				unassign: ConfirmButtonText;
				complete: ConfirmButtonText;
				/** Assigns an unapproved assignment the scholar did not volunteer for, so
				 * it confirms they agreed. */
				approve: ConfirmButtonText;
				approveOffer: ConfirmButtonText;
				/** Confirm-style variant used in place of `approve` / `approveOffer`
				 * when assigning would push the scholar past their stated
				 * paper-count cap. Button's built-in warn pattern turns this into
				 * a two-click confirmation. */
				approveAnyway: ConfirmButtonText;
				/** `approveAnyway` for an assignment the scholar did not volunteer for:
				 * one confirmation asks both questions. */
				approveAnywayAgreed: ConfirmButtonText;
				/** Editor button that compensates the editor(s) and marks the
				 * submission done in one atomic action. */
				markDone: ConfirmButtonText;
				/** Email a co-author without an account another link. */
				inviteAuthor: ButtonText;
				/** To someone invited to review by address. */
				inviteAgain: ButtonText;
				editReminder: ButtonText;
				/** Someone asks for more time to finish a review, or changes what they asked for. */
				askForTime: ButtonText;
				changeAskForTime: ButtonText;
				sendAskForTime: ButtonText;
				/** An editor's answers, and what changes a date nobody asked about. */
				changeDue: ConfirmButtonText;
				declineExtension: ConfirmButtonText;
				saveReminder: ButtonText;
				stopReminder: ButtonText;
				sendReminder: ButtonText;
				/** A listed co-author says they didn't write the paper. */
				disclaim: ConfirmButtonText;
				/** An editor's answers to someone who says so. */
				removeDisowned: ConfirmButtonText;
				keepDisowned: ConfirmButtonText;
				/** An author takes the paper out of review. */
				withdraw: ConfirmButtonText;
				/** The seated editor declares a conflict with the submission, which steps them
				 * down and hands it on. Takes `{role}`. Confirmed, because it cannot be undone
				 * from here. */
				stepDown: ConfirmButtonText;
				/** Editor button under the close-out choices: pays the assignments marked done,
				 * removes the rest, compensates the editor(s) and marks the submission done. */
				closeOut: ConfirmButtonText;
				/** Take on this submission as the venue's editor. */
				claimEditor: ButtonText;
				/** Opens the reason form for declining a pending offer. */
				declineOffer: ButtonText;
				/** Sends the decline and its reason to the volunteer. */
				confirmDecline: ButtonText;
				/** Approves an offer that was declined, reversing the decline. */
				approveDeclined: ConfirmButtonText;
				/** Sends the decline of a compensation claim and its reason to the claimant. */
				confirmDeclineClaim: ButtonText;
				/** Pays a claim that was declined, reversing the decline. */
				approveDeclinedClaim: ButtonText;
				/** Approves a compensation claim and pays it in one step. */
				payClaim: ButtonText;
				/** Opens the reason form for declining a compensation claim. */
				declineClaim: ButtonText;
				/** On papers reviewed here, where reviewers are invited and nothing is assigned elsewhere. */
				invite: ButtonText;
				cancelInvitation: ConfirmButtonText;
				removeFromPaper: ConfirmButtonText;
				acceptOffer: ButtonText;
				acceptOfferOverCap: ConfirmButtonText;
				acceptDeclined: ButtonText;
				assignHere: ButtonText;
				assignHereOverCap: ConfirmButtonText;
			};
			field: {
				externalID: NotedTextFieldText;
				previousID: NotedTextFieldText;
				newAssignment: TextFieldText & { invalid: string };
				/** Of someone invited to review by address. */
				inviteeName: TextFieldText & { invalid: string };
				newDue: TextFieldText & { invalid: string };
				extensionReason: TextFieldText & { invalid: string };
				due: TextFieldText & { invalid: string };
				declineReason: TextFieldText & { invalid: string };
				note: TextFieldText;
			};
			status: {
				done: string;
				reviewing: string;
				unknownTransaction: string;
				/** Finished work at a venue that pays nothing for it. */
				completed: string;
				/** Finished work that has been paid for, so a second approver knows not to act. */
				compensated: string;
				assigned: string;
				unassigned: string;
				volunteer: string;
				/** Someone asking to be paid for work nobody seated them on. */
				claim: string;
				declined: string;
				/** Someone invited to review it, by their answer. */
				invited: string;
				cantReview: string;
				conflicted: string;
				/** Their offer was accepted, and they haven't said they have no conflict. */
				unconfirmed: string;
				/** Assigned, and the due date has passed. */
				/** In place of `claim` when what they did was submit a review. */
				reviewSubmitted: string;
				reviewReturned: string;
				reviewWithheld: string;
				pastDue: string;
				/** Assigned, and waiting to hear about, or refused, more time. */
				askedForTime: string;
				timeDeclined: string;
				/** Invited, and the date to answer by has passed. They still can. */
				noAnswer: string;
				/** Our email to someone without an account failed. */
				undelivered: string;
				/** Beside the submission's status when its editor has closed volunteering for it. */
				offersClosed: string;
				/** Its authors took it out of review. */
				withdrawn: string;
				/** An editor rejected it without review. */
				rejected: string;
				/** Its authors were sent a decision. */
				decided: string;
				/** In place of `reviewing` on a paper whose review is over but whose pay isn't settled. */
				toClose: string;
				/** Reviewed here, and waiting for an editor to check it. */
				unchecked: string;
				/** With its authors, to correct. */
				returned: string;
			};
			/** The editor's choice, per uncompensated assignment, when closing a submission. */
			closeOut: {
				/** The work was done: compensate it. */
				pay: string;
				/** The work was not done: remove the assignment unpaid. */
				remove: string;
				/** Shown while some outstanding assignment has neither choice; closing waits for one. */
				undecided: string;
				/** In place of the choice, for someone whose review is still to be answered. */
				unanswered: string;
				/** In place of the choice, for someone who never submitted the review they were asked for. */
				noReview: string;
				/** Why the paper can't be closed yet. */
				answerFirst: string;
				/** In place of the choice, for a review that went to the authors with a decision. */
				released: string;
				/** Beside an assignment already compensated, listed so the editor sees everyone
				 * on the submission, not only those this close will pay. */
				paid: string;
				/** What the editor(s) are paid on closing, before the total. */
				editors: string;
				/** The whole amount the close pays from the venue's reserve. */
				total: string;
			};
			checkbox: {
				/** Editor toggle, checked by default; unchecking closes volunteering for a submission
				 * still under review and hides it from volunteers. */
				openToVolunteers: string;
			};
			options: {
				submissionType: OptionsText;
				assignmentRole: OptionsText;
			};
			headers: {
				role: string;
				scholar: string;
				expertise: string;
				balance: string;
				/** Per-candidate active assignment count vs. their stated paper-count cap. */
				load: string;
				action: string;
			};
			/** Author thank-you notes to reviewers (#22). */
			thanks: {
				/** Subheader for the thanks section */
				header: string;
				/** Author panel intro, framed as gratitude (not a rebuttal) */
				intro: string;
				/** Shown to the author after sending, when the venue vets notes */
				pending: string;
				/** Shown to the author after sending, when delivered immediately */
				delivered: string;
				/** Label preceding the reason an editor gave for declining */
				declinedReason: string;
				/** Vetter panel intro */
				review: string;
				/** Prompt above the decline reason field */
				declineReasonPrompt: string;
				/** Heading above notes shown to a recipient reviewer */
				received: string;
				field: {
					message: NotedTextFieldText & { invalid: string };
					declineReason: TextFieldText;
				};
				button: {
					send: ButtonText;
					approve: ButtonText;
					declineInitiate: ButtonText;
					declineConfirm: ButtonText;
				};
			};
		};
		venue: {
			title: string;
			unknownTitle: string;
			/** The bar of common links shown on every route inside a venue (#176). Its route
			 * labels are not here: they reuse each destination page's own `title`, so the bar
			 * and the page it reaches can never drift apart. */
			bar: {
				/** Names the control holding the links that do not fit on a narrow screen. */
				menu: ButtonText;
				/** The link out to the venue's own website. */
				website: string;
				/** A chip beside the venue's name, for admins only, while the venue is inactive.
				 * It is how the state stays visible on every page without an alert on each. */
				inactive: ButtonText;
				/** The same chip for someone who is not an admin but still has work under way
				 * at the inactive venue. Only the tip is used; the label is `inactive`'s. */
				inactiveParticipant: { tip: string };
			};
			header: {
				submissionTypes: string;
				roles: string;
				/** Above the venue's contact list, at the foot of the landing page. */
				contact: string;
			};
			/** The landing page's actions row. */
			action: {
				newSubmission: string;
				/** In place of paying for one, where papers are reviewed here. */
				submitPaper: string;
				newSubmissionFree: string;
				/** Anchors to the roles below, where volunteering happens. */
				volunteer: string;
				/** The inactive alert's action. */
				activate: string;
				/** The admin-mints disclosure's action, to the currency's page. */
				currency: string;
			};
			/** The landing page's summary tiles. */
			stat: {
				welcome: string;
				volunteers: string;
				submissions: string;
				tokens: string;
			};
			button: {
				newSubmissionType: ButtonText;
				deleteSubmissionType: ConfirmButtonText;
				requestCompensation: ButtonText;
			};
			feedback: {
				/** Shown to everyone who is neither an admin of this venue nor a minter of its
				 * currency, when the two sets overlap. The platform permits the arrangement
				 * and discloses it, so the community rather than the database is the check on
				 * it. Takes {currency}. */
				adminMints: string;
				typesNotLoaded: string;
				rolesNotLoaded: string;
				/** Confirms a compensation request. The fallback for when nobody could be
				 * emailed: `handle()` suppresses it whenever the request named who was told,
				 * since that is the same news and names the person. */
				compensationRequested: string;
				inactive: string;
				/** The alert admins see on the landing page and settings while the venue is
				 * inactive. */
				inactivePrompt: string;
				/** In place of the new-submission and import forms while the venue is inactive,
				 * for someone who reached them by a saved link. */
				closedToSubmissions: string;
				/** On the landing page of an inactive venue, for someone who is not an admin but
				 * still has work under way there. Takes {message}, the admins' message. */
				inactiveParticipant: string;
				/** While the venue's currency is being merged into another, which pauses payments. */
				merging: string;
			};
			field: {
				name: TextFieldText & { invalid: string };
				url: TextFieldText & { invalid: string };
				description: TextFieldText;
				typeName: TextFieldText;
				typeDescription: TextFieldText;
				cost: TextFieldText;
				/** The compensation request's two text fields. They were written as English
				 * literals inline in the component, so this form was the one place a scholar
				 * could not have been shown their own language even once another locale
				 * existed. */
				compensationManuscript: TextFieldText;
				compensationNote: TextFieldText;
			};
			downloads: {
				manuscript: TextFieldText;
				find: ButtonText;
				/** The paper's files haven't been opened. */
				none: string;
				/** An account since erased. */
				erased: string;
				headers: { file: string; scholar: string; at: string };
			};
			checkbox: {
				/** On the steward's card: whether this venue may review papers here. */
				hostingEnabled: string;
			};
			card: {
				/** Shown only to stewards: whether this venue may host reviewing. */
				hosting: CardText;
				/** Shown only to stewards: who opened a paper's files. */
				downloads: CardText;
				setup: CardText;
				gift: CardText & { purpose: string; success: string };
			};
			options: {
				compensationRole: OptionsText;
				/** The empty choice in the compensation role picker. */
				chooseRole: string;
			};
			headers: {
				type: string;
				description: string;
				revisionOf: string;
				cost: string;
			};
			paragraph: {
				notFound: string;
				submissionTypes: string;
				missingCompensation: string;
				noDescription: string;
				allVolunteers: string;
				/** Precedes the venue's admins, with mailto links: questions about the venue go
				 * to them, not the platform's stewards. Takes {title}, the venue's short name. */
				questions: string;
			};
		};
		settings: {
			title: string;
			action: {
				/** The inactive alert's action: an anchor to the step that activates the venue. */
				activate: string;
			};
			/** Each step's name on its tab, one word where possible so that all of them fit on
			 * a row. Other strings refer to steps by these names, never by number. */
			step: {
				name: string;
				plan: string;
				roles: string;
				tokens: string;
				reviewing: string;
				forms: string;
				decisions: string;
				emails: string;
				connect: string;
				activate: string;
			};
			tip: {
				/** Opens the name step. Each step opens with at most two sentences; anything
				 * longer belongs in one of the collapsed cards below. */
				webAddress: string;
				/** Opens the plan step, as a critical prerequisite, leading into the list in
				 * `paragraph.policies`. */
				policies: string;
				/** Opens the activate step while the venue is inactive. */
				inactive: string;
				/** Opens the activate step once the venue is open. */
				active: string;
				/** Opens the tokens step. Hidden for a payment-free venue. */
				compensation: string;
				/** In the "choosing amounts" card: how many welcome tokens to give. */
				amounts: string;
				roles: string;
				reviewing: string;
				connect: string;
				/** Explains what preference levels are for, and that leaving them
				 * empty falls back to the plain Offer / Withdraw pair. */
				preferenceLevels: string;
				/** Explains decline reasons: what approvers do with them, that the volunteer
				 * reads the words, and that leaving none requires a written reason. */
				declineReasons: string;
				/** Explains the email-templates section (#113): pick the reviewing
				 * platform first, then paste each snippet into its email template. */
				templates: string;
				/** Explains the bulk-import step. */
				bulkImport: string;
			};
			/** Collapsed guidance, so each step opens with its controls rather than its
			 * explanation. The first four are the plan step's (#65): the deeper "why/how" of
			 * the most consequential decisions. */
			card: {
				/** How to set welcome/compensation without collapsing the economy. */
				economics: CardText;
				/** How reviewing is organized: anonymity model + volunteering vs.
				 * central assignment and preference labels. */
				anonymityAssignment: CardText;
				/** How to decide what counts as a creditable review. */
				reviewQuality: CardText;
				/** Whether to join an existing currency or start one, and how to
				 * choose good minters (only needed for a new currency). */
				minters: CardText;
				/** Where the web address is used, and that changing it breaks old links. */
				webAddress: CardText;
				/** When a default editor is worth having, and who takes over from them. */
				defaultEditor: CardText;
				/** How many welcome tokens to give, and what to pay and charge. */
				amounts: CardText;
				/** How relevant venues are matched against volunteers' publications. */
				relevantVenues: CardText;
			};
			header: {
				/** The venue's web address — the first step, because every later step's links
				 * and copy-paste snippets are built from it. */
				webAddress: string;
				/** Community-policy checklist before configuring anything. */
				policies: string;
				roles: string;
				defaultEditor: string;
				compensation: string;
				/** The step holding the next four, all about how reviewing works here. */
				reviewing: string;
				/** Whether papers are reviewed here or in another system (#59). */
				hosting: string;
				visibility: string;
				preferenceLevels: string;
				/** Section header for the venue's decline reasons (#218). */
				declineReasons: string;
				relevantVenues: string;
				/** The step holding the next three, all about the venue's other system. */
				connect: string;
				reviewSystem: string;
				/** Section header for the email-templates editor (#113). */
				templates: string;
				/** Section header for importing submissions already under review. */
				bulkImport: string;
				status: string;
			};
			feedback: {
				/** Advice, not a refusal: one of this venue's admins also mints its currency.
				 * The arrangement is permitted — a small community's organizer is often its
				 * only minter — but visitors see a notice saying so, and the admin should
				 * know that and be able to hand the currency over. */
				adminMints: string;
				/** Hosting can't be turned on: no manuscript ID pattern is set. */
				hostingNeedsPattern: string;
				/** Hosting can't be turned on: fewer than two people could handle papers. */
				hostingNeedsCover: string;
				/** The venue hosts reviewing but has dropped below two such people. */
				hostingLostCover: string;
				unknownVenue: string;
				logIn: string;
				adminsOnly: string;
				noPreferenceLevels: string;
				/** The venue offers no decline reasons, so approvers write each one. */
				noDeclineReasons: string;
				/** The venue already has a web address, shown above the field so the warning
				 * on the change button has something concrete to refer to. Takes `{address}`. */
				addressCurrent: string;
				/** The availability lookup is in flight. */
				addressChecking: string;
				/** Nobody holds this address. Advisory — the unique index decides. */
				addressAvailable: string;
				/** Another venue holds this address. */
				addressTaken: string;
				/** Why the Activate checkbox is disabled: a venue needs an address to go live,
				 * so that every link anyone sends about it is one they can read. */
				addressRequiredToActivate: string;
			};
			field: {
				/** The venue's web address. `invalid` states the format rule, since the field
				 * is where someone learns it. */
				webAddress: TextFieldText & { invalid: string };
				/** The venue's short display name, shown in the venue bar where the full title
				 * would not fit. `invalid` states the length cap, since the field is where
				 * someone meets it. */
				shortName: TextFieldText & { invalid: string };
				/** How papers reviewed here are numbered. `invalid` states the format rule. */
				manuscriptIDPattern: TextFieldText & { invalid: string };
				/** The optional address of the venue's reviewing system, linked from the pages
				 * where approvers assign. `invalid` says what the database refuses. */
				reviewSystemURL: TextFieldText & { invalid: string };
				/** The optional addresses replies to the venue's emails go to, separated by commas. */
				replyEmails: TextFieldText & { invalid: string };
				/** The venues whose publications signal fit, one per line. */
				relevantVenues: TextFieldText;
				inactiveMessage: TextFieldText;
				welcomeTokens: TextFieldText;
				preferenceLevelLabel: TextFieldText & { invalid: string };
				newPreferenceLevel: TextFieldText & { invalid: string };
				/** `invalid` states the length rule the database enforces. */
				declineReasonText: TextFieldText & { invalid: string };
				newDeclineReason: TextFieldText & { invalid: string };
			};
			options: {
				/** Label for the reviewing-platform selector above the email
				 * templates (#113). */
				platform: OptionsText;
				/** The venue's default editor, chosen from its editors. `none` is the
				 * choice for having no default. */
				defaultEditor: OptionsText & { none: string; unnamed: string };
			};
			button: {
				/** Claim a web address for a venue that has none. No `warn`: there is nothing
				 * to lose yet. */
				setWebAddress: ButtonText;
				/** Change an address the venue already has. Confirmed, because the old address
				 * is released the moment this succeeds — nothing reserves it and nothing
				 * redirects from it, so every link anyone has sent stops working. */
				changeWebAddress: ConfirmButtonText;
				/** Asked, with the email it sends, before the venue opens or closes */
				activate: ConfirmButtonText;
				deactivate: ConfirmButtonText;
				addPreferenceLevel: ButtonText;
				deletePreferenceLevel: ConfirmButtonText;
				movePreferenceLevelUp: ButtonText;
				movePreferenceLevelDown: ButtonText;
				addDeclineReason: ButtonText;
				/** Confirmed, though past declines keep their words: the reason's text was
				 * copied onto each decline that used it. */
				deleteDeclineReason: ConfirmButtonText;
				moveDeclineReasonUp: ButtonText;
				moveDeclineReasonDown: ButtonText;
			};
			checkbox: {
				inactive: string;
				anonymousAssignments: string;
				vetThanks: string;
				/** Checked means new papers are submitted and reviewed here. */
				hostsReviews: string;
				/** Whether review waits until every author has paid their share. */
				reviewWaitsForPayment: string;
				/** `label` is the checkbox label (checked = payments on); `note`
				 * describes the payment-free state, shown only when unchecked. */
				paymentFree: { label: string; note: string };
			};
			paragraph: {
				/** Introduces the choice of where reviewing happens, and what it does not change. */
				hosting: string;
				/** Precedes the names of everyone who could handle any paper. */
				hostingCover: string;
				/** Above the reviewing system URL field: what it is and where it is shown. */
				reviewSystemURL: string;
				/** Below the reply address field: what it does, and what happens without one. */
				replyEmails: string;
				/** Above the default editor selector: what one does, and what happens without. */
				defaultEditor: string;
				/** Body of the default editor card. */
				defaultEditorDetails: string;
				/** Body of the web address card. */
				webAddress: string;
				/** Shown when the saved default editor is no longer an accepted, active
				 * editor, so is being passed over. */
				defaultEditorIneligible: string;
				/** Above the relevant venues field: what it does. */
				relevantVenues: string;
				/** Body of the relevant venues card: the format, and exactly how matching
				 * works, since an editor cannot otherwise tell why a venue matched or not. */
				relevantVenuesDetails: string;
				/** Preview of one line: how many volunteers it matches. Takes `{venue}` and
				 * `{count}`. */
				relevantVenueMatches: string;
				/** Preview of a line matching nobody, with what to try. Takes `{venue}`. */
				relevantVenueNone: string;
				/** The titles a line matched. Takes `{titles}`. */
				relevantVenueTitles: string;
				/** Above the steps while the venue is inactive: how to work through them. */
				welcome: string;
				/** Bulleted markdown list of policies the community should decide on before
				 * encoding them in settings, leading into the plan step's cards. */
				policies: string;
				/** Body of the plan step's "economics" card (#65): how welcome and
				 * compensation levels keep the token economy in balance, with a
				 * worked example. */
				economics: string;
				/** Body of the plan step's "anonymity & assignment" card (#65): the
				 * anonymity model and volunteering-vs-central-assignment tradeoffs. */
				anonymityAssignment: string;
				/** Body of the plan step's "minters" card (#65): criteria for choosing
				 * good minters. */
				minters: string;
				/** Body of the plan step's "review quality" card (#65): deciding what
				 * counts as a creditable review and which controls enforce it. */
				reviewQuality: string;
			};
			/** Email-template snippets editors copy into their reviewing platform
			 * (#113). Each entry's `body` is interpolated with `{origin}` (the
			 * environment's own base URL, so a snippet copied from a local or
			 * staging venue links back to it), `{venue}` (the venue's title),
			 * `{venuepath}` (the segment the venue is addressed by — its web
			 * address once it has one, its id until then), and
			 * `{manuscriptVar}` (the selected platform's submission-id syntax).
			 *
			 * `{role}` is deliberately NOT interpolated: an editor pastes these
			 * once per role, and reviewing platforms differ too much in how they
			 * expose role names for us to guess. The tip above the snippets says
			 * so — this list previously claimed otherwise, which read as a bug. */
			template: {
				payment: { title: string; body: string };
				acknowledgement: { title: string; body: string };
				compensation: { title: string; body: string };
				/** For the decision letter, which the editor sends: a link back to close the
				 * submission out, the one step nobody else's email prompts. */
				decision: { title: string; body: string };
			};
			/** The token planner in the tokens step (#57): per submission type, what
			 * each role is paid times how many of it a paper needs, against what the type
			 * costs. Advisory: it shows the balance and never refuses a save. */
			planner: {
				/** How to choose amounts, with the "a token is roughly an hour of work"
				 * heuristic and a worked example. Tokens can't be split, which is why this
				 * matters. */
				hint: string;
				headers: { role: string; count: string; pay: string; subtotal: string };
				field: {
					/** How many of a role a paper needs (roles.desired_assignments). */
					count: TextFieldText;
					/** What each of them is paid; empty means the role isn't paid for this type. */
					pay: TextFieldText;
					cost: TextFieldText;
				};
				/** Under each table. `{payout}` is a token chip. */
				payout: string;
				/** The balance under each table; `{difference}` is a token chip. */
				status: {
					/** Pays out more than it costs: every paper adds new tokens. */
					over: string;
					/** Costs more than it pays out: the reserve grows. */
					surplus: string;
					even: string;
				};
				/** That "per paper" is role-wide, and also where volunteering stops. */
				countNote: string;
				noRoles: string;
				noTypes: string;
			};
		};
		scholar: {
			title: string;
			tip: {
				status: string;
				/** Under the owner's submissions. Authorship is never shown to anyone else,
				 * since a venue's reviewers may be browsing profiles (#254). */
				submissions: string;
			};
			/** The owner's summary tiles. `tokens` takes {count}, the number of currencies;
			 * `tokensOne` is its singular. */
			stat: {
				submissions: string;
				tokens: string;
				tokensOne: string;
				transactions: string;
			};
			subtitle: string;
			header: {
				orcid: string;
				submissions: string;
				activeSubmissions: string;
				pastSubmissions: string;
				tokens: string;
				settings: string;
				tasks: string;
				volunteering: string;
			};
			feedback: {
				notLoaded: string;
				noName: string;
				addEmail: string;
				noStatus: string;
				submissionsNotLoaded: string;
				noActiveSubmissions: string;
				noPastSubmissions: string;
				tokensNotLoaded: string;
				noTasks: string;
				commitmentsNotLoaded: string;
				notVolunteeringFirst: string;
				/** Deliberately does NOT say the scholar volunteers for nothing, which is
				 * what it used to say and could not know. A venue may set a role's
				 * volunteer_visibility so that its roster is not published, and those rows
				 * simply do not arrive — so an empty list means "nothing to show you" and
				 * not "nothing to show". The same correction the balances on this page
				 * already carry, where an empty map "is not the same as 'holds nothing'".
				 * The first-person string is exempt: a scholar always sees their own
				 * records, whatever a venue publishes. */
				notVolunteeringThird: string;
				volunteeringFirst: string;
				volunteeringThird: string;
			};
			field: {
				name: TextFieldText & { invalid: string };
				status: TextFieldText;
				email: NotedTextFieldText;
			};
			card: {
				gift: CardText & { purpose: string; success: string };
			};
			checkbox: {
				available: string;
			};
			/** Which of the platform's OPTIONAL notices this scholar wants. Shown only to
			 * the scholar themselves, and only once they have a verified address, since
			 * there is nothing to opt out of before one exists. One entry in `label` per
			 * template marked `optional` in the email registry — a unit test asserts the
			 * two stay in step, because a template with no label here would render a
			 * control with no words on it. */
			notifications: {
				header: string;
				about: string;
				/** The lead-in each group's controls complete, written once per group rather
				 * than repeated in every label. It is a fieldset legend, so a screen reader
				 * announces it with each checkbox — which is what lets the labels below be
				 * fragments rather than sentences. */
				prompt: string;
				/** Headers for the groups the controls are rendered in. The keys are
				 * `NotificationSectionKeys` in the email registry; a unit test asserts the
				 * two stay in step. */
				section: {
					tokens: string;
					reviewing: string;
					venues: string;
					community: string;
				};
				/** Each one completes `prompt` above — "Email me when… someone transfers tokens
				 * to me" — so they are fragments, not sentences, and start lowercase. */
				label: {
					AvailabilityReminder: string;
					VolunteerDigest: string;
					CallForVolunteers: string;
					CompensationChanged: string;
					CompensationRequested: string;
					ConflictDeclared: string;
					CurrencyDigest: string;
					InviteAccepted: string;
					MessageAmongEditors: string;
					DecisionToReviewer: string;
					DecisionChanged: string;
					MessageAmongReviewers: string;
					NewOffer: string;
					NewVolunteer: string;
					ProposalSupported: string;
					SubmissionClaimed: string;
					SubmissionDone: string;
					SubmissionIDChanged: string;
					SubmissionsNeedEditors: string;
					SubmissionsReady: string;
					ThanksPendingReview: string;
					ThanksReceived: string;
					ThanksShared: string;
					TokensMinted: string;
					TokensReceived: string;
					TransactionApproved: string;
					TransactionsPending: string;
					UnmatchedNameJoined: string;
					VenueApproved: string;
					VenueDeactivated: string;
					VolunteerPaused: string;
				};
			};
			status: {
				available: string;
				unavailable: string;
			};
			paragraph: {
				youHave: string;
				/** A link beside a balance, to the currency's exchange page. */
				convert: string;
			};
			/** The scholar's own data-rights controls: export and erasure. Only ever
			 * shown to the scholar themselves. */
			privacy: {
				header: string;
				about: string;
				export: ButtonText;
				exporting: string;
				erase: ConfirmButtonText;
				erasing: string;
				erased: string;
			};
		};
		currency: {
			title: string;
			subtitle: string;
			/** Chips beside the currency's name in its bar, on every page of a currency that is
			 * being merged or was. Each links to its Exchange page. */
			bar: { merged: ButtonText; merging: ButtonText };
			feedback: {
				notLoaded: string;
			};
			tip: {
				mintWarning: string;
			};
			header: {
				minters: string;
				venues: string;
				tokens: string;
				exchange: string;
			};
			/** Links to the currency's Exchange page. */
			link: {
				/** When a rate is active. */
				convert: string;
				/** When none is. */
				exchange: string;
			};
			button: {
				mint: ButtonText;
				removeMinter: ConfirmButtonText;
				addMinter: ButtonText;
			};
			note: {
				minters: string;
			};
			field: {
				name: TextFieldText & { invalid: string };
				mintPurpose: TextFieldText;
				minter: TextFieldText & { invalidContact: string };
				description: NotedTextFieldText;
			};
			card: {
				mint: CardText;
				addMinter: CardText;
			};
			checkbox: {
				mintConsent: string;
			};
			slider: {
				newTokenCount: SliderText;
			};
			options: {
				tokenOwner: OptionsText;
			};
			paragraph: {
				mintersDescription: string;
				venuesDescription: string;
				/** Above the list of active rates. */
				rates: string;
				noRates: string;
			};
			/** The health section: whether the currency is doing its job. Visible to every
			 * signed-in scholar; per-scholar breakdowns are withheld below a privacy floor. */
			health: {
				header: string;
				/** Why these figures matter: too few tokens slows publishing, too many removes
				 * the reason to review. */
				about: string;
				/** Dashboard tile titles. */
				stat: {
					perScholar: string;
					lockedOut: string;
				};
				/** The minters' target band. `{min}` and `{max}` are submissions' worth per
				 * active scholar. */
				target: {
					label: string;
					tip: string;
					min: SliderText;
					max: SliderText;
				};
				/** Tokens held by scholars, and the monthly flows into and out of their hands. */
				flows: {
					header: string;
					about: string;
					/** Over the line chart. `{now}` tokens held now, `{change}` signed change in 90 days. */
					held: string;
					/** Over the bar chart. */
					monthly: string;
					legend: { paid_out: string; welcomed: string; charged: string };
					/** The tooltip and table row for a month. */
					minted: string;
					gifted: string;
					/** Shown only for a currency that has had conversions. */
					convertedIn: string;
					convertedOut: string;
					heldEnd: string;
					/** In place of the chart when nothing moved all year. */
					quiet: string;
					/** The disclosure holding the table of numbers. */
					numbers: string;
					month: string;
				};
				distribution: {
					header: string;
					about: string;
					bucket: {
						zero: string;
						under_one: string;
						one_to_two: string;
						two_to_five: string;
						five_plus: string;
					};
					/** The legend entry for bars inside the target band. */
					inTarget: string;
					/** `{share}` a percentage, `{gini}` a number. */
					concentration: string;
					/** `{dormant}` a token count. */
					dormant: string;
					/** When no venue on the currency charges, so there is no unit. */
					noUnit: string;
				};
				reciprocity: {
					header: string;
					about: string;
					bucket: {
						only_spent: string;
						spent_more: string;
						balanced: string;
						earned_more: string;
						only_earned: string;
						neither: string;
					};
				};
				/** "3 scholars", for a bar's count: `{count}`. */
				scholars: string;
				scholarsOne: string;
				/** Shown in place of a breakdown below the privacy floor. `{floor}` a count. */
				floor: string;
				/** Shown to visitors who are not signed in. */
				signIn: string;
				/** Shown to a signed-in scholar when the figures failed to load. */
				notLoaded: string;
				reserves: {
					header: string;
					about: string;
					headers: {
						venue: string;
						reserve: string;
						owed: string;
						paid: string;
						charged: string;
						runway: string;
					};
					/** Under a venue with proposed mints waiting; `{tokens}` their total. */
					pending: string;
					/** `{weeks}` a whole number. */
					weeks: string;
					steady: string;
					underfunded: string;
					low: string;
				};
			};
			/** The minters' alerts. Each names its figures in `{braces}`. */
			alert: {
				scarce: string;
				abundant: string;
				trending: string;
				lockout: string;
				hoarding: string;
				underfunded: string;
				runway: string;
				pendingMints: string;
				/** The link on the pending-mints alert, to the currency's transactions. */
				review: string;
				/** Exchange proposals waiting on this minter: `{count}`. */
				proposals: string;
				reviewProposals: string;
				/** On a currency that was merged: `{name}`, `{into}`, `{date}`, `{from}`, `{to}`. */
				merged: string;
				/** On a currency mid-merger: `{into}`. */
				merging: string;
				/** The link from either to the surviving currency. */
				openSurvivor: string;
			};
			/** The minters' card listing the largest holders, and asking them to give tokens back (#70). */
			holders: {
				card: CardText;
				/** Why minters may see these balances, and that a request is only a request. */
				tip: string;
				headers: { scholar: string; balance: string; activity: string; action: string };
				/** `{worth}` submissions' worth, one decimal. */
				worth: string;
				/** An erased account's name, which has none. */
				erasedName: string;
				/** A scholar who has not set a name. */
				unnamed: string;
				dormant: string;
				erased: string;
				empty: string;
				ask: ButtonText;
				/** Why the ask button is disabled. `{days}` a count of days. */
				asked: string;
				askedToday: string;
				self: string;
				dialog: {
					/** `{name}`, `{balance}` tokens. */
					intro: string;
					note: TextFieldText;
					send: ButtonText;
					cancel: ButtonText;
				};
				/** Banners after sending; `{name}` the holder. */
				sent: string;
				notSent: string;
			};
			/** Under the mint card's slider: what the mint would do. */
			planner: {
				/** `{before}` and `{after}`, submissions' worth per active scholar. */
				supply: string;
				/** `{venue}`, `{before}` and `{after}` weeks. */
				runway: string;
				/** `{venue}`: its reserve is not emptying. */
				steady: string;
				/** `{amount}` tokens. */
				suggest: ButtonText;
				/** `{max}` the target's high end. */
				exceeds: string;
			};
		};
		/** The exchange page of a currency (#34): rates with other currencies, converting at
		 * them, and the proposals minters are deciding. */
		currencyExchange: {
			title: string;
			paragraph: {
				/** What a rate is and who decides it. */
				intro: string;
				signIn: string;
				/** No active rate involves this currency. */
				noRates: string;
				noProposals: string;
				noHistory: string;
				/** At the top while a merger involving this currency runs: `{fromName}`, `{toName}`. */
				merging: string;
				/** In place of everything a minter could do, on a merged currency's page: `{toName}`. */
				merged: string;
			};
			header: {
				convert: string;
				rates: string;
				proposals: string;
				history: string;
			};
			/** A rate in full: `{from}` `{fromName}` tokens for `{to}` `{toName}` tokens. */
			rate: string;
			/** A rate in brief: `{from}` for `{to}`. */
			short: string;
			/** A merger in full: `{fromName}` into `{toName}` at `{from}` for `{to}`. */
			merger: string;
			convert: {
				card: CardText;
				/** Which rate to convert at. */
				rate: OptionsText;
				/** One option: `{fromName}`, `{toName}`, `{from}`, `{to}`. */
				option: string;
				/** How many bundles; `{from}` and `{to}` are one bundle. */
				bundles: SliderText;
				/** `{balance}` `{currency}`. */
				balance: string;
				/** Too few to convert once: `{from}`, `{currency}`, `{balance}`. */
				tooFew: string;
				/** `{give}` `{fromName}`, `{get}` `{toName}`, `{leftFrom}`, `{afterTo}`. */
				summary: string;
				/** The 100-token bound is what stops the slider, not the balance. */
				limit: string;
				button: ConfirmButtonText;
			};
			rates: {
				headers: {
					rate: string;
					since: string;
					converted: string;
					action: string;
				};
				/** Between the two halves of a rate in the table: 3 A `for` 2 B. */
				buys: string;
				/** `{count}` tokens converted in the last 90 days. */
				converted: string;
				change: ButtonText;
				end: ButtonText;
				/** Shown in the dialog before a minter ends a rate. */
				endExplanation: string;
				endReason: TextFieldText;
				endConfirm: ButtonText;
			};
			proposals: {
				/** Followed by a link to the proposer. */
				proposedBy: string;
				/** The proposal changes a rate: `{from}` for `{to}` is the current one. */
				replaces: string;
				/** `{approved}` of `{total}`. */
				approvals: string;
				waiting: string;
				youApproved: string;
				approve: ButtonText;
				/** Approve, when the viewer's is the last approval needed. */
				approveLast: ConfirmButtonText;
				/** The same, for a merger, which starts at once and cannot be undone. */
				approveLastMerger: ConfirmButtonText;
				/** Under a merger proposal's heading: what approving it does. `{fromName}`, `{toName}`. */
				mergerTerms: string;
				decline: ButtonText;
				declineExplanation: string;
				declineReason: TextFieldText;
				declineConfirm: ButtonText;
				withdraw: ConfirmButtonText;
			};
			propose: {
				card: CardText;
				other: OptionsText;
				direction: OptionsText;
				/** `{from}` to `{to}`, both currency names. */
				directionOption: string;
				amountFrom: TextFieldText;
				amountTo: TextFieldText;
				/** A number field's error. */
				invalidAmount: string;
				note: TextFieldText;
				/** `{from}` `{fromName}`, `{to}` `{toName}`. */
				preview: string;
				/** `{from}` for `{to}` is the active rate this would replace. */
				replaces: string;
				/** The viewer is the only minter of both currencies. */
				sole: string;
				/** `{count}` other minters must approve. */
				needs: string;
				/** Exactly one other minter must approve. */
				needsOne: string;
				/** A proposal for this pair and direction is already open. */
				open: string;
				noOthers: string;
				button: ButtonText;
				/** Propose, when it takes effect at once. */
				buttonSole: ConfirmButtonText;
			};
			merge: {
				card: CardText;
				other: OptionsText;
				/** Which of the two currencies is retired. */
				direction: OptionsText;
				/** `{from}` into `{to}`, both currency names. */
				directionOption: string;
				amountFrom: TextFieldText;
				amountTo: TextFieldText;
				note: TextFieldText;
				/** The ratio was filled in from the active rate: `{from}` for `{to}`. */
				fromRate: string;
				/** Another merger involving one of the two is open or under way. */
				open: string;
				noOthers: string;
				sole: string;
				/** `{count}` other minters must approve. */
				needs: string;
				needsOne: string;
				button: ConfirmButtonText;
				/** Propose, when the merger starts at once. */
				buttonSole: ConfirmButtonText;
				preview: {
					header: string;
					loading: string;
					failed: string;
					/** `{supply}` `{fromName}`, `{holders}`, `{created}` `{toName}`. */
					tokens: string;
					/** `{toName}`, `{before}`, `{after}`. */
					supply: string;
					/** Before the venue tables: `{fromName}`, `{toName}`. */
					venues: string;
					/** `{fromName}`. */
					noVenues: string;
					/** A venue that charges and pays nothing. */
					noPrices: string;
					headers: { price: string; before: string; after: string };
					/** A submission type's cost: `{type}`. */
					cost: string;
					/** A role's pay: `{role}`, `{type}`. */
					pay: string;
					welcome: string;
					/** `{count}` proposed transactions would be re-priced. */
					open: string;
					/** Followed by links to the minters: `{toName}`. */
					minters: string;
					/** `{fromName}`. */
					irreversible: string;
				};
			};
			planner: {
				/** `{fromUnit}` `{fromName}`, `{toUnit}` `{toName}`. */
				units: string;
				/** One of the currencies has no venue that charges. */
				noUnits: string;
				/** `{from}` for `{to}`. */
				parity: string;
				/** Label carries `{from}` and `{to}`. */
				suggest: ButtonText;
				/** The proposed rate values `{fromName}` above parity: `{percent}`. */
				generous: string;
				/** The proposed rate values `{fromName}` below parity: `{percent}`. */
				stingy: string;
			};
			history: {
				headers: { rate: string; outcome: string; when: string; reason: string };
				status: {
					ended: string;
					replaced: string;
					declined: string;
					withdrawn: string;
					merged: string;
				};
			};
			feedback: {
				notLoaded: string;
				proposed: string;
				proposedActive: string;
				approved: string;
				approvedActive: string;
				/** A merger was proposed and waits on the other minters. */
				mergerProposed: string;
				/** A merger approved, with approvals still outstanding. */
				mergerApproved: string;
				/** The last approval was given, so the merger has begun. */
				mergerStarted: string;
				declined: string;
				withdrawn: string;
				ended: string;
				/** `{given}` and `{received}`. */
				converted: string;
			};
		};
		currencyTransactions: {
			title: string;
			paragraph: {
				count: string;
			};
		};
		scholarTransactions: {
			title: string;
			paragraph: {
				count: string;
			};
		};
		login: {
			title: string;
			button: {
				orcid: ButtonText;
				mockOrcid: ButtonText;
				signIn: ButtonText;
				/** A seeded scholar on the local sign-in list; its label is their name. */
				signInAs: ButtonText;
			};
			note: {
				orcid: string;
			};
			/** Column headers for the local-only table of seeded scholars. */
			table: {
				scholar: string;
				email: string;
				roles: string;
			};
			card: {
				/** The local-only control that mints a brand-new scholar. Not a
				 * sign-in — it exists to reach the first-run experience. */
				newScholar: CardText;
			};
			field: {
				email: TextFieldText;
				password: TextFieldText;
				orcidId: TextFieldText;
				name: TextFieldText;
			};
			feedback: {
				orcidError: string;
				mockOrcidError: string;
				passwordDev: string;
				/** The page's single warning that these controls are local-only. */
				seededDev: string;
				signInError: string;
			};
			paragraph: {
				loggedIn: string;
			};
		};
		verify: {
			title: string;
			/** Shown when the token was valid and the email is now verified. */
			verified: string;
			/** Shown when the token has expired (the 24-hour window elapsed). */
			expired: string;
			/** Follows `expired` when there is nothing to resend from here. Resending needs a
			 * session — the RPC's EXECUTE is revoked from anon — so the only next step is
			 * signing in. A visitor who CAN resend sees the component's own notice instead,
			 * which names the address; showing both stated one fact three times. */
			expiredSignedOut: string;
			/** Shown when the token is unknown or already used. */
			invalid: string;
			/** Shown when the verification RPC itself failed. */
			error: string;
			/** Link label to the scholar's profile (authenticated). */
			profile: string;
			/** Link label prompting sign-in (unauthenticated). */
			login: string;
		};
		/** What someone listed on a paper by name and address sees from the link they were emailed. */
		/** Someone's invitation to review a paper reviewed here. */
		invitation: {
			title: string;
			/** To someone signed out, who is shown nothing about the paper. */
			signIn: string;
			/** Takes `{venue}` and `{role}`. */
			asked: string;
			/** Takes `{date}`. */
			due: string;
			reply: string;
			/** Takes `{amount}`, a token chip. */
			pay: string;
			payShared: string;
			header: {
				abstract: string;
				authors: string;
				expertise: string;
				policies: string;
				answer: string;
			};
			/** What accepting says. */
			terms: string;
			/** From an emailed link, to someone signed out. */
			withoutAccount: string;
			/** From an emailed link. Takes `{name}`, who it was sent to, and `{account}`, who is signed in. */
			signedInAs: string;
			field: { note: NotedTextFieldText };
			button: {
				signIn: ButtonText;
				/** From an emailed link, which shows the rest without it. */
				signInToAccept: ButtonText;
				accept: ButtonText;
				decline: ConfirmButtonText;
				conflict: ConfirmButtonText;
			};
			feedback: {
				accepted: string;
				declined: string;
				conflicted: string;
				cancelled: string;
				/** Accepted from an emailed link, to anyone but the account that did. */
				taken: string;
				/** From an emailed link, to someone already on the paper. */
				already: string;
				/** An emailed link we don't know. */
				invalid: string;
				/** Not theirs, or not there. */
				missing: string;
			};
			/** To the paper, once accepted. */
			open: string;
		};
		authorship: {
			title: string;
			/** In place of a submitter with no name. */
			someone: string;
			/** Takes `{submitter}`, `{title}`, `{venue}` and `{name}`. */
			listed: string;
			/** What linking does. */
			explanation: string;
			/** Takes `{name}`, the account signed in. */
			signedInAs: string;
			feedback: {
				accepted: string;
				declined: string;
				already: string;
				used: string;
				expired: string;
				invalid: string;
				error: string;
			};
			button: { signIn: ButtonText; accept: ButtonText; decline: ConfirmButtonText };
			/** To the paper, once linked. */
			open: string;
		};
		proposeVenue: {
			title: string;
			status: {
				notLoggedIn: string;
			};
			button: {
				propose: ButtonText;
			};
			checkbox: {
				/** Checked means the venue is token-based, matching the venue
				 * settings page; unchecked proposes a payment-free venue. */
				paymentFree: string;
			};
			section: {
				venueInfo: string;
				team: string;
				rationale: string;
			};
			field: {
				venueName: TextFieldText & { invalid: string };
				/** `unknown` names the listed addresses that belong to no account yet. Takes
				 * {addresses}. Not an error: an editor who hasn't signed up is emailed an
				 * invitation by the proposal itself, which is how communities arrive. */
				editors: TextFieldText & { invalid: string; unknown: string };
				/** As above, but an unlisted minter means the approving steward holds the
				 * currency until the venue names someone. Takes {addresses}. */
				minters: TextFieldText & { invalid: string; unknown: string };
				mintersConflict: string;
				url: TextFieldText & { invalid: string };
				size: TextFieldText & { invalid: string };
				rationale: TextFieldText & { invalid: string };
			};
			options: {
				currency: OptionsText & { createNew: string; note: string };
			};
			paragraph: {
				/** The one lead: who approves venues, and what a proposal is for. */
				intro: string;
				/** Beside the submit button: submitting emails the listed editors. */
				emailNotice: string;
			};
		};
		about: {
			title: string;
			header: {
				stewards: string;
				change: string;
			};
			feedback: {
				/** The mirror's state, shown to a steward beside the refresh control. {read},
				 * {never} and {failed} are counts of scholars. */
				orcidHealth: string;
				/** Shown only when ORCID has actually been refusing reads. {count} is how many
				 * profiles hit a rate limit in the last week. */
				orcidRateLimited: string;
				/** {count} is how many profiles this press claimed. */
				orcidRefreshed: string;
				orcidCurrent: string;
				stewardsNotLoaded: string;
				/** Shown when the platform has no stewards at all, which is distinct
				 * from failing to load the list. */
				noStewards: string;
			};
			/** Stands in for the name of a steward who has erased their account. */
			anonymous: string;
			card: {
				/** The steward control that populates the ORCID mirror. Re-runnable rather
				 * than a one-time bootstrap: ORCID's rate limits mean it works in batches. */
				refreshORCID: CardText;
				addSteward: CardText;
			};
			field: {
				steward: TextFieldText;
			};
			button: {
				refreshORCID: ButtonText;
				addSteward: ButtonText;
				removeSteward: ConfirmButtonText;
			};
			paragraph: {
				community: string;
				stewardsIntro: string;
				currentStewards: string;
				joinStewards: string;
				theoryIntro: string;
				closing: string;
			};
		};
		contact: {
			title: string;
			header: {
				/** Questions about one journal or conference, which its editors answer. */
				venues: string;
				write: string;
				stewards: string;
				/** Bugs and feature requests, which belong on GitHub. */
				defects: string;
				elsewhere: string;
			};
			paragraph: {
				/** Sends questions about a venue to its editors rather than the stewards, who
				 * do not run venues and cannot answer for them. Comes first because it is the
				 * question the steward inbox most often receives by mistake. */
				venues: string;
				/** What the steward inbox is for: the platform itself. Takes {email}. */
				write: string;
				/** Sets expectations about who reads it and how fast. */
				expectations: string;
				/** Introduces the steward list below. */
				stewards: string;
				/** Sends bugs and feature requests to GitHub. Takes {issues}. */
				defects: string;
				/** Where to go for things that aren't a support request. */
				elsewhere: string;
			};
			link: {
				help: string;
				discussions: string;
				newsletter: string;
			};
			feedback: {
				stewardsNotLoaded: string;
			};
		};
		help: {
			title: string;
			paragraph: {
				intro: string;
				/** Shown under the article list, pointing at /contact. */
				more: string;
			};
			feedback: {
				/** Shown when a slug matches no article. */
				missing: string;
			};
		};
		updates: {
			title: string;
			paragraph: {
				intro: string;
			};
		};
		terms: {
			title: string;
			header: {
				terms: string;
				what: string;
				account: string;
				email: string;
				data: string;
				venues: string;
				openSource: string;
				delete: string;
				changes: string;
				privacy: string;
				definitions: string;
				legalBasis: string;
				collect: string;
				retention: string;
				security: string;
				privacyEmail: string;
				rights: string;
				international: string;
				contact: string;
				privacyChanges: string;
			};
			paragraph: {
				intro: string;
				what: string;
				account: string;
				email: string;
				data: string;
				venues: string;
				openSource: string;
				delete: string;
				changes: string;
				privacyIntro: string;
				definitions: string;
				legalBasis: string;
				collect: string;
				retention: string;
				security: string;
				privacyEmail: string;
				rights: string;
				international: string;
				contact: string;
				privacyChanges: string;
			};
		};
	};
	view: {
		/** Asking scholars what they can evaluate: on joining a role, on offering to review a
		 * submission, in a venue's settings (where it rewords the questions), and on the profile. */
		/** The questions a venue asks authors who submit here, in its settings (#59). */
		/** What a check of a PDF found (#293). Never says a PDF is accessible, or anonymous, since only
		 * a person can judge that. */
		pdfReport: {
			checking: string;
			/** Nothing was found. */
			none: string;
			/** Nothing was found, where a venue only asks about names. */
			noNames: string;
			one: string;
			/** `{count}` problems were found. */
			some: string;
			/** Only the first `{read}` of its `{pages}` pages were checked in time. */
			partial: string;
			/** Why it couldn't be checked. */
			failed: { locked: string; unreadable: string };
			header: { reading: string; names: string; manual: string };
			/** What a person has to check, to read it and to keep its authors' names from reviewers. */
			manual: { reading: string[]; names: string[] };
			/** Opens how to fix a problem. */
			fix: string;
			word: string;
			latex: string;
			other: string;
			/** What gets in the way of reading it, by `ReadingProblem`. */
			reading: {
				scanned: PDFFix;
				untagged: PDFFix;
				title: PDFFix;
				language: PDFFix;
				figures: PDFFix;
				headings: PDFFix;
				tables: PDFFix;
			};
			/** Where it says who wrote it, by `NameProblem`. */
			names: {
				author: PDFFix;
				details: PDFFix;
				comments: PDFFix;
				firstPage: PDFFix;
			};
		};
		/** The files a venue that reviews papers here takes from its authors. */
		fileKinds: {
			header: string;
			tip: string;
			none: string;
			required: string;
			/** What the venue makes of the reports on authors' PDFs. */
			reports: OptionsText & { option: Record<'off' | 'advice' | 'acknowledge', string> };
			/** Names the group of format checkboxes. */
			formats: string;
			/** Under a kind that takes ZIP files. */
			zip: string;
			/** Under a kind everyone assigned can open. */
			reveals: string;
			format: Record<
				'pdf' | 'docx' | 'odt' | 'xlsx' | 'csv' | 'txt' | 'png' | 'jpg' | 'zip',
				string
			>;
			options: { audience: OptionsText };
			field: {
				name: TextFieldText & { invalid: string };
				newName: TextFieldText;
				guidance: TextFieldText & { invalid: string };
				size: TextFieldText & { invalid: string };
			};
			button: { add: ButtonText; up: ButtonText; down: ButtonText; delete: ConfirmButtonText };
		};
		/** Settings for inviting reviewers at a venue that reviews here. */
		invitations: {
			header: string;
			tip: string;
			replyDays: SliderText;
			policies: TextFieldText & { invalid: string; none: string };
		};
		checkItems: {
			/** What authors get back for a paper rejected without review. The option labels are also
			 * used where an editor rejects one. */
			refund: OptionsText & { option: Record<'partial' | 'full' | 'none', string> };
			header: string;
			tip: string;
			none: string;
			field: {
				item: TextFieldText & { invalid: string };
				newItem: TextFieldText;
			};
			button: { add: ButtonText; up: ButtonText; down: ButtonText; delete: ConfirmButtonText };
		};
		/** A venue's own wording of its emails. */
		venueEmails: {
			header: string;
			tip: string;
			group: Record<VenueEmail['to'], string>;
			topic: Record<VenueEmail['topic'], string>;
			/** Beside a topic: {count} is how many of its emails the venue changed */
			changedCount: string;
			/** Leaves out the emails a venue hasn't changed */
			onlyChanged: string;
			noneChanged: string;
			/** On an email that reads differently at a venue that pays */
			paying: string;
			/** Marks an email the venue worded itself */
			changed: string;
			/** What each is called, and when it is sent */
			email: Record<VenueEmailType, { name: string; when: string }>;
			field: {
				subject: TextFieldText & { invalid: string };
				body: TextFieldText & { invalid: string };
			};
			/** Buttons that add a name to the message; {name} is the name */
			insert: { label: string; tip: string };
			names: string;
			/** {names} are the ones we don't know */
			unknown: string;
			button: {
				edit: ButtonText;
				save: ButtonText;
				cancel: ButtonText;
				discard: ConfirmButtonText;
				reset: ConfirmButtonText;
			};
			preview: {
				header: string;
				note: string;
				version: OptionsText;
				/** Who each of several emails with the same wording goes to */
				sentTo: Record<
					| 'ReviewInvited'
					| 'ReviewInvitedByEmail'
					| 'ReviewReminder'
					| 'ReviewReminderByEmail'
					| 'CompensationRequested'
					| 'CompensationRequestedToEditors'
					| 'CompensationRequestedToAdmins',
					string
				>;
				/** Where someone's own words go, such as a reason */
				quote: string;
			};
			/** Made-up details for the preview. The names themselves are the same in every locale. */
			sample: Record<
				| 'paper'
				| 'role'
				| 'due date'
				| 'answer date'
				| 'author'
				| 'orcid'
				| 'manuscript'
				| 'number'
				| 'assigner'
				| 'editor'
				| 'sender'
				| 'sender role'
				| 'tokens'
				| 'currency'
				| 'giver'
				| 'charge'
				| 'scholar'
				| 'matches'
				| 'approving role'
				| 'volunteer'
				| 'top role'
				| 'old ID'
				| 'new ID'
				| 'purpose'
				| 'approver'
				| 'decliner'
				| 'shortfall'
				| 'new address'
				| 'old address',
				string
			>;
		};
		reviewForms: {
			header: string;
			/** What a form is, and what changing one does to reviews under way. */
			tip: string;
			/** When no role has reviewers to ask. */
			noRoles: string;
			/** Beside a role's name; {count} is how many questions its form has. */
			count: { none: string; one: string; many: string };
			/** In place of a form with no questions. */
			none: string;
			required: string;
			kind: { text: string; choice: string; scale: string };
			audience: { editors: string; reviewers: string; authors: string };
			/** Under a scale's labels, for the admin writing them. */
			order: string;
			options: { kind: OptionsText; audience: OptionsText; type: OptionsText };
			/** Before a checkbox for each submission type. */
			types: string;
			field: {
				prompt: TextFieldText & { invalid: string };
				newPrompt: TextFieldText;
				help: TextFieldText & { invalid: string };
				choices: TextFieldText & { invalid: string };
				scale: TextFieldText & { invalid: string };
				wordLimit: TextFieldText & { invalid: string };
			};
			button: {
				add: ButtonText;
				starter: ButtonText;
				up: ButtonText;
				down: ButtonText;
				delete: ConfirmButtonText;
				preview: ButtonText;
				closePreview: ButtonText;
			};
			preview: { header: string; note: string; none: string };
			/** The form a venue can start from. */
			starter: Record<
				'summary' | 'strengths' | 'improvements' | 'editors',
				{ prompt: string; help: string }
			>;
			/** On the form a reviewer fills in. */
			answer: {
				/** Who will read an answer, beside its question. */
				audience: { editors: string; reviewers: string; authors: string };
				/** The same, where reviews stay separate until a decision. */
				audienceSeparate: { editors: string; reviewers: string; authors: string };
				optional: string;
				/** To leave a question unanswered, or take an answer back. */
				skip: string;
				choose: string;
				/** {count} words of at most {limit}. */
				words: string;
				tooLong: string;
			};
		};
		/** What reviewers of the same paper see of each other. */
		decisions: {
			header: string;
			/** What they are for, and what changing one does to papers already decided. */
			tip: string;
			/** When there are none. */
			none: string;
			/** What each does, whatever the venue calls it. */
			outcome: Record<'accept' | 'revise' | 'reject' | 'desk_reject', string>;
			/** Under one that asks for a revision without saying what type of submission that is, when the
			 * venue has such types and when it doesn't. */
			noType: string;
			noTypes: string;
			noLetter: string;
			options: { type: OptionsText & { none: string }; outcome: OptionsText };
			field: {
				name: TextFieldText & { invalid: string };
				newName: TextFieldText;
				letter: TextFieldText & { invalid: string };
				days: TextFieldText & { invalid: string };
			};
			button: { add: ButtonText; up: ButtonText; down: ButtonText; delete: ConfirmButtonText };
			unreviewed: { header: string; tip: string };
			/** What people in each role below the editors' do. */
			who: {
				header: string;
				tip: string;
				option: Record<'none' | 'recommends' | 'decides', string>;
			};
			/** What reviewers can read. */
			after: OptionsText & {
				header: string;
				option: Record<'reviews' | 'letter' | 'outcome', string>;
			};
		};
		betweenReviewers: {
			header: string;
			tip: string;
			/** Where labels come from. */
			set: OptionsText & { option: Record<'numbers' | 'letters' | 'animals' | 'fruits', string> };
			named: string;
			separate: string;
			/** When reviewers can talk to each other. */
			discuss: OptionsText & {
				option: Record<'submitted' | 'complete' | 'editor' | 'never', string>;
				/** Under it, while reviews are kept separate */
				separate: string;
			};
			/** Whether a discussion outlasts the decision. */
			afterDecision: string;
			/** What follows a reviewer's role in place of their name. Exactly 26 of each, all different.
			 * Reviewers keep theirs by its place in the list, so never reorder one. Avoid any that
			 * could read as an insult. */
			names: { letters: string[]; animals: string[]; fruits: string[] };
		};
		submissionQuestions: {
			header: string;
			/** What they are for, and what changing one does to drafts. */
			tip: string;
			none: string;
			required: string;
			/** In place of that checkbox for a statement. */
			alwaysRequired: string;
			kind: { text: string; choice: string; statement: string };
			audience: { editors: string; assigned: string };
			/** Under a question whose answer everyone assigned sees. */
			reveals: string;
			options: { kind: OptionsText; audience: OptionsText };
			field: {
				prompt: TextFieldText & { invalid: string };
				newPrompt: TextFieldText;
				choices: TextFieldText & { invalid: string };
			};
			button: { add: ButtonText; up: ButtonText; down: ButtonText; delete: ConfirmButtonText };
		};
		expertisePrompts: {
			role: {
				/** The default question on joining a role; {role} is the role's name. */
				question: string;
				expertise: TextFieldText & { invalid: string };
				/** {role} is the role's name. A rate, not a total: assignments at a time. */
				papers: NotedTextFieldText & { label: string; invalid: string };
				join: ButtonText;
				accept: ButtonText;
				cancel: ButtonText;
				/** Shown to a volunteer seated without answering either question. */
				/** Asks a volunteer for whichever of the role's answers they never gave. */
				nudge: { both: string; expertise: string; papers: string };
			};
			offer: {
				/** The default question on offering to review a submission. */
				question: string;
				expertise: TextFieldText & { invalid: string };
				submit: ButtonText;
				cancel: ButtonText;
				/** {expertise} is the volunteer's answer, shown beside their offer. */
				answer: string;
				none: string;
			};
			venue: {
				header: string;
				tip: string;
				role: NotedTextFieldText;
				offer: NotedTextFieldText;
				invalid: string;
			};
			profile: {
				topics: TextFieldText;
				methods: TextFieldText;
				topicsHeader: string;
				methodsHeader: string;
				noTopics: string;
				noMethods: string;
				/** Shown to the scholar on their own profile while both are blank. */
				prompt: string;
			};
		};
		/** A scholar's active assignments, beside the papers cap they set, wherever an editor
		 * chooses whom to assign. Counts are true ones, not limited to what the viewer sees. */
		load: {
			/** Under the cap. {used} and {cap}. */
			underCap: string;
			/** At the cap, so another paper would exceed it. {used} and {cap}. */
			atCap: string;
			/** Past the cap already. {used} and {cap}. */
			overCap: string;
			/** No cap set. {used}. */
			noCap: string;
			/** Active assignments in the venue's other roles. {count}. */
			otherRoles: string;
			/** Active assignments at other venues, editor seats excluded. {count}. */
			elsewhere: string;
			/** Invitations at this venue they haven't answered. {count}. */
			invited: string;
			invitedOnce: string;
			/** Beside the assign controls when the scholar found is at their cap. {used}
			 * and {cap}. */
			warning: string;
			/** Beside the assign controls when the scholar found has not volunteered for
			 * the role, so has set no cap for it. */
			notVolunteer: string;
		};
		/** The mirrored slice of a scholar's public ORCID record, shown wherever an editor
		 * needs to know who somebody is. See DESIGN.md's Scholar route section. */
		orcid: {
			header: string;
			/** {date} is when the record was last read. This line is load-bearing rather
			 * than decorative: it is what keeps the section from reading as Reciprocal
			 * Reviews' own claim about a person. */
			provenance: string;
			provenanceOwn: string;
			affiliation: string;
			education: string;
			keywords: string;
			works: string;
			links: string;
			/** Shown only to the scholar themselves. On a public profile the same words
			 * read as an accusation, and a visitor can do nothing about it. */
			problem: string;
		};
		/** Who a group of expertise keywords came from. Rendered as a screen-reader-only
		 * label beside a brand mark: the Reciprocal Reviews logo for what a volunteer told
		 * this venue, the ORCID mark for what their public record says. Naming both sides
		 * is what lets either one stand alone without being mistaken for the other. */
		expertise: {
			venue: string;
			orcid: string;
		};
		gift: {
			noTokens: string;
			button: {
				giftTokens: ButtonText;
			};
			field: {
				recipient: TextFieldText & { invalid: string };
				purpose: TextFieldText;
			};
			checkbox: {
				consent: string;
			};
			slider: {
				tokenAmount: SliderText;
			};
			options: {
				venue: OptionsText;
				currency: OptionsText;
			};
			fieldset: {
				legend: string;
				scholar: string;
				venue: string;
			};
		};
		transactions: {
			feedback: {
				noTransactions: string;
				notLoaded: string;
			};
			/** Templates for the purpose text recorded on transactions the
			 * platform generates automatically. {role}, {title}, {amount},
			 * and {shortfall} are substituted at runtime. */
			purposeTemplate: {
				compensation: string;
				mint: string;
				/** A bulk close's one mint. Takes `{amount}`, `{count}` and `{shortfall}`. */
				mintBatch: string;
				/** An author's payment returned by refund_submissions. Takes `{title}`, `{id}`. */
				refund: string;
			};
			cell: {
				minted: string;
				/** In the From column: tokens created by converting from another currency. */
				convertedIn: string;
				/** In the To column: tokens destroyed by converting to another currency. */
				convertedOut: string;
				/** The same two cells for a merger's rows. */
				mergedIn: string;
				mergedOut: string;
				/** A proposed payout from a venue's reserve, or a mint. */
				pendingApproval: string;
				/** A proposed charge to a scholar's own tokens, which only they can approve —
				 * typically a co-author's share of a submission cost. */
				pendingPayer: string;
				/** Shown in place of the remind button once a reminder was sent this visit. */
				reminded: string;
				allLoaded: string;
			};
			button: {
				/** Confirm-style: approval moves tokens and is permanent (RR005),
				 * so it must not be a single click. */
				approve: ConfirmButtonText;
				/** A venue admin emails the payer of a charge to their venue that is still
				 * waiting for the payer's approval. */
				remind: ButtonText;
				declineInitiate: ButtonText;
				declineConfirm: ConfirmButtonText;
				loadMore: ButtonText;
			};
			field: {
				declineReason: TextFieldText;
			};
			status: {
				proposed: string;
				approved: string;
				declined: string;
			};
			headers: {
				status: string;
				date: string;
				tokens: string;
				scholar: string;
				from: string;
				to: string;
				purpose: string;
				actions: string;
			};
			note: {
				/** What order the table is in. The list is not purely
				 * reverse-chronological: proposed transactions come first, whatever
				 * their date, so work waiting on an approver is never stranded behind
				 * pagination. Nothing else on screen can say that. */
				sortOrder: string;
			};
			error: {
				unknownVenue: string;
			};
			paragraph: {
				declineReason: string;
			};
		};
		roles: {
			tip: {
				/** Why the volunteer visibility setting is having no effect: the role is
				 * invite-only, or it is the venue's editor role. Both are status nobody can
				 * award themselves, so both stay public. The stored choice is kept, and
				 * takes effect if the role stops being either. */
				volunteerVisibilityInert: string;
				/** Warns an admin that unchecking "invite only" will, in the same click,
				 * hide a roster that was public a moment ago — the visibility setting stops
				 * being inert. Shown only when that setting is not `all`. */
				invitedHidesRoster: string;
				/** Explains max offers under its setting: why to keep it small, what counts
				 * toward it, and that a volunteer moves offers by withdrawing them. */
				offerLimit: string;
				/** Shown to admins on the first role in priority order. Priority zero is not
				 * just presentation: it is what the database checks when deciding who may
				 * approve assignments, edit an author list, and mark a submission done. */
				highestPriority: string;
			};
			feedback: {
				notInvited: string;
				consult: string;
				noRoles: string;
				/** On a role whose holders share pay, and as the tip on a share: the split rule. */
				sharedPay: string;
				notLoaded: string;
				/** Queries that were looked up and matched nobody at all. Named rather than
				 * left silent, and advisory: the invitation goes ahead without them. */
				inviteUnmatched: string;
				/** Queries whose every match is somebody who cannot be added again. Distinct
				 * from `inviteUnmatched`, because "nobody is called that" and "they are
				 * already here" are different news. Worded to be true of every state a
				 * volunteer record can be in, since create_volunteer refuses a second row
				 * whether the first is invited, accepted, declined, or paused. */
				inviteAlready: string;
				/** Queries whose every match has an invitation they never answered, while
				 * "They already agreed" is off. Says how to add them anyway, because that
				 * checkbox is the only way to, and nothing else on the form points at it.
				 * `{queries}`. */
				inviteWaiting: string;
				/** People with an unanswered invitation are chosen but "They already agreed"
				 * is off: inviting them again would be refused, so the button waits until the
				 * box is checked or they are removed. `{names}`. */
				inviteWaitingStaged: string;
				/** Confirms a batch of invitations went out. */
				invited: string;
				/** Confirms people were added directly, without an invitation. */
				added: string;
				/** How many of the role's volunteers would actually receive a call for volunteers.
				 * Not the same as the role's volunteer count, and deliberately so: someone
				 * with no verified address, someone who has silenced the notice, and the
				 * sender themselves are all excluded, and reporting the larger number would
				 * promise more than the send delivers. Takes `{count}`. */
				callForVolunteersRecipients: string;
				/** When the venue last asked, and who asked. Plain information, not a
				 * warning: there is no rate limit, and this exists so two co-chairs do not
				 * unknowingly send the same nudge an hour apart. Takes `{name}` and
				 * `{when}`. */
				callForVolunteersLast: string;
				/** Why the send is refused when the sender has verified no contact address. A
				 * call for volunteers replies to its sender, so there is nowhere for an answer to
				 * go. */
				callForVolunteersUnverified: string;
				/** Shown in place of the form when nobody would receive it. */
				callForVolunteersNobody: string;
			};
			button: {
				createRole: ButtonText;
				/** Sends the call for volunteers. A confirm button: the mail goes to everyone in
				 * the role at once and cannot be recalled. */
				callForVolunteers: ConfirmButtonText;
				removeAdmin: ConfirmButtonText;
				/** Beneath the email they get, where removeAdmin's symbol would say too little */
				removeAdminConfirm: ConfirmButtonText;
				addAdmin: ConfirmButtonText;
				/** Asked when a move would change which role is on top. {role} is the new one. */
				makeTop: ConfirmButtonText;
				priorityUp: ButtonText;
				priorityDown: ButtonText;
				addCompensation: ButtonText;
				removeCompensation: ConfirmButtonText;
				volunteer: ButtonText;
				accept: ButtonText;
				acceptInvite: ButtonText;
				decline: ConfirmButtonText;
				stop: ButtonText;
				resume: ButtonText;
				invite: ButtonText;
				/** Replaces `invite` when the admin has said the people chosen already agreed:
				 * seats them directly. A confirm button, because it puts a commitment on
				 * someone's profile without their clicking anything. */
				addAgreed: ConfirmButtonText;
				/** Takes a chosen scholar back off the list before anything is sent. `{name}` in
				 * the tip is replaced with theirs, because the tip is the button's aria-label and
				 * a row of buttons all announcing "x" is unusable. Not a confirm button: nothing
				 * has gone out, so there is nothing to undo. */
				removeInvite: ButtonText;
				deleteRole: ConfirmButtonText;
			};
			field: {
				newRoleName: TextFieldText;
				/** `invalid` when the text is neither an email nor an ORCID iD;
				 * `minter` when it names someone who mints the venue's currency,
				 * which the database forbids an admin from also doing. */
				adminScholar: TextFieldText & { invalid: string };
				/** The role invite's field. It takes a comma-separated list of email
				 * addresses, ORCID iDs, and names, so the label names all three. There is no
				 * `invalid`, because nothing the field can hold is a mistake — a query that
				 * matches nobody is reported as a query that matched nobody, not as text
				 * that should not have been typed. */
				invite: TextFieldText;
				/** The call for volunteers itself — the editor's own words, and the only prose
				 * anybody writes into RR's mail. The note explains the two things the
				 * pipeline does to it that a writer would not expect: a link is rendered
				 * inert, because branded mail must not carry a caller's URL, and the whole
				 * note arrives as one paragraph. */
				callForVolunteers: NotedTextFieldText & { invalid: string };
				roleName: TextFieldText;
				roleDescription: TextFieldText;
				compensationRationale: TextFieldText;
				expertise: TextFieldText;
				/** Per-volunteer soft cap on the number of papers the volunteer
				 * is willing to review for this role. Empty = unspecified. */
				papers: TextFieldText & { invalid: string };
			};
			/** Captions for the two rows under the invite field: who the queries matched,
			 * and who has been chosen from them. Lowercase, like a field label, because that
			 * is what they are — a name for the group beside them, not a sentence. */
			fieldset: {
				matches: string;
				invites: string;
			};
			card: {
				settings: CardText;
				admins: CardText;
				unnamed: string;
			};
			checkbox: {
				invited: string;
				/** On the invite form: the people chosen already agreed, so add them directly
				 * instead of inviting them. */
				agreed: string;
				anonymousAuthors: string;
				/** Whether holders of the role on one submission share its compensation. */
				sharesCompensation: string;
				takesOffers: string;
				/** Whether the role caps how many submissions each volunteer may volunteer for. */
				offerLimit: string;
			};
			slider: {
				compensation: SliderText;
				desiredAssignments: SliderText;
				/** The most submissions each volunteer may volunteer for in the role. */
				maxOffers: SliderText;
				dueDays: SliderText;
				/** Fewer than this many people in the role flags a paper. */
				peopleNeeded: SliderText;
			};
			options: {
				approver: OptionsText;
				/** Who may see the role's volunteers. The note has to say plainly what each
				 * choice publishes, because the admin choosing it is deciding on other
				 * people's behalf and cannot see the result from where they are standing —
				 * they keep seeing the whole roster whatever they pick. */
				volunteerVisibility: OptionsText;
			};
			/** Labels for the fixed choices of an Options control. `options.approver`
			 * builds its labels from role names, so this is the first set of them that
			 * has to be written rather than derived. */
			optionLabels: {
				volunteerVisibility: {
					all: string;
					completed: string;
					none: string;
				};
			};
			headers: {
				type: string;
				compensation: string;
				rationale: string;
			};
			paragraph: {
				createRole: string;
				adminsDescription: string;
				addAdmin: string;
				inviteDescription: string;
				administeredBy: string;
				roleOpen: string;
				roleInvited: string;
				volunteersCount: string;
				/** Introduces the call-for-volunteers form: who it reaches and that it is the
				 * editor's own words, not an automated notice. */
				callForVolunteers: string;
				invited: string;
				declined: string;
				volunteering: string;
				stopped: string;
				/** A volunteer's own active assignments in the role, against their cap.
				 * {used} and {cap}. `loadAtCap` when they have reached it, shown as a warning
				 * like the one editors see, followed by `loadNote`; `loadNoCap`, with {used}
				 * only, when they set none. */
				load: string;
				loadAtCap: string;
				loadNoCap: string;
				/** Under the count: it is what editors see, and it only knows assignments
				 * recorded here, so invitations accepted in the venue's own reviewing system
				 * may be missing. Asks the volunteer to correct for that. */
				loadNote: string;
			};
		};
		/** What a paper reviewed here needs. Those about a role take `{role}` and `{count}`. */
		attention: {
			check: string;
			returned: string;
			/** For any conversation the viewer is in. Takes `{count}`. */
			unread: string;
			recommended: string;
			to_decide: string;
			to_answer: string;
			more_time: string;
			unanswered: string;
			past_due: string;
			too_few: string;
		};
		tasks: {
			button: {
				accept: ButtonText;
				decline: ConfirmButtonText;
			};
			headers: {
				kind: string;
				task: string;
			};
			tip: {
				tasks: string;
			};
			cell: {
				kind: {
					invitation: string;
					/** Followed by a link to it. */
					reviewInvitation: string;
					/** Followed by a paper and what it needs, from `view.attention`. */
					attention: string;
					/** Likewise, when messages are all that's waiting. */
					messages: string;
					transaction: string;
					pendingAssignment: string;
					/** Completed work whose compensation awaits this approver. */
					pendingCompensation: string;
					outgoingTransaction: string;
					/** An exchange rate proposal awaiting this minter. */
					exchange: string;
					/** A merger proposal awaiting this minter. */
					merger: string;
				};
				/** Why an editor's submission is on their list. An editor is seated on every
				 * submission their venue receives, so the seat alone is not a task; these say
				 * which of the two things the submission is actually waiting on them for. */
				editor: {
					/** Nobody is seated in a reviewing role yet. */
					unstaffed: string;
					/** Every seated reviewer is settled, so it can be marked done. */
					ready: string;
				};
				/** After an invitation to review. Takes `{date}`. */
				answerBy: string;
				pendingTransactionsAfter: string;
				/** After a link naming a proposed exchange rate. */
				exchangeAfter: string;
			};
		};
		commitments: {
			headers: {
				venue: string;
				role: string;
			};
		};
	};
	component: {
		/** The rich text editor, which can switch to Markdown. */
		/** An email as its reader would see it */
		emailNotice: {
			/** Before the name of the email */
			sends: string;
			changed: string;
			edit: ButtonText;
			done: ButtonText;
			undo: ButtonText;
			once: string;
			/** When several people get it, each with their own details. {count} is how many. */
			each: string;
			/** When several people get it, word for word the same. {count} is how many. */
			all: string;
			/** When an action on several papers sends several. {count} is how many. */
			copies: string;
			/** In place of an email nobody would get. {email} is its name. */
			unreached: string;
			fixed: string;
			tokens: string;
			unknown: string;
			close: ButtonText;
		};
		emailPreview: { subject: string; message: string; loading: string };
		richText: {
			/** The choice between the two ways to write */
			mode: { legend: string; rich: string; markdown: string };
			/** What the row of formatting buttons is called */
			toolbar: string;
			tools: Record<ToolName, ButtonText>;
			link: {
				address: TextFieldText;
				/** Shown when a link can't go to what was typed */
				invalid: string;
				apply: ButtonText;
				remove: ButtonText;
				cancel: ButtonText;
			};
			/** Shown when only Markdown is available */
			failed: string;
			/** How to format text in each way. Markdown. `{mod}` is Ctrl or ⌘, and `keys` is also
			 * read out whenever a screen reader reaches the text, so it stays short. */
			help: { summary: string; keys: string; rich: string; markdown: string };
		};
		/** Formatted text that can be edited in place */
		prose: { edit: ButtonText; save: ButtonText; cancel: ButtonText; discard: ConfirmButtonText };
		dialog: {
			close: ButtonText;
		};
		text: {
			save: ButtonText;
			edit: ButtonText;
			cancel: ButtonText;
			/** Shown on the toggle while the edit is being written, so a slow save isn't
			 * a second of silence. The button is disabled for the duration. */
			saving: ButtonText;
		};
		header: {
			logout: ButtonText;
		};
		notification: {
			dismiss: ButtonText;
		};
		copyButton: {
			copy: ButtonText;
			copied: ButtonText;
		};
		verifyEmail: {
			field: {
				email: TextFieldText & { invalid: string };
			};
			button: {
				send: ButtonText;
				/** Ask for a fresh link for the address already pending. */
				resend: ButtonText;
				/** Abandon the pending address and type a different one. */
				different: ButtonText;
			};
			feedback: {
				/** A link is out and still live — shown on every visit, not just the one
				 * that sent it, since the request now outlives the page that made it. */
				pending: string;
				/** The link went unused long enough to lapse. Not an error: the next step
				 * is one button away. */
				expired: string;
				/** The message never left the building (public.emails.delivery), so waiting
				 * for it is pointless. */
				undelivered: string;
				/** Seconds left on the one-minute cooldown, counted down beside a disabled
				 * resend button so the limit is never hit as an error. */
				wait: string;
				/** Fallback when the server gave no recognizable reason. */
				error: string;
				unchanged: string;
				/** The one-minute rate limit was hit; a link is already on its way. */
				cooldown: string;
				/** This deployment has no `site_url` vault secret, so no link can be built.
				 * A configuration fault, not something the scholar can retry into working. */
				notConfigured: string;
				/** The session ended between loading the page and submitting. */
				signedOut: string;
			};
		};
	};
	error: {
		UpdateScholarStatus: string;
		UpdateScholarExpertise: string;
		EditVenueExpertisePrompt: string;
		GetOfferExpertise: string;
		ExpertiseRequired: string;
		UpdateScholarName: string;
		UpdateScholarEmail: string;
		VerifyEmail: string;
		LoadPendingEmailVerification: string;
		UpdateScholarAvailability: string;
		LoadNotificationSettings: string;
		UpdateNotificationSetting: string;
		CreateProposal: string;
		EditProposalTitle: string;
		EditProposalCensus: string;
		EditProposalEditors: string;
		EditProposalMinters: string;
		EditProposalURL: string;
		CreateSupporter: string;
		UpdateCurrencyName: string;
		UpdateCurrencyDescription: string;
		UpdateCurrencyTargets: string;
		EditSupport: string;
		RemoveSupport: string;
		DeleteProposal: string;
		ApproveProposalNotFound: string;
		ApproveProposalNoScholars: string;
		ApproveProposalNoMinters: string;
		ApproveProposalNoVenue: string;
		ApproveProposalCannotUpdateVenue: string;
		ApproveProposalNoCurrency: string;
		EditVenueDescription: string;
		EditVenueAdmins: string;
		EditVenueAddEditorVenueNotFound: string;
		ScholarNotFound: string;
		EditVenueAddEditorAlreadyEditor: string;
		EditVenueTitle: string;
		EditVenueShortTitle: string;
		EditVenueURL: string;
		EditVenueReviewSystemURL: string;
		EditVenueReplyEmails: string;
		EditVenueDefaultEditor: string;
		EditVenueRelevantVenues: string;
		EditVenueSlug: string;
		/** The web address someone asked for belongs to another venue. Raised by the unique
		 * index, which is what actually decides a contested address — the field's own
		 * availability check can only say the address was free a moment ago. */
		VenueAddressTaken: string;
		/** The web address broke the format rule at the database. The field validates the
		 * same rule, so seeing this means something reached the write unvalidated. */
		VenueAddressInvalid: string;
		EditVenueInactive: string;
		/** Activating a venue with no web address (RR016). The settings switch is disabled
		 * until one is set, so seeing this means the page was stale. */
		VenueNeedsWebAddress: string;
		/** New work at an inactive venue (RR028): a submission, a self-signup, a resumed role,
		 * an offer, a call for volunteers, or reopened volunteering. Raised by the database whichever write
		 * tried it, so it names the venue's state rather than the action. */
		VenueInactive: string;
		EditVenueAnonymousAssignments: string;
		EditVenueVetThanks: string;
		EditVenueWelcomeAmount: string;
		EditVenuePaymentFree: string;
		EditVenueHosting: string;
		EditVenueManuscriptIDPattern: string;
		/** RR010: only stewards let a venue host reviewing here. */
		HostingNotSteward: string;
		/** RR043: no steward has enabled hosting for this venue. */
		HostingNotEnabled: string;
		/** RR044: hosting needs a manuscript ID pattern. */
		HostingNeedsPattern: string;
		/** RR045: hosting needs two people who could each handle a paper the other can't. */
		HostingNeedsCover: string;
		/** RR046: a paper was recorded at a venue that takes its papers here. */
		VenueHostsReviews: string;
		EditVenueTransactionReminderFrequency: string;
		EditRoleTakesOffers: string;
		EditRoleDesiredAssignments: string;
		EditRoleAnonymousAuthors: string;
		EditRoleVolunteerVisibility: string;
		EditRoleApprover: string;
		CreateRole: string;
		UpdateRoleName: string;
		UpdateRoleDescription: string;
		UpdateRoleInvited: string;
		UpdateRoleAmount: string;
		ReorderRole: string;
		DeleteRole: string;
		UpdateSubmissionType: string;
		CreateSubmissionType: string;
		EditSubmissionType: string;
		EditSubmissionTypeCost: string;
		DeleteSubmissionType: string;
		CreateCompensation: string;
		EditCompensation: string;
		CreateVolunteer: string;
		AlreadyVolunteered: string;
		UpdateVolunteerActive: string;
		RemoveVolunteer: string;
		UpdateVolunteerExpertise: string;
		UpdateVolunteerPapers: string;
		UpdateAssignmentPreference: string;
		CreatePreferenceLevel: string;
		EditPreferenceLevel: string;
		ReorderPreferenceLevel: string;
		DeletePreferenceLevel: string;
		CreateFileKind: string;
		EditFileKind: string;
		DeleteFileKind: string;
		LoadDraftFiles: string;
		UploadFile: string;
		OpenFile: string;
		RemoveFile: string;
		LoadPaperFiles: string;
		AllowNewFiles: string;
		RequestAccessibleVersion: string;
		CloseAccessibilityRequest: string;
		/** RR068: the paper was withdrawn or finished. */
		PaperNotUnderReview: string;
		/** RR069: a request is already open. */
		AlreadyRequested: string;
		LoadFileDownloads: string;
		/** RR063: someone is assigned to review the paper, or it is out of review. */
		FilesLocked: string;
		/** RR064: a file has 20 versions. */
		TooManyVersions: string;
		/** RR065: no paper reviewed at this venue has that ID. */
		PaperNotFound: string;
		/** RR066: the steward wrote, reviews or has a conflict with the paper. */
		FileDownloadsRefused: string;
		/** RR060: the venue doesn't take a file of that kind, format or size. */
		FileNotTaken: string;
		/** RR061: too many uploads were started and not finished. */
		TooManyUploads: string;
		/** RR062: it was replaced or removed, or isn't theirs. */
		FileGone: string;
		/** What arrived isn't what its name says. */
		FileMismatch: string;
		CreateReviewQuestion: string;
		EditReviewQuestion: string;
		DeleteReviewQuestion: string;
		LoadReviewQuestion: string;
		CreateSubmissionQuestion: string;
		EditSubmissionQuestion: string;
		DeleteSubmissionQuestion: string;
		CreateSubmissionDraft: string;
		SaveSubmissionDraft: string;
		DeleteSubmissionDraft: string;
		/** RR047: a draft was started where papers are reviewed in another system. */
		VenueReviewsElsewhere: string;
		/** RR048: the scholar has as many drafts at this venue as it allows. */
		TooManySubmissionDrafts: string;
		SubmitDraft: string;
		LoadAuthorship: string;
		AnswerAuthorship: string;
		InviteAuthor: string;
		/** RR054: they were emailed less than a minute ago. */
		InviteAuthorTooSoon: string;
		/** RR055: they have an account, or said they didn't write the paper. */
		InviteAuthorNobody: string;
		/** RR049: the draft was deleted or already submitted. */
		SubmissionDraftGone: string;
		/** RR050: the draft was saved in another tab since this one read it. */
		SubmissionDraftChanged: string;
		/** RR067: the venue needs the reports on its PDFs to be read first. */
		ReportsNotRead: string;
		AcknowledgeReport: string;
		/** RR051: something the form requires is missing. */
		SubmissionIncomplete: string;
		/** RR007: the payments don't add up to the cost. */
		SubmissionPaymentsWrong: string;
		/** RR008: someone is listed as an author twice. */
		SubmissionDuplicateAuthor: string;
		/** RR052: a paper reviewed here is unpaid, so nobody but its editor can be assigned. */
		AwaitingPayment: string;
		/** RR053: an ID or author list was edited on a paper reviewed here. */
		HostedSubmissionFixed: string;
		/** RR056: its authors withdrew it. */
		SubmissionWithdrawn: string;
		WithdrawSubmission: string;
		/** RR058: it was already withdrawn or done. */
		WithdrawSubmissionLate: string;
		LoadCheckItems: string;
		EditCheckItem: string;
		EditVenueDecision: string;
		LoadVenueDecision: string;
		LoadEmailTemplates: string;
		EditEmailTemplate: string;
		LoadPaperCheck: string;
		CheckPaper: string;
		ReturnPaper: string;
		RejectPaper: string;
		SubmissionRejected: string;
		EditorPayUnset: string;
		SaveCorrections: string;
		SendBack: string;
		/** RR050: a co-author saved corrections since this page read them. */
		CorrectionsChanged: string;
		EditRoleDueDays: string;
		EditRolePeopleNeeded: string;
		RequestExtension: string;
		SetDueDate: string;
		LoadExtensions: string;
		LoadReminders: string;
		LoadMessages: string;
		PostMessage: string;
		EditMessage: string;
		WithdrawMessage: string;
		HideMessage: string;
		OpenDiscussion: string;
		/** RR099 */
		DiscussionNotReady: string;
		/** RR096: gone, or not the viewer's, without saying which. */
		ConversationGone: string;
		/** RR097 */
		ConversationClosed: string;
		/** RR098 */
		MessageFixed: string;
		LoadReviews: string;
		StartReview: string;
		SaveReview: string;
		SubmitReview: string;
		ReviewChanged: string;
		LoadDecision: string;
		SaveDecision: string;
		RecommendDecision: string;
		ReleaseDecision: string;
		/** RR050: saved in another tab since this one read it. */
		DecisionChanged: string;
		/** RR100 */
		DecisionNotOffered: string;
		/** RR101 */
		DecisionNeedsLetter: string;
		/** RR102 */
		DecisionReviewsReturned: string;
		/** RR103 */
		DecisionReviewsChanged: string;
		/** RR104 */
		SubmissionDecided: string;
		CorrectDecision: string;
		/** RR105 */
		DecisionFirst: string;
		/** RR106 */
		DecisionSuperseded: string;
		/** RR107 */
		CorrectionNeedsReason: string;
		ReviewClosed: string;
		ReviewNoForm: string;
		ReviewGone: string;
		ReviewAnswered: string;
		ReviewAwaitsAnswer: string;
		ReviewNotSubmitted: string;
		AnswerReview: string;
		ReviewIncomplete: string;
		CompensationReviewFirst: string;
		LoadAttention: string;
		/** RR085 */
		DueDateNotLater: string;
		LoadInvitations: string;
		InviteToReview: string;
		CancelInvitation: string;
		AnswerInvitation: string;
		ConfirmAssignment: string;
		RemoveFromPaper: string;
		/** RR075: on a paper reviewed here, reviewers are invited. */
		ReviewersAreInvited: string;
		/** RR076: an author or someone with a conflict, without saying which. */
		InviteeExcluded: string;
		/** RR077 */
		InviteeAlready: string;
		/** RR078 */
		DueDateInvalid: string;
		/** RR079 */
		InvitationAnswered: string;
		/** RR080: the site doesn't know its own address. */
		CannotEmailLinks: string;
		/** RR081 */
		InviteeIncomplete: string;
		/** RR082 */
		TooManyInvitees: string;
		SetReminder: string;
		/** RR084 */
		ReminderGone: string;
		/** RR083 */
		MessageInvalid: string;
		/** RR070: the paper is at another stage than the page showed. */
		PaperMovedOn: string;
		/** RR071: someone is assigned to review it, so it can't be returned. */
		PaperHasReviewers: string;
		/** RR072: no editor has checked it, so nobody can be assigned below them. */
		PaperNotChecked: string;
		LoadAuthorChanges: string;
		ProposeAuthorChange: string;
		CancelAuthorChange: string;
		DecideAuthorChange: string;
		/** RR057: the change would remove someone who was charged for the paper. */
		AuthorCharged: string;
		/** RR058: the request was settled already, or the paper is no longer under review. */
		AuthorChangeSettled: string;
		/** RR059: another request is open. */
		AuthorChangeOpen: string;
		CreateDeclineReason: string;
		EditDeclineReason: string;
		ReorderDeclineReason: string;
		DeleteDeclineReason: string;
		InviteToRole: string;
		AddToRole: string;
		/** add_to_role or add_to_role_and_match refused someone who declined the role (RR027). */
		AddToRoleDeclined: string;
		AcceptRoleInvite: string;
		EditCurrencyMinters: string;
		AddCurrencyMinter: string;
		AlreadyMinter: string;
		MintTokens: string;
		TransferVenueTokens: string;
		TransferScholarTokens: string;
		TransferTokensInsufficient: string;
		CreateTransaction: string;
		GetScholarTransactions: string;
		TransactionMissingFrom: string;
		TransactionMissingTo: string;
		PendingTransactionHasTokens: string;
		UnknownTransaction: string;
		TransactionNotDeclined: string;
		/** The caller tried to export or erase an account that is not theirs. */
		NotYourAccount: string;
		/** Exporting a scholar's data failed. */
		ExportScholarData: string;
		/** Erasing a scholar's account failed. */
		EraseScholar: string;
		/** RR010: the caller is not a steward, so cannot change who is one. */
		NotSteward: string;
		/** RR012: there must always be one steward, or nobody can appoint another. */
		LastSteward: string;
		/** RR013: stepping down is an act another steward performs. */
		CannotDemoteSelf: string;
		/** The scholar being promoted is already a steward. */
		AlreadySteward: string;
		/** Promoting a scholar to steward failed. */
		PromoteSteward: string;
		/** Removing a scholar as a steward failed. */
		DemoteSteward: string;
		AlreadyApproved: string;
		SelfDealingApproval: string;
		ApproveTransaction: string;
		TransactionApprovalUpdate: string;
		MissingApprovalVenue: string;
		MissingRecipient: string;
		UndeletedTransaction: string;
		InvalidCharges: string;
		NewSubmission: string;
		/** RR009: the caller is neither a listed author nor a venue admin. */
		SubmissionNotAuthor: string;
		UnknownVenue: string;
		MissingSubmissionCharge: string;
		BulkImportSubmissions: string;
		UpdateSubmissionExpertise: string;
		UpdateSubmissionTitle: string;
		UpdateSubmissionOffersClosed: string;
		UpdateSubmissionNote: string;
		UpdateSubmissionExternalID: string;
		UpdateSubmissionPrevious: string;
		DuplicateExternalID: string;
		SubmissionLocked: string;
		MarkSubmissionDoneRPC: string;
		ApproveAssignment: string;
		CreateAssignment: string;
		CompensationSubmissionNotFound: string;
		CompensationAssignmentCheck: string;
		CompensationAlreadyPaid: string;
		CompensationDeclined: string;
		CompensationEditorRole: string;
		CompensationNotEligible: string;
		LoadUnmatchedAssignments: string;
		MatchAssignments: string;
		AssignFromList: string;
		CloseSubmissions: string;
		SetSubmissionsOpenToVolunteers: string;
		DeleteSubmissions: string;
		MatchAssignmentsNotVolunteer: string;
		DismissUnmatchedAssignment: string;
		CompleteAssignmentNotFound: string;
		CompleteAssignmentRoleNotFound: string;
		CompleteAssignmentVenueNotFound: string;
		CompleteAssignmentInsufficientTokens: string;
		CompleteAssignmentRPC: string;
		/** Recording and paying for missed work on a done submission failed. */
		PayMissedWork: string;
		RefundSubmissions: string;
		EditRoleSharesCompensation: string;
		/** pay_missed_work refused: not done, wrong venue, an author, or a conflict. */
		PayMissedWorkNotAllowed: string;
		DeleteAssignment: string;
		DeclineOffer: string;
		OfferNotPending: string;
		/** An offer past the volunteer's budget for the role (RR025). */
		OfferLimitReached: string;
		/** An offer the submissions page does not offer: on a role that takes no offers, a
		 * submission that is done, a role already full, or a second offer (RR026). */
		OfferNotAllowed: string;
		EditRoleOfferLimit: string;
		LoadOfferBudget: string;
		EmailScholar: string;
		ApproveProposalNoSupporters: string;
		DeclareConflict: string;
		NoRoleCompensation: string;
		LoadVenue: string;
		LoadCurrency: string;
		LoadScholar: string;
		BackfillORCIDProfiles: string;
		LoadORCIDMirrorHealth: string;
		EnsureScholar: string;
		LoadSubmission: string;
		LoadTransaction: string;
		LoadRole: string;
		LoadAssignment: string;
		LoadVolunteer: string;
		LoadToken: string;
		LoadCurrencyHealth: string;
		LoadLargestHolders: string;
		LoadExchange: string;
		ProposeExchange: string;
		/** RR038: a proposal for the same pair and direction is already open. */
		ExchangeProposalExists: string;
		ApproveExchange: string;
		DeclineExchange: string;
		WithdrawExchange: string;
		/** RR039: the proposal was already approved, declined or withdrawn. */
		ExchangeNotOpen: string;
		EndExchange: string;
		/** RR041: the rate ended or was replaced. */
		ExchangeNotActive: string;
		ProposeMerger: string;
		MergerPreview: string;
		/** RR042: another merger involving one of the two currencies is under way. */
		MergerUnderWay: string;
		ConvertTokens: string;
		/** RR040: a conversion may destroy or create at most 100 tokens. */
		ConversionTooLarge: string;
		MintTooLarge: string;
		/** RR034: the currency was merged into another, so nothing mints or moves in it. */
		CurrencyMerged: string;
		/** RR035: the currency is being merged into another; payments resume in minutes. */
		CurrencyMerging: string;
		/** RR036: a mint aimed at a venue that uses a different currency. */
		MintVenueOtherCurrency: string;
		/** RR037: an attempt to change a venue's currency directly. */
		VenueCurrencyFixed: string;
		DefaultEditorNotEditor: string;
		RequestTokenReturn: string;
		RequestTokenReturnUnverified: string;
		LoadProposal: string;
		LoadCompensation: string;
		LoadPreferenceLevel: string;
		LoadDeclineReason: string;
		LoadFileKind: string;
		LoadSubmissionQuestion: string;
		LoadSubmissionDraft: string;
		LoadSubmissionType: string;
		LoadConflict: string;
		ProposeThanks: string;
		ApproveThanks: string;
		DeclineThanks: string;
		LoadThanks: string;
		CallForVolunteers: string;
		/** The one call-for-volunteers failure a person can fix themselves, so it says what to do
		 * rather than that something went wrong. */
		CallForVolunteersUnverified: string;
		CallForVolunteersStatus: string;
	};
};

export { type LocaleText as default };
