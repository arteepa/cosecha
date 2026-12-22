# Cosecha roadmap

Local Mac app only; the web app is out of scope for now. Feature evidence from Harvest for Mac is in
[harvest-mac-feature-analysis.md](harvest-mac-feature-analysis.md).

## ✅ Milestone 1: menu bar tracker (done)

- Menu bar timer; multiple projects with optional task and notes
- One running timer; start, stop, resume; restarting a past entry starts a new one today
- Manual time (`33` = minutes, `1:30`, `2h`), edit, delete; day navigation; day and week totals
- Manage window: projects (color, client, archive), tasks, clients
- Local SQLite database; timers survive restarts

Added since:
- Live `H:MM:SS` clock with a green "running" dot in the menu bar
- **Auto-stop** (Manage › General), cut at the moment of the event:
  sleep or lid close (on), screen lock (off), quit/shutdown/log out (on), a daily time (off).
  The popover explains why the timer stopped and offers Resume.
- **Crash recovery**: a 30-second heartbeat stops a timer left running by a crash at its last heartbeat
- **Open at login** (Manage › General), with a link to System Settings when macOS asks for approval

## ✅ Milestone 2: never lose time (done)

- **Idle detection** (Manage › General, default after 10 min without keyboard or mouse input).
  When you're back, a small window offers Harvest's four choices: keep the idle time; remove it
  and keep timing; stop the timer at the moment you went idle; or move the idle time to a new
  entry (project, task, notes). If auto-stop on sleep is off, sleep counts as idle time.
- **Global shortcuts** (Manage › Shortcuts, recordable): show or hide Cosecha (⌃⌥⌘T),
  stop the timer or restart the last entry (⌃⌥⌘S), new entry (⌃⌥⌘N)
- **Delete confirmation** in the edit form and the right-click menu

## ✅ Milestone 3: faster entry and overview (done)

- **Week bar** under the date: each day of the week with its total; click a day to open it
- **Favorites**: pinned project + task pairs shown as chips at the top of the popover; one click
  starts a timer. Add with the ☆ in the entry form, from an entry's right-click menu, or in
  Manage › Favorites (drag to reorder)
- **Project picker** with type-to-search (project or client name), most-used projects first,
  then grouped by client; arrow keys and Return work
- **Start and end times** (optional) on entries: timers fill them in, manual entries can set them
  (`9:00`, `14:30`, `2:30pm`); typing both fills in the duration
- **Time summary**: click *Week* in the footer for today, yesterday, this week and this month

## ✅ Milestone 4: local reports (done)

- **Reports window** (popover footer › Reports, ⌘R): today, yesterday, this or last week or month,
  this year, all time or a custom range; filter by client, project, task and billable;
  totals, billable hours and amount; group by client, project, task or day; list of entries
- **Billable** flag and **hourly rate** per project and per task, plus a default rate and currency
  (Manage › Billing). An entry is billable when its project and task are; its rate is the task's,
  else the project's, else the default
- **CSV export** of whatever the report shows (RFC 4180; one row per entry with start, end,
  decimal hours, billable, rate and amount)
- **Automatic backups** (Manage › Data & Backups): a daily copy of the database, next to it or in iCloud
  Drive or any folder, keeping the last 14 (configurable); *Back Up Now* and *Show Backups*
