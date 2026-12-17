# SleepingFX

**English** · [Español](README.es.md)

[![macOS 14.2+](https://img.shields.io/badge/macOS-14.2%2B-blue)](#requirements)
[![Apple Silicon and Intel](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-lightgrey)](#requirements)
[![MIT License](https://img.shields.io/badge/license-MIT-green)](LICENSE)
[![Download](https://img.shields.io/github/v/release/LuigiP79/SleepingFX?label=download)](https://github.com/LuigiP79/SleepingFX/releases/latest)

A macOS menu-bar app that runs **all system audio** through a chain of **up to three Audio Unit
plugins** (an EQ, a compressor, room correction…), **only while the audio output is one you
chose**. On any other output it leaves the sound alone.

It installs no drivers or virtual devices: it uses the system audio capture built into macOS
since Sonoma 14.2.

<p align="center"><img src="docs/img/welcome-en.png" width="480" alt="SleepingFX welcome window"></p>

## Features

- **A chain of three Audio Unit plugins** (`aufx` and `aumf`) in series, with bypass per plugin
  and for the whole chain. You can change a plugin while audio is playing: the
  sound keeps going, unprocessed for about a second.
- **Only on the outputs you choose.** For example, your audio interface or your monitors, but
  not the laptop speakers or your Bluetooth headphones.
- **Each plugin's own interface** in its own window. Settings are saved and come back the next
  time you open the app.
- **Reorder the chain:** move a plugin to another slot, settings and all, or swap two.
- **Presets:** save the whole chain (plugins, bypass and every setting) under a name and recall
  it with one click.
- **A separate chain for each output,** if you want one: room correction on your monitors and
  something else on your headphones, switched automatically.
- **Clipping warning, and nothing else.** The menu bar icon tells you when the output goes over
  0 dBFS, and the menu tells you whether your plugins pushed it there or the sound already
  arrived that way. SleepingFX never changes the sound on its own: there is no hidden limiter.
- **Global keyboard shortcuts** to turn it on and off, bypass or open each plugin, with an
  on-screen notice.
- **Copes with change:** plugging and unplugging the interface, changing the sample rate,
  putting the Mac to sleep. If something fails, the sound goes back to playing unprocessed.
- **Opens at login** if you want, and lives only in the menu bar, with no Dock icon.
- **English and Spanish:** it follows your Mac's language (any other language gets English). To
  change it for SleepingFX only: *System Settings → General → Language & Region →
  Applications*.
- **Update notice:** once a day it checks GitHub for a newer version. You can turn it off.

## Requirements

| | |
|---|---|
| **macOS** | **14.2 Sonoma or later** (Sonoma 14.2+, Sequoia 15 and later). On older versions the app does not open, because the system audio capture does not exist there. |
| **Mac** | Apple Silicon or Intel (the app is universal). Developed and tested on macOS 27 with Apple Silicon. It builds for Intel, but has not been tested there. |
| **Plugins** | Any installed Audio Unit effect: those in `/Library/Audio/Plug-Ins/Components` or `~/Library/Audio/Plug-Ins/Components`, AUv3 effects from apps, and the ones that come with macOS (AUNBandEQ, AUDelay…). VST/VST3 plugins are not supported. |
| **Output** | Any macOS audio output (tested with USB interfaces). Its main stereo pair is processed. |

## Installation

1. Download the `.dmg` from the [latest release](https://github.com/LuigiP79/SleepingFX/releases/latest).
2. Open it and drag **SleepingFX** to the **Applications** folder.
3. **The first time, you have to allow it,** because the app is not signed with a paid Apple
   certificate. Open it from Applications; macOS will say it cannot verify it. Close that
   message, go to **System Settings → Privacy & Security** and, at the very bottom, click
   **Open Anyway** next to the SleepingFX message. Confirm with your password or Touch ID.

   If you prefer the Terminal, this does the same:
   ```bash
   xattr -dr com.apple.quarantine /Applications/SleepingFX.app
   ```

This is only needed once per version. After installing a new version you repeat this step and
macOS asks for the audio permission again.

## Tutorial: from zero to listening through your plugins

### 1. Open SleepingFX

A waveform icon appears in the menu bar, at the top right. There is no Dock icon: everything is
done from that menu.

The first time, a **welcome window** walks you through the three things SleepingFX needs: which
outputs to process, the audio permission and the first plugin. Steps 2 to 4 below explain the
same things from the menu. You can open the window again from **Help ▸ Welcome Guide…**.

Nothing is processed until you choose an output. Until then the first line of the menu says
**Choose an output in “Processed Devices”**.

### 2. Choose which outputs to process

1. Open the menu → **Processed Devices**.
2. Tick the output where you want the effects, for example your audio interface. The one that is
   playing right now says “(current output)” next to it.

You can tick several. When the macOS output (System Settings → Sound → Output) is one of the
ticked ones, SleepingFX processes; if you switch to another, it leaves the sound as it is.
Ticked outputs that you unplug stay on the list for when you plug them in again.

### 3. Grant the audio permission

As soon as the current output is on the list (or when you click **Allow…** in the welcome
window), macOS asks for permission to **record system audio**. Accept it: that is what lets
SleepingFX take the sound from your apps, process it and send it to the output. The sound is
never saved or sent anywhere.

If you denied it, the menu shows **Grant Audio Capture Permission…**. You can also turn it on in
*System Settings → Privacy & Security → Screen & System Audio Recording*.

When everything is working, the menu says **Processing: <your output>** and the icon becomes a
waveform in a circle. With no plugins, the sound goes through clean.

### 4. Add plugins to the chain

The **Plugin Chain** section has three slots: **1 · Empty**, **2 · Empty** and **3 · Empty**.

1. Open slot **1** and pick a plugin. They are grouped by manufacturer.
2. It loads in a second or two and starts playing. The slot now shows the plugin's
   name and its interface opens.
3. For more, repeat with slots 2 and 3. Sound goes through them in order, 1 → 2 → 3, and empty
   slots are skipped.

To remove a plugin, choose **Empty (No Plugin)** in its slot.

### 5. Adjust each plugin

In the slot's submenu, **Open Interface…** opens the plugin's window. Changes are heard at once
and saved by themselves: when you close the window, every 30 seconds if something changed, and
when you quit. Each slot keeps its own settings. If you put a plugin you used before into a
slot, it starts with its last settings.

### 6. Change the order

In a slot's submenu, **Move to ▸** sends the plugin to another slot, with its settings and its
bypass. If that slot already has a plugin, the two swap places. The sound keeps playing.

### 7. Save presets

**Presets ▸ Save Current Chain as Preset…** asks for a name and saves the whole chain: which
plugin is in each slot, which ones are bypassed and all their settings. Choose a preset in the
same menu to load it; it replaces the current chain. **Delete Preset ▸** moves it to the Trash,
so you can still get it back.

### 8. One chain per output (optional)

With **Presets ▸ Separate Chain for Each Output** ticked, each processed output remembers its
own chain. When macOS switches output, SleepingFX saves the chain of the output you left and
loads the one of the output you arrive at. An output that has no chain yet keeps the current one
and makes it its own from then on.

### 9. Compare with and without effects

- **Bypass** in a slot's submenu skips just that plugin.
- **Bypass Entire Chain** lets the sound through clean without unloading the plugins.
- **Processing Enabled** (⌘E with the menu open) turns SleepingFX off completely: the sound goes
  back to the normal macOS path.

### 10. Keep an eye on the level

Inside SleepingFX the sound is 32-bit floating point, so it never clips between one plugin and
the next. What clips is the end of the path: the output's converter cannot go above 0 dBFS, and
anything over that is cut off.

So SleepingFX watches the level leaving the chain. If it goes over 0 dBFS, the menu bar icon
turns into a waveform with an exclamation mark for a few seconds, and the menu shows when it
happened and how high the peak was. For example: “Over 0 dBFS at 21:14:05 (peak +1.8 dB),
raised by the plugins”. In that case, lower the output gain of the last plugin, or the boost you
gave with the EQ. If it says “already in the original sound”, the sound reached SleepingFX
already over 0 dBFS: the source is too hot, not your chain.

SleepingFX does not fix it for you: there is no limiter, and the sound is exactly what your
plugins make. If you don't want the icon to change, untick **Show Clipping on the Menu Bar
Icon**; the line in the menu stays.

### 11. Set keyboard shortcuts

Menu → **Keyboard Shortcuts…**. Click **Record Shortcut** next to an action and press the
combination. Esc cancels and ⌫ removes the shortcut.

<p align="center"><img src="docs/img/shortcuts-en.png" width="480" alt="Keyboard shortcuts window"></p>

- They work **system-wide**, even when you are in another app, and need no Accessibility
  permission.
- They must include **⌘ or ⌃**, or be a **single F key** (F13…F19 are a good choice). macOS
  does not accept global shortcuts with only ⌥.
- If you pick a combination that another action had, it moves to the new one. If another app
  uses it, the window tells you.
- When you use a shortcut, a short notice appears, for example “Entire chain bypassed”. You can
  turn it off in the same window.

### 12. Start it at login

Tick **Open at Login** in the menu. If macOS asks you to approve it, **Approve in System
Settings…** appears. It works best with the app in Applications.

### 13. Adjust the latency (optional)

**Buffer Size** goes from 128 to 2048 samples; the default is 512. Fewer samples mean less delay
but more load, and heavy plugins may drop out. The latency line in the menu shows what the
plugins add and the approximate total. At 512 samples and 48 kHz that is a little over 21 ms
plus whatever the plugins add: not noticeable with music or video.

## Menu reference

| Item | What it does |
|---|---|
| Update Available: SleepingFX x.y.z… | Only when there is a new version. Opens its download page |
| Status line | What is happening: “Processing: …”, “Not processing: …”, “Disabled”, errors |
| Over 0 dBFS at … | Only after the output has gone over 0 dBFS: when, how much, and whether the plugins did it |
| Processing Enabled (⌘E) | Main switch |
| Plugin Chain · 1, 2, 3 | Each slot: Open Interface…, Bypass, latency, Move to ▸, Empty (No Plugin), and the effects by manufacturer |
| Presets | Load, save and delete presets, and Separate Chain for Each Output |
| Bypass Entire Chain | Clean sound without unloading the plugins |
| Rescan and Reload Plugins | Looks for installed plugins again and reloads the chain, keeping its settings. Use it after installing a plugin or if one gets stuck |
| Processed Devices | The outputs SleepingFX works on |
| Buffer Size | 128 to 2048 samples |
| Show Clipping on the Menu Bar Icon | Whether the icon changes when the output goes over 0 dBFS |
| Keyboard Shortcuts… | Global shortcuts for each action |
| Open at Login | Start automatically |
| Help ▸ | Welcome Guide…, Online Tutorial, Report a Problem…, Show Log…, Check for Updates…, Check for Updates Automatically |
| About SleepingFX | Version, license and links |
| Quit SleepingFX (⌘Q) | Quits; the sound goes back to normal immediately |

Menu bar icon: a plain waveform (not processing), a waveform in a circle (processing with no
active plugins), a filled circle (processing with plugins), a waveform with an exclamation mark
(the output just went over 0 dBFS) and a warning triangle (the permission is missing or there is
an error).

## Privacy

- **The sound stays on your Mac.** It is processed in memory and never saved or sent anywhere.
- **The only network request** is the update check: once a day, if it is on, SleepingFX asks
  `api.github.com` for the latest release of this repository. The request carries nothing but
  the app's version. Turn it off in **Help ▸ Check for Updates Automatically**; **Check for
  Updates…** in the same menu checks only when you ask.
- **What it stores:** its settings (`com.sleepingfx.SleepingFX`), the plugin settings, presets
  and per-output chains in `~/Library/Application Support/SleepingFX`, and a log in
  `~/Library/Logs/SleepingFX`.

## Updating

When a new version is out, the first line of the menu says **Update Available: SleepingFX
x.y.z…**. It opens the release page: download the `.dmg` and replace the app in Applications.
Your settings, plugin settings and presets are kept. As with the first installation, macOS asks
you to allow the new version and to grant the audio permission again.

## Troubleshooting

**Nothing plays when SleepingFX is on.** Look at the first line of the menu. If it says “Audio
capture permission is missing”, grant it (step 3). Otherwise, **Quit** and open it again: when
SleepingFX quits, the sound always goes back to the normal path.

**The menu does not respond right after choosing a plugin.** Some plugins ask for access to the
Documents folder the first time (FabFilter's, for example). Look for that macOS prompt, which
may be behind other windows, and answer it.

**A plugin does not show up.** Use **Rescan and Reload Plugins**. Only Audio Unit effects are
listed; instruments and VSTs are not.

**The sound crackles or drops out.** Raise the **Buffer Size** (1024) or remove a heavy plugin.

**The icon shows an exclamation mark.** The output went over 0 dBFS: see step 10.

**After updating, it asks for the permission again.** That is normal: macOS treats each version
as a new app, because it is not signed with a paid Apple certificate.

**Only channels 1-2 are processed.** SleepingFX processes the output's main stereo pair
(*Audio MIDI Setup → Configure Speakers*). The other channels pass through untouched.

**If the app quits unexpectedly twice in a row,** the next launch does not load the plugins, in
case one of them was the cause. Choose them again or use **Rescan and Reload Plugins**.

If none of this solves it, open an [issue](https://github.com/LuigiP79/SleepingFX/issues/new/choose)
(also from **Help ▸ Report a Problem…**) with your macOS version, the output, the plugins and
the log (**Help ▸ Show Log…**). English or Spanish, either is fine.

## Uninstall

1. In the menu, untick **Open at Login** and click **Quit SleepingFX**.
2. Remove the audio permission and move the app to the Trash:
   ```bash
   tccutil reset All com.sleepingfx.SleepingFX
   ```
   ```bash
   mv /Applications/SleepingFX.app ~/.Trash/
   ```
3. To also remove the settings, plugin settings and presets:
   ```bash
   defaults delete com.sleepingfx.SleepingFX
   ```
   ```bash
   mv ~/Library/Application\ Support/SleepingFX ~/Library/Logs/SleepingFX ~/.Trash/
   ```

## Build from source

Xcode's *Command Line Tools* are enough (`xcode-select --install`); you don't need the full
Xcode.

```bash
git clone https://github.com/LuigiP79/SleepingFX.git
```
```bash
cd SleepingFX && ./build.sh release
```

That leaves `build/release/SleepingFX.app` (universal, signed *ad hoc*). For the installer:

```bash
./make_dmg.sh
```

The DMG ends up in `build/SleepingFX-<version>.dmg`. There is also an Xcode project generated
with [XcodeGen](https://github.com/yonaskolb/XcodeGen) from `project.yml`.

To check that everything works without touching the audio hardware:

```bash
build/release/SleepingFX.app/Contents/MacOS/SleepingFX --selftest --plugins
```

How it works inside, the debugging options and the test tools are described in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## License

[MIT](LICENSE). Audio Unit, Core Audio and macOS are trademarks of Apple Inc. Third-party
plugins have their own licenses.
