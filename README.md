<p align="center"><img src="icon/icon.png" alt="zeyt icon" width="128"></p>

# zeyt

Time tracking in the macOS menu bar. Click the # in the menu bar to see your day; when nothing is running,
zeyt sends a notification asking what you are working on.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
  <img src="docs/screenshot-light.png" alt="zeyt: menu bar with the running entry and the day view open" width="560">
</picture>

## Features

- **Quick entries**: type `#label comment` and press Return or +. Every entry has a label (the first letter gets
  its `#` automatically). An entry runs until the next one;
  type `pause` (or pick it from the suggestions) to add a break instead (the last one of the day is the end of day); Backspace removes it as a whole. Every entry is one
  line of text, `09:00 #label comment`: select, copy and paste it like any text, ⌥↑/⌥↓ changes the
  time, ↑/↓ go to the line above or below. New users start
  with `#vacation`, `#sick` and `#child-sick`, named in their own language.
- **Menu bar**: shows the running label and its duration at a glance.
- **Presence detection**: zeyt notes when you are at the Mac (input, screen lock, sleep, a call on the
  microphone) and suggests the start of work, breaks you were away for and a forgotten end of day,
  as a banner in the popover and as a notification. Breaks can also be recorded automatically, with
  undo. A thin line under the day bar shows when you were there. Only the times are kept, locally.
  Two settings tabs set when you count as away and how long the data is kept, and which suggestions
  you get and how times are rounded.
- **Reminders**: a notification when no label is running, with configurable interval, hours and
  workdays, and none while you are away. Answer it directly, continue the last task, take a break, end the day or snooze.
- **Day view**: timeline of the day, week strip, hours per day and calendar week, and person-days
  (1 PD = 8 h). Point at the timeline to see the time; click the start of an entry to jump to it, or anywhere
  in between to add one at that time (to 10 minutes, adjustable). Drag to add an entry with an end; what
  ran there before continues afterwards. With presence detection, it covers your whole presence of the day. Absences such as vacation or sick days are left out of the hours, if you like.
- **Calendar**: a month in calendar weeks with hours per day and week. Alongside, the month's
  figures: workdays, average day, start and end, breaks, hours per label and account, absences.
  Click a calendar week for that week's figures instead. Point at a label or account to highlight the
  days you worked on it, with the time per day; click to keep it and see its history: all its time, first
  and last day, and hours per month (click a month to go there). The tag button picks any label or
  account, also one without time this month. Click a day to open it.
- **Labels**: assign account and project to each label, mark labels as vacation, sick or other
  absence (icon in the overview, no reminders), choose which labels count toward the hours, rename
  labels across all entries.
- **Copy days**: copy a day and paste it into one or more other days, also as plain text via the
  clipboard.
- **Export**: your own JavaScript turns a month into JSON, CSV, TSV or text. Templates for Chronos
  and CSV are included.
- **Agents (MCP)**: AI agents such as Claude Code, VS Code/Copilot or Copilot CLI connect through MCP
  (`zeyt --mcp`) and can read and edit entries (also a whole day as text), rename labels, read the
  figures, a label's history and the detected presence, answer suggestions, change reminder and presence
  settings and run the export. By default zeyt offers just two tools (`zeyt_read`, `zeyt_write`) and a
  short description, so an agent spends few tokens until it books time; the full guide comes on demand.
  The settings can list every function as its own tool instead.
  “Connect Agent…” in the gear menu shows the one-line setup, e.g.
  `claude mcp add --scope user zeyt -- "/Applications/zeyt.app/Contents/MacOS/zeyt" --mcp`; zeyt starts
  by itself when the agent needs it. Your own instructions for the agent go in the settings.
- **Local data**: a plain CSV file you can edit by hand.

<table>
  <tr>
    <td width="50%"><img src="docs/entry.png" alt="Typing an entry with label suggestions"><br>
      <sub>Type <code>#</code> and pick a label; account and project come along.</sub></td>
    <td width="50%"><img src="docs/reminders.png" alt="Reminder settings"><br>
      <sub>Reminders: interval, hours and workdays.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/proposal.png" alt="A break proposal in the popover"><br>
      <sub>Away over lunch while a task ran: record it as a break.</sub></td>
    <td><img src="docs/presence.png" alt="Presence settings"><br>
      <sub>Presence: when you count as away, suggestions, rounding, data.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/labels.png" alt="Labels window with hours per label and account"><br>
      <sub>Labels with account, project and hours per week or month.</sub></td>
    <td><img src="docs/export.png" alt="Export script in the settings"><br>
      <sub>Export through your own JavaScript, with templates.</sub></td>
  </tr>
</table>

<img src="docs/calendar.png" alt="Calendar: hours per day and calendar week, the days of one label highlighted" width="720">

Available in English, German, French, Spanish, Italian, Dutch, Polish and Portuguese (following the
system language). Requires macOS 14 (Sonoma) or later, Apple Silicon or Intel.

## Installation

```sh
brew install --cask oberbichler/tap/zeyt
```

zeyt is signed ad hoc and not notarized, so the cask removes the quarantine attribute. If you
download the ZIP from [Releases](https://github.com/oberbichler/zeyt/releases), do it yourself:

```sh
xattr -dr com.apple.quarantine /Applications/zeyt.app
```

Without permission to send notifications there are no reminders; zeyt then shows a hint in the popover.

## Data

Everything stays local in `~/Library/Application Support/zeyt`: `log.csv` (one line per entry,
`yyyy-MM-dd HH:mm,"#label comment"`), `labels.json` and `activity.csv` (when you were at the Mac, by default
the last 60 days; delete it any time in the settings).

The export (Settings → Export) calls `transform(input)` with every day of a month and returns
`json(…)`, `csv(…)`, `tsv(…)` or `text(…)`; the templates document the structure of `input`. Agents
use MCP: `zeyt --mcp` (stdio) forwards tool calls to `POST http://127.0.0.1:7239/mcp` (streamable HTTP,
also usable directly). The same port has a REST API for your own scripts; both need the token from the
settings (`zeyt --mcp` reads it itself), and `GET /` lists all endpoints.

## Development

```sh
./test.sh                  # tests
./build.sh install         # build, install to ~/Applications and launch
./build.sh release 1.2.0   # universal app and cask in dist/
./docs/screenshot.sh       # screenshots for this README
```

Pushing a tag like `v1.2.0` builds the release on GitHub Actions and updates the cask in
[oberbichler/homebrew-tap](https://github.com/oberbichler/homebrew-tap) (secret `HOMEBREW_TAP_TOKEN`).

## License

[ISC](LICENSE)
