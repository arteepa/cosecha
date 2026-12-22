# Cosecha

A local, personal take on [Harvest](https://www.getharvest.com/) time tracking. No account, no server:
everything lives in a SQLite file on your Mac.

![Popover](docs/popover.png)

## Milestone 1: menu bar tracker

- Menu bar icon; shows today's total (`H:MM:SS`), ticking while a timer runs; the popover header adds the day's billable amount
- Track time against multiple projects, each with an optional **task** and optional **notes**
- One timer runs at a time (like Harvest): starting another stops the current one
- Start/stop/resume from the list; restarting an entry from a past day starts a new one today
- Add time manually (`33` is minutes, `1:30` is hours and minutes; `90m` and `2h` also work) on any day; edit or delete entries
- Day navigation (⌘← / ⌘→, ⌘T for today), day and week totals
- **Manage…** window (⌘,) with a sidebar: projects (color, client, archive), tasks, clients, favorites and billing, then General, Shortcuts and Data & Backups settings (⌘1–⌘8 jump between pages)
- Timers survive relaunching when auto-stop on quit is off (start time is stored, not counted in memory)

## Since then

See [docs/roadmap.md](docs/roadmap.md) for details. In short:

- **Milestone 2, never lose time**: idle detection with Harvest's four choices, global shortcuts
  (⌃⌥⌘T show/hide, ⌃⌥⌘S stop or restart the last entry, ⌃⌥⌘N new entry), delete confirmation
- **Milestone 3, faster entry**: week bar with daily totals, favorites (one-click timers),
  searchable project picker with most-used first, optional start/end times, time summary
- **Milestone 4, reports**: Reports window (⌘R from the popover) with ranges, filters, grouping,
  billable hours and amounts; billable flags and hourly rates (Manage › Billing); CSV export;
  automatic daily backups (Manage › Data & Backups)

## Open at login

Cosecha adds itself to macOS Login Items the first time it runs as an app, so it is back in the
menu bar after a restart. Turn it off in Manage… → **General** → *Open Cosecha when I log in*
(it also appears in System Settings → General → Login Items). It uses `SMAppService.mainApp`,
which points at the app's current location, so run it from `/Applications`, not `build/`.

## Time away

Like Harvest, the timer never stops by itself (Manage… → **General** → "Ask about time away").
When one of these happens while a timer runs, the timer keeps going and, once you're back
(awake, unlocked, relaunched), a floating window asks whether to keep the time since then,
remove it and keep timing (up to the click), or remove it and stop the timer at that moment.
Several events while away count from the earliest; under a minute away isn't asked about.
The pending event is kept in UserDefaults (`interruption.pending`) so a quit doesn't lose it.

| Setting | Default | Asks when | Notes |
|---|---|---|---|
| Mac goes to sleep / lid closes | on | on wake (or unlock) | from the last input if you were idle before |
| Screen locks | off | on unlock | same |
| Cosecha quits / Mac shuts down or logs out | on | next launch | a crash counts from the last heartbeat (`timer_alive_at`, every 30 s) |
| Every day at a set time | off | right away | once per day; also on wake/launch if missed |

## Build and run

Requires macOS 14+ and Xcode 16 / Swift 6 toolchain.

```bash
scripts/build-app.sh          # -> build/Cosecha.app (ad-hoc signed)
open build/Cosecha.app
swift test                    # model/timer logic tests
```

To install it (needed for open at login), copy it to `/Applications`:

```bash
pkill -x Cosecha; rm -rf /Applications/Cosecha.app && ditto build/Cosecha.app /Applications/Cosecha.app && open /Applications/Cosecha.app
```

## Data

`~/Library/Application Support/Cosecha/cosecha.sqlite` (override with `COSECHA_DB=/path/to.sqlite`).
Schema lives in `Sources/Cosecha/Database.swift` (append-only migrations, `PRAGMA user_version`):
`clients`, `projects` (with `billable`, `hourly_rate`), `tasks` (same), `time_entries` and `favorites`.
`time_entries.seconds` is the accumulated time; `timer_started_at` is set while running and
`timer_alive_at` is its heartbeat; `started_at`/`ended_at` are the optional wall-clock times.

Backups are made with `VACUUM INTO`, so they are consistent even while Cosecha is running.
To restore one, quit Cosecha and put it in place of `cosecha.sqlite`.

Dev aid: `COSECHA_DB=/tmp/demo.sqlite build/Cosecha.app/Contents/MacOS/Cosecha --snapshot /tmp/shots`
renders the popover, every Manage page, project picker, idle prompt and Reports window to PNGs.

## Reference

The data model mirrors what REA (`npx rea-agents`) found in Harvest's own Mac app (v2.5.7):
a Core Data model with `HProject`, `HTask`, `HClient` and `HDayEntry` (`spentAt`, `hours`,
`notes`, `timerStartedAt`), a single running timer, idle-time correction, and a global shortcut.

See [docs/roadmap.md](docs/roadmap.md) for what each milestone added.
