# Timer nudges from the prompt log — design

Date: 2026-12-01
Status: approved 2026-12-01

Adds R20–R23. Nothing in the sync rules R1–R19 changes; nudges are Mac-only and local.

## Goal

Stint tells you when the timer and your actual work disagree. In November 2026 about 25 h
of project work went untracked because the timer was never started, and one day's timer
ran for 7 h while the work was in another repository. Both were only found by comparing
the timesheet with Claude Code session recordings afterwards.

Stint nudges. It never starts or stops a timer by itself: reading, thinking and calls
leave no trace in the log, so an automatic timer would be wrong in the other direction.

## Non-goals

- No automatic start, stop or switch.
- No idle detection and no monthly reconcile report (separate features).
- Nothing on iPhone or Watch, nothing synced.
- Stint does not install or edit the Claude Code hook; the README documents it.
- No sandbox support yet (see Decided for later).

## Approaches

1. **Stint reads the log file once a minute (chosen).** The hook already writes it; the
   rules are a pure function in `TimeCore`, tested like the rest of the package.
2. Hook pushes each prompt to Stint through a URL scheme. Needs a new scheme, activates
   the app on every prompt, and loses prompts while Stint is not running.
3. Stint parses Claude Code's session transcripts. No hook, but an undocumented format
   and megabytes of JSON per day.

Martin picked system notifications with buttons over a menu-bar-only hint: an idle menu
bar icon is what went unnoticed for 25 h.

---

## 1. Rules

### R20 Activity log

`~/.claude/prompt-activity.tsv`, one line per prompt, tab-separated, appended by a Claude
Code `UserPromptSubmit` hook:

    2026-12-01T10:27:59Z <tab> /path/to/cwd <tab> branch <tab> git@github.com:owner/name.git

Column 4 (the `origin` remote URL) is new; the hook in `~/.claude/settings.json` gains
`git -C "$d" remote get-url origin`. Stint maps a line to a tracked repo by `owner/name`
parsed from the URL (SSH and HTTPS forms, optional `.git`, case-insensitive), so worktrees
and clones in any folder match. Lines without a remote, with fewer than four columns or
with an unparsable timestamp are skipped. Stint reads only the tail of the file (last
64 KB) and never writes to it. A missing file means no nudges, not an error.

### R21 Nudge: no timer

Fires when no timer runs and at least 2 prompts of the last 10 minutes are in the same
repo that is mapped to a project.

Notification: "No timer running — you are working in owner/name". Buttons:

- **Start #1766** when the branch carries a number that is in the issue cache of that
  repo (started like a click on the issue), otherwise **Start <project name>** with the
  branch name as description.
- **Not now**.

The timer starts at the time of the first prompt of the current run in that repo (prompts
no more than 20 minutes apart), but not before the end of the previous entry. *(My call,
not discussed: starting at the click would lose the minutes before the nudge.)*

### R22 Nudge: wrong project

Fires when a timer with a project runs, there are at least 2 prompts in the last
20 minutes, and none of them is in a repo mapped to the timer's project. Repos Stint does
not track count as foreign (the November case was an untracked repo).

Notification: "Timer runs on <project>, but you are working in owner/name". Buttons:

- **Stop at 11:42**: the time of the first prompt of the foreign run.
- **Keep running**.

A running entry without a project never triggers R22.

### R23 Silence

After a nudge for a repo, whatever the answer, no further nudge for that repo for
60 minutes. The state is in memory; a relaunch clears it. While a nudge is unanswered the
menu bar label carries a mark.

## 2. Parts

- `TimeCore/Sources/TimeCore/Nudge/ActivityLog.swift`: parse lines, parse remote URLs.
- `TimeCore/Sources/TimeCore/Nudge/NudgeRules.swift`: pure function
  `(activity, running entry, repos, issue cache, silenced, now) -> Nudge?`, the issue
  number from a branch name, and the start/stop times of R21/R22.
- `App/Nudges.swift`: a one-minute timer, `UNUserNotificationCenter` with one category per
  nudge kind, and the button handlers calling the existing `AppState` start/stop paths.
  `db.start` gains an optional start date.
- Settings → General: "Nudge me from Claude Code activity", off by default, stored in
  `UserDefaults` (not the synced `setting` table). Enabling it requests notification
  permission; a denied permission shows as a line under the switch.
- README: the feature, the log format and the hook snippet.

## 3. Testing

Unit tests in `TimeCoreTests` for the parser (both URL forms, short and broken lines) and
for every rule: fires, does not fire below the thresholds, mixed prompts suppress R22,
untracked repo triggers R22 but not R21, silence, start time clamped to the previous
entry's end. The notification layer is checked by hand with a short log written by hand.

## 4. Left to the builder

- The exact branch-number pattern (`feature/gh-issue-1766-…`, `1660-po-timeline-colors`,
  `fix/1528-…` must match; `v1.9.1` and commit hashes must not).
- What the menu bar mark looks like.
- Notification wording.

## Decided for later: sandbox

The App Store build cannot read `~/.claude`. Decided 2026-12-01: that build gets
"Choose activity log…" in Settings (open panel), stores a security-scoped bookmark of the
picked file in `UserDefaults` and resolves it at launch; a bookmark that no longer
resolves asks the user to pick again. It is built together with the sandboxed build, not
now. Until then the log is read from the fixed path of R20. To keep that change confined
to Settings, the reading code takes the file URL as a parameter.
