# Sandfall

A falling-sand screen saver for macOS. Pourers drift across the top and drop
coloured sand, water, lava and seeds onto a few stone ledges. Water soaks the
sand, lava hardens into dark stone when it meets water (and the steam comes back
down as rain), seeds sprout into vines with flowers, and lava sets plants on
fire. When the world is about 40% full, or after six minutes, holes open in the
floor and everything drains out like an hourglass before a new world begins.

![Sandfall: coloured sand, water and plants on stone ledges](docs/preview.png)

## Install

You need macOS 14 or later. It works on Apple silicon and Intel Macs.

1. Download `Sandfall.zip` from the [latest release](../../releases/latest).
2. In your Downloads folder, double-click `Sandfall.zip` if you still see the zip. You get `Sandfall.saver`. Don't open that file.
3. Open Terminal, paste this and press Return:

   ```sh
   mkdir -p ~/Library/Screen\ Savers && ditto ~/Downloads/Sandfall.saver ~/Library/Screen\ Savers/Sandfall.saver && xattr -cr ~/Library/Screen\ Savers/Sandfall.saver
   ```

4. Quit System Settings if it is open. Open it again, go to **Screen Saver** (on newer versions it is under **Wallpaper**) and pick **Sandfall**, usually under **Other**.

**Why Terminal?** Sandfall is not notarized by Apple, so macOS blocks it when you open the download directly. The command copies it to your screen savers and clears the "downloaded from the internet" mark on that one file. If you would rather not do that, read the code and build it yourself (below).

**Update:** do the same steps again.

**Remove:** pick another screen saver, then delete `Sandfall.saver` from `~/Library/Screen Savers`.

## Build

```sh
./build.sh
```

Produces `build/Sandfall.saver` (universal, ad-hoc signed) and
`build/sandfall-preview`. Only the Swift toolchain from Xcode is needed; there is
no Xcode project.

`./package.sh` builds it and packs `build/Sandfall.zip` for a release.

## Preview without installing

```sh
build/sandfall-preview                       # window running the saver
build/sandfall-preview --snapshot out.png \
  --width 400 --height 250 --steps 30000 --every 3000 --seed 7
```

Snapshot mode runs the simulation headless (60 steps = 1 second) and writes PNGs.

## Install your own build

```sh
mkdir -p ~/Library/Screen\ Savers
ditto build/Sandfall.saver ~/Library/Screen\ Savers/Sandfall.saver
```

Then pick Sandfall in System Settings. Since macOS 14 the choice lives in `~/Library/Application Support/com.apple.wallpaper/Store/Index.plist`
(every Space and display has its own `Idle` entry), not in
`com.apple.screensaver` defaults.

## Code layout

- `Sources/SandWorld.swift`: the simulation, phases and colour tables.
- `Sources/SandfallView.swift`: the `ScreenSaverView` that runs and draws it.
- `Preview/main.swift`: the preview window and snapshot tool.

## Notes

- The host process (`legacyScreenSaver`) keeps saver views alive after the
  screen saver stops, so the view quits the host on
  `com.apple.screensaver.willstop` (outside previews).
- One simulation step costs about 0.2 ms on a 400×250 grid on Apple silicon.
