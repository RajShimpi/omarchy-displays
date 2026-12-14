# Displays

Arrange and configure monitors from the Omarchy bar: which side each screen
sits on, resolution, refresh rate, scale, rotation and mirroring, with
apply-and-revert and a saved layout for each set of screens.

Plugin id: `rajshimpi.displays`

## What it does

- **Bar:** a monitor icon that opens the panel.
- **Arrange:** drag the screens, or place the selected one left, right, above
  or below. The edge where two screens touch is where the pointer crosses.
- **Per screen:** on/off, resolution, refresh rate, scale (100 % to 200 %),
  rotation, mirroring, and **Move cursor here**.
- With a built-in and an external screen: **Join**, **Mirror**, **External
  only** and **Built-in only**.
- **Apply** changes the live layout. It reverts after 15 s unless you click
  **Keep changes**. Keep changes becomes available once the new layout has
  been read back from Hyprland (usually under a second). If Hyprland refuses
  the layout, the panel says so and goes back to the previous one.
- Keep changes saves the layout that was read back, for the screens that were
  connected at Apply. If a screen is plugged in or out before you decide,
  nothing is saved and the earlier layout is not put back onto the new set of
  screens; the panel says so (see **Previews and hotplug**).
- **Saved layouts:** Keep changes (or **Save this setup**) remembers the layout
  for exactly the screens that are connected. While **Auto-apply saved
  layouts** is on (the default), plugging a screen in or out applies the layout
  saved for that set, with a notification. There is no revert countdown for an
  auto-applied layout, and nothing is applied until you have saved one.
  Nothing is auto-applied while a panel waits for Keep changes or Revert; it
  happens right after. **Forget this setup** deletes it.
- **Save to monitors.lua** (off until you switch it on): Keep changes also
  writes the layout into `~/.config/hypr/monitors.lua`, so it survives a
  restart.

The status line in the panel reports a save only after it has been written,
and the reason when it could not be.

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
- Omarchy's own display panel remembers its choices for each monitor and
  applies them after `monitors.lua`. For a monitor you have also set there,
  that choice wins at startup unless `omarchy_monitor_panel_settings = false`
  is set in `monitors.lua` (the comments in that file explain it).
- Without **Save to monitors.lua**, a saved layout is applied when a screen is
  plugged in or out, not when the session starts.
- **No symlinks.** The plugin does not read or write through a symlink. If
  `~/.config/hypr/monitors.lua` is a symlink (a dotfiles setup), or
  `~/.config/hypr` is, **Save to monitors.lua** writes nothing and the panel
  says why; put the layout into your dotfiles copy yourself. If
  `~/.config/omarchy/display-profiles.json` or `~/.config/omarchy` is a
  symlink, layouts cannot be saved or auto-applied, and the panel says so.
  Arranging screens and **Apply** work either way. A symlinked `monitors.lua`
  or `display-profiles.json` is never replaced by a regular file. The plugin's
  own backup copies are replaced by name: a link in their place is replaced,
  not followed.
- One preview at a time. While one panel waits for Keep changes or Revert,
  **Apply** in the panel of another bar is refused with a message. If the
  shell is killed while a panel waits, that stays so for up to 60 s, and
  auto-apply waits as long.
- For each plug or unplug the service waits for a pending preview at most 40
  times, 2 s apart. If a preview is still pending after that (Apply clicked
  again and again), no layout is auto-applied for that plug.
- Apply, Keep changes and Revert check the screens right before they act. A
  screen pulled out in the instant between that check and the command to
  Hyprland is not noticed until the next check.
- Only this plugin's panels and service wait for each other. A layout changed
  by anything else during a preview (`hyprctl` in a terminal, Omarchy's own
  display panel, a config reload) is not held back: Keep changes then saves
  nothing, and Revert still puts the earlier layout back if the screens are
  the same.
- At most 16 screens, 256 modes for a screen, 64 saved layouts, and 256 KiB
  for `monitors.lua` or `display-profiles.json`. Beyond that the plugin
  refuses, with a message, instead of working on part of the data.

## Install

```bash
omarchy plugin add https://github.com/RajShimpi/omarchy-displays --enable
```

This puts the monitor icon in the right section of the bar and starts the
auto-apply service. Moving the icon is optional, for example
`omarchy bar move rajshimpi.displays --section left`.

## Remove

```bash
# 1. Take the plugin's block out of monitors.lua. Does nothing if there is none.
~/.config/omarchy/plugins/rajshimpi.displays/scripts/displays-store remove
# 2. Remove the plugin.
omarchy plugin remove rajshimpi.displays
# 3. Remove what it saved, backups included.
rm -f ~/.config/omarchy/display-profiles.json \
  ~/.config/hypr/monitors.lua.bak.displays ~/.config/hypr/monitors.lua.orig.displays \
  ~/.config/hypr/.rajshimpi.displays-* ~/.config/omarchy/.rajshimpi.displays-* \
  "$XDG_RUNTIME_DIR/rajshimpi.displays.lock" "$XDG_RUNTIME_DIR/rajshimpi.displays.preview" \
  "$XDG_RUNTIME_DIR"/.rajshimpi.displays-*
```

Step 1 removes only the lines from `-- >>> rajshimpi.displays` to
`-- <<< rajshimpi.displays` and the empty line the plugin put in front of them,
the same careful way the block was written (see Files). It first copies
`monitors.lua` to `monitors.lua.bak.displays`, so look at `monitors.lua` before
step 3 deletes that copy. If the two marker lines are not both there, in that
order, or `monitors.lua` is a symlink, it changes nothing and says so. In that
case, or if the plugin is already gone, delete those lines in an editor
instead.

## Settings

There is no settings file to edit. The two switches in the panel are stored,
with the saved layouts, in `~/.config/omarchy/display-profiles.json`
(`autoApply` and `writeConfig`).

If `monitors.lua` already contains this plugin's block and no choice is
stored (for example after `display-profiles.json` was deleted), **Save to
monitors.lua** starts switched on.

Versions before 1.1.2 had another plugin id and marked their block in
`monitors.lua` with that id. This version does not recognise such a block: it
does not replace it, and `displays-store remove` does not take it out. If you
used one of those versions with Save to monitors.lua on, delete the old block
in an editor, from its `-- >>>` line to its `-- <<<` line.

## Files

| File | Use |
| --- | --- |
| `~/.config/omarchy/display-profiles.json` | Read and written: saved layouts (monitor names, descriptions, which can include serial numbers, and geometry) and the two switches. Mode 0600. |
| `~/.config/hypr/monitors.lua` | Read to see whether the plugin's block is there. Written **only** with "Save to monitors.lua" on, when you click Keep changes, and by `displays-store remove`. Created with mode 0600 if it did not exist; otherwise its mode is kept. |
| `~/.config/hypr/monitors.lua.bak.displays` | `monitors.lua` as it was before the last change by the plugin. Mode 0600. |
| `~/.config/hypr/monitors.lua.orig.displays` | `monitors.lua` as it was before the block was first added. Mode 0600, never overwritten. |
| `$XDG_RUNTIME_DIR/rajshimpi.displays.lock` | Empty lock file, so only one run replaces files at a time. Mode 0600, only ever opened read-only, gone after logout. |
| `$XDG_RUNTIME_DIR/rajshimpi.displays.preview` | The marker (see **Previews and hotplug**): a random id of the panel or the service that holds it and the time it ends. No monitor data. Mode 0600, gone after logout. |
| `.rajshimpi.displays-…` beside the files above | The new version of a file until it is renamed into place. Left behind only by an interrupted run; a later run removes it once it is a minute old. |

Only the lines between `-- >>> rajshimpi.displays` and
`-- <<< rajshimpi.displays` are replaced. Everything else and the file's
permissions are kept. The block names external screens by description
(`desc:…`) and the built-in screen by connector.

The panel and the service open none of these files themselves. Reading and
writing are both done by the helper script, `scripts/displays-store`, which
works only on regular files of yours, in real folders of yours (see **No
symlinks** above), and never on more than 256 KiB.

How `monitors.lua` is written:

1. Every line of the new block has to be exactly one `hl.monitor({ ... })`
   rule in the form the plugin writes; anything else is refused.
2. The helper reads `monitors.lua` itself, at that moment. A file that is a
   symlink, is in a symlinked folder, is not a regular file of yours, is
   larger than 256 KiB, or has damaged markers is left alone, with a message
   in the panel.
3. The complete new file and the backup copies are written beside it, each
   under a random name that did not exist, and synced to disk.
4. Only now the helper takes the lock, or gives up after 3 s and removes what
   it wrote in step 3.
5. `monitors.lua` is read once more. If it changed in the meantime, steps 2
   and 3 are done again on top of the change, this once under the lock. If it
   then changes yet again, nothing is replaced and the panel asks you to try
   again.
6. The backups and then the new file are renamed into place, each in one
   step, so there is never a half-written `monitors.lua`.
7. The lock is released and the folder is synced.

The lock is held only for steps 5 and 6. Its file is never opened for
writing, no other process is started while it is held, and the descriptor is
not passed on to any process. A run of the helper is ended after 8 s whatever
it is doing and whoever started it, which also releases the lock. An
interrupted run leaves `monitors.lua` whole: as it was, or already replaced.

`display-profiles.json` is written the same way (steps 2 to 7, without backup
copies). Each change from the panel is laid over the file as it is on disk at
that moment, so two bars, or an edit of your own, do not undo each other. A
file that is not valid is never overwritten. A panel reads the file when it
is opened, after each of its own saves, when the screens change, at Apply
and before Keep changes or Revert; it does not watch the file.

Files written by earlier versions are made private (0600) when the shell
starts, when a screen is plugged in or out, and on every save.

### Previews and hotplug

A preview is the layout on screen between **Apply** and Keep changes or
Revert. Plugging a screen in or out during that time must neither change what
gets saved nor let two layouts be sent to Hyprland at once.

- At Apply the panel notes the layout you asked for and the layout it was
  edited against, and takes the marker (below). Only with the marker held
  does it read the screens again. From that reading, and from nothing read
  earlier, come the screens the preview is bound to and the layout Revert
  goes back to.
- If that reading shows another set of screens, or another layout than the
  one you edited (the service or something else changed it just before),
  nothing is sent to Hyprland: the marker is given back, the panel shows what
  was just read and says "The screens changed just before Apply, so nothing
  was applied. Check the layout and apply again." If the reading cannot be
  made, nothing is sent either, the marker is given back and your edits stay.
  Apply clicked again during a preview is checked the same way; a reading
  that cannot be made then leaves the preview on screen as it is.
- Once the applied layout has settled the panel notes the layout Hyprland
  reports. Keep changes saves that noted layout, for the screens noted at
  Apply, and nothing else.
- Keep changes and Revert (the button, or the countdown running out) read the
  screens again first. If the set of screens is no longer the one noted at
  Apply, the preview is over: nothing is saved, the earlier layout is **not**
  sent to the new set of screens, and the panel says "The screens changed
  while you were deciding". The same happens as soon as the panel hears of a
  plug or unplug, without a click.
- If the screens are the same but the layout is no longer the one noted, Keep
  changes saves nothing and says so.
- If the screens cannot be read, Keep changes saves nothing. Revert tries
  again a second later, until 40 s after Apply; then it gives up with a
  message and the previewed layout stays, unsaved.
- From Apply until Keep changes or Revert is done, the panel holds the marker
  `$XDG_RUNTIME_DIR/rajshimpi.displays.preview`. It is taken with
  `displays-store preview` before the screens are read for the preview and
  before anything is sent, and given back with
  `displays-store preview-end`. The helper hands it to one holder at a time
  and writes it the same way as the other files (steps 3 to 7 above, decided
  on the file as it is under the lock).
- The service takes the same marker before it applies a saved layout and
  gives it back when its `hyprctl eval` has ended. While a panel holds the
  marker the service is refused, sends nothing and looks again 2 s later. A
  panel that clicks Apply while the service holds it is refused with a
  message. If the marker cannot be taken for any other reason, nothing is
  sent to Hyprland either.
- A panel's marker counts for 60 s from Apply at most, the service's for 20 s,
  so one that is never given back (the shell was killed) holds nobody up for
  longer. A marker that claims more time than that is not believed. Neither
  sends anything late: a panel starts no `hyprctl eval` later than 48 s after
  it asked for the marker (40 s, and up to 8 s more if its previous one is
  still running), the service none later than 10 s after, and a
  `hyprctl eval` ends within 8 s.

## Commands it runs and dependencies

No sudo or pkexec is required.

- `scripts/displays-store`, a Python 3 script (standard library only). It
  does all file reads and writes and receives its data on standard input,
  never in arguments.
- `timeout` from coreutils, in front of every command below, always with
  `--kill-after`: a command that does not stop when asked is killed.
- `hyprctl monitors all -j` to read the screens. The helper runs it, for at
  most 4 s, and takes at most 256 KiB.
- `hyprctl eval` with `hl.monitor({...})` rules to apply a layout (needs an
  Omarchy version whose Hyprland configuration is Lua). The rules name
  connectors such as `HDMI-A-1`, never the monitor description. Names are
  written as escaped Lua strings and everything else as checked numbers.
- `hyprctl dispatch` to move the pointer
- `omarchy-notification-send` after an auto-applied layout that Hyprland
  accepted, with a fixed text

Each of these ends on its own: the helper after 8 s, `hyprctl eval` after
6 s, `hyprctl dispatch` and `omarchy-notification-send` after 5 s. None of
that depends on the panel being there; should a helper run or a
`hyprctl eval` still be around after 10 s, the panel or the service stops it
as well. `hyprctl dispatch` and `omarchy-notification-send` are started and
not waited for. What a command prints is kept only up to a fixed size
(256 KiB from the helper, 4 KiB from `hyprctl eval`). The plugin starts
nothing else and stops no process it did not start.

Nothing is sent over the network.

## License

MIT. See [LICENSE](LICENSE).
