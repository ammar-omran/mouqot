# Mouqot — weekly time budgets for the Omarchy bar

A bar widget + popup for **timeboxing** your week in **Friday–Thursday
weeks**, using the timeboxing technique: each task's weekly target is
placed into named blocks of the day (partitions) on specific weekdays.
Each task has a weekly target (e.g. `10h/week`); work is tracked against
it with a live timer and manual logs, and the remaining work is averaged
over the days you still have to do it.

![Mouqot panel — live timer, week progress, and a task scheduled into today's partition](preview.png)

## Concepts

- **Week** — always Friday → Thursday. On Friday the consumed counters
  reset for the new week; the finished week stays available in the
  panel's *Last week* section (`consumed / target · left at close`).
  On Thursday (the last day) the panel warns how much is still remaining.
- **Partitions** — your day is split into named, fully custom blocks
  (seeded as Morning 05–12, Afternoon 12–18, Evening 18–23,
  Night 23–05). Rename, retime, add and delete partitions under
  **Partitions** in the panel. A partition whose end ≤ start wraps past
  midnight. Deleting one prunes it from every task schedule.
- **Tasks** — a name, a weekly target in hours/minutes, a color, and a
  **schedule**: any combination of weekdays (Fri–Thu) × partitions.
  Recurring: the template repeats every week, only the consumed counter
  resets.
- **Per-day average** — `remaining ÷ scheduled days left in the week`
  (today included). If all of a task's scheduled days have passed, the
  whole remainder is due “today” and the row is marked *overdue*. Tasks
  without a schedule spread over the remaining calendar days.

## Bar widget

- No timer running: `◷ 3.5h today` — the sum of today's per-task
  per-day averages for everything scheduled today.
- Timer running: `▶ Math 01:38 · 3.5h today` (paused shows `❚❚`).
- Hover for the per-task breakdown of today's remaining work.
- **Left click** opens the panel, **right click** opens the partitions
  editor, **middle click** pauses/resumes the timer.
- Vertical bars show just the clock glyph.

## Panel

- **Live timer card** for the current (“holding”) task: Start/Pause,
  +15m manual log, Stop (credits the session and clears the timer).
  Starting another task credits the previous session first. The timer
  persists `startedAt`, so it stays correct across shell restarts and
  is credited to the week in which it started if a Friday passes.
- **Now** strip: the current partition and what is scheduled in it,
  with the block's remaining average.
- **Tasks**: remaining time, % of target, per-day average and days
  left, progress bar, and Start / +15m / Edit / Delete actions
  (delete asks once: `Delete → Sure?`). Edit also lets you correct
  this week's consumed hours/minutes if the timer missed time.
- **New/Edit task**: name, weekly hours + minutes, color swatch, and a
  day × partition tap matrix (Fri → Thu, today highlighted).
- **Last week**: frozen results of the previous Friday–Thursday week.
- Keyboard: `n` new task, `p` partitions, `r` refresh, `Esc` back/close,
  `Tab` switches bar panels. Form fields take normal text editing;
  `Esc` in a field cancels the form, `Enter` saves it.

## Data

All state lives in one JSON file:

```
~/.local/state/omarchy/mouqot/state.json   ($XDG_STATE_HOME honored)
```

`tasks` + `partitions` are the reusable templates; `weeks[weekKey]`
maps a Friday date to consumed seconds per task; `active` is the
running/paused timer. Delete the file (and restart the shell) to start
over. Hand-editing is safe — values are coerced on load, within these
bounds: reads are capped at 8 MiB + 1 byte and overflow is rejected
before parsing, at most
256 tasks / 32 partitions / 224 schedule slots per task are retained,
and only the most recent 104 weeks of history (256 entries each) are
kept.

If the file is malformed, the wrong shape, oversized, or its directory
cannot be created, Mouqot does **not** fall back to defaults: the
original is preserved (bounded corrupt files are also copied to
`state.json.corrupt.bak`), saving pauses, and the panel
shows a banner. Fix or replace the file and Mouqot recovers
automatically; remove it to deliberately start over.

## IPC & keybinding

```sh
omarchy-shell ammar-omran.mouqot toggle      # open/close the panel
omarchy-shell ammar-omran.mouqot partitions  # open the partitions editor
omarchy-shell ammar-omran.mouqot refresh     # re-check rollover/clock
```

Optional Hyprland binding in `~/.config/hypr/bindings.lua`
(check first that no default uses it):

```lua
o.bind("SUPER + CTRL + M", "Mouqot", "omarchy-shell ammar-omran.mouqot toggle")
```

## Install / remove

Installed at `~/.config/omarchy/plugins/ammar-omran.mouqot/` and enabled in
the left bar section (after Workspaces). Move it with e.g.
`omarchy bar move ammar-omran.mouqot --section center`, disable with
`omarchy plugin disable ammar-omran.mouqot`, remove the folder to uninstall
(state file remains until you delete it).

## Files

| file | role |
|------|------|
| `preview.png` | panel screenshot (above) |
| `manifest.json` | plugin manifest (`ammar-omran.mouqot`, kind `bar-widget`) |
| `BarWidget.qml` | bar label, click actions, IPC, hosts the panel |
| `Panel.qml` | popup: timer card, task list, task & partition editors |
| `Store.qml` | state file IO, 1s tick, Friday rollover, timer ops |
| `MouqotModel.js` | pure logic: weeks, partitions, averages (node-testable) |
| `TaskRow.qml` | one task row (stats, progress, actions) |

## License

MIT
