#!/usr/bin/env nu
# Self-tests for calcli (Nushell 0.117.0).
#
# Run all tests, optionally choosing a fixture:
#   nu calcli_test.nu
#   nu calcli_test.nu unicorn_rock_foundary.ics
#
# Inspect the result table interactively:
#   source calcli_test.nu
#   selftest | where not ok
#
# Source the production script to exercise its private helpers without
# exporting them or duplicating implementation code. No cache is written.
source calcli.nu

# Resolve the default fixture beside this script, independent of the cwd.
const TEST_DIR = path self .
const TEST_THEME = {ok: "#87d787", fail: "#ff5f5f"}

# ----------------------------------------------------------------------------
# Test helpers
# ----------------------------------------------------------------------------

# One assertion row: runs `actual` and compares with `expected`.
def check [name: string, actual: closure, expected: any]: nothing -> record {
    let got = (try { do $actual } catch {|err| $"error: ($err.msg)" })
    {ok: ($got == $expected), test: $name, got: ($got | to nuon), expected: ($expected | to nuon)}
}

# Occurrence starts of one series in [from, to), as "YYYY-MM-DD HH:MM" in `tz`.
def starts-of [cal: record, uid: string, from: string, to: string, tz: string]: nothing -> list<string> {
    let z = ($tz | zone)
    events-in $cal ($from | into datetime -z $z) ($to | into datetime -z $z) --all
    | where uid == $uid
    | each {|e| $e.start | date to-timezone $z | format date "%Y-%m-%d %H:%M" }
}

# Wrap VEVENT bodies into a minimal VCALENDAR (synthetic test input).
def mini-ics [...events: string]: nothing -> string {
    (["BEGIN:VCALENDAR"] ++ ($events | each {|e| $"BEGIN:VEVENT\n($e)\nEND:VEVENT" }) ++ ["END:VCALENDAR"]) | str join "\n"
}

# ----------------------------------------------------------------------------
# Fixtures and assertions
# ----------------------------------------------------------------------------

# Run assertions against unicorn_rock_foundary.ics (next to this script by default) plus
# synthetic feeds for rules the sample does not contain.
# Nothing is written to the cache. Prints a summary; returns the table.
export def selftest [
    file?: path   # ICS fixture (default: unicorn_rock_foundary.ics next to calcli_test.nu)
]: nothing -> table {
    let file = ($file | default ($TEST_DIR | path join "examples/unicorn_rock_foundary.ics"))
    let src = {kind: "file", location: ($file | path expand)}
    let cal = (read-source $src | build-cache $src)
    let ev = $cal.events
    let amp_stack = "040000008200E00074C5B7101A82E008C82D3910FBB10E783D5FEAE7D271F9CD7206FB116FBA5445CE2398D2D162B581A5482277A00A7925"
    let synth = (mini-ics
        "UID:daily\nSUMMARY:Daily x3\nDTSTART:20260105T090000Z\nDTEND:20260105T093000Z\nRRULE:FREQ=DAILY;COUNT=3"
        "UID:lastfri\nSUMMARY:Last Friday\nDTSTART;TZID=Europe/Paris:20260130T100000\nDTEND;TZID=Europe/Paris:20260130T110000\nRRULE:FREQ=MONTHLY;BYDAY=-1FR;COUNT=3"
        "UID:eom\nSUMMARY:End of month\nDTSTART;VALUE=DATE:20260131\nRRULE:FREQ=MONTHLY;BYMONTHDAY=-1;COUNT=3"
        "UID:dst\nSUMMARY:Across DST\nDTSTART;TZID=W. Europe Standard Time:20260323T090000\nDURATION:PT45M\nRRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=3"
        "UID:esc\nSUMMARY:Notes\\, with \\; escapes\nDESCRIPTION:line1\\nline2 https://example.com/x\nLOCATION;ALTREP=\"http://a:b/c\":Room 1\nDTSTART:20260105T120000Z\nDTEND:20260105T130000Z\nBEGIN:VALARM\nDESCRIPTION:alarm\nEND:VALARM"
        "UID:dec\nSUMMARY:Declined: Budget\nDTSTART:20260105T140000Z\nDTEND:20260105T150000Z"
        "UID:gap\nSUMMARY:In the DST gap\nDTSTART;TZID=Europe/Paris:20260329T023000\nDTEND;TZID=Europe/Paris:20260329T033000"
        "UID:fold\nSUMMARY:In the DST fold\nDTSTART;TZID=Europe/Paris:20261025T023000\nDTEND;TZID=Europe/Paris:20261025T033000"
        "UID:gapdaily\nSUMMARY:Daily 02:30\nDTSTART;TZID=Europe/Paris:20260328T023000\nDTEND;TZID=Europe/Paris:20260328T030000\nRRULE:FREQ=DAILY;COUNT=3"
        "UID:mdbd\nSUMMARY:Monday the 5th\nDTSTART:20260105T090000Z\nDTEND:20260105T100000Z\nRRULE:FREQ=MONTHLY;COUNT=4;BYMONTHDAY=5;BYDAY=MO"
        "UID:ymd\nSUMMARY:First of month\nDTSTART:20260101T090000Z\nDTEND:20260101T100000Z\nRRULE:FREQ=YEARLY;COUNT=4;BYMONTHDAY=1"
        "UID:y20\nSUMMARY:20th Monday\nDTSTART:20260518T090000Z\nDTEND:20260518T100000Z\nRRULE:FREQ=YEARLY;COUNT=2;BYDAY=20MO"
        "UID:setpos\nSUMMARY:Last workday\nDTSTART:20260130T090000Z\nDTEND:20260130T100000Z\nRRULE:FREQ=MONTHLY;COUNT=3;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1"
        "UID:dupday\nSUMMARY:Dup day\nDTSTART:20260101T090000Z\nDTEND:20260101T100000Z\nRRULE:FREQ=MONTHLY;COUNT=4;BYMONTHDAY=1,-31"
        "UID:p1d\nSUMMARY:P1D over DST\nDTSTART;VALUE=DATE:20260329\nDURATION:P1D"
    | build-cache {kind: "inline", location: "selftest"})
    let work = (mini-ics
        "UID:shared\nSUMMARY:Shared series\nDTSTART:20260105T090000Z\nDTEND:20260105T100000Z\nRRULE:FREQ=DAILY;COUNT=3"
        "UID:shared\nSUMMARY:Moved instance\nRECURRENCE-ID:20260106T090000Z\nDTSTART:20260106T100000Z\nDTEND:20260106T110000Z"
    | build-cache {kind: "inline", location: "work"})
    let home = (mini-ics
        "UID:shared\nSUMMARY:Shared series\nDTSTART:20260105T090000Z\nDTEND:20260105T100000Z\nRRULE:FREQ=DAILY;COUNT=3"
    | build-cache {kind: "inline", location: "home"})
    let multi = {
        version: $CACHE_VERSION
        calendars: [
            {name: "work", color: 0, source: {kind: "file", location: "work.ics"}, fetched_at: 2026-01-01T00:00:00Z, events: 2, series: 1, overrides: 1}
            {name: "home", color: 1, source: {kind: "file", location: "home.ics"}, fetched_at: 2026-01-01T00:00:00Z, events: 1, series: 1, overrides: 0}
        ]
        events: (($work.events | each {|e| $e | upsert calendar "work" }) ++ ($home.events | each {|e| $e | upsert calendar "home" }))
    }
    let six_calendars = (0..5 | each {|i| {name: $"cal($i)", color: $i} })
    let old_v2 = {
        version: 2
        meta: {source: {kind: "file", location: "old.ics"}, fetched_at: 2025-12-01T00:00:00Z, events: ($ev | length), series: 1, overrides: 1}
        events: $ev
    }
    let failed_refresh = (refresh-calendars {
        version: $CACHE_VERSION
        calendars: [{name: "work", color: 0, source: {kind: "file", location: "/no/such/calcli-test-source.ics"}, fetched_at: 2026-01-01T00:00:00Z, events: 1, series: 0, overrides: 0}]
        events: [($work.events.0 | upsert calendar "work")]
    } ["work"])
    let follow_items = [
        {allday: false, start: 2026-01-05T09:00:00Z, end: 2026-01-05T11:00:00Z}
        {allday: false, start: 2026-01-05T12:00:00Z, end: 2026-01-05T13:00:00Z}
    ]
    let tui_state = {
        follow_now: true
        last_key: 2026-01-05T08:00:00Z
        popup: null
        input: null
        data: {start: 2026-01-05T00:00:00Z, days: (0..6 | each { {items: [{s0: 0, s1: 2, uid: "x", calendar: "work", start: 2026-01-05T09:00:00Z}]} })}
        day: 2026-01-05T00:00:00Z
        sel: 0
        scroll: 0
        filter: ""
        msg: ""
    }
    let key_j = {code: "j", modifiers: []}
    let key_enter = {code: "enter", modifiers: []}
    let cycle_state = {cals: ["home" "work"], cal_idx: -1, data: null, matches: null, status: {key: "", text: ""}}
    let legend_calendars = [{name: "default", color: 0} {name: "holiday_pt", color: 1}]
    let jan = {|uid| starts-of $synth $uid "2026-01-01" "2026-07-01" "Europe/Paris" }
    let layout = ([
        {s0: 0, s1: 4, title: "a"} {s0: 2, s1: 6, title: "b"} {s0: 4, s1: 5, title: "c"} {s0: 8, s1: 9, title: "d"}
    ] | assign-lanes | each {|x| $"($x.title):($x.lane)/($x.lanes)" })
    let results = [
        (check "parse: VEVENT count" { $ev | length } 452)
        (check "parse: recurring masters" { $ev | where rrule != null | length } 31)
        (check "parse: edited instances (RECURRENCE-ID)" { $ev | where rid != null | length } 123)
        (check "parse: folded UID is unfolded" { $ev.0.uid } $amp_stack)
        (check "parse: folded SUMMARY is unfolded" { $ev.1.title } "OPTIONAL meeting: Unicorn Rock Foundary Roadie Operations weekly status - Amp Repairs with Feedback Loop Ltd and Changes")
        (check "parse: all-day events (VALUE=DATE)" { $ev | where allday | length } 23)
        (check "tz: Romance Standard Time → Europe/Paris" { $ev.0.start | date to-timezone UTC | format date "%Y-%m-%d %H:%M" } "2025-12-11 13:00")
        (check "tz: every Windows zone maps to a known IANA zone" { $WINDOWS_TZ | values | where {|z| try { "2000-01-01" | into datetime -z $z | ignore; false } catch { true } } } [])
        (check "tz: DST gap 02:30 resolves to 03:30 CEST" { $synth.events | where uid == "gap" | get 0.start | date to-timezone Europe/Paris | format date "%H:%M %z" } "03:30 +0200")
        (check "hide: free = TRANSP:TRANSPARENT / BUSYSTATUS:FREE" { $ev | where busy == "free" | length } 78)
        (check "hide: localized cancel prefixes" { $ev | where state == "cancelled" | length } 55)
        (check "hide: declined prefix" { $synth.events | where uid == "dec" | get 0.state } "declined")
        (check "hide: default view has no hidden events" { events-in $cal 2026-01-01T00:00:00Z 2026-02-01T00:00:00Z | where {|e| $e.state != "confirmed" or $e.busy == "free" } | length } 0)
        (check "rrule: EXDATE removes 25 Dec and 1 Jan" { starts-of $cal $amp_stack "2025-12-15" "2026-01-10" "Europe/Paris" } ["2025-12-18 14:00" "2026-01-08 14:00"])
        (check "rrule: wall time kept across DST (14:00 CET and CEST)" { starts-of $cal $amp_stack "2026-03-24" "2026-04-11" "Europe/Paris" } ["2026-03-26 14:00" "2026-04-09 14:00"])
        (check "rrule: UNTIL is inclusive and final" { starts-of $cal $amp_stack "2026-08-10" "2026-09-30" "Europe/Paris" } ["2026-08-13 14:00" "2026-08-20 14:00"])
        (check "rrule: DAILY COUNT=3" { do $jan "daily" } ["2026-01-05 10:00" "2026-01-06 10:00" "2026-01-07 10:00"])
        (check "rrule: MONTHLY BYDAY=-1FR" { do $jan "lastfri" } ["2026-01-30 10:00" "2026-02-27 10:00" "2026-03-27 10:00"])
        (check "rrule: MONTHLY BYMONTHDAY=-1 (all-day, local)" { starts-of $synth "eom" "2026-01-01" "2026-07-01" "LOCAL" } ["2026-01-31 00:00" "2026-02-28 00:00" "2026-03-31 00:00"])
        (check "rrule: WEEKLY across DST + DURATION" { events-in $synth 2026-03-20T00:00:00Z 2026-04-10T00:00:00Z | where uid == "dst" | each {|e| $"($e.start | date to-timezone Europe/Berlin | format date '%m-%d %H:%M')/($e.end - $e.start | humanize)" } } ["03-23 09:00/45m" "03-30 09:00/45m" "04-06 09:00/45m"])
        (check "rrule: MONTHLY INTERVAL=3 BYDAY=2WE in sample" { $ev | where {|e| $e.rrule?.byday? == [{n: 2, wd: 3}] } | each {|m| expand $m 2026-01-01T00:00:00Z 2027-12-31T00:00:00Z | each {|e| let d = ($e.start | date to-timezone ($m.tz | zone)); let r = ($d | into record); ($d | weekday) == 3 and $r.day >= 8 and $r.day <= 14 } } | flatten | uniq } [true])
        (check "rrule: overrides replace their instance (no duplicates)" { events-in $cal 2025-12-01T00:00:00Z 2027-12-31T00:00:00Z --all | group-by {|e| $"($e.uid)($e.start | into int)" } | values | where {|g| ($g | length) > 1 } | length } 0)
        (check "text: unescape \\, \\; and \\n" { $synth.events | where uid == "esc" | get 0 | select title description | values } ["Notes, with ; escapes" "line1\nline2 https://example.com/x"])
        (check "text: quoted param with ':' and VALARM ignored" { $synth.events | where uid == "esc" | get 0.location } "Room 1")
        (check "tz: DST fold 02:30 resolves to the first instance (CEST)" { $synth.events | where uid == "fold" | get 0.start | date to-timezone Europe/Paris | format date "%H:%M %z" } "02:30 +0200")
        (check "rrule: DAILY skips a time inside the DST gap without counting it" { starts-of $synth "gapdaily" "2026-03-01" "2026-05-01" "Europe/Paris" } ["2026-03-28 02:30" "2026-03-30 02:30" "2026-03-31 02:30"])
        (check "rrule: MONTHLY BYMONTHDAY ∩ BYDAY" { starts-of $synth "mdbd" "2026-01-01" "2028-01-01" "UTC" } ["2026-01-05 09:00" "2026-10-05 09:00" "2027-04-05 09:00" "2027-07-05 09:00"])
        (check "rrule: YEARLY BYMONTHDAY without BYMONTH = every month" { starts-of $synth "ymd" "2026-01-01" "2027-01-01" "UTC" } ["2026-01-01 09:00" "2026-02-01 09:00" "2026-03-01 09:00" "2026-04-01 09:00"])
        (check "rrule: YEARLY BYDAY=20MO (year ordinal)" { starts-of $synth "y20" "2026-01-01" "2028-01-01" "UTC" } ["2026-05-18 09:00" "2027-05-17 09:00"])
        (check "rrule: BYSETPOS=-1 (last workday)" { starts-of $synth "setpos" "2026-01-01" "2026-06-01" "UTC" } ["2026-01-30 09:00" "2026-02-27 09:00" "2026-03-31 09:00"])
        (check "rrule: duplicate candidates do not consume COUNT" { starts-of $synth "dupday" "2026-01-01" "2026-06-01" "UTC" } ["2026-01-01 09:00" "2026-02-01 09:00" "2026-03-01 09:00" "2026-04-01 09:00"])
        (check "parse: all-day DURATION:P1D is one calendar day" { let e = ($synth.events | where uid == "p1d" | first); ($e.end | to-naive LOCAL) - ($e.start | to-naive LOCAL) } 1day)
        (check "tui: end rounding counts seconds" { (2026-01-01T09:00:30Z | slot-of --ceil) } 19)
        (check "tui: now-line glyph changes at quarter-hour boundaries" { [0 14 15 29 30 44 45 59] | each { now-line-glyph $in } } ["‾" "‾" "─" "─" "‾" "‾" "─" "─"])
        (check "tui: overlap lanes" { $layout } ["a:0/2" "b:1/2" "c:0/2" "d:0/1"])
        (check "status: running event countdown" { status-line (events-in $synth 2026-01-05T12:30:00Z 2026-01-06T00:00:00Z) 2026-01-05T12:30:00Z } "▶ Notes, with ; escapes · 30m left")
        (check "status: next event countdown" { status-line (events-in $synth 2026-01-05T08:00:00Z 2026-01-06T00:00:00Z) 2026-01-05T08:00:00Z } "next: Daily x3 in 1h00m")
        (check "cache: NUON round trip" { ($cal | to nuon | from nuon | get events | length) } 452)
        (check "calendars: same UID recurrence overrides stay isolated" { events-in $multi 2026-01-05T00:00:00Z 2026-01-08T00:00:00Z --all --calendars ["work"] | where uid == "shared" | each {|e| $e.start | date to-timezone UTC | format date "%d %H:%M" } } ["05 09:00" "06 10:00" "07 09:00"])
        (check "calendars: same UID remains in the other calendar" { events-in $multi 2026-01-05T00:00:00Z 2026-01-08T00:00:00Z --all --calendars ["home"] | where uid == "shared" | each {|e| $e.start | date to-timezone UTC | format date "%d %H:%M" } } ["05 09:00" "06 09:00" "07 09:00"])
        (check "calendars: event rows include calendar names" { events-in $multi 2026-01-05T00:00:00Z 2026-01-06T00:00:00Z --all | get calendar | uniq | sort } ["home" "work"])
        (check "calendars: comma selection trims, sorts and deduplicates" { "work, home,work" | parse-calendar-names } ["home" "work"])
        (check "calendars: unknown name is rejected" { try { resolve-calendars $multi "missing"; false } catch { true } } true)
        (check "calendars: palette has six slots" { $MAX_CALENDARS } 6)
        (check "calendars: seventh calendar rejected" { try { free-color ($six_calendars ++ [{name: "extra", color: 6}]); false } catch { true } } true)
        (check "calendars: removing a calendar frees its color" { free-color ($six_calendars | where color != 3) } 3)
        (check "cache: v2 events and source migrate to default" { let migrated = (migrate-v2-cache $old_v2); [$migrated.calendars.0.name $migrated.calendars.0.source.location ($migrated.events | length) ($migrated.events.0.calendar)] } ["default" "old.ics" 452 "default"])
        (check "calendars: failed refresh preserves last good events" { [$failed_refresh.successes ($failed_refresh.cache.events | length) ($failed_refresh.results.0.ok)] } [0 1 false])
        (check "tui: follow selects a current event" { follow-index $follow_items 2026-01-05T10:00:00Z } 0)
        (check "tui: follow selects the next event" { follow-index $follow_items 2026-01-05T11:30:00Z } 1)
        (check "tui: follow selects last event after the day ends" { follow-index $follow_items 2026-01-05T14:00:00Z } 1)
        (check "tui: follow handles an empty day" { follow-index [] 2026-01-05T14:00:00Z } 0)
        (check "tui: follow keeps the now-line in the viewport" { follow-scroll 14 47 24 } 24)
        (check "tui: follow leaves scroll unchanged when now is visible" { follow-scroll 14 20 24 } 14)
        (check "tui: follow idle threshold" { idle-follow-ready {follow_now: false, last_key: 2026-01-05T08:00:00Z, popup: null, input: null} 2026-01-05T08:02:00Z } true)
        (check "tui: follow does not reset while details are open" { idle-follow-ready {follow_now: false, last_key: 2026-01-05T08:00:00Z, popup: "detail", input: null} 2026-01-05T08:03:00Z } false)
        (check "tui: follow does not reset while typing" { idle-follow-ready {follow_now: false, last_key: 2026-01-05T08:00:00Z, popup: null, input: "term"} 2026-01-05T08:03:00Z } false)
        (check "tui: event navigation disables follow-now" { (tui-key $tui_state $key_j 24).follow_now } false)
        (check "tui: details popup freezes follow-now" { let opened = (tui-key $tui_state $key_enter 24); [$opened.popup $opened.follow_now] } ["detail" false])
        (check "tui: calendar key cycles all, each, and back" { let first = (tui-cycle-calendar $cycle_state); let second = (tui-cycle-calendar $first); let third = (tui-cycle-calendar $second); [$first.cal_idx $second.cal_idx $third.cal_idx] } [0 1 -1])
        (check "tui: horizontal keys skip hidden days only in week view" {
            [
                [date key lo hi view];
                ["2026-01-10" "right" 0 5 "week"]
                ["2026-01-05" "h" 0 5 "week"]
                ["2026-01-07" "l" 1 2 "week"]
                ["2026-01-06" "left" 1 2 "week"]
                ["2026-01-10" "l" 0 5 "day"]
            ] | each {|case|
                let day = (resolve-day $case.date)
                let state = ($tui_state | merge {day: $day, view: $case.view, min_week_day: $case.lo, max_week_day: $case.hi} | upsert data.start ($day | week-of))
                (tui-key $state {code: $case.key, modifiers: []} 24).day | format date "%Y-%m-%d"
            }
        } ["2026-01-12" "2026-01-03" "2026-01-13" "2025-12-31" "2026-01-11"])
        (check "tui: bottom legend labels calendars with their event colors" {
            let legend = (calendar-border $legend_calendars 80 false)
            $legend_calendars | all {|c| $legend | str contains ($c.name | paint {fg: ($CALENDAR_COLORS | get $c.color)}) }
        } true)
        (check "tui: six long calendar names fit the bottom border" {
            let long = (0..5 | each {|i| {name: $"calendar_with_a_very_long_name_($i)", color: $i} })
            calendar-border $long 80 false | vlen
        } 80)
    ]
    let passed = ($results | where ok | length)
    let total = ($results | length)
    let color = if $passed == $total { $TEST_THEME.ok } else { $TEST_THEME.fail }
    print ($"selftest: ($passed)/($total) passed" | paint {fg: $color, attr: "b"})
    $results
}

# Standalone runner: return the full table and fail the process if any test fails.
def main [
    file?: path   # ICS fixture (default: unicorn_rock_foundary.ics next to this script)
]: nothing -> table {
    let results = (selftest $file)
    let failed = ($results | where not ok)
    if ($failed | is-not-empty) {
        print $failed
        error make {msg: $"calcli self-tests failed: ($failed | length)/($results | length)"}
    }
    $results
}
