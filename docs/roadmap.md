# Cosecha roadmap

Local Mac app only; the web app is out of scope for now. Feature evidence from Harvest for Mac is in
[harvest-mac-feature-analysis.md](harvest-mac-feature-analysis.md).

## ✅ Milestone 1: menu bar tracker (done)

- Menu bar timer; multiple projects with optional task and notes
- One running timer; start, stop, resume; restarting a past entry starts a new one today
- Manual time (`1:30`, `1.5`, `90m`), edit, delete; day navigation; day and week totals
- Manage window: projects (color, client, archive), tasks, clients
- Local SQLite database; timers survive restarts

Added since:
- Live `H:MM:SS` clock with a green "running" dot in the menu bar
- **Auto-stop** (Manage › Timer), cut at the moment of the event:
  sleep or lid close (on), screen lock (off), quit/shutdown/log out (on), a daily time (off).
  The popover explains why the timer stopped and offers Resume.
- **Crash recovery**: a 30-second heartbeat stops a timer left running by a crash at its last heartbeat
- **Open at login** (Manage › Timer), with a link to System Settings when macOS asks for approval

## ▶️ Milestone 2: never lose time (next, mostly done)

Already done: auto-stop on sleep/lock/quit, crash recovery, open at login.

Left:
1. **Idle detection** for keyboard and mouse inactivity, after a threshold (default 10 min).
   When you come back, choose like in Harvest:
   - keep the idle time and keep timing
   - remove the idle time and keep timing
   - stop the timer at the moment you went idle
   - move the idle time to a new entry (pick project, task, notes)

   Sleep is already handled by auto-stop. If auto-stop on sleep is off, sleep counts as idle time instead.
2. **Global shortcuts**, recordable in Settings (defaults ⌃⌥⌘T / S / N):
   show or hide Cosecha, stop the timer or restart the last entry, new entry.
3. **Delete confirmation** for entries (from the edit form and the right-click menu).

## Milestone 3: faster entry and overview

- **Week bar** in the popover: seven days with daily totals; click a day to jump to it
- **Favorites**: pinned project + task pairs, reorderable, one click to start
- **Project picker** with type-to-search, most-used projects first, grouped by client
- **Start and end times** on entries (optional), editable
- **Time summary**: today, yesterday, this week, this month

## Milestone 4: local reports

- **Reports window**: any date range; totals by client, project and task; list of entries
- **Billable** flag and **hourly rate** per project and task; billable amounts in reports
- **CSV export** of entries for any range or filter
- **Automatic backups** of the SQLite file (e.g. daily copy to iCloud Drive, keep the last N)

## Milestone 5: extras (pick à la carte)

- **Calendar suggestions** from your Mac's calendars (EventKit), turned into entries with one click
- **Automation**: `cosecha://start?project=…` URL scheme and Shortcuts actions (start, stop, log time)
- **"You're not tracking" reminder** (local notification) during work hours
- Display options: hours as `H:MM` or decimal, show in Dock, require notes
- Detachable floating window for the timesheet

## Later

- Web app and an API over the same data (deferred)
