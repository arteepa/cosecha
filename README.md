# Cosecha

A local, personal take on [Harvest](https://www.getharvest.com/) time tracking. No account, no server:
everything lives in a SQLite file on your Mac.

![Popover](docs/popover.png)

## Milestone 1: menu bar tracker

- Menu bar icon; shows the running timer (`H:MM`) while tracking
- Track time against multiple projects, each with an optional **task** and optional **notes**
- One timer runs at a time (like Harvest): starting another stops the current one
- Start/stop/resume from the list; restarting an entry from a past day starts a new one today
- Add time manually (`1:30`, `1.5`, `90m`, `2h`) on any day; edit or delete entries
- Day navigation (⌘← / ⌘→, ⌘T for today), day and week totals
- **Manage…** window for projects (color, client, archive), tasks and clients
- Timers survive relaunching when auto-stop on quit is off (start time is stored, not counted in memory)

## Open at login

Cosecha adds itself to macOS Login Items the first time it runs as an app, so it is back in the
menu bar after a restart. Turn it off in Manage… → **Timer** → *Open Cosecha when I log in*
(it also appears in System Settings → General → Login Items). It uses `SMAppService.mainApp`,
which points at the app's current location, so run it from `/Applications`, not `build/`.

## Auto-stop

Like Clockify's Mac app, the timer can stop by itself (Manage… → **Timer**). Time is cut at the
moment of the event, and the popover says why the timer stopped, with a Resume link.

| Setting | Default | Notes |
|---|---|---|
| Mac goes to sleep / lid closes | on | `NSWorkspace.willSleepNotification` |
| Screen locks | off | `com.apple.screenIsLocked` |
| Cosecha quits / Mac shuts down or logs out | on | also stops a timer left by a crash at its last heartbeat (`timer_alive_at`, refreshed every 30 s) |
| Every day at a set time | off | also applied on wake/launch for a stop time missed while asleep or closed |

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
Schema lives in `Sources/Cosecha/Database.swift`: `clients`, `projects`, `tasks`, `time_entries`.
`time_entries.seconds` is the accumulated time; `timer_started_at` is set while running and
`timer_alive_at` is its heartbeat.

Dev aid: `COSECHA_DB=/tmp/demo.sqlite build/Cosecha.app/Contents/MacOS/Cosecha --snapshot /tmp/shots`
renders the popover and Manage window to PNGs.

## Reference

The data model mirrors what REA (`npx rea-agents`) found in Harvest's own Mac app (v2.5.7):
a Core Data model with `HProject`, `HTask`, `HClient` and `HDayEntry` (`spentAt`, `hours`,
`notes`, `timerStartedAt`), a single running timer, idle-time correction, and a global shortcut.

## Next milestones (ideas)

- Idle detection ("you were away 25 min, discard?"), global start/stop shortcut
- Reports: week/month views, per-project/client totals, CSV export
- Billable flags and rates per project/task, budgets
