# Changelog

## Unreleased

- Snooze an update until tomorrow or next week.
- Optional nightly unattended install for apps that aren't open.
- Keep the previous copy after an in-place download update with Restore in Settings and confirmed cleanup after two weeks.

### November 27 UI and UX pass
- Row messages are neutral; only errors get an orange symbol (with a Copy button). Status green/orange now colours symbols, not caption text.
- Update all shows a spinner only on the active row, "Waiting" on queued rows, and "Updating 2 of 7…" in the header and footer. Its tooltip names the running apps it will quit and reopen.
- Package handoff: the row shows "Opened in Installer" (no second download), and Refresh checks again when Installer quits. Self-updating apps opened by Refresh trigger a re-check when they quit. One notice wording everywhere.
- Browsers and self-updating apps consistently show "Open", with a details line explaining the handoff; "App Store" is now "Open App Store".
- Rows are shorter (chevron instead of a details line); the popover height follows its content up to the previous 520 pt.
- GitHub release notes render inline Markdown without raw headings; long notes use Show more instead of a nested scroll view.
- Version/source lines truncate in the middle with a full tooltip; VoiceOver reads each row as one sentence and offers Skip, Remind, Ignore and Show in Finder actions.
- Disabled install buttons explain why. Skip and Ignore are disabled while that app is installing.
- "Last checked" stays current; success banners clear after 30 seconds; the header symbol prefers in-progress over old failures and the subtitle counts sources that couldn't be checked.
- Menu bar: right-click menu (Check Now, Update All, Settings…, Quit), an in-progress icon during installs, the system menu bar font, and a count that updates during installs. The popover takes keyboard focus when opened.
- Notifications: clicking opens the popover; single in-place updates get an Update button. Permission is asked with the first update to announce, alerts only (no badge).
- New: check on open when the last result is older than 15 minutes, "Recently updated" (last five installs), "Remind me in a week" per app (reset in Settings), download size in details for GitHub and Sparkle sources, Copy details for failures, and the Refresh version plus Check Now in Settings.
- Motion: row insert/remove, expand/collapse, banners and the tool summary animate at 0.2 s ease-out, and all of it respects Reduce Motion.

- Pin AppUpdater to `e40e410` and reflect live self-update status in Settings and popover Quit state.
- Fall back to per-app stable feeds, public `/releases/latest` HEAD redirects, or local `AppUpdater.Status` when GitHub's anonymous API returns HTTP 403/429, and show clearer 403/429/5xx failure messages.
- Extract third-party ZIP casks with `bsdtar` and validate against escaping symlinks, hard links, and unsupported file types before staging.
- Refresh Login Item status when Settings appears or activates, and add an "Open Login Items Settings…" button when approval is needed.
- Clear delivered update notifications once updates are installed or no updates remain.

## 0.1.7

- Show the installed version, last successful check, and pending restart for apps that use AppUpdater.
- Open those apps to apply updates through their own safety checks.
- Offer verified recovery for a previous app bundle when an update has yet to confirm startup.


## 0.1.5 - 2026-10-27

- Update all now includes my ZIP-only apps (StatBar, Cutdown, SnipBar, Tweaks, TVBar): their GitHub releases install in place, verified against my Team ID, instead of opening the release page. UpdateBar still updates itself through AppUpdater.

## 0.1.4 - 2026-10-26

- Install stable UpdateBar updates automatically at launch (Settings > UpdateBar, on by default). A failed update stops retrying after two tries.

## 0.1.3 - 2026-10-23

- Add signed ZIP self-updates through AppUpdater, preserving save and busy safeguards.
- Publish a notarized Apple Silicon release requiring macOS 27 or later.

## 0.1.1 (3) — 2026-10-23

- Requires macOS 27 or later.
- Fix a startup exception by keeping background-check tolerance below its interval.

- Package updates show “Install…” and explain how to finish in Apple’s Installer.
  Update all includes only updates that UpdateBar can finish itself.
- Preserve recent staged packages across relaunches and skip cleanup while Installer is open.
- Prevent normal Quit from interrupting an active update.
- Show app/tool update progress and successful app-batch results.
- Add explicit release-note controls, Command-R refresh, and selectable failure details.
- Block installer entry points during checks and isolate package-cache regression tests.
