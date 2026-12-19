#!/usr/bin/env nu
# ============================================================================
# calcli.nu — parse Outlook / ICS calendars and show them in the terminal
# ============================================================================
#
# Target: Nushell 0.117.0. Single-file module, no plugins or external tools.
#
#   use calcli.nu
#   calcli fetch -c work --url "https://outlook.office365.com/owa/calendar/<id>/calendar.ics"
#   calcli fetch -c home --file ~/home.ics
#   calcli now [--short] [-c work,home] # what is on now, or what comes next
#   calcli next [-n 3] [-c work]
#   calcli day [when] [-c work]         # one day
#   calcli week [when] [-c work]        # Monday-based week containing `when`
#   calcli search <text> [-c work]      # default window: -30d … +180d
#   calcli tui [when] [-c work,home]    # interactive day / week view
#   calcli version                     # show calcli version
#
# Shared flags:
#   --calendar (-c)  limit to named calendar(s), comma-separated (default: all)
#   --all (-a)     show cancelled / declined / free events (hidden by default)
#   --pretty (-p)  colored agenda text instead of a structured table
#
# Optional environment:
#   CALCLI_CACHE   cache file path (default: $nu.cache-dir/calcli/calendar.nuon)
#   CALCLI_EMAIL   your address; ATTENDEE lines with PARTSTAT=DECLINED for it
#                  mark the event as declined
#
# Pipeline (see plan.md):
#
#   ICS text ─▶ unfold lines ─▶ properties per VEVENT ─▶ normalized records
#            ─▶ NUON cache (series masters + edited instances + singles)
#            ─▶ query time: expand RRULEs inside the requested window only,
#               drop EXDATE / overridden instances, apply hide rules,
#               convert to local time.
#
# Time model: every stored datetime is an absolute instant. Recurrences are
# computed on *naive wall-clock* datetimes (a UTC datetime used as a plain
# "YYYY-MM-DD HH:MM" container) in the event's own time zone and converted
# back to instants, so a 14:00 meeting stays at 14:00 across DST changes.

# ----------------------------------------------------------------------------
# Configuration & theme
# ----------------------------------------------------------------------------

# The current version number to return on calcli version
const CALCLI_VERSION = "0.3.0"

# Cache file name under $nu.cache-dir/calcli (unless $env.CALCLI_CACHE is set).
const CACHE_FILE = "calendar.nuon"

# Bumped when the cached event shape changes; old caches ask for a re-fetch.
const CACHE_VERSION = 3

const MAX_CALENDARS = 6

const CALENDAR_COLORS = [
    "#5fafff" "#ffaf5f" "#87d787" "#d787ff" "#ff5f87" "#5fd7d7"
]

const IDLE_FOLLOW = 2min

# Window used by `calcli search` and by n/N match jumps in the TUI.
const SEARCH_WINDOW = {past: 30day, future: 180day}

# How far `calcli next` / `calcli now` look ahead when today has nothing left.
const LOOKAHEAD = 60day

# Format used to move datetimes in and out of "naive wall-clock" form.
const WALL_FMT = "%Y-%m-%d %H:%M:%S"

# Colors (hex). Change them here to re-theme both the CLI and the TUI.
const THEME = {
    border: "#5f87af"       # frame lines
    title: "#87d7ff"        # frame title, event title in details
    accent: "#ffaf5f"       # day headings, key names, popups
    text: "#d0d0d0"
    dim: "#808080"
    grid: "#3a3a3a"         # hour lines and column separators
    now: "#ff5f5f"          # now-line and current time in the gutter
    today_bg: "#1f3a5a"     # today's column header
    selected_bg: "#ffd75f"  # selected event
    selected_fg: "#1c1c1c"
    link: "#5fafff"
    # Event blocks by busy status (X-MICROSOFT-CDO-BUSYSTATUS / TRANSP).
    # `cancelled` is used for both cancelled and declined events.
    event: {
        busy:      {bg: "#2c5282", fg: "#ffffff", bar: "#63b3ed"}
        tentative: {bg: "#2d3a4f", fg: "#c0c8d8", bar: "#7f9cc4"}
        oof:       {bg: "#553c7b", fg: "#ffffff", bar: "#b794f4"}
        elsewhere: {bg: "#285e61", fg: "#ffffff", bar: "#4fd1c5"}
        free:      {bg: "#303030", fg: "#a0a0a0", bar: "#707070"}
        cancelled: {bg: "#3b2424", fg: "#a08080", bar: "#e05252"}
    }
}

# TUI geometry. The grid is 30-minute rows; 07:00–19:00 (24 rows) must fit,
# plus the chrome: top border/title, day header, all-day row, bottom border
# and footer. Hours outside the viewport are reachable by scrolling.
const TUI = {
    slots: 48               # 30-minute rows per day
    work_start: 14          # first row shown by default (07:00)
    work_slots: 24          # 07:00–19:00, minimum grid height
    chrome: 5
    min_cols: 80
    gutter: 6               # "07:00 " time column
    pane: {min: 30, max: 56, ratio: 0.4}  # day-view detail pane width
    refresh: 30sec          # idle redraw interval (now-line, countdown)
}

# Key bindings: drives the footer hints and the `?` help popup.
const KEYS = [
    [key short long];
    ["h/l ←/→" "day" "previous / next day (skip hidden days in week view)"]
    ["H/L" "week" "previous / next week"]
    ["j/k ↑/↓" "event" "select next / previous event of the day"]
    ["J/K" "scroll" "scroll one hour (also Ctrl-d / Ctrl-u half page)"]
    ["⏎" "details" "open event details popup"]
    ["d/w" "view" "day view (with detail pane) / week view"]
    ["t" "today" "jump to today and the current time"]
    ["/" "filter" "filter events by text (Enter apply, Esc cancel)"]
    ["n/N" "match" "next / previous matching event (-30d … +180d)"]
    ["Esc" "clear" "close popup or clear the filter"]
    ["a" "all" "toggle cancelled / declined / free events"]
    ["c" "calendar" "cycle calendars in the current scope"]
    ["r" "fetch" "re-fetch the calendar source"]
    ["y" "copy" "copy selected event details (OSC 52 clipboard)"]
    ["?" "help" "this help"]
    ["q" "quit" "quit (Ctrl-c too)"]
]

# Localized "Canceled:" subject prefixes that Exchange/Outlook prepend.
# Feeds usually keep STATUS:CONFIRMED, so the prefix is the only signal.
const CANCEL_PREFIXES = [
    Canceled Cancelled Annullata Annullato Annulleret Abgesagt Annulé Annulée
    Cancelado Cancelada Geannuleerd Inställt Inställd Avlyst Peruutettu Peruttu
    Odwołane Odwołano Zrušeno Zrušené Lemondva Anulat Anulowane Отменено Отменена
]

# "Declined:"-style subject prefixes, in the same spirit.
const DECLINED_PREFIXES = [
    Declined Rejected Abgelehnt Refusé Refusée Rifiutato Rifiutata Afvist Afslået
    Rechazado Rechazada Recusado Recusada Geweigerd Avböjt Avböjd Avslått Hylätty
    Odrzucone Odmítnuto Elutasítva Отклонено
]

# RFC 5545 weekday codes → ISO weekday numbers (Monday = 1).
const WEEKDAYS = {MO: 1, TU: 2, WE: 3, TH: 4, FR: 5, SA: 6, SU: 7}

# Windows time zone names (Outlook TZID) → IANA names.
# Source: Unicode CLDR common/supplemental/windowsZones.xml, territory "001".
const WINDOWS_TZ = {
    "Dateline Standard Time": "Etc/GMT+12"
    "UTC-11": "Etc/GMT+11"
    "Aleutian Standard Time": "America/Adak"
    "Hawaiian Standard Time": "Pacific/Honolulu"
    "Marquesas Standard Time": "Pacific/Marquesas"
    "Alaskan Standard Time": "America/Anchorage"
    "UTC-09": "Etc/GMT+9"
    "Pacific Standard Time (Mexico)": "America/Tijuana"
    "UTC-08": "Etc/GMT+8"
    "Pacific Standard Time": "America/Los_Angeles"
    "US Mountain Standard Time": "America/Phoenix"
    "Mountain Standard Time (Mexico)": "America/Mazatlan"
    "Mountain Standard Time": "America/Denver"
    "British Columbia Standard Time": "America/Vancouver"
    "Yukon Standard Time": "America/Whitehorse"
    "Alberta Standard Time": "America/Edmonton"
    "Central America Standard Time": "America/Guatemala"
    "Central Standard Time": "America/Chicago"
    "Easter Island Standard Time": "Pacific/Easter"
    "Central Standard Time (Mexico)": "America/Mexico_City"
    "Canada Central Standard Time": "America/Regina"
    "Manitoba Standard Time": "America/Winnipeg"
    "SA Pacific Standard Time": "America/Bogota"
    "Eastern Standard Time (Mexico)": "America/Cancun"
    "Eastern Standard Time": "America/New_York"
    "Haiti Standard Time": "America/Port-au-Prince"
    "Cuba Standard Time": "America/Havana"
    "US Eastern Standard Time": "America/Indianapolis"
    "Turks And Caicos Standard Time": "America/Grand_Turk"
    "Paraguay Standard Time": "America/Asuncion"
    "Atlantic Standard Time": "America/Halifax"
    "Venezuela Standard Time": "America/Caracas"
    "Central Brazilian Standard Time": "America/Cuiaba"
    "SA Western Standard Time": "America/La_Paz"
    "Pacific SA Standard Time": "America/Santiago"
    "Newfoundland Standard Time": "America/St_Johns"
    "Tocantins Standard Time": "America/Araguaina"
    "E. South America Standard Time": "America/Sao_Paulo"
    "SA Eastern Standard Time": "America/Cayenne"
    "Argentina Standard Time": "America/Buenos_Aires"
    "Greenland Standard Time": "America/Godthab"
    "Montevideo Standard Time": "America/Montevideo"
    "Magallanes Standard Time": "America/Punta_Arenas"
    "Saint Pierre Standard Time": "America/Miquelon"
    "Bahia Standard Time": "America/Bahia"
    "UTC-02": "Etc/GMT+2"
    "Azores Standard Time": "Atlantic/Azores"
    "Cape Verde Standard Time": "Atlantic/Cape_Verde"
    "UTC": "Etc/UTC"
    "GMT Standard Time": "Europe/London"
    "Greenwich Standard Time": "Atlantic/Reykjavik"
    "Sao Tome Standard Time": "Africa/Sao_Tome"
    "Morocco Standard Time": "Africa/Casablanca"
    "W. Europe Standard Time": "Europe/Berlin"
    "Central Europe Standard Time": "Europe/Budapest"
    "Romance Standard Time": "Europe/Paris"
    "Central European Standard Time": "Europe/Warsaw"
    "W. Central Africa Standard Time": "Africa/Lagos"
    "Jordan Standard Time": "Asia/Amman"
    "GTB Standard Time": "Europe/Bucharest"
    "Middle East Standard Time": "Asia/Beirut"
    "Egypt Standard Time": "Africa/Cairo"
    "E. Europe Standard Time": "Europe/Chisinau"
    "Syria Standard Time": "Asia/Damascus"
    "West Bank Standard Time": "Asia/Hebron"
    "South Africa Standard Time": "Africa/Johannesburg"
    "FLE Standard Time": "Europe/Kiev"
    "Israel Standard Time": "Asia/Jerusalem"
    "South Sudan Standard Time": "Africa/Juba"
    "Kaliningrad Standard Time": "Europe/Kaliningrad"
    "Sudan Standard Time": "Africa/Khartoum"
    "Libya Standard Time": "Africa/Tripoli"
    "Namibia Standard Time": "Africa/Windhoek"
    "Arabic Standard Time": "Asia/Baghdad"
    "Turkey Standard Time": "Europe/Istanbul"
    "Arab Standard Time": "Asia/Riyadh"
    "Belarus Standard Time": "Europe/Minsk"
    "Russian Standard Time": "Europe/Moscow"
    "E. Africa Standard Time": "Africa/Nairobi"
    "Iran Standard Time": "Asia/Tehran"
    "Arabian Standard Time": "Asia/Dubai"
    "Astrakhan Standard Time": "Europe/Astrakhan"
    "Azerbaijan Standard Time": "Asia/Baku"
    "Russia Time Zone 3": "Europe/Samara"
    "Mauritius Standard Time": "Indian/Mauritius"
    "Saratov Standard Time": "Europe/Saratov"
    "Georgian Standard Time": "Asia/Tbilisi"
    "Volgograd Standard Time": "Europe/Volgograd"
    "Caucasus Standard Time": "Asia/Yerevan"
    "Afghanistan Standard Time": "Asia/Kabul"
    "West Asia Standard Time": "Asia/Tashkent"
    "Ekaterinburg Standard Time": "Asia/Yekaterinburg"
    "Pakistan Standard Time": "Asia/Karachi"
    "Qyzylorda Standard Time": "Asia/Qyzylorda"
    "India Standard Time": "Asia/Calcutta"
    "Sri Lanka Standard Time": "Asia/Colombo"
    "Nepal Standard Time": "Asia/Katmandu"
    "Central Asia Standard Time": "Asia/Bishkek"
    "Bangladesh Standard Time": "Asia/Dhaka"
    "Omsk Standard Time": "Asia/Omsk"
    "Myanmar Standard Time": "Asia/Rangoon"
    "SE Asia Standard Time": "Asia/Bangkok"
    "Altai Standard Time": "Asia/Barnaul"
    "W. Mongolia Standard Time": "Asia/Hovd"
    "North Asia Standard Time": "Asia/Krasnoyarsk"
    "N. Central Asia Standard Time": "Asia/Novosibirsk"
    "Tomsk Standard Time": "Asia/Tomsk"
    "China Standard Time": "Asia/Shanghai"
    "North Asia East Standard Time": "Asia/Irkutsk"
    "Singapore Standard Time": "Asia/Singapore"
    "W. Australia Standard Time": "Australia/Perth"
    "Taipei Standard Time": "Asia/Taipei"
    "Ulaanbaatar Standard Time": "Asia/Ulaanbaatar"
    "Aus Central W. Standard Time": "Australia/Eucla"
    "Transbaikal Standard Time": "Asia/Chita"
    "Tokyo Standard Time": "Asia/Tokyo"
    "North Korea Standard Time": "Asia/Pyongyang"
    "Korea Standard Time": "Asia/Seoul"
    "Yakutsk Standard Time": "Asia/Yakutsk"
    "Cen. Australia Standard Time": "Australia/Adelaide"
    "AUS Central Standard Time": "Australia/Darwin"
    "E. Australia Standard Time": "Australia/Brisbane"
    "AUS Eastern Standard Time": "Australia/Sydney"
    "West Pacific Standard Time": "Pacific/Port_Moresby"
    "Tasmania Standard Time": "Australia/Hobart"
    "Vladivostok Standard Time": "Asia/Vladivostok"
    "Lord Howe Standard Time": "Australia/Lord_Howe"
    "Bougainville Standard Time": "Pacific/Bougainville"
    "Russia Time Zone 10": "Asia/Srednekolymsk"
    "Magadan Standard Time": "Asia/Magadan"
    "Norfolk Standard Time": "Pacific/Norfolk"
    "Sakhalin Standard Time": "Asia/Sakhalin"
    "Central Pacific Standard Time": "Pacific/Guadalcanal"
    "Russia Time Zone 11": "Asia/Kamchatka"
    "New Zealand Standard Time": "Pacific/Auckland"
    "UTC+12": "Etc/GMT-12"
    "Fiji Standard Time": "Pacific/Fiji"
    "Chatham Islands Standard Time": "Pacific/Chatham"
    "UTC+13": "Etc/GMT-13"
    "Tonga Standard Time": "Pacific/Tongatapu"
    "Samoa Standard Time": "Pacific/Apia"
    "Line Islands Standard Time": "Pacific/Kiritimati"
}

# Detect the system time zone once, when the module is loaded with `use`.
export-env {
    $env.CALCLI_TZ = (detect-tz)
}

# ----------------------------------------------------------------------------
# Generic helpers: text
# ----------------------------------------------------------------------------

# Wrap the input in an ANSI style ({fg, bg, attr}) and reset afterwards.
def paint [style: record]: any -> string {
    $"(ansi $style)($in)(ansi reset)"
}

# Code points drawn two columns wide by terminals: CJK, Hangul, full-width
# forms and the common emoji blocks (🎄 🍕 🍻 …).
const WIDE_RE = '[\x{1100}-\x{115F}\x{2E80}-\x{A4CF}\x{AC00}-\x{D7A3}\x{F900}-\x{FAFF}\x{FE30}-\x{FE4F}\x{FF00}-\x{FF60}\x{FFE0}-\x{FFE6}\x{1F300}-\x{1F64F}\x{1F680}-\x{1F6FF}\x{1F900}-\x{1F9FF}\x{1FA70}-\x{1FAFF}\x{20000}-\x{3FFFD}]'

# Display width of plain text: graphemes, plus one per wide code point.
def dwidth []: string -> int {
    let s = $in
    if $s =~ $WIDE_RE { ($s | str length -g) + ($s | parse -r $"\(?<w>($WIDE_RE)\)" | length) } else { $s | str length -g }
}

# Visible width of a (possibly colored) string.
def vlen []: string -> int {
    $in | ansi strip | dwidth
}

# Truncate plain text to at most `width` columns, ending with "…" when cut.
# Newlines/tabs are flattened so the result is always a single line.
def clip [width: int]: any -> string {
    let s = ($in | default "" | into string | str replace -a -r '[\r\n\t]+' ' ')
    if $width <= 0 { return "" }
    if ($s | dwidth) <= $width { return $s }
    if not ($s =~ $WIDE_RE) { return (($s | str substring -g 0..<($width - 1)) + "…") }
    # Slow path for wide characters: take graphemes while they fit.
    mut out = ""
    mut used = 0
    for g in ($s | split chars -g) {
        let gw = ($g | dwidth)
        if ($used + $gw) > ($width - 1) { break }
        $out = $out + $g
        $used = $used + $gw
    }
    $out + "…"
}

# Fit plain text to exactly `width` columns: clip, then pad (left aligned,
# or right aligned with --right).
def fit [width: int, --right]: any -> string {
    let s = ($in | clip $width)
    let gap = (rep ($width - ($s | dwidth)))
    if $right { $gap + $s } else { $s + $gap }
}

# Right-pad an (already colored) string with spaces to `width` columns.
def pad [width: int]: string -> string {
    let s = $in
    let n = ($s | vlen)
    if $n >= $width { $s } else { $s + (rep ($width - $n)) }
}

# `n` copies of `ch` (a single column wide character).
def rep [n: int, ch: string = " "]: nothing -> string {
    if $n <= 0 { "" } else { "" | fill -c $ch -w $n }
}

# Clamp an int into [lo, hi] (hi wins when lo > hi).
def clamp [lo: int, hi: int]: int -> int {
    [([$in $lo] | math max) $hi] | math min
}

# Greedy word wrap to `width` columns. Paragraphs (newlines) are kept and
# words longer than the width (URLs) are hard-split.
def wrap [width: int]: string -> list<string> {
    let w = ([$width 1] | math max)
    $in | lines | each {|para|
        mut out = []
        mut cur = ""
        for word in ($para | split row " " | where $it != "") {
            mut tok = $word
            while ($tok | str length -g) > $w {
                if $cur != "" { $out = ($out | append $cur); $cur = "" }
                $out = ($out | append ($tok | str substring -g 0..<$w))
                $tok = ($tok | str substring -g $w..)
            }
            if $tok == "" { continue }
            if $cur == "" {
                $cur = $tok
            } else if (($cur | str length -g) + 1 + ($tok | str length -g)) <= $w {
                $cur = $"($cur) ($tok)"
            } else {
                $out = ($out | append $cur)
                $cur = $tok
            }
        }
        $out | append $cur
    } | flatten
}

# Compact duration: <1m, 12m, 1h05m, 3d4h.
def humanize []: duration -> string {
    let m = (($in | math abs) / 1min | math floor)
    if $m < 1 {
        "<1m"
    } else if $m < 60 {
        $"($m)m"
    } else if $m < 1440 {
        $"($m // 60)h($m mod 60 | into string | fill -w 2 -a r -c '0')m"
    } else {
        $"($m // 1440)d($m mod 1440 // 60)h"
    }
}

# ----------------------------------------------------------------------------
# Generic helpers: time
# ----------------------------------------------------------------------------

# System IANA time zone name. Nushell 0.117's `date to-timezone LOCAL` applies
# the *current* UTC offset to every date (wrong on the other side of a DST
# change), so local conversions use the real zone: $env.TZ, /etc/localtime,
# /etc/timezone, or on Windows `tzutil /g` mapped through WINDOWS_TZ.
# Falls back to the symbolic "LOCAL".
def detect-tz []: nothing -> string {
    let from_env = ($env.TZ? | default "" | str trim | str replace -r '^:' '' | resolve-tz)
    if $from_env != "LOCAL" { return $from_env }
    let candidates = if $nu.os-info.name == "windows" {
        [(try { ^tzutil /g | str trim } catch { "" })]
    } else {
        [
            (try { "/etc/localtime" | path expand | str replace -r '^.*zoneinfo/' '' } catch { "" })
            (try { open --raw /etc/timezone | str trim } catch { "" })
        ]
    }
    $candidates | each { resolve-tz } | where $it != "LOCAL" | get -o 0 | default "LOCAL"
}

# Local zone name: detected once when the module is loaded (see export-env).
def local-tz []: nothing -> string {
    $env.CALCLI_TZ? | default (detect-tz)
}

# Resolve the symbolic "LOCAL" zone to the detected system zone.
def zone []: string -> string {
    let tz = $in
    if $tz == "LOCAL" { local-tz } else { $tz }
}

# Wall-clock view of an instant in time zone `tz` ("LOCAL", "UTC" or IANA),
# returned as a naive datetime (UTC used as a plain container).
def to-naive [tz: string]: datetime -> datetime {
    $in | date to-timezone ($tz | zone) | format date $WALL_FMT | into datetime -f $WALL_FMT -z UTC
}

# Instant for a naive wall-clock datetime in `tz`.
# Wall times that do not map to exactly one instant fail to parse:
#   * DST gap (02:30 on the spring-forward night) does not exist
#   * DST fold (02:30 on the fall-back night) exists twice
# RFC 5545 §3.3.5 resolves both with the UTC offset in force *before* the
# transition (gap → shifted forward by the gap size, fold → first instance).
def wall-to-dt [tz: string]: datetime -> datetime {
    let naive = $in
    let z = ($tz | zone)
    try {
        $naive | format date $WALL_FMT | into datetime -f $WALL_FMT -z $z
    } catch {
        let before = ($naive - 1day | format date $WALL_FMT | into datetime -f $WALL_FMT -z $z | format date "%z")
        $"($naive | format date $WALL_FMT) ($before)" | into datetime -f $"($WALL_FMT) %z" | date to-timezone $z
    }
}

# Midnight of a naive datetime.
def floor-day []: datetime -> datetime {
    $in | format date "%Y-%m-%d" | into datetime -f "%Y-%m-%d" -z UTC
}

# Naive midnight for y-m-d, or null when the date does not exist (Feb 30).
def mk-date [y: int, m: int, d: int]: nothing -> any {
    try { {year: $y, month: $m, day: $d, timezone: "+00:00"} | into datetime } catch { null }
}

# Number of days in month `m` of year `y`.
def days-in-month [y: int, m: int]: nothing -> int {
    let next = if $m == 12 { mk-date ($y + 1) 1 1 } else { mk-date $y ($m + 1) 1 }
    (($next - (mk-date $y $m 1)) / 1day | math round)
}

# ISO weekday of a datetime in its own offset (Monday = 1 … Sunday = 7).
def weekday []: datetime -> int {
    $in | format date "%u" | into int
}

# Local midnight of the day containing the input, shifted by `n` calendar
# days. Goes through wall-clock time, so it is DST safe.
def day-of [n: int = 0]: datetime -> datetime {
    ($in | to-naive LOCAL | floor-day) + ($n * 1day) | wall-to-dt LOCAL
}

# Local midnight of the Monday that starts the input's week.
def week-of []: datetime -> datetime {
    let d = ($in | day-of)
    $d | day-of (1 - ($d | weekday))
}

# 30-minute row of a local datetime (0 … 47); `--ceil` rounds up (for ends).
def slot-of [--ceil]: datetime -> int {
    let r = ($in | into record)
    let mins = ($r.hour * 60 + $r.minute)
    if $ceil {
        let partial = if ($r.second + $r.millisecond + $r.microsecond + $r.nanosecond) > 0 { 1 } else { 0 }
        ($mins + $partial + 29) // 30
    } else {
        $mins // 30
    }
}

# User date argument → local midnight.
#   null / ""     today
#   +1 / "-2"     relative days (quote negatives, or Nushell reads a flag)
#   anything else `into datetime` (2026-12-24, tomorrow, "next friday", …)
def resolve-day [when?: any]: nothing -> datetime {
    let today = (date now | day-of)
    if $when == null or $when == "" { return $today }
    if ($when | describe) == "datetime" { return ($when | day-of) }
    let s = ($when | into string | str trim)
    if $s =~ '^[+-]\d+$' { return ($today | day-of ($s | into int)) }
    try {
        $s | into datetime -z LOCAL | day-of
    } catch {
        error make {msg: $"cannot understand the date '($s)'"}
    }
}

# "14:00–15:00" in the event's (local) offset.
def time-range [e: record]: nothing -> string {
    $"($e.start | format date '%H:%M')–($e.end | format date '%H:%M')"
}

# ----------------------------------------------------------------------------
# ICS parsing (RFC 5545)
# ----------------------------------------------------------------------------

# Split VEVENT content lines into {name, params, value}. Parameters may hold
# quoted values containing ':' or ';' (e.g. ALTREP="http://…").
def parse-props []: list<string> -> table {
    $in
    | parse -r '^(?<name>[A-Za-z0-9-]+)(?<params>(?:;(?:[^:;"]|"[^"]*")*)*):(?<value>.*)$'
    | update name { str uppercase }
}

# ";TZID=Romance Standard Time;VALUE=DATE" → {TZID: "…", VALUE: "DATE"}.
def parse-params []: string -> record {
    $in
    | parse -r ';(?<k>[^=;]+)=(?<v>"[^"]*"|[^;]*)'
    | reduce -f {} {|it, acc| $acc | upsert ($it.k | str uppercase) ($it.v | str trim -c '"') }
}

# Undo TEXT escaping: \n \N → newline, \, \; \\ → literal.
def unescape []: string -> string {
    $in
    | str replace -a '\\' (char nul)
    | str replace -a -r '\\[nN]' "\n"
    | str replace -a '\,' ','
    | str replace -a '\;' ';'
    | str replace -a (char nul) '\'
}

# First property row named `name` from a grouped VEVENT, or null.
def prop [p: record, name: string]: nothing -> any {
    $p | get -o $name | default [] | get -o 0
}

# Unescaped text value of property `name`, or "".
def text-of [p: record, name: string]: nothing -> string {
    let row = (prop $p $name)
    if $row == null { "" } else { $row.value | unescape | str trim }
}

# TZID → zone usable by Nushell: Windows names via WINDOWS_TZ, IANA names
# as-is, anything unknown (or no TZID = floating time) → LOCAL.
def resolve-tz []: string -> string {
    let id = ($in | str trim -c '"' | str replace -r '^/' '')
    if $id == "" { return "LOCAL" }
    let mapped = ($WINDOWS_TZ | get -o $id)
    if $mapped != null { return $mapped }
    let known = (try { "2000-01-01 00:00:00" | into datetime -f $WALL_FMT -z $id | ignore; true } catch { false })
    if $known { $id } else { "LOCAL" }
}

# One DATE / DATE-TIME value → {dt, allday, tz}.
#   20251211            all-day, local midnight
#   20251211T130000Z    UTC
#   20251211T140000     wall time in TZID (or floating → local)
def ics-dt [v: string, params: record]: nothing -> record {
    if ($params.VALUE? == "DATE") or (($v | str length) == 8) {
        {dt: ($v | into datetime -f "%Y%m%d" -z UTC | wall-to-dt LOCAL), allday: true, tz: "LOCAL"}
    } else if ($v | str ends-with "Z") {
        {dt: ($v | into datetime -f "%Y%m%dT%H%M%SZ" -z UTC), allday: false, tz: "UTC"}
    } else {
        let tz = ($params.TZID? | default "" | resolve-tz)
        {dt: ($v | into datetime -f "%Y%m%dT%H%M%S" -z UTC | wall-to-dt $tz), allday: false, tz: $tz}
    }
}

# Property row (DTSTART, EXDATE, …) → list of {dt, allday, tz}; EXDATE and
# RDATE values can be comma separated.
def dt-of []: record -> list {
    let row = $in
    let params = ($row.params | parse-params)
    $row.value | split row "," | each {|v| ics-dt ($v | str trim) $params }
}

# DURATION value (P1W, P1DT2H, PT30M, -PT15M) → duration.
def ics-duration []: string -> duration {
    let m = ($in | parse -r '^(?<sign>[+-]?)P(?:(?<w>\d+)W)?(?:(?<d>\d+)D)?(?:T(?:(?<h>\d+)H)?(?:(?<mi>\d+)M)?(?:(?<s>\d+)S)?)?$' | get -o 0)
    if $m == null { return 0sec }
    let n = {|x| if ($x | is-empty) { 0 } else { $x | into int } }
    let total = ((do $n $m.w) * 1wk + (do $n $m.d) * 1day + (do $n $m.h) * 1hr + (do $n $m.mi) * 1min + (do $n $m.s) * 1sec)
    if $m.sign == "-" { 0sec - $total } else { $total }
}

# RRULE value → normalized record:
#   {freq, interval, count, until, byday: [{n, wd}], bymonthday, bymonth, bysetpos, wkst}
# BYDAY ordinals: "2WE" → {n: 2, wd: 3}, "-1FR" → {n: -1, wd: 5}, "MO" → n 0.
# A date-only UNTIL includes the whole day.
def parse-rrule []: string -> record {
    let kv = ($in | split row ";" | parse "{k}={v}"
        | reduce -f {} {|it, acc| $acc | upsert ($it.k | str uppercase) $it.v })
    let ints = {|key|
        $kv | get -o $key | default "" | split row "," | where $it != ""
        | each { str replace "+" "" | into int }
    }
    let until = if $kv.UNTIL? == null { null } else {
        let u = (ics-dt $kv.UNTIL {})
        if $u.allday { ($u.dt | day-of 1) - 1sec } else { $u.dt }
    }
    {
        freq: ($kv.FREQ? | default "" | str uppercase)
        interval: ($kv.INTERVAL? | default "1" | into int)
        count: (if $kv.COUNT? == null { null } else { $kv.COUNT | into int })
        until: $until
        byday: ($kv.BYDAY? | default "" | split row "," | where $it != "" | each {|x|
            let m = ($x | parse -r '^(?<n>[+-]?\d*)(?<wd>[A-Za-z]{2})$' | first)
            {
                n: (if $m.n in ["" "+" "-"] { 0 } else { $m.n | str replace "+" "" | into int })
                wd: ($WEEKDAYS | get ($m.wd | str uppercase))
            }
        })
        bymonthday: (do $ints BYMONTHDAY)
        bymonth: (do $ints BYMONTH)
        bysetpos: (do $ints BYSETPOS)
        wkst: ($WEEKDAYS | get -o ($kv.WKST? | default "MO" | str uppercase) | default 1)
    }
}

# True when the text starts with one of `words` followed by ':' (any case).
def has-prefix [words: list<string>]: string -> bool {
    $in =~ ('(?i)^\s*(' + ($words | str join '|') + ')\s*:')
}

# Busy status: TRANSP:TRANSPARENT → free, else Outlook's BUSYSTATUS,
# else STATUS:TENTATIVE → tentative, else busy.
def busy-of [p: record]: nothing -> string {
    if (text-of $p TRANSP | str uppercase) == "TRANSPARENT" { return "free" }
    match (text-of $p X-MICROSOFT-CDO-BUSYSTATUS | str uppercase) {
        "BUSY" => "busy"
        "TENTATIVE" => "tentative"
        "FREE" => "free"
        "OOF" => "oof"
        "WORKINGELSEWHERE" => "elsewhere"
        _ => (if (text-of $p STATUS | str uppercase) == "TENTATIVE" { "tentative" } else { "busy" })
    }
}

# Lifecycle state used by the hide rules: cancelled | declined | confirmed.
def state-of [p: record, title: string]: nothing -> string {
    if (text-of $p STATUS | str uppercase) == "CANCELLED" or ($title | has-prefix $CANCEL_PREFIXES) {
        return "cancelled"
    }
    let me = ($env.CALCLI_EMAIL? | default "" | str lowercase)
    let self_declined = ($me != "" and ($p | get -o ATTENDEE | default [] | any {|a|
        ($a.value | str replace -r '(?i)^mailto:' '' | str trim | str lowercase) == $me and (($a.params | parse-params | get -o PARTSTAT) == "DECLINED")
    }))
    if $self_declined or ($title | has-prefix $DECLINED_PREFIXES) { "declined" } else { "confirmed" }
}

# Grouped VEVENT properties → normalized event record (absolute instants).
def to-event []: record -> record {
    let p = $in
    let start = (prop $p DTSTART | dt-of | first)
    let dtend = (prop $p DTEND)
    let duration = (prop $p DURATION)
    let end = if $dtend != null {
        $dtend | dt-of | first | get dt
    } else if $duration != null and $start.allday {
        # All-day durations are calendar days (P1D stays 1 day across DST).
        ($start.dt | to-naive $start.tz) + ($duration.value | ics-duration) | wall-to-dt $start.tz
    } else if $duration != null {
        $start.dt + ($duration.value | ics-duration)
    } else if $start.allday {
        $start.dt | day-of 1
    } else {
        $start.dt
    }
    let title = (text-of $p SUMMARY)
    let rrule = (prop $p RRULE)
    let rid = (prop $p RECURRENCE-ID)
    {
        uid: (text-of $p UID)
        title: $title
        location: (text-of $p LOCATION)
        description: (text-of $p DESCRIPTION)
        url: (text-of $p URL)
        start: $start.dt
        end: $end
        tz: $start.tz
        allday: ($start.allday or (text-of $p X-MICROSOFT-CDO-ALLDAYEVENT | str uppercase) == "TRUE")
        busy: (busy-of $p)
        state: (state-of $p $title)
        rrule: (if $rrule == null { null } else { $rrule.value | parse-rrule })
        exdates: ($p | get -o EXDATE | default [] | each { dt-of } | flatten | each {|x| $x.dt })
        rid: (if $rid == null { null } else { $rid | dt-of | first | get dt })
    }
}

# ICS text → list of normalized events (masters, overrides and singles).
def parse-ics []: string -> list {
    $in
    | str replace -a "\r\n" "\n"
    | str replace -a -r '\n[ \t]' ''                          # unfold (RFC 5545 §3.1)
    | str replace -a -r '(?s)BEGIN:VALARM.*?END:VALARM\n?' '' # alarms have their own DESCRIPTION
    | split row "BEGIN:VEVENT"
    | skip 1
    | each {|block| $block | split row "END:VEVENT" | first | lines | parse-props | group-by name | to-event }
}

# ----------------------------------------------------------------------------
# Cache
# ----------------------------------------------------------------------------

# Absolute path of the NUON cache.
def cache-path []: nothing -> string {
    $env.CALCLI_CACHE? | default ($nu.cache-dir | path join calcli $CACHE_FILE) | path expand
}

# Persist a complete cache.
def save-cache [cal: record]: nothing -> nothing {
    let p = (cache-path)
    mkdir ($p | path dirname)
    $cal | to nuon | save -f $p
}

# Upgrade the former single-calendar cache without discarding its cached events.
def migrate-v2-cache [cal: record]: nothing -> record {
    let fetched = ($cal.meta.fetched_at? | default (date now))
    let source = $cal.meta.source
    let events = ($cal.events | each {|e| $e | upsert calendar "default" })
    {
        version: $CACHE_VERSION
        calendars: [{
            name: "default"
            color: 0
            source: $source
            fetched_at: $fetched
            events: ($cal.meta.events? | default ($events | length))
            series: ($cal.meta.series? | default 0)
            overrides: ($cal.meta.overrides? | default 0)
        }]
        events: $events
    }
}

# Load the cache, preserving a v2 single-source cache as `default`.
def load-cache []: nothing -> record {
    let p = (cache-path)
    if not ($p | path exists) {
        error make {msg: "no calendar cache yet: add one with `calcli fetch -c <name> --url <url>` or `--file <path>`"}
    }
    let cal = (open $p)
    if ($cal.version? | default 0) == 2 {
        let migrated = (migrate-v2-cache $cal)
        save-cache $migrated
        return $migrated
    }
    if ($cal.version? | default 0) != $CACHE_VERSION {
        error make {msg: "calendar cache is from another calcli version: run `calcli fetch` again"}
    }
    $cal
}

# Empty state is distinct from a malformed or incompatible cache.
def load-cache-or-empty []: nothing -> record {
    if (cache-path | path exists) { load-cache } else {
        {version: $CACHE_VERSION, calendars: [], events: []}
    }
}

# Pick an explicit source. Non-URL values are local paths; webcal:// is fetched
# over https.
def resolve-source [url: any, file: any]: nothing -> record {
    if $file != null { return {kind: "file", location: ($file | path expand)} }
    let u = ($url | default "")
    if $u != "" {
        if $u =~ '^(?i)(https?|webcal)://' {
            {kind: "url", location: ($u | str replace -r '^(?i)webcal' 'https')}
        } else {
            {kind: "file", location: ($u | path expand)}
        }
    } else {
        error make {msg: "provide --url <url> or --file <path> when adding a calendar"}
    }
}

# Read a source as UTF-8 text.
def read-source [src: record]: nothing -> string {
    let raw = if $src.kind == "file" { open --raw $src.location } else { http get --raw $src.location }
    if ($raw | describe) == "binary" { $raw | decode utf-8 } else { $raw }
}

# ICS text → cache record. Recurring masters get a `skip` list with every
# instant that must not be generated: EXDATEs and RECURRENCE-IDs of their
# edited instances (those are stored as ordinary events with `rid` set).
# Exchange sometimes writes a RECURRENCE-ID as local midnight instead of the
# instance start; such ids go to `skip_days` and replace the instance of
# that day (only for series that do not themselves start at midnight).
def build-cache [source: record]: string -> record {
    let events = ($in | parse-ics)
    let overrides = ($events | where rid != null | group-by uid)
    let events = ($events | each {|e|
        if $e.rrule == null {
            $e | merge {skip: [], skip_days: []}
        } else {
            let rids = ($overrides | get -o $e.uid | default [] | each {|o| $o.rid })
            let midnight = {|d| ($d | to-naive $e.tz | format date "%H:%M:%S") == "00:00:00" }
            let loose = if (do $midnight $e.start) { [] } else {
                $rids | where $midnight | each {|r| $r | to-naive $e.tz | format date "%Y-%m-%d" }
            }
            $e | merge {skip: ($e.exdates ++ $rids), skip_days: $loose}
        }
    })
    {
        version: $CACHE_VERSION
        meta: {
            source: $source
            fetched_at: (date now)
            events: ($events | length)
            series: ($events | where rrule != null | length)
            overrides: ($events | where rid != null | length)
        }
        events: $events
    }
}

# Return the first unused palette index, or fail at the configured cap.
def free-color [calendars: list]: nothing -> int {
    let used = ($calendars | each {|c| $c.color })
    let free = (0..<$MAX_CALENDARS | where {|i| $i not-in $used } | get -o 0)
    if $free == null {
        error make {msg: $"calendar limit reached (maximum ($MAX_CALENDARS)); remove one with `calcli calendars remove <name>`"}
    }
    $free
}

# Validate and split a comma-separated calendar selection.
def parse-calendar-names []: string -> list<string> {
    let names = ($in | split row "," | each { str trim } | sort | uniq)
    if ($names | is-empty) or ($names | any {|n| $n == "" or $n !~ '^[a-z0-9_-]+$'}) {
        error make {msg: "calendar names must match ^[a-z0-9_-]+$ and be comma-separated"}
    }
    $names
}

# Resolve a requested set, or return every registered calendar when omitted.
def resolve-calendars [cal: record, requested: string]: nothing -> list<string> {
    let available = ($cal.calendars | each {|c| $c.name })
    if ($available | is-empty) {
        error make {msg: "no calendars registered; add one with `calcli fetch -c <name> --url <url>` or `--file <path>`"}
    }
    let names = if $requested == "" { $available } else { $requested | parse-calendar-names }
    let missing = ($names | where {|n| $n not-in $available })
    if ($missing | is-not-empty) {
        error make {msg: $"unknown calendar(s): ($missing | str join ', '); known calendars: ($available | str join ', ')"}
    }
    $names
}

# Cache timestamp key for only the calendars visible in this query.
def calendars-stamp [cal: record, names: list<string>]: nothing -> string {
    $cal.calendars
    | where {|c| $c.name in $names }
    | each {|c| $"($c.name):($c.fetched_at | into int)" }
    | str join ","
}

# Fetch/register a set of calendars. A failed refresh leaves its last good data.
def refresh-calendars [cal: record, names: list<string>, source: any = null]: nothing -> record {
    mut next = $cal
    mut results = []
    mut successes = 0
    for name in $names {
        let existing = ($next.calendars | where name == $name | get -o 0)
        let selected_source = if $source == null {
            if $existing == null {
                $results = ($results | append {calendar: $name, ok: false, error: "calendar is not registered"})
                continue
            }
            $existing.source
        } else {
            $source
        }
        let color = if $existing == null { free-color $next.calendars } else { $existing.color }
        let outcome = (try {
            {ok: true, built: (read-source $selected_source | build-cache $selected_source)}
        } catch {|err|
            {ok: false, error: $err.msg}
        })
        if not $outcome.ok {
            $results = ($results | append {calendar: $name, ok: false, error: $outcome.error})
        } else {
            let built = $outcome.built
            let meta = $built.meta
            let record = {
                name: $name
                color: $color
                source: $selected_source
                fetched_at: $meta.fetched_at
                events: $meta.events
                series: $meta.series
                overrides: $meta.overrides
            }
            let tagged = ($built.events | each {|e| $e | upsert calendar $name })
            let without = ($next.events | where {|e| ($e.calendar? | default "") != $name })
            let calendars = ($next.calendars | where name != $name | append $record | sort-by color)
            $next = {
                version: $CACHE_VERSION
                calendars: $calendars
                events: ($without ++ $tagged)
            }
            $successes += 1
            $results = ($results | append {calendar: $name, ok: true, events: $record.events, fetched_at: $record.fetched_at})
        }
    }
    {cache: $next, results: $results, successes: $successes}
}

# ----------------------------------------------------------------------------
# Recurrence expansion (query time)
# ----------------------------------------------------------------------------

# Naive start of the week containing naive date `d`, for week start `wkst`.
def week-start-naive [d: datetime, wkst: int]: nothing -> datetime {
    $d - (((($d | weekday) - $wkst + 7) mod 7) * 1day)
}

# Index of the period (day/week/month/year, in INTERVAL steps) that holds
# naive datetime `at`. Used to skip ahead when there is no COUNT.
def period-index [r: record, base_day: datetime, at: datetime]: nothing -> int {
    match $r.freq {
        "DAILY" => ((($at - $base_day) / 1day | math floor) // $r.interval)
        "WEEKLY" => ((($at - (week-start-naive $base_day $r.wkst)) / 7day | math floor) // $r.interval)
        "MONTHLY" => {
            let a = ($at | into record)
            let b = ($base_day | into record)
            ((($a.year - $b.year) * 12 + $a.month - $b.month) // $r.interval)
        }
        "YEARLY" => (((($at | into record).year) - (($base_day | into record).year)) // $r.interval)
        _ => 0
    }
}

# Naive first day of the k-th period.
def period-start [r: record, base_day: datetime, k: int]: nothing -> datetime {
    let step = ($k * $r.interval)
    let b = ($base_day | into record)
    match $r.freq {
        "DAILY" => ($base_day + $step * 1day)
        "WEEKLY" => ((week-start-naive $base_day $r.wkst) + $step * 7day)
        "MONTHLY" => {
            let t = ($b.year * 12 + ($b.month - 1) + $step)
            mk-date ($t // 12) ($t mod 12 + 1) 1
        }
        _ => (mk-date ($b.year + $step) 1 1)
    }
}

# Days of `all` (consecutive naive days) matching BYDAY entries; ordinals
# (2WE, -1FR) count inside `all`, so it can be a month or a whole year.
def byday-days [byday: list, all: list]: nothing -> list {
    $byday | each {|bd|
        let hits = ($all | where {|d| ($d | weekday) == $bd.wd })
        if $bd.n == 0 {
            $hits
        } else {
            let i = if $bd.n > 0 { $bd.n - 1 } else { ($hits | length) + $bd.n }
            if $i >= 0 and $i < ($hits | length) { [($hits | get $i)] } else { [] }
        }
    } | flatten
}

# `n` consecutive naive days starting at `first`.
def day-span [first: datetime, n: int]: nothing -> list {
    0..<$n | each {|i| $first + $i * 1day }
}

# Candidate days of month y-m: BYMONTHDAY (negative = from the end; when
# BYDAY is also given, only days on those weekdays), else BYDAY (with
# optional ordinal: 2WE, -1FR, or every MO), else `dflt` (the DTSTART day of
# month; months without that day are skipped).
def month-days [r: record, y: int, m: int, dflt: int]: nothing -> list {
    let dim = (days-in-month $y $m)
    if ($r.bymonthday | is-not-empty) {
        let wds = ($r.byday | each {|x| $x.wd })
        $r.bymonthday
        | each {|md| if $md > 0 { $md } else { $dim + $md + 1 } }
        | where {|d| $d >= 1 and $d <= $dim }
        | each {|d| mk-date $y $m $d }
        | where {|d| ($wds | is-empty) or (($d | weekday) in $wds) }
    } else if ($r.byday | is-not-empty) {
        byday-days $r.byday (day-span (mk-date $y $m 1) $dim)
    } else if $dflt <= $dim {
        [(mk-date $y $m $dflt)]
    } else {
        []
    }
}

# Candidate days of year y for FREQ=YEARLY:
#   BYMONTH given                → those months (month-days rules)
#   BYMONTHDAY without BYMONTH   → every month
#   BYDAY without BYMONTH        → weekdays of the year (20MO = 20th Monday)
#   nothing                      → the DTSTART month and day
def year-days [r: record, y: int, b: record]: nothing -> list {
    if ($r.bymonth | is-not-empty) {
        $r.bymonth | each {|m| month-days $r $y $m $b.day } | flatten
    } else if ($r.bymonthday | is-not-empty) {
        1..12 | each {|m| month-days $r $y $m $b.day } | flatten
    } else if ($r.byday | is-not-empty) {
        let first = (mk-date $y 1 1)
        byday-days $r.byday (day-span $first ((((mk-date ($y + 1) 1 1) - $first) / 1day) | math round))
    } else {
        month-days $r $y $b.month $b.day
    }
}

# True when naive date `d` is one of the BYMONTHDAY values (negative = from the end).
def month-day-match [d: datetime, mds: list<int>]: nothing -> bool {
    let rec = ($d | into record)
    let dim = (days-in-month $rec.year $rec.month)
    $mds | any {|md| $md == $rec.day or ($dim + $md + 1) == $rec.day }
}

# Sorted, de-duplicated naive candidate days inside the period starting at
# `p0`, with BYMONTH / BYMONTHDAY / BYDAY applied as filters where RFC 5545
# says so, then BYSETPOS.
def period-days [r: record, base_day: datetime, p0: datetime]: nothing -> list {
    let b = ($base_day | into record)
    let wds = ($r.byday | each {|x| $x.wd })
    let days = match $r.freq {
        "DAILY" => [$p0]
        "WEEKLY" => {
            let want = if ($wds | is-empty) { [($base_day | weekday)] } else { $wds }
            0..6 | each {|i| $p0 + $i * 1day } | where {|d| ($d | weekday) in $want }
        }
        "MONTHLY" => {
            let p = ($p0 | into record)
            month-days $r $p.year $p.month $b.day
        }
        _ => (year-days $r (($p0 | into record).year) $b)
    }
    let days = ($days
    | where {|d| ($r.bymonth | is-empty) or (($d | into record).month in $r.bymonth) }
    | where {|d| ($r.freq not-in ["DAILY" "WEEKLY"]) or ($r.bymonthday | is-empty) or (month-day-match $d $r.bymonthday) }
    | where {|d| $r.freq != "DAILY" or ($wds | is-empty) or (($d | weekday) in $wds) }
    | uniq
    | sort)
    # BYSETPOS picks positions (1 = first, -1 = last) from the period's set.
    let setpos = ($r.bysetpos? | default [])
    if ($setpos | is-empty) { return $days }
    let n = ($days | length)
    $setpos
    | each {|p| if $p > 0 { $p - 1 } else { $n + $p } }
    | where {|i| $i >= 0 and $i < $n }
    | each {|i| $days | get $i }
    | uniq
    | sort
}

# True when [e.start, e.end) intersects [from, to). Zero-length events count
# when they start inside the window.
def overlaps [e: record, from: datetime, to: datetime]: nothing -> bool {
    $e.start < $to and ($e.end > $from or $e.start >= $from)
}

# Expand one recurring master into the occurrences intersecting [from, to).
# Walks periods from DTSTART (or skips ahead when there is no COUNT, since
# COUNT must be counted from the first instance), generates wall-clock
# candidates in the event's time zone and converts each to an instant.
def expand [e: record, from: datetime, to: datetime]: nothing -> list {
    let r = $e.rrule
    if $r.freq not-in ["DAILY" "WEEKLY" "MONTHLY" "YEARLY"] {
        return (if (overlaps $e $from $to) { [$e] } else { [] })
    }
    let dur = ($e.end - $e.start)
    if $e.start >= $to or ($r.until != null and $r.until < ($from - $dur)) { return [] }
    let base = ($e.start | to-naive $e.tz)
    let base_day = ($base | floor-day)
    let tod = ($base - $base_day)
    let lo = (($from - $dur) | to-naive $e.tz)
    let hi = ($to | to-naive $e.tz)
    let skip = ($e.skip | each { into int })
    let skip_days = ($e.skip_days? | default [])
    # All-day events keep their length in calendar days, not in hours.
    let wall_dur = if $e.allday { ($e.end | to-naive $e.tz) - $base } else { null }
    mut k = if $r.count == null { [((period-index $r $base_day $lo) - 1) 0] | math max } else { 0 }
    mut n = 0
    mut out = []
    mut done = false
    while not $done {
        let p0 = (period-start $r $base_day $k)
        if $p0 > $hi { break }
        for d in (period-days $r $base_day $p0) {
            let wall = ($d + $tod)
            if $wall < $base { continue }
            if $wall >= $hi { $done = true; break }
            let st = ($wall | wall-to-dt $e.tz)
            if $r.until != null and $st > $r.until { $done = true; break }
            # Candidates inside a DST gap do not exist (RFC 5545 §3.3.10) and
            # are not counted; DTSTART itself was already resolved forward.
            if $wall != $base and not $e.allday and ($st | to-naive $e.tz) != $wall { continue }
            $n += 1
            if $r.count != null and $n > $r.count { $done = true; break }
            let en = if $e.allday { $wall + $wall_dur | wall-to-dt $e.tz } else { $st + $dur }
            let occ = ($e | merge {start: $st, end: $en})
            let skipped = (($st | into int) in $skip) or (($skip_days | is-not-empty) and (($wall | format date "%Y-%m-%d") in $skip_days))
            if (overlaps $occ $from $to) and not $skipped {
                $out = ($out | append $occ)
            }
        }
        $k += 1
    }
    $out
}

# ----------------------------------------------------------------------------
# Query layer (shared by every command and the TUI)
# ----------------------------------------------------------------------------

# Default hide rules: cancelled, declined and free/transparent events.
def visible [e: record]: nothing -> bool {
    $e.state == "confirmed" and $e.busy != "free"
}

# Case-insensitive text match on title, location and description.
def matches [e: record, q: string]: nothing -> bool {
    [$e.title $e.location $e.description] | any {|f| $f | str contains -i $q }
}

# Public row shape: local times, flags, and everything needed for details.
def present [e: record, calendar: any]: nothing -> record {
    {
        start: ($e.start | date to-timezone (local-tz))
        end: ($e.end | date to-timezone (local-tz))
        title: $e.title
        location: $e.location
        busy: $e.busy
        state: $e.state
        allday: $e.allday
        recurring: ($e.rrule != null or $e.rid != null)
        uid: $e.uid
        description: $e.description
        url: $e.url
        calendar: ($calendar.name? | default "")
        cal_color: (if $calendar == null { "#808080" } else { $CALENDAR_COLORS | get $calendar.color })
    }
}

# Occurrences intersecting [from, to), in local time, sorted by start.
#   --all     keep cancelled / declined / free events
#   --match   only events whose text contains this string
def events-in [
    cal: record
    from: datetime
    to: datetime
    --all
    --match: string = ""
    --calendars: list<string> = []
]: nothing -> list {
    let source = ($cal.events | where {|e| ($calendars | is-empty) or (($e.calendar? | default "") in $calendars) })
    let singles = ($source | where rrule == null | where {|e| overlaps $e $from $to })
    let series = ($source | where rrule != null | each {|e| expand $e $from $to } | flatten)
    let calendars = ($cal.calendars? | default [])
    $singles ++ $series
    | where {|e| $all or (visible $e) }
    | where {|e| $match == "" or (matches $e $match) }
    | each {|e|
        let calendar = ($calendars | where name == ($e.calendar? | default "") | get -o 0)
        present $e $calendar
    }
    | sort-by start title calendar
}

# Events from `now` onwards: today first, the full LOOKAHEAD only if needed
# (keeps `calcli now --short` fast enough for a prompt).
def upcoming [cal: record, now: datetime, all: bool, calendars: list<string>]: nothing -> list {
    let soon = (events-in $cal $now ($now | day-of 1) --all=$all --calendars=$calendars)
    if ($soon | where start > $now | is-not-empty) { $soon } else { events-in $cal $now ($now + $LOOKAHEAD) --all=$all --calendars=$calendars }
}

# One-line status shared by `calcli now --short` and the TUI header.
def status-line [evs: list, now: datetime]: nothing -> string {
    let cur = ($evs | where {|e| not $e.allday and $e.start <= $now and $e.end > $now })
    if ($cur | is-not-empty) {
        let e = ($cur | first)
        return $"▶ ($e.title) · ($e.end - $now | humanize) left"
    }
    let nxt = ($evs | where {|e| not $e.allday and $e.start > $now })
    if ($nxt | is-empty) { "free" } else { $"next: ($nxt.0.title) in ($nxt.0.start - $now | humanize)" }
}

# ----------------------------------------------------------------------------
# Output: tables or colored agenda (--pretty)
# ----------------------------------------------------------------------------

# Style record for an event block (cancelled/declined override busy status).
def style-of [e: record]: nothing -> record {
    if $e.state != "confirmed" { $THEME.event.cancelled } else { $THEME.event | get -o $e.busy | default $THEME.event.busy }
}

# Short label: the state when not confirmed, otherwise the busy status.
def label-of [e: record]: nothing -> string {
    if $e.state != "confirmed" { $e.state } else { $e.busy }
}

# One agenda line: colored bar, time, title, location, label.
def agenda-line [e: record]: nothing -> string {
    let st = (style-of $e)
    let when = (if $e.allday { "all day" } else { time-range $e } | fit 11)
    let title = if $e.state != "confirmed" {
        $e.title | paint {fg: $st.fg, attr: "s"}
    } else {
        $e.title | paint {fg: $THEME.text, attr: "b"}
    }
    let loc = if $e.location == "" { "" } else { $"  ($e.location)" | paint {fg: $THEME.dim} }
    let label = (label-of $e)
    let tag = if $label == "busy" { "" } else { $"  [($label)]" | paint {fg: $st.bar} }
    let rec = if $e.recurring { " ↻" | paint {fg: $THEME.dim} } else { "" }
    $"  ("▌" | paint {fg: $e.cal_color}) ($when | paint {fg: $THEME.dim}) ($title)($rec)($loc)($tag)"
}

# Colored agenda grouped by day (events are already sorted by start).
def render-agenda []: list -> string {
    let evs = $in
    if ($evs | is-empty) { return ("No events." | paint {fg: $THEME.dim}) }
    let today = (date now | day-of)
    $evs
    | chunk-by {|e| $e.start | format date "%Y-%m-%d" }
    | each {|group|
        let d = ($group.0.start | day-of)
        let head = ($d | format date "%a %d %b %Y") + (if $d == $today { "  · today" } else { "" })
        [($head | paint {fg: $THEME.accent, attr: "b"})] ++ ($group | each {|e| agenda-line $e })
    }
    | flatten
    | str join "\n"
}

# Common tail of the listing commands: table, or agenda text with --pretty.
def emit [pretty: bool]: list -> any {
    let evs = $in
    if $pretty { $evs | render-agenda } else {
        $evs | select start end title location busy state allday recurring uid description url calendar
    }
}

# ----------------------------------------------------------------------------
# Public commands
# ----------------------------------------------------------------------------

# Show calcli version
export def version [] : nothing -> string {
  $CALCLI_VERSION
}

# Add/update a named calendar, or refresh one or more registered calendars.
export def "fetch" [
    --calendar (-c): string
    --url (-u): string
    --file (-f): path
]: nothing -> table {
    if $url != null and $file != null {
        error make {msg: "pass either --url or --file, not both"}
    }
    let cache = (load-cache-or-empty)
    let requested = ($calendar | default "")
    let has_source = $url != null or $file != null
    let names = if $has_source {
        if $requested == "" {
            error make {msg: "adding a calendar requires `--calendar (-c) <name>`"}
        }
        let parsed = ($requested | parse-calendar-names)
        if ($parsed | length) != 1 {
            error make {msg: "a source can only be assigned to one calendar at a time"}
        }
        $parsed
    } else {
        resolve-calendars $cache $requested
    }
    let source = if $has_source { resolve-source $url $file } else { null }
    let refreshed = (refresh-calendars $cache $names $source)
    if $refreshed.successes > 0 { save-cache $refreshed.cache }
    if $refreshed.successes == 0 {
        let errors = ($refreshed.results | each {|r| $"($r.calendar): ($r.error)" } | str join "; ")
        error make {msg: $"no calendars refreshed successfully: ($errors)"}
    }
    $refreshed.results
}

def get-calendar-names [] {
    (load-cache | get calendars | get name)
}

# List registered calendars, optionally remove one, or scope the list with -c.
export def remove [
    name: string@get-calendar-names
]: nothing -> any {
    let cal = (load-cache)
    let found = ($cal.calendars | where name == $name)
    if ($found | is-empty) {
        error make {msg: $"unknown calendar: ($name)"}
    }
    let updated = {
        version: $CACHE_VERSION
        calendars: ($cal.calendars | where name != $name)
        events: ($cal.events | where {|e| ($e.calendar? | default "") != $name })
    }
    save-cache $updated
    return {removed: $name}
}

# List registered calendars
export def calendars [
]: nothing -> any {
    let cal = (load-cache)
    $cal.calendars
    | each {|c|
        let color = ($CALENDAR_COLORS | get $c.color)
        {
            name: $c.name
            color: $color
            swatch: ("▌" | paint {fg: $color})
            source: $c.source.location
            fetched_at: $c.fetched_at
            events: $c.events
            series: $c.series
            overrides: $c.overrides
        }
    }
}

# What is happening now; when nothing is, the next event(s).
#
# Examples:
#   calcli now
#   calcli now --short        # "▶ Standup · 12m left" — for prompts / tmux
export def "now" [
    --calendar (-c): string
    --all (-a)      # include cancelled / declined / free events
    --pretty (-p)   # colored agenda instead of a table
    --short (-s)    # single status line
]: nothing -> any {
    let now = (date now)
    let cal = (load-cache)
    let calendars = (resolve-calendars $cal ($calendar | default ""))
    let evs = (upcoming $cal $now $all $calendars)
    if $short { return (status-line $evs $now) }
    let current = ($evs | where {|e| $e.start <= $now and $e.end > $now })
    if ($current | is-not-empty) { return ($current | emit $pretty) }
    let later = ($evs | where start > $now)
    let first = ($later | get -o 0.start)
    $later | where start == $first | emit $pretty
}

# The next event(s) starting after now.
#
# Examples:
#   calcli next
#   calcli next -n 5 --pretty
export def "next" [
    --calendar (-c): string
    --count (-n): int = 1   # how many events
    --all (-a)              # include cancelled / declined / free events
    --pretty (-p)           # colored agenda instead of a table
]: nothing -> any {
    let now = (date now)
    let cal = (load-cache)
    let calendars = (resolve-calendars $cal ($calendar | default ""))
    let evs = (upcoming $cal $now $all $calendars | where start > $now)
    let evs = if ($evs | length) >= $count { $evs } else { events-in $cal $now ($now + $LOOKAHEAD) --all=$all --calendars=$calendars | where start > $now }
    $evs | first ([$count ($evs | length)] | math min) | emit $pretty
}

# Events of one day.
#
# Examples:
#   calcli day
#   calcli day tomorrow
#   calcli day 2026-12-24 --pretty
#   calcli day "-1"           # yesterday (quoted, otherwise it is read as a flag)
export def "day" [
    when?: string   # date, "tomorrow", +N / -N days (default: today)
    --calendar (-c): string
    --all (-a)      # include cancelled / declined / free events
    --pretty (-p)   # colored agenda instead of a table
]: nothing -> any {
    let d = (resolve-day $when)
    let cal = (load-cache)
    let calendars = (resolve-calendars $cal ($calendar | default ""))
    events-in $cal $d ($d | day-of 1) --all=$all --calendars=$calendars | emit $pretty
}

# Events of the Monday-based week containing `when`.
#
# Examples:
#   calcli week
#   calcli week +7 --pretty
export def "week" [
    when?: string   # any day of the week (default: today)
    --calendar (-c): string
    --all (-a)      # include cancelled / declined / free events
    --pretty (-p)   # colored agenda instead of a table
]: nothing -> any {
    let ws = (resolve-day $when | week-of)
    let cal = (load-cache)
    let calendars = (resolve-calendars $cal ($calendar | default ""))
    events-in $cal $ws ($ws | day-of 7) --all=$all --calendars=$calendars | emit $pretty
}

# Search title, location and description (case-insensitive).
#
# Recurrences need a bounded window: -30d … +180d unless --from/--to are set.
#
# Examples:
#   calcli search architecture
#   calcli search "1:1" --from 2026-01-01 --to 2026-12-31 --pretty
export def "search" [
    query: string    # text to look for
    --from: string   # window start (date, "today", +N / -N days)
    --to: string     # window end, exclusive
    --calendar (-c): string
    --all (-a)       # include cancelled / declined / free events
    --pretty (-p)    # colored agenda instead of a table
]: nothing -> any {
    let today = (date now | day-of)
    let from = if $from == null { $today - $SEARCH_WINDOW.past } else { resolve-day $from }
    let to = if $to == null { $today + $SEARCH_WINDOW.future } else { resolve-day $to }
    let cal = (load-cache)
    let calendars = (resolve-calendars $cal ($calendar | default ""))
    events-in $cal $from $to --all=$all --match=$query --calendars=$calendars | emit $pretty
}

# ----------------------------------------------------------------------------
# TUI: data layout
# ----------------------------------------------------------------------------

# Give overlapping events side-by-side lanes (Outlook style). Input must be
# sorted by start row. Every event of an overlap cluster gets the cluster's
# lane count so they share the column width evenly.
def assign-lanes []: list -> list {
    mut out = []
    mut group = []
    mut ends = []   # per lane: first free row
    for e in $in {
        if ($ends | is-not-empty) and $e.s0 >= ($ends | math max) {
            let n = ($ends | length)
            $out = ($out ++ ($group | update lanes $n))
            $group = []
            $ends = []
        }
        let free = ($ends | enumerate | where {|x| $x.item <= $e.s0 } | get -o 0.index)
        let lane = ($free | default ($ends | length))
        $ends = if $free == null { $ends | append $e.s1 } else { $ends | update $lane $e.s1 }
        $group = ($group | append ($e | insert lane $lane | insert lanes 1))
    }
    let n = ($ends | length)
    $out ++ ($group | update lanes $n)
}

# Layout of one day [d0, d1):
#   items  all-day events first (s0 = -1), then timed events with rows
#          [s0, s1) and lanes — the order used by j/k selection
#   slots  for each of the 48 rows, the item indexes covering it
def day-layout [evs: list, d0: datetime, d1: datetime]: nothing -> record {
    let todays = ($evs | where {|e| $e.start < $d1 and ($e.end > $d0 or $e.start >= $d0) })
    let whole = {|e| $e.allday or ($e.start <= $d0 and $e.end >= $d1) }
    let allday = ($todays | where $whole | each {|e| $e | merge {s0: -1, s1: -1, lane: 0, lanes: 1} })
    let timed = ($todays | where {|e| not (do $whole $e) } | each {|e|
        let s0 = if $e.start <= $d0 { 0 } else { $e.start | slot-of }
        let s1 = if $e.end >= $d1 { $TUI.slots } else { $e.end | slot-of --ceil }
        $e | merge {s0: $s0, s1: ([$s1 ($s0 + 1)] | math max)}
    } | sort-by s0 s1 | assign-lanes)
    let items = ($allday ++ $timed)
    let indexed = ($items | enumerate)
    {
        date: $d0
        items: $items
        slots: (0..<$TUI.slots | each {|sl| $indexed | where {|x| $x.item.s0 <= $sl and $sl < $x.item.s1 } | get index })
    }
}

# Layout of the Monday-based week starting at `ws`.
def week-layout [cal: record, ws: datetime, all: bool, filter: string, calendars: list<string>]: nothing -> record {
    let evs = (events-in $cal $ws ($ws | day-of 7) --all=$all --match=$filter --calendars=$calendars)
    {start: $ws, days: (0..6 | each {|i| day-layout $evs ($ws | day-of $i) ($ws | day-of ($i + 1)) })}
}

# Index (0 … 6) of the selected day inside the loaded week.
def day-index [s: record]: nothing -> int {
    (($s.day - $s.data.start) / 1day | math round) | clamp 0 6
}

# Currently selected event (or null).
def selected-item [s: record]: nothing -> any {
    $s.data.days | get (day-index $s) | get items | get -o $s.sel
}

# Index to select after moving to another day/week. `pick` is either an
# exact event {calendar, uid, start} or a row to select near.
def pick-index [items: list, pick: record]: nothing -> int {
    if ($items | is-empty) { return 0 }
    let indexed = ($items | enumerate)
    if $pick.uid? != null {
        let exact = ($indexed | where {|x| $x.item.uid == $pick.uid and $x.item.start == $pick.start and ($pick.calendar? == null or $x.item.calendar == $pick.calendar) } | get -o 0.index)
        if $exact != null { return $exact }
    }
    if $pick.slot < 0 { return 0 }
    $indexed | where {|x| $x.item.s0 >= 0 and $x.item.s1 > $pick.slot } | get -o 0.index | default (($items | length) - 1)
}

# ----------------------------------------------------------------------------
# TUI: rendering
# ----------------------------------------------------------------------------

# Top border with embedded titles, lazygit style: ╭─ left ──── right ─╮
def frame-top [w: int, left: string, right: string, color: string = ""]: nothing -> string {
    let bc = {fg: (if $color == "" { $THEME.border } else { $color })}
    let l = (if $left == "" { "" } else { $" ($left) " } | clip ([($w - 5) 0] | math max))
    let room = ([($w - 5 - ($l | dwidth)) 0] | math max)
    let r = (if $right == "" or $room < 4 { "" } else { $" ($right) " | clip $room })
    let dashes = ($w - 4 - ($l | dwidth) - ($r | dwidth))
    ("╭─" | paint $bc) + ($l | paint {fg: $THEME.title, attr: "b"}) + (rep $dashes "─" | paint $bc) + ($r | paint {fg: $THEME.accent}) + ("─╮" | paint $bc)
}

# Text with an icon, wrapped with a hanging indent.
def labeled [icon: string, text: string, w: int, style: record]: nothing -> list<string> {
    $text | wrap ($w - 2) | enumerate | each {|x|
        (if $x.index == 0 { $"($icon) " } else { "  " }) + ($x.item | paint $style)
    }
}

# Glow-like event details, every line at most `w` columns wide.
# Shared by the day-view side pane, the popup and `y` (copy).
def detail-lines [e: any, w: int]: nothing -> list<string> {
    if $e == null { return [("Nothing selected" | paint {fg: $THEME.dim})] }
    let st = (style-of $e)
    let date = ($e.start | format date "%a %d %b %Y")
    let when = if $e.allday { $"($date) · all day" } else { $"($date) · (time-range $e) · ($e.end - $e.start | humanize)" }
    let tags = ([(label-of $e)] ++ (if $e.recurring { ["recurring"] } else { [] }) | str join " · ")
    let notes = ($e.description | str trim)
    let links = ($"($e.description) ($e.url)" | parse -r '(?<u>https?://[^\s<>"]+)' | get u | uniq)
    let section = {|name| ["" ($name | paint {fg: $THEME.accent, attr: "b"})] }
    (
        ($e.title | wrap $w | each { paint {fg: $THEME.title, attr: "b"} })
        ++ [(rep $w "─" | paint {fg: $THEME.grid})]
        ++ (labeled "◷" $when $w {fg: $THEME.text})
        ++ (if ($e.calendar? | default "") == "" { [] } else { labeled ("▌" | paint {fg: $e.cal_color}) $e.calendar $w {fg: $THEME.text} })
        ++ (if $e.location == "" { [] } else { labeled "⌖" $e.location $w {fg: $THEME.text} })
        ++ (labeled ("●" | paint {fg: $st.bar}) $tags $w {fg: $st.bar})
        ++ (if $notes == "" { [] } else { (do $section "Notes") ++ ($notes | wrap $w | each { paint {fg: $THEME.text} }) })
        ++ (if ($links | is-empty) { [] } else {
            (do $section "Links") ++ ($links | each {|u| $u | wrap $w | each { paint {fg: $THEME.link, attr: "u"} } } | flatten)
        })
    )
}

# Width of floating popups for a terminal `cols` wide.
def popup-width [cols: int]: nothing -> int {
    [($cols - 8) 78] | math min
}

# Centered floating box, drawn with absolute cursor moves over the frame.
def popup [title: string, body: list<string>, cols: int, rows: int]: nothing -> string {
    let w = (popup-width $cols)
    let body = ($body | first ([($rows - 8) 1] | math max))
    let h = (($body | length) + 2)
    let x = (($cols - $w) // 2 + 1)
    let y = (($rows - $h) // 2 + 1)
    let bc = {fg: $THEME.accent}
    let side = ("│" | paint $bc)
    let lines = (
        [(frame-top $w $title "Esc to close" $THEME.accent)]
        ++ ($body | each {|l| $"($side) ($l | pad ($w - 4)) ($side)" })
        ++ [("╰" + (rep ($w - 2) "─") + "╯" | paint $bc)]
    )
    $lines | enumerate | each {|it| $"\e[($y + $it.index);($x)H($it.item)(ansi reset)" } | str join
}

# Event block row: colored bar + text for row `off` of the block
# (0 title, 1 time, 2 location). Selected events use the selection colors.
def event-cell [e: record, off: int, w: int, selected: bool]: nothing -> string {
    if $w <= 0 { return "" }
    let st = (style-of $e)
    let bg = if $selected { $THEME.selected_bg } else { $st.bg }
    let fg = if $selected { $THEME.selected_fg } else { $st.fg }
    let bar = ("▎" | paint {fg: $e.cal_color, bg: $bg})
    if $w == 1 { return $bar }
    let text = match $off {
        0 => (if ($e.s1 - $e.s0) == 1 { $"($e.title) · ($e.start | format date '%H:%M')" } else { $e.title })
        1 => (if $w < 13 { $e.start | format date "%H:%M" } else { time-range $e })
        2 => $e.location
        _ => ""
    }
    let style = if $off != 0 { {fg: $fg, bg: $bg} } else if $e.state != "confirmed" { {fg: $fg, bg: $bg, attr: "bs"} } else { {fg: $fg, bg: $bg, attr: "b"} }
    $bar + ($text | fit ($w - 1) | paint $style)
}

# Choose a top-aligned glyph for the first 15 minutes of a half-hour slot,
# then a centered rule for the remaining 15 minutes.
def now-line-glyph [minute: int]: nothing -> string {
    if ($minute mod 30) < 15 { "‾" } else { "─" }
}

# Empty grid cell: moving now-line, faint hour line, or blank half hour.
def empty-cell [slot: int, w: int, now_here: bool, minute: int]: nothing -> string {
    if $now_here {
        rep $w (now-line-glyph $minute) | paint {fg: $THEME.now}
    } else if ($slot mod 2) == 0 {
        rep $w "¯" | paint {fg: $THEME.grid}
    } else {
        rep $w
    }
}

# One grid cell (day `i`, row `slot`): events split into their lanes.
def grid-cell [d: record, i: int, slot: int, w: int, ctx: record]: nothing -> string {
    let hits = ($d.slots | get $slot)
    let now_here = ($d.date == $ctx.today and $slot == $ctx.now_slot)
    if ($hits | is-empty) { return (empty-cell $slot $w $now_here $ctx.now_minute) }
    let lanes = ($d.items | get ($hits | first) | get lanes)
    let base = ($w // $lanes)
    0..<$lanes | each {|l|
        let lw = if $l == ($lanes - 1) { $w - $base * ($lanes - 1) } else { $base }
        let hit = ($hits | where {|h| ($d.items | get $h | get lane) == $l } | get -o 0)
        if $hit == null {
            empty-cell $slot $lw $now_here $ctx.now_minute
        } else {
            let e = ($d.items | get $hit)
            event-cell $e ($slot - ([$e.s0 $ctx.scroll] | math max)) $lw ($i == $ctx.sel_day and $hit == $ctx.sel)
        }
    } | str join
}

# All-day row cell: the selected (or first) all-day event plus "+N".
def allday-cell [d: record, i: int, w: int, ctx: record]: nothing -> string {
    let ad = ($d.items | enumerate | where {|x| $x.item.s0 == -1 })
    if ($ad | is-empty) { return (rep $w) }
    let chosen = ($ad | where {|x| $i == $ctx.sel_day and $x.index == $ctx.sel } | get -o 0)
    let show = ($chosen | default ($ad | first))
    let more = if ($ad | length) > 1 { $"+(($ad | length) - 1)" } else { "" }
    (event-cell $show.item 0 ($w - ($more | str length)) ($chosen != null)) + ($more | paint {fg: $THEME.accent})
}

# Day column header: "Mon 07" (week) or the full date (day view).
def day-header [d: record, i: int, w: int, ctx: record]: nothing -> string {
    let label = if $ctx.view == "day" {
        ($d.date | format date "%A %d %B %Y") + $" · ($d.items | length) events"
    } else {
        $d.date | format date "%a %d"
    }
    let style = if $d.date == $ctx.today {
        {fg: $THEME.accent, bg: $THEME.today_bg, attr: (if $i == $ctx.sel_day { "bu" } else { "b" })}
    } else if $i == $ctx.sel_day {
        {fg: $THEME.text, attr: "bu"}
    } else {
        {fg: $THEME.dim}
    }
    $" ($label)" | fit $w | paint $style
}

# Time gutter: hour labels, or the current time on the now row.
def gutter-cell [slot: int, ctx: record]: nothing -> string {
    if $ctx.now_shown and $slot == $ctx.now_slot {
        date now | format date "%H:%M" | fit $TUI.gutter | paint {fg: $THEME.now, attr: "b"}
    } else if ($slot mod 2) == 0 {
        $"($slot // 2 | into string | fill -w 2 -a r -c '0'):00" | fit $TUI.gutter | paint {fg: $THEME.dim}
    } else {
        rep $TUI.gutter
    }
}

# Key hint "key desc" pair for the footer.
def hint [k: record]: nothing -> string {
    ($k.key | split row " " | first | paint {fg: $THEME.accent}) + " " + ($k.short | paint {fg: $THEME.dim}) + "  "
}

# Footer: search prompt, transient message, or key hints. "? help" and
# "q quit" stay pinned on the right; the others are shown while they fit.
def footer-line [s: record, cols: int]: nothing -> string {
    if $s.input != null { return ($"/($s.input)█" | fit $cols | paint {fg: $THEME.accent}) }
    if $s.msg != "" { return (" " + $s.msg | fit $cols | paint {fg: $THEME.title}) }
    let pinned = ($KEYS | where key in ["?" "q"])
    let right = ($pinned | each {|k| hint $k } | str join)
    mut out = ""
    for k in ($KEYS | where key not-in ["?" "q"]) {
        let next = ($out + (hint $k))
        if (($next | vlen) + ($right | vlen)) > $cols { break }
        $out = $next
    }
    ($out | pad ($cols - ($right | vlen))) + $right
}

# Use the bottom border for the legend without taking a row from the grid.
def calendar-border [calendars: list, cols: int, single: bool]: nothing -> string {
    let style = {fg: $THEME.border}
    if ($calendars | is-empty) {
        return (("╰" + (rep ($cols - 2) "─") + "╯") | paint $style)
    }
    let label = if $single { " Calendar: " } else { " Calendars: " }
    let count = ($calendars | length)
    let budget = ($cols - 6 - ($label | dwidth) - (3 * ($count - 1)))
    let fits = (($calendars | get name | each { dwidth } | math sum) <= $budget)
    mut remaining = $budget
    mut names = []
    for row in ($calendars | enumerate) {
        let name = if $fits { $row.item.name } else {
            $row.item.name | clip ($remaining // ($count - $row.index))
        }
        $remaining -= ($name | dwidth)
        $names = ($names | append ($name | paint {fg: ($CALENDAR_COLORS | get $row.item.color)}))
    }
    let legend = $label + ($names | str join " · ") + " "
    let tail = ($cols - 3 - ($legend | vlen))
    ("╰─" | paint $style) + $legend + ((rep $tail "─") + "╯" | paint $style)
}

# Message shown instead of the frame when the terminal is too small.
def too-small [cols: int, rows: int]: nothing -> string {
    let need = $"need at least ($TUI.min_cols)×($TUI.work_slots + $TUI.chrome), have ($cols)×($rows)"
    "\e[2J\e[1;1H" + ("Terminal too small" | paint {fg: $THEME.now, attr: "b"}) + "\r\n" + $need + "\r\n" + "resize the window, or press q"
}

# Visible grid rows for a terminal `rows` high: never more than the 48
# half-hour rows of a day (taller terminals leave blank space below).
def grid-rows [rows: int]: nothing -> int {
    [($rows - $TUI.chrome) $TUI.slots] | math min
}

# Full frame as one string of cursor-addressed lines (single print = no flicker).
def tui-render [s: record, cols: int, rows: int]: nothing -> string {
    let min_week_day = $s.min_week_day
    let max_week_day = $s.max_week_day
    let vis = (grid-rows $rows)
    if $cols < $TUI.min_cols or $vis < $TUI.work_slots { return (too-small $cols $rows) }
    let iw = ($cols - 2)
    let pane_w = if $s.view == "day" { $iw * $TUI.pane.ratio | math floor | clamp $TUI.pane.min $TUI.pane.max } else { 0 }
    let grid_w = if $pane_w > 0 { $iw - $pane_w - 1 } else { $iw }
    let di = (day-index $s)
    let shown = if $s.view == "day" { [$di] } else { ($min_week_day..$max_week_day | each {}) }
    let colw = (($grid_w - $TUI.gutter) // ($shown | length))
    let tail = ($grid_w - $TUI.gutter - $colw * ($shown | length))
    let now = (date now)
    let today = ($now | day-of)
    let ctx = {
        view: $s.view
        sel_day: $di
        sel: $s.sel
        scroll: $s.scroll
        today: $today
        now_slot: ($now | slot-of)
        now_minute: ($now | format date "%M" | into int)
        now_shown: ($shown | any {|i| ($s.data.days | get $i | get date) == $today })
    }
    let sep = ("│" | paint {fg: $THEME.grid})
    # Render one row across all shown day columns with `cell` (d, i, width).
    let across = {|cell| ($shown | each {|i| $sep + (do $cell ($s.data.days | get $i) $i ($colw - 1)) } | str join) + (rep $tail) }
    let body = (
        [((rep $TUI.gutter) + (do $across {|d i w| day-header $d $i $w $ctx }))]
        ++ [(("all-d" | fit $TUI.gutter | paint {fg: $THEME.dim}) + (do $across {|d i w| allday-cell $d $i $w $ctx }))]
        ++ (0..<$vis | each {|r|
            let slot = ($s.scroll + $r)
            (gutter-cell $slot $ctx) + (do $across {|d i w| grid-cell $d $i $slot $w $ctx })
        })
    )
    let body = if $pane_w == 0 { $body } else {
        let pane = (detail-lines (selected-item $s) ($pane_w - 2) | first ($vis + 2))
        let pane = ($pane ++ (0..<(($vis + 2) - ($pane | length)) | each { "" }))
        $body | zip $pane | each {|p| $p.0 + $sep + " " + ($p.1 | pad ($pane_w - 2)) + " " }
    }
    let ws = $s.data.start
    let range = if $s.view == "day" {
        $s.day | format date "%a %d %b %Y"
    } else {
        $"Week ($ws | format date '%V') · ($ws | day-of $min_week_day | format date '%d %b') – ($ws | day-of $max_week_day | format date '%d %b %Y')"
    }
    let active = (active-calendars $s)
    let badges = ([(if $s.all { "all" }) (if $s.filter != "" { $"/($s.filter)" })] | compact | str join " · ")
    let left = (["calcli" $range $badges] | where $it != "" | str join " · ")
    let calendars = ($s.cal.calendars | where {|c| $c.name in $active })
    let oldest = ($calendars | sort-by fetched_at | get -o 0.fetched_at)
    let synced = if $oldest == null { "never" } else { (date now) - $oldest | humanize }
    let right = $"($s.status.text) · synced ($synced) ago"
    let bc = {fg: $THEME.border}
    let side = ("│" | paint $bc)
    let lines = (
        [(frame-top $cols $left $right)]
        ++ ($body | each {|l| $side + $l + $side })
        ++ [(calendar-border $calendars $cols ($s.cal_idx >= 0)) (footer-line $s $cols)]
    )
    let screen = ($lines | enumerate | each {|it| $"\e[($it.index + 1);1H($it.item)(ansi reset)" } | str join)
    let overlay = match $s.popup {
        "detail" => (popup "Event" (detail-lines (selected-item $s) ((popup-width $cols) - 4)) $cols $rows)
        "help" => (popup "Keys" ($KEYS | each {|k| ($k.key | fit 10 | paint {fg: $THEME.accent}) + $k.long }) $cols $rows)
        _ => ""
    }
    $screen + $overlay
}

# ----------------------------------------------------------------------------
# TUI: state & input
# ----------------------------------------------------------------------------

# Active calendar filter represented by the TUI cycling index.
def active-calendars [s: record]: nothing -> list<string> {
    if $s.cal_idx < 0 { $s.cals } else {
        let name = ($s.cals | get $s.cal_idx)
        [$name]
    }
}

# Follow resumes only after actual idle time outside an input or popup.
def idle-follow-ready [s: record, now: datetime]: nothing -> bool {
    (not $s.follow_now) and (($now - $s.last_key) >= $IDLE_FOLLOW) and ($s.popup == null) and ($s.input == null)
}

# Select the in-progress event, otherwise the next timed event, or the last
# event of the day when nothing remains.
def follow-index [items: list, now: datetime]: nothing -> int {
    let current = ($items | enumerate | where {|x| not $x.item.allday and $x.item.start <= $now and $x.item.end > $now } | get -o 0.index)
    if $current != null { return $current }
    let next = ($items | enumerate | where {|x| not $x.item.allday and $x.item.start > $now } | get -o 0.index)
    if $next != null { return $next }
    if ($items | is-empty) { 0 } else { ($items | length) - 1 }
}

# Scroll only enough to keep the now-line visible; selected events may span
# much longer than the viewport and must not pull the view away from now.
def follow-scroll [scroll: int, now_slot: int, visible: int]: nothing -> int {
    let max_scroll = ([($TUI.slots - $visible) 0] | math max)
    let target = if $now_slot < $scroll {
        $now_slot
    } else if $now_slot >= ($scroll + $visible) {
        $now_slot - $visible + 1
    } else {
        $scroll
    }
    $target | clamp 0 $max_scroll
}

# Keep derived state current before each frame and advance follow-now selection.
def tui-sync [vis: int]: record -> record {
    mut s = $in
    let now = (date now)
    let today = ($now | day-of)
    if (idle-follow-ready $s $now) {
        $s.follow_now = true
    }
    let following = $s.follow_now and $s.popup == null and $s.input == null
    if $following { $s.day = $today }
    let active = (active-calendars $s)
    let ws = ($s.day | week-of)
    let stamp = (calendars-stamp $s.cal $active)
    let key = $"($ws | into int)|($s.all)|($s.filter)|($active | str join ',')|($stamp)"
    if $s.data == null or $s.data.key != $key {
        $s.data = (week-layout $s.cal $ws $s.all $s.filter $active | insert key $key)
    }
    let minute = (date now | format date "%Y%m%d%H%M")
    if $s.status.key != $minute {
        $s.status = {key: $minute, text: (status-line (events-in $s.cal $now ($now | day-of 1) --all=$s.all --calendars=$active) $now)}
    }
    let items = ($s.data.days | get (day-index $s) | get items)
    if $following {
        $s.sel = (follow-index $items $now)
        $s.pick = null
    } else if $s.pick != null {
        $s.sel = (pick-index $items $s.pick)
        $s.pick = null
    }
    $s.sel = ($s.sel | clamp 0 ([(($items | length) - 1) 0] | math max))
    let max_scroll = ([($TUI.slots - $vis) 0] | math max)
    if $following {
        let now_slot = ($now | slot-of)
        $s.scroll = (follow-scroll $s.scroll $now_slot $vis)
    }
    $s.scroll = ($s.scroll | clamp 0 $max_scroll)
    $s
}

# Move the selection, skipping hidden dates on single-day steps in week view.
def move-day [s: record, n: int]: nothing -> record {
    let it = (selected-item $s)
    let slot = if $it == null { $s.scroll } else { $it.s0 }
    let candidate = ($s.day | day-of $n)
    let d = (($candidate | weekday) - 1)
    let lo = $s.min_week_day
    let hi = $s.max_week_day
    let day = if $s.view != "week" or $n not-in [-1 1] or ($d >= $lo and $d <= $hi) {
        $candidate
    } else if $n > 0 {
        $candidate | day-of (if $d < $lo { $lo - $d } else { 7 + $lo - $d })
    } else {
        $candidate | day-of (if $d > $hi { $hi - $d } else { $hi - $d - 7 })
    }
    $s | merge {
        day: $day
        pick: (if $it == null { {slot: $slot} } else { {slot: $slot, uid: $it.uid, calendar: $it.calendar, start: $it.start} })
        follow_now: false
    }
}

# Jump to the next (dir 1) / previous (dir -1) event matching the filter in
# the search window, across weeks. Matches are cached per filter.
def jump-match [s: record, dir: int]: nothing -> record {
    let active = (active-calendars $s)
    let stamp = (calendars-stamp $s.cal $active)
    let key = $"($s.all)|($s.filter)|($active | str join ',')|($stamp)"
    let s = if ($s.matches?.key? | default "") == $key { $s } else {
        let today = (date now | day-of)
        let list = (events-in $s.cal ($today - $SEARCH_WINDOW.past) ($today + $SEARCH_WINDOW.future) --all=$s.all --match=$s.filter --calendars=$active)
        $s | upsert matches {key: $key, list: $list}
    }
    let list = $s.matches.list
    if ($list | is-empty) { return ($s | upsert msg "no matching events in -30d … +180d") }
    let cur = (selected-item $s)
    # Position of the selected event in the match list (by identity, so
    # simultaneous matches are visited one by one), else by time.
    let pos = if $cur == null { null } else {
        $list | enumerate | where {|x| $x.item.uid == $cur.uid and $x.item.start == $cur.start and $x.item.calendar == $cur.calendar } | get -o 0.index
    }
    let i = if $pos != null {
        $pos + $dir
    } else {
        let ref = if $cur == null { $s.day } else { $cur.start }
        let idx = ($list | enumerate | where {|x| if $dir > 0 { $x.item.start >= $ref } else { $x.item.start < $ref } } | get index)
        if ($idx | is-empty) { -1 } else if $dir > 0 { $idx | first } else { $idx | last }
    }
    if $i < 0 or $i >= ($list | length) { return ($s | upsert msg "no more matches") }
    let t = ($list | get $i)
    $s | merge {
        day: ($t.start | day-of)
        pick: {slot: 0, uid: $t.uid, calendar: $t.calendar, start: $t.start}
        follow_now: false
        msg: $"match ($i + 1)/($list | length): ($t.title)"
    }
}

# Re-fetch active calendars; failures retain their last good data.
def tui-refresh [s: record]: nothing -> record {
    let active = (active-calendars $s)
    let refreshed = (refresh-calendars $s.cal $active)
    if $refreshed.successes > 0 { save-cache $refreshed.cache }
    let failures = ($refreshed.results | where not ok)
    let message = if ($failures | is-empty) {
        $"fetched ($refreshed.successes) calendars : ($s | get cal.calendars | get name | str join ',')"
    } else {
        ($failures | each {|r| $"($r.calendar): ($r.error)" } | str join "; ")
    }
    $s | merge {cal: $refreshed.cache, data: null, matches: null, status: {key: "", text: ""}, msg: $message}
}

# Copy the selected event details to the clipboard via OSC 52.
def tui-yank [s: record]: nothing -> record {
    let it = (selected-item $s)
    if $it == null { return ($s | upsert msg "nothing selected") }
    let text = (detail-lines $it 72 | each { ansi strip } | str join "\n")
    print -n $"\e]52;c;($text | encode base64)\a"
    $s | upsert msg "event details copied to the clipboard"
}

# Keys while typing a "/" filter.
def input-key [s: record, ev: record]: nothing -> record {
    match $ev.code {
        "esc" => ($s | upsert input null)
        "enter" => ($s | merge {filter: ($s.input | str trim), input: null, pick: {slot: $s.scroll}})
        "backspace" => ($s | upsert input ($s.input | str substring -g 0..<(([(($s.input | str length -g) - 1) 0] | math max))))
        _ => {
            if $ev.key_type == "char" and ("keymodifiers(control)" not-in $ev.modifiers) {
                $s | upsert input ($s.input + (if $ev.code == "space" { " " } else { $ev.code }))
            } else { $s }
        }
    }
}

# Normal-mode keys (vim style). Returns the new state.
def tui-key [s: record, ev: record, vis: int]: nothing -> record {
    let s = ($s | merge {msg: "", last_key: (date now)})
    let code = $ev.code
    let ctrl = ("keymodifiers(control)" in $ev.modifiers)
    let items = ($s.data.days | get (day-index $s) | get items | length)
    if $ctrl and $code == "c" { return ($s | upsert quit true) }
    if $s.input != null { return (input-key $s $ev) }
    if $code == "y" { return (tui-yank $s) }
    if $s.popup != null {
        return (if $code in ["esc" "enter" "q" "?"] { $s | upsert popup null } else { $s })
    }
    if $ctrl {
        return (match $code {
            "d" => ($s | merge {scroll: ($s.scroll + $vis // 2), follow_now: false})
            "u" => ($s | merge {scroll: ($s.scroll - $vis // 2), follow_now: false})
            _ => $s
        })
    }
    match $code {
        "q" => ($s | upsert quit true)
        "h" | "left" => (move-day $s -1)
        "l" | "right" => (move-day $s 1)
        "H" => (move-day $s -7)
        "L" => (move-day $s 7)
        "j" | "down" => ($s | merge {sel: ([($s.sel + 1) ([($items - 1) 0] | math max)] | math min), follow_now: false})
        "k" | "up" => ($s | merge {sel: ([($s.sel - 1) 0] | math max), follow_now: false})
        "J" | "pagedown" => ($s | merge {scroll: ($s.scroll + 2), follow_now: false})
        "K" | "pageup" => ($s | merge {scroll: ($s.scroll - 2), follow_now: false})
        "t" => ($s | merge {day: (date now | day-of), pick: {slot: (date now | slot-of)}, follow_now: true})
        "d" => ($s | merge {view: "day"})
        "w" => ($s | merge {view: "week"})
        "c" => (tui-cycle-calendar $s)
        "enter" => (if $items > 0 { $s | merge {popup: "detail", follow_now: false} } else { $s })
        "?" => ($s | merge {popup: "help", follow_now: false})
        "/" => ($s | upsert input $s.filter)
        "n" => (jump-match $s 1)
        "N" => (jump-match $s -1)
        "esc" => (if $s.filter != "" { $s | merge {filter: "", msg: "filter cleared"} } else { $s })
        "a" => ($s | merge {all: (not $s.all), status: {key: "", text: ""}, msg: (if $s.all { "hiding cancelled / declined / free" } else { "showing all events" })})
        "r" => (tui-refresh $s)
        _ => $s
    }
}

# Cycle the TUI scope through all calendars, each one, and back to all.
def tui-cycle-calendar [s: record]: nothing -> record {
    let next = if $s.cal_idx < 0 {
        0
    } else if ($s.cal_idx + 1) >= ($s.cals | length) {
        -1
    } else {
        $s.cal_idx + 1
    }
    $s | merge {cal_idx: $next, data: null, matches: null, status: {key: "", text: ""}}
}

# Initial TUI state.
def tui-init [cal: record, calendars: list<string>, day: datetime, all: bool, view: string, week_start: int, week_end: int, follow_now: bool]: nothing -> record {
    let now = (date now)
    let slot = if $day == ($now | day-of) { $now | slot-of } else { $TUI.work_start }
    {
        cal: $cal
        cals: $calendars
        cal_idx: -1
        view: $view
        day: $day
        min_week_day: $week_start
        max_week_day: $week_end
        all: $all
        filter: ""
        input: null       # string while typing a filter
        popup: null       # "detail" | "help"
        sel: 0
        pick: {slot: $slot}
        follow_now: $follow_now
        last_key: $now
        scroll: $TUI.work_start
        data: null
        matches: null
        status: {key: "", text: ""}
        msg: ""
        quit: false
    }
}

# Main loop: sync → render → wait for a key (or the refresh timeout).
def tui-loop [state: record]: nothing -> nothing {
    mut s = $state
    loop {
        let size = (term size)
        let vis = (grid-rows $size.rows)
        $s = ($s | tui-sync $vis)
        print -n (tui-render $s $size.columns $size.rows)
        let elapsed = ((date now) - $s.last_key)
        let idle_left = ($IDLE_FOLLOW - $elapsed)
        let timeout = if $s.follow_now or $s.popup != null or $s.input != null or $idle_left >= $TUI.refresh {
            $TUI.refresh
        } else if $idle_left <= 0sec {
            1sec
        } else {
            $idle_left
        }
        let ev = (try { input listen --types [key resize] --timeout $timeout } catch { null })
        if $ev != null and $ev.type == "key" { $s = (tui-key $s $ev $vis) }
        if $ev != null and $ev.type == "resize" { print -n "\e[2J" }
        if $s.quit { break }
    }
}

# Switch to the alternate screen and hide the cursor (as in color.nu).
def enter-alt []: nothing -> nothing {
    print -n "\e[?1049h\e[?25l"
}

# Restore the normal screen and the cursor.
def leave-alt []: nothing -> nothing {
    print -n "\e[2J\e[?1049l\e[?25h"
}

# Interactive calendar: week grid or day grid + detail pane.
#
# Shows 07:00–19:00 in 30-minute rows (scroll for the rest), a red
# now-line, side-by-side overlaps, and a header with the current/next event.
# Needs at least 80×29 (24 grid rows + chrome). Press ? for all keys.
#
# Examples:
#   calcli tui
#   calcli tui tomorrow --day
export def "tui" [
    when?: string   # day to open (default: today)
    --calendar (-c): string@get-calendar-names
    --all (-a)       # start with cancelled / declined / free events shown
    --day (-d)       # start in day view instead of week view
    --full-week (-w) # by default it wont show weekends, the full-week adds weekends to the week
]: nothing -> nothing {
    let cal = (load-cache)
    let calendars = (resolve-calendars $cal ($calendar | default ""))
    let week_start = 0
    let week_end = if $full_week { 6 } else { 4 }
    let state = (tui-init $cal $calendars (resolve-day $when) $all (if $day { "day" } else { "week" }) $week_start $week_end ($when == null))
    enter-alt
    try {
        tui-loop $state
        leave-alt
    } catch {|err|
        leave-alt
#error make {msg: $"tui failed: ($err.msg)."}
        error make $err
    }
}

