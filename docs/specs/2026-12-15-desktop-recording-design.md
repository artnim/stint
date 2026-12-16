# Desktop recording — design

Date: 2026-12-15
Status: approved 2026-12-15

Adds R24–R32. Sync rules R1–R19 and nudges R20–R23 stay as they are. Mac only, local only.

Items marked *(my call)* were not discussed with Martin or only proposed to him.

## Goal

Work that does not go through Claude Code leaves no trace in Stint: pull request reviews,
coding in Rider or VS Code, exploratory testing of the app in the browser. Stint records
which app and which piece of work was in front, and offers the time no entry covers, so
Martin can book it on the right project and issue: daily in a Today view, or later in a
week calendar.

## Non-goals

- No screenshots, no video, no keystrokes, no page contents.
- No automatic booking. Every entry from a recording is confirmed with a click.
- No call or calendar detection. Time away from the Mac is not recorded.
- No Rider, VS Code or browser plugins.
- Nothing on iPhone or Watch, nothing synced.
- No change to the Entries window or to how booked entries are deleted.

It fails, even if it works, when it records readable private browsing, books time twice,
or presents dozens of two-minute pieces nobody wants to sort.

## Approaches

1. **Stint records by itself (chosen by Martin).** Window data through the Accessibility
   permission, browser addresses through Apple Events. Nothing else to install. Cost: two
   kinds of macOS permission, and probably not possible in the sandboxed App Store build.
2. Plugins for browsers, VS Code and Rider that write a log. Most exact and sandbox
   friendly, but several plugins to maintain, and apps without one stay invisible.
3. Read from ActivityWatch. Least code, but every user installs a second app that keeps
   its own full log outside Stint's privacy rules.

## What the spike showed (2026-12-15, this Mac)

| Source | Result |
|---|---|
| Chrome, GitHub PR and `localhost:5005` | Address readable |
| GitHub as a Chrome app (`com.google.Chrome.app.*`) | Accessibility gives no title. Chrome's own window list contains the window, with an empty name and the PR address |
| Safari | Address readable; the first read returned nothing, cause unknown |
| VS Code | Accessibility gives the open file's full path |
| Rider | Title is `Altenso.SCM – File.cs`, no path. `recentSolutions.xml` in the newest `~/Library/Application Support/JetBrains/Rider*/options/` holds the solution path, `opened="true"`, the display name and an activation time that matched the test |
| Chrome private window, Brave with permission refused | Only the browser's name is stored; no hang (checked in the app) |
| Safari, Chrome, GitHub Chrome app, VS Code, Rider, screen lock | Recognised as designed (checked in the app) |
| Hardened runtime, as in a Release build | Addresses readable (GitHub Chrome app); the Release build carries the entitlement |
| Brave with permission granted, Safari private window, another Chrome app in front while the GitHub app is open | Not tested |

---

## 1. Rules

### R24 What is recorded

While recording is on, Stint looks at the front app every 5 seconds and keeps spans of
time with one **clue** each:

| Front app | Stored clue |
|---|---|
| Chrome, Brave, Safari and Chrome apps on a `github.com/owner/repo` page | `owner/repo`, plus the issue or PR number if the address has one |
| The same browsers on `localhost` | `localhost:port` |
| The same browsers on a linked site (R27) | the host |
| The same browsers on anything else, in a detected private window, or with an unreadable address | only the app name |
| VS Code, Rider | `owner/repo` from the `origin` remote and the branch at that moment; without a remote on `github.com`, the folder name. `ActivityLog.repoFullName(fromRemote:)` accepts any host, so the host is checked first |
| Any other app | only the app name |

Titles, full addresses, paths and hosts of unlinked sites are never written to disk. Other
browsers count as "any other app". Safari does not tell whether a window is private;
the same filter applies to it, so only GitHub, localhost and linked sites are ever named.

### R25 When it pauses

- After 5 minutes without keyboard or mouse input; the span ends at the last input
  *(my call: 5 minutes)*. R28 can bridge such a pause.
- Immediately on screen lock, display sleep, system sleep or fast user switching.
- If two looks are more than 60 seconds apart, the span ends at the earlier one.

A quit or crash loses at most one minute.

### R26 From clue to project and issue

Resolved when shown, not when recorded, so a mapping added later also applies to older
recordings.

1. Repo clue: the tracked repo with that name (case-insensitive) gives the project.
2. Number from a GitHub address: that issue or PR of the repo, title from the issue cache.
   A PR review is booked on the PR itself, like clicking the PR in the popover *(my call)*.
3. Branch clue: `NudgeRules.issueNumber(inBranch:)`, accepted only if the repo has that
   number in the issue cache. The full cache counts, not `AppState.allIssueRows`, which drops
   issues closed more than 30 days ago.
4. Site clue: the project linked to the site (R27), no issue.
5. A terminal (iTerm2, Terminal) is "any other app", but if the Claude Code prompt log has
   a prompt for that time, its repo and branch are used *(my call: in the test the terminal
   was in front often, and these would otherwise be unnamed blocks)*. Terminal spans are cut
   at each prompt before blocks are built; a prompt counts until the next one, at most 20
   minutes. The log is read when shown, far enough back for the days shown (nudges keep their
   64 KB tail); nothing from it is copied.

Otherwise the block has no project and shows its clue.

### R27 Linked sites

A list of `host` or `host:port` → project. Two ways to add one:

- In Settings, by typing it. This is the way for staging and production.
- In the booking form of a `localhost:port` block: "Always use this project for
  localhost:5005".

Because unlinked hosts are not stored, linking staging works from then on, not backwards.

### R28 Blocks

Open blocks are computed when shown; only the raw spans are stored.

1. Take the recorded spans that are not removed and subtract every booked entry, the
   running one included (up to now). Entries that overlap the shown days count, also when
   they started earlier.
2. Resolve each span (R26), then join neighbours with the same project and issue, or the
   same clue when there is no project.
3. Bridge reading pauses: a pause without input of up to 15 minutes counts as work when the
   same project and issue (or the same clue) was in front before and after it *(chosen by
   Martin)*. A lock, sleep, quit or gap between looks is never bridged, also not when it
   began as a pause without input. The span has to store why it ended.
4. Fold short pieces: as long as a piece is under 5 minutes and touches another, the
   shortest one becomes part of its longer neighbour (a tie goes to the earlier one), and
   step 2 runs again.
5. Give testing time its issue: a piece with a project but no issue takes the issue of the
   piece touching it right before, if that is in the same project, otherwise of the one
   right after *(chosen by Martin)*. Step 2 runs again.
6. Hide what is still shorter than 5 minutes. *(My call: both 5-minute limits.)*

Blocks never overlap, and a block never spans a booked entry or midnight.

Booking therefore needs no link between entry and recording: the entry covers the time.
Deleting or shortening the entry makes the recording appear again.

### R29 Booking

Creates a normal finished entry through the existing synced insert: start and end cut to
whole minutes (the start rounds up when cutting it would overlap the previous entry),
project, repo, issue number and title. With an issue the description is
`#123: Title`, as in the popover. End must be after start.

A range that overlaps an existing entry is refused with a message naming that entry; the
check runs in the same transaction as the insert *(my call)*.

With a known project and issue, **Book** books at once. Without an issue it opens the form
with the description focused, because the text ends up on the client's timesheet *(my
call)*. The same happens when the issue's title is not in the cache: the form opens with
`#123: ` filled in; nothing is fetched. **Assign** opens the same form with no project
selected. **Undo** is offered for a few seconds after booking and after ×.

### R30 Remove and restore

× removes all recorded time inside the block's range, splitting spans at its edges. The
rows stay, marked with the time of removal, and disappear from Today and the week.
Settings lists them, one line per removal, with **Restore**. × exists only on recordings.

### R31 Keeping

Recordings, removed ones included, are kept for the current month and the two before it
(`windowStart`) and then deleted from the database. Checked at launch and once a day *(my
call)*. Copies of the database file made earlier still contain them.

### R32 Split and merge booked entries

Added and approved by Martin on 2026-12-15. In the Calendar's side panel of a finished entry.

- **Split** at a minute inside the entry. The first part keeps everything but its end; the
  second gets the project, issue and text of the form (copied from the entry) and the same
  tags. The sum stays exact.
- **Merge** with the next entry of the same day, if it is finished and has the same project.
  A gap between them becomes booked time, and the panel says how much. The first issue
  stays (the second's is used if the first has none); differing texts are joined with a
  comma; tags are combined.
- Not offered when a third entry lies in the gap. When the two overlap, the panel says how
  much double time goes away.
- Refused when an entry changed since it was shown; Undo too. Undo like after booking; the entry
  merged away comes back as a new one, because synced deletions win (R4).
- Reports that round every entry can show another total afterwards; the panel says so and
  the rounding rules stay.
- Known limits: if the iPhone changes the first entry before it has received a split or
  merge, the last writer wins per row (R3, R4) and time can be lost or doubled. Importing
  the same solidtime file again brings a merged-away entry back, as after a deletion.
- Not included: running timers, other projects or days, the Entries window, the iPhone.

### R33 Move and stretch booked entries

Requested by Martin on 2026-12-16; the details are *my call*.

- **Week view:** drag a finished entry to move it, also to another day shown; drag its top or
  bottom edge to change the start or end. Times land on 5 minutes, a move keeps the exact
  length, and a move to another day alone keeps the exact time.
- **Side panel:** start and end are editable to the minute and applied with "Save times". An
  entry over midnight shows the dates too.
- Refused when the new time is booked on another entry, unless the two overlapped before. Next
  to an entry that keeps seconds, an overlap under a minute closes up instead.
- Refused when the entry changed since it was shown; Undo too.
- Not included: running timers, dragging in the Today list (it has no time axis), open blocks.

## 2. Screens

**Calendar window**, opened by "Calendar…" in the popover footer, with a Today | Week
switch. Opens on Today.

- **Today:** booked entries and open blocks in time order, with totals "booked" and
  "open". Blocks have Book or Assign, Edit, and ×. The running entry is shown as running.
- **Week (layout B, chosen by Martin):** one column per day. Booked entries are solid,
  open blocks dashed and in the gaps, coloured by project. Previous and next week, totals
  per day and week. Monday to Friday, Saturday and Sunday only when they contain
  something *(my call)*.
- Selecting a block opens the form in a side panel: from, to, project, issue search over
  the same issues as the popover, description, Book, Remove.
- Selecting a booked entry shows its details, Split and Merge (R32), and what was
  recorded underneath it.

      Mon 7 Dec                Tue 8 Dec
      ┌──────────────────┐     ┌──────────────────┐
      │ #1845 Approval   │     │ #1845 Approval   │   solid = booked
      └──────────────────┘     │                  │
      ┌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌ ×┐     └──────────────────┘
      ╎ PR #1887 Clone   ╎     ┌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌ ×┐
      └╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌┘     ╎ website, VS Code ╎   dashed = recorded
                               └╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌┘

**Settings → Recording**, one new tab: the switch "Record which app and project I work in"
(off by default, per Mac, in `UserDefaults`), the state of each permission with a way to
System Settings, linked sites, and the removed recordings.

## 3. Constraints

- Permissions: Accessibility, and Automation once per browser. Without Accessibility
  nothing is recorded. Without Automation for a browser, that browser is only its name.
- The Release build uses the hardened runtime: Apple Events need the
  `com.apple.security.automation.apple-events` entitlement in both Mac entitlement files
  and `NSAppleEventsUsageDescription` in `project.yml`.
- Reading an address must never block the interface; a browser can hang or wait for a
  permission prompt.
- New tables come in a new migration and stay out of `SyncTables.synced`. They live in
  `stint.sqlite`, so they are in its backups and move with it. The migration also runs on
  iPhone and Watch, where the tables stay empty.
- A recording being written must not trigger a sync or a full `AppState.refresh()`.
- The app does not import GRDB; all queries go through TimeCore.
- The sandboxed App Store build probably cannot do this. The feature belongs to the free
  download until someone tests it.

## 4. Parts

- `TimeCore`: the records and migration, clue parsing (address, remote, branch,
  `recentSolutions.xml`), and block building as a pure function
  `(spans, entries, repos, issues, sites, prompts, now) -> [block]`.
- `App`: the recorder (timer, front app, addresses, pauses), the Calendar window, the
  Recording tab.
- `README.md`: the feature, what is stored, the permissions. `docs/design.md`: idle
  detection is no longer out of scope.

## 5. Testing

Unit tests in `TimeCoreTests` for clue parsing and for every block rule: subtracting
entries, the running entry, joining, the 5-minute limits, midnight, remove with a split,
restore, a bridged reading pause and one cut by a lock, testing time taking the issue
before or after it, alternating short pieces, terminal time cut at prompts, an entry that began the
day before, a refused overlapping booking, a deleted entry bringing the block back, pruning, and that recordings never reach
the outbox. One test asserts that an unlinked address leaves nothing but the app name.

By hand: Chrome, the GitHub Chrome app, Brave, Safari, a private window, VS Code, Rider in
a worktree, lock and sleep, a denied permission, and one signed Release build.

## 6. Left to the builder

- Names, table layout, and how often an open span is written (at most one minute lost).
- Reading the git folder with the `git` tool or directly from its files.
- Two Rider solutions with the same name: take the one activated last.
- How to pick the right window of a Chrome app among Chrome's windows. If it cannot be
  told reliably, record only the app name.
- Colours, the visible hour range, and drawing booked entries that overlap.
