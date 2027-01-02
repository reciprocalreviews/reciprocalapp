# Changes

Hi! This is where we document all notable changes, including bug fixes, enhancements, and dependency updates. Dates should be in`YYYY-MM-DD` format.

## 0.7.18 - 2027-01-01

### Added

- **Venues that review papers here can name the decisions their editors make, each with a letter to start from.** Admins also choose which roles recommend or make decisions, and what reviewers can read afterward (#298).
- **Editors can release a decision on a paper reviewed here, with a letter and its reviews for the authors to read.** Other roles can recommend one first, if the venue lets them (#298).
- **Releasing a decision now pays its reviewers, and an editor can close the paper out in the same step.** A released decision can also be corrected, with a reason its authors can read (#298).

## 0.7.17 - 2026-12-31

### Added

- **Editors can talk to each other, and privately with each reviewer, on papers reviewed here.** Reviewers see editors' roles but not their names, and nobody outside a conversation can read it or tell that it exists (#297).
- **A paper's authors and its editors can write to each other here, at any time after it's submitted, including after a rejection.** Authors see editors' roles but not their names, and reviewers can't read the conversation or tell that it exists (#297).
- **Reviewers who have submitted can discuss a paper with each other and its editors, under their labels.** Each venue chooses when a discussion opens, or not to have them, and editors can hide a message from the other reviewers (#297).
- **New messages are emailed about once, until they're read.** The email doesn't say who wrote or what, and unread messages also appear in tasks and on the submissions page (#297).

## 0.7.16 - 2026-12-30

### Added

- **Venues that review papers here can write a review form for each role.** Questions can be written answers, choices, or ranked scales whose ranks all have labels, and each can be limited to certain submission types (#296).
- **Reviewers write and submit their reviews here.** A review saves as they type and only they can see it until they submit it, which also asks for their compensation; they can revise it while the paper is under review (#296).
- **Editors answer each review: they accept it, which pays the reviewer, ask for improvements by a new date, or withhold it from the authors.** Withholding needs a reason and a choice about pay, and nobody is paid without submitting a review (#296).
- **Reviewers read each other's reviews once they've submitted their own.** Each appears under a random label from a set the venue chooses, such as "Reviewer Otter", and a venue can show names instead or keep reviews separate until a decision (#296).
- **Reviewers are reminded three days before a review is due and a day after, and editors are told when one is late.** Editors can reword or turn off each reminder, and see which reviews are ready to answer on the submissions page and in their tasks (#296).

## 0.7.15 - 2026-12-29

### Changed

- **Venues can reword every email they send, not only those about reviewing papers here.** They have their own step in venue settings, grouped by who receives them, and a venue that changes nothing keeps sending what it does now (#328).
- **Editors see each email about a paper before it's sent, and can change it, at every venue.** This covers assigning, removing, declining, paying, closing out, refunding, reminding an author of a charge, and thank-you notes (#328).
- **Editors and admins also see, and can change, the emails that bulk actions, roles and running the venue send.** A bulk action has one message, filled in for each person, and says how many people get it (#328).

## 0.7.14 - 2026-12-28

### Added

- **Editors check papers before review.** At venues that review papers here, an editor passes each new paper against the venue's checklist, or returns it to its authors with a letter to correct and send back at no extra charge (#295).
- **Editors can reject a paper without review.** Its authors get a letter and, unless the venue or the editor chooses otherwise, all their tokens back except what the editor is paid (#295).
- **Editors invite reviewers, who accept or decline here.** People see the abstract, due date and venue's policies first, and a paper's files open to them only once they say they have no conflict and will keep it confidential (#295).
- **Editors can invite reviewers who have no account, and everyone is reminded once.** People invited by name and email get a link where they can decline without an account, or sign in with ORCID to accept (#295).
- **Venues can reword the emails sent about reviewing papers.** In venue settings, admins edit each email's subject and message with a preview of what people will receive, and can return to our wording at any time (#295).
- **Editors see each email about a paper before it's sent, and can change it.** They can also reword or turn off the reminder an invited reviewer would get (#295).
- **Reviewers can ask for more time.** They propose a date and say why, and an editor agrees, picks another date, or declines; editors can also change a due date at any time (#295).
- **Editors see which papers need something.** The submissions page and their profile's tasks flag papers waiting for a check, late answers and late work, requests for more time, and roles with fewer people than the venue says each paper needs (#295).

### Changed

- **Asking to be paid for a paper reviewed here is only for people assigned to it.** Anyone else is told there is no submission with that ID (#295).

### Fixed

- **Links to a section of venue settings open the right step.** Links to the files and editor's checklist sections used to open the first step instead.

## 0.7.13 - 2026-12-27

### Added

- **A rich text editor, first for venue descriptions.** Write with a toolbar, shortcuts or Markdown, switch between them at any time, and paste from Word or Google Docs.

### Changed

- **Venue descriptions keep the line breaks their admins type,** and admins see the description formatted, as visitors do. Images, tables and raw HTML in a description show as the characters typed.

## 0.7.12 - 2026-12-27

### Added

- **A report on each PDF an author uploads.** It lists what could stop someone reading it with a screen reader and where it names its authors, with how to fix each in Word, LaTeX or another tool (#293).
- **Venues can choose what PDF reports ask of authors:** only names, also what makes a PDF hard to read, or both with a box authors must tick before submitting. Editors can now run the same check on a submitted paper's PDFs (#293).
- **Accessible versions of a paper's PDFs.** Authors can add one beside each PDF, and anyone assigned who can't read a PDF can ask for one without the authors or editor being told who asked (#293).

## 0.7.11 - 2026-12-27

### Added

- **Files from authors.** Admins of a venue that reviews papers here can now say which files authors should send, in which formats, how large, and who can open them (#292).
- **Authors can upload their paper's files to a draft.** Each file is checked against its format when it arrives, and a paper can't be submitted until every file the venue requires is there (#292).
- **Editors and reviewers can open a submitted paper's files.** Files save under names that don't say who wrote them, and every download is recorded for stewards to look up (#292).
- **New versions of a paper's files.** Authors can upload them until someone is assigned to review, and after that when an editor allows it; everyone assigned is told and can still open the version they started with (#292).
- **Uploaded files are backed up every night**, encrypted and kept apart from the site. A file that is deleted leaves the backups within 90 days (#292).

## 0.7.10 - 2026-12-26

### Fixed

- Fixed an occasional “Unable to load submissions” message on a venue's submissions page. Reloading the page used to clear it.
- Updated internal tooling for stability.

## 0.7.9 - 2026-12-26

### Added

- **Authors can withdraw a paper submitted here.** If nobody had been assigned to review it, what the authors paid is returned; otherwise the venue keeps it to pay the people who did the work.
- **Authors can ask to change who is listed on a submitted paper.** They give a reason, the other authors are told, and nothing changes until an editor approves it.
- Editors can remove someone who says they didn't write a paper, or keep them listed. Nobody who was charged for a paper can be removed from it.

## 0.7.8 - 2026-12-26

### Added

- **Co-authors can join a paper submitted here.** Anyone listed without an account is emailed a link to confirm they wrote it with their ORCID iD, or to say they didn't, which needs no account ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)).
- **Co-authors with an account are told when they're listed**, even if they pay nothing. They can tell the editor from the paper's page that they didn't write it.
- A paper's authors can see whether each co-author without an account has been invited, and email them again.

### Changed

- **Editors are told when an author is also assigned to the paper.** If its editor turns out to be an author, the paper goes to another editor, as it does when an editor declares a conflict.

## 0.7.7 - 2026-12-26

### Added

- **Submit a paper for review here.** At a venue that reviews papers on Reciprocal Reviews, authors can now finish a draft: list everyone who wrote it, split the cost and submit ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)).
- **List co-authors without an account** by name and email address. Only the paper's authors, editors and admins can see the address.
- **Papers submitted here get a manuscript ID** from the venue's pattern, and a revision adds .R1, .R2 and so on to the original's.
- **Answers from the authors** now appear on the submission's page. Each shows only to the readers the venue chose for that question.

### Changed

- **Papers submitted here wait for payment.** Until every author has paid, a paper can't be opened to volunteers and only its editor can be assigned, unless the venue's settings say otherwise.
- Questions for authors now warn that answers everyone assigned can see may reveal who the authors are.

## 0.7.6 - 2026-12-26

### Added

- **Drafts for venues that review papers here.** Authors can write up a paper, leave, and pick it up later; drafts save as you type and only you can see them ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)).
- **Questions for authors.** Venues that review papers here can ask their own questions, including statements authors must agree to, and choose who sees each answer.

## 0.7.5 - 2026-12-26

### Added

- **Venues can prepare to review papers on Reciprocal Reviews.** Once a steward enables it, a venue's admins choose it in settings, along with how papers are numbered and whether review waits for payment ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)).

### Fixed

- Submissions can only be created through the submission form and the bulk importer. Before, a signed-in scholar could add one directly through the API, skipping the checks on its authors and payments.

## 0.7.4 - 2026-12-26

### Changed

- **Submitting no longer reveals whether a co-author has enough tokens.** The form checks only your own share, and co-authors are still emailed to approve theirs.

## 0.7.3 - 2026-12-26

### Changed

- Updated dependencies, including TypeScript 7.1, Svelte 5.63, SvelteKit 3.7, the Supabase CLI 3.8 and the Vercel CLI 69.10.
- **A declared conflict is now visible only to the scholar who declared it and the people who assign work on that submission.** Any signed-in scholar could read them before.
- **Venue admins can no longer read the log of emails sent about their venue.** No page showed it.
- **Other people's token balances are now shown as of the previous Monday, and only to minters and the people who assign work at a venue.** They were live and visible to every active volunteer, so a payment could be traced to the day it was made; your own balance is still live.

### Fixed

- **Authors now count as conflicted on their own submission everywhere.** A venue admin or editor who wrote a submission could see and manage who was assigned to it; they no longer can, and the submission page tells them another editor or admin handles it.
- **Payments for work on a submission are hidden from a minter or venue admin who wrote it or declared a conflict with it.** They could see who was paid for reviewing their own submission in the transaction lists.

## 0.7.2 - 2026-12-22

### Added

- **A venue can choose up to five addresses that replies to its emails go to**, such as an editorial office and an editor, in its settings. With none, replies still go to its first admin.

### Changed

- **Replying to the Monday volunteering digest or a charge reminder now reaches the venue**, when everything in it is about one venue. Those replies used to go to the Reciprocal Reviews stewards.

### Fixed

- **Reminder emails count correctly at venues with more than 1,000 assignments.** They could say submissions had no editor when they did, and leave out compensation requests or send them to the wrong people.

## 0.7.1 - 2026-12-20

### Added

- **Currencies can now have exchange rates, and scholars can convert tokens between them** (#34). A rate such as "3 of one currency for 2 of another" takes effect when every minter of both currencies approves it, and you convert on a currency's new Exchange page.
- **Minters can propose, approve, decline, change and end exchange rates** on that page, and are emailed at each step. Any one minter of either currency can end a rate at once.
- **Your profile and the form that pays for a submission now point to a conversion** when you hold another currency that can be converted into the one you need.
- **Minters can merge one currency into another** (#35). Once every minter of both approves, each holder's tokens are replaced at the agreed ratio, rounded up, and the retired currency's venues move to the surviving one with their prices converted.
- **A merger shows what it would change before anyone agrees to it, and emails everyone affected when it's done.** Holders get their old and new balance, and venue admins get the prices that changed.
- **A new Currencies page lists every currency, the venues that use it, and every exchange rate between currencies.** Each currency's bar links to it.
- **Two new help articles** explain converting tokens between currencies, and how minters agree exchange rates and mergers.

### Changed

- **Every way of assigning someone now asks you to confirm they are already assigned in the venue's reviewing system**, since assigning here emails them at once. Assigning a volunteer's offer, or a declined offer after all, now asks too.
- **Assignment emails now name the editor who made the assignment, and a reply goes to them**, not to the venue's first editor.
- **Venue settings now show one step at a time**, with tabs and Next and Previous buttons, instead of one long page. The ten steps are now seven, each opening with a sentence or two and keeping longer advice in cards you can expand.
- **Emails about compensation requests now name the submission by its manuscript ID and title.** The weekly reminder lists each one with a link to its page, instead of only a count, and that page now shows who has requested compensation and who has already been compensated.
- **Emails about assignments now say that the manuscript is in the venue's own reviewing system, and that Reciprocal Reviews only handles compensation.** They link to that system when the venue has given its address, and so does the submission's page for anyone assigned to it.
- Updated dependencies, including Svelte 5.62, the Supabase CLI 3.7 and the Vercel CLI 69.6.

### Fixed

- The form that pays for a submission lists your earlier submissions again, so you can link a resubmission to the one it revises.
- **Who wrote a submission is now private** to its authors, the venue's admins and editors, and reviewers in roles that show authors, and your own submissions appear only on your own profile, under review and past. Reviewers could previously learn who wrote a submission from the author's profile, or by asking the database directly, even at venues that hide authors (#254).

## 0.6.8 - 2026-12-12

### Added

- **Editors can now act on many submissions at once.** Tick the submissions on a venue's list, then assign people, close them, open or close them to volunteers, refund them, or delete them; you can also paste a list of manuscript IDs into the search box to find those submissions, or everything except them.
- **When you offer to review a submission, you'll be asked what topics and methods you can evaluate in it.** Editors see your answer when deciding whom to accept, and each venue can reword the question.
- **Your profile now lists the topics and methods you can evaluate**, so editors can see where your expertise lies.
- **Authors can now fix mistakes in a submission's details**, such as its manuscript ID, previous manuscript ID or title, until it is done. Its editor is emailed if the manuscript ID changes.
- **Editors can now pay someone whose work was left out when a submission was closed**, in one step from the submission's page.
- **Editors can now refund authors and remove a submission that shouldn't be here**, for example one sent in for a special issue that turned out not to charge. Each author gets back what they paid and is emailed.
- **Several people who share one job on a submission, such as two guest editors, can now split its pay.** A 5-token job shared by two pays 3 and 2, with the extra token decided by coin toss; venues turn this on for a role in its settings.

### Changed

- **"Bids" are now called "offers to review".** You volunteer to review a submission and an editor accepts or declines your offer, which is all a bid ever meant here.
- **Volunteering for a role now asks two questions**: what you can evaluate, and the most papers you'll review at a time. If you volunteered before without answering, the venue's page asks you to.
- **The form for a paper is now called "Pay for a submission"**, since the paper has already been submitted to the venue. A sole author no longer has to drag a slider to pay the full amount, and the balance check now says it only checks the authors who are paying.

### Fixed

- Authors can edit a submission's note again.
- Clicking a pay button twice, or two editors closing the same submission at the same moment, no longer pays anyone twice.
- Text other people type, such as a manuscript ID or a name, can no longer turn into a harmful link on your screen.
- Pages left open now update after a lost connection, such as when you wake a laptop, instead of staying out of date until you click something.

## 0.6.7 - 2026-12-12

### Changed

- The venue page's token count now reads "tokens in the venue's reserve", so it isn't mistaken for the reader's own balance.

## 0.6.6 - 2026-12-10

### Changed

- **Closing out a submission now asks whether each person's work was done**, and waits until every one is answered. It used to assume the work was done and pay everyone, so a hurried close could pay for a review that wasn't finished.

### Fixed

- A scholar can now gift tokens to any venue that takes their currency. The gift form listed only the venues they volunteer at, so someone assigned and paid without volunteering had nowhere to give tokens back.

## 0.6.5 - 2026-12-10

### Changed

- **Opening a venue's submissions list, or a submission from it, is much faster on slow connections.** A submission used to wait on eighteen reads in a row, and the list fetched each scholar named in it separately.
- The dots at the right of the header now animate while a page is loading, not only while a change is being saved.

### Fixed

- **Searching the submissions list now finds done submissions as well as active ones.** Before, a done submission searched for from the default Active list simply didn't appear.
- Switching the submissions list between Active and Done now says it is loading, instead of leaving the previous list's rows on screen until the new ones arrive.
- At venues with more than 1,000 assignments, the submissions list no longer leaves some assigned reviewers out of its role columns and name search.

## 0.6.4 - 2026-12-06

### Changed

- The transaction reminder setting now says it also reminds authors to approve their share of a submission charge, not only admins and minters.

## 0.6.3 - 2026-12-06

### Changed

- Updated internal tooling so automated checks and deploys run on Node 24, the version production runs on.

## 0.6.2 - 2026-12-06

### Added

- **Venues can now name a default editor, who is assigned every new submission they could edit.** This suits an editor-in-chief with an acting editor for conflicts, where every submission used to arrive unassigned because the venue had two editors.
- **Editors and admins can assign editors to many submissions at once on the submissions list.** Each submission waiting for an editor offers a choice, preset to whoever the venue would assign, and one button assigns them all.
- An editor can now declare a conflict with a submission they are editing, which hands it to the default editor or the venue's only other editor, or tells the editors it needs one.
- **Venue admins can remind a co-author to approve their share of a submission charge**, from the venue's transactions table. Only the co-author can approve it, so this was previously left to the scheduled reminder, which venues can turn off.
- **Dark mode.** The emoji at the right end of the header switches between light, dark, and following your device, and is remembered in your browser.
- **A help article, What submitting costs**, works through what tokens mean for one author, many papers, co-authors and an advisor's lab. The landing page now links it and the other articles that answer adoption questions.

### Fixed

- At a venue with two editors, a submission by one of them is now assigned to the other instead of to nobody.
- Volunteers can no longer record a conflict of interest in another volunteer's name.
- A co-author's unapproved charge now says it is waiting for them, rather than "Pending approval by editor or minter", and minters are no longer offered an Approve button that could only fail.

## 0.6.1 - 2026-12-05

### Changed

- Updated dependencies, including SvelteKit 3.5, Svelte 5.60, the Supabase CLI 3.5 and the Vercel CLI 68.6.

## 0.6.0 - 2026-11-29

### Added

- **Currency pages now show how the currency is doing.** Any signed-in scholar can see how many submissions the average active scholar could pay for, tokens moving into and out of scholars' hands each month, how balances are spread, whether scholars earn by reviewing what they spend on submitting, and each venue's reserve against what it owes.
- **Minters now set a target range for their currency, are alerted when it is off course, and get advice when minting.** Alerts flag scarcity, abundance, hoarding, scholars who can't afford a submission, and reserves that are short or running low; the mint card shows what a mint would do and suggests a size.
- Minters now get a monthly email summarising each currency they mint, which they can turn off in their notification settings.
- **Minters can now see their currency's largest holders and ask them to give tokens back (#70).** The request is an email that replies to the minter, sent at most once every 90 days per holder; nothing moves unless the holder chooses to give.
- Added a **Managing a currency** help article for minters, linked from the currency page: how to read a currency's health, set its target, and respond when it has too few or too many tokens.

### Changed

- A single mint is now limited to 20 tokens on the server as well as in the mint form.

## 0.5.33 - 2026-11-29

### Changed

- Updated dependencies, including SvelteKit 3.4.1, Vite 8.4, the Supabase CLI 3.4 and the Vercel CLI 68.
- The Monday bidding digest and calls for bids no longer go to volunteers who also hold a role at that venue that takes no bids, such as an Associate Editor who also volunteers to review. They still hear about venues where they only review.

### Fixed

- Associate Editors and others assigned to a submission who aren't venue admins now see whether each author paid, on the submission page and in the submissions list, instead of "unknown transaction" or a lock. On a submission with several authors, each payment also now appears beside the right author.

## 0.5.32 - 2026-11-22

### Added

- **The Compensation step of venue setup now has a token planner (#57).** For each submission type it shows what each role is paid, times how many of that role a paper needs, against what the type costs, with every number editable in place, and it warns when a type pays out more than it costs.

### Changed

- New venues' default submission type now costs 20 tokens instead of 10, matching the planner's suggestion that a token is worth about an hour of work.

### Fixed

- Validation messages under short fields, like a number being edited in place, are now wide enough to read, instead of wrapping a word or two per line.

## 0.5.31 - 2026-11-22

### Added

- **Editors can now add someone who was invited to a role but never replied, once that person has told them yes.** On the role's invite form, check **They already agreed** and choose them; they're added and emailed, so they can be assigned to submissions right away.

### Changed

- Updated dependencies, including SvelteKit 3.4, Svelte 5.59, the Supabase CLI 3.2 and the Vercel CLI 66.

### Fixed

- The progress tags on the submissions page now stack with space between them, instead of touching when they wrap.

## 0.5.30 - 2026-11-15

### Changed

- **Assign from a list is now called Bulk assign, and reads lines in either order, separated by tabs, commas or spaces.** A first or last name alone now matches when only one volunteer in the role has it, and you choose when several do.

## 0.5.29 - 2026-11-15

### Added

- **Admins and editors can now assign people to submissions already at the venue by pasting a list of manuscript IDs and names or emails, checking it, and confirming once.** Each person assigned gets one email saying how many submissions they now have.

## 0.5.28 - 2026-11-15

### Changed

- Updated dependencies, including SvelteKit to 3.2, the Supabase CLI to 3.1, and the Vercel CLI to 65.16.

### Fixed

- **Check payments now finds a paid submission whose manuscript ID was entered with a stray space, instead of calling it not submitted.** Manuscript IDs are now stored without leading or trailing spaces, and the two existing IDs that had them were repaired.

## 0.5.27 - 2026-11-08

### Changed

- **The submissions list now shows active submissions by default, with a switch to see done ones instead.** This replaces the venue setting that kept done submissions in the list for a number of days after they finished.
- **The venues page now lists inactive venues in their own section, each with its admins' message, instead of among the active ones.** Thanks to Drew Pickett (#42).
- **An inactive venue no longer takes new submissions, volunteers, bids, or calls for bids, and its bidding can't be reopened.** Its admins can still configure it and invite people to roles, and anyone with work still under way there can get in to finish it (#42).

### Fixed

- Two tips in venue settings, on compensation and on bid preference levels, now show their bold text and link instead of raw formatting marks.

## 0.5.26 - 2026-11-08

### Changed

- Updated dependencies, including the Supabase CLI to 3.0 and the Vercel CLI to 65.12, and updated internal tooling so the schema drift check still catches drift under the new CLI.

## 0.5.25 - 2026-11-05

### Added

- **Venue admins can now paste a list of manuscript IDs to see which have been paid for, with the name and email of each author whose charge is unpaid, and copy all of those emails at once.** IDs never submitted or only imported are flagged too, so the authors can be reached through the reviewing system.

### Fixed

- **The submissions list now shows a submission as paid only once every author's charge is approved.** Before, admins saw it as paid while a co-author's charge was still waiting for their approval.

## 0.5.24 - 2026-11-01

### Changed

- **The Suggested view of a venue's volunteers now also lists those who hold or have held one of its invite-only roles or its top role, or administer it, with a badge naming the role.** Before, an associate editor with no finished reviews was listed as having no track record.

## 0.5.23 - 2026-11-01

### Added

- **A venue's admins and the holders of its top role can now remove a volunteer from a role on the volunteers page.** The volunteer is marked inactive and emailed, and can resume volunteering later.
- **Venue admins, holders of a venue's top role, and whoever approves a role can now invite people to that role, or add them directly after confirming they agreed.** On the unmatched assignments page, they can also add someone named in an import to the role and match them in one step, and holders of the top role now see every unmatched name at the venue.
- **When someone sets a name with the same words as an unmatched name from an import, whoever could match that name is emailed.** Before, the venue only found out when the person told them.
- **Editors can now close a submission out in one step, paying the work that was done and removing the rest, without waiting for each reviewer to request compensation.** A new decision-letter email template links back to the close-out, and anyone removed is emailed.
- **Those who assign reviewers now see a Suggested view of a venue's volunteers, listing first those who have completed work there or published in venues it lists as relevant in settings.** Everyone else is one click away, and the ranking is shown to no one else.

### Changed

- Updated dependencies, including SvelteKit 3.1.1 and the Vercel CLI to 65.9, and updated internal tooling to stop a SvelteKit deprecation warning.

## 0.5.22 - 2026-10-27

### Fixed

- **The volunteers page now shows unanswered invitations as "invited" and declined ones as "declined", and lists them after active and inactive volunteers.** Before, a pending invitation read as "inactive" and a declined one as "active".

## 0.5.21 - 2026-10-24

### Changed

- Updated dependencies, including the Vercel CLI to 65 and the Supabase CLI to 2.122.
- `npm install` and `npm run check:now` now run `svelte-kit sync` first, so type checking no longer fails with "File '$app/tsconfig' not found" after a fresh install.
- **The button for taking on a submission no one is editing now reads "Serve as" followed by the venue's name for its top role, such as "Serve as Program Chair", instead of "edit this submission".** The notices and filter for those submissions use the venue's role name too, instead of "editor".

## 0.5.20 - 2026-10-18

### Added

- **Venues now have decline reasons: when declining a bid or compensation request, approvers pick one of the venue's reasons or write their own.** Every venue starts with five neutral defaults that admins can edit, reorder, or delete in settings, and a venue with none still requires a written reason (#218).

### Changed

- Updated dependencies, including SvelteKit 3.1, the Supabase CLI, and the Vercel CLI to 64.
- **Anyone who chooses reviewers now sees each scholar's email, ORCID iD, and ORCID affiliation in one consistent preview, on a submission's bids, the volunteers page, and the import pages.** Declined bids now show these too, and the volunteers page shows every volunteer's ORCID iD to anyone who can view it.
- **Each biddable role now has a fixed max bids, by default 5, and the submissions page asks volunteers to bid on what they are most qualified to evaluate.** It replaces the percent, minimum, and papers caps; roles with no limit keep none, and existing limits become 5.
- **Anyone who chooses reviewers now sees each scholar's active assignments against their papers cap before assigning them: in "+ assignee", in batch assign, and on the volunteers page, and assigning past the cap asks for confirmation that they agreed.** The counts now include submissions the viewer doesn't handle, which associate editors couldn't see before, and volunteers now see their own count with a reminder to lower their cap if invitations from the reviewing system aren't counted.
- **Every page now opens the same way: a teal bar naming where you are, the page's title, what you can do there, and anything that needs your attention.** Tools such as settings, bulk import, and matching imported names are now buttons instead of notices, and alerts like an inactive venue or a submission with no editor appear at the top only while they apply.

## 0.5.19 - 2026-10-13

### Changed

- **Compensation request emails and their weekly reminders now say why they reached you.** Each one says whether you hold the role that approves the work, or whether it fell to you as an editor or admin because no one in that role is assigned to the submission.

## 0.5.18 - 2026-10-12

### Changed

- **The note under a submission's Assign buttons now says to assign in the reviewing system first, and only after the scholar has agreed.** Each candidate's token count now reads as their current balance ("25 token balance"), since editors were taking it for what assigning would pay (#217).

### Fixed

- Updated internal backup tooling so that a container registry's rate or data limits no longer fail a scheduled backup.

## 0.5.17 - 2026-10-12

### Added

- **Admins, editors, and anyone whose role assigns others now see each volunteer's verified email on the volunteers page,** so they can reach a reviewer who hasn't bid. The roster's CSV export now includes emails only for them.

## 0.5.16 - 2026-10-12

### Fixed

- **Whoever can approve bids on a submission now sees a bidder's verified email before accepting the bid,** not only after, so they can ask the bidder about it first.

## 0.5.15 - 2026-10-11

### Added

- **A venue's editors can now bulk import submissions, not just its admins, and always see manuscript IDs in the submissions list.** The mint an import proposes still needs a minter's approval.
- **Volunteers now have a bid limit per role, by default 20% of the submissions under review and never fewer than 10 bids,** which editors can change or turn off in role settings. Every bid counts until its submission is done, so volunteers withdraw a bid to bid elsewhere, and bids already placed stay.

### Changed

- **Assigning someone who didn't bid now takes a second click confirming they agreed**, for example "Scholar agreed, assign", and so does a bulk import that names people. Approving a bid or assigning yourself still takes one click.
- **Matching an imported name to a scholar now suggests up to three volunteers whose names are within a couple of typos, and lets you search a role's volunteers by name, email, or ORCID iD,** with a profile link that opens in a new tab and full details for whoever you choose. This replaces an unsorted dropdown on the unmatched assignments page, and also helps choose between same-named people in a bulk import.
- Updated dependencies, including SvelteKit, Svelte, Vite, Playwright, and the Supabase and Vercel CLIs.
- Updated internal backup tooling so that Docker Hub's rate limits no longer cause scheduled backups to fail.

### Fixed

- **A pending bid can now be withdrawn after an editor closes bidding on its submission.** The database also now refuses bids the submissions page never offered, such as on a done submission or a second bid on the same one.
- **Venues with more than 1,000 volunteers now see all of them** on the volunteers and settings pages, when bulk importing, and when matching unmatched assignments. Before, everyone past the first thousand was silently left out.

## 0.5.14 - 2026-10-08

### Fixed

- **A compensation request is now emailed only to whoever approves that role on the submission, such as its Associate Editor,** and to its editor or the venue's admins only when no one is seated in that role. The weekly reminder follows the same rule, and the email now names who asked, their role, and the submission, and leaves out the note when there isn't one.
- **A submission's assignment table now shows the real token balance of a scholar who was assigned without volunteering.** Before, it showed 0, even right after they were paid.

## 0.5.13 - 2026-10-06

### Added

- **Whoever can approve bids on a submission now sees each assigned reviewer's verified email under their name,** so they can invite them in the venue's own reviewing system. Authors and other reviewers don't see it.
- **Wherever someone can assign reviewers, a reminder now says that assigning in Reciprocal Reviews is only for compensation** and that they also need to assign the person in the venue's reviewing system, with a short note under each Assign button saying the same. Admins can add that system's address in venue settings, and the reminder then links to it.

## 0.5.12 - 2026-10-06

### Fixed

- **Associate Editors, and anyone else who can approve or decline bids on a submission, can now check or uncheck "Open for bidding."** Before, only the submission's editor could.

## 0.5.11 - 2026-10-05

### Added

- **Editors can uncheck "Open for bidding" on a submission that's still under review,** for example when every seat has a reviewer but some haven't registered yet. Bidders who haven't bid on it then no longer see it, and the weekly bidding digest leaves it out.

### Changed

- **A new bid is now emailed only to whoever approves that role on the submission, such as its associate editor.** If no one is seated in that role yet, no one is emailed; before, the bid went to the submission's editor, or failing that the venue's admins.

### Fixed

- **Submissions that are done no longer offer bid buttons.**

## 0.5.10 - 2026-10-04

### Added

- **Editors can decline a bid, and must say why.** The explanation is emailed to the bidder with the editor's name and shown beside their bid; leaving a bid unanswered is still fine. (#195)
- **Bulk imports keep the names of people who haven't joined yet, as unmatched assignments.** Once someone joins and accepts the role, whoever approves those assignments can match them all at once from a new Unmatched assignments page.
- **Reviewers can request compensation for a submission nobody assigned them to,** such as an imported one whose editor hasn't joined. The request waits for an editor or admin to approve and pay it, or to decline it with a reason.
- **Each venue's page now says who to ask about it,** listing its admins with their email addresses, and a new help article explains who to contact for what.

### Changed

- **Replying to an email about a venue now reaches that venue's admins instead of the Reciprocal Reviews stewards,** and the email names the venue. The contact page and every email now say that the stewards help only with the platform itself, and that bugs and feature requests go to GitHub.

### Fixed

- **Reviewers can no longer approve their own bids or mark their own assignments complete.** Only someone who approves the role can.
- **In open-review venues, authors now see only who is assigned to their submission, not who bid on it.**
- **Compensation requests now reach everyone who can approve them,** including the associate editor seated on the submission, and a manuscript ID no longer matches a submission at another venue.
- **Several notifications at once now stack as one block,** without the page showing through between them.

## 0.5.9 - 2026-10-04

### Changed

- **Updated internal tooling.** SvelteKit and its Vercel adapter moved up a major release, the Vercel CLI to 62, and Vite, Vitest, the Supabase CLI, and the Node type definitions a patch or minor release; TypeScript stays on 6, because Svelte's type checker does not yet run on 7.

## 0.5.8 - 2026-10-01

### Changed

- **The status box on your profile now says what it's for:** any detail about your availability to review, with expertise described per venue in your volunteering roles. (#189)

### Fixed

- **A new bid is now emailed only to the people who can approve it.** That is whoever holds the approving role on that submission, or its editor if no one does, or the venue's admins if it has no editor; before, every bid mailed every admin and every volunteer in the venue's top role.
- **Email buttons now work when you're signed out.** They ask you to sign in and then take you where they pointed, as does every "Log in" link in the app; before, an invitation's "Accept or decline" landed on a profile with nothing to click, and a submission link said the submission didn't exist. (#191)
- **Asking to verify a contact email now shows one message, not two.** The notice that the link is on its way is where you resend it and see when you can. (#188)

## 0.5.7 - 2026-09-27

### Added

- **Volunteers now get a Monday email listing the submissions open for bidding in their roles.** Up to seven per venue, ranked by how many people each is missing and then by how well it matches the expertise they gave, and only when the list has changed; turn it off under Notifications on your profile.

### Changed

- **Every email's call to action is now a button.** Emails you can turn off also end with a link to your notification settings.

### Fixed

- **Thank-you notes and declined proposals are now emailed with wording only Reciprocal Reviews writes.** Their emails used to be composed in the browser and accepted as sent, so an author could have mailed a venue's editors any subject, text and links under the platform's name.

## 0.5.6 - 2026-09-20

### Added

- **A venue can now go by a short name.** The bar at the top of every page inside it shows that name in place of a title that would not fit — "ToK" rather than "Transactions on Knowledge" — and a venue's admins set it in settings (#176).

### Changed

- **Updated internal tooling.** Svelte, Prettier, Vitest, the Vercel CLI, and the Node type definitions all moved up a patch or minor release; TypeScript stays on 6, because Svelte's type checker does not yet run on 7.
- **Every page inside a venue now carries one bar of common links instead of a title band of its own.** Its submissions, volunteers, transactions, settings and website are one click from anywhere in the venue, where some of them used to be two or three (#176).
- **The site header is now a single row that never wraps.** The logo stands in for the old "Home" link, and only the links that genuinely do not fit collapse behind a menu, at whatever width that turns out to be — the fixed bands took nearly half a phone's screen inside a venue and now take about an eighth (#176).
- **The beta notice now sits at the bottom of the screen and can be dismissed for good.** It stays dismissed on later visits, and nothing on the page is ever hidden behind it (#176).
- **A venue's title and website are now edited in its settings**, alongside its new short name and web address, rather than in the header of the venue's own page (#176).

### Fixed

- **An editor no longer sees every submission their venue has received as a task.** A submission now appears on their list only when it is waiting on them — nobody is reviewing it yet, or every reviewer is settled and it can be marked done. A venue seats its editor on every submission it receives, so the whole catalogue used to sit in one person's list as reviews they owed.
- **Work you have requested compensation for now leaves your task list.** It is waiting on whoever approves it, and shows up on their list instead.
- **A task now says which role it is.** Every row read "Review", whatever the venue called the role or whether it involved reviewing at all; each now carries the venue's own name for it.
- **The examples shown in empty fields no longer assume who you are or where you publish.** A contact address suggested `you@university.edu`, and the venue settings fields suggested two real journals; they now show a neutral address and an invented venue (#180).
- **The email announcing a bulk import no longer tells you that you are the venue's only editor.** It said that to everyone it seated, whatever role the file named them in, and it counted seats rather than papers — so one submission that seated you twice was announced as two (#181).
- **The bar at the top of every page inside a venue now reads as one centred row.** The venue's name hung a few pixels below the links beside it, every word in the row sat above the middle of the band, and a long name made the whole bar taller on a phone.

## 0.5.5 - 2026-09-13

### Added

- **Your profile now has 22 notification settings rather than one.** Grouped by tokens, reviewing, venues you help run, and proposals and thanks, with the noisier ones off until you ask for them.
- **RR now emails you when things happen that you would otherwise have to go looking for.** Tokens arriving, a submission of yours finishing review, a role, venue administration, or minting authority granted or taken away, a bid or a conflict on a paper you edit, and an invitation you sent being answered.
- **A venue's editors can now ask a role's volunteers to bid, in their own words.** The form sits on any biddable role's card, says how many people will receive the message before it goes, and sets replies to come back to whoever sent it.
- **A role can now choose who its volunteers are listed to:** everyone, only people who have completed work at the venue, or only the people who staff the role. Every role starts at everyone, as before, and the number of volunteers stays public whichever you pick — as do invite-only roles and the venue's editor role, which are listed either way.
- **Scholar profiles now show a slice of their ORCID record**: current affiliation, keywords, recent publications, and education. Editors picking reviewers no longer have to open orcid.org to find out who someone is.
- **The volunteers roster and the assignment table now carry that context too.** Each half of an expertise cell is marked by whose claim it is — the Reciprocal Reviews logo on what a volunteer told your venue, the ORCID iD mark on what their public record says — and ORCID keywords export as their own CSV column.
- **Stewards can populate ORCID profiles from the About page.** It works through the oldest records a batch at a time and says how many it took, so you can press it again until none are left.
- **The About page now shows how the ORCID mirror is doing** — how many profiles have been read, how many never have, and how many are failing — and says so when ORCID has been limiting how fast we may read.

### Changed

- **Reminders can now be turned off, and show up in your data download.** They previously bypassed the mail record entirely, so they could not be silenced and did not appear in it.
- **Checkboxes now say one thing.** Their labels used to rewrite themselves when you checked them. Now each one names the setting it turns on and holds still.
- **The venue proposal form's payment checkbox now matches venue settings.** It reads **Token-based venue** and starts checked, where before it read payment-free and started unchecked, pointing the same setting opposite ways in the two places.
- **A bulk import row that is already in the venue now names and links the manuscript it matched.** The notice said only that something here had that ID, which left an ID two different papers share looking exactly like a queue re-exported with last month's rows still in it.
- **Confirmations for an action that emails many people are now one message rather than one each.** Asking three hundred volunteers to bid would have filled the page with three hundred separate confirmations, each needing its own dismissal; now one names somebody and counts the rest.
- Reciprocal Reviews can now read ORCID with an API token where one is configured, raising how much it may read each day. Without one it reads exactly as before.
- **Assigning someone now shows you who you just named, before you commit.** The field took an email or ORCID iD silently and only reported a bad one after you pressed the button.
- Updated internal tooling for stability.

### Fixed

- **Approving a transaction, sharing a thank-you note, and declining a venue proposal now write to the people affected.** Each of those had a counterpart that did — declining a transaction, declining a note, approving a proposal — so the quiet half of each pair had gone unnoticed.
- **Changing your contact email now tells the address it replaced**, which otherwise just went quiet.
- **Being assigned to a submission now emails you whichever way it happened.** Assignment through the multi-assign flow and the submission page's assignee control sent nothing, while approving an assignment always had.
- **A submission is no longer visible to everyone who holds a role approving work on it.** Holding a venue's associate editor role showed you any submission that had a reviewer on it — and those reviewers' names, even at a venue that anonymizes assignments — whether or not the paper was yours to handle. Approving now means approving _that_ submission: its assignees, its editor, the approvers seated on it, and the venue's admins.
- **Approving, unassigning, and seating people on a submission now requires handling that submission.** Anyone holding a role that approves another role could act on any paper at the venue, though the buttons for it were never shown to them.
- **The "submissions visible to you" count now matches the list it links to.** It counted submissions the list then hid — ones you had declared a conflict on, and done ones past the venue's visibility window.
- **Approving or declining a transaction now settles the row it was decided on.** The new status and the decline reason appear without a reload and the Approve and Decline buttons leave with the decision; before, the row went on showing the transaction as proposed, with both buttons still sitting there to press again.
- **A confirmation no longer commits twice.** Both the confirm and its cancel are now inactive while the action is in flight, so the least reversible actions in the platform — approving a transaction, deleting a role — happen exactly once per confirmation.
- **A confirmation's warning is no longer cut off.** A long one now wraps instead of running past the edge of the page, which had been hiding the end of the sentence saying what cannot be undone.
- **An email that replies to a person no longer offers Reply All when it copies nobody.** The footer promised a group that did not exist on any message with a single recipient.
- **Confirmations no longer appear in the colour used for failures.** Every success banner shared a rule with the beta notice and arrived in the same plum as an error, so a completed action and a refused one looked alike.
- **A failed compensation request no longer reports success and clears the form.** It announced the request as sent whatever happened and emptied all three fields with it, so a mistyped manuscript ID had to be retyped from scratch; a successful one also said so twice, once generically and once naming who was emailed.
- **The compensation request form is now translatable.** Its two field labels and its confirmation were written in English inside the page, so they were the one part of a venue that could never be shown in another language.
- **A scholar whose ORCID record lists the same thing twice can use their profile page again.** An identifier or paper entered twice left the whole page drawn but dead — every button on it, including Accept on a role invitation, depressed and did nothing — and anything a record holds twice is now shown once.
- **A page that fails to load now says so.** It previously stayed on screen looking complete while none of its buttons worked.
- **Buttons on a freshly opened page now work as soon as it appears, instead of a few seconds later.** The page looked ready while it silently re-read everything the server had already loaded, so a click in that window — such as accepting a role invitation — did nothing; while the last of that is loading, the cursor now says wait.

## 0.5.4 - 2026-09-05

### Added

- **The submission importer now reads exports from any reviewing system.** Upload a CSV with whatever column names it arrived with and match them to fields on screen, rather than renaming columns by hand first.
- **A bulk import can now name each submission's editors.** Your file's editor columns are matched to the venue's roles, so an export naming an editor in chief and a handling editor separately seats both. A name matching nobody leaves that submission unseated rather than stopping the import; one matching several people waits for you to choose.
- **The file's own submission-type names are matched too**, each listed with how many rows carry it, so the type an import gives its submissions is chosen rather than silently defaulted.
- **Invite people to a role from the venue page**, not only from the roles step of venue settings. The form sits on the role's own card in both places.
- **The invite field now finds people by name, and several at once.** Type or paste any mix of email addresses, ORCID iDs, and names, separated by commas; everyone each entry matches is offered below the field, and clicking one moves them to the list to be invited and clears the entry that found them. Nothing goes out until you press **Invite**, and only the people on that list are sent to. Someone who already has a record for the role isn't offered, and an entry matching nobody is named without holding up the rest — previously one mistyped address refused the whole batch.
- **A venue's volunteers can now be narrowed by expertise.** The keywords volunteers have listed appear above the list, most claimed first with a count each, and picking several shows everyone who claims any of them.
- **Each role now says how many volunteers it is showing**, in parentheses after its name, so a filtered list reports its own size.
- **A pending email verification now stays on your profile until you finish it**, naming the address waiting, when its link stops working, and a **Send it again** button. The expired-link page offers the same button, so a lapsed link no longer sends you back to retype an address you already typed (#164).
- **You're now told when a verification email never went out**, rather than being left waiting on a message that was never sent (#164).

### Changed

- **Verification links now last 24 hours instead of 15 minutes.** The old window was measured from the moment we sent, so slow mail delivery could use most of it up before the message arrived (#164).

### Fixed

- **A line break inside a title or status column no longer breaks an import.** Every row after it shifted into the wrong columns, which made a file exported straight from a reviewing platform unusable.
- **Reading a CSV now says what it read** and scrolls to it. Nothing acknowledged the file at all, and the rows appeared below the fold behind a control that had gone back to reading "no file chosen".
- **A CSV can now actually be pasted.** The paste box was a single-line field, so a multi-line CSV collapsed onto one line and arrived as a header with no rows.
- **The submissions list no longer says imported submissions were paid for.** Nothing was ever charged for them, and the tokens meant to fund their reviewing are still an unapproved mint, so they now read **free**. The same wrong badge appeared on every submission at a payment-free venue, which no longer shows a payment column at all.
- **An imported submission's expertise can now be edited by its editor.** Imported submissions have no authors and only an author could edit it, so the field reviewers read when deciding what to bid on could be filled in by nobody.
- **Inviting someone to a role no longer reports it twice.** "Invitations sent!" appeared alongside "… was emailed …" for each person; the second says the same thing and names who was told, so the generic one now only appears when nobody could be emailed.
- **Typing a complete email address into a scholar field no longer reports "No matches."** The address was searched for as though it were a name, so a person the field could resolve perfectly well was announced as unfindable.
- **A submission nobody has said what expertise it needs now says so.** The column was simply blank, which read as a page that had failed to load rather than a question the submission had left unanswered.
- **A withheld author list now carries a lock** instead of an anonymous "•••", which the same list also used for "couldn't load" and "sign in to see". The submission page marks a withheld author the same way.
- **The manuscript ID is now withheld from a scholar who is only bidding.** It is the key the paper is filed under in the venue's own reviewing system, so it led back to the author list the venue was hiding — including by typing a guess into the search box and watching whether the row survived. Editors and role approvers still see it; it is how they find a submission in the system it came from.
- **Venue settings no longer promises bidders a "yes/no" bid** when no preference levels are defined. They get a single **Bid** button, with **Unbid** to take it back, which is what the copy now says.
- **The anonymity and assignment guidance now names the setup steps it points at** rather than numbering them. Two of the three numbers were wrong, and the preference-levels step's number changes depending on whether any role takes bids.
- **Volunteers are now listed in an order.** Within each role, those still volunteering come first, then everyone alphabetically by family name; previously the rows arrived in whatever order the database returned them.
- **The volunteers table no longer scrolls its last column off screen.** A volunteer who wrote their expertise as one long phrase set an unbreakable minimum width for the whole table, pushing **Papers cap** out of view on an ordinary laptop.
- **A volunteer's expertise keywords no longer begin with a stray space**, and the heading above each role now spans the whole table rather than three of its four columns.
- **Export to CSV now sits below the volunteers list** rather than above it.
- **The importer now catches a duplicate manuscript ID at a venue of any size.** It only ever compared against the first thousand submissions a venue had, so at a larger venue a manuscript already on the platform imported again unnoticed until the database refused the whole batch.
- **A refused import now says a manuscript ID is already in the venue**, and that nothing was imported, rather than only "Unable to import submissions".
- **The import form is now emptied once its submissions are created.** It kept the batch it had just sent on screen, and then marked every row a duplicate of the submission it had itself just made. Submitting twice while the first import is still going is also refused now.
- **An import no longer refuses a whole file because some of its manuscripts are already in the venue.** Those rows are marked and skipped, everything else imports, and the proposed mint is sized to only what was written.
- **Erasing an account now removes its verification emails too.** An address you had typed but never confirmed, and the link sent to it, were both left behind in the mail log (#27).

## 0.5.3 - 2026-08-31

### Fixed

- **Pages now load faster**, the home page most of all. Arriving at the home page while already signed in briefly shows **Log in** in the header before your profile and token balance appear.

## 0.5.2 - 2026-08-30

### Fixed

- **A venue's ledger now accounts for the tokens its welcome grants create.** When a newcomer's welcome grant was larger than the venue's reserve, the platform minted the difference and passed it straight on without recording where it came from, so the venue's transaction history quietly stopped adding up to its balance. Minting is now recorded as its own entry crediting the reserve, and the venues already affected have had the missing entries added.

## 0.5.1 - 2026-08-28

### Added

- **Volunteering now reaches somebody.** When a scholar volunteers for one of a venue's open roles, everyone in the venue's top role is emailed on one shared thread, with **Reply going to the new volunteer** so answering it is the welcome. Previously nothing happened at all: the venue found out when someone opened its volunteers list, and the newcomer heard nothing back.
- **A setting for notices you'd rather not get.** A scholar's profile now lists the emails that are courtesies rather than consequences, each with a switch. Anything consequential — a charge awaiting approval, a declined transaction, an assignment — is always sent.
- Scholar profiles now show the scholar's **ORCID iD**, linked to their ORCID record, so a visitor can confirm who they're looking at and follow through to the publications and affiliations Reciprocal Reviews doesn't reproduce itself.
- **A new submission now reaches an editor.** A venue with one editor has them assigned on arrival; a venue with several tells all of them a submission is waiting, and the ones nobody is editing are flagged on the submissions list with a filter, a one-click claim button, and a reminder that chases them. Previously nothing was assigned and nobody was told, so a submission could sit unnoticed indefinitely.
- **Venues now have a readable web address.** A venue picks one during setup — `reciprocal.reviews/venue/acm-chi` — and every link to it, in the app and in email, uses that instead of a 36-character identifier. Changing an address releases the old one immediately, so links that used it stop working, and the button says so before you commit.

### Changed

- A venue can now be **approved before its community has found a minter**: approval takes whichever listed editors and minters already have accounts, and if no proposed minter has one, the approving steward holds the currency until the venue names someone. Previously a single unrecognized email address meant the venue couldn't be created at all.
- **A venue's admin can now also mint its currency**, and a venue whose admin does says so on its page to every visitor who is neither, inviting them to take the minting role over. Forbidding the arrangement blocked venues from going live, asked more of a small community than it could staff, and treated the people running a venue as suspects; approving a payment into a venue you run is still refused, since that moves tokens somebody else already holds.
- The venue proposal form now says which listed email addresses don't yet belong to a Reciprocal Reviews account, and a steward sees the same before approving. Neither blocks anything: listed editors are emailed an invitation when the proposal is filed, and are added to the venue when they sign up.
- The button for deleting a proposal now says **Delete** instead of showing only an ✖, and **Approve** carries a matching checkmark.
- **Token balances are now private.** A scholar sees their own; a venue's editors and its currency's minters see the balances of scholars reviewing there, so paid work can go to whoever is most undercompensated; nobody else — including a submission's authors and the reviewers bidding alongside you — sees them at all. Previously any signed-in scholar could read who held how much of what, across every venue on the platform. (#109)
- The new submission form now says which co-authors cannot cover their share of the charge, rather than how many tokens short they are.

### Fixed

- **Erasing an account now removes the address from mail about other people.** Erasure only looked at who a message was addressed to or sent by, so an erased scholar's address could survive as a copied recipient or reply address on a notice about someone else. Your data download likewise now includes mail you were copied on.
- **A volunteer record can no longer be deleted or moved to another venue.** Both were ways to be welcomed by the same venue twice, since the one-time welcome grant is decided by whether you have volunteered there before. Nothing in Reciprocal Reviews offered either action, but the database allowed them to anyone calling the API directly.
- **Joining a second venue now grants that venue's welcome tokens.** A venue's welcome amount is its own standing policy, in its own currency, but the grant was only ever made on the very first role a scholar took anywhere on the platform — so anyone who had already volunteered somewhere received nothing everywhere they went afterward, with nothing on screen to say a welcome had been skipped. Each venue now welcomes a newcomer once, on their first role there.
- Proposing a venue now reliably takes you to the new proposal. The proposal was being created, but the page could silently fail to move you to it and leave the Propose button stuck, with nothing on screen or in the console to say why — a refresh was the only way out.
- An email address listed twice on a proposal is now recorded once, so someone named twice is no longer emailed the same invitation twice.
- **Every role a venue created was silently a top-priority role.** The top role's holders act as the venue's editors — able to approve any assignment, edit a submission's author list, and mark it done — and new roles landed there by default, handing out that authority until an admin used the reorder arrows. New roles are now added at the bottom, venues with tied roles have been renumbered, and the note explaining the top role no longer appears on several roles at once.
- Saving an editable field no longer flashes the old value: the field shows what you typed the moment you save, the button shows that a save is in flight, and it reopens with your text intact if the save fails. Previously it reverted while the save was in progress and switched back a second later, which on a slow connection read as the edit having been lost.
- Validation warnings no longer linger on a field that has been cleared. Fields now stay quiet until you type in them and go quiet again when something clears them — previously a field that emptied after you submitted kept the "must not be empty" warning it earned while you were filling it in.
- **Closed a hole that let anyone mint or move tokens without signing in.** Several database routines that rely on their callers to have already checked permissions were reachable directly through the public API, so a venue's reserve could be emptied and new tokens created from nothing.
- A venue's transactions page no longer shows a loading error when the venue's reserve is empty.
- **An account whose profile was never created now repairs itself.** Signing in for the first time could leave you with an account but no profile, which every page read as not being signed in at all — your own profile reported that it couldn't load, and nothing you could do fixed it — so the missing profile is now created on your next visit.
- **A link to a scholar who doesn't exist now says so.** A mistyped or outdated profile address previously reported that the profile couldn't be loaded, which was indistinguishable from the site being broken.
- **An editor can now add a submission on behalf of scholars.** Filling the new submission form in with someone else's ORCID used to replace the whole submit path with "Only authors of a submission can create a submission," so the only way to record someone else's paper was to list yourself as one of its authors; an editor now starts with an empty author row instead of their own name ([#153](https://github.com/reciprocalreviews/reciprocalapp/issues/153)).

## 0.5.0 - 2026-08-28

### Added

- **Reciprocal Reviews is in public beta.** Every part of the platform is now reachable: you can browse venues, sign in, propose a journal or conference, volunteer to review, and manage a venue. Until now production redirected everything except the landing, about, and updates pages back to the home page.
- Reciprocal Reviews has a **logo** — two arrows chasing each other around a circle — and a [brand page](/brand) listing the mark, the colors, and the typefaces, with the files available to download. It's linked from the footer.
- Link previews now show a proper card with the logo and tagline when a Reciprocal Reviews page is shared, and the browser tab shows the logo rather than a generic icon. Search engines get a `robots.txt` and a sitemap that lists the public pages, the help articles, and every active venue.
- Reciprocal Reviews now has a **help section** and a **contact page**, both linked from the footer. Help answers the questions we're asked most often; contact names the stewards who read your message and gives you one address that reaches all of them.
- Editors can now assign one scholar across several submissions from the submissions list — pick the role and person once, then assign per submission — instead of opening each submission in turn.
- Reciprocal Reviews now follows up on work that stalls: co-authors are emailed when a submission charge awaits their payment, approvers are reminded when a reviewer has requested compensation, and editors are reminded when a submission has all its reviewing paid and is ready to be marked done. Each follows the venue's existing reminder frequency, and pending compensation now also appears in your task list.
- Your **token balance** now appears in the header while you're signed in, counting up or down when it changes, so earning or spending tokens is visible where it happens rather than only on your profile.
- You can now find a co-author by **name** on the new submission form, instead of needing their ORCID to hand. The top three matches appear beside the field; picking one fills in their ORCID.
- Stewards can now **appoint and remove other stewards** from the About page, where the steward list already lived; previously stewardship could only be granted by editing the database directly. A steward can't remove themselves — stepping down is something another steward does for you — and the last steward can't be removed at all.

### Changed

- The landing page leads with **"Make peer review count."** in the flow of the page rather than pinned to the header, and shows what a submission cost looks like — a token chip right in the sentence — instead of only describing one. The newsletter is now linked from the volunteer community note.
- Updated internal tooling for stability.
- You can now **reply to any email** Reciprocal Reviews sends you and reach a person. Replies previously went to an unmonitored address and were lost.
- Notifications to the stewards, such as new venue proposals and alerts about the platform's own health, now arrive in a shared inbox they can work through together. They previously went out as separate copies to each steward, with no way to see whether anyone had picked a request up.
- The new submission form now lists you as the first author, so it's clear you're included and where to set your own payment.
- Email links now lead back to the site that sent them, so test and staging deployments no longer send people to the live site.
- The volunteer confirmation now says how many welcome tokens you actually received, and says nothing about tokens when none were granted. It previously promised tokens "once the minter approves them", which stopped being true when welcome tokens started arriving immediately; accepting a role invitation now confirms as well.
- Welcome tokens now arrive the moment you volunteer, instead of waiting for a currency minter to approve them — the wait previously fell on newcomers volunteering in order to afford their own submission.
- Reviewer bids and candidate assignees are now listed with the **lowest token balance first**, surfacing the scholars most in need of paid reviewing work.
- Approving a transaction now asks for confirmation, since it moves tokens permanently and cannot be undone. Removing a minter, a compensation rate, a preference level, or an assignment now confirm too, and the warnings for deleting a role or submission type now say what else will be deleted.
- Paying for a submission now explains that every author listed must have a Reciprocal Reviews account, and links to volunteering when an author is short of tokens.
- Finding a scholar by **name** now works everywhere you name one, not just on the new submission form: adding a venue admin, adding a currency minter, and inviting someone to a role all offer matches as you type, instead of requiring an exact ORCID iD or email address.

### Fixed

- Text that a venue or a proposal supplies — a venue description, a proposal title — can no longer inject markup into the page it appears on. Values substituted into a sentence are now escaped by default, and only markup the platform generated itself is exempt.
- Token amounts no longer break across lines between the number and the word "tokens". A chip like ★ 10 tokens now stays whole wherever it appears, including in transaction tables and on scholar pages.
- The alert that warns stewards the token ledger may be corrupt is now always delivered. It previously went only to stewards who had verified a contact email address, so the warning that something had gone seriously wrong could reach nobody at all.
- Only a listed author, or an admin of the venue, can create a submission. Any signed-in scholar could previously create one at any venue and leave payment demands against people who had never heard of it.
- Gifting tokens to a venue now requires the same acknowledgement as gifting to a scholar; that confirmation was skipped for venues.
- Venues, currencies, and submissions can no longer be deleted through the API. Nothing in the app offered this, but the permission existed — and deleting a venue would have taken its roles, volunteers, assignments, and compensation rates with it.
- Emails telling you a transaction was declined now carry a working link. The link was arriving mangled and unclickable.
- Listing the same author twice on a submission is now flagged on that author's own row, rather than only in a message at the bottom of the form. Two spellings of the same ORCID that differ only in capitalization are also caught, as the database always did.
- The About page now says so when there are no stewards, instead of showing an empty space between "Current stewards are:" and the invitation to become one. The message when the list fails to load is now marked as an error.
- Erasing an account now also removes any stewardship it held. An erased steward previously stayed on the public steward list as "anonymous" and kept the permissions that go with it.
- Scholar name searches now return the same people in the same order each time, and the steward list is ordered by name too. Results were previously in whatever order the database happened to return, which shifted whenever anyone's profile was edited — so searching the same name twice could offer different scholars.
- Each name-search result now identifies the scholar to screen readers. Every match previously announced the same generic label, making a column of them impossible to tell apart.
- Adding a venue admin now reports validation problems in the page's language, rather than in hardcoded English.

## 0.4.7 - 2026-08-16

### Changed

- Updated internal tooling for stability.
- Submission charges are now checked by the database as well as the form: the amounts must add up to the submission type's cost, and the same author can't be listed twice. Previously these rules held only for people submitting through the form.

### Fixed

- Bulk CSV imports now warn when a row's columns don't line up with the header. An unquoted comma in a title used to shift every column and silently drop the last field, so an import could land with the wrong manuscript IDs and still look successful.
- The balance check when paying for a submission now counts only the venue's own currency. It previously counted tokens from every venue, so the check could pass and the payment then be refused.
- Reviewer bids now sort predictably in venues that haven't set up preference levels; their order was previously arbitrary.
- The submissions list now breaks ties correctly when several submissions share a date.
- Exporting volunteers as CSV no longer truncates the file at the first #, so an expertise like "C#" no longer cuts the download short.
- Number, web address, and email fields now reject malformed input instead of accepting text that merely contains a number or a link. A venue's welcome amount could previously be set to a value that failed to save.
- Links in emails that end a sentence no longer include the trailing punctuation in the link, and escaped text no longer reappears as markup in the plain-text version.

## 0.4.6 - 2026-08-08

### Changed

- Updated internal tooling for stability.

### Added

- Scholars can now **download everything** Reciprocal Reviews holds about them, and **erase their account**. Erasing permanently removes your name, email address, and ORCID iD; your reviewing and payment records remain without your name attached, because they are part of other scholars' histories too, and the tokens you earned stay valid currency for the venues that issued them. (#13)

### Fixed

- Token ownership can now only change through a **recorded transaction**. Previously a scholar could transfer their own tokens directly with no record of the transfer, or relabel a token into a currency no one had granted them.
- Transactions are now permanent for everyone: they can no longer be deleted by currency minters, and a transaction's identity and timestamp are set by the platform rather than by whoever proposed it.
- If the platform ever suffers a serious failure, it can now recover to within about an hour of it rather than losing up to a day of work.
- The internal record of who changed what is now genuinely permanent: the audit tables could previously be modified by the platform's own service credentials, and can no longer be. Automated checks now verify that the platform's description of its own database matches the real thing, so a stale description can't quietly mislead a recovery.

## 0.4.5 - 2026-07-19

### Added

- ORCID authentication as the sole means of login (#19, #27).

### Changed

- Updated internal tooling for stability.

## 0.4.4 - 2026-06-28

### Added

- Authors can now send a short note of **thanks** to the reviewers of a completed submission; by default an editor reviews the note before it's shared, and reviewers stay anonymous to the author. (#22)

### Changed

- Gave all platform emails a consistent branded look — both sign-in/authentication emails and notification emails — and routed authentication email through the same provider (#56).
- Improved onboarding guidance (#65).
- Updated internal tooling for stability.

## 0.4.3 - 2026-06-14

### Changed

- Updated internal tooling for stability.
- Made the pay prompt on the venue page much more prominent, since it is the central functionality of the platform.
- Clarified on venue proposal that editors will be emailed (#138).
- Extracted all Supabase reads from page load functions to CRUD interface for better encapsulation (#137).

## 0.4.2 - 2026-06-07

### Added

- Beta mode (#135).
- Payment-free mode, to support volunteer tracking value proposition (#123).
- Migrated non-atomic CRUD operations to RPCs for data integrity guarantees (#136).

### Changed

- Updated internal tooling for stability.
- Reduced end-to-end test and deploy time to ~5 minutes, while also increasing reliability.
- Added end-to-end tests for scholar profile updates and gifting (#116).

## 0.4.1 - 2026-05-31

### Added

- Submissions can now be **explicitly linked to a prior submission** to represent revise-and-resubmit chains: authors pick one of their earlier submissions to the same venue from a dropdown, which fills and locks the external manuscript ID field and **auto-selects the matching revision submission type**. The free-text ID stays available for predecessors that aren't on the platform, and bulk imports best-effort resolve their external `previousid` to an on-platform link. (#124)

### Changed

- **Submission cost is now set per submission type** instead of venue-wide, since each type is a different amount of work; admins edit each type's cost in the submission types table on the venue dashboard, and the venue-wide setting is gone. Because a resubmission is its own revision type, it simply carries its own cost. (#124)

- Tightened access control across the database: a submission's assigned reviewers are now visible only to the assignee, the role's approver chain, and venue admins — plus the submission's authors when a venue runs **open (non-anonymous) review** — and a declared conflict always hides that submission's assignments. Currency **minters can now only mint tokens, not move existing ones** (reserve payouts are made by editors), and token balances, compensation amounts, and bid-preference levels are no longer visible to signed-out visitors.

- Added a full-coverage test suite of all table's RLS rules (#79).

- Updated internal tooling for stability.

### Fixed

- Completed submissions and recorded transactions are now genuinely immutable: a submission's `status`/`completed_at` and a transaction's identity fields can no longer be edited directly through the API (a previous column-permission lock was silently ineffective). (#79)

## 0.4.0 - 2026-05-24

### Added

- Invited scholars can now **accept** or **decline** an invitation directly from the role card or their task list, with both actions requiring a confirm. Pending invitations also surface in the scholar's task list and the relevant role card auto-expands on the venue page. (#128)
- The submissions filter on a venue's submissions page now matches **author** and **assigned reviewer** names in addition to title and external ID, respecting reviewer- and author-anonymity flags. The list also shows authors in a new column (where visible to the viewer) and highlights cells whose content matches the filter. (#125)
- The proposer of a transaction is now emailed when a minter or editor **declines** it, with the decliner's name (and contact link), the reason, and a link back to follow up. The transactions page also shows the decliner and reason inline on declined rows, and the original purpose is preserved alongside the new audit columns. (#114)
- The submission detail page now shows each candidate scholar's **active assignment count against their stated paper-count cap** in a new "Assignments / Limit" column (with cross-venue load shown as a secondary indicator), and approving an assignment that would push the scholar over their cap now requires a second click to confirm. (#126)
- Venue editors can now copy ready-to-paste **email-template snippets** for author submission payment, assignment acknowledgement, and compensation requests from the venue's settings page, with the manuscript-ID variable rendered in the syntax of the chosen reviewing platform (HotCRP, EasyChair, ScholarOne, Editorial Manager, OJS, OpenReview, PCS, or plain text). The deep-link URLs in those snippets pre-fill the manuscript ID on the destination page so recipients land in the right form, ready to submit. (#113)

### Changed

- Renamed the "Cancel" action on proposed transactions to **Decline** throughout the UI (button labels, status badge, error messages), to better match its meaning as an active, accountable decision. (#114)
- Reworked the venue settings page as a **numbered setup workflow**: a "Decide policies" primer at the top lists the community decisions to make first, then each section is a numbered step, with Activate always last. Sections renumber automatically when one is hidden (Bid preference levels disappears if no role allows bidding), and per-role cards start collapsed so the page stays scannable.
- Updated internal tooling for stability.

### Fixed

- Fixed an issue where scholars who accepted an invitation to a role kept their volunteer status as "invited" instead of advancing to "accepted," so editors filtering for confirmed volunteers wouldn't see them. (#127)

## 0.3.15 - 2026-05-17

### Added

- A submission can now be marked **done**, finalizing review and compensating its editor(s) in one action.
- Submissions list now shows a per-submission **Progress** column (in review / done). Done submissions sort to the bottom of the list regardless of other sort order, and are hidden from the list after a venue-configurable window.
- New venue setting: how long do fininshed submissions remain visible? They remain accessible by direct link.
- Made subheaders linkable.
- Wrote and wired up terms of service and privacy. Thanks to Andrew Petersen for the writing and research! (#13)
- Added customizable reminder frequency for minting and transaction reminders.
- Added preference levels to bidding (#122).
- Added paper count limits to assignments (#129).

### Changed

- Improved form design.
- Updated RLS policies and front end to prevent "self-dealing": scholars who enrich themselves with tokens, without oversight.
- Updated internal tooling for stability.

## 0.3.14 - 2026-05-10

### Added

- End-to-end tests for venue administration (#121), currency minting and transaction approval (#120), role configuration and volunteering (#118), submission and assignments (#119), and venue proposal (#117).

### Changed

- Volunteers in an approving role can now approve and compensate other volunteers' work directly. Rather than an Associate Editor marking a review approved and then a minter approving the resulting transaction, the Associate Editor approves the transfer from the venue themselves — a transaction is still generated for transparency and auditing.
- Updated DESIGN.md to be alignment with the current design and technical debt. Also updated CLAUDE.md to maintain DEISGN.md and ARCHITECTURE.md in response to changes in implementation.
- Updated ARCHITECTURE.md to be a more complete onboarding document for new contributors.
- Gated Vercel deployments behind verifications and Supabase migrations in GitHub Actions workflows for dev and prod.
- Cached Supabase Docker for Playwright speed in CI.
- Updated internal tooling for stability.
- Only generate updates in CI.

### Fixed

- Locale validation now works instead of silently failing.
- Request compensation emails now go to the correct recipients.

## 0.3.13 - 2026-05-03

### Added

- Added ability for admins to bulk import submissions without payment, to support pre-launch configuration (#97).
- Added feedback when emails are sent, so scholars know the effect of their actions.
- Added creation date to submissions table and made it sortable.

### Changed

- Updated internal tooling for stability.
- We encourage and account for non-paying authors to be listed (#98).
- Expanded submission visibility in RLS rule to role approvers.
- Improved rendering of emojis in scholar links.
- Improved layout of the reviewer table on the submissions page.
- Improved volunteer status labeling in submission page.

### Fixed

- Don't show bid buttons if a scholar already has the role (#99).
- Hardened `SubmissionLink` to missing submissions to avoid page crashes.
- Consistent visibility of bids on submissions list and submission page.
- Improved logic for "bidding closed" note on submissions page.
- Bid counts now exclude approved bids.

## 0.3.12 - 2026-04-26

### Added

- End-to-end test for new multi-author submissions.
- End-to-end test for volunteering for a reviewing role.
- Included unapproved transactions in scholar task list.

### Changed

- Updated visual design of dashboard to improve navigation and accessibility (#84).
- Removed edge functions from Playwright tests for speed and less flakiness, as we do not have end-to-end tests for that functionality.
- Added caching to Playwright tests for speed.
- Added a minimal CLAUDE.md to specifiy architecture and stack for Claude Code use.
- Approve new submission transaction for submitting author immediately.
- Added another author with tokens in the seed.sql file for testing.

### Fixed

- Fixed text below volunteer header (#90).
- Fixed re-ordering of roles in venue settings (#91).
- Fixed error in inactive venue localization string rendering (#92).
- Corrected spacing below inactive feedback, before page content.
- Fixed issue where transaction approval always mint tokens, instead of only doing so for venue sources.
- Fixed bug preventing author submitting on behalf of co-authors.
- Reset check balances button when payments change on new submission form.

## 0.3.11 - 2026-04-19

### Added

- The new submission page now looks up scholars by ORCID ID, to help authors verify they have the right ORCID.

### Changed

- Updated internal tooling for stability.
- Removed some unused locale strings.
- Improved the visual design of all components for consistency and usability.
- Fully localized the new submission page.
- Lowercased English labels for consistency.
- Fixed invalid HTML caused by markdown wrapped in paragraphs.
- Moved the header and details into the nav bar, to persist while scrolling.
- Redirect to a submission's page after creating a submission.

### Fixed

- Prevented non-authors from attempting to create a submission.
- Fixed submission type on the submission page.
- Submit forms on enter.

## 0.3.10 - 2026-04-05

### Added

- Added gentle reminders to new volunteers to update their name and status.

### Fixed

- Fixed a problem where new volunteer tokens were not minting or transferring correctly to the volunteer.

### Changed

- Updated internal tooling for stability.
- Updated SvelteKit auth approach with Supabase to avoid session security vulnerabilities (#71).
- Removed redundant breadcrumbs to venues and home page.
- Improved styling of feedback.
- Improved font sizes.
- Organized locale files for future translation.
- Made volunteers visible without login.
- Improved visibility and explanation of role volunteering.

## 0.3.9 - 2026-03-29

### Changed

- Updated internal tooling for stability.
- Localized card toggle, tokens component, all paragraph text, and other lingering fallback and default text. Localization should be complete.

## 0.3.8 - 2026-03-22

### Changed

- Updated internal tooling for stability.
- Localized all buttons, text fields, notes, cards, sliders, drop downs, tables, and page headers.

## 0.3.7 - 2026-03-15

### Added

- Implemented localization support and extracted many strings to a default English locale().

### Changed

- Updated internal tooling for stability and speed.
- Improved page header styling and spacing.
- Merged breadcrumbs in page header.
- Improved setup instructions.
- Allow some sliders to not fire immediately, especially if they hit the database.

## 0.3.6 - 2026-03-08

### Added

- Added an updates page to mirror changelog content (#81).
- We now record transactions when tokens are minted on a currency, for transparency.
- Added basic coverage of end-to-end tests for all routes and authentication states (#49).

### Fixed

- Corrected permissions on several table security settings.

## 0.3.5 - 2026-03-01

### Added

- Added pagination to transaction pages for scalability (#72).
- Added emoji icons to page headers for consistency and distinguishability.
- Styled debits in transaction for visibility.
- More tests of the authenticated scholar profile.

### Fixed

- Corrected volunteer count on venue page.

### Changed

- More consistent rendering and phrasing of transactions.
- Better page and header padding.
- Improved header styles.
- Fixed venue link.
- Updated minor versions of Svelte and Supabase.

## 0.3.4 - 2026-02-22

### Added

- Added a submission type and compensation rate by submission type to allow for compensation rates to vary.

### Changed

- Updated prod landing page to add a bit more info about the platform.
- Updated minor versions of `@supabase/supbase-js`, `@sveltjs/kit`, `prettier-plugin-svelte`, `supabase`, `svelte`, `svelte-check`.

## 0.3.3 - 2026-02-15

### Added

- Added tests for `/currency/[id]`, `/curency/[id]/transactions`, `/scholar/[id]/transactions` pages.

### Changed

- Updated minor versions of `@sveltejs/kit`, `svelte`, `svelte-check`, and `supabase`.
- Updated seed to have more tokens for testing.
- Improved display of scholar tokens.
- Improved layout of footer.

### Fixed

- Fixed page margins.

## 0.3.2 - 2026-02-08

### Added

- Added a sticky footer for less frequently used site-wide information and links.
- Make staging and deployment runs dependent on test workflows.
- Added tests for `/`, `/about`, `/scholar/[id]` pages, as well as some utility functions for logging in and out of seeded scholars.

### Changed

- Updated minor versions of `@playright/test`, `@sveltejs/kit`, `supabase`, `svelte`, `@supabase/supabase-js`

## 0.3.1 - 2026-02-01

### Added

- Differentiated between venue admins and editor role, to ensure confidentiality, manage conflicts, and enable compensation (#73).
- Made volunteering public on a scholar's profile page (#76).
- Realtime updates on all schoar, currency, venue, submission, and proposals pages (#26).

### Fixed

- Support creating a new currency in a venue proposal (#74).
- Improved layout of volunteers table (#77).
- Editable text no longer grows the page unbounded (#75).
- Fixed submissions update RLS role to allow editors to edit.
- Better spacing in page metadata.
- Improved spacing of editable text in flex layouts.

### Changed

- Updated minor versions of `supabase/supabase-js`, `@playright/test`, `@sveltejs/adapter-vercel`, `@svelte/kit`, `prettier`, `supabase`, `svelte`, `svelte-check`, and `vitest`.

## 0.3.0 - 2026-01-25

### Added

- Fixed #54, adding anonymity and conflicts support to venues and roles, to implement double anonymous, single anonymous, and open reviewing.
- Added venue active/inactive switch, to allow for venues to be created without being availabe for use yet.
- Created editor-guarded settings page to organize venue settings and declutter landing page.

### Fixed

- Eliminated redundant error `Note`s, merging them with `Feedback`.
- Narrowed a few RLS policies to prevent unauthenticated inserts and updates.
- Fixed logic of assignment approval on submissions page.

## 0.2.2 - 2026-01-18

### Added

- Fixed #69, properly filtering submissions based on role bidding status, assignment status, and total desired assignments.
- Improved saved feedback.

### Fixed

- Clarified meaning of invite and bid.

### Changed

- Updated minor versions of `svelte`, `@sveltejs/kit`, `prettier`, `supabase`, `vitest`.

## 0.2.1 - 2026-01-11

### Added

- Fixed #33: Added volunteer export feature.

### Changed

- Updated minor versions of `@sveltejs`, `supabase`, `@supabase/superbase-js`, `vite`, `vitest` and related dependencies.

## 0.2.0 - 2025-12-14

### Added

- Added approved, incomplete submission assignments to task list.
- Added pending assignment approval task to scholar task list.

### Fixed

- Fixed submission assignment visibility.
- Fixed assignment insertion permissions.
- Improved usability of scholar charge interface on submission page.

### Changed

- Updated minor versions of `@supabase/supabase-js`, `supabase`, `@sveltejs/kit`, `svelte`, `vite`.

## 0.1.9 - 2025-12-07

### Added

- Added volunteer note to landing page.
- Added a theory of change to the about page.
- Fixed #68: Request compensation for role.

### Fixed

- Resolved Svelte stale reference warnings.
- Improved collapsed state of venue editor view.

### Changed

- Updated minor versions of `@playwright/test`, `@supabase/ssr`, `@supabase/supabase-js`, `@sveltejs/adapter-vercel`, `@sveltejs/kit`, `prettier`, `supabase`, `svelte`, `vite`, `vitest`.

## 0.1.8 - 2025-11-28

### Fixed

- Improved and simplified landing page explanation.
- Flipped proposed and active venues on venues page.

## 0.1.7 - 2025-11-23

### Added

- Fixed #53: Migrated to declarative schemas for clarity.

### Fixed

- Linked error message prompts to log in.
- Expand editing roles by default to make volunteering more obvious.
- Less intense token color.

### Changed

- Updated minor versions of Supabase, supabase-js, Svelte, SvelteKit, svelte-check, vitest.

## 0.1.6 - 2025-11-03

### Added

- Fixed #58: Send reminders to editors and scholars to approve proposed transactions.
- Fixed #50: Warning on changing roles with volunteers.

### Fixed

- Fixed #43: Better feedback about unapproved transactions; better link to transactions.
- Improved visual design of forms and text fields.

### Changed

- Updated minor versions of Supabase, Svelte, vite, vitest.

## 0.1.5 - 2025-11-02

### Fixed

- Fixed #63, granting welcome tokens on volunteer assignment or invite accept.
- Improved names of venue proposal functions.
- Fixed #30, preventing editors from being minters of a venue's currency.
- Fixed #66, permit gifting venue.
- Made currency visible to venue viewers.

### Changed

- Updated minor dependencies: Supabase, Svelte, SvelteKit, vitest.

## 0.1.4 - 2025-10-26

### Added

- Better tip styling.
- Consistent currency link styling.
- Better external link styling.
- Show minting roles in profile.
- Added task list to scholar page to show pending invitations and transactions.

### Fixed

- Fixed inline padding of lists.
- Improved save feedback visual design.

### Changed

- Sync SvelteKit types before building in Playwright GitHub Action.
- Slim Playwright browsers tested.
- Updated minor dependencies: supabase, @supabase/supabase-js, @sveltejs/kit, svelte, vite
- Upgraded to vite 4

## 0.1.3 - 2025-10-19

### Changed

- Updated Vercel adapter to 7.0.
- Updated minor dependencies: Playwright, Supabase, SvelteKit, Svelte, Typescirpt, vite

## 0.1.26 - 2025-09-21

### Added

- All manual addition and removal of assignments to submission.
- Fixed #61, compensating roles for completed assignment. Added manual button and CRUD for other contexts.

### Changed

- Updated minor versions of Svelte, SvelteKit, vite.

## 0.1.25 - 2025-09-14

### Fixed

- Distinguished visual design of feedback component from tags.

### Changed

- Updated minor versions of Supabase, Svelte, SvelteKit, Vite.

## 0.1.24 - 2025-09-07

### Fixed

- Refined visual design based on new dashboard/header/card motif.

### Changed

- Updated minor versions of Svelte, Supabase.

## 0.1.23 - 2025-09-01

### Added

- Added a dashboard for high value information on each page, where relevant.
- Started a minor visual motif redesign using a dashboard-metaphor on each page.

### Fixed

- Improved editable text ruler sizing.

### Changed

- Updated minor versions of Supabase, Svelte, Vite.

## 0.1.22 - 2025-08-23

### Added

- Fixed [#29](https://github.com/reciprocalreviews/reciprocalapp/issues/29), adding volunteer filter.
- Fixed [#32](https://github.com/reciprocalreviews/reciprocalapp/issues/23), supporting ORCID for role invites.

### Fixed

- Wrap token formatted text.
- Improved formatting of inline feedback.
- Improved layout of login form.
- Centered save feedback in header.
- Clarified description of minter role.
- Max width on drop downs.
- Properly style error messages.
- Fixed [#52](https://github.com/reciprocalreviews/reciprocalapp/issues/52), minting welcome tokens before granting them.
- Fixed font on non-emoji icons in cards.
- Fixed [#21](https://github.com/reciprocalreviews/reciprocalapp/issues/21), passing session to auth state to prevent page flickering.
- Fixed [#23](https://github.com/reciprocalreviews/reciprocalapp/issues/23), showing editor roles correctly in profile page.
- Restructured list of volunteer roles.

### Changed

- Updated minor versions of Playwright, Supabase, SvelteKit, vite.

## 0.1.21 - 2025-08-16

### Added

- Permit zero submission cost and submissions (also to ease testing of submission creation).
- Fixed #45: Sorting and filtering submissions.
- Fixed #28: Moved invitations to scholar page.
- Send email notification to scholars when invited to a role.

### Fixed

- Improved wrapping of editable text widget.
- Fixed post-submission behavior, collapsing and resetting form.
- Improved padding of cards.
- Better spacing on h1 headers in page.
- Improved venue landing page layout.
- Handle no submissions visible on venue landing page.

### Changed

- Updated minor versions of Svelte, vite, Supabase.

## 0.1.20 - 2025-08-10

### Added

- #31: Dynamic steward list.

### Fixed

- More consistent formatting of currency links.

### Changed

- Updated minor versions of Playwright, Supabase, Svelte, SvelteKit, Typescript, vite.

## 0.1.19 - 2025-07-27

### Changed

- Updated minor versions of Playwright, Supabase, Svelte, SvelteKit, eslint.
- Updated to vite 7.

## 0.1.18 - 2025-06-22

### Fixed

- Type error in error handling.
- Fixed #44: Reminding scholars of stale status.

### Changed

- Updated Playwright, Svelte, SvelteKit, Supabase, eslint.

## 0.1.17 - 2025-06-08

### Added

- Fixed #38, notify stewards of new venue proposal.
- Fixed #36, notify scholars of when they are added or removed to a submission.
- Fixed #39, notify editors of a new venue proposal.

### Fixed

- Typo in editor compensation.
- Resolved all `search_path` security warnings.
- More efficent calls to `auth.uid()` in RLS policies.
- Narrow RLS permissions on submissions delete to authenticated scholars.
- Corrected table for email RLS policy.

### Changed

- Updated Supabase, Svelte, SvelteKit, eslint, vitest.

## 0.1.16 - 2025-05-25

### Added

- Fixed #37, notifying editors and proposers of approved venue.

### Changed

- Updated Supabase, sveltKit, Svelte, Vitest.
- Filtered Chrome log in local development.

## 0.1.15 - 2025-05-18

### Added

- Emails table with trigger that calls Resend edge function to send email.

### Changed

- Updated Svelte, SvelteKit, Eslint, Prettier, Supabase, Vite, Vitest.

## 0.1.14 - 2025-04-20

### Added

- Created a Supabase Edge Function and client-side API for sending an email via Resend.

### Changed

- Updated Playwright, Svelte, SveltKit, Vite, eslint.

## 0.1.13 - 2025-04-13

### Added

- Added bidding scholar balance to submission bidding table.
- Fixed #51 sticky header.
- Saving feedback in sticky header.

### Changed

- Updated Svelte, SvelteKit, Supabase, Supabase SSR, and other minor versions.

## 0.1.12 - 2025-03-23

### Fixed

- Better link to issues page.
- Supress false positive warning.
- Mirrored front and back end submissions visibility.
- Improved layout of submissions table.
- Deactivate button while completing it's action.
- Fixed ordering of roles.
- Keep transactions confidential on submissions page.
- Handle undefined on new role.
- Improved visual design of assignments for submission.
- Verified read and write permissions on submission page.

### Changed

- Updated minor versions of Playwright, Supabase SSR, Svelte, SvelteKit, Eslint, Vitest.

## 0.1.11 - 2025-03-09

### Added

- Added `approve` field to role, defining what other roles can approve bids for assignments to the role.
- Feedback on empty volunteer list.
- Better feedback on role invite success.
- List the number of volunteers in a role on the venue page.

### Fixed

- Improved error handling on role invite form.
- Fixed emoji rendering on Safari.
- Made role invitations more visible.
- Better layout of commitments.
- Improved status tip.
- Improved invitation feedback.

### Changed

- Updated minor versions of Supabase, SvelteKit, Svelte, Vite.
- Ensure SvelteKit is synced upon build, to clearing warning in Vercel builds.

## 0.1.10 - 2025-03-09

### Added

- Show expertise in list of bids on paper.
- Sortable venue roles, to determine presentation order.
- Fixed #24, redesigning venue page to integrate roles.
- Split volunteers page by role, in role order.
- Improved volunteers breadcrumbs.
- Fixed #40, adding editor compensation amount to venue table.

### Fixed

- Distinguished between a assignment bid and an approved assignment, to remember buds if someone is unassigned.
- Improved design of feedback in flex layouts.
- Align table header cells to bottom.
- Full width tables.
- Improved layout and bidding options in submission row.
- Show label on editable text when not editing.
- Make volunteers visible to non-authenticated scholars.

### Changed

- Updated minor versions of Playright, Svelte, SvelteKit, Vite, Vitest.

## 0.1.9 - 2025-03-02

### Fixed

- Account for empty previous id in submission.
- A bit of assignment and volunteering restructuring to better support requirements.

### Changed

- Updated minor versions of Supabase, Svelte, Typescript, Vite.

## 0.1.8 - 2025-02-23

### Added

- Show transactions pending on submissions page.
- Show transactions status on submission page.
- Added a toggleable submission status to each submission, to mark when it is no longer in review.
- Show submissions on scholar page.
- Transaction approval by giver or minter.
- Transaction cancelation by giver, editor, or minter.

### Fixed

- Use Noto Emoji instead of system default to guarantee monochrome, consistent emojis.
- Improved tip visual design.
- Fixed checkbox label alignment.
- Generate proposed transactions for submission.
- Account for currency in gifting and transfers.

### Changed

- Updated minor versions of Svelte, Vite, Vitest.

## 0.1.7 - 2025-02-18

### Added

- More consistent, precise, and type-safe error handling.
- Added transaction IDs to submission to keep track of charges.

### Fixed

- Fixed scholar transactions breadcrumb link.
- Collapse new submission form after submitting.

### Changed

- Updated all minor versions of Supabase, Svelte, SvelteKit.

## 0.1.6 - 2025-02-09

### Added

- Added basic bidding interface.

### Changed

- Updated all minor versions of vite, Typescript, Svelte, Supabase.

## 0.1.5 - 2025-02-02

### Added

- Edit submission title.
- Edit titles in place.
- Added link to previous manuscript submission.

### Fixed

- Resolved several defects with the new submission form.

### Changed

- Updated minor versions of all dependencies.

## 0.1.4 - 2025-01-19

### Added

- Implemented manual submission creation form.
- Styled submission list.
- Added breadcrumbs on all pages to streamline navigation.
- Defined a page to display a submission to authors or editors.

### Changed

- Updated all minor versions of vite, Typescript, Svelte, Supabase.

## 0.1.3 - 2025-01-12

### Added

- Initial progress on `submissions` schema.

### Changed

- Updated all minor versions of vite, Typescript, Svelte, Supabase.

## 0.1.2 - 2024-12-29

### Added

- Improved styling of expandable cards.

### Changed

- Updated all minor versions of dependencies, including Svelte, SvelteKit, and Vite.

## 0.1.1 - 2024-12-08

### Added

- When scholars volunteer for a venue for the first time, create a proposed transaction request for minter to approve, and allow minters to approve it, generating tokens and transferring them to the scholar.

### Fixed

- Redesigned cards to be collapsible, to simplify initial view, make data salient, and convey purpose.

## 0.1.0 - 2024-12-01

### Fixed

- Fixed RLS policy for volunteer insertion.

### Added

- Allow scholars to gift tokens.
- Added pattern for explicit success feedback.

### Changed

- Updated all minor releases of dependencies.
- Updated to vite 6.

## 0.0.10 - 2024-11-17

### Added

- Added number of tokens minted for a currency to the currency page.
- Show number of tokens possed by a venue.
- Show scholar's token count.
- Show scholar's transactions.
- Show venue's transactions.
- Show currency's transactions.
- Added approval status to transactions and updated security rules accordingly.
- Minters mint tokens.
- Venues can gift tokens to scholars.

### Changed

- Updated Svelte and Supabase point releases.

## 0.0.9 - 2024-11-10

### Added

- Defined tokens and transactions table and draft security rules.
- List venues using a currency.
- List minters on a currency.
- Add and remove minters from currency.

### Changed

- Renamed SourceLink to VenueLink for consistency.
- Upgraded Svelte, SvelteKit, Supabase dependencies.

## 0.0.8 - 2024-11-03

### Added

- Added ability to volunteer for a role and set expertise.
- Added ability to stop volunteering for a role.
- Added ability to invite scholars to roles and for scholars to accept and decline roles.
- Added list of volunteer roles to profile.
- Added list of venue volunteers.

### Fixed

- Fixed venues link on home page.

### Changed

- Upgraded Svelte, eslint, and dependencies.

## 0.0.7 - 2024-10-20

### Added

- Venue page: currency link, welcome amount, bidding toggle, role creation, editing, and deletion.

### Fixed

- A few typography improvements.
- Deactivated hover feedback on inactive buttons.
- Fixed rendering for missing name in venue proposal.

### Changed

- Upgraded to Svelte 5.0.

## 0.0.6 - 2024-10-13

### Added

- Subtitles for pages, with more consistent display.
- Edit and delete support for a venue proposal.
- Stewards can edit, delete, and approve a venue proposal.
- List active venues.
- Display venue title, description, and link.
- Edit venue editors, title, and URL.

### Fixed

- Corrected automatic height on text areas.

## 0.0.5 - 2024-10-06

### Added

- Currency name and description display and editing.
- Show proposed venues on the venues page.
- Render proposed venue content.
- Allow additional support to a proposal.

## 0.0.4 - 2024-09-28

### Added

- Visual design polish on components.
- Added accessible notifications section.
- Create currencies and exchanges.
- Create currency route.

### Changed

- Updated Svelte and Supabase minor versions.
- Updated GitHub checkout action dependencies.

## 0.0.3 - 2024-09-01

### Changed

- Updated Svelte and Supabase minor revisions.

## 0.0.2 - 2024-08-25

### Added

- Supabase scripts for documentation.
- Basic email one-time password authenatication.

### Changed

- Updated Svelte and Supabase minor revisions
- Migrated auth state to Svelte state class.

## 0.0.1 - 2024-08-04

### Added

- Created CHANGELOG.
- Custom favicon.
- Set up GitHub actions for unit and integration tests.
- Configured Supabase, including continuous integration on `dev` and `main` branches to `reciprocal-staging` and `reciprocal-production`, respectively.
- Added basic OTP authentication for dev purposes.

### Updated

- typescript, vite, vitest, svelte, prettier, playwright
