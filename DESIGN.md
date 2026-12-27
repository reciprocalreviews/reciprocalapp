# Design

_Last revised: 2026-09-21_

This document is a design specification for the Reciprocol Reviews (RR) platform. We intend it to specify the conceptual interaction design that people will experience when using the platform and rationale for those choices, as well as aspects of the design that are unresolved. It's primary purpose is to provide contributors with a high level checklist for implementation, but also a long term archive for _why_ it is designed the way it is. This document will _not_ specify low-level design details, like user interface mockups or visual design it; it will stay at the high level interaction flow and user-facing features, describing key pages, functionality, data, and features.

Since RR is a web application, the document is organized by **data**, detailing key data concepts and their relationships; **routes**, corresponding to areas of the web application and detailing their functionality; and **notifications**, which are types of emails that can be sent by the platform in response to user actions or other events. All other backend details for enabling this user experience should be covered in the [ARCHITECTURE](ARCHITECTURE.md) doc.

## Goal

The overarching and foundational goal of RR is to 1) ensure that there is sufficient reviewing labor for all publications submitted for peer review in academia, and 2) enhance the ability of editors to find qualified reviewers and secure high quality, on-time reviews.

There are two types of functionality that we hope will achieve this goal:

1. Streamlining reviewing volunteering for publication venues, and making reviewer availability visible to editors and program committee members
2. Creating a **currency** to represent reviewing labor, compensating people with it when they reivew, and charging it when they create reviewing labor by submitting research papers for review.

Our design hypothesis is that these two core functionalities will result in several value propositions:

1. Easier discovery of reviewers and their availability for editors
2. Improved reviewer availability by requiring reviewing of sufficient quality to publish, and
3. A partial mitigation publish-or-perish obession with quantity of publications by placing a labor cost on peer review.

We're designing and building RR in order to test this hypothesis, with the hopes that it is supported, and academia adopts it as a way to sustain peer review long term.

## User Stories

There are several specific use cases that we want RR to support. Here we capture those through _user stories_, as well as _scenarios_, both to help the reader understand the user experience we aspire to build and the motivations we are trying to serve. But these also serve as a resource to help verify that our data schema below actually enables those experiences.

> [!NOTE]
> **Payment and compensation are pull-based, not push-based.** RR does not parse inbound email from external reviewing platforms to create transactions automatically. Instead, when a venue uses compensation, the venue's editors paste RR links into their reviewing platform's email templates. Authors are then prompted by their reviewing platform's submission acknowledgement email to follow a link back to RR and explicitly submit payment for their submission. Similarly, reviewers and other compensated volunteer roles are prompted by their reviewing platform's decision and assignment emails to follow a link back to RR to request compensation for their work. This puts the responsibility of payment on the people who want their submission to be reviewed, and the responsibility of compensation on the people who did the reviewing — not on editors or third-party systems to remember and notice when work is done. The scenarios below assume this model wherever payment or compensation is involved.

### An annual conference solicits volunteer reviewers

_As Sam, program co-chair of ACM SIGCSE TS, I want to be able to quickly solicit a large number of volunteer reviewers for this year's review cycle, so that I can ensure every paper submitted gets three reviews._

- Sam logs in to RR and proposes a SIGCSE TS 2025 venue instance
- The RR stewards approve it
- Sam configures the profile for the venue, defining six volunteer roles for three tracks and two different review phases (modeled as separate submission types, with the second-phase type marked as a revision of the first via the submission type's `revision_of` link), and defining ranked preferences of `preferred`, `if necessary`, and `no`.
- Sam gets the URL of the volunteer page and sends an email through various social media platforms, inviting people to review. The page lists every role's volunteers by default; Sam can later restrict a role to the people who have completed work at the venue, or to none of them, without hiding how many there are
- One reviewer receives the link, has an account, just indicates `preferred` for the experience report track, up to 4 papers total.
- Another reviewer recieves the link, doesn't have an account, creates one, and then indicates `if necessary` on research, up to 5 papers.
- After volunteering stabilizes, Sam exports a CSV of all of the volunteers, sorts it by track roles, and uses the reviewer expertise and preferences to manually decide which tracks to assign individuals to. He then imports subsets of the spreadsheet into EasyChair to create the reviewer set for each track. He then sends a message to everyone asking them to check their assignment and notify him if they are no longer able to complete their volunteer commitment.

### An annual conference invites program committee members

_As Dana, program chair of ACM PLDI, I want to send out invites to a curated set of expert reviewers to join the program committee and senior program committee, and quickly get information about who agrees, so that I can form the final program committee in preparation for reviewing season._

- Dana logs into RR and proposes a PLDI 2025 venue instance.
- The RR stewards approve it
- Dana adds a description to the venue and defines the two roles, programm committee member and senior program committee member, defining both as `invite only` roles.
- Dana populates the set of invitees into the venue for each role by submitting a list of email addresses
- Dana sends invitation emails to everyone in each role in her mail client.
- Some program committee members receive the invite, create an account if necessary, see the role to which they have been invited, and indicate yes or no.
- After community invites settle, Dana exports the set of reviewers, filters out the list of declines, and imports them into HotCRP as the program committee and senior program committee, and proceeds with the review process.
- Program committee members return occasionally to RR to remind them of where they've volunteered for reviews.

### A journal wants to create a pool of reviewers, but not require reviewing to submit

_As Derek, EiC of IEEE TSE, I want to curate a set of reviewers who are eager to review journal submissions and access information about their expertise, so that Associate Editors can select people to invite for review._

- Derek logs into RR and proposes a TSE venue instance.
- The RR stewards approve it
- Derek adds a description of the venue and sees the default reviewer role.
- Amy updates the TSE website to point to the reviewer volunteer link and adjusts the email templates to include RR's email receiver.
- Community member is looking for reviewing practice and finds the volunteer link, and agrees to volunteer for up to 1 paper at a time.
- The Associate Editor, when trying to find reviewers, scans the list of volunteers, and finds the volunteer, and invites them through the journal's review platform. The journal's invitation email includes a link (provided by RR's transaction templates) that the reviewer follows to acknowledge the assignment in RR, adding the publication record to the reviewer's list.
- After a decision on the submission is made, the journal's decision email includes a link to RR that the reviewer follows to mark the assignment complete, freeing them to review again.

### A journal wants to create a pool of reviewers and use tokens to incentivize reviewing

_As Amy, EiC of ACM TOCE, I want to incentivize reviewers to volunteer by requiring reviewing prior to submitting papers for review, and streamline Associate Editors ability to identify people to review based on their expertise and need for tokens._

- Amy logs into RR and proposes a TOCE venue instance.
- The RR stewards approve it
- Amy adds a description of the venue and sees the default reviewer role and finds it suitable.
- Amy sets the compensation levels to 10 tokens for a review, 10 for an AE recommendation, and 1 for an EiC decision, as well as costs of 40 tokens per submission. She also sets the welcome token rate to 30, enabling newcomers to submit if they review just once.
- Amy updates the ACM TOCE website to point to the reviewer volunteer link and to the compensation costs. She also sends an email to `sigcse-members` to solicit volunteers and points to the link
- Community members either receive the email, or see the volunteer link on the website, and log in to voluneer. Those are first time volunteers receive their newly minted welcome tokens.
- A community member submits a paper through the journal's review platform. The platform's submission acknowledgement email includes a link (provided by RR's transaction templates) that the corresponding author follows back to RR to explicitly create the submission record and propose payment transactions, indicating whose accounts to deduct the 40 tokens from.
- Amy is already the submission's editor when it arrives — TOCE has one editor, so RR assigns her without being asked; had there been several, she would have made herself the default editor, or all of them would have been emailed that a paper was waiting and whoever took it would have claimed it. She confirms that the paper should not be desk rejected and then approves the proposed transactions and the submission for review, and assigns an Associate Editor.
- The Associate Editor, when trying to find reviewers, scans the list of volunteers, filtering by expertise keywords, paying attention to reviewers paper limits and other commitments, and ultimately sends invites to possible matches through the journal's review platform. The invitation email includes a link to RR that the reviewer follows to acknowledge the assignment, showing that the reviewer has a TOCE assignment.
- After a decision on the submission is made, the journal's decision email includes links to RR that each reviewer, the AE, and the EiC follow to request compensation for their respective work. Amy reviews and approves the resulting proposed transactions in RR.

## Legend

We use a few stylistic conventions in this document that have particular meaning:

- `- [ ]` and `- [x]` are GitHub Flavored Markdown task list items, and we use them to mark design requirements as **pending** (`[ ]`) or **done** (`[x]`). GitHub renders these as actual checkboxes when this document is viewed on github.com. Tasks can be followed by a GitHub issue number, corresponding to the issue in this repository representing the work on the feature.
- `- [ ] role` indicates that a particular functionality is only available to scholars with a particular role for a `Venue`.
- ` `` ` Backticks are used to represent specific routes in the application or specific concepts in the application. They don't necessarily represent identifiers in code, but rather specific concepts in the application design.

## Interface

Most of what follows is organized by route, because most design decisions belong to one place in the application. A few do not: they are commitments RR makes everywhere, and a contributor writing a new form has no route section to consult for them. They are collected here.

**A placeholder demonstrates format, not identity.** The example shown in an empty field says what a valid entry looks like and nothing more. A contact field reading `you@university.edu` does demonstrate the format, but it also tells an independent, industry, retired or unaffiliated researcher that RR was built for somebody else — while accepting their address perfectly well. Sample addresses use `example.com`, which is reserved for the purpose and cannot belong to anyone. Where a field has no format to demonstrate, the placeholder is empty rather than an echo of the label, which costs a screen reader a repetition and tells a sighted reader nothing. This is the input-side companion to _absence renders as absence_ under `Scholar` below: RR does not fill a blank with a guess about a person, whether the blank is one it is rendering or one it is asking someone to fill. ([#180](https://github.com/reciprocalreviews/reciprocalapp/issues/180))

**Every page has the same anatomy.** Below the title and its details come the page's **actions**, then its **alerts**, then the page itself, so a reader learns once where to look for what they can do and what needs them. An action is a link to somewhere the viewer can go and do something, tagged with the role it is for and carrying a count when work is waiting behind it. An alert appears only because some state makes it true, and goes when that state is resolved: a notice that says the same thing on every visit is an action or help, never an alert, because a zone that cries wolf stops being read. Its tone says what kind of state it is — a **problem** is broken or blocked, **attention** needs someone to act, **info** is worth knowing and nobody's fault. Advice tied to one control, like the compensation reminder under Submission, stays beside that control instead.

**Every page says where you are in a teal bar, and what it is in its title.** The bar under the nav names the area — a venue, the venue list, a scholar, a currency, or the site — and links to its other pages, as the venue bar always did inside a venue; it replaced the breadcrumbs. The title sits in the page itself. A page titled with a proper name (a scholar, a venue, a currency, a proposal, a submission) carries a subtitle naming its kind; one titled by what it is ("Venues", "Transactions") has none, and the bar and the browser tab ("Submissions — ToK") name its owner. A state such as a proposal's approval is a chip, never a subtitle. An action never repeats a link the bar already offers.

**The interface names no real venue.** Examples in forms and prose use an invented one — `Transactions on Knowledge`, shortened to `ToK`, reached at `tok-2027`. RR is asking every venue in academia to adopt it, and naming two of them in its own settings form reads either as an endorsement it has not earned or as a claim that they are already here. This document and the changelog name real venues freely, and should: they are writing _about_ the project, where a concrete venue makes a user story legible. The application is speaking _as_ the product, to someone who may run one of the venues it did not name.

## Data

There are several key types of data in RR.

### Scholars

`Scholars` are individuals in a research community who are identified by an [ORCID](https://orcid.org/).

- [x] Scholars can volunteer to review for a `Venue`
- [x] Scholars can spend and earn `Token`s for that volunteer work
- [x] Scholars can receive `Token`s as gifts
- [x] Scholars can spend `Token`s to submit manuscripts for peer review.
- [x] Scholars can also have _`admin`_ status on a `Venue`, which gives them the ability to manage the configuration of the venue `Venue`.
- [x] Scholars can also have _`minter`_ status, which gives them the ability to create new `Token`s in a `Venue`'s `Currency`.
- [x] An individual scholar **may** be both an _`editor`_ and a _`minter`_ of the venue's currency. The platform used to forbid it, but the prohibition blocked venues from being set up, could not be met by a community too small to staff both roles, and asserted distrust of the very people a venue entrusts with its reviewing. Disclosure replaces it: where the roles overlap, the venue's page says so to every visitor who holds neither, and invites them to volunteer as minter — so the check on self-dealing is the community seeing the arrangement rather than the database refusing to represent it. What still holds is the narrower separation of powers: editors and role approvers can spend a `Venue`'s token reserve directly (without minter approval), and correspondingly _`minter`_s mint new tokens and approve mints but cannot move the ownership of existing tokens; reserve payouts are executed by a `Venue`'s editors/admins and priority-0 role holders.
- [x] Scholars can specify a contact email address, verified via a link before RR sends to it (see the Login section and [#27](https://github.com/reciprocalreviews/reciprocalapp/issues/27)). The stored address is always a verified one.
- [x] Anyone can view a `Scholar`'s record, but only `Scholars` can create, update, or delete their record.
- [x] RR mirrors a narrow, review-relevant slice of each scholar's **public** ORCID record — affiliation, keywords, recent works, the journals across all of their works, education, outbound links — so that editors can see who a candidate reviewer is without leaving the platform. The mirror is world-readable (it is already public at orcid.org), is written only by RR itself, and is editable by **nobody**, including the scholar it describes. It is derived data: it can always be rebuilt by re-reading ORCID. See the Scholar route below for what is deliberately left out of it.
- [x] ([#87](https://github.com/reciprocalreviews/reciprocalapp/issues/87)) Identity is ORCID, not email: a scholar is identified by their ORCID iD (the auth identity), and email is only a verified contact address. This removes the email-vs-ORCID identifier ambiguity — email is never an identity key, so a shared or changed email cannot collide with another scholar's record.

The authoritative schema lives in [`supabase/schemas/scholars.sql`](supabase/schemas/scholars.sql).

### Venues

A `Venue` is a named and curated collection of manuscripts undergoing peer review (e.g. a journal or conference).

- [x] A `Venue` has a cost and reward for reviewing labor.
- [x] `Venue`s are associated with `Submission`s, `Token`s, a `Currency`, and `Transaction`s.
- [x] `Venue`s can be proposed, but aren't created until approved.
- [x] A `Venue` has a globally unique **web address** — a short, readable name it is reached by, in place of its identifier. It is chosen during setup, and a venue cannot be switched on without one, so every link anyone sends about a live venue is one they can read. Changing it releases the old address immediately: nothing reserves it and nothing redirects from it, so every link that used it breaks. Four to forty characters, lowercase letters and digits with single hyphens between them, starting with a letter — four because three-letter acronyms are the ones a dozen communities have equal claim to.
- [x] `Venue`s can have one or more volunteer roles, which are helpful for distinguishing between different types of volunteering for a venue (e.g., reviewer, reviewer for track A, meta-reviewer for track B)
- [x] When a `Scholar` volunteers for a `Venue`, they do so for a particular role, and must say what topics and methods they could evaluate in it and **the most assignments they'll take at a time**. Both used to be optional, and a scholar found the old prompts opaque: "topic, area, method, theory" named categories rather than examples, and a bare "cap" meant nothing without a time frame, so the cap now says it is not a yearly total. A venue may reword the expertise question in its settings; staff who seat someone, themselves included, cannot answer through that tool, so volunteers missing either answer are asked on the venue page. Beside the limit they see how many active assignments they have in the role, the same count editors see, with a reminder that only assignments recorded here count, so they should lower it or pause when the reviewing system holds more. At the limit, that reminder takes the same warning style editors see.
- [x] Venues can be set to keep reviewer assignments hidden or visible to authors
- [x] A role can be set to list its volunteers to everyone, to only those who have completed work at the venue, or to no one outside the people who staff it. A public roster is a credential, and listing someone who has only ever signed up hands them one they have not earned: roles can be collected across venues and displayed without anything having been contributed. Two kinds of role are listed either way, because both are status nobody can award themselves — an invite-only role, where the invitation is the vetting, and the venue's top role, whose holders are the venue's public face. The venue's admins, its editors, and whoever approves assignments to a role always see that role's whole roster, since an approver who cannot see the pool cannot pick anyone out of it; and the **number** of volunteers stays public whichever tier is chosen, so a venue that would rather not name its reviewers still keeps the recruiting signal that says how many it has
- [x] Venues have one or more submission types to represent submission categories, and resubmission types
- [x] Venues have compensation rates by submission type, to allow for different levels of compensation for different tasks
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) A `Venue`'s papers are reviewed in another system or here on RR. A venue records whether a steward lets it review here, whether it does, how it numbers those papers, and whether their review waits until every author has paid.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) A `Venue` that may review papers here can have **questions for authors**, in an order its admins choose. Each is a written answer, a choice, or a statement authors must agree to, and says who sees the answer: only the venue's editors and admins, or everyone assigned to the paper.
- [x] ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)) A `Venue` that may review papers here can have **files it takes from authors**, in an order its admins choose, such as a manuscript, a supplement or a title page. Each has a name no other has, guidance, the formats it accepts, a size limit of up to 50 MB, whether it is required, and who can open it: only the venue's editors and admins, or everyone assigned to the paper. The formats are a fixed list without web pages or files that can carry macros.

The authoritative schemas live in:

- [`supabase/schemas/venues.sql`](supabase/schemas/venues.sql)
- [`supabase/schemas/proposals.sql`](supabase/schemas/proposals.sql)
- [`supabase/schemas/supporters.sql`](supabase/schemas/supporters.sql)
- [`supabase/schemas/submission_types.sql`](supabase/schemas/submission_types.sql)
- [`supabase/schemas/compensation.sql`](supabase/schemas/compensation.sql)

### Roles and volunteers

- [x] _`admin`_: A role can **share its pay** among everyone who holds it on one submission, such as guest editors who split one editorial duty. Each gets an even share, and since tokens do not divide, any leftover token goes to one of them by coin toss: a 5-token role held by two pays 3 and 2, and over many submissions the extra tokens even out without anyone planning it. The rule is stated on the role and in its setting. Off by default, so reviewers each still earn the whole amount. A share is worked out when each person is paid, so everyone sharing it should be seated before any is paid, and the assignment form warns when a holder was already paid in full.
- [x] _`scholar`_ ([#122](https://github.com/reciprocalreviews/reciprocalapp/issues/122)): When volunteering for a submission, the scholar selects from venue-defined preference levels (e.g. "Preferred" / "If necessary"). Editors see the chosen label on each offer and offers are sorted by preference rank. Venues with no levels defined fall back to the legacy binary offer.

The authoritative schemas live in:

- [`supabase/schemas/roles.sql`](supabase/schemas/roles.sql)
- [`supabase/schemas/volunteers.sql`](supabase/schemas/volunteers.sql)

### Currencies

> [!IMPORTANT]
> The data below is specific to compensation

A `Currency` is a named kind of peer review labor `Token`, used by one or more `Venue`s. There are many currencies rather than one, so that what a community earns stays spendable in that community, and so that a community's mistakes stay its own. Minting is the one power that can wreck a currency, and the platform has no central bank to limit it; separate currencies mean too much or too little minting in one community cannot devalue another's tokens or flood its venues with submissions paid for by labor done elsewhere. Moving value between currencies is a deliberate act — an exchange rate or a merger the minters of both agree to ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34), [#35](https://github.com/reciprocalreviews/reciprocalapp/issues/35)) — never a default.

The authoritative schemas live in:

- [`supabase/schemas/currencies.sql`](supabase/schemas/currencies.sql)
- [`supabase/schemas/exchanges.sql`](supabase/schemas/exchanges.sql)

### Tokens

> [!IMPORTANT]
> The data below is specific to compensation

A `Token` represents an indivisible unit of peer review labor in a particular `Currency`.

- [x] `Token`s are typically spent to compensate others for their reviewing labor.
- [x] `Token`s are typically earned for reviewing labor, but there may be many other creative uses for them (e.g., gifts, incentives, etc.).
- [x] `Token`s should be minted so that active scholars hold enough to submit, but not so many that they can publish without reviewing. Too few means publishing slows because people cannot find the tokens to submit; too many means quality and timeliness suffer, because nobody needs to review. The platform measures this in **submissions' worth**: what scholars hold, divided by a typical submission's cost, per active volunteer. Each currency's minters set a **target band** of whole submissions between 1 and 5 (1–3 by default), and the currency page reads its figures and alerts against it.
- [x] `Token`s are possessed by individual scholar or in a `Venue`'s reserve (meaning they are posessed by no one) and `Transaction`s can change who posses them. They cannot be possessed by neither a scholar or a venue.
- [x] **Only a `Transaction` can change who possesses a `Token`.** This is enforced by the database, not by convention: direct writes to tokens are revoked, so every movement of value necessarily leaves a record of why it moved and who authorized it.

- [x] **A `Token` only comes into existence through a `Transaction` too.** The bullet above is only half a promise: a balance that can be _created_ without a record is no better accounted for than one that can be moved without one. So minting is itself recorded as a transaction crediting whoever the new tokens land with, and a holder's balance always equals what their transactions say it should. This was silently false for the tokens minted to fund a welcome grant larger than a venue's reserve — they were created and given away with only the giving written down — and the platform's own nightly integrity check is what found it, not anybody noticing a wrong balance.
- [x] **Every change of possession is recorded permanently.** The platform can account for where any token has been, and can reconstruct who held what at any past moment — so a bug that miscounted balances can be found and repaired precisely, rather than by discarding everything that happened since. That history is deliberately _not_ visible to scholars: knowing which tokens moved when would reveal reviewing activity that a venue's anonymity settings exist to protect.

- [x] **One database row per token, deliberately.** A `Token` is an indivisible unit and the platform stores it as an indivisible row; a balance is `count(*)` over those rows. The alternative — a balance per holder, with the ledger recording deltas — was considered and **rejected**, because the row is what makes "only a `Transaction` can change who possesses a `Token`" enforceable by the database rather than by convention.

  The cost is that the work of moving value scales with the _amount_ moved rather than with the number of movements: paying fifty tokens is fifty row updates and fifty ledger entries. That is accepted, and it puts three standing constraints on the design:

  - **Minting is the largest single write the platform makes.** Creating a community's whole supply in one action is one row, one ledger entry and one audited array entry per token. Mint sizes are bounded for this reason, not arbitrarily: a minter's mint is at most 20 tokens, enforced by the database. Shortfall and bulk-import mints are exempt, because they are sized by work already owed.
  - **Nothing should surface an individual token's identity.** Which particular token a scholar receives is arbitrary — the platform takes whichever ones are free — so a feature that showed token ids would be exposing an implementation detail with no meaning to anyone, and would make the per-row model harder to revisit later.
  - **The ledger is append-only and grows forever**, at one entry per token per movement. It is designed so that it can be partitioned by age when it needs to be, before it needs to be.

The authoritative schema lives in [`supabase/schemas/tokens.sql`](supabase/schemas/tokens.sql).

### Data rights

> [!IMPORTANT]
> The data below is specific to compliance with the platform's terms

- [x] A `Scholar` can **download everything** the platform holds about them, as a single file: their profile, volunteering, submissions, assignments, conflicts, transactions, and the history of where their tokens have been.
- [x] A `Scholar` can **erase their account**. Their name, email address, and ORCID iD are permanently removed and they can no longer sign in. The mirrored copy of their ORCID record is deleted outright rather than anonymised — alone among RR's tables it is derived, so there is no reason to keep a husk of it — and nulling their iD is what stops anything fetching it back.
- [x] Erasure reaches an address wherever mail put it — as the recipient, as a **copied** party on a notice about somebody else, or as the address a notice replied to. The last two arrived with shared-thread notices and are not reachable from the erased scholar's own rows, so they are scrubbed by address; only their address leaves those messages, since the rest of each one belongs to the other people on it.
- [x] The download likewise counts mail a scholar was **copied on**, not only mail addressed to them, along with any notification preferences they have set.
- [x] Erasure does **not** delete their reviewing and payment records, and this is deliberate rather than a limitation. Those records are part of other scholars' histories too — the venue that paid for a review, the co-authors on a submission, the reviewer who received a thank-you note — so they remain, with no name attached to them. The tokens a scholar earned stay valid currency for the venues that issued them, because destroying them would quietly change what those venues hold.
- [x] A steward can act on either request for a scholar who asks out of band, since not everyone who wants their data removed still has an account they can sign into.
- [x] An erasure is remembered, so that recovering the platform from a backup cannot bring someone back who asked to be forgotten.

### Transactions

> [!IMPORTANT]
> The data below is specific to compensation

A `Transaction` represents an exchange of tokens for some purpose, such as submitting something for review, compensation for a review, or a gift.

- [x] `Transaction`s cannot be deleted by anyone — not the giver, not a venue admin, not a currency minter. They are a permanent record.
- [x] ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34)) A **conversion** between currencies is two transactions made together: one with no recipient, for the tokens given up and destroyed, and one with no source, for the tokens created. Both are approved at once and name the exchange rate they were made at. They are the only transactions with no recipient, and nobody can write one by hand.
- [x] ([#35](https://github.com/reciprocalreviews/reciprocalapp/issues/35)) A **merger** is recorded the same way for every holder: one transaction destroying what they held in the retired currency and one creating what replaces it. Transactions already decided stay in the currency they happened in, and a later refund of one is paid in the surviving currency at the merger's ratio.
- [x] `Transaction`s have a definite order that the platform assigns, not one inferred from timestamps. A scholar's history therefore reads the same way every time, and paging through a long list cannot show the same entry twice or skip one — which matters because several transactions are often recorded in the same instant, as when a submission charges each of its authors.
- [x] `Transaction`s are confidential — to preserve reviewing anonymity and gifts — but auditable. They are also immutable once recorded: a proposed transaction may be approved or declined, and **that decision is then final** — an approved transfer cannot later be turned into a refusal, nor a refusal into a transfer. The **amount cannot change after the fact** either, so no one can rewrite how much a completed transfer moved. A caller cannot choose a transaction's identity or backdate it; its place in history is set by the platform, not by whoever proposed it.
- [x] A **payment for work on a submission is hidden** from a currency minter or venue admin who wrote that submission or declared a conflict with it, since a payment names who reviewed it. They still see the charge its authors paid, any refund to them, and every other transaction. The person paid always sees their own payment.

The authoritative schema lives in [`supabase/schemas/transactions.sql`](supabase/schemas/transactions.sql).

### Submissions

> [!IMPORTANT]
> The data below is specific to compensation

A `Submission` represents a manuscript undergoing peer review.

- [x] Depending on the venue, `Scholar`s may be able to volunteer for submissions, simplifying an editor's ability to find qualified reviewers.
- [x] RR calls this **volunteering**, and what a volunteer makes an **offer to review**, never a bid. A bid suggests naming a price, and conference systems have taught reviewers that bidding all but guarantees the paper; here a scholar steps forward and an approver decides, in keeping with a platform built on reviewing for one another. The database and code use the same words (`assignments.offer`, `roles.takes_offers`), so the vocabulary cannot drift back in.
- [x] `Submission`s can also be linked to previous submissions, to represent revise and resubmit cycles, or resubmissions to other venues.
- [x] `Submission`s can be added manually by \_`editor`\_s.
- [x] A `Submission` can only be created by one of its listed authors, or by a venue admin adding one manually. Enforced by the database rather than the form, for the same reason as the rules below: without it, any signed-in scholar could create a submission at any venue and propose charges against people who had never heard of it. Every listed author must already have an RR account, since authors are identified by ORCID; a co-author without one is simply left off the record, which means the platform cannot detect conflicts of interest involving them. The submitter is listed as the first author when the form opens, since a submission they aren't an author of would be refused anyway. Co-authors can be found by **name** as well as by ORCID — an author often knows who they wrote a paper with but not their identifier — and naming the same person twice is marked on the offending row rather than only summarized at the foot of the form.
- [x] A `Submission`'s charges must add up to exactly its submission type's cost, and no author may be listed on it twice. Both are enforced by the database, not only by the submission form — a rule that lives only in a form is a rule that holds for people who use the form. Splitting a charge unevenly between co-authors is fine, including charging a co-author nothing; what is refused is a total that doesn't match the price.
- [x] A new `Submission` is assigned the venue's **default editor** when they could take it, otherwise its only editor who could, otherwise nobody. Could take it means an accepted, active volunteer in the top-priority role who is not an author and has not declared a conflict. The choice must be unambiguous because marking a submission done pays every priority-0 assignment on it. Bulk import applies the same rule per row and can also **name one person per venue role**, with the importer matching the file's columns to roles by hand rather than by guessing from role names. A named person must already be an accepted, active volunteer in that role, a row gets at most one priority-0 seat, and an ineligible name rolls back the whole batch; seating one person in two roles is allowed, with a warning that it means two payments for one paper. A name matching **several** volunteers must be resolved before importing. A submission nobody is editing is flagged on the submissions list, and whoever is left waiting is told (see Notifications).
- [x] An imported name matching **nobody** is kept as an **unmatched assignment** and **matched** by hand, never automatically, by whoever could approve it; holders of the venue's top role see every one, since a backlog usually arrives with no editor seated. Candidates are the role's volunteers whose names are within a couple of typos, or a search of them, each shown with their email, ORCID iD, affiliation and profile so same-named people can be told apart. Whoever staffs the role (see Roles) can also pick anyone on the platform whose name has the same words and, after confirming they agreed, **add them to the role and match them in one step**, rather than inviting, waiting for an acceptance, and then matching; someone who declined the role cannot be added this way.
- [x] Any accepted, active volunteer in the venue's top-priority role can **claim** a submission nobody is editing yet — for themselves, and only while it has no editor. Without this only venue admins could seat the first editor on a submission, because every other route to that role requires already holding an assignment on the very submission being claimed. Editors can also see their venue's submissions whether or not they are assigned to them; otherwise a submission waiting for an editor was invisible to exactly the people meant to pick it up. Which submissions already have an editor is reported as a yes or no, without naming who — an editor does not need reviewer identities to answer that question.
- [x] A venue's admins and editors can **select submissions on the list and act on them all at once** from one bar above the table: assign each its chosen editor, assign someone in a role, close them out (paying their editors, or no one), open or close them to volunteers, or delete them; approvers who are neither see only the role assignment. Bulk work has many causes — a backlog decided elsewhere but never closed here, a special issue, rows an import should not have brought in — and opening each paper in turn does not scale to any of them. The search box also reads a **pasted list of manuscript IDs**, one per line, saying how many it found, and shows only those or all except those: only the reviewing system knows what has been decided, so pasting its open manuscripts and choosing "all except these" is how stale submissions are found. Each result names the manuscripts it changed and lists any left alone with the reason. A bulk close does not require being seated on each paper, since a backlog arrives with nobody seated, and it tells everyone paid or removed just as a single close-out does. Delete refuses any submission that has been charged or paid on, so it removes mistakes without erasing money that moved.
- [x] A venue's admins and editors can **refund and remove** submissions that should not be in RR, from the selection bar or a charged submission's page. Each author gets back what they paid as a transaction of its own, charges awaiting approval are cancelled, the authors are told, and the submission is deleted. A special issue that settled on not charging after some authors had paid left submissions nobody could remove, since delete refuses anything charged and a refund sent by hand left the submission still charged. Anything someone has already been paid for work on is kept, and so is anything the reserve cannot cover.
- [x] Offers on submissions can be approved by roles that are set to be approving roles for another role (e.g., Associate Editors can approve offers from Reviewers) — but **on the submissions they are seated on**, not across the venue. Holding a role that approves another role is a statement about what kind of work someone does, not a claim on every paper that work happens to touch: the Associate Editor of one paper has no business in the reviewing of the next. So the approver of a submission is whoever holds the approving role **on that submission**, alongside its editor and the venue's admins. Venue admins and a venue's editors are deliberately broader, each for a stated reason — admins run the venue, and editors need to see submissions waiting for an editor in order to claim them.
- [x] ([#195](https://github.com/reciprocalreviews/reciprocalapp/issues/195)) Whoever may approve an offer may also **decline** it, and since that is an explicit "no" to a person, the volunteer is emailed the approver's reason and name and sees it beside their offer; approving and not answering need no message, since an offer sets no expectation of a reply. ([#218](https://github.com/reciprocalreviews/reciprocalapp/issues/218)) The reason is either one of the venue's own **decline reasons**, neutral wording that keeps a hurried "no" from reading as a slight and makes declines countable, or the approver's own words, never both. Declining is a courtesy, never a duty, and a decline stands: the volunteer cannot withdraw it and volunteer again, though an approver who changes their mind can still assign them. Only scholars who approve the role can approve, complete or decline an assignment, never the assignee. Approvers see each volunteer's and assignee's verified email and ORCID iD, declined volunteers included, so they can ask about an offer or invite them in the venue's own reviewing system.
- [x] A volunteer can **request compensation** on any submission at the venue by its manuscript ID, whether or not anyone on the platform assigned them to it. This is what lets work on a backlog paper be paid when its editor has not joined yet: nobody could have seated the reviewer, who otherwise could not find the submission at all. With an assignment already in place, the request simply marks that work as finished. Without one, it files a **claim**, which whoever approves that role on the submission is told about — its Associate Editor, say — or, when nobody is seated there, the submission's editor, then the venue's admins. Any approver of that role on the submission (a venue admin, the submission's editor, or the holder of the approving role on it) may **approve and pay** it in one step, since the claimant says the work is done, or **decline** it with a required reason, exactly as for an offer. A claim may only be filed in a role the scholar has accepted, never in the venue's top-priority role (editors are paid by marking the submission done), and never on one's own submission. A declined claim cannot be filed again, and work already paid for cannot be claimed twice. An approver who declined a claim can still change their mind and pay it. If someone who already filed a claim is later matched to an unmatched assignment there, the claim becomes their approved assignment rather than a duplicate. None of this waits on the submission being marked done: a reviewer can be paid the moment their work is approved; only editors are paid on marking done.
- [x] A submission's assignments are visible only to the assigned scholar, whoever may approve that assignment on that submission (a venue admin, the submission's editor, or the holder of the approving role on it), and — when a venue runs open (non-anonymous) review — the submission's authors, who see who is **assigned** but not who volunteered, since an offer, and especially a declined one with its reasons, is between the volunteer and the approvers. Scholars can declare conflicts on submissions; a declared conflict always hides that submission's assignments from the conflicted scholar, including in open review.
- [x] An **author counts as conflicted** on their own submission, whatever else they are at the venue. A venue admin or editor who wrote a submission, or declared a conflict with it, cannot see who is assigned or who volunteered, seat or approve anyone, claim it, pay for work on it or mark it done, and the submission page tells them another editor or admin handles it. A declared conflict is itself visible only to the scholar who declared it and to the people who assign work on that submission, since it says who was about to be asked.
- [x] The same rule decides which of a venue's submissions a scholar finds at all. Being an accepted volunteer in an approving role does not by itself surface the submissions that role is assigned to; without a seat on the paper, a conflict declared on it, or one of the venue-wide routes above (an author, a volunteer on a role that takes offers, one of the venue's editors, an admin), it is simply not theirs to see.
- [x] ([#254](https://github.com/reciprocalreviews/reciprocalapp/issues/254)) **Who wrote a submission is private.** Its authors are known only to themselves, the venue's admins, holders of the venue's top role, and approved assignees none of whose roles on it hide the authors. Everyone else who can see the submission, such as a volunteer deciding what to offer on or a reviewer in an anonymous role, sees its title and expertise but not who wrote it. The database refuses them the author list outright, where it used to send it and leave the page to hide it, which kept it one crafted query away from any reviewer. The same goes for a thank-you note: its reviewers receive it, but are not told which author wrote it.
- [x] A submission's editor can uncheck **Open to volunteers** while it is still under review. Seats can be filled in practice while volunteering stays open by the numbers: every reviewer has been found, but some have not registered yet, so their assignments are still pending and the approved count stays short of the role's desired count. Marking the submission done would be wrong, because the review is not over. Unchecking it closes volunteering in every role on the submission: new offers are refused, and volunteers who only reach the submission through a role that takes offers stop seeing it at all, so it no longer competes for their attention with submissions that need them. A volunteer who already holds an assignment on it, such as a pending offer, still sees it, so their offer never points at a page they cannot open, and the editor can still approve or decline that offer. Everyone with another route to the submission (its authors, the scholars seated on it, the venue's editors and admins) sees it as before, marked "not open to volunteers". Anyone who can approve or decline volunteers for the submission can change it (its editor, the holder of an offer-approving role seated on it such as its Associate Editor, or a venue admin), but not its authors. Checking it again reopens volunteering.
- [x] A `Submission` can only be marked **done** once every approved non-editor assignment on it has been settled, ensuring all levels of review are finished and paid before the submission is considered complete. The editor need not wait for each reviewer to request payment: **closing it out** lists the assignments still unpaid and asks, for each, whether the work was done. Done work is paid and the rest is removed unpaid, then the submission is marked done, all in one step. A reviewer who never followed their link used to hold the submission open with nobody prompted to close it. Paying is the default, since most assigned work was done, and anyone removed is told, naming the editor, so they can answer if the record is wrong.
- [x] Marking a submission done is the act by which the top-level editor (priority-0 role) self-compensates. It is one action, not two — the editor cannot compensate themselves in isolation, and the submission cannot move to done without that compensation happening.
- [x] **Done is terminal.** A submission marked done cannot be reopened; this preserves the integrity of the completion record and the editor's self-compensation transaction.
- [x] A venue's submissions list shows **active** submissions by default, with a switch to see the **done** ones instead. A list mixing both grows with the venue's history, while volunteers and editors only act on active submissions. Done submissions are still reachable by direct link. A search covers active and done submissions alike, so finding a manuscript doesn't depend on knowing whether it is finished.
- [x] ([#124](https://github.com/reciprocalreviews/reciprocalapp/issues/124)) `Submission`s can reference a previous submission by internal UUID (`submissions.previous`), in addition to the existing external-ID `previousid`, giving revise-and-resubmit chains within RR true referential integrity. When creating a submission, authors pick one of their earlier submissions to the same venue from a dropdown (which fills and locks the external-ID field, and auto-selects the matching revision submission type); the free-text external-ID field remains available for cross-venue or pre-RR ancestors. Because a resubmission is simply its own (revision) submission type, its cost follows from that type — no separate resubmission cost is needed. Bulk imports best-effort resolve their external `previousid` to an on-platform link. A revision's suffix is part of **its own** external ID and is never stripped to invent a predecessor: `TOCE-2025-0053.R1` imports under that ID with no previous ID unless the file names one. Inferring the parent would be guessing at a relationship the export did not state, and would silently link a revision to a submission that may not be the one it revises.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) A paper for a venue that reviews here begins as a **draft**, which is not yet a `Submission`. Only the person writing it can read it: not the venue's admins or editors, not co-authors, and not stewards, even in a data export they run for someone. It stays out of the permanent change log, and is deleted with its writer's account.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) A paper submitted here lists **everyone who wrote it**, in order, including people without an account, who are given by name, email address and, optionally, affiliation. Whoever may see the paper's authors sees the list; the addresses are only for the authors themselves and the editors and admins, never one who is conflicted. Only authors with accounts can be charged, and only an author can submit.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) It also has an **abstract**, seen by whoever can see the submission, and its authors' **answers** to the venue's questions. Its authors see every answer; editors and admins do too, unless they are conflicted; anyone else assigned sees only those meant for them. Volunteers who have only offered see none. An answer keeps the question's wording and audience from when it was given, so a venue can't later change what an author agreed to or who reads it.
- [x] ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)) A paper has the **files** its venue asked for. While it is a draft, only its writer can see or open them, and a draft keeps only the latest file of each kind. Each file is read when it arrives, and refused if its contents don't match its format; nothing is scanned for viruses, and nobody checks inside a ZIP. Every download is recorded, so that a leak can be traced. A file's original name, which often names its author, stays out of the permanent change log. A file that is replaced or removed is deleted.
- [x] ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)) Once a paper is submitted, its authors, editors and admins can open **every version** of its files. Everyone else assigned can open the files meant for them, unless they have a conflict: the version that was current when they were assigned and any later one, until the paper is withdrawn. Files save under a **neutral name** made of the manuscript ID, the kind of file and its version, and only people who may know the authors see the original name. A name inside the file itself isn't hidden.
- [x] ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)) Authors can add **new versions**, up to 20 of each file, until anyone but the paper's editor is assigned. Then the files **lock**, so that reviewers aren't surprised by a change, and an editor can allow one new file at a time. Locking tells authors that someone has been assigned, but not who or how many.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) The venue's pattern gives the paper its **manuscript ID**, and a revision adds .R1, .R2 and so on to its original's. The ID can't be edited afterwards. The author list changes only when a listed co-author links their account or an editor agrees to a change.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) Everyone listed without an account is **invited by email** to join the paper, or to say they didn't write it. The link lasts 30 days, stops working once answered, and opening it changes nothing, since mail scanners open links. Any author can send another, at most once a minute. A paper lists at most 100 authors, because each invitation goes to an address someone typed.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) **Joining** links the scholar's account to their place on the author list, with nothing to pay, and tells whoever submitted the paper which account it was. They count as conflicted from then on. If they were its editor, the paper passes to another as when an editor declares a conflict; if they were assigned to it otherwise, its editor is told so that they can be replaced.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) **Saying they didn't write it** marks a person and tells the paper's editor, and needs no account. Someone listed by their account can say so too, but not whoever submitted the paper. They stay listed, and conflicted, until an editor settles it, so that nobody can leave a paper to become its reviewer.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) **Review waits for payment**, unless the venue turns that off: until every author has paid, the paper can't be opened to volunteers and nobody but its editor can be assigned. Every new paper starts closed to volunteers, so nobody reads its abstract before an editor has seen it.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) **Any author with an account can withdraw** a paper while it is under review. Its record is kept. If nobody but its editor was assigned and nobody was paid, what the authors paid goes back to them and the paper is done; if the venue is short of tokens, the refund waits for an admin to approve it. Otherwise the venue keeps the tokens, and the editor pays whoever did the work and closes the paper out. Nobody new can be assigned to a withdrawn paper, and it can't be opened to volunteers or receive thanks.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) **Changing who wrote a paper takes an editor's agreement.** An author proposes a new list with a reason, one request at a time; the other authors are told, and any of them can cancel it, which is how a co-author objects. Payments never move, so nobody who was charged can be removed. An editor can't decide a request that would make them an author. The lists before and after are kept with the paper, for its authors and editors to see.

The authoritative schemas live in:

- [`supabase/schemas/submissions.sql`](supabase/schemas/submissions.sql)
- [`supabase/schemas/assignments.sql`](supabase/schemas/assignments.sql)
- [`supabase/schemas/conflicts.sql`](supabase/schemas/conflicts.sql)

## Routes

The RR web application includes serveral web application screens, each corresponding to one of the kinds of data above, and providing access to functionality to manipulate each. We'll list URL routes routes for each to clarify the browsing experience.

- [x] While signed in, the page chrome carries the scholar's **total token balance** across every currency, beside the link to their profile. It counts up or down and flashes briefly when it changes, so earning or spending is visible where it happens rather than only on the profile page a click away. (Reduced-motion preferences drop the animation and update the number outright.)
- [x] The dots at the right of the header show whenever the app is working: saving a change or loading a page. A navigation changes nothing on screen until its page's data arrives, so on a slow connection a click with no sign of progress looked like a click that did nothing.
- [x] Every subsection heading on a page is independently linkable. A small chain-link icon next to each subheading copies a URL fragment to that subsection into the address bar, and following such a link smoothly scrolls the heading into the center of the viewport — making it easy to share a pointer to a specific part of a long, multi-section page.

### Landing `/`

The goal of the landing page is to 1) explain the value proposition of RR to editors, reviewers, and authors and 2) help newcomers orient to the application's key interaction points.

- [x] The page should communicate value propositions to editors:
  - Increased quality and timeliness of reviews
  - Reduced difficulty identifying qualified and available reviewers
  - Reduced submission spam (where spam includes obviously out of scope submissions, some types of fraudulent submissions created by generative AI)
- [x] The page should communicate value propositions to authors:
  - Faster review turnaround
  - Fairer distribution of peer review labor
- [x] The page should links to other parts of the site, including all routes below, plus a link to the authenticated scholar's page, if authenticated, to view their dashboard.

### About `/about`

The purpose of the about page is to give context about the project. It should:

- [x] Explain who is creating RR
- [x] Why RR exists
- [x] How others can get involved in maintaining and evolving it
- [ ] How RR is governed and funded ([#13](https://github.com/reciprocalreviews/reciprocalapp/issues/13))

It also lists the current stewards, and is where stewardship is managed:

- [x] List the current stewards, saying so when there are none rather than showing an empty list.
- [x] _`steward`_: Appoint another scholar as a steward, finding them by name as well as by ORCID iD or email address.
- [x] _`steward`_: Remove another scholar as a steward. A steward may not remove themselves — stepping down is an act another steward performs, so nobody resigns by accident — and the last steward cannot be removed at all, since a platform with no stewards could never appoint one again.

### Contact `/contact`

The purpose of the contact page is to be a **front door**: one place a person who is stuck
knows to go, that reaches a specific set of named people rather than an anonymous support
queue. It should:

- [x] Send questions about a venue to that venue's editors first, before anything else on
      the page. The stewards run the platform, not the journals and conferences on it, and
      the steward inbox was receiving questions about a journal (ACM TOCE) that only its
      editors could answer. Each venue's page names its admins with their verified addresses
      for the same reason.
- [x] Name the shared steward inbox, `stewards@reciprocal.reviews`, and say what it is for:
      the platform itself — accounts, data, venue proposals, how tokens work
- [x] Send bugs and feature requests to GitHub issues, where others can see, follow and add
      to them; a report in an inbox is one nobody else can find
- [x] List the current stewards by name, linking to their profiles, so the address visibly
      resolves to people who will read the message
- [x] Set expectations: stewards are volunteers, and a reply may take days
- [x] Point elsewhere for things that are not support requests: help articles, community
      discussion, the newsletter

Design rationale: the alternative shapes were a personal email address, which is warm but
does not scale past one steward and disappears when that person does; and a ticketing
system, which scales but makes the sender feel they are writing to a company. A shared
inbox with the stewards named beside it keeps both properties. A scholar knows _who_ they
are writing to, and any steward can pick it up. It is also a Google Group in collaborative
inbox mode, so stewards can assign and resolve among themselves rather than each holding a
private copy and assuming someone else replied.

The steward list is the same data the about page shows, so there is one authoritative
answer to "who runs this."

It has no functionality beyond loading the steward list.

### Help `/help`

The purpose of the help pages is to answer the questions stewards would otherwise answer by
hand, so the front door is not the only way to get unstuck. It should:

- [x] List articles, most-asked first
- [x] Render each article at `/help/[slug]`
- [x] Point at `/contact` when an article does not answer the question

Articles are Markdown files in this repository rather than a wiki or a vendor's help tool:
they are versioned alongside the code they describe, reviewed in pull requests, and served
from our own domain, and the repository is the only durable storage the project has. Like
the email templates, they are English only for now ([#56](https://github.com/reciprocalreviews/reciprocalapp/issues/56)).

### Login `/login`

The purpose of the login page is to authenticate a person into the application using ORCID OAuth, the exclusive and mandatory sign-in method.

It should:

- [x] ([#19](https://github.com/reciprocalreviews/reciprocalapp/issues/19)): Allow a visitor to initiate and complete an ORCID OAuth authentication, landing them where they were headed — the page a link or "Log in" was offered on, or their `/scholar/[id]` dashboard if none — and sending someone already signed in straight on ([#191](https://github.com/reciprocalreviews/reciprocalapp/issues/191))
- [x] ([#27](https://github.com/reciprocalreviews/reciprocalapp/issues/27)): Because ORCID does not provide an email, prompt a newly signed-in scholar to add a contact email and verify ownership via a link (valid **24 hours**) before RR will send them any notifications. Until an email is verified, a persistent banner warns that no notifications will be sent, and RR sends nothing to an unverified address except the verification email itself. The same verification flow is used to change an email later. The link is delivered **only by email** and is never shown in the interface — a verification the requester could read on screen would confirm nothing about who controls the address. Re-visiting a link within its window is safe and still reports success, so a mail scanner or link preview cannot consume it before the scholar clicks.

  A day rather than a quarter-hour because the clock starts when RR sends, not when the message becomes readable, and the gap between those is not ours to control: a mail server that greylists routinely adds ten minutes before the first delivery attempt, and reading a notification on a phone and getting back to a computer can take longer than that. A window that can lapse before the link is reachable is not a security property, it is a dead end. What the link can do is narrow — it sets a contact address, nothing else — so the cost of a longer one is small.

  **A pending verification is visible until it is resolved** ([#164](https://github.com/reciprocalreviews/reciprocalapp/issues/164)), not only on the screen that started it. The profile says which address is waiting, when the link stops working, and offers to send it again; so does the expired-link page, which used to be able to say only "request a new one from your profile" and send the scholar off to retype an address they had already typed. Asking again is always available and never limited, but the button says when it will work rather than refusing after the fact. And when the message never actually left the building, RR says so — waiting on mail that was never sent is the one failure a scholar cannot diagnose from the outside, and being told to check their spam folder for it is worse than useless.

### Scholar `/scholar/[scholarid]`

The purpose of the scholar page is to provide a landing page and dashboard for a specific individual scholar, helping them see information about their labor and helping others understand their expertise.

It should:

- [x] ([#254](https://github.com/reciprocalreviews/reciprocalapp/issues/254)) Show the scholar their own submissions, under review and past, with a note that only they can see them. Nobody else sees a scholar's submissions on their profile, not even a venue's editors, who see the authors on the submission itself. The profile used to list them to every visitor, which told any reviewer who opened an author's profile which papers were theirs.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) Show the scholar their own drafts, across venues, above their submissions. Nobody else sees them.
- [x] Link to the scholar's ORCID profile (`scholars.orcid`), to help visitors get more information about them. Shown as the full `https://orcid.org/…` URI behind the green iD icon, which is what ORCID's display guidelines ask for.
- [x] Mirror a **narrow, review-relevant slice** of the scholar's public ORCID record: current affiliation (role, department, organization), self-declared keywords, the five most recent works with a count and year span over all of them, most recent education, and outbound links. Anything the record itself lists twice — a paper it holds in two places, an identifier entered by two sources — is shown once, while the count still spans the whole record: the reader is looking at a person's career, not at ORCID's bookkeeping. This reverses an earlier decision to mirror nothing and link out for everything, and the reason is the assigner: an editor choosing a reviewer was opening orcid.org in another tab to answer "who is this person and do they work on this?", and RR knew the iD all along. The slice is **scoped rather than open-ended** — RR is not becoming a profile host, and everything outside it still lives at the other end of the link.
- [x] RR deliberately mirrors **no email** (RR verifies its own contact addresses, [#27](https://github.com/reciprocalreviews/reciprocalapp/issues/27), and must never adopt one it did not verify), **no address**, **no biography**, and **no peer-review records** — the last because publishers populate them so sparsely that an almost-empty section reads to an editor as "this person does not review", which is usually false and discourages exactly what RR exists to encourage. Fundings, memberships, distinctions, services, qualifications, invited positions and research resources are all available and all omitted: none of them bear on whether someone should review a particular paper.
- [x] The mirror is **not editable by anyone**, including the scholar it describes. Its whole value is that it says what ORCID says; a writable copy would be a claim RR was vouching for. A scholar controls it through ORCID's own visibility settings, which is also the consent mechanism — the public API returns only what they marked public, so there is no RR-side toggle to explain.
- [x] **Absence renders as absence.** A scholar RR has not read, or whose record is public but empty, gets no heading, no placeholder and no blanks — a section reading "Affiliation: —" tells a visitor something false about a person. The one asymmetry is failure: a scholar is told when RR could not read their record, because they are the only person who can act on it, and a visitor is not, because on a public page the same words read as an accusation and may only mean ORCID was down when RR asked.
- [x] A `steward` can see how the mirror is doing — how many profiles have been read, how many never have, how many are failing — and refresh it from the About page, which works through the oldest records a batch at a time and reports how many it took. If ORCID has been limiting how fast RR may read, the page says so, because the remedy (registering an API client) is something only a steward can do — ORCID limits how fast it may be read, so this is re-runnable rather than a one-time import.
- [x] Every mirrored section says **where it came from and when it was last read**. That line is load-bearing rather than decorative: it is what keeps the section from reading as Reciprocal Reviews' own assertion about a person rather than as a copy of what they published themselves.
- [x] RR still gathers and displays the expertise data that is specific to peer review (e.g. per-role expertise statements provided when the scholar volunteers). That remains the **primary** signal wherever the two appear together, because it is about reviewing for _this venue_ and the ORCID record is not.
- [x] Show links to `Venue`s the scholar has volunteered to review for
- [x] Show links to `Venue`s the scholar is serving as _`editor`_ of.

If scholar ID corresponds to the authenticated user, it should also allow the scholar to:

- [x] _`scholar`_: Logout
- [x] _`scholar`_: Indicate whether they are available to review (`scholar.available`)
- [x] _`scholar`_: Explain their reviewing availability (`scholar.status`)
- [x] _`scholar`_: Describe the **topics** and the **methods** they can evaluate (`scholars.topics`, `scholars.methods`), public and kept apart because a reviewer often knows one well and not the other. The profile asks for them until one is given, and the periodic reminder quotes them back with the status and asks whether they are still right.
- [x] _`scholar`_: Allow editing of the scholar's preferred email address. (`scholar.email`)
- [x] _`scholar`_: See the work **actually waiting on them** — invitations to answer, transactions to approve, assignments to carry out, assignments to approve, and completed work whose compensation they owe.

  Three rules keep that list honest, and each exists because the list was failing it:

  - **Each row is named by the venue's own name for the role** — Editor, Associate Editor, whatever a venue calls it — not by a fixed label. A venue's roles are whatever it says they are, and a role that involves no reviewing should not be announced as a review.
  - **Work you have finished and requested compensation for leaves your list.** It is waiting on whoever approves it, and it appears on _their_ list instead. Nothing you can do moves it, so listing it only teaches you to ignore the list.
  - **Holding a role on a submission is not the same as owing work on it.** A venue with a single editor seats that editor on every submission it receives, and that seat lasts until the submission is marked done — so it is a standing responsibility, not a task. An editor's submission appears only when the submission is genuinely waiting on the editor: **nobody is reviewing it yet**, so review cannot start until they recruit or approve someone, or **every reviewer is settled**, so it is theirs to mark done. A paper whose reviewers are simply at work is waiting on the reviewers, and is not listed.

> [!IMPORTANT]
> The functionality below is specific to compensation

- [x] _`scholar`_: View a history of `Transaction`s associated with the scholar
- [x] _`scholar`_: Gift tokens to someone else using the scholar's ORCID or email
- [x] ([#109](https://github.com/reciprocalreviews/reciprocalapp/issues/109)) **A scholar's token balance is private.** It is not public, and there is deliberately no setting to make it public — publishing what someone has earned invites exactly the comparisons a labor currency should not encourage.

  Four audiences can see a balance, and each because they need it to do something. Your own is live; **anyone else's is as of the previous Monday**, so that a payment can't be traced to the day it was made, which would tell an author who reviewed their manuscript.

  - **The scholar themselves**, wherever they are signed in.
  - **The people who assign a venue's reviewing** — its admins, anyone active in its top role or in a role that approves another, and anyone seated in such a role on a submission, at a venue using that currency. They decide who to assign, and this platform asks them to give paid work first to whoever is most undercompensated, which is not a judgement anyone can make blind.
  - **A currency's minters**, who answer for its supply. They also see its largest holders as a list, so that they can ask those holding more than they will use to give some back ([#70](https://github.com/reciprocalreviews/reciprocalapp/issues/70)); the list reveals nothing they could not already see one balance at a time.
  - **Nobody else** — including the authors of a submission. Seeing who reviewed your manuscript is not the same as seeing what they were paid, and a fellow volunteer who assigns no one is not entitled to know how their competition is doing.

  Three things are deliberately outside the rule, because none is a person's balance. A **venue's reserve** stays visible to any signed-in scholar: it is institutional, and someone deciding whether to volunteer is entitled to know whether the venue can actually pay. A currency's **total supply and holder counts** stay public, since the oversight on minting is the public ledger. A currency's **health** — how balances are spread and whether scholars earn what they spend, as counts of people in buckets — is visible to any signed-in scholar, but only once ten scholars are active at its venues, so that no bucket can single someone out.

  A submitter is **not told whether a co-author can cover their share**, because any answer, asked often enough, gives away a balance. The form checks only the submitter's own share, and warns that the submission stays unpaid until every co-author has paid.

### Venue List `/venues`

The purpose of the venue list page is to show all venues managed on RR, or proposed to be managed on RR.

It should:

- [x] Show all `Venue`s: active, proposed, and inactive. Inactive ones are listed last, each linking to its page with its admins' message, so a visitor can see why a venue is closed and a new venue's admins can reach it to set it up.
- [x] _`scholar`_: Propose a new `Venue` for the platform for review by the platform maintainers. `Venue` proposals should gather the name of the venue, the email addresses of the person or people leading editing of it, and the estimated size of the number of scholars in the community. `Venue`s with similar names are retrieved and shown to prevent duplicate venue creation. When the proposal is submitted, an email notification is sent to the email addresses listed and RR stewards. A `Venue` is created, but not active until approved.
- [x] _`steward`_: Approve a `Venue` for use, indicating who should take the _editor_ and _minter_ roles for the platform, and creating tokens for all scholars in favor of the petition.

### Proposals `/venues/proposal`

The purpose of this page is to allow for the proposal of new pages.

- [x] _`scholar`_: Submit a new venue proposal

### Proposal `/venues/proposal/[proposalid]`

The purpose of this page is to allow people to support proposals and check their status.

- [x] View the details about the proposed venue.
- [x] _`scholar`_ : Support a proposal.

- [x] _`steward`_: Edit a proposal's venue name
- [x] _`steward`_: Edit a proposal's venue census
- [x] _`steward`_: Edit a proposal's venue editors
- [x] _`steward`_: Delete a proposal
- [x] _`steward`_: Approve a proposal. Approval takes whichever listed editors already have accounts and makes them the venue's admins; the rest are not blocked on, because the proposal itself emailed them an invitation and requiring an account first would mean that invitation could only ever reach people who did not need it. At least one editor must have an account, since a venue with nobody to administer it is not a venue. Minters are never blocking: whichever listed minters have accounts hold the new currency, and if none of them do, the approving steward holds it until the venue names someone. A community adopting RR often has not identified an independent minter yet, and refusing the venue until it has put the platform's hardest requirement at the moment a community is trying to join it.

### Venue `/venue/[address]`

The purpose of a `Venue` page is to provide information about its compensation, costs, and people in charge.

A venue is reached by its web address once it has chosen one, and by its identifier until then. Both forms resolve, and the identifier form redirects to the address, so links sent before a venue named itself still land — and land on the readable URL. Every subpage below follows the same rule.

The page should:

- [x] Show the name, description, and URL to the venue's website.
- [x] _`editor`_: Optionally give the address of the venue's **reviewing system**, where its editors assign reviewers to manuscripts (ScholarOne, OpenReview, and so on). It isn't shown on public pages, but everyone assigned to a submission sees it, by email and on the submission's page. It is linked from the reminder beside every place an approver assigns someone (see Submission below).
- [x] _`steward`_ ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)): Let a venue **review papers here**, or stop it. The switch is on the venue's page, since only its admins can open settings. Stopping returns new papers to the venue's own system.
- [x] _`steward`_ ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)): Look up **who opened a paper's files** and when, by its manuscript ID, to trace a leak. Editors and admins can't, because knowing whether a reviewer has opened a paper can feel like monitoring. The list names the paper's reviewers, so it is refused to a steward who wrote, reviews or has a conflict with the paper.
- [x] _`admin`_ ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)): Once a steward allows it, choose to review papers here. That takes a manuscript ID pattern and **two people who could cover for each other**, counting admins and active editors, so that a paper one of them wrote still has somebody to handle it. Settings names them, or says someone is missing. A venue that later drops to one person is warned, and nothing turns off, since papers may be under way. The choice affects new papers only.
- [x] _`admin`_ ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)): Once a steward allows reviewing here, write, order and remove the venue's **questions for authors** in settings. A change also reaches drafts under way, and settings says so. Choosing to show an answer to everyone assigned warns that it may reveal who the authors are.
- [x] _`admin`_ ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)): Once a steward allows reviewing here, add, change, order and remove the **files authors send** in settings. Turning reviewing here on starts with a required PDF manuscript that everyone assigned can open, unless the venue has already chosen its files. Settings warns when reviewers can open a file, since it may name the authors, and when a file can be a ZIP, since nobody checks what is inside. Removing one also removes it from drafts, but submitted papers keep theirs.
- [x] _`admin`_: Optionally choose the venue's **reply addresses**, up to five, where replies to email about the venue go, such as an editorial office and an editor. With none, they go to its first admin with a verified address. They are public and saved without confirmation, so a mistyped one misses replies until an admin corrects it. The first matters most, since some email apps reply only to that one.

Approving a proposal creates a venue but does not launch it: a new venue is **inactive** — visible to and configurable by its admins, closed to everyone else, who see only its name, website, admins and their message — until an admin switches it on. Whether one of its admins also mints its currency does not bear on that: the overlap is permitted at every stage of a venue's life, so a steward may approve a venue they will themselves edit and hold its currency for as long as the community wants. What the platform does instead is disclose. A live, paying venue whose admin also mints its currency carries a notice on its page, shown to everyone who is neither an admin nor a minter, naming the arrangement and inviting them to volunteer as the currency's minter; its admins see the same fact in venue settings, so they know what visitors are being told and where to hand the currency over. Holding a platform role is not itself a conflict either — a steward may mint for a venue they do not administer for as long as the community wants. What a venue must have before it goes live is a web address: it is the first setup step, and the switch that activates the venue stays disabled until one is set, because the moment a venue is visible is the moment people start sending links to it.

When a venue is in a **proposed** state:

- [x] View the _`editors`_ of the venue
- [x] View the estimated size of the community
- [x] _`scholar`_: Vote to support adopting RR for the venue.

When a venue is **approved** state:

- [x] View the cost, welcome amount, roles, and compensation of the venue.
- [x] View the _`minters`_ of the venue
- [x] View the number of tokens owned by the venue
- [x] _`scholar`_: For non-invite only roles, volunteer to review for the venue in a particular role. When they first volunteer, a number of tokens specified by for venue `welcome_amount` should be minted and given to the scholar, welcoming them to the community. The grant **settles immediately** rather than waiting on a minter's approval: the amount is standing venue policy, granted at most once per scholar **at that venue**, so per-grant approval adds no oversight the `welcome_amount` setting doesn't already provide — while the delay landed precisely on the newcomer who volunteered in order to afford a submission. If the venue's reserve cannot cover the amount, the difference is minted into the reserve first, and **that minting appears on the venue's transactions as its own entry** — an admin can see where the tokens came from, rather than watching a reserve change by an amount nothing accounts for. The confirmation says how many tokens were actually granted, and says nothing about tokens when none were — whether a grant happens depends on whether this is the scholar's first role _at this venue_, the venue's payment-free setting, and its welcome amount, so the platform reports what it did rather than promising what it might have. A scholar who volunteers at a second venue is a newcomer there too: each venue's welcome amount is its own standing policy, denominated in its own currency, so joining one community does not spend the welcome another offers.
- [x] _`scholar`_: For invite-only roles, the role is shown, but without the ability to volunteer, unless the scholar is in the invited list. If they are invited, they can confirm or reject their invite.
- [x] _`scholar`_: Change expertise keywords for a role for the venue
- [x] _`scholar`_: Change paper count for a role for the venue
- [x] _`scholar`_: When a scholar volunteers for an open role, the holders of the venue's top-priority role are emailed so somebody can welcome them (see Notifications). A scholar who would rather not receive these can turn them off on their profile, as they can for any courtesy (see Notifications).
- [x] _`scholar`_: Stop volunteering for a role, and later resume. Volunteering is a **permanent record that deactivates rather than disappears** — nobody, not the scholar and not a venue admin, can delete it. That is what keeps a venue's welcome grant to a one-time thing: the grant is decided by whether the scholar has volunteered at this venue before, so a record that could be erased, or moved to another venue's role, would be a way to be welcomed twice.
- [x] _`editor`_: Remove a volunteer from a role. A venue's admins and the holders of its top-priority role can mark another scholar's accepted record inactive from the volunteers page. Like stopping, this deactivates and never deletes, so the welcome grant stays one-time. The volunteer is emailed and may resume, so removal says the venue isn't counting on them; it is not a ban.

- [x] _`editor`_: Configure the venue **one step at a time**. Any step can be opened in any order, since a running venue returns to change one thing, and none is marked complete, since most have no honest test for it. Each opens with a sentence or two, with longer guidance in collapsed cards.
- [x] _`editor`_: Modify the venue name, description
- [x] _`editor`_: Change the _`editor`_(s) of the venue, ensuring there is always one
- [x] _`admin`_: Name a **default editor**, one of the venue's editors, who is assigned every new submission they could edit. This is for a venue where most papers go to one editor, such as an editor-in-chief with an acting editor for conflicts; without it, two editors meant every submission arrived unassigned. A default editor who pauses stays the default and is passed over until they resume, and settings warns that they are being passed over.
- [x] _`editor`_: Set the state to inactive

- [x] _`editor`_: Export the list of reviewers as a CSV file for use on other plaforms, including ORCID, name, email, expertise, ORCID keywords, role, papers cap, active assignments, completed assignments and relevant venue works (these three for those who assign others), and active status. The mirrored ORCID keywords are their **own column**, never appended to the expertise column: merging them would export a claim the venue never made.
- [x] _`editor`_: Find someone to assign in the venue's list of volunteers, searchable by name, email, expertise and ORCID keywords, and narrowable to **expertise keywords** taken from what volunteers wrote rather than a controlled vocabulary, so a venue can filter on the day it opens. Each keyword says how many of the volunteers listed claim it, and picking several shows anyone claiming **any** of them. Within each role, each volunteer reads active, inactive, invited or declined and sorts in that order, then by family name, so an unanswered invitation is not mistaken for someone who stopped. A volunteer's mirrored **ORCID keywords appear beneath the expertise they wrote for this venue, each marked by whose claim it is**, and never become filter keywords, since a career keyword is not a promise to review here. Every volunteer's ORCID iD, affiliation and works count show to anyone viewing the list, but only those who assign others (admins, editors and role approvers) see verified emails, on the page and in the export.
- [x] _`editor`_: See volunteers with a **track record** first. Those who assign open the list on **Suggested**, which keeps volunteers who hold or have held a role here that nobody can give themselves (an invite-only role, the top role, or adminship), have completed work here, or have published in its relevant venues, ranked in that order, with badges saying which. Each role says how many it left out, and **Everyone** is one click away, so an open call that drew people without the expertise buries nobody it cannot remove. The ranking uses only evidence, never anyone's opinion of a person. It is shown to no one else, since an order ranked on evidence the reader cannot see would disclose it.
- [x] _`editor`_: List the venue's **relevant venues**, whose authors are likely reviewers here, one per line with each venue's names separated by commas. A volunteer's ORCID work matches when one of those names appears in its journal title, ignoring case, punctuation, years, ordinals, abbreviations and words like _Proceedings of the_ and _ACM_. A one-word name matches only a whole word, so the settings ask for both an acronym and a full name. Beneath the field, each line says how many volunteers it matches and on which titles, so a name that matches nobody, or too much, shows as soon as it is saved.
- [x] _`editor`_ ([#122](https://github.com/reciprocalreviews/reciprocalapp/issues/122)): Define ordered, custom-labeled preference levels for the venue (e.g. "Preferred" / "If necessary") that volunteers pick from when expressing interest. Optional — leaving them empty falls back to a binary offer.
- [x] _`editor`_ ([#218](https://github.com/reciprocalreviews/reciprocalapp/issues/218)): Define the venue's ordered **decline reasons**, the wording approvers choose from when declining an offer or claim. Every venue starts with five neutral defaults, and deleting them all means approvers write each reason themselves.
- [x] _`editor`_: Create roles for the venue. A new role is added at the **bottom** of the venue's priority order. Order is not only presentation: the first role is the one whose holders act as the venue's editors — able to approve any assignment on a submission, edit its author list, and mark it done — so adding a role must never be a way to hand out that authority by accident. Moving it is a deliberate act, done with the reorder arrows.
- [x] _`editor`_: Edit the descriptions of roles.
- [x] _`editor`_: Delete a role, confirming they understand that all volunteers will be removed from the role.
- [x] _`editor`_ ([#32](https://github.com/reciprocalreviews/reciprocalapp/issues/32)): Invite one or more `Scholar`s to a role, or **add them directly** once they have agreed. Whoever staffs the role may do either (venue admins, holders of the top role, and holders of the role's approving role), so an editor-in-chief who is not an admin can still staff their journal. The field takes a comma-separated mix of emails, ORCID iDs and **names**; each entry's matches appear beneath it to choose from, so an ambiguous name is never guessed and nothing is sent until **Invite**. Checking **They already agreed** turns the button into a confirmed **Add**, which seats them as accepted and tells them so. It also reaches someone whose **invitation went unanswered**, accepting it on their behalf, so an editor is not left unable to assign a person who said yes off the platform; anyone else with a record for the role, including after a decline or a pause, is not offered. The form sits on the role's card on both the venue page and venue settings.
- [x] _`editor`_: Gift tokens from the venue to a scholar
- [x] _`editor`_ ([#123](https://github.com/reciprocalreviews/reciprocalapp/issues/123)): Mark the venue as payment-free, hiding all token, transaction, cost, compensation, and currency UI for the venue. This is choosable when proposing the venue (skipping the currency and minter requirement) and toggleable later in venue settings. A payment-free venue still keeps a hidden currency to satisfy the data model — minted by the approving steward — but never mints or charges. This supports communities like scenario 3 (TSE) that want a reviewer pool without requiring tokens to submit.

> [!IMPORTANT]
> The functionality below is specific to compensation

- [x] _`editor`_: Modify the newcomer gift in tokens
- [x] _`editor`_: Modify submission costs in tokens, reviewing compensation in tokens. Submission cost is set **per submission type** (each type is a different amount of work, e.g. a resubmission type may cost less than a fresh submission), and should be **at least what a submission of that type pays out**: each role's compensation times how many of that role a paper needs. The setup page's **token planner** ([#57](https://github.com/reciprocalreviews/reciprocalapp/issues/57)) shows that balance per type, using a token as roughly an hour of work as its guide, and warns, without refusing the save, when a type pays out more than it costs, because every such paper adds new tokens to circulation. New venues' default type costs 20.
- [x] _`editor`_: View the total number of tokens in the venue and who posses them, to gauge the health of the community.
- [ ] _`editor`_ ([#93](https://github.com/reciprocalreviews/reciprocalapp/issues/93)): On the volunteers list, show each volunteer's current token balance in the venue's currency, so editors can see at a glance who is undercompensated and prioritize assignments accordingly. (The ordering half of this is done: offers and assignees are listed **lowest balance first**, so the scholars most in need of paid reviewing work surface at the top of every candidate list — for the editors who may see balances, and for nobody else, since the ordering would otherwise disclose by implication what the column no longer shows. The volunteers-list balance column remains, and #109 has settled that editors are entitled to it.)
- [x] _`editor`_: Change the _`minter`_(s) of the venue, ensuring there is always one
- [x] _`editor`_: Enable or disable volunteering **per role** (`roles.takes_offers`), determining whether its volunteers can volunteer for the venue's submissions, and set how many approved assignments close it to volunteers on a submission for that role (`roles.desired_assignments`). It is a role-level setting rather than a venue-level one because a venue's roles are not alike: a venue may want its reviewers volunteering and its meta-reviewers assigned. Each role that takes offers also sets its **max offers** (`roles.max_offers`): by default 5, and it can be turned off.
- [x] _`editor`_: Ask the volunteers of a role that takes offers for **offers to review**, in a short note of the editor's own words. Volunteering only works if volunteers actually come and volunteer, and every other notice RR sends fires on something having _already_ happened — an offer arriving, a role changing, a payout. Nothing said "we are short of offers this week and would like you to look", so the only recourse was to export the volunteer list and mail it from outside RR, which loses the opt-out, the mail log, the delivery tracking and the data download in one step. It is deliberately **not automated**: the useful version of this message is a person asking their community for help, and a scheduled one would be a nag nobody wrote. The Monday volunteering digest (under Notifications) is the automated half and says something different: it is the platform's list of what is open, not a person's request. Whoever may ask is whoever runs the venue — its admins and the holders of its priority-0 role, the same union that vets thank-you notes — and the message is offered only on roles that can actually be volunteer for, since a nudge to volunteer sent to people the submissions page shows no offer buttons to is a message nobody can act on. The form says how many people will receive it **before** it is sent, and that number is the number that goes out: someone who has paused, has verified no contact address, has silenced the notice, or also holds a role at the venue that takes no offers, such as an Associate Editor who reviews in a pinch, is excluded from both the count and the send. The note is the only prose anybody writes into RR's mail, and it stays bounded — one paragraph, and any URL in it renders as plain text rather than a link, because branded mail from the platform must not carry a link the platform did not build. There is deliberately **no rate limit**: an editor decides when their community needs asking. What the form does instead is say when the venue last asked and who asked, so two co-chairs do not unknowingly send the same nudge an hour apart — information in service of that judgment rather than a brake on it.

When a venue is in an _inactive_ state:

- [x] ([#42](https://github.com/reciprocalreviews/reciprocalapp/issues/42)) Communicate that it is inactive. Everyone but its admins and the scholars still finishing work there reaches a page with the admins' message and nothing else. Both see an **inactive** chip beside the venue's name in the venue bar on every page, and an alert only on the landing page (and, for admins, in settings), since an alert above every page said the same thing on every click. The admins' alert offers to activate the venue; everyone else's passes on the admins' message.
- [x] ([#42](https://github.com/reciprocalreviews/reciprocalapp/issues/42)) Take no new work. Nobody can create or import a submission, volunteer themselves, resume a role, offer to review, call for volunteers, or reopen a submission to volunteers, and the database refuses each of these, not just the interface. Its admins can still configure it and staff its roles, and invitees can accept, so a new venue can recruit its editors before it opens. Work already under way still finishes: anyone with an unfinished assignment on a submission under review, or who wrote one, can still get in to finish it, and charges, compensation, closing submissions and thanks all still settle.

### Currency `/currency/[currencyid]`

> [!IMPORTANT]
> All functionality below is specific to compensation

The purpose of this page is to manage the venue's `Currency`.

Basic functionality includes:

- [x] Show the minters
- [x] Show the venues using the currency
- [x] _`minter`_: Create new tokens within the venue's currency, to address token scarcity in the community. A **mint planner** beside the amount shows supply per scholar before and after, the receiving venue's runway, and a suggested size: enough to cover what the venue owes for work already done, or to reach the target's low end. It warns when a mint passes the target's high end but never refuses, because work already done is owed regardless.
- [x] _`scholar`_: See the currency's **health**: tokens per active scholar against the target band, tokens moving into and out of scholars' hands each month, how balances are spread (with the top tenth's share and dormant tokens), whether scholars earn by reviewing what they spend on submitting, and each venue's reserve against what it owes and how long it lasts. Supply grows by minting and shrinks only when scholars convert tokens into another currency; what can be steered is how many tokens scholars hold, which is why the page centres on circulation rather than supply. Per-scholar breakdowns wait until ten scholars are active.
- [x] _`minter`_: Set the target band with two sliders, and see **alerts** when the currency is off course: a reserve owing more than it holds, mints waiting, too few or too many tokens per scholar or a trend toward too many, a quarter of scholars unable to afford a submission, the top tenth holding half, or a reserve running out within four weeks. Each alert appears only while it is true.
- [x] _`minter`_ ([#70](https://github.com/reciprocalreviews/reciprocalapp/issues/70)): See the currency's **largest holders** — balance, submissions' worth and when they last moved tokens, all as of the previous Monday, and whether they are dormant or erased — and **ask one to give tokens back** to a venue's reserve or to colleagues who need them. Hoarding is the cause of scarcity minters can most directly address, and minting around it only grows the supply. The request is an email with an optional note that replies to the minter; it is only a request, so nothing moves unless the holder gives, and each holder is asked at most once every 90 days per currency so it cannot become pressure.

There are also several functions related to currency exchange and merger, on the currency's **Exchange** page `/currency/[currencyid]/exchange`, which the currency's bar links to:

- [x] _`scholar`_ ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34)): See the **exchange rates** a currency is involved in, on its page and its Exchange page, with when each took effect and how many tokens were converted at it in the last 90 days. A rate goes one way and is a pair of whole numbers, such as "3 Epistemology for 2 Open Review Credit", because a token cannot be split. Rates that ended or were replaced, and proposals that were declined or withdrawn, stay listed as history with the reason given.
- [x] _`scholar`_ ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34)): **Convert** your own tokens at an active rate, in whole bundles, so nothing is rounded and no value is created or lost. Converting destroys the tokens given and creates the tokens received, recorded as two transactions, and cannot be undone. One conversion moves at most 100 tokens. A profile links to it beside any balance a rate leaves, and the form that pays for a submission offers it to a submitter who is short but holds another currency with a rate into the venue's.
- [x] _`minter`_ ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34)): **Propose a rate** between a currency you mint and another, with a note saying why. A planner compares what a typical submission costs in each currency and suggests the rate that makes them equal. A proposal is inactive until **every current minter of both currencies** approves it; the proposer counts as approved, and a sole minter of both puts it into effect at once. Only minters decide, not editors, because converting creates tokens and that is the minter's power.
- [x] _`minter`_ ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34)): **Approve or decline** a proposed rate; declining takes a reason and settles it, and the proposer can withdraw. Approval is always counted against who mints now, so a minter added since must approve too, and removing the last holdout completes it.
- [x] _`minter`_ ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34)): **Change a rate** by proposing a new one for the same pair and direction. The old rate stays in effect until the new one is approved and is replaced in the same moment, so there is never a time with two rates or none.
- [x] _`minter`_ ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34)): **End a rate** alone and at once, with an optional reason. Agreeing takes everyone but stopping takes one, so a community can protect itself if the other mints too much.
- [x] _`minter`_ ([#35](https://github.com/reciprocalreviews/reciprocalapp/issues/35)): **Propose a merger** of one currency into another at a whole-number ratio, filled in from the active rate between them if there is one. A preview, worked out by the database, shows the scholars affected, both supplies, every venue price before and after, and who would mint the result. Only one merger involving a currency can be open or under way at a time.
- [x] _`minter`_ ([#35](https://github.com/reciprocalreviews/reciprocalapp/issues/35)): **Approve a merger**, which takes every current minter of both currencies, as a rate does. The retired currency is then frozen while each holder's tokens, reserves included, are replaced at the ratio and rounded up, so nobody loses a token. Its venues move to the surviving currency with their submission costs, role pay and welcome amounts converted and rounded up, charges still awaiting approval are re-priced, its rates end, and its minters join the survivor's. A merger cannot be undone.
- [x] _`scholar`_ ([#35](https://github.com/reciprocalreviews/reciprocalapp/issues/35)): See that a currency **was merged**: a chip in its bar on every page, what it was merged into, when and at what ratio, and a link there. A merged currency is read-only; it keeps its description, transactions and exchange history, and loses rates, health, minting, minters and venues. While a merger runs, the currency and its venues say that payments are paused.

### Currencies `/currencies`

- [x] _`scholar`_: See **every currency** still in use, with the open venues that use it, its supply, and how many scholars hold it. No other page lists currencies, and each currency's bar links here. The page is open to everyone, signed in or not.
- [x] _`scholar`_ ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34)): See **every active exchange rate** on the platform, each approved by every minter of both currencies, with when it took effect. Converting happens on a currency's Exchange page.
- [x] _`scholar`_ ([#35](https://github.com/reciprocalreviews/reciprocalapp/issues/35)): See which currencies **were merged** and into what, listed last and only when there are some.

### Transactions `/venue/[venueid]/transactions`

> [!IMPORTANT]
> All functionality below is specific to compensation

The purpose of this page is to allow for management of all `Transaction`s associated with a `Venue`.

**FUNCTIONALITY**. The transactions page for a venue should allow for:

- [x] _`editor`_, _`minter`_: View all transactions, **unapproved ones first** whatever their date, then most recent first, with each transaction's date shown. The list pages, and a proposal nobody has answered is a minority entry on a record that only grows: ordered by date alone, the work waiting on an approver sank behind however many pages of settled history had accumulated since it was proposed, and nothing on the page said it was down there. A transaction the viewer has just approved or declined also **stays where they acted on it**, showing its new status, rather than moving into the history and off the page.
- [x] _`minter`_: Approve pending transactions, subject to the no-self-enrichment principle: an approver cannot approve a transaction that enriches them. Approval asks for confirmation before it commits, because it is the least reversible action in the platform — it moves tokens and the decision is final, while declining (which changes nothing about who holds what) can always be followed by a fresh proposal. That confirmation commits once however many times it is pressed, and once the decision settles the row shows its new status and the approve and decline controls are gone: a final decision is not something to go on offering. They can freely approve transactions that spend their own balance (whatever the recipient), but they cannot approve transactions that move someone else's tokens — venue reserves or another scholar's balance — to themselves or to a venue they administer. Minting is the exception: a _`minter`_ may create new tokens in the reserve of a venue they administer, and may approve a proposed mint into it, because that brings tokens into existence rather than moving tokens somebody else holds. The oversight on supply is the public ledger and the venue's disclosure of the overlap, not a second signature.
- [x] _`minters`_: Send email reminders about unfinished transactions and work at a customizable frequency.
- [x] _`scholar`_: Transfer tokens from the venue to a scholar directly (no minter approval required) when authorizing a payout the approver has the authority to grant, such as completing a reviewer's assignment. The transfer fails if the venue's reserve is short; in that case a proposed mint transaction sized at the shortfall is recorded automatically, the venue's _`minter`_(s) are notified by email, and the approver can retry once the minter approves. Role approvers can also see the transactions they themselves created, so they can audit their own activity.

### `/venue/[id]/submissions`

> [!IMPORTANT]
> All functionality below is specific to compensation

The purpose of the submissions page is to help scholars see all active submissions in review, and if an editor, manage them.

It should should:

- [x] Show the total number of active submissions in the system.
- [x] Report each submission's payment as **paid**, **outstanding**, or **free**. Free means nothing was ever charged — an imported submission, or any submission at a payment-free venue — which is a different fact from charges that were made and settled; the column once called both "paid", so an imported backlog read as paid for. A charge is paid only once it is **approved**: a co-author's charge still waiting for their approval, or one they declined, is outstanding, where it used to read as paid to the admins who would chase it. At a payment-free venue the column is absent entirely, since a venue with no currency should not be asked to read one. Anyone who may see a submission's authors, such as its Associate Editor, also sees whether each one paid, though the transactions themselves stay private.
- [x] _`editor`_: Reach the page's tools from its actions row: **Import submissions** for admins and editors, **Check payments** for admins, and **Match imported names** while any wait, with how many. Each used to be a sentence of prose shown on every visit.
- [x] _`admin`_: **Check payments** for a list of manuscript IDs pasted from the venue's reviewing system, each reported as not submitted, outstanding, imported, paid, or free, with the ones needing action first. An outstanding one names each author whose charge is unpaid, with their email, so the admin knows who to write to; one never submitted or only imported points back to the reviewing system, since nobody here knows its authors. Admins only, because only they can see the charges made to the venue.
- [x] _`editor`_: Filter submissions by whether they are active, by author, reviewer, etc.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) Show a paper its authors withdrew as **withdrawn**.
- [x] _`editor`_: Manually add a new submission, including all of the transactions, the manuscript ID specific to the venue, the scholar authors of the submission, and how much each author is contributing. (This is to overcome integration failures, or submissions managed outside of normal reviewing platform flows.) The editor lists the submission's actual authors, and is not one of them unless they wrote it: the author list is what conflict of interest checks read, so the form starts an editor with an empty author row rather than their own name, and each author is emailed to approve their own charge.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) At a venue that reviews papers here, the form for recording a paper from another system is closed. Bulk import still works, for papers that began elsewhere.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) At such a venue, **Submit a paper** replaces paying for a submission. It starts a draft or lists the ones the author has there, up to twenty.
- [x] _`editor`_: Resolve a specific submission, generating transactions to compensate scholars for their reviewing labor
- [x] _`editor`_: Submit bulk `Submission`s to the system, allowing more than one at a time. The importer reads **any CSV with a header row**, whatever reviewing system produced it: it does not recognize particular platforms and does not ask an editor to rename columns before uploading. The file's own headers are shown after parsing and **matched to fields on screen**, guessed from the words in them and corrected by hand — the guess is a starting point, never a decision, and a field whose best two candidates fit equally well is left for the editor rather than settled by column order. Columns nothing is reading are **named on screen**, because a column silently dropped is indistinguishable from one that imported empty. Newlines inside quoted fields, a leading byte order mark, and a header row ending in a trailing comma are all read correctly; the first of those is not an edge case but the normal shape of an export, whose titles wrap and whose status columns run several lines. Changing which column feeds a field rewrites **only that field**, so corrections already typed into the table survive. The file's own **type names are matched too**, not just its columns: each distinct value in the type column is listed with how many rows carry it and becomes a submission type the editor picks, with the ones matching no type by name flagged. That resolution used to happen per row in silence, which meant a file whose type names are its own — the normal case — quietly became a batch of the default type, whose cost then set the mint. Reading a file also **says what it read** and takes the editor to it, rather than leaving rows to appear below the fold behind a file control that has gone back to saying nothing is chosen. A manuscript the venue **already has** is marked on its row and **skipped**, and everything else in the file imports: a venue exports its queue, imports it, and exports it again a month later still carrying the same manuscripts, so an overlap with what is already here is the ordinary input rather than a mistake in the file. Refusing the batch over it meant deleting those rows by hand before any of the rest could be imported at all. The row **names the manuscript it matched and links to it**, by the venue's title for it rather than the file's: an external ID that two different papers share looks exactly like a queue re-exported with last month's rows still in it, and nothing in the file can tell those apart — only the paper the venue already has can, so the row has to be able to reach it. The database skips them too rather than refusing, so a list of existing IDs that has gone stale — the page left open while somebody else imported — costs those rows and nothing else; the batch is sized, and its mint funded, by the rows that will actually be written, and the import says how many it left out. A manuscript the file **names twice** does still stop on the row that carries it, because those two rows may carry different titles or editors and choosing between them would discard something the file states — the same reason the database refuses two people in one role rather than de-duplicating them. The list of IDs a venue already has is read in full for this, however large the venue — it used to stop at the first thousand, which quietly exempted from the check exactly the venues big enough to need it.
- [x] _`editor`_: **Bulk assign** submissions the venue already has, by pasting a manuscript ID and a name or email per line, in either order (the cell holding a number is the ID), so a round of assignments already made in the reviewing system isn't made again by hand; bulk import can't do it, because it skips manuscripts the venue has. Names are matched against the chosen role's volunteers as an import matches them, and a first or last name alone also matches when exactly one of them has it; a name several volunteers share must be chosen first, and a name nobody has is kept as an unmatched assignment. **Check** asks the database what each line would do (ready, role already filled and by whom, author, conflicted, no such manuscript, no longer under review, listed twice) and writes nothing. One confirmation then assigns the ready lines, saying the scholars agreed and whether anyone goes past their cap, and skips any line that changed since the check rather than refusing the list. Each person assigned gets one email counting their new submissions, and the page shows one notice for all of them rather than one per person.
- [x] _`editor`_: See which submissions are waiting for an editor, flagged in the list beside the review status, with a filter that narrows the list to just those — the editorial round's first question, and the one the list could not previously answer. A submission is flagged until someone holds the venue's top-priority role on it; done submissions never are.
- [x] _`editor`_: **Claim** a flagged submission in one click, from the list or from the submission itself. This is how a venue's editors take on the papers RR could not assign for them, and it works for an editor who is not also a venue admin.
- [x] _`editor`_: **Assign editors** to many submissions at once. Each submission waiting for an editor offers a choice of the venue's editors who could take it, starting on whoever RR would assign, and one confirmed button assigns every choice among the submissions shown. Admins and editors may both do this, so an editor can hand a paper to a colleague without a venue admin.
- [x] _`editor`_: Assign one scholar across several submissions from the list itself. The editor selects the submissions, chooses **Assign someone in a role**, and picks the role and the scholar once; submissions where they cannot approve that role, where the scholar already holds it, or that are finished are skipped and listed with the reason. This serves the recurring editorial round — assigning Associate Editors to the month's submissions, and an editor assigning themselves the priority-0 role they will later need in order to mark each submission done — which otherwise meant opening every submission in turn.
- [x] _`editor`_ ([#113](https://github.com/reciprocalreviews/reciprocalapp/issues/113)): View transaction templates for each transaction type to copy into the venue's reviewing platform email templates. These templates contain the RR links that authors and volunteers follow to explicitly submit payment or request compensation, per the pull-based model described in the User Stories section. A fourth is for the **decision letter**, which the editor sends: it links by manuscript ID back to that submission's close-out, so the prompt to close a submission arrives at the moment its decision goes out, rather than depending on remembering to come back.

If the `Venue` is set to be public:

- [x] _`scholar`_: View specific active submissions, their titles, and the topic and method expertise required, sorted by submissions most in need of reviews. Where a scholar's role cannot see author information, the **author list is withheld**, and a scholar who is only volunteering — one who neither administers the venue, holds its editor role, nor approves assignments for any of its roles — also has the **manuscript ID withheld**; both are marked with a lock, while the **title stays visible**. Editors and role approvers keep the ID, since it is how they find a submission in the system it came from. Matching the ID in the submissions filter is gated the same way, so search cannot return what the column withholds.
- [x] _`scholar`_: Volunteer for active submissions based on the title and expertise required, within a role's **max offers**. Some volunteers offer to review everything, which nobody has the expertise for and which mails approvers once per offer. A small fixed number, rather than a share of the submissions, makes volunteers offer to review the ones they are most qualified to evaluate, which the page asks of them; few people review more than a handful, and a program committee sizes it to its submission count. Every offer counts until its submission is done, declined ones included, so a volunteer moves an offer by withdrawing it, which stays possible after volunteering closes. Offers placed before a limit existed stay. Each offer also answers the venue's question about **what the volunteer can evaluate on this paper** (by default, "What topical and/or methods expertise do you believe you can evaluate for this submission?"), which the approvers read on the submission and in the notice; authors never see it.

### Draft `/venue/[venueid]/submissions/draft/[draftid]`

The purpose of the draft page is to let an author write up a paper over several visits without losing any of it.

It should:

- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`scholar`_: Give the paper's type, title, abstract, expertise needed and a note, and answer the venue's questions. Each question says who will see its answer.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) **Save as the author types**, and say when it last did. If a save fails, the page says so, keeps what was typed, and offers to try again.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) Never let one tab or device overwrite another. The one left behind stops saving and asks the author to copy what they need and reload.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`scholar`_: Delete the draft, after confirming.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`scholar`_: **List the paper's authors** in order, finding people with accounts by email or ORCID and naming the rest, and split the cost between those with accounts. The page never says whether a co-author has enough tokens, only that the paper stays unpaid until they pay.
- [x] ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)) _`scholar`_: **Upload the files** the venue asks for, seeing how far each has got, then download, replace or remove them. Each says which formats and size it takes and who will be able to open it, all from the venue's settings. A file the venue has since stopped taking has to be replaced or removed. The page says that files aren't sent to outside services, such as plagiarism or AI checkers.
- [x] ([#293](https://github.com/reciprocalreviews/reciprocalapp/issues/293)) _`scholar`_: See a **report on each PDF** they add. It covers what makes it hard to read with a screen reader and, for files reviewers can open, where it names its authors: in its hidden details, its comments or its first page. Each problem comes with how to fix it, or says that the author can't. The report never calls a PDF accessible, and lists what only a person can check. It never stops an author using a file, and isn't kept, but can be made again.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`scholar`_: See **what is still missing** beside the submit button, which stays disabled until nothing is.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`scholar`_: **Submit** the paper. This charges the authors, assigns its editor, deletes the draft and opens the new submission.

### Authorship `/authorship/[token]`

The purpose of the authorship page is to let someone listed on a paper by name and address answer the invitation they were emailed. It works signed out.

It should:

- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) Say who submitted which paper to which venue, and the name they were listed under, but never the abstract. Once the link is answered or expires, it names nothing.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) Offer **"I'm an author"**, which signs them in with ORCID, returns them here, and names the account before linking it.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) Offer **"I'm not an author"**, which needs no account and asks for confirmation.

### Submission `/venue/[venueid]/submission/[submissionid]`

> [!IMPORTANT]
> All functionality below is specific to compensation

The purpose of a submission page is to allow assigned reviewers and authors to see information about the submission. This page will not have any major functionality, unless future versions of RR also support reviewing activity itself. In those future versions, this would be the route where scholars access the submission draft and submit reviews and meta reviews, and discuss the submission to come to a recommendation.

- [x] _`editor`_: Once a submission is done, its approvers can still **pay someone whose work was missed** when it was closed: choose the role and the scholar, and the work is recorded and paid for in one confirmed step. Submissions get closed before a reviewer was added, and paying them afterwards used to mean the review-time path, which told them they had been assigned and still needed a separate Complete. Editor roles aren't offered, since editors are paid when the submission is marked done.
- [x] _`author`_: While a submission is under review, **correct its details**: the manuscript ID, the previous manuscript ID (which links the earlier submission when it was paid for here too), the title, expertise and the note. A scholar found their original manuscript ID only after paying, by which point the field was gone. Once the submission is done only its editor can change these, since payments and compensation are settled against them. The venue never changes, and the submission type, which set the price paid, is the editor's alone.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) For a paper reviewed here, show its **abstract** and an **Answers from the authors** section beneath it, each answer only to those who may read it. The author list includes people without an account.
- [x] ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)) For a paper reviewed here, show the **files** the viewer may open, with earlier versions folded away, a mark on what arrived since they were assigned, and a line saying that each download is recorded.
- [x] _`author`_ ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)): **Upload a new version** of a file, or one the paper was submitted without. When the files are locked, the page says to ask the editor.
- [x] _`author`_ ([#293](https://github.com/reciprocalreviews/reciprocalapp/issues/293)): See the draft page's **report on a PDF** when uploading a new version, or for the latest one. Nobody else is shown it, because it can name the authors.
- [x] _`editor`_ ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)): **Allow a new file** once the files are locked, after a confirmation, and stop allowing it.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) While such a paper is **waiting for its authors to pay**, say so at the top to anyone who may see its authors, and why it can't be opened to volunteers or have reviewers assigned.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`author`_: See whether each co-author without an account was **invited**, whether that expired or wasn't delivered, and email them again. Editors and admins see the same, without the button.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`author`_: Say **"I didn't write this"** beside their own name, unless they submitted the paper.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`editor`_, _`admin`_: See at the top who is listed but says they didn't write the paper, and which of its authors are assigned to it.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`editor`_, _`admin`_: Beside that notice, **remove** the person or **keep them listed**. Someone who was charged can't be removed, and the page says so.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`author`_: **Withdraw** the paper, after a confirmation that gives both outcomes for the tokens. It doesn't say which applies, because that would tell an author whether anyone is reviewing before they had decided.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`author`_: **Change authors** beneath the author list, with a reason, and cancel a request that is waiting.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) _`editor`_, _`admin`_: Approve or decline a request, with an optional reply. Authors read the reply here but aren't told which editor decided. Earlier changes are listed beneath the authors.

It should also support assignment decisions:

- [x] _`editor`_: **Step down** from a submission by declaring a conflict with it. It goes to whoever a new submission would: the default editor, or the venue's only other editor who could take it. Otherwise the venue's editors are told it needs one. A done submission keeps its editor, who has been paid.
- [x] _`editor`_: See what the submission needs from its editors at the **top** of the page, as alerts beneath the editor's tools (Open to volunteers, Mark done): that nobody is editing it yet, with the button to take it on; what is keeping it from being marked done; and which names from an import still need matching. These sat below the authors, venue, expertise and note, where an editor arriving to act on them had to scroll past everything else to learn they existed.
- [x] Wherever an approver can assign someone (a submission's Assignments section and assigning someone in a role from the submissions list's selection bar), a standing reminder above the controls says that **assigning in RR is only for compensation**, and that they must also assign the person in the venue's own reviewing system, linked when the venue has given its address. Approvers kept assuming an assignment here was the whole job, and a notice after the fact is easy to miss. Assignees see a matching note at the top of the submission until they are paid or it is done. Every row with an Assign button also carries a short note under its buttons ("Assign in the reviewing system first, and only after the scholar has agreed."), and the buttons' hover text says the same in brief. The balance column reads "N token balance" in every row, because editors took a bare count beside Assign for what assigning pays ([#217](https://github.com/reciprocalreviews/reciprocalapp/issues/217)).
- [x] Every way of assigning someone takes a second click confirming they are **already assigned in the venue's reviewing system** ("I confirm this is assigned in the reviewing system"). Assigning here emails them at once, and editors who assigned here first sent people looking for a manuscript they couldn't reach yet. This applies to adding an assignee, re-assigning an unapproved row, approving an offer or a declined one, batch assign and assign from a list; over a scholar's limit it adds "past their limit". A bulk import that names anyone asks instead whether everyone named agreed, since its file normally comes from the reviewing system. Claiming a submission and seating yourself skip it, as no one else is emailed.
- [x] _`editor`_ ([#126](https://github.com/reciprocalreviews/reciprocalapp/issues/126)): Wherever an approver chooses whom to assign — a submission's assignments table and "+ assignee" form, batch assign, and the volunteers page — each candidate's **active assignments in that role** show against the papers cap they set for it, with what they carry in the venue's other roles and at other venues beneath. The counts are the **true ones**, not just the submissions the viewer handles: an associate editor used to see a reviewer with four papers as one of one, which is how a reviewer came to be invited far past their cap. They are numbers only, never which submissions, and only the venue's admins and approvers see them. Adding someone at or over their cap warns first, and the confirmation says both that they agreed and that they are over it ("Over cap, scholar agreed, assign").
- [x] _`editor`_: When assigning, see each candidate's mirrored ORCID affiliation and work count beneath their name, and their ORCID keywords beneath the venue's own expertise statement, each marked with the logo of whoever is claiming it. The assignment field itself resolves an email or iD to a named scholar **before** the assignment is made, and shows that same context — it used to accept the text silently and report a bad address only after the button was pressed. None of this can block assigning: a reviewer must still be assignable when ORCID is unreachable, when their record is private, and when RR has simply never read it.
- [x] Whoever approves the submission's offers (its editor, its Associate Editor, or a venue admin): On the submission detail page, uncheck **Open to volunteers** to close it to volunteers while the submission stays under review (see the rule under Submissions above). Everyone who can see the page sees a "not open to volunteers" label beside its status while it is closed.
- [x] _`editor`_: On the submission detail page, each pending offer shows the volunteer's chosen preference level and a `used / cap` indicator against their per-role papers cap. Approving an offer that would push the volunteer past their cap surfaces a confirmation prompt (soft cap — editors retain discretion). Each pending offer can also be declined with one of the venue's reasons or the approver's own. Declined offers are listed separately from pending ones, with the reason and who declined, so a second approver doesn't answer the same offer twice.

## Notifications

All emails RR sends — contact-email verification and the transactional and reminder emails below — share one simple branded visual identity so they read as coming from the same platform. Their links point at the environment that sent them, so mail from a test deployment leads back to that deployment; the whole model depends on people following links out of email, and links that always led to production made every such flow impossible to rehearse anywhere else. (Sign-in is ORCID, so RR no longer sends authentication emails.) These templates are English only for now: RR has no mechanism yet to solicit a scholar's language preference. ([#56](https://github.com/reciprocalreviews/reciprocalapp/issues/56))

Every link an email asks you to follow is a **button**, the same in every email, so the thing to do next is never a line of small text lost in a long message. Buttons go through sign-in, so they work from an inbox where you aren't signed in; if you are, you pass straight through ([#191](https://github.com/reciprocalreviews/reciprocalapp/issues/191)). And every email you can turn off ends by saying where: a link through sign-in to the matching group of controls on your profile. Consequential mail has no such link, because there is nothing to turn off.

Every email RR sends is **replyable**. Mail is sent from `notifications@reciprocal.reviews`,
and by default carries `Reply-To: stewards@reciprocal.reviews`. Mail **about a venue** — a
charge, an assignment, a payment, a role change — instead replies to the addresses the venue
chose, or to its first admin with a verified address if it chose none, and its footer names the venue by its short name and sends questions
about it to its editors, linking the venue's page. A reply to a venue notice used to reach the
stewards under a footer promising "a steward will see it", and people took that as an
invitation to ask the platform about a journal it does not run. The Monday volunteering digest and the
charge reminder can span venues, so they count as mail about a venue only when everything in
them is at one. Only when a venue chose no address and no admin has a verified one does venue mail fall back to the stewards, and its footer then says they can
help with the platform but not with the venue. A notification is therefore a
valid starting point for a conversation: a scholar who does not understand why they were
charged, or an editor with a question about a proposal, can answer the email they are looking
at instead of hunting for a contact address. Without this, every reply to an RR notification
went to an unmonitored mailbox and was lost.

A notice whose whole point is to start a conversation with a **specific person** replies to
that person instead — currently just the new-volunteer notice below, which carries the
newcomer's own address so a Reply is the welcome rather than a support request. The footer
follows the header rather than repeating a fixed promise: it names whichever address a reply
will actually reach, names `stewards@` separately as the route to help with the platform itself,
and sends bugs and feature requests to GitHub. A footer that
said "a steward will see it" on a message that replies to a stranger would be worse than no
footer at all, because the reader would believe it.

RR email is **consequential** — a charge awaiting your approval, a declined transaction, an
assignment, a payout, a verification link, a privilege granted or taken away — and has no
opt-out: someone who has been billed does not get to opt out of being told. The rest are
**courtesies**, and those a scholar can silence from their profile. Which is which is decided
in the email template registry itself rather than in a list kept somewhere else, so a notice
becomes silenceable by being marked as one, and the settings on a scholar's profile are
generated from that mark. The controls appear only once a scholar has a verified address,
since there is nothing to opt out of before mail can reach them.

The governing rule for what gets sent at all: **any action somebody would otherwise only
discover by logging in and looking for new activity deserves an optional email.** Measured
against that, RR was silent about most of what it did — tokens arriving, minting authority
granted, a role deleted out from under its volunteers, a submission finishing review. Every
_failure_ around a transaction wrote to somebody while the transaction itself did not.

Two things keep that from becoming an unusable inbox. A preference may govern **several**
notices, so a notice, its plural form and the reminder that chases it share one control rather
than needing three: chasing a thing is the same subscription as being told about it. And a
preference declares whether it is **on by default**. Absence of a preference means "no
opinion" rather than "on", because a default of on was a reasonable rule for one notice and a
bad one for twenty-two — it would opt every existing scholar into all of them at once. A
notice that is genuinely useful but too frequent to impose (an offer arriving, a volunteer
pausing, tokens being minted) ships off and waits to be asked for.

Controls are grouped on the profile — tokens, reviewing, venues you help run, proposals and
thanks — because a scholar holds several unrelated relationships to the platform at once, and
two dozen checkboxes in one column would be unscannable. Each group heading sits a level below
the section's own, since these name parts of it rather than sections of their own. Each group
carries the phrase "Email me when…" once, and its controls complete it, so the words are
written once per group rather than twenty-two times; the phrase is the group's fieldset legend
rather than a line of prose above it, so that it is announced with each control and a reader
arriving at one directly still gets the whole sentence.

Notifications addressed to the **stewards** as a group (`ProposalCreatedStewards`,
`ReconciliationFailed`) go to that one shared address rather than to each steward's personal
contact email. Stewards still receive the mail individually, because the address is a group
they belong to, but they additionally get a single thread they can assign and resolve, so
it is visible whether anyone has picked a request up. This also means steward notifications
no longer depend on a steward having verified a contact address.

Reminders go through the same pipeline and the same registry as everything else, so they are
silenceable on the same terms, appear in the mail log, get the same delivery tracking, and are
counted in a scholar's data download. They were none of those things while they were assembled
separately and sent directly — one cause with four symptoms.

RR will also send periodic reminders based on time-based events:

- [x] ([#46](https://github.com/reciprocalreviews/reciprocalapp/issues/46)): Send `scholar`s periodic reminders to update their availability
- [x] Send each available volunteer of a role that takes offers a **Monday volunteering digest**: the submissions still open to volunteers in the roles they volunteer for, one email across all their venues. Volunteering otherwise assumes reviewers will come and look, and they forget, they don't know when something new has arrived, and the altruistic ones miss the chance to help. Each venue lists its top seven, most people missing first, then the closest match to the expertise the volunteer gave for that role, then oldest, with the rest counted and a button to the submissions page. The count of people missing orders the list but is not shown, because "needs 1 more" reads as someone else's problem. Venues are named by their short name. A submission is left out when its editor has closed it to volunteering, or when the volunteer wrote it, declared a conflict on it, or already holds any assignment on it, and only its title is shown, never its ID or authors, as on the volunteering page. It arrives on Mondays from 12:00 UTC — the start of the working week nearly everywhere, since RR knows nobody's time zone — and only when the list has changed since the last one. It goes only to volunteers whose profile says they are available to review, checked again at the moment it is sent. A volunteer who also holds a role at that venue that takes no offers, such as an Associate Editor, is left out of that venue's list, paused or not, because they review when asked rather than by volunteering. It is on by default and can be turned off under Reviewing on your profile. Sending is paced to the mail provider's limits over the afternoon, longest-waiting volunteers first, so if a Monday ever has more volunteers than the afternoon can reach, those left over go first the next week and the stewards are told how many were missed.

> [!IMPORTANT]
> Emails below are specific to compensation

- [x] ([#44](https://github.com/reciprocalreviews/reciprocalapp/issues/44)): Send `minters` periodic reminders of unapproved transactions, based on the frequency set in the `Transactions` page

The same per-venue frequency governs three further reminders, which exist because the pull-based model puts the _first_ notice on a single email that can be missed. A one-shot notice is enough only when nothing depends on it; each of these ends a step of the editorial process, so a missed one stalls a submission indefinitely with no one aware:

- [x] Remind an author of a proposed charge they have not yet approved — typically a co-author's share of a submission cost, which no one else can pay and which may hold up the submission's review.
- [x] Remind whoever is told of a **compensation request** (see below) that a scholar has requested compensation for finished work and is still waiting. Only requested work is chased: an approved, uncompensated assignment is normally just a review still in progress, and nagging about those would train approvers to ignore the reminder. It names each submission and links to its page, up to ten per group.
- [x] Remind a submission's priority-0 editors when every non-editor assignment on it has been compensated, so the submission is ready to be marked done — the step that also settles the editors' own compensation. The decision-letter link is now the main prompt for it; this reminder is the fallback for an editor who has not pasted that snippet, or whose reviewers have all been paid already.

  The editor's task list on their own profile shows these same two situations continuously, and the two deliberately differ in one place: this **email** stays silent about a paper nobody has reviewed yet, since it requires at least one compensated assignment before it will write, while the **page** lists it as needing reviewers. A reminder that arrives unasked has to be worth the interruption; a list you went looking for does not, and the editor of an unstaffed paper is the person who can do something about it.

- [x] Remind a venue's editors and admins of submissions still waiting for an editor. This is the same argument as the three above applied to the _beginning_ of the process rather than the end: a submission nobody is editing cannot have any assignment approved on it and cannot be marked done, so a missed notice stalls it before review starts. It is a separate reminder from the one above rather than a case of it, because that one draws its recipients from the submission's own editors and a submission with none has nobody to write to.

RR will also send transactional emails in response to user actions:

- [x] ([#114](https://github.com/reciprocalreviews/reciprocalapp/issues/114)) When a proposed `Transaction` is declined, an email is sent to the person who proposed it with an explanation for why.
- [x] When `Venue`s become **approved**, send emails to the editor and all people who upvoted the venue, notifying them of their new tokens and the live process.
- [x] When a `Submission` is created, email every co-author carrying a non-zero charge that a payment awaits their approval. The submitter's own charge settles as part of creating the submission, so only the others are notified; without this a co-author learned of the charge only by visiting their dashboard, or by the submitter telling them out of band.
- [x] When a `Submission` is created, tell the venue's editors about it. Which message depends on what RR could do: the editor it assigned is told they are editing it, and if it could assign nobody, every editor and admin of the venue is told a submission is waiting and can be claimed. Without this a submission's arrival was announced only to the co-authors who owed money for it — a solo-author submission, or any submission at a payment-free venue, was announced to nobody at all.
- [x] When an editor steps down from a submission by declaring a conflict, tell whoever RR assigned in their place; that cannot be silenced, because it is an assignment. If nobody could be assigned, tell the venue's other editors and admins, under the same setting as a new submission needing an editor. Neither message names the other editor, and the one who stepped down is not told who took over.
- [x] A bulk import sends one message rather than one per row. Two hundred imported manuscripts are one piece of news, not two hundred. That one message therefore **names neither the reader's role nor the reason they were seated** ([#181](https://github.com/reciprocalreviews/reciprocalapp/issues/181)). It goes to everyone the import seated, in whatever roles the file named them, and by either of two paths — named in the file, or the sole-editor rule above standing in — so it can claim neither. It used to call every recipient the venue's editor and explain that they had been assigned because they were its only one, which was false for anyone holding some other role and for anyone the file had named by name. This is the same argument as the new-volunteer notice's "names the venue's own word for its top role, because that is data and not a fixed title", reaching the opposite conclusion from it: a notice about one person's one role can say what that role is, and a digest covering several of both cannot. It counts **submissions rather than seats** for the same reason — one row can seat one person twice, and a reader told two papers had arrived would go looking for the second.
- [x] The same holds for what the **interface** says back. An action that emails many people confirms it once, naming somebody and counting the rest — "Rigor Russ and 306 others were emailed …" — rather than posting a separate confirmation per recipient. Three hundred of those filled the page, each needing its own dismissal, and buried the page's own content and navigation underneath them. The count is not decoration: a scholar with no verified contact address or one who has silenced the notice is skipped, so who was emailed is never quite who was asked, and the number is what makes that difference visible now that the names are not all listed. A handful still appear individually, because naming two or three people is more useful than counting them.
- [x] When a `Scholar` volunteers for one of a venue's **open** roles, tell the holders of the venue's top-priority role. This is the argument for the submission notices above applied to the moment a community _gains_ a member: previously the venue found out when somebody happened to open its volunteers list, and a newcomer who volunteered heard nothing back, with no signal that anyone had noticed. It is **one message, not one each**: the longest-standing holder of the role is addressed and the rest are copied, so the welcome is a single shared thread rather than several private ones that never see each other. Its `Reply-To` is the **new volunteer's** address, so answering it _is_ the welcome. Only self-volunteering announces anything — an admin adding someone is that admin's own action, and an invitation is answered to the people who sent it. The message names the venue's own word for its top role ("Editor", "Area Chair", "Associate Editor"), because that is data and not a fixed title. A volunteer with no verified contact address is still announced, since the news is what matters and their profile is exactly what a holder needs; the message then simply has no reply path, and says so.
- [x] Every notice that someone was **assigned** says the manuscript is in the venue's own reviewing system and that RR only handles compensation. It links to that system first, when the venue has given its address, and calls RR's page a compensation record. It names the editor who made the assignment, linked to their address, as the person to ask if the manuscript isn't there, and a reply reaches them; with no verified address it asks the venue. At a venue that pays nothing, it promises no compensation.
- [x] When a role approver completes an assignment and tokens are paid out, email the compensated scholar with the role name and amount paid.
- [x] When a role approver attempts to pay out but the venue's reserve is too small, email the venue's _`minter`_(s) with the shortfall and a link to the venue's transactions page where the auto-recorded proposed mint awaits approval.
- [x] ([#22](https://github.com/reciprocalreviews/reciprocalapp/issues/22)) When an author thanks their reviewers (see below), email the relevant parties: the venue's editors/admins when a note awaits review, the reviewers when a note is shared, and the author if a note is declined (with the reason).
- [x] When a proposed `Transaction` is **approved**, email the person who proposed it. Approving and declining are the same decision with opposite outcomes, and only the decline used to say so — the quiet half being the happy one is why nobody noticed.
- [x] When a thank-you note is **shared**, email its author. Declining one always wrote back to them, so the only outcome an author was never told about was the one they were hoping for.
- [x] When a venue proposal is **declined**, email its supporters and the editor addresses it named. `VenueApproved` had no counterpart, so the people told a venue was being proposed for their community were left to infer the ending from silence.
- [x] When a scholar's contact email is **changed**, email the address being replaced. It is the only party with no other way to notice: the new address receives everything from then on, the scholar sees their own profile, and the old address simply goes quiet — which is indistinguishable from a takeover.
- [x] When tokens are **transferred** to a scholar, tell them. Money moving was the least-notified thing RR did.
- [x] When tokens are **minted** into a venue's reserve, tell the venue's admins and the currency's other minters — minting changes the supply every balance is denominated in. Off by default.
- [x] On the first of each month, send each **minter** a summary of each currency they mint: tokens per scholar against the target, where the tokens are, the last three months of flows, and the same alerts the currency page shows. It sends even in a quiet month, since that is worth knowing too. Optional, on by default.
- [x] When a **minter asks a holder to give tokens back**, email the holder with the minter's note, replying to the minter. It cannot be silenced: a person chose to write to them, at most once every 90 days.
- [x] When a `Transaction` proposes a charge against a scholar that no submission covers, tell them. `SubmissionCharged` covers the submission case; anything else used to wait on a reminder a venue has to opt into and can set to zero.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) For a paper submitted here, tell each co-author with an account that they were **listed**, with their share of the cost if they have one; invite those without; tell the submitter who joined; and tell whoever handles the paper when someone says they didn't write it, or when an author who joins is assigned to it. None can be silenced, because each is about someone's name on a paper or whether it can be reviewed fairly.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) When a paper is **withdrawn**, tell the other authors what became of what each paid, its editor whether anything is left to do, and everyone else assigned to it, without saying which author withdrew. Tell the venue's admins if a refund needs their approval. None can be silenced.
- [x] ([#292](https://github.com/reciprocalreviews/reciprocalapp/issues/292)) When authors upload a **new version** of a submitted paper's file, tell its editor and everyone assigned who can open it. When an editor **allows a new file**, tell its authors, without saying which editor.
- [x] ([#291](https://github.com/reciprocalreviews/reciprocalapp/issues/291)) When a **change of authors** is proposed, tell its editor and the other authors; tell the authors when it is decided, and anyone it removes. The emails never include the reason or the reply, which are read on the paper's page. None can be silenced.
- [x] ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34)) When an **exchange rate** is proposed, tell every other minter of both currencies, and tell them again when it is approved, declined, withdrawn or ended, with the note or reason given. Minters who have not answered a proposal are reminded after a week and weekly after that. None of these can be silenced: a proposal waits on every minter, so one who never hears of it holds it open for the rest.
- [x] ([#35](https://github.com/reciprocalreviews/reciprocalapp/issues/35)) When a **merger** is proposed, tell every other minter of both currencies, remind those who haven't answered weekly, and tell them if it is declined or withdrawn. When it completes, tell the minters, tell every scholar who held the retired currency what they held and what they hold now, and tell each moved venue's admins the prices that changed. None can be switched off: each is a decision waiting on the reader or a change to what they hold or charge.
- [x] When a scholar is made or unmade a **minter**, a **venue admin**, or a **steward**, tell them. Each is authority — over a currency's supply, a venue's operation, or the platform — and acquiring or losing it happened in silence.
- [x] When a scholar is **seated in a role directly**, by whoever staffs it after confirming they agreed, tell them. The new-volunteer notice is suppressed for that path (it is the seater's own action) and `RoleInvite` only fires where there is an invitation, so the person acquiring the commitment was the one party who heard nothing.
- [x] When a scholar sets a name with the **same words as an unmatched imported name**, ignoring case, accents, punctuation and order, tell whoever could match it: the venue's admins and top-role holders, and whoever approves that role on the submission, never an author of it or anyone conflicted on it. It is one email per venue listing each name, role and submission count, and it only says the name matches, because a name is not an identity. It fires whenever a name is set, not only at signup, since most people who sign up by email have no name until they add one. Optional, on by default.
- [x] When a **role is deleted**, tell its volunteers: their volunteer records go with it, and nothing on their profile afterwards would explain where the role went.
- [x] When **roles are reordered** so that a different role becomes priority 0, tell that role's holders. Priority 0 is not a label — its holders are the venue's editors.
- [x] When an editor **closes a submission out** and records someone's work as not done, tell them their assignment was removed without payment, naming the editor so they can reply if they did finish it. It is consequential, since it ends their chance of being paid for the work.
- [x] When a submission is **refunded and removed**, email every author who was charged for it, saying what came back. It cannot be silenced: money moved, or a charge they were asked to approve disappeared.
- [x] When a `Submission` is **marked done**, email its authors. The reviewers already heard, as each was compensated; the authors did not — and a done submission is the precondition for thanking reviewers, so that feature had no trigger.
- [x] When a submission is **claimed** by an editor, tell the venue's other editors, who were told it needed one. Otherwise two editors can each set out to claim the same paper.
- [x] When a **submission's manuscript ID changes**, tell its seated editors, other than whoever changed it, the old and new IDs, since payments and compensation requests are matched by that ID.
- [x] When an **offer to review** arrives on a submission, tell whoever holds the role that approves it **on that submission**, such as its Associate Editor, and no one else. Not every editor and admin of the venue, since a notice about a paper one has no seat on is mail about someone else's work, and enough of it buries the offers that are yours to answer. If nobody is seated in the approving role, **nobody is told**. It used to fall back to the submission's editor and then the venue's admins, and that mailed an editor-in-chief seated on every submission about every volunteer for any submission still waiting for an Associate Editor. An offer sets no expectation of a reply, so it can wait: it stays in the submission's pending count, where whoever seats an approver will find it. A role that takes offers with no approving role configured therefore sends no offer mail at all.
- [x] When a scholar **requests compensation** for work on a submission, tell whoever holds the role that approves it **on that submission**, as for an offer, and only them. Unlike an offer, though, a request is pay owed for finished work, and it must reach someone: if nobody is seated in the approving role (or the one seated is an author, is conflicted, or is the requester), tell the submission's editor, and if there is none, the venue's admins. The email names who asked, the role, and the submission (by manuscript ID and title), and quotes their note only if they wrote one. It links to the submission's page, which shows approvers who has requested compensation and who has already been compensated, since someone else may answer first. The email says which of these it is, so an editor or admin can tell a request that is theirs from one that only fell to them, and the weekly reminder counts each kind separately.
- [x] When a venue's editor **asks a role's volunteers to volunteer**, tell them. This is the one notice a person composes rather than an event triggering, and it is the counterpart of the offer notice above: that one tells a venue somebody answered, and this one is the venue asking. It is **N private copies, never one shared thread** — the opposite of the new-volunteer notice, and for a stated reason: its readers are the reviewers of a venue, who have no business learning each other's addresses, whereas a welcome is meant to converge into one conversation. Its `Reply-To` is the **sender's own** address, so answering it reaches the editor who wrote it rather than the stewards; an editor who has verified no contact address cannot send one at all, because a personal letter nobody can answer is worse than none. The message names the venue's own word for the sender's job ("Editor", "Area Chair", "Associate Editor") and the role the reader volunteers for, so it is clear both who is asking and why they were asked. On by default: it is infrequent, it comes from a venue the scholar chose to volunteer for, and it is about the very work they volunteered to do — the notices that ship off are the ones too frequent to impose, and a venue asking for offers a few times a cycle is not one of them.
- [x] When a **conflict** is declared, tell the venue's editors, other than its authors and anyone conflicted on it: a candidate has left the pool for that paper. Off by default.
- [x] When a role invitation is **answered**, tell the venue. This was deliberately silent on the reasoning that the people told would be the ones who sent it — but sending an invitation and learning whether it was taken up are days apart.
- [x] When a volunteer **pauses or resumes**, tell the venue's editors — capacity news for whoever is assigning papers this week. Off by default.
- [x] When a venue is **switched off or becomes active again**, tell its editors and admins. `VenueApproved` fires at approval, which is explicitly not the moment a venue launches.
- [x] When a role's **compensation changes**, tell the people who hold it.
- [x] When a venue's **web address changes**, tell its editors and admins: every link already pasted into a reviewing platform's templates stops resolving, and they are the people who pasted them.
- [x] When someone **supports a proposal**, tell the editors it named. Stewards weigh community support, and the people it was made for could not see it accumulating.

### Thanking reviewers

Authors often have no low-friction way to thank reviewers for their work. RR lets an author of a **done** submission write a single short note of thanks to the people who reviewed it ([#22](https://github.com/reciprocalreviews/reciprocalapp/issues/22)). Because reviewing is normally anonymous — authors generally cannot see or distinguish individual reviewers — the note is addressed to the submission as a whole and delivered to all of its reviewers; the author never learns who they are. To keep the channel about gratitude rather than rebuttal, a venue admin or editor reviews each note before it is shared (a venue setting, on by default, that a venue may turn off), and may decline it with a reason. This is intentionally **text only**: token "tipping" ([#62](https://github.com/reciprocalreviews/reciprocalapp/issues/62)) was considered and set aside, because anonymity makes targeting individual reviewers unreliable and tokens introduce collusion and currency-integrity risks.
