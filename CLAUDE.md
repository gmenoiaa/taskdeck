# TaskDeck — notes for Claude

Native macOS app (SwiftUI, Swift Package Manager). There is **no Xcode project**: do not create
one, and do not run `xcodebuild`.

## Build and install locally

```bash
./build.sh --install --open
```

That is the only command needed: it builds the release binary, bundles `TaskDeck.app` in
`build/`, stamps the real SDK version (without it macOS runs the app in compatibility mode and
the Liquid Glass design is lost), signs it, copies it to `/Applications` and relaunches it.
`./build.sh` alone only produces `build/TaskDeck.app`.

Things to know:

- `--install` ends the running app with `pkill`, which skips the quit handler, so **a running
  timer keeps running** across the install and counts the few seconds the app was closed. Only a
  normal Quit stops timers (`willTerminate` calls `stopAll`).
- Signing uses the first "Apple Development" or "Developer ID Application" certificate found, so
  the Keychain's "Always Allow" survives rebuilds. Without a certificate it falls back to ad-hoc
  and macOS asks for the Keychain password after every build. Override with `CODESIGN_IDENTITY`.
- `--install` refuses when the branch is behind `origin/main`: an older app saves `data.json`
  without the fields it does not know, so it silently drops newer settings. Merge or rebase on
  main first; `ALLOW_BEHIND_MAIN=1` overrides only when losing those fields is acceptable.
- `./scripts/make-icon.sh` regenerates the app icon.
- A build from source takes its version from the latest `v*` tag (0.0.0 with none) and is marked
  local (`TDLocalBuild`): it never updates itself, and checks only from "Check for Updates…".
  `VERSION=1.2.0 BUILD=7 ./build.sh` builds as a release instead.
- `swift build` alone is enough to check that the code compiles, but the app in `/Applications`
  is only updated by `./build.sh --install` or by the updater.

## Releases and updates

- Pushing a tag like `v1.2.0` runs `.github/workflows/release.yml`. It runs `swift test`, then
  `./build.sh` with `VERSION` from the tag and `BUILD` from the run number, then
  `./scripts/make-dmg.sh`. It publishes a GitHub Release with `TaskDeck.dmg` and `TaskDeck.json`
  (version, build, data version, minimum macOS, SHA-256). There is no notarisation, so a
  downloaded dmg needs Privacy & Security → Open Anyway on its first open on each Mac.
- CI signs with the same Apple Development certificate as `build.sh` on the user's Mac, from the
  Actions secrets `SIGNING_CERTIFICATE_P12` (base64 of a `.p12` export) and
  `SIGNING_CERTIFICATE_PASSWORD`. Without them the workflow stops; it never publishes an ad-hoc
  build. Export the certificate that `build.sh` picks (the first in
  `security find-identity -v -p codesigning`): another one changes the designated requirement, and
  installed copies then refuse the update.
- The updater (`Updater.swift`) checks the latest release a minute after launch and every six
  hours. It never offers an older version, or one whose data version (`schema`) is lower than
  `SyncSchema.current`. Before anything is installed:
  1. the dmg's SHA-256 must match `TaskDeck.json`;
  2. the app in it must have the same bundle id, version and build as `TaskDeck.json`;
  3. it must meet the running app's own designated requirement (same certificate).
  An ad-hoc signed copy cannot update itself.
- Installing quits normally (so timers stop and data saves as on Quit); a `/bin/sh` helper waits
  for the app to exit, swaps the bundle and reopens it. "Install without asking" waits until no
  timer runs on this Mac. The two update settings are per Mac, in `UserDefaults`, not in
  `data.json`.
- `TASKDECK_UPDATE_FEED=<path to a TaskDeck.json>` points the updater at a local feed instead of
  GitHub, to test an update without publishing. Launch with
  `open --env TASKDECK_UPDATE_FEED=… /Applications/TaskDeck.app`.

## Verifying

Always build before saying something works. You cannot see the screen: the user sends
screenshots. State plainly which parts you did not verify visually, and never claim that a
Redmine, Jira, GitHub or Claude API call succeeded unless it actually ran.

## Code conventions

- `@Observable @MainActor AppStore` holds everything; views read it from the environment.
- Persistence: `~/Library/Application Support/TaskDeck/data.json` via `AppStore.Snapshot`. Every
  new persisted field is **optional in `Snapshot`** with a default, so old files still load, and
  must be added to both `load()` and `save()`.
- Records sync between Macs one by one (`Sync.swift`, `SyncRecords.swift`): tasks, spaces, goals,
  standup notes, columns and `SyncedSettings`. A new field is synced unless it names something on
  one Mac (a path, a Claude home, a runner, a browser, a session): then add it to `synced` and
  `keepingMachineFields` there, and keep it out of `SyncedSettings`. Raise `SyncSchema.current`
  whenever a saved field is added or changes meaning: a build never saves over a file from a newer
  version, and merging refuses copies of another version.
- Save stamps each synced record that changed since the last save (`SyncMerge.stamp`), so code
  that edits data needs no stamping of its own; it only has to call `save()`.
- A running timer belongs to the Mac that started it (`TimeEntry.machine`): stopping all, quitting
  and the away cut-off touch only this Mac's.
- Macs sync over Tailscale (`PeerSync.swift`, `PeerNetwork.swift`, `PeerProtocol.swift`): one
  signed round trip per sync, on port 47621 of this Mac's Tailscale address only. Every request
  and answer is signed with the pairing secret (Keychain `sync-secret`), with a time window, a
  random value per request and a replay check; keep all of that on any new route. The listener
  uses BSD sockets: a Network framework listener on the Tailscale address never completed its
  connections. Merged-in records are saved with the sender's stamps (`mergeIn`), never as local
  edits. `TaskDeck serve <file> [port]` and `TaskDeck sync <file> <peer>` are a data-file peer for
  testing on one Mac; run them from the installed app (`/Applications/TaskDeck.app/Contents/MacOS/TaskDeck`),
  since the firewall drops an unsigned debug build.
- Changes reach the other Macs at once, two ways. A save syncs 0.5 s later, never more than
  1.5 s after the first unsent change (`syncWait`), and skips it when a watching Mac already took
  it. And each Mac keeps a watch (`PeerWatch.swift`, `PeerRoute.watch`) on every Mac whose sync
  reply listed `PeerFeature.watch`: a signed request the other holds up to 20 s, answering when
  its records' `SyncDigest` changes; news starts a normal sync. A watch is a long poll on the
  same signed request/answer, not a kept-open socket: keep it that way, so there is one protocol
  to secure, and it still works when only one Mac can reach the other. The path is signed, so a
  sync cannot be replayed as a watch. Watches stop at sleep, a setting change or a failed sync;
  the next sync that goes through starts them again. The 120 s loop stays as the safety net.
- A sync that fails says which kind (`PeerSync.swift`): `PeerUnreachable` is a Mac that did not
  answer (asleep, off), which is not warned about once it has synced before; `PeerRefusal` carries
  the other Mac's data version, and a newer one makes this Mac look for an update at once
  (`updateForNewerPeer`). A refused connection is neither: that Mac is on without TaskDeck
  listening. The sync loop retries after 5, 15 and 30 seconds, and a wake starts it again
  (`syncAfterWake`), with the warning's ten minutes counted from the wake.
- Each Mac publishes its own sessions as the record `host:<Machine.id>` (`Hosts.swift`), which
  only that Mac writes; `applying` never takes this Mac's own from another. Other Macs' sessions
  come back as `AgentSession` with `host` set (`isRemote`): `Runners.of` returns nil for them, so
  nothing stops or removes them here, and notifications skip them. A remote Claude Code session
  opens only over SSH (`RemoteSession.swift`): a terminal here runs
  `ssh -t <tailnet name> …/TaskDeck attach <session id>`, and `AttachCommand` on that Mac reads its
  own data file (never writes it) and becomes `claude attach`. Only a session UUID crosses; never
  send paths or homes, and never let the sync channel run anything. A Mac is only asked once its
  sync reply listed `PeerFeature.attach`: an older build given `attach` would start the whole app. A queued task carries
  `runOn`, set when it enters the queue; only that Mac's queue starts it. `TASKDECK_MACHINE_ID`
  gives a test peer on the same Mac its own identity.
- "Share Screen" (`ScreenSharing.swift`), in the status bar's connected Macs balloon and under
  Settings → Sync, opens `vnc://<tailnet name>` in macOS's Screen Sharing, after trying port 5900
  so a Mac with it off gets a message naming the setting. The login is that Mac's own: never pass
  a user or password in the link, and never turn the setting on over the sync channel.
- The Start session and review sheets can start a session on another Mac (`RemoteStart.swift`):
  the task carries a `SessionRequest` (names, slug, prompt text; never a path, home or command),
  and only the Mac it names starts it, with its own settings for the space, then clears it. The
  session it starts keeps the request id (`AgentSession.request`), so a request a merge brings back
  is not started twice. Each Mac publishes its runners, agents and repository names in its host
  record (`HostState.runners`); a Mac without that list is not offered.
- An operator session reads and changes the open app's board only through `TaskDeck board …`
  (`BoardCommand.swift`), which talks to `board.sock` in TaskDeck's folder (`BoardServer.swift`):
  a Unix socket, 0600, checked against the connecting user, open only while "Let an operator
  session use the board" is on (per Mac, `UserDefaults`). The verbs are fixed in
  `BoardRequest.Verb` and that list is the limit of what an outside process may do; never add one
  that runs a command, merges, or reaches a tracker or GitHub without the user deciding it. Only
  spaces with `Project.operatorLevel` set are seen. A task goes out as `BoardTask`, never
  `TaskItem`: no notes, reminders, tracked time, paths or Claude homes (`BoardTests` lists the
  fields). The command never reads or writes `data.json`, which the app does not watch. Every
  change through the socket is written by the app in the operator log (`OperatorLog.swift`,
  `operator-log.json`, this Mac only); reads are not logged. `operatorMove` moves like the app's
  own moves: no status question, nothing sent, no timer started. `move` needs the space at
  `OperatorLevel.act`; `suggest` only shows a chip on the card, and the user's Queue is an
  ordinary `move`.
- The operator is a session like any other, started from the steering wheel in the board's
  status bar (`OperatorStatusView`), in the runner and agent chosen in Settings, Agents, Operator
  (per Mac). It runs in `operator/` beside `data.json` (`OperatorHome.swift`): a local git
  repository with no remote, holding the runbook
  (`CLAUDE.md` and `AGENTS.md`, the same text), `bin/taskdeck` and Claude Code settings that
  allow only that script. The app rewrites and commits it before each start; raise
  `OperatorHome.version` when the runbook changes, and keep every verb in it (`OperatorTests`).
  Its session and suggestions are in `operator-state.json`, this Mac only, never synced.
- An operator that stopped is got going again (`OperatorRevival.swift`, `reviveOperator` after each
  round of the session loop), per Mac, on unless turned off (`OperatorRevival.key`). Stopped is
  neither busy nor in a `board wait` for 90 seconds, as read again just before acting. First the
  fixed `OperatorRevival.message`, at most twice an hour; when its runner takes none, it is gone,
  or it stops again, its session is forgotten and `startOperator` run, at most three times in
  three hours, then a banner and nothing more. Never after the user's own Stop
  (`OperatorState.stoppedByUser`, until the next Start), never at a permission or a list of
  choices, never while the runner does not answer, and a new session only in a runner with
  `startsAlone`. `OperatorRevival.step` decides; a new case goes there with its test.
- `board wait` returns news worked out by comparing the board between looks
  (`OperatorEvents.changes`), numbered per run of the app with a cursor `<run>:<n>`. The board is
  looked at every second while a wait is open and every session-loop round while an operator
  exists; nothing is recorded when there is neither. A change the operator made itself
  (`observeOperatorBoard(quiet:)`) is not told back to it. A new kind of news is one more case
  there, never a separate notification path.
- The operator judges whether a task can start (`OperatorReadiness.swift`): `board ticket` reads
  the ticket again with its relations (`TicketRelations.swift`: Redmine relations and children,
  Jira links and subtasks, GitHub parent, sub-issues and `dependencies/blocked_by`), never saved;
  `board readiness` puts a verdict on the card, out of date once the card moves or the ticket's
  `TicketStamp` changes (`readinessStale`). `board scout` starts a read-only session
  (`OperatorScout.swift`, `SessionLaunch.readOnly`: Claude in plan mode, Codex in its read-only
  sandbox) in the space's runner, only one with `startsAlone`, behind the per-Mac setting
  `OperatorScouts.enabledKey`. A scout is not one of the task's sessions: it lives in
  `operator-state.json`, takes no queue slot, never notifies, its worktree is named `scout-…` and
  is never linked to a task (`operatorWorktreeIds`). Its answer comes back as `scoutDone`, and
  its checkout is removed, never forced, once the operator gives its verdict. Its first message
  has the ticket and the question, never the notes.
- At `OperatorLevel.work` the operator also acts (`OperatorActions.swift`): `board queue` moves a
  task it judged ready (verdict not stale) into the agents' column, within a daily budget per Mac
  (`OperatorActions.queueBudgetKey`); `board ask` sends a pull request's session the fixed
  `PullRequestAsk` message (or `TicketCommentAsk`'s, for `ask <task> comment`), never words of its own, with the `autoAskHeld` holds and the same
  `autoAsked` count as the automatic asks. At any level, `board pr` reads a pull request through
  `gh` (`GitHub.pullRequestForOperator`, read only), `board mergeable` marks one ready to merge
  only when `OperatorActions.mergeBlockers` is empty, and `board escalate` sends a notice of kind
  `operator`, which no channel takes unless the user picks it. The operator never merges, never
  runs `gh pr ready` and never writes to a tracker. With `Project.operatorAnswersSessions` at
  `work`, `board reply` sends a session its own words (`operatorReply`), only where
  `canReply` holds (turn over, waiting for text: never a permission or a list of choices),
  under `OperatorActions.replyLength`, at most `replyLimit` per session in `replyWindow`
  (`operatorReplied`, by `AgentSession.id`), with an `operator` notice and the text in the log.
- The operator's notices (escalate, ready to merge, answered a session, failed in production)
  carry buttons (`Notifier.OperatorButtons`, `AppStore.answerOperatorNotice`): open the task,
  the pull request, the session or the operator, stop it answering in that space, and Reply to
  Operator. A notice about a task names the task's session (`noticeSession`: the one of the
  notice's pull request or its repository, then the one waiting on the user, else working, else
  the newest), so it opens that session too: this Mac's, else another Mac's Claude Code session,
  over SSH. A reply is not typed into the operator's session: it becomes `userSays` news for
  `board wait` (`tellOperator`), so it reaches the operator in any runner, busy or not, and is
  written in the log. A button never merges or does what only the operator's verbs may do.
  `escalate`, `mergeable` and `verified failed` take up to three `--option` answers
  (`OperatorChoices`), shown first on that notice in a category made for it (the last 20 kept);
  a pick is sent back the same way as a typed reply, as words only.
  Every operator notice goes through `sendOperatorNotice`, which keeps it in
  `OperatorState.notices` (last 50, this Mac only): the bell's list (`WaitingList.swift`) shows
  them with the same buttons, and the bell's count and the Dock badge include those still waiting
  on the user (`OperatorNoticeRecord.open`) until answered, here or on the banner, or cleared with
  its cross; those stay in the Inbox's earlier notifications, where one with no answer can still be
  answered. Opening a row, or what its buttons or banner point at, never clears it, reminders
  included: the user wants it listed until they clear it. Every row of the bell's list carries the buttons its banner
  has (reply to a session, ask a pull request's session, snooze a reminder), shown as a banner
  shows them (`RowActions`): one is a button, several go under an Options menu. A new kind of
  waiting item gets its buttons there too.
- One notification per topic (`OperatorHold.swift`): while this Mac's operator is awake and sees the
  task, the app's banners about a stopped session, a pull request or a ticket comment wait 20
  seconds (`sendUnlessOperatorDoes`), and are dropped when the operator escalates (or, for their
  own news, says ready to merge or answered the session). Its notice keeps the bell's rows it
  stands for (`OperatorNoticeRecord.covers`), left out of `waitingItems` while it is open; news on
  a row lists it again. A permission or a list of choices is never held, and `escalate` on it is
  refused: only the user answers those, and the app has said so. So is `escalate` on a stop whose
  banner already went out with the session's words (`toldTurns`, `OperatorHold.escalationRefused`)
  while it is the task's last news: the operator mostly speaks minutes later, not within the hold,
  and would only repeat the question. Send any new news the operator
  also hears of through `sendUnlessOperatorDoes`, with its bell row. It works on one Mac only:
  what the lead tells is not held for an operator on another.
- After a merge (`OperatorProduction.swift`), a space with `Project.deployRule` has its merged pull
  requests followed to production on the Mac running the operator (`OperatorState.deploys`, never
  synced): at merge, once every one of the repository's `Repository.deploySigns` succeeded on a
  commit containing the merge (read only, `GitHub.deploys` and `deployedAt`), or when the user
  presses Mark Deployed. The signs are its `deployWorkflows`, run on `deployBranch` (the branch
  merged into when empty; "prod-*" for release tags), and its `deployEnvironments`, GitHub
  deployment environments, which is how Vercel shows up. A repository with neither is followed
  too, but only the user can mark its merges. A deploy is looked for during ten days.
  That is the `deployed` news. Production is a state of the whole task, never of one merge
  (`BoardProduction`: every followed merge, the task's open pull requests and `waitingFor`), since
  a ticket is often several pull requests in several repositories: the card's chip, the news and
  `board verify` all read that. `board verify` is refused while something is missing (`--pr` checks
  one merge alone) and starts one verifier for every merge that did not pass yet, which is an
  `OperatorScout` with `pullRequest` and `pullRequests` set (same limit, same cleanup, `verify-…`
  worktree) and the user's instructions: the space's `verifyInstructions` (shared by its repositories), then each repository's own
  `Repository.verifyNotes`, with no verifier when both are empty. It is read-only unless
  `verifierRunsCommands` at `OperatorLevel.work`.
  `board verified` records the verdict on every merge that verifier checked, and `failed` sends an `operator` notice. The
  tickets of followed merges are read again every half hour. A new comment on any shared task's
  ticket, merged or not, is `ticketComment` news, worked out from `TaskItem.commentMarks`: it says
  who wrote, never what.
- Claude drafts a repository's production settings (`RepositorySetup.swift`, Repositories window):
  `GitHub.facts` reads its workflows, runs, deployments, readme and deploy documents through `gh`
  (never a file `isPrivate` names, and lines that look like secrets are left out), one
  `ClaudeCode.ask` on the Claude login of the first space that lists it answers, names GitHub does
  not know are dropped, and the draft is tried on six recent merges. Drafts live in memory
  (`AppStore.repositoryDrafts`) and nothing is saved until the user takes one: a wrong sign would
  tell the operator that a merge is live when it is not. Keep it that way for anything new it drafts.
- The Repositories window (`RepositoriesView.swift`) lists them by space and opens on an overview
  (`RepositoryOverview.swift`): per space, how many have what its deploy rule needs
  (`SpaceSetup.isReady`), and the buttons that draft the rest and review the drafts. Adding is the
  toolbar's + menu; using or discarding a draft goes on to the next one.
- "Keep this Mac awake" (`KeepAwake.swift`) is per Mac, in `UserDefaults`: an idle-sleep assertion
  held whenever the app is open, or only while a ticked rule holds (a session of this Mac working
  or monitoring, a task waiting in the agents' column for this Mac). `applyKeepAwake` runs every
  ten seconds; a new rule is one more pref and one more case in `KeepAwake.reason`. It never keeps
  the display on, and a closed lid still sleeps.
- `swift test` runs the tests in `Tests/TaskDeckTests`.
- A space's standup opens in a window of its own (`StandupView`, one per space), so the board
  stays usable. Everything opens it by setting `store.openStandup`; `StandupOpener`, on the main
  window and on the menu bar's label, takes the request. The text saves itself a second after an
  edit. The window can outlive its meeting: an edit made after it keeps the note's old date, or it
  would pass for the next meeting's update, and asking for the standup again starts the next one.
- When a space's reminder is due, the lead Mac writes the update first (`noticeStandups`,
  `prepareStandup`) and reminds once it is saved, after two minutes at most and never later than a
  minute before the meeting, saying so when it is not ready or failed. It is tried once per
  meeting, never over an update already there, and not at all with the reminder off. The window and
  this share one writer, `draftStandup`; `standupWriting` says one is at work, so a window opened
  meanwhile waits for it (`follow`) instead of asking Claude twice.
- Every saved task opens in the details sheet (`IssueDetailView`), with or without a ticket. One
  with no ticket to fetch (`isLocal`) shows its own description (`TaskItem.draft`) in the
  ticket's place and has no Comments tab; its sessions, pull requests, time and notes are the
  same. The editor (`TaskEditor`) is for the title, space, ticket and description, and has no
  notes. A session started on a task with no ticket gets that description as the ticket text.
- The user sees "spaces"; in code and in `data.json` a space is still a `Project` (`projects`,
  `projectId`). Keep the old names in code so existing files load, and write "space" in UI text.
- A task's pull requests are saved on it (`TaskItem.pullRequests`). `recordPullRequests` adds what
  Orca and the branch lookup report and never removes one; `refreshPullRequestStatuses` reads each
  from GitHub through `gh`. Cards, the detail tab, the bell and the notifications read that saved
  list, not `SessionStatus`, which knows one pull request per worktree and only while its runner answers.
- A card shows every open pull request of its task, up to three, and counts the others in one
  chip ("+2 merged") that opens the PRs tab (`TaskItem.cardPullRequests`, `PullRequestBadges`).
  Where one must stand for the task (menu bar, "Open pull request"), it is the newest open one,
  else the newest (`headlinePullRequest`): a merged one never hides one that still waits.
- A click on a pull request's badge, on a card or in the Overview, opens `PullRequestPopover`: how
  it stands from what is saved (`PullRequestStanding`), then again from GitHub, asked each time it
  opens (`readPullRequest`, which saves and announces like any other read). The menu bar's window
  gives its badges no `task`, so there a click still opens GitHub. Check names come from
  `GitHub.CheckRuns`, the one place that decides what a check counts as.
- A pull request's review threads nobody resolved are counted in `TaskPullRequest.unresolved`,
  bots' too, whatever was pushed or replied since: only resolving one on GitHub takes it off.
  `waiting` is the other reviews and comments since the last push or reply, without bots. Ask
  `hasFeedbackToAnswer` whether either is left, never `waiting` alone. A bot's thread is shown and
  blocks "ready to merge", and the operator hears of it, but it sends no banner.
- `TaskPullRequest.sonarIssues` is the count of open issues in SonarQube's last comment
  (`GitHub.sonarIssues`), flagged like an unresolved thread even under a passed quality gate. It is
  read from the comment because its check is gone after a push until the next analysis. The
  `feedback` ask names them (`PullRequestAsk.message(for:)`), after the user's own text too, and
  speaks of them alone when no review is left: send an ask with that, never `message(slug:…)`.
- "Write to Session…", beside the asks wherever an open pull request offers them, sends the user's
  own words as they are (`SessionMessageField`, `AppStore.write`), also to a session at work where
  its runner takes one, never at a permission or a list of choices (`waitsOnChoice`). What is typed
  and not sent, or could not be, stays in `sessionDrafts`, in memory.
  `hasOpenRemarks` is either of the two, or `waiting`.
- The Inbox window (`InboxWindow.swift`) has a tab for each of the toolbar's four lists:
  notifications (`NotificationsInbox.swift`, ⇧⌘N), pull requests (`PullRequestsInbox.swift`, ⇧⌘P),
  reviews (`Reviews.swift`, ⌥⌘R) and assigned tickets (`AssignedInbox.swift`, ⌘I). Open it with `store.showInbox` and then
  `openWindow(id: "inbox")`. The tabs share the space picked, the page (`InboxPage`) and the row
  (`InboxRow`, `RowActions`), which is also the popups' row: `wideRows` says which of the two it is
  in. Give a new list the same parts, not a layout of its own.
- The pull requests tab lists each pull request once (`PullRequestOverview.entries`): the tasks',
  archived ones too, and the developer's open ones no task lists (`AppStore.loosePullRequests`,
  never saved or announced), by `PullRequestGroup`. While it is shown `refreshAllPullRequests` reads
  them every five minutes; by itself it reads the board's and links new ones only on the lead Mac,
  which announces what is new. Its rows and the task's PRs tab share `PullRequestFacts` and
  `PullRequestChips`.
- A session is listed as waiting for the user, in the bell and in the dashboard's Agent sessions
  widget, only while its task is not done (`AppStore.waitsForMe`); its banner is still sent. The
  widget always shows one working or monitoring, and lists under "Open pull requests" every open
  one in `PullRequestOverview.entries`, with a session or not, except those whose badge is already
  on a row above.
- The toolbar's bell, pull requests and assigned tickets each open a popup first (`PopupList`;
  `WaitingList.swift`, `ToolbarPopups.swift`), with "Show All…" for the Inbox. The pull requests'
  popup has a tab for the user's own and one for reviews (`PullRequestsAndReviewsPopup`). A button's
  number is counted from the same list its popup shows: the "Needs your attention" group of every
  space's pull requests plus `reviewsWaiting`, and `assignedPending(in:)` of the space shown. The cross on a ticket ignores it.
- `store.now` changes every second. On the board it is read only in small views of their own
  (`StretchClock`, `TaskTotal`, `TodayTotal`, `RunningTimerLabel`), never in `BoardView` or
  `TaskCard`: a card redrawn each second builds its right-click menu again, which closes the
  submenu that was open.
- A card's timer is the last view of the pills' `FlowLayout` (`pinsLast`), pinned to the bottom
  trailing corner, so the pills use the whole width and only their last line makes room for it.
- In the details sheet the header is the space, ticket and title only. What the tracker says is
  in the first tab above the description; the reminder is in the Notes tab. Comments can be
  edited and deleted in the tracker (`TicketFetcher.editComment` / `deleteComment`), only one's
  own (`Comment.authorId` against `TicketOptions.me`), starting from the tracker's own text
  (`Comment.raw`, or asked from Jira). Redmine has no delete: the note is saved empty.
- The lead Mac also searches every `gh` account for the developer's open pull requests, every ten
  minutes and on the refresh button (`AppStore.linkOpenPullRequests`), and adds one no task lists
  to the task it names (`PullRequestLinks.swift`): the ticket's address, or the ticket reference in
  the branch, title or description. One that names no task, or several alike, is left alone, and
  one a task already lists (archived, or taken off by hand) is never linked again.
- A card moved to another column by hand (`AppStore.move`) asks at the bottom of the board whether
  its ticket's status should change too (`StatusOnMove.swift`); nothing is sent until the user
  answers. The status offered is the one last picked for that column in that space
  (`Project.columnStatuses`), else a guess from the column's name and role (`StatusSuggestion`).
  No question when the ticket already has that status, and none for moves the app makes itself
  (the agent queue, a merge), which set the column without `move`.
  A space with `askAssigneeOnMove` gets an assignee menu in the same question, offering who was
  picked last for that column (`Project.columnAssignees`); on GitHub the person is added to the
  ticket's assignees, never replacing them.
- Agent sessions run through a `SessionRunner` (`Sessions.swift`); Orca is `OrcaRunner` (`Orca.swift`).
  Views and the store go through the runner or `Runners`, never a runner type directly, and hide what
  a runner's `capabilities` lack. The runner resolves session, then space
  (`Project.sessionRunner`), then app default; the agent has the repository
  (`Repository.sessionAgent`) between session and space. `gh` and `git` calls live in
  `GitHub.swift`, not in a runner. `Project.orcaRepoIds` are Orca's own ids and mean nothing to
  another runner; other runners' ticked repositories are in `Project.runnerRepoIds`.
- Repositories are records of their own (`Repositories.swift`), synced as `repo:<owner/name>`
  lowercased, so two Macs adding the same one agree: account, base branch, deploy workflows and
  verification notes. A space lists the ones it works in (`Project.repositoryKeys`); `owns` is a
  listed slug, the space's `githubOrg`, or an old per-runner tick (kept for folders with no GitHub
  remote and for older builds). A runner's checkout is found by its slug; where a runner lists two,
  the one chosen in the Repositories window is in `repositories.json` beside `data.json`,
  this Mac only. Code that picks among a space's checkouts goes through
  `spaceRepos`, and a session's account, Claude home, agent and base branch through
  `launchSettings`: what the repository says, else the space, field by field. Never read
  `Project.claudeHome` or `githubAccount` directly where the repository is known
  (`gitHubAccount(_:slug:)` for reading GitHub). A repository's Claude home is in
  `LocalRepository`, this Mac only. Each Mac turns its ticks into records once
  (`convertRepositoriesIfNeeded`, after the runners first answer).
- A session whose turn ended with a shell or a monitor still running is `monitoring`, not
  `working` (Orca's `workingMode`; `SessionStatus.isBusy` is either). Like a working one it holds
  its queue slot, cannot be removed and tells nothing when it gets there; like a stopped one its
  transcript, last answer and pull request are read. Orca reports it, and so does
  `ClaudeCodeRunner` for a background session: `state` no longer "working" while `status` is
  still "busy" (it cannot say what is running). A Claude app session has no `state`, so it stays
  `working`.
- A pull request's banner (conflict, failed checks, a review or comment) carries a button that
  sends its session a message (`PullRequestAsk.swift`, `SessionRunner.send`, capability
  `message`); the task's pull request list offers the same. Orca types it only into a terminal it
  says an agent runs in: the same text in a plain shell would be run as a command. Claude Code
  has no way to type into a background session: `ClaudeCodeRunner.send` stops one whose turn is
  over (`takesMessage`) and resumes it with `claude --bg --resume <sessionId>` in its folder, with
  its name, its permission mode (the last `permissionMode` in its transcript,
  `SessionTranscript.permissionMode`) and its GitHub account. It carries on under a new short id:
  `send` returns the new worktree id, every message goes through `AppStore.deliver`, which moves
  the task's session to it, and the old id is kept in `claude-code.json` (`replaced`) so its row
  is not listed again. A busy Claude Code session is refused, never stopped. The message is fixed text with the pull request's address, never GitHub's words. A
  session on another Mac gets no button.
- With "Ask the session without me" on for that kind of news (`NotificationSettings.autoAskChecks`,
  `autoAskConflict`, `autoAskFeedback`, `autoAskApproved`, `autoAskMerged`, all off by default), `tellPullRequest` sends the same
  message when the news arrives and the banner says so in place of its button. The session is read
  again first and nothing is sent at a question or a permission (`autoAskHeld`), nor past
  `autoAskLimit` messages per pull request in two hours: an agent that cannot fix its checks would
  be asked on every push. Approvals alone are `approved`, not `feedback`; `merged` is only told
  when it happens, never offered in the task's list. The text is `PullRequestAsk.template` unless
  the user wrote their own (`NotificationSettings.askMessages`, with `{number}` and `{url}`), for
  the button as well; it is still never GitHub's words. Any new pull request news a session
  could act on goes through `tellPullRequest`, not `Notifier.send`.
- New comments on a task's ticket (`TicketComments.swift`) are looked for in the tickets the lead
  Mac reads every 15 minutes (`refreshRemoteStatuses`, then `noticeTicketComments`). What was told
  is in `TaskItem.commentMarks`: `seenAt` moves on with every look, `news` is the last told,
  `readAt` how far the user dealt with it (cleared, answered from the details, handed to the
  session), each only ever later when merged. The first look at a ticket only takes note, and so
  does a task pointed at another ticket. The user's own comments (`TicketFetcher.myIds`) and those
  by apps are left out, and a reply of the user's hides nothing: an agent posts with the same
  account. Comments on one of the task's own pull requests come as pull request news instead.
  Opening the Comments tab takes nothing already told off the bell. The message to a session
  (`TicketCommentAsk`) is fixed text with the ticket's address, never the comment's words, by the
  banner's button or by itself (`autoAskComments`, off by default, with the `autoAskHeld` holds
  counted per task); it goes to one session, `sessionForTicket`. The session needs its own access
  to the tracker. With the notification off, the session and the operator still hear of comments.
- A stopped session's banner has a Reply field that goes the same way (`AppStore.reply`), only
  while `SessionStatus.takesReply` and no `ask`: at a permission prompt or a list of choices typed
  text would pick an option. The session is read again before sending, since a banner can be hours
  old. "Timer still running" has Stop Timer (this Mac's entries only) and a merged pull request
  has Move to Done, when no other pull request of the task is open and the card is not in a
  Done column yet. Nothing archives a task but the user's own Archive.
- A stopped session of this Mac that works again was answered (`AppStore.wasAnswered`); if its
  task has no timer running, a banner offers Start Timer, at most every half hour per task. It
  follows the "Remind me when I work with no timer" setting.
- A working or monitoring session of this Mac has a Stop button where its runner has the `stop`
  capability (`SessionRunner.stop`, `AppStore.canStop`); only `ClaudeCodeRunner` so far, with
  `claude stop`, which keeps the conversation and the worktree. It is what makes a session
  started by mistake removable: a busy one is never offered for removal.
- Tasks → Clean Up Worktrees… (`CleanupView`, `AppStore.cleanupWorktrees`) lists, across every
  runner, the worktrees no task needs: task archived or in a Done column (`CleanupReason.of`). A
  merged pull request alone never counts, since a task in progress or in review may still use the
  worktree; for a Done task it only picks the group (the runner's word, else the task's saved pull
  requests from that worktree). It only lists `removableSessions` (this Mac's, not busy, runner answered), leaves
  out a worktree another task still needs, and removes through `removingWorktrees` like a card does.
- `ClaudeCodeRunner` runs `claude --bg --worktree <name>` in the repository and reads
  `claude agents --json --all` (per Claude home) for status; never parse `~/.claude/jobs` or the
  daemon's files, which Claude Code calls internal. Its worktree ids are `claude-code:<short id>`
  (plus `@<home>` for a non-default Claude home). The folders and homes it knows are in
  `claude-code.json` beside `data.json`. A repository Claude Code has not been trusted in refuses
  to start a session: the user runs `claude` there once.
- A terminal is opened only through `TerminalApp.open` (`TerminalApp.swift`), with a `.command`
  script: in the terminal chosen in Settings → Agents (per Mac, `UserDefaults`), else the macOS
  default for such files. The menu offers the terminals in `TerminalApp.known` that macOS says
  open a `.command` file; a new terminal is one more line there. Finding a session's open tab
  again is separate (`AttachedTerminal`) and knows Terminal and iTerm only.
- `ClaudeDesktopRunner` starts a session in the Claude app's Code tab with the link
  `claude://code/new?folder=…&q=…`, the only way in: the app shows the message typed in, asks the
  user to confirm the folder and waits for them to send it. The link takes no worktree, model,
  permission mode, Claude home or account, so this app makes the checkout (`GitHub.addWorktree`)
  and the runner lacks `startsAlone` (the queue and requests from other Macs skip it) and
  `accounts`. Its worktree ids are `claude-desktop:<checkout path>`, and the checkouts it handed
  over are in `claude-desktop.json` beside `data.json`: status is the `interactive` row of
  `claude agents --json --all` whose `cwd` is that checkout or inside it, and those rows include
  every terminal's session, so only listed checkouts are looked up.
- `CodexRunner` runs `codex "<first message>"` in a terminal window (`TerminalApp.open`), in a
  checkout this app makes; the window is the session. Codex always runs with
  `--dangerously-bypass-approvals-and-sandbox` (`AgentKind.alwaysUnattended`), in Orca too and on
  `codex resume`, whatever "Run without asking for permission" says; only a read-only scout gets
  `--sandbox read-only` instead. Its worktree ids are `codex:<checkout path>`
  and its checkouts are in `codex.json` beside `data.json`, each with the name of the script its
  terminal runs: a process running that script means the session is open, and Open brings that
  window forward or, once it was closed, runs `codex resume --last` in the checkout. What the
  agent last did is read from Codex's own records (`CodexRecords`: the folder in the first line,
  `task_started` / `task_complete` after it), only read and only those lines. It lacks
  `startsAlone`, since Codex can stop at a trust question in a new folder, and says so through
  `SessionRunner.startNote`, which is what the start sheets show for such a runner.
- `claude --bg` hands the session to a background service that keeps the environment it started
  with, so environment variables set when starting a session do not reach it (only
  `CLAUDE_CONFIG_DIR` works, because each home has its own service). The GitHub account goes in a
  `--settings` SessionStart hook that writes `export GH_TOKEN="$(gh auth token --user …)"` to the
  session's env file: the command, never the token, since that file stays on disk world-readable.
- Secrets go in the Keychain (service `local.taskdeck`), never in `data.json` or the repository.
- Keys cross to another Mac only through `KeyShare.swift`, and only with "Share keys" on (per Mac,
  `UserDefaults`): a Mac names the accounts it lacks (`PeerMessage.wantsKeys`), the other answers
  with those values sealed for it (`PeerMessage.keys`, ChaCha20-Poly1305 with a key derived from
  the pairing secret and both machine ids). Never put a key in the synced records, `mergeIn` or
  `data.json`. A key already set is never replaced, and one the user cleared (`keysKeptEmpty`) is
  not asked for. `KeyShare.shareable` is the allowlist, checked on both sides; a new key the user
  wants on every Mac goes there. The pairing secret never does.
- Every notification goes through `Notifier.send(kind:…)`: a banner on this Mac, and the same text
  to each `NotificationChannel` (`NotificationChannels.swift`) that is on and takes that kind
  (`NotificationSettings.channels`). A new service is one type in `Notifier.channels`; its keys go
  in the Keychain, and its settings text says what leaves the Mac. A channel gets the banner's
  buttons as `Notice.actions` and its Reply field as `Notice.reply`; one that answers back hands
  them to `Notice.Action.perform` and `AppStore.reply`, never to anything else.
- Where a click on a notification goes is decided in `NoticeClick.swift` only, and the banner, the
  bell's row and the Inbox's row all go through `AppStore.openNotice`: never open anything from a
  row or a banner's handler directly. It goes to where the news is dealt with: the session when it
  waits or was asked to act (the operator's escalations, conflicts, checks and reviews sent to it
  by themselves), else what there is to read or decide (checks tab, review, Comments tab), else
  the task. `Notifier.send(opens:)` lists the targets in order and the first still there opens;
  without it, the standup, session, link, then task. News that names no session opens none. A new
  kind of notice gets its targets there, the same for its banner and its bell row.
- Every notification sent is kept in `notice-history.json` beside `data.json`
  (`NoticeHistory.swift`, last 200, this Mac only, never synced) and listed by day
  in the Inbox, together with the operator's, which `OperatorState.notices`
  keeps instead. A row there only opens what it was about, never the banner's other buttons. Pass
  `task:` to `Notifier.send` for anything about a task, or its row cannot open it.
- Telegram (`Telegram.swift`) is the one channel that answers back. Each Mac has a bot of its own
  (token in the Keychain, `telegram-token`, never in `KeyShare.appAccounts`: two Macs cannot read
  one bot) and reads it with long polls, as a client. A chat is connected only by sending the bot
  the code the settings show (`/start <code>`, ten minutes): a private chat, or a group the
  `startgroup` link adds the bot to, so both Macs' bots can share one group. The chat and the
  user who sent the code are saved (`telegram-chat`, `telegram-user`), and only that user, in
  that chat, is listened to. It takes a reply to one of its own messages that names a session, a
  press of a message's button (once), `/waiting`, and what remote control adds (below); in a group a command for another bot, a
  reply to another bot and plain talk are ignored, and elsewhere other text gets the help and
  does nothing (`TelegramInbox.command`, `TelegramTests`). A group that becomes a supergroup is
  followed to its new id. A reply
  older than 15 minutes is not sent. What each message offers is in `UserDefaults`
  (`telegramSent`), this Mac only. Never add a command that runs anything; beyond what the Mac's
  banners and bell already offer, only remote control adds any.
- Remote control (`TelegramRemote.swift`, `docs/plans/telegram-remote.md`) is what the connected
  chat may ask beyond that, so work carries on away from the Mac. Off by default, per Mac
  (`TelegramRemote.key` in `UserDefaults`): `read` takes `/tasks`, `/task`, `/sessions`, `/status`,
  a task's card, a session's whole last answer and a reply to a session's message; `work` also
  queues a not-started task for the agents, chooses its repository, stops a session and moves a
  task. A level this build does not know is off. The commands are cases of
  `TelegramInbox.Command` and the buttons are `TelegramOffer.Kind`, and those two lists are the
  limit (`TelegramRemoteTests` names every kind): typed text only ever reaches a session, through
  `AppStore.reply`; never add one that runs a command, merges, writes to a tracker or GitHub,
  answers a permission or a question with choices, or changes a setting. A button's data is only
  its place among what its message offered (`Sent.offers`), so a press names nothing. One that
  changes something (`TelegramOffer.changes`) is asked for twice (Queue and Stop send a second
  message; a column or a repository is the second step), works once, within 15 minutes of its
  message, and what does it checks the state again; a new change follows the same three. A task
  is written from `BoardTask`, never `TaskItem`, like the operator's. A move is `operatorMove`:
  no status question, nothing to the tracker, no timer; the agents' column is entered only by
  `remoteQueue`. Every message to a session and every change from Telegram is kept with
  `keepFromTelegram` (the notice history, kind `telegram`), so it shows in the Inbox. Reads ask
  the runners again but never force GitHub (`refreshSessionStatuses()` without `force`). The
  settings text says what each level sends and allows; keep it true.
- Every message the bot sends starts its lines with a mark from `TelegramMark`, the one place
  they are chosen, so a state or a column has the same mark in a list, a card, a button and a
  notification; a list ends with what its marks stand for. Titles in a list are clipped
  (`TelegramRemote.clip`) so a line stays one or two rows on a phone. The marks are for the chat
  only: what `keepFromTelegram` keeps, and everything the Mac itself shows, stays plain text.
- With sync on, notices about shared data (reminders, standups, assigned issues, unlogged time,
  pull request news and the status polling behind it) come from one Mac only, `leadMac`
  (`Hosts.swift`): the Mac the user sat down at most recently (`HostState.presentSince`), else the
  chosen `backgroundHost`, else the lowest id; a Mac not heard from in 10 minutes does not count.
  Gate any new shared notice on `isLead`; notices about this Mac's own timers or sessions stay local.
  What was said stays said across merges (`TaskItem.keepingSaidMarks`: reminder `firedAt`, pull
  request `announced` and `feedbackSeenAt`, and `commentMarks`; `SaidNotices`, the "said" record: standup and
  unlogged-time dates, kept at the later of the two), so mark a new kind of sent notice there too.
  The assigned tickets already told about are the "assigned" record, moved on only by the lead
  after the first look, so the Mac that takes over tells exactly what the old lead had not.
- Reviews asked of the user (`ReviewRequests.swift`) are searched every five minutes on every `gh`
  account (`review-requested:@me`, so teams too), by the lead Mac only. The "reviews" record keeps,
  per account, the requests already seen, and the ones told that still stand. The first look at an
  account only takes note, and the bell lists only what was told, never the backlog. Pull requests
  opened by bots are left out; team requests have their own setting. An account that did not answer
  keeps its list, and a request that went and comes back is news again. "Choose Options…" (`CodeReview.optionsButton`; banner,
  bell and the Reviews tab) opens the review sheet with the link and the account that was asked.
  "Start Review" beside it (`startReviewNow`) starts with what the sheet would have filled in, as a
  `SessionRequest` for this Mac, and opens the sheet instead when no space works in the repository,
  its runner lacks `startsAlone` or does not have the repository. Nothing starts a review without
  one of those presses, since the code is somebody else's, and no channel gets either button.
- A review is a task marked as one (`TaskItem.review`, `Reviews.swift`), never a card:
  `tasks(in:project:)` leaves it out, so the board, the operator (`operatorTasks`) and Telegram's
  lists never show it, while its sessions, banners, time and sync work as any task's. The Inbox's
  Reviews tab and the Reviews half of the toolbar's pull requests popup list them (`Reviews.entries`): asked of the user, under way,
  finished. One is finished (`reviewEnded`, which also makes it `isDone`) when the lead Mac sees
  its pull request merged or closed (`refreshReviewStates`, every five minutes, told once with a
  Clean Up button) or the user marks it. Its worktree is removed in the cleanup window, under
  "Finished reviews", like any other, and the review is archived once none is left
  (`archiveCleanedReviews`); the Reviews tab only opens that window, or archives. The banner's
  Clean Up (`cleanUpReview`, `Reviews.cleanup`) does both without asking, so never forced, and not
  while a session works or its runner is silent. Cards the sheet
  made before are converted once per Mac (`convertReviewCards`); "Show as a Card" sets `review`
  to false, which is never converted again.
- Sync stamps are saved as seconds with their fraction (`SyncMeta`, schema 2): whole-second dates
  made two edits in the same second look like a tie. A tie picks the larger record bytes, so both
  Macs agree.
- macOS 26 Liquid Glass (`GlassEffectContainer`, `.buttonStyle(.glass)`, `.glassEffect`,
  `ToolbarSpacer`) is always behind `if #available(macOS 26, *)` with a pre-26 fallback. Shared
  helpers live in `Glass.swift`.
- Colours come from `Theme`; `Theme.accent` (red) is the app tint. Neutral controls pass
  `.tint(nil)`.
- A task's notes (`TaskItem.noteList`) go to Claude in one place only, the standup update. No
  other AI feature gets them (explain, estimate, ticket drafts, goals, agent sessions), and a
  goal's own notes are never sent at all. The UI says exactly this (`NotesEditor`, the standup
  caption) — keep the text and the code in step.
- Comments explain *why*, not *what*. User-facing text is plain English, no marketing tone.

## Memory and identity files

This file is the project's own instructions and lives in the repository — it is the first thing
to read and the right place for anything about *this app*: how to build it, its conventions, its
structure.

Claude's memory is somewhere else: `~/.claude/projects/<this-project>/memory/`, outside the
repository and not shared with anyone. One file per fact, with an index in `MEMORY.md`. That is
the place for what the repository cannot show — a preference the user expressed, a correction
they made and why, a link to a dashboard or ticket, an ongoing goal. It is currently empty.

Which file gets what:

- A rule about the code or the build, true for anyone working here → **CLAUDE.md**, committed.
- Something about how the user wants to be worked with, or context that only exists in our
  conversations → **memory**, not committed.
- Never put personal details, API keys or anything about the user's accounts in CLAUDE.md: it is
  public in this repository.

Do not save to memory what the repository already records (file layout, past fixes, git history,
what this file says), or what only matters to one conversation. A memory that names a file or a
flag was true when written — check it still exists before acting on it.

Identity files (`SOUL.md`, `IDENTITY.md`, `USER.md`, `MEMORY.md` at the Alan workspace root) and
the `.alan/` workspace belong to a separate setup and are **not** part of this project. If they
are not there, do not create them here.

## Git

Commit or push only when the user asks for it. Commit messages end with the Co-Authored-By line
from the session's attribution reminder.
