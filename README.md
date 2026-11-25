# Displays

Arrange and configure monitors from the Omarchy bar: which side each screen
sits on, resolution, refresh rate, scale, rotation and mirroring, with
apply-and-revert and a saved layout for each set of screens.

Plugin id: `techspawn.displays`

## What it does

- **Bar:** a monitor icon that opens the panel.
- **Arrange:** drag the screens, or place the selected one left, right, above
  or below. The edge where two screens touch is where the pointer crosses.
- **Per screen:** on/off, resolution, refresh rate, scale (100 % to 200 %),
  rotation, mirroring, and **Move cursor here**.
- With a built-in and an external screen: **Join**, **Mirror**, **External
  only** and **Built-in only**.
- **Apply** changes the live layout. It reverts after 15 s unless you click
  **Keep changes**.
- **Saved layouts:** Keep changes (or **Save this setup**) remembers the layout
  for exactly the screens that are connected. While **Auto-apply saved
  layouts** is on (the default), plugging a screen in or out applies the layout
  saved for that set, with a notification. There is no revert countdown for an
  auto-applied layout, and nothing is applied until you have saved one.
  **Forget this setup** deletes it.
- **Save to monitors.lua** (off until you switch it on): Keep changes also
  writes the layout into `~/.config/hypr/monitors.lua`, so it survives a
  restart.

In the panel, `Enter` applies, `Esc` closes and `Tab` moves to the next bar
panel.

### Limits

- The 15 s countdown runs inside the panel on the screen where you opened it.
  If you turn off **that** screen (for example **External only** from the
  laptop's bar), the countdown may go away with it. Nothing has been written to
  disk at that point, so `hyprctl reload` or logging in again brings back the
  configured layout.
- Two identical screens that report the same description cannot be told apart
  in a saved layout.

## Install

```bash
omarchy plugin add https://github.com/RajShimpi/omarchy-displays
omarchy bar put techspawn.displays
```

You can also use **Install plugin** in the Omarchy menu with the repository URL.

## Remove

```bash
omarchy plugin remove techspawn.displays
```

To also remove what it saved:

```bash
rm -f ~/.config/omarchy/display-profiles.json
# only if you switched on "Save to monitors.lua":
sed -i --follow-symlinks '/^-- >>> techspawn\.displays/,/^-- <<< techspawn\.displays/d' ~/.config/hypr/monitors.lua
rm -f ~/.config/hypr/monitors.lua.bak.displays ~/.config/hypr/monitors.lua.orig.displays
```

## Settings

There is no settings file to edit. The two switches in the panel are stored,
with the saved layouts, in `~/.config/omarchy/display-profiles.json`
(`autoApply` and `writeConfig`).

If `monitors.lua` already contains this plugin's block (from version 1.0.0),
**Save to monitors.lua** starts switched on.

## Files

| File | Use |
| --- | --- |
| `~/.config/omarchy/display-profiles.json` | Read and written: saved layouts (monitor names, descriptions, which can include serial numbers, and geometry) and the two switches. Mode 0600. |
| `~/.config/hypr/monitors.lua` | Read to see whether the plugin's block is there. Written **only** with "Save to monitors.lua" on, when you click Keep changes. |
| `~/.config/hypr/monitors.lua.bak.displays` | `monitors.lua` as it was before the last change by the plugin. Mode 0600. |
| `~/.config/hypr/monitors.lua.orig.displays` | `monitors.lua` as it was before the block was first added. Mode 0600, never overwritten. |

Only the lines between `-- >>> techspawn.displays` and
`-- <<< techspawn.displays` are replaced. Everything else, the file's
permissions and a symlink to a dotfiles folder are kept. If the markers are
damaged, nothing is written. The block names external screens by description
(`desc:…`) and the built-in screen by connector.

Files written by earlier versions are made private (0600) every time the
helper script runs: when the shell starts, when a screen is plugged in or out,
and on every save.

## Commands it runs and dependencies

No root and no `sudo` or `pkexec`.

- `hyprctl monitors all -j` to read the screens
- `hyprctl eval` with `hl.monitor({...})` rules to apply a layout (needs an
  Omarchy version whose Hyprland configuration is Lua)
- `hyprctl dispatch` to move the pointer
- `omarchy-notification-send` after an auto-applied layout
- `scripts/displays-store`, a Python 3 script (standard library only) that
  does all file writes and receives the data on standard input

Nothing is sent over the network.

## License

MIT. See [LICENSE](LICENSE).
