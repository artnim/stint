# Stint

A native macOS menu bar time tracker for people who bill by the hour and work out of
GitHub issues. Your data lives in one SQLite file on your Mac, the app talks to GitHub
read-only, and the monthly timesheet PDF comes out of the app itself. No account, no
server, no subscription.

Requires macOS 14 or newer.

## What it does

- **Timer in the menu bar.** Click the clock, click an issue, work, click Stop. The menu
  bar shows the elapsed time and the issue number while a timer runs. Only one timer runs
  at a time; starting another stops the current one.
- **GitHub issues as the picker.** The popover lists the open issues and pull requests
  assigned to you, grouped by project. Typing in the search field searches every open
  issue of your tracked repositories, plus those closed in the last 30 days, so you can
  book time on something a colleague owns or you just closed. One fine-grained token per
  GitHub organisation, read-only, stored in the Keychain.
- **Projects and clients.** A repository maps to a project, a project to a client. The
  first time an issue from an unmapped repository shows up you assign it with one click,
  and every entry you have already tracked on that repo gets the project too.
- **Entries window.** Edit start, end, project, description and tags of any entry, add
  entries by hand, delete with confirmation. Times you edit are truncated to the minute,
  so what you see is what gets rounded.
- **Reports window.** Pick a month or a date range, a client or project, the language
  (English or German), the rounding rules and the columns; see the PDF live; export it.
  Named presets remember a configuration; the built-in "Monthly timesheet" rounds every
  entry up to 15 minutes and snaps start times to the quarter hour. A warnings panel lists
  data smells in the raw entries: overlaps, duplicates, off-grid durations, empty
  descriptions.
- **Exact data, rounded report.** The database stores start and end as UTC instants and
  never a duration. Rounding and snapping happen only when a report is built, and the
  report total is always the sum of the (rounded) raw durations.
- **iCloud sync, an iPhone companion and an Apple Watch app.** Entries, projects and
  settings sync between your Macs and an iPhone through your own iCloud account; the iPhone
  app starts and stops timers and edits recent entries; the watch app runs on its own.
- **Import from solidtime.** Settings → Import reads a solidtime "detailed" CSV export,
  creating clients and projects from the file. Re-importing the same file adds nothing.
- **Nudges.** Optional notifications, Mac only, that tell you when the timer and your work
  disagree: you are prompting Claude Code in a project with no timer running, or the timer
  runs on another project. Stint never starts or stops a timer by itself.
- **Desktop recording and calendar.** Optional, Mac only: Stint notes which app and which
  pull request, repository or site was in front, and a Calendar window (today and week)
  offers the time no entry covers, to book with a click or remove.

## Install

Download `Stint-<version>.dmg` from the latest release, open it, and drag Stint onto
the Applications folder next to it. The app and the disk image are signed and
notarized; macOS opens them without a warning. It has no Dock icon; look for the clock in the menu bar.

To build it yourself:

    brew install xcodegen
    xcodegen generate
    xcodebuild -scheme Stint -configuration Debug -derivedDataPath build build
    open build/Build/Products/Debug/Stint.app

Debug builds are ad-hoc signed and need no certificate. `xcodegen generate` also writes
`Stint.xcodeproj` if you prefer Xcode.

## First run

1. **Settings → General**: your name, as it should appear on reports.
2. **Settings → GitHub**: add one fine-grained personal access token per resource owner
   (your own account counts as one, each organisation as another). Give each token read
   access to *Issues* and *Pull requests* (plus *Metadata*, added automatically) on the
   repositories you track, nothing else. The Add button tests the token before saving it.
3. **Open the popover.** Your assigned issues appear under "Unmapped". Use *Assign* to put
   each repository into a project, or create the project right there.
4. **Settings → Projects** to attach projects to clients, rename, or track a repository by
   `owner/name` before anything is assigned to you.

## Monthly run

1. Open *Reports…* from the popover, pick the month, keep the "Monthly timesheet" preset
   or your own.
2. Read the warnings panel; fix entries in *Entries…* if needed. The preview updates on
   every change.
3. *Export PDF…* writes `Timesheet_YYYY-MM.pdf` (or `Leistungsnachweis_YYYY-MM.pdf` in
   German).

## Nudges

Stint can notify you when the timer and your work disagree. It reads a log of your Claude
Code prompts. It never starts or stops a timer by itself; only a button in the
notification does.

- **No timer.** At least 2 prompts within 10 minutes in a repository that is tracked in
  Settings → Projects and mapped to a project, while no timer runs. The buttons are
  "Start #123" (when the branch name carries the number of a known issue of that
  repository) or "Start `<project>`", and "Not now". The timer starts at the first prompt of
  that run of work, never before the end of the previous entry.
- **Wrong project.** A timer with a project runs, and every prompt of the last 20 minutes
  (at least 2, counted from the timer's start) is in a repository that does not belong to
  that project, tracked or not. The buttons are "Stop at `<time>`" (the first of those
  prompts) and "Keep running".

After a nudge for a repository there is no further nudge for it for 60 minutes. While a
nudge is unanswered the menu bar title carries a "●". It only sees work that goes through
Claude Code prompts: calls, reading and thinking still need the button. Nothing about
nudges syncs to the iPhone or the Watch.

The log is `~/.claude/prompt-activity.tsv`, one line per prompt, tab-separated: UTC
timestamp, working directory, branch, `origin` remote URL. Stint only reads it.
Repositories are matched by `owner/name` from the remote URL, so worktrees and clones in
any folder match. "Start" books from the first prompt of that run of work, and the
notification shows that time. To set it up:

1. Add the hook to `~/.claude/settings.json`. It needs `jq` (`brew install jq`); without
   it no log is written and nothing reports an error. If `UserPromptSubmit` already has
   entries, append the object to that array.

   ```json
   { "hooks": { "UserPromptSubmit": [ { "hooks": [ { "type": "command", "command": "jq -r .cwd | { read -r d; printf \"%s\\t%s\\t%s\\t%s\\n\" \"$(date -u +%FT%TZ)\" \"$d\" \"$(git -C \"$d\" branch --show-current 2>/dev/null)\" \"$(git -C \"$d\" remote get-url origin 2>/dev/null)\" >> \"$HOME/.claude/prompt-activity.tsv\"; } 2>/dev/null || true" } ] } ] } }
   ```

2. Track the repository in Settings → Projects and map it to a project.
3. Turn on Settings → General → "Nudge me from Claude Code activity" and allow
   notifications. It is off by default and stored per Mac.

The sandboxed build will ask for the file instead of reading the fixed path; see
`docs/specs/2026-12-01-nudges-design.md`.

## Desktop recording

For work that leaves no trace in a timer: reviewing pull requests, coding in Rider or
VS Code, testing in the browser. It is off by default; turn it on per Mac in Settings →
Recording. No entry is ever created without a click.

**What is stored.** The name of the front app, with start and end, plus:

- GitHub pages in Chrome, Brave, Safari and Chrome apps: `owner/repo` and the issue or
  pull request number
- local pages: `localhost:port`
- sites you linked to a project: the host
- VS Code and Rider: the GitHub repository and branch, or the folder name

Never stored: window titles, full addresses, file paths, page contents, keystrokes,
screenshots, and the host of any other site. Private windows in Chrome and Brave are only
the browser's name; Safari does not tell which windows are private, so the list above
applies to them too.

Recordings stay in the database on this Mac and never sync. They are kept for the current
month and the two before it, then deleted; copies you make of the database file contain
the recordings of that moment.

**Permissions.** macOS asks for Accessibility (nothing is recorded without it) and, the
first time a browser is in front, for Automation of that browser (without it, only the
browser's name is recorded).

**From recording to project.** A repository gives the project it is mapped to, a pull
request address or a branch name with the number of a known issue gives the issue. Link
staging or production to a project in Settings → Recording; this counts from then on, not
for earlier recordings. Time in the terminal gets its project from the prompt log (see
Nudges), if you have set that up.

**Calendar.** *Calendar…* in the popover shows booked entries and open recordings for today
or a week. *Book* creates a normal entry, × removes a recording, and Settings → Recording
restores it. Deleting a booked entry brings the recording back. Click a booked entry to
split it at any minute or to merge it with the next one of the same project and day; a gap
between the two becomes booked time. Report presets that round every entry, like "Monthly
timesheet", can bill a different total afterwards. The start and end can be changed there too.

In the week view, drag a booked entry to move it, also to another day, or drag its top or
bottom edge to change the start or end. Times land on 5 minutes; the side panel takes any
minute. Time that is booked on another entry is refused.

Recording pauses after 5 minutes without input and while the screen is locked. A pause of
up to 15 minutes without input still counts when the same work is in front before and
after it, so reading is not lost. Pieces shorter than 5 minutes join the work next to
them.

## Where the data is

`~/Library/Application Support/Stint/stint.sqlite`, a plain SQLite file you
can open with any SQLite client and back up by copying. Settings → General can move it;
the app copies the current database to the new place. If you put it on a synced folder
(iCloud Drive, Dropbox), run the app on one machine only: SQLite files do not merge.

The GitHub tokens are in the login Keychain, never in the database.

## Sync and iPhone

Stint syncs between your Macs and an iPhone through your own iCloud account. Nothing
goes through any other server; the data sits in the CloudKit private database, in a
custom zone, and only you can read it. Entries, clients, projects, repository mappings
and report presets sync. Saves use CloudKit change tags: a push that hits a record
changed on the server in the meantime is retried after the next pull.

- **Conflicts.** Per row, the last writer wins. Deletions win over edits.
- **One running stint.** If two devices start a timer, the later start wins and the
  earlier one is booked up to that moment.
- **The phone keeps three months.** The current month plus the two before it. Older
  entries are pruned from the phone only; the Mac and CloudKit keep everything. The
  phone's month total is exact and unrounded.
- **GitHub tokens** travel through iCloud Keychain, so you add them once.
- **Status.** Settings shows the sync status line and a "Sync now" button.

The iPhone app is installed from Xcode (scheme `StintMobile`) or from TestFlight.
Every build, Debug and Release on the Mac as well as the iPhone app, uses the production
CloudKit environment, so there is exactly one copy of your data in iCloud.

### Apple Watch

The watch app is standalone: it starts, stops and restarts timers, and starts one from
your recent entries or your assigned issues. It keeps the current month, shows the running
stint in a complication, and syncs when it comes to the foreground, after every tap, when
iCloud pushes a change made on another device, and about every 30 minutes in the
background (watchOS decides the exact moment of pushes and refreshes). To receive pushes
the watch app asks for provisional notification permission; it shows no prompt and posts
nothing. Settings on the watch and the phone show whether pushes arrive. watchOS does not
redraw a complication for a change the app learns in the background, so the complication
also asks iCloud itself whenever watchOS lets it refresh (about every 15 to 60 minutes): a
stint started or stopped elsewhere shows up there without opening the app. It installs
with the iPhone app from Xcode (the scheme `StintWatch` runs it on a paired watch) or from
TestFlight. There is no GitHub token on the watch: the Mac and the phone publish the
assigned-issue list through iCloud.

## Development

The logic lives in the Swift package `TimeCore` (storage, rounding, report model, PDF
rendering, CSV import, GitHub client); `App/` is a thin SwiftUI layer on top. Tests:

    cd TimeCore && swift test

Pull requests run them too (`.github/workflows/tests.yml`).

One test is environment-gated: `docs/parity.md` describes how the report was verified
against an independent reference implementation. Design notes are in `docs/design.md`.

The Debug configuration signs automatically with the team, because the iCloud entitlement
needs a real identity. To try things without touching your data, quit Stint and
run `open -n --env STINT_TEST_DB=/path/to/test.sqlite build/Build/Products/Debug/Stint.app`:
a Debug build then opens that file and never syncs. Contributors without a team can build with
`xcodebuild ... CODE_SIGNING_ALLOWED=NO`, which skips signing; sync is then off.

### Release build

`scripts/release.sh` builds a Release configuration signed with the Developer ID
Application certificate (hardened runtime, secure timestamp), notarizes it with
`notarytool`, staples the ticket, packs it into a drag-to-Applications disk image
(`scripts/dmg/`, built with dmgbuild in a throwaway virtualenv), signs, notarizes and
staples the image too, and writes `dist/Stint-<version>.dmg`. It always builds from
scratch in `build-release/`. `--no-notarize` skips both notarizations.

One-time setup for local notarization (an app-specific password stored in the login
keychain):

    xcrun notarytool store-credentials stint-notary --apple-id <apple-id> --team-id <team-id>

`scripts/release.sh --no-notarize` builds and signs without Apple credentials. The version
comes from `MARKETING_VERSION` in `project.yml`; the build number is the commit count.
The script stops early unless a provisioning profile named `Stint Developer ID` is
installed.

Release builds use the CloudKit production environment, so before the first release that
syncs, do these once:

1. In the developer portal, create the iCloud container `iCloud.io.artnim.stint` and enable
   iCloud (CloudKit) and Push Notifications on the App IDs `io.artnim.stint` and
   `io.artnim.stint.ios`.
2. Create a Developer ID provisioning profile named exactly `Stint Developer ID` for
   `io.artnim.stint`, download it and install it (double-click). Xcode 16 and later keep
   profiles in `~/Library/Developer/Xcode/UserData/Provisioning Profiles`, older Xcode in
   `~/Library/MobileDevice/Provisioning Profiles`.
3. Export the newest matching profile and store it as a repository secret:

       p=$(find ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles \
             ~/Library/MobileDevice/Provisioning\ Profiles -name '*.provisionprofile' -print0 2>/dev/null |
           xargs -0 ls -t | while IFS= read -r f; do
             [ "$(security cms -D -i "$f" | plutil -extract Name raw -o - -)" = "Stint Developer ID" ] && echo "$f"; done | head -1)
       base64 -i "$p" | gh secret set MACOS_PROVISIONING_PROFILE_BASE64 --repo artnim/stint

4. In the CloudKit Console, open the container, Schema, and choose Deploy Schema Changes to
   Production, after the development schema has the record types the first sync creates,
   plus `AssignedIssues`, which watch release step 1 adds by hand. Without this a release
   build cannot sync.
5. Tag the release.

Watch release steps (do these before any 0.3.0 build runs, and in this order):

1. In the CloudKit Console, open the container, Development schema, Record Types, and add
   the record type `AssignedIssues` with the fields `fetchedAt` (Date/Time), `payload`
   (String), `modifiedAt` (Date/Time) and `modifiedBy` (String). Then choose Deploy Schema
   Changes to Production. Every build uses the Production environment, so a first sync does
   not create this type. Until it is deployed, a 0.3.0 Mac or phone build reports sync
   failures.
2. In the developer portal, create the App Group `group.io.artnim.stint`.
3. Create the App ID `io.artnim.stint.ios.watchkitapp` with iCloud (the Stint container)
   and App Groups.
4. Create the App ID `io.artnim.stint.ios.watchkitapp.widget` with iCloud (the Stint
   container) and App Groups.

### Release via GitHub Actions

Pushing a tag `vX.Y.Z` that matches `MARKETING_VERSION` runs `.github/workflows/release.yml`:
tests, a signed and notarized build via `scripts/release.sh`, and a GitHub release with
the DMG. It needs six repository secrets: `MACOS_CERT_P12_BASE64` and
`MACOS_CERT_PASSWORD` (the Developer ID Application identity exported from Keychain
Access), and `APP_STORE_CONNECT_KEY_P8`, `APP_STORE_CONNECT_KEY_ID`,
`APP_STORE_CONNECT_ISSUER_ID` (an App Store Connect API key, used by `notarytool` and by
the TestFlight upload; it needs the Admin role so automatic signing can create the
distribution certificate and profiles), and `MACOS_PROVISIONING_PROFILE_BASE64` (the
`Stint Developer ID` profile, see above).

After the Mac release, a second job uploads the iPhone app, with the watch app and its
complication inside, to TestFlight via `scripts/testflight.sh`. The build number is the
commit count, as on the Mac. `scripts/testflight.sh` also runs locally with the Apple ID signed in to Xcode;
`--no-upload` stops after exporting the `.ipa`.

All workflows run on the self-hosted runner Milliways. It must be on and logged in, with
XcodeGen installed and a current Xcode selected (`xcode-select`), because App Store Connect
requires a current SDK. Keep the repository private, or require approval for all outside pull
requests first: the runner is a personal Mac.

    git tag v0.1.0 && git push origin v0.1.0

### TestFlight, one-time setup

1. In App Store Connect, add a new iOS app with the bundle ID `io.artnim.stint.ios`. The
   store name only matters if the app is ever published.
2. Give the API key in the repository secrets the Admin role (Users and Access →
   Integrations → App Store Connect API).
3. After the first build is processed, add yourself as an internal tester in TestFlight and
   install Stint from the TestFlight app on the iPhone; the watch app follows. Internal
   testing needs no App Review.

## Credits

Stint was designed and built by Martin Hans together with Claude, Anthropic's coding
assistant: the design discussion, the implementation plan, the code and its reviews were
done in Claude Code sessions, and every commit carries a `Claude-Session` link to the
session it came from. Besides being the tool Martin tracks his own time with, the project
is how he is learning Swift, so expect the code to be read and reworked as that goes on.
The report layout and rounding rules follow a Python tool Martin used before; the numbers
were verified against it.

## License

MIT, see `LICENSE`.
