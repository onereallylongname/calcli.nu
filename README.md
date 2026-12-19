```

 ██████╗ █████╗ ██╗      ██████╗██╗     ██╗
██╔════╝██╔══██╗██║     ██╔════╝██║     ██║
██║     ███████║██║     ██║     ██║     ██║
██║     ██╔══██║██║     ██║     ██║     ██║
╚██████╗██║  ██║███████╗╚██████╗███████╗██║
 ╚═════╝╚═╝  ╚═╝╚══════╝ ╚═════╝╚══════╝╚═╝
                                           
```

# calcli

A terminal application written in Nushell with interactive TUI and multi-calendar ICS support.
View up to 6 calendars at a time, refresh them at a click of a button.

![snapshoot_main](./docs/images/Screenshot_2026-12-18_23-55-12.png)

```
The proof that Nushell is not just scripting
It is also fun
```

## Requirements

nushell v0.117.x

> cargo install nu

# Install

Copy the script to a stable directory, for example `~/.config/nushell/calcli.nu`, then call `use`.

> nu
> cp calcli.nu ~/.config/nushell/calcli.nu
> use ~/.config/nushell/calcli.nu

# Usage

calcli can be used to get the next appointment(s) or to display the calendar.

Personally usually have it open on a side monitor to keep me on top of work meetings. It looks _pertty_ :)

## Fetch/Update a calendar
To start using calcli you need a calendar ics file or a url to download one from, then fetch it.

> calcli fetch -c holidays_pt --url https://www.officeholidays.com/ics-clean/portugal 
> calcli fetch -c unicorn_rock -f examples/unicorn_rock_foundary.ics 

## Help is your friend

> help calcli

> calcli [cmd] --help

## Check the next

Get the next thing on your calendars as a nushell table

> calcli next

Or make it preeeetty

> calcli next --pretty

Get the next thing on the next day on a specific calendar

> calcli next +1 -c moon

## List calendars

> calcli calendars

## Remove a calendar

> calcli remove [calendar name]

## TUI

> calcli tui

### TUI keybinds

On the tui use `?` to get help.

### View the current day 

Use `d` to focus on the current day

![day_details](./docs/images/Screenshot_2026-12-19_00-28-30.png)

### View a week

Use `w` to focus on a week

![week details](./docs/images/Screenshot_2026-12-19_00-27-54.png)

# Contributing

PRs are welcome!

But:

- Make them small
- Keep AI to a minimum
- Keep in mind this is a visualizer not a full calendar manager

## TODO

Tasks can be managed using the [todone](https://github.com/onereallylongname/todone) tool and the ./todo.yml file.

## Testing

> ./calcli_test.nu

## Disclosure

AI inside. A big portion of this script was generated, it is however maintained manually, the old fashion way.

