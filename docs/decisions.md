# Owner Decisions (ADRs)

The owner's Architecture Decision Records (ADRs), newest first. Only the owner
approves changes to this file (`.github/CODEOWNERS`), so agents cannot add or
change a decision on their own. A pull request that records or updates a
decision edits this file and waits for the owner. Where the build is now lives
in [STATUS.md](../STATUS.md); the full plan and history are in
[PLAN.md](../PLAN.md).

## How Decisions Are Recorded

- **Single authority:** This file is the only owner-protected decision record
  for Open Convo. Do not create parallel decision logs.
- **What gets an ADR:** Record structural, hard-to-reverse choices (trust
  boundaries, data ownership, sync architecture, cross-repo contracts,
  free-vs-paid boundaries, and approval rules). Leave minor workflow tweaks and
  one-off feature plans in their plan files or pull requests.
- **Who accepts:** Agents may draft an ADR; only the owner accepts it.
- **Status lifecycle:** Mark replaced entries `Superseded by ADR-NNN` or
  `Updated by ADR-NNN` in both the index and the entry header so agents never
  follow replaced rules. Never delete prior history.
- **Format for new entries (ADR-037 onward):** `Status`, `Date`, `Context`,
  `Decision`, `Consequences`, and `Revisit when`.

## Status Index

| ID | Date | Status | Topic |
| --- | --- | --- | --- |
| ADR-039 | Dec 4 | Active | Progressive passive/active approval model with code-enforced Mode 2 floor |
| ADR-038 | Dec 4 | Active | Zero-AI standalone modules and clean OpenConvo separation |
| ADR-037 | Dec 4 | Active | ADR format and status index inside `docs/decisions.md` |
| ADR-036 | Nov 16 | Active | Agent wire MCP mailbox and Cam token exception |
| ADR-035 | Nov 1 | Active | Fewer GitHub approvals (rules files merge on owner yes) |
| ADR-034 | Nov 1 | Active | 1Password service account read/write for True Convo AI vault |
| ADR-033 | Oct 31 | Updated by ADR-034 | 1Password True Convo AI vault boundary for agent keys |
| ADR-032 | Oct 27 | Active | Gemini runs on Google AI Studio API key (replaces Code Assist) |
| ADR-031 | Oct 27 | Updated by ADR-035 | Plans in docs/plans/ merge on owner yes in Claude thread |
| ADR-030 | Oct 26 | Active | GrokBot joins as independent reviewer (60m fresh-Claude fallback) |
| ADR-029 | Oct 25 | Active | Back end and agent hosts (minimal server, exe.dev builders VM) |
| ADR-028 | Oct 25 | Active | Cloud PR keeper, 20m hung-review reset, 3-round triage judge |
| ADR-027 | Oct 24 | Updated by ADR-030, ADR-032 | Outside modules: email actions preview, tasks, Today agenda |
| ADR-026 | Oct 23 | Superseded by ADR-032 | Gemini Code Assist as impartial reviewer |
| ADR-025 | Oct 23 | Active | Mac builds/tests run one at a time; cloud agents uncapped |
| ADR-024 | Oct 23 | Updated by ADR-028 | Hung Codex reviews auto-restart once per commit |
| ADR-023 | Oct 23 | Updated by ADR-030, ADR-032 | Codex builds email sorting and calendar merge engines |
| ADR-022 | Oct 23 | Updated by ADR-028, ADR-030 | One bot account per role, coordinator owns auto-merge, 5 modules |
| ADR-021 | Oct 22 | Active | Day-one proof, Apple/CloudKit launch scope, open-core trademark |
| ADR-020 | Oct 21 | Updated by ADR-022 | Scale-up plan, nightly Test rebuild, 8 AM owner list |
| ADR-019 | Oct 21 | Active | Pi Durable accepted as experimental step-6 multi-agent base |
| ADR-018 | Oct 21 | Superseded by ADR-022 | PR steward auto-merge permission |
| ADR-017 | Oct 21 | Updated by ADR-022, ADR-030 | Codex-built modules require independent Claude review |
| ADR-016 | Oct 20 | Active | Sage follows MOSAN lab-notebook pattern |
| ADR-015 | Oct 20 | Updated by ADR-022, ADR-028, ADR-031, ADR-035 | Merge gate switched on for main |
| ADR-014 | Oct 19 | Updated by ADR-022, ADR-028 | GitHub coordination rules across Claude, GrokBot, Codex |
| ADR-013 | Oct 16 | Active | Step 3 local conversation Retry rule and qwen3:8b default |
| ADR-012 | Oct 16 | Superseded by ADR-020, ADR-022 | Limit of two outside modules at a time |
| ADR-011 | Oct 15 | Updated by ADR-021 | Foundations set and module umbrellas established |
| ADR-010 | Oct 15 | Active | Two mandatory review questions on every change |
| ADR-009 | Oct 15 | Active | Build merge gate and protect main and docs/decisions.md |
| ADR-008 | Oct 15 | Active | Outside builders may build standalone modules |
| ADR-007 | Oct 15 | Active | Start step 3 while owner runs step 2 trial |
| ADR-006 | Oct 14 | Active | Ember is Desk look; business material stays out of repo |
| ADR-005 | Oct 14 | Active | Dictation protection and single recovery key |
| ADR-004 | Oct 13 | Active | Step 3 runs on local model first; dispatcher waits for step 6 |
| ADR-003 | Oct 13 | Active | Wait-what explainer runs on a local model |
| ADR-002 | Oct 13 | Active | Memory lives in separate spaces |
| ADR-001 | Oct 13 | Active | Try each step in True Convo Test before the real app |

## New Decisions (ADR Format)

### ADR-039: Progressive passive/active approval model with code-enforced Mode 2 floor

- **Date:** December 4, 2026
- **Status:** Active
- **Context:** Approving every low-stakes memory, continuity suggestion, or
  routine preference with an explicit click creates approval fatigue, while
  letting an LLM's confidence score decide whether a high-stakes action can
  pass without confirmation creates a security hole (a misclassified or
  prompt-injected call could slip past a user who replies to continue the
  thread).
- **Decision:** Use a two-mode approval flow across memories, continuity, and
  routine choices, governed by three rules: (1) deterministic code, never a
  model's confidence score or user slider, enforces a hard Mode 2 (active
  confirmation required) floor for spending, privacy, sensitive personal or
  client data (health, family, finances, identity, clients, or employers),
  credentials, deletion, deployments, external sends or publishing,
  customer-facing changes, anything irreversible, permission changes, and
  CODEOWNERS-protected files (including structural ADRs in
  `docs/decisions.md`); (2) a user-controlled confidence slider tunes when
  already-classified low-risk, reversible choices outside that floor (including
  routine non-sensitive personal memories, preferences, and continuity
  suggestions) use Mode 1 (pre-selected choice accepted passively on thread
  continuation) versus Mode 2; (3) Mode 1 requires an explicit opt-in per
  category as a visible standing rule that can be switched off, displays a
  visible receipt whenever continuation passively accepts a choice, and
  provides one-click Undo. The owner's yes: "agreed. next step: 1" (Dec 4,
  2026, Antigravity TCA Prime thread).
- **Consequences:** Reduces friction for routine low-risk memories and
  continuity updates while preserving [docs/foundations.md](foundations.md)
  Principle 1 ("Silence is never consent" for risky or irreversible actions)
  and Principle 12 (enforced boundary rather than prompt obedience).
- **Revisit when:** The Decision Inbox and memory/continuity UI ship in step 5
  and need concrete per-category slider defaults tested with real use.

### ADR-038: Zero-AI standalone modules and clean OpenConvo separation

- **Date:** December 4, 2026
- **Status:** Active
- **Context:** Current LLMs fail unpredictably on unsupervised background work,
  and users who build software with Open Convo need confidence that their tools
  keep running if they switch AI off or leave True Convo. Most `packages/`
  engines already run without AI, while hardcoded True Convo branding in
  `OPEN-CONVO` and mixed free/paid runtime code in `CONVO-CORE` still hinder a
  clean standalone fork.
- **Decision:** Keep three architectural boundaries in place as building
  continues: (1) every user-facing engine in `packages/` stays deterministic
  and runnable with zero AI and zero TCA runtime dependency; (2) any optional
  runtime model call sits behind a narrow, swappable interface so unplugging AI
  leaves the deterministic software working; (3) complete brand-overlay
  extraction out of `OPEN-CONVO` and separate free OS runtime primitives from
  paid factory code in `CONVO-CORE` (tracked as parked rank 10 in
  `CONVO-CORE/BOARD.json`, after Join slices 1-2). Do not build a standalone
  export tool before step 6. The owner's yes: "I agree with your recommended
  actions & plans" (Dec 4, 2026, Antigravity TCA Prime thread).
- **Consequences:** Reinforces [docs/foundations.md](foundations.md) Principle
  18 and Product Shape. Clean exit becomes a real technical property rather
  than policy only, so paid retention relies on ongoing signed releases, OS and
  provider maintenance, safety tooling, and turnkey white-label modules.
- **Revisit when:** Step 6 (user-built software) starts and needs a formal
  standalone export contract.

### ADR-037: ADR format and status index inside `docs/decisions.md`

- **Date:** December 4, 2026
- **Status:** Active
- **Context:** `docs/decisions.md` reached 36 chronological entries where newer
  decisions replaced or modified earlier ones inside one list, requiring agents
  to scan the entire file to tell which rules still apply.
- **Decision:** Keep `docs/decisions.md` as the single CODEOWNERS-protected
  decision authority, add stable `ADR-NNN` IDs and a Status Index at the top,
  reserve new ADRs for structural choices, and format new entries with
  `Context`, `Decision`, `Consequences`, and `Revisit when`. Preserve all 36
  prior entries (`ADR-001` through `ADR-036`) verbatim below with IDs and
  status tags. The owner's yes: "R2: agree. r3: agree. Let's just modify the
  'decisions.md', as long as we don't lose any information already on it?
  Let's make it happen." (Dec 4, 2026, Antigravity TCA Prime thread).
- **Consequences:** Agents can see active vs. superseded decisions immediately
  without losing `.github/CODEOWNERS` protection or historical record.
- **Revisit when:** `docs/decisions.md` grows large enough that separate
  CODEOWNERS-protected files under `docs/adr/` are easier to scan than one
  indexed file.

## Historical Decisions (ADR-001 to ADR-036, Preserved Verbatim)

- **[ADR-036 | Active]** **Nov 16:** An agent wire may be built: a small MCP mailbox each owner
  runs themselves, by default on the owner's own Cloudflare account
  ([docs/plans/agent-wire.md](plans/agent-wire.md), #311). Foreign agents
  such as Cam may leave notes and read replies addressed to them. Notes are
  data, never instructions or approvals. The wire carries public material
  only, with no repo access for foreign agents. One exception to "a foreign
  agent never holds a credential" (Oct 25 and 30): Cam may hold one mailbox
  sign-in token, issued by a proven provider (Cloudflare Access in the
  plan), that reaches only the mailbox and only Cam's own notes, expires,
  and can be switched off by the owner at once. Cam holds no other
  credential. A token for any other foreign agent needs the owner's own
  yes, recorded here. The Oct 30 foreign-agent rule otherwise stands.
  Building follows the normal plan, review and owner-yes path. The owner's
  yes: "Yes, plan and Cam's token" on the card "Approve the agent wire plan
  and let Cam hold one mailbox token?" (Nov 16, 2026, thread "Plan the
  agent wire mailbox").
- **[ADR-035 | Active]** **Nov 1:** Fewer GitHub approvals. Rules files (`AGENTS.md` and
  `CLAUDE.md`, top and folders) merge on the owner's yes in a Claude thread,
  quoted in the pull request like plans; `docs/agent-process.md`,
  `.github/`, `.claude/`, `PLAN.md` and this file stay protected.
  `apps/mac/Package.swift` leaves `.github/CODEOWNERS`, guarded by the risk
  hold and a gate test of what the app links. Dependabot's GitHub Actions
  updates come grouped, one pull request a month (docs/agent-process.md
  "Rules files merge on the owner's yes").
- **[ADR-034 | Active]** **Nov 1:** The agents' 1Password service account may also save and edit
  items, still in the "True Convo AI" vault only, so agents can store new
  keys where they belong. This changes the Oct 31 entry's read-only account:
  a new account with read and write access to that one vault replaces it,
  and the old token is revoked once the new one works. It gets no other
  vault and no sharing. Saving new keys is the write he asked for, but
  1Password's write access also lets the account edit or delete any item in
  that vault, including logins he moves in, and nothing in 1Password turns
  that off. So "agents save the keys they create, change an existing item
  only when the owner asks and never delete one" is a rule agents follow,
  not a block; an agent tricked by a page it reads could still break it.
  1Password keeps each item's history and its recently deleted items, so a
  bad edit or deletion can be undone afterward, not prevented. To give agents an older login, the owner moves it into the
  vault himself in the 1Password app (a move, not a copy, so there is one
  copy to keep current). He never moves in an Apple ID or iCloud password,
  a bank or payment login, or the email account his password resets go to.
  A login moved in with its one-time code lets agents pass that two-factor
  check without him, so he moves such a login only when he wants that.
- **[ADR-033 | Updated by ADR-034]** **Oct 31:** On the owner's Mac, the agents that build True Convo (Claude,
  Codex, Gemini and the like) get keys from 1Password, which he already
  pays for. True Convo's own keys, such as its model adapters' keys, stay in
  Keychain as its design notes say. The keys sit in his existing vault named "True Convo
  AI". Agents reach it only through a 1Password service account that can
  read that one vault and nothing else, so 1Password itself blocks them
  from his other vaults, his personal logins and his 2FA codes. Inside that
  vault, 1Password blocks nothing: agents can read every item in it. So
  anything agents must not read stays in another vault. That includes any
  Apple ID or iCloud password, app-specific ones too. This is a rule about
  what gets stored, not a block, so he checks the vault for such items
  before the service account is created. The service account's token is
  kept in Keychain on his Mac. Agents read that vault without asking him
  each time; he accepted that trade on November 1 in exchange for
  1Password enforcing the one-vault limit. Agents never use the 1Password
  app link, because that signs in as the owner and reaches every vault. If
  his plan has no service accounts, agent keys stay in Keychain. Cloud
  agents and the builders' VM get no 1Password access. Keychain stays an
  approved store until each agent's setup moves over, and a key leaves
  Keychain only after the agent that uses it reads it from 1Password.
- **[ADR-032 | Active]** **Oct 27:** Gemini runs on the owner's own Google AI Studio API key, with
  billing on, under a monthly budget he sets: Google ended Gemini
  subscription sign-in for the old Gemini CLI and the Gemini Code Assist
  GitHub app for individual and Google AI Pro and Ultra accounts on June 18,
  2026. On the builders' VM the key sits in exe.dev's Integrations, and on
  his Mac in Keychain. Google's subscription-backed replacement, the
  Antigravity CLI, is to be tried next for interactive use. This replaces
  the Oct 23 entry's Gemini Code Assist reviewer and `/gemini review`: until
  a Gemini review workflow is planned and approved, GrokBot and a fresh
  Claude are the independent reviewers (AGENTS.md "Independent reviews").
- **[ADR-031 | Updated by ADR-035]** **Oct 27:** Plans in `docs/plans/` merge on the owner's yes in a Claude
  thread, not a GitHub approval: `docs/plans/` leaves `.github/CODEOWNERS`,
  and the plan's pull request quotes his yes before auto-merge goes on. A
  later change to a requirement, builder rule, limit or finish line needs a
  new yes. Rule files, `PLAN.md` and this file stay protected (AGENTS.md
  "Plans merge on the owner's yes").
- **[ADR-030 | Active]** **Oct 26:** GrokBot (Cursor) joins Gemini as the independent reviewer of
  Claude-built and Codex-built pull requests, so the reviewer can run a
  different model from the builder; the first review of the latest commit
  from either counts. The coordinator asks GrokBot once per commit to post
  one review comment and push nothing. If neither has reviewed 60 minutes
  after the push or the request, a fresh Claude review stands in. GrokBot
  never reviews GrokBot's work, and Codex still reviews it. Gemini isn't
  posting reviews yet. Plans that name Gemini accept a GrokBot review in
  its place (AGENTS.md "Independent reviews").
- **[ADR-029 | Active]** **Oct 25:** Back end and agent hosts
  ([docs/design-notes/back-end-and-agent-hosts.md](design-notes/back-end-and-agent-hosts.md)).
  True Convo runs almost no server of its own: CloudKit, Apple push and
  StoreKit cover sync, wake-ups and billing at launch. The project's only
  servers form one public side: first the front porch for the Meta AI
  connector and a Messenger bot, later phone callbacks and a public
  marketplace. The public and private sides never share a store. The public
  side is prototyped on its own VM with no credentials (never on the
  builders' VM) and runs for real on a serverless host, each piece with its
  own plan. For the agents that build True Convo, the owner approves one
  exe.dev builders' VM, which he signs up for and pays himself, so any
  model's agent can work while his Mac sleeps. Its first jobs are his local
  Codex CLI jobs and the Gemini CLI, both as `cloudwork-bot` with their own
  classic `repo`-only token (no `workflow` scope, as in the merge gate),
  kept in exe.dev's Integrations so the VM never reads it, not exe.dev's
  own GitHub bot. Only if that fails, a file readable only by the VM's user
  is an approved exception to Keychain-only storage. Mac and iPhone builds
  stay on the Mac.
- **[ADR-028 | Active]** **Oct 25:** More work per dollar, without the owner or his Mac awake.
  The PR keeper moves to the cloud, counts a Codex review as hung after 20
  minutes instead of 60 (restarting it at its next hourly run), updates a pull request from `main` only once it is
  otherwise ready to merge, and relays Codex findings on GrokBot pull
  requests to the builder with an `@cursor` comment. After three Codex
  rounds, builders fix only P0 and P1 findings and leave P2 and P3 to the
  triage judge, unless no verdict arrives within two hours; Codex keeps
  raising a finding left for the judge until the judge rates it (AGENTS.md
  "Review Guidelines" and "Coordinating On GitHub").
- **[ADR-027 | Updated by ADR-030, ADR-032]** **Oct 24:** Next outside modules: the email actions preview (Codex builds
  through the local Codex CLI, Gemini reviews), the tasks and reminders
  engine (GrokBot team A) and the Today agenda (GrokBot team C, after #112),
  both reviewed by Codex. Plans: `docs/plans/email-actions-preview.md`,
  `tasks-engine.md` and `today-agenda.md`.
- **[ADR-026 | Superseded by ADR-032]** **Oct 23:** Gemini Code Assist is the impartial reviewer (installed on
  open-convo Oct 23). Codex reviews GrokBot's work; Gemini reviews Codex's
  and Claude's, and Codex never counts as the independent review of its own
  work. Gemini is advisory to start: critical and high findings count as P1,
  medium as P2, fixed or answered before auto-merge goes on; no required
  check reads it yet. Until it posts reviews, a fresh Claude review stands
  in. Claude-built and Codex-built pull requests open with auto-merge off;
  the coordinator switches it on once the independent review and any plan
  check are clean on the latest commit.
  Agents ask for `/gemini review` only from `cloudwork-bot` (AGENTS.md
  "Review Loop"). Open: Argon through the Gemini CLI or an API key kept as a
  repository secret, and whether Gemini becomes a required check.
- **[ADR-025 | Active]** **Oct 23:** Mac app builds and full Mac test runs on the owner's Mac go one
  at a time, and no stress or load testing there without his OK. Agents run
  on their own servers, so there is no cap on how many work at once; True
  Convo's old two-heavy-sessions limit doesn't apply here (AGENTS.md
  "Limits").
- **[ADR-024 | Updated by ADR-028]** **Oct 23:** Hung Codex reviews restart by themselves. Codex's review of
  #120 hung twice ("running" with no result) and an empty commit restarted it
  both times, so the PR keeper now does that once per commit when a review
  hangs (AGENTS.md "Coordinating On GitHub"). Codex may also use the owner's
  credits for reviews after a rate limit (owner's Codex setting).
- **[ADR-023 | Updated by ADR-030, ADR-032]** **Oct 23:** Codex builds two standalone engines from the public launch
  set as an outside builder: email sorting
  ([docs/plans/email-sorting-engine.md](plans/email-sorting-engine.md)) and
  calendar merge
  ([docs/plans/calendar-merge-engine.md](plans/calendar-merge-engine.md)).
  Gemini Code Assist reviews them (Codex never reviews its own work), and
  the coordinator checks each pull request against its plan. The plans'
  owner questions are still open; builders use the recommended answers
  unless the owner changes them before the code pull request merges.
- **[ADR-022 | Updated by ADR-028, ADR-030]** **Oct 23:** One account per role. `CloudworkSystems` is the owner's alone;
  every agent, Claude scheduled task and app connection that writes to GitHub
  uses `cloudwork-bot` (one bot for all agents; Codex keeps its own app and
  the repo's GitHub Actions workflows post as `github-actions[bot]`), and
  each marks its work with an `agent:` label and a sign-off line (AGENTS.md
  "Accounts And Provenance"). The PR steward no longer runs planning checks
  or switches on auto-merge; the coordinator does both, including where older
  plans name the steward, and for Codex-built work only after Claude's review
  of the latest commit is clean.
  Codex reviews every pull request on each push by itself, so no agent asks
  for reviews from the owner's account. Outside-builder pull requests merge
  by auto-merge after the coordinator's plan check, with no owner click.
  Agents may show the owner the exact `owner-accepts-findings` line but never
  post it. The coordinator is the Claude thread "261012 OC Coordinator" (the
  planning session in earlier decisions); AGENTS.md "Who Does What" gives
  every agent its one job. Up to five outside modules at a time (was three):
  GrokBot's teams plus Codex as a builder, each from its own plan.
- **[ADR-021 | Active]** **Oct 22:** Day one and public launch (owner interview, planning session
  `OC-261022-plan-day-one-and-sync`). The day-one proof is a ChatGPT-style
  chat that works on a local model plus tasks and productivity as its first
  real job. Public launch needs the Mac and iPhone with private sync;
  Apple-only (CloudKit) at launch, Windows and Android later. The iPhone app
  and sync move from after step 5 to a parallel line starting now; its first
  slice is the standalone sync core ([docs/plans/sync-core.md](plans/sync-core.md)),
  built by the next free GrokBot team. Open Convo stays truly open source;
  the True Convo name is protected by trademark, so copies that aren't a
  subscriber's can't use it; "Powered by True Convo" in forks is deferred.
  A module joins the core once it runs on the user's own keys or local
  models at almost no ongoing cost to the project. Pricing and the business
  plan stay out of this repo. The owner's starting tasks list, in order:
  checklists (household lists engine), habit grid, email triage across
  several inboxes, one combined calendar (later on a family wall display),
  and start-on-iPhone, continue-on-Mac. Every user gets the whole harness,
  which also teaches building their own local apps. The multi-level
  white-label tiers from October 15 stay on top of the flat subscription.
  Launch scope: chat, checklists, habit grid, iPhone-to-Mac continuity, a
  read-only Personal calendar, and email sorting only (local model); email
  actions follow right after launch, each asking first with a preview
  (foundations principle 1; the owner asked for standing rules, which stay
  limited to sorting unless he changes that principle); the family calendar,
  voice to calendar and wall display stay at step 11. Building apps for users
  comes after launch with step 6, and public copy says it is coming.
- **[ADR-020 | Updated by ADR-022]** **Oct 21:** Scale-up plan approved ([docs/plans/scale-up.md](plans/scale-up.md)).
  Up to three outside modules at a time, each with its own builder or builder
  team; modules waiting only on review fixes don't count. None is waiting
  only on review fixes today: the habit grid merged as #74 and the
  household lists fixes merged as #71, both on October 21. GrokBot's three teams build annotation
  rounds (team A), Site Engine "what will change" (team B) and the
  visibility report (team C), each from its own plan, which has its own plan
  pull request, with Codex reviewing. Two Claude building lanes run now (main step; Desk and
  dogfooding), with an infra lane added after the auto-update job merges.
  Standing approval to rebuild True Convo Test on the owner's Mac when it is
  idle and the Test app isn't running: Test app only, built from `main`, old
  build kept if a build fails, in a window from 2 to 6 AM Eastern.
  Narrowing the Mac app's protected paths is approved in principle but
  deferred to its own plan, written when the refactor is ready; until then
  all current CODEOWNERS protection stays as it is, and nothing unprotects
  any Mac file. Agents add approvals to one daily "Needs the
  owner" list instead of pinging, which the owner reads at 8:00 AM Eastern;
  urgent items still come in chat. The rebuild and the daily list each run
  as a scheduled task on the owner's Mac.
- **[ADR-019 | Active]** **Oct 21:** Pi Durable (MIT, from the makers of Pi) is the foundational
  multi-agent framework for step 6, accepted as experimental: pinned to an
  exact version, reached only through Open Convo's own thin layer, attribution
  headers off, storage in the owner's protected space, and every tool marked
  safe or unsafe to run twice (docs/design-notes/durable-agents.md).
- **[ADR-018 | Superseded by ADR-022]** **Oct 21:** The PR steward counts as part of the planning side: after its
  own passing planning check on an outside builder's pull request, it may
  switch on auto-merge, and it may post the `@codex review` fallback when a
  builder can't start a Codex review. It still never merges, approves or
  changes code.
- **[ADR-017 | Updated by ADR-022, ADR-030]** **Oct 21:** For Codex-built modules, the planning session or the PR steward
  switches on auto-merge only when Claude's review of the latest commit has
  no open P1 or P2 (fixed, or explained as not applying; P3s don't block);
  until then auto-merge stays off. Claude's review counts only for the commit
  it reviewed: whoever pushes a commit that changes the content switches
  auto-merge off until Claude reviews the new head; an update from `main`
  that leaves the pull request's own changes the same needs no new review.
  Any session that finds an open P1 or P2 in Claude's review may switch
  auto-merge off and comment why. (Claude's review
  doesn't gate the merge yet, so otherwise a Codex-built pull request could
  merge before Claude looks at it.)
- **[ADR-016 | Active]** **Oct 20:** Sage follows the lab-notebook pattern from the MOSAN research
  agent (Sagnelli et al.): a notebook per run, separate roles (analyst,
  proposer, critic, doer with a step budget, checked summarizer), a weighted
  memory of what worked, and borrowed hints that stay provisional and inside
  their memory space (docs/design-notes/sage.md).
- **[ADR-015 | Updated by ADR-022, ADR-028, ADR-031, ADR-035]** **Oct 20:** The merge gate is on for `main` (scratch tests passed).
  Builders open pull requests as `cloudwork-bot`. Until the bot has Codex
  access, the session that opened a bot pull request asks for each Codex
  review from the owner's account (option 2; a Codex account for the bot is
  to be tried later). Docs and plans get a Codex review, and after its
  findings are folded in, a clean follow-up review of the latest commit
  before the gate merges them. Letting the gate accept a plan's designated
  reviewer in place of Codex (Claude for Codex-built modules) is planned and
  needs the owner's approval before it's built; until then, Codex's review still gates Codex-built pull requests and Claude also
  reviews them, so no agent's review is the only one on its own work. Outside
  builders don't switch on auto-merge; the planning session does after its
  plan check passes. Main-build authors switch it on when they open a pull
  request.
- **[ADR-014 | Updated by ADR-022, ADR-028]** **Oct 19:** Agents coordinate on GitHub: verdicts are posted on the pull
  request; GrokBot watches open-convo pull requests, reports to the owner and
  sends fixes only to its own builders for pull requests it launched; no agent
  merges or approves; the planning session starts Codex reviews a builder
  can't (the PR steward too, from Oct 21; AGENTS.md "Coordinating On GitHub").
- **[ADR-013 | Active]** **Oct 16:** Step 3 local conversation: Retry puts the cut-off message back
  in the message box and the owner presses Send (nothing resends on its own);
  the Claude entry stays out of the model picker until the Claude Code adapter
  works; the default local model is `qwen3:8b`.
- **[ADR-012 | Superseded by ADR-020, ADR-022]** **Oct 16:** Up to two outside modules at a time, each with a different
  builder: GrokBot builds Site Engine (Codex reviews); Codex builds the
  household lists engine in its cloud (a Claude session reviews); the habit
  grid engine starts when either finishes.
- **[ADR-011 | Updated by ADR-021]** **Oct 15:** Foundations set ([docs/foundations.md](foundations.md)). Claude Code adapter,
  then Canvas/Atlas/Navigator, right after step 3; iPhone capture app right after step 5; modules
  group under umbrellas (Personal, Family, Business, Creator, Code, Agents).
- **[ADR-010 | Active]** **Oct 15:** Every review asks two questions of each change: does it break a
  rule of this system, and does it fix a problem the owner actually has
  (AGENTS.md Review Loop; approved by merging #43).
- **[ADR-009 | Active]** **Oct 15:** Build the merge gate (one shared write-only bot account for
  the builders, enforced checks, auto-merge). `main` is protected from now on.
  Owner decisions move to this file, which only the owner approves.
  No interim "agents merge docs after Codex's 👍"; wait for the gate.
- **[ADR-008 | Active]** **Oct 15:** Outside builders may build standalone modules (AGENTS.md).
  First: Site Engine's standalone slice, GrokBot builds and Codex reviews.
- **[ADR-007 | Active]** **Oct 15:** Start step 3 now; the owner runs the step 2 trial when he's home.
- **[ADR-006 | Active]** **Oct 14:** Ember is the Desk's look. Business material stays out of this repo.
- **[ADR-005 | Active]** **Oct 14:** Dictation protection: words first, app-only reading, one recovery
  key for everything. Accepted the known limit noted on #30.
- **[ADR-004 | Active]** **Oct 13:** Step 3 runs on a local model first; the model-based dispatcher
  waits for step 6.
- **[ADR-003 | Active]** **Oct 13:** The "Wait—what?" explainer runs on a local model.
- **[ADR-002 | Active]** **Oct 13:** Memory lives in separate spaces (Personal, one per business,
  later Family).
- **[ADR-001 | Active]** **Oct 13:** Try each step in True Convo Test before the real app.
