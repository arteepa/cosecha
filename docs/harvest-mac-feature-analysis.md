# Harvest for Mac: feature analysis (local app only)

Source: Harvest for Mac 2.5.7 (`/Applications/Harvest.app`, bundle `com.getharvest.harvestxapp`), inspected
statically with REA (`decode-interface-builder`, `inspect-native-dispatch-metadata`) plus the binary's
strings and its Core Data model. Nothing was executed or decompiled; the evidence is class, method and
string names, so behavior details are inferred from them.

Scope: features of the Mac app itself. Account and server features (sign-in, SSO, MFA, sync,
multiple accounts, team status, invoices, expenses, approvals) are left out. The web app is out of scope for now.

## What the app is made of

| Area | Evidence (classes / strings) |
| --- | --- |
| Menu bar item + timesheet popover | `StatusItemController`, `StatusItemView`, `RunningTimerIndicatorView` (animated clock hand while running), `TimesheetViewController` |
| Detachable window | `HarvestWindow` (`attach`/`detach`, snap points, arrow), `MainWindowAttached`, "Menu bar mode", `toggleAttach:` |
| Week summary bar | `WeeklySummaryBarView` (7 day cells with daily totals, prev/next, today), `weekStartDay`, "displays your daily time totals for the week" |
| Time entry form | `TimeEntryViewController`, `EditTimeEntryViewController`, `ProjectAutocompleter`, `TaskAutocompleter`, `HarvestDatePickerPopover`, "Notes (optional)" / "Notes (required)" |
| Favorites | `HFavorite` (project+task, `displayOrder`), `FavoritesPickerViewController` (drag to reorder, double-click to start), `FavoritesToggleButton`, "Remove from Favorites" |
| Row actions | `TimesheetRowView`/`TimesheetRowMenu`, `TimesheetRowStartButton`, "Edit Entry", "Delete Entry", "Are you sure you want to delete this time entry?" |
| Start/end timestamps | `HDayEntry.startedAt/stoppedAt`, `isTimestampTimerWithStartAndEndTimes`, `startAndEndTimesInLocalTZ` |
| Idle detection | `IdleTimer` (sleep/wake, screen sleep), `IdleTimeViewController`, "Detect idle time after", `IdleMinutesThreshold` |
| Global shortcuts | `HotKeysManager` (MASShortcut): "Start a new timer", "Show/hide timesheet", "Show time summary", Favorites; "Restore Default Shortcuts" |
| Time summary | `TimeSummaryViewController`: "total hours for this week, this month, yesterday, and today" |
| Preferences | `PreferencesViewController`: idle threshold, shortcuts, "Show in dock and app switcher" (`HideInDock`), time format override (`HoursMinutes` vs decimal), launch at login (`HarvestLaunchHelper.app`) |
| Clock drift check | `ClockDriftMonitor` (NTP): warns if the system clock is off |
| Calendar import | `HarvestCalendarNetworkOperation` (`/api/v2/calendar_events`): pulls Google/Outlook events as entry suggestions. This goes through Harvest's servers |
| Small touches | `TimeQuotations` (quotes in the empty state), `WhatsNewViewController`, low-disk alert, `harvest://` URL scheme (`URLSchemeManager`) |

### Idle detection in detail

When the Mac was idle while a timer ran (keyboard/mouse inactivity past the threshold, or sleep), Harvest shows:

> "Hey! You've been idle while tracking time. How would you like to handle your idle time?"

with four choices (exact strings in the binary):

1. **Continue Timing and Keep Idle Time**
2. **Continue Timing and Remove Idle Time**
3. **Stop Timer and Remove Idle Time**
4. **Add Idle Time as a New Entry**

Edge cases it handles: the timer was stopped or edited elsewhere while idle (discard the prompt), and the
idle window appears even when the popover is closed (`IdleTimeWindow`).

### Data model details worth copying

- Project → task assignments with billable / non-billable per task (`billableTasks`, `nonBillableTasks`), project `code`, `billBy`, `rate`, task `rate`.
- Entries can be **locked** (`isLocked`, `lockedReason`) once approved or invoiced.
- **Notes required** can be switched on (`dayEntryNotesRequiredAt`); "Unable to start. Showing new entry popover due to missing notes."
- Project picker is sorted by **frequency of use** (`frequencyOfUseInDayEntries`, `countForEntries:fromNumberOfWeeksAgo:`) and grouped by client.

## Gap analysis vs Cosecha (milestone 1)

| Feature | Harvest | Cosecha today | Value for personal use |
| --- | --- | --- | --- |
| Menu bar timer, running time in bar | ✅ (animated icon) | ✅ (time text) | done |
| Multiple projects, optional task + notes | ✅ | ✅ | done |
| One running timer, resume, past-day restart | ✅ | ✅ | done |
| Manual hours, edit, delete | ✅ | ✅ (no delete confirmation) | done |
| Clients, task list, archive | ✅ | ✅ | done |
| **Idle detection + 4 recovery choices** | ✅ | ❌ | **High**: the main reason to use a native tracker |
| **Global shortcuts** (new timer, toggle popover, stop) | ✅ | ❌ | **High** |
| **Launch at login** | ✅ | ❌ | **High**: otherwise tracking stops after a reboot |
| **Week bar** with daily totals | ✅ | partial (week total only) | **High**: quick overview plus navigation |
| **Favorites / quick start** (pinned or frequent project+task) | ✅ | partial (defaults to last used project) | **High** |
| Project picker search + frequency sort | ✅ (autocomplete) | ❌ (menu picker) | Medium: matters once there are 10+ projects |
| Start/end timestamps per entry | ✅ | ❌ (duration only) | Medium: useful for "what did I do at 3pm" |
| Time summary (today, yesterday, week, month) | ✅ | partial | Medium |
| Detachable / floating window | ✅ | ❌ (Manage window only) | Low–Medium |
| Time format: `H:MM` vs decimal | ✅ | ❌ (`H:MM` only) | Low |
| Show in Dock option | ✅ | ❌ (menu bar only) | Low |
| Notes required setting | ✅ | ❌ | Low |
| Delete confirmation / undo | ✅ (confirm) | ❌ | Low (cheap to add) |
| Billable flags, rates, project codes | ✅ (data model) | ❌ | Medium later: feeds reports and invoices |
| Locked entries | ✅ (approval) | ❌ | Low: maybe a "lock week" for personal invoicing |
| Calendar import | ✅ (via server) | ❌ | Medium: could use **EventKit** locally, no server needed |
| Clock drift check | ✅ | ❌ | Skip: macOS keeps time; Cosecha stores wall-clock start times |
| Reminders ("you're not tracking") | server-side email/push | ❌ | Medium: local notifications can do it |
| `harvest://` URL scheme | ✅ | ❌ | Low: `cosecha://start?project=…` would enable Shortcuts/Raycast |
| Quotes, What's New, low-disk alert | ✅ | ❌ | Skip |

Things Cosecha could do better because everything is local:

- **Reports** need no network: per project/client/task totals for any range, CSV export, all from SQLite.
- **Calendar** via EventKit reads local calendars directly; no OAuth.
- **Automation**: a URL scheme or App Intents (Shortcuts) to start/stop, since there's no API to call.
- **Backups**: periodic copy of the SQLite file, e.g. into iCloud Drive.

## Proposed next milestones

**Milestone 2: "never lose time"** (core tracker reliability)
- Idle detection with Harvest's 4 choices plus sleep/wake handling; threshold in a new Preferences window
- Launch at login (`SMAppService`)
- Global shortcuts: toggle popover, start/stop last timer, new entry
- Delete confirmation (or undo)

**Milestone 3: "faster entry and overview"**
- Week bar with per-day totals in the popover (click to jump to a day)
- Favorites (pinned project+task, reorder, one-click start) plus frequency-sorted project picker with type-to-search
- Optional start/end timestamps on entries

**Milestone 4: "local reports"**
- Reports window: range picker; totals by client/project/task; billable flags and hourly rates
- CSV export; automatic SQLite backups
- Optional: EventKit calendar suggestions, `cosecha://` URL scheme / Shortcuts actions, local "not tracking" reminder
