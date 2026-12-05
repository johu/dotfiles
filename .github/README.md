# dotfiles

Gentoo + [Hyprland](https://hypr.land) desktop with a hand-written
[Quickshell](https://quickshell.org) bar, dashboard and launcher. Themed
with tokyonight, managed with [dotbare](https://github.com/kazhala/dotbare).

![overview](screenshots/overview.jpg)

## Quickshell shell

Everything lives in [`.config/quickshell`](../.config/quickshell): the
bar, notifications, tray, OSD, clipboard picker, screen capture and
recording, and the pieces below.

### Dashboard

Quick-settings toggles, media controls, volume and brightness, plus
expandable weather, sound, system and AI-usage cards.

![dashboard](screenshots/dashboard.jpg)

### Launcher

App and file search, with full-screen views for system, Gentoo, clock,
calendar, media, network, Bluetooth, keybinds and more.

| System | Gentoo |
| --- | --- |
| ![system](screenshots/system.jpg) | ![gentoo](screenshots/gentoo.jpg) |

![clock](screenshots/clock.jpg)

## What is in here

| Path | Contents |
| --- | --- |
| `.config/hypr` | Hyprland (Lua config), hypridle, hyprlock, hyprpaper |
| `.config/quickshell` | Bar, dashboard, launcher |
| `.config/systemd/user` | Shell, clipboard and portage sync services |
| `.config/{ghostty,alacritty,kitty,foot}` | Terminals |
| `.config/{zsh,tmux,yazi,btop,bat,git}` | Shell and CLI tooling |

Neovim lives in its own repository:
[johu/nvim](https://github.com/johu/nvim).

## Install

The repo is a bare repository whose work tree is `$HOME`, so tracked
files land directly in place. With dotbare:

```sh
dotbare finit -u git@github.com:johu/dotfiles.git
```

Files that clash with existing ones are backed up automatically by
dotbare (`$DOTBARE_BACKUP`).

## Secrets

Anything private (for example the calendar ICS URL in
`~/.config/quickshell/secrets.json`) is gitignored and never committed.
