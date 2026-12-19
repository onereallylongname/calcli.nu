# Calendar CLI (Nushell)

A small calendar utility built on top of Outlook/ICS feeds.

## Architecture

```text
ICS Source
    │
    ▼
cal fetch
    │
    ▼
ICS Parser (RFC 5545)
    │
    ▼
Normalized NUON Cache
    │
    ├── cal now
    ├── cal next
    ├── cal day
    ├── cal week
    ├── cal search
    └── cal tui
```

## Usage

Single-file Nushell module (target: Nushell 0.117.0).

```nu
use calcli.nu *
cal fetch -c work --url "https://outlook.office365.com/owa/calendar/<id>/calendar.ics"
cal fetch -c home --file ~/home.ics
```

Environment:

| Variable       | Purpose                                                        |
| -------------- | -------------------------------------------------------------- |
| `CALCLI_CACHE` | cache file (default `$nu.cache-dir/calcli/calendar.nuon`)      |
| `CALCLI_EMAIL` | your address; `ATTENDEE;PARTSTAT=DECLINED` for it = declined   |
| `CALCLI_TZ`    | local IANA zone, auto-detected when the module is loaded       |

Shared flags: `--all (-a)` shows cancelled / declined / free events (hidden by
default); `--pretty (-p)` prints a colored agenda instead of a table. Without
`--pretty` every listing command returns a pipeable table
(`start end title location busy state allday recurring uid description url calendar`).
`--calendar (-c)` accepts one or more comma-separated names on calendar
commands; omitting it includes every registered calendar.

Dates (`when`, `--from`, `--to`): `2026-12-24`, `tomorrow`, `+1`, `"-2"`
(quote negative offsets, otherwise Nushell reads them as flags).

## Commands

### cal fetch

Register or update one calendar with a source, or refresh registered sources.
Source URLs/files are always explicit; `CALCLI_URL` is not used.

```nu
cal fetch -c work --url "https://…/calendar.ics"
cal fetch -c home --file test.ics
cal fetch -c work,home
cal fetch
```

With `--url` or `--file`, exactly one `-c` name is required. With no source,
`-c` selects calendars to refresh; without it all are refreshed. A failed
refresh preserves that calendar's last good events. Results are reported for
each source, and the command errors only if none succeeded.

### cal calendars

List calendar name, color swatch, source, last fetch and event counts. `-c`
limits the list. Remove a calendar and its cached events with
`cal calendars remove <name>`; its color slot is freed.

### cal now

Events running now; if none, the next event(s). `--short` returns one line for
a prompt or tmux status bar (`▶ Standup · 12m left` / `next: Standup in 2h05m`).
All event-reading commands accept `-c name[,name...]`.

### cal next

Next upcoming event(s): `cal next -n 5`.

### cal day

```nu
cal day
cal day 2026-12-11 --pretty
cal day "-1"
```

### cal week

Monday-based week containing the given day: `cal week`, `cal week +7`.

### cal search

Case-insensitive search in title, location and description. Recurrences need a
bounded window: -30d … +180d unless `--from` / `--to` are given.

```nu
cal search architecture
cal search "1:1" --from 2026-01-01 --to 2026-12-31
```

### cal tui

Interactive terminal UI: `cal tui [when] [-c name[,name...]] [--all] [--day]`.

- Week view (7 columns) and day view (grid + glow-like detail pane).
- 07:00–19:00 in 30-minute rows, scrollable to the full day. Needs at least
  80×29 (24 grid rows + header/footer chrome); smaller shows a resize notice.
- Lazygit-like rounded frame; header shows the range, text and event filters,
  follow-now state, the running or next event countdown and sync age. The
  bottom border lists active calendars in their event-bar colors.
- Red now-line and current time in the gutter; all-day row; overlapping events
  split side by side (Outlook style); colors by busy status.
- Calendar colors distinguish sources while busy-state block colors remain.
- `c` cycles through all calendars in the current `-c` scope, then each one.
- Follow-now starts enabled unless an explicit date is requested; navigation
  turns it off, and two minutes idle re-enables it. It follows the current or
  next meeting, keeps the now-line in view, and does not reset while a popup or
  text prompt is open. The 2-minute timeout is `IDLE_FOLLOW`.
- Redraws every 30 s; `r` refreshes the active calendar set and retains good
  data for any source that fails.

| Keys          | Action                                                |
| ------------- | ----------------------------------------------------- |
| `h/l` `←/→`   | previous / next day (skip hidden days in week view)   |
| `H/L`         | previous / next week                                  |
| `j/k` `↑/↓`   | select next / previous event of the day               |
| `J/K`         | scroll one hour (`Ctrl-d` / `Ctrl-u` half page)        |
| `Enter`       | event details popup                                   |
| `d` / `w`     | day view / week view                                  |
| `t`           | today, at the current time                            |
| `/`           | filter by text (Enter apply, Esc cancel)              |
| `n` / `N`     | next / previous match (-30d … +180d, across weeks)    |
| `Esc`         | close popup / clear filter                            |
| `a`           | toggle cancelled / declined / free events             |
| `c`           | cycle calendar filter within the `-c` scope           |
| `r`           | re-fetch                                              |
| `y`           | copy event details to the clipboard (OSC 52)          |
| `?` / `q`     | help / quit                                           |

## Tests

The tests and their helpers live in `calcli_test.nu`, separate from the
production module. They source `calcli.nu` to exercise its private helpers
without duplicating code or adding test exports to the calendar module.

```nu
nu calcli_test.nu
nu calcli_test.nu test.ics

source calcli_test.nu
selftest | where not ok
```

Tests use `unicorn_rock_foundary.ics` beside the test script by default, plus
synthetic feeds for rules the sample lacks. They print `N/M passed` and return
the result table without writing the cache. The standalone runner exits
nonzero if any test fails.

## Design Principles

- ICS is the source of truth.
- Cache stores normalized events as NUON: series masters (with RRULE and a
  `skip` list of EXDATEs + overridden instances), edited instances
  (RECURRENCE-ID) and single events. Each source is built independently so
  identical UIDs in different calendars cannot suppress each other's events.
- Recurrence rules (RRULE) are expanded at query time, only for the requested
  window, on wall-clock time in the event's zone (a 14:00 meeting stays 14:00
  across DST), then converted to local time.
- Time zones: Outlook's Windows names (`Romance Standard Time`) are mapped to
  IANA with the CLDR windowsZones table; IANA TZIDs are used directly; no TZID
  means floating/local. Output is in the system zone (detected from `$env.TZ`,
  `/etc/localtime`, `/etc/timezone` or `tzutil` — Nushell 0.117's
  `date to-timezone LOCAL` uses a fixed offset, so it is avoided).
- Hide rules (default, disabled by `--all`): cancelled (`STATUS:CANCELLED` or a
  localized subject prefix such as `Canceled:`, `Annullata:`, `Annulleret:`),
  declined (`Declined:`-style prefix or own `PARTSTAT=DECLINED`) and free
  (`TRANSP:TRANSPARENT` / `BUSYSTATUS:FREE`, which includes holidays).
- Commands should remain fast and offline after `cal fetch -c <name>`.
- Code is DRY: one query function (`events-in`) feeds every command and the
  TUI; one renderer per concern (agenda, detail lines, frame).

## Supported ICS Features

- VCALENDAR / VEVENT, line unfolding, TEXT unescaping, quoted parameters
- UID, SUMMARY, DESCRIPTION, LOCATION, URL, STATUS, TRANSP
- DTSTART / DTEND / DURATION (UTC, TZID, floating, VALUE=DATE)
- RRULE: DAILY / WEEKLY / MONTHLY / YEARLY, INTERVAL, COUNT, UNTIL, WKST,
  BYDAY (incl. ordinals `2WE`, `-1FR`), BYMONTHDAY (incl. negative), BYMONTH
- EXDATE, RECURRENCE-ID overrides
- X-MICROSOFT-CDO-BUSYSTATUS / ALLDAYEVENT
- VALARM blocks are ignored

Not supported (yet): BYSETPOS, BYWEEKNO, BYYEARDAY, HOURLY/MINUTELY, RDATE,
RANGE=THISANDFUTURE, VTIMEZONE definitions for unknown zone names.

Quirks handled (found in the Outlook sample):

- Cancellations only appear as a localized subject prefix; STATUS stays
  CONFIRMED.
- Some RECURRENCE-IDs are written as local midnight instead of the instance
  start; they replace the instance on that date.
- Wall times inside a DST gap are shifted forward (RFC 5545 §3.3.5).

Target compatibility:

- Microsoft Outlook
- Microsoft Graph calendar exports
- Google Calendar
- Apple Calendar

## Implementation: multiple calendars & follow-now (v0.3.0)

Meeting-link (`--join` / `o`) support is out of scope.

### Decisions

| Topic            | Decision                                                                  |
| ---------------- | ------------------------------------------------------------------------- |
| Limit            | Hard cap of 6 calendars (`CALENDAR_COLORS` palette size)                  |
| Identity         | Name `^[a-z0-9_-]+$`, unique; color slot assigned at registration, stable |
| Registration     | `calcli fetch -c <name> --url <u>` / `--file <p>`                         |
| Listing/removal  | `calcli calendars` (table) / `calcli calendars remove <name>`             |
| `CALCLI_URL`     | Removed                                                                   |
| `-c` flag        | `--calendar (-c): string`, comma list on calendar-data commands (see `-c` scope) |
| Default scope    | All calendars when `-c` is omitted                                        |
| Event marker     | Left bar (`▎` / agenda `▌`) uses the calendar color; block bg keeps busy  |
| Output tables    | New `calendar` column; existing columns unchanged                         |
| TUI filter       | `c` cycles: all (of the `-c` set) → each calendar → all                   |
| Idle             | Follow-now mode; `IDLE_FOLLOW = 2min` const                               |

### Cache (CACHE_VERSION 3)

```nu
{
    version: 3
    calendars: [
        {name: "work", color: 0, source: {kind, location}, fetched_at, events: 464, series: …, overrides: …}
    ]
    events: [ {calendar: "work", uid: …, …} ]   # build-cache output, tagged per calendar
}
```

- `build-cache` stays per source (override/`skip` grouping by UID must not
  cross calendars); events are tagged with `calendar` after building, then
  concatenated with the other calendars' events.
- Migration: a v2 cache becomes calendar `default` with its old source and
  events, preserving offline use; the next `fetch` refreshes it normally.

### `-c` scope

- Accepted by `fetch`, `calendars`, `now`, `next`, `day`, `week`, `search`
  and `tui`; `calendars -c a,b` lists only those calendars.
- Deliberate exceptions:
  - `version` prints the program version and reads no calendar data. A `-c`
    flag there would be silently ignored, so it is not added.
  - `calendars remove <name>` already names its target, so a second selector
    would be redundant or contradictory.

### CLI

- `fetch`:
  - `-c name --url/--file`: register (≤ 6) or change the source, then fetch.
  - `-c a,b`: refresh those calendars.
  - No flags: refresh all calendars.
  - `--url/--file` with zero or several names: error.
  - A failed calendar keeps its last good events. The command reports
    per-calendar results and fails only when every calendar fails.
- `calendars`: name, color swatch, source, last fetch, event count.
- `calendars remove <name>`: drop the calendar and its events; free its color
  slot.
- `now / next / day / week / search / tui`: `-c` resolves to a name set
  (unknown name → error listing known ones); `events-in` gets a `cals` filter
  applied before expansion (cheaper than filtering after).
- `present` adds `calendar`; `agenda-line` and `event-cell` paint the bar with
  the calendar color; `detail-lines` adds a `▌ calendar-name` line.

### TUI

- State: `cals` (the resolved `-c` set; all calendars when omitted),
  `cal_idx` (`-1` = all of the set, otherwise the index of one calendar).
- `c` cycles `cal_idx`; the bottom-border legend, layout key, `jump-match`
  key and status line reflect the active set.
- Selection identity (`pick-index`, `jump-match`) becomes
  `(calendar, uid, start)`.
- `r` refreshes all calendars of the active set; the footer shows failures by
  name.
- Follow-now:
  - State: `follow_now: bool`, `last_key: datetime`.
  - Startup with no explicit date and `t` enable it. While it is on, each tick
    sets `day` to today, picks the event at or after the now-slot, and keeps
    the now-line in view.
  - When nothing is left today, stay on today, select the last event, and keep
    the now-line visible.
  - Navigation keys (`h l H L j k J K ↑ ↓ ← →`, `Ctrl-d/u`, `n N`) disable it.
    View, calendar, `c`, `a`, `r` and `y` keep it on. Typing in `/` pauses
    reselection until apply/cancel; opening details or help pauses follow-now
    until idle re-enables it after the popup is closed.
  - Re-enable it when `now - last_key >= IDLE_FOLLOW`, unless a popup or the
    `/` prompt is open, so content does not change while the user reads or
    types. Closing a popup restarts the timer.
  - Idle restores only day, selection and scroll; view, text filter, calendar
    filter and `--all` are kept.
  - The wait in `input listen` is `min(TUI.refresh, time until idle)` (at
    least 1sec), so the reset fires on time.
  - Footer/header shows a small `● now` badge while follow-now is on.

### Validation coverage (calcli_test.nu)

- Same UID with an override in two calendars: neither suppresses the other.
- `-c` filtering: single, comma list, unknown name error.
- Cap: registering a 7th calendar fails; removal frees the slot.
- Refresh with one failing source keeps its old events.
- v2 → v3 migration keeps the source as `default`.
- Follow-now selector, idle threshold, popup/input pause, empty day.
