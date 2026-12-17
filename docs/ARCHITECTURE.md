# How SleepingFX works

Technical notes for anyone who wants to understand the code, debug it or contribute. To use the
app, the [README](../README.md) is all you need ([en español](../README.es.md)).

## Audio path

```
apps ──► chosen output (output stream) ──► [tap, mutedWhenTapped]
                                                 │
        private aggregate (output's clock, tap with drift compensation)
                                                 │
                      IOProc (real-time thread, C/ObjC)
            tap → plugin 1 → plugin 2 → plugin 3 → chosen output
```

- **Tap** (`Audio/CaptureSession.swift`). Creates a `CATapDescription` of the device's output
  stream, excluding SleepingFX's own process, with `muteBehavior = .mutedWhenTapped`: the
  original audio is muted and only the processed audio plays. If the per-device tap fails, it
  falls back to a global stereo tap. Apple calls this API *process taps* (macOS 14.2+).
- **Private aggregate.** Combines the output (main device and clock) with the tap. The
  device's own inputs are disabled with `kAudioDevicePropertyIOProcStreamUsage`, so no
  microphone permission is requested. The channel mapping is computed by a pure function,
  `CaptureSession.makeRouting`, which has tests.
- **IOProc** (`Audio/SFXIOEngine.m`). No locks and no memory allocation. It copies the
  channels it does not process straight through and deinterleaves the output's preferred
  stereo pair. It calls each plugin's `AURenderBlock` in chunks no larger than what that plugin
  accepts (`maximumFramesToRender`). Also:
  - NaN or Inf is replaced with silence;
  - if a render fails, the audio passes through unprocessed;
  - plugins are hot-swapped with atomic exchanges.
- **Chain.** Three slots in series, each with its own atomic pointer and bypass. Each plugin
  reads the previous one's result and writes to another buffer (alternating between two). Empty
  or bypassed slots are skipped and NaN/Inf are cleaned after every plugin, so a faulty one does
  not spoil the next.
- **Plugins** (`Plugin/PluginHost.swift`). `AUAudioUnit.instantiate` on the main thread (JUCE
  plugins need it), with a non-interleaved Float32 stereo format. The interface comes from
  `requestViewController`, with one window per slot. The state (`fullState`) is saved in
  `~/Library/Application Support/SleepingFX/PluginStates/`:
  - `slot<N>-<type-subtype-manufacturer>.plist` for each slot;
  - `<type-subtype-manufacturer>.plist` with that plugin's last state, used when it is put in a
    new slot.

  It is saved when the plugin changes, when its window closes, every 30 s if it changed, and on
  quit.
- **Helper process.** Plugins load with `.loadOutOfProcess`, in macOS's `AUHostingServiceXPC`.
  One process holds all the slots and exits when the last plugin is released. If a plugin does
  not load that way, it is loaded inside the app. To load them all inside the app:
  `defaults write com.sleepingfx.SleepingFX LoadPluginsInProcess -bool YES`.
- **Resting plugins** (`AppModel.restPlugins`). Some plugins start threads that use CPU from the
  moment they load, process nothing useful and survive even the release of the plugin. Only
  ending their process stops them. So, 15 s after there is no session, and if no plugin window
  is open, the states are saved and the plugins released. `startSession` or opening a window
  loads them again (about 1 s; meanwhile the sound plays unprocessed). At launch they are only
  loaded if there is something to process.
- **Renewing the process** (`AppModel.emptyHost`, `renewHost`). For the same reason, replacing or
  removing a plugin, or loading a preset without it, unloads the whole chain and loads it again
  in a new process. The sound passes unprocessed for about a second.
- **Silence.** If the input is digital silence and the output stays below -120 dBFS for 30 s,
  the IOProc stops calling the chain (`idleAfterFrames`). The first non-zero sample resumes it in
  that same cycle. A plugin that makes its own noise above that level is always rendered.
- **Moving between slots** (`Audio/SFXIOEngine+Slots.swift`, `AppModel.moveSlot`). Swaps two
  slots' render blocks and bypass in the engine without stopping the audio, and with them each
  slot's state files and open windows.
- **Presets and per-output chains** (`Plugin/ChainStore.swift`). A `ChainSnapshot` stores, per
  slot, the plugin, the bypass and its `fullState`, in a binary plist:
  - `Presets/<name>.plist`, the presets the user saves (deleting one moves it to the Trash);
  - `OutputChains/<name (model)>.plist`, each output's chain when **Separate Chain for Each
    Output** is on. The key uses the name and model, not the UID, so the same interface on
    another USB port shares its chain.

  When the output changes, `switchChainForCurrentOutput` saves the chain of the output being
  left and applies the incoming one's, if it has one.
- **Per device** (`App/AppModel.swift`). Listens to the default output and, on the device, the
  sample rate, the stream configuration, the preferred stereo pair and whether it is still
  alive. Changes are grouped (0.3 s) and applied one at a time:
  - if the output is in the list, the session is set up; if not, it is torn down and the audio
    is left untouched;
  - a sample rate change rebuilds the session and prepares the plugins at the new rate.
- **Shortcuts** (`Support/HotKeys.swift`). Carbon's `RegisterEventHotKey`: they work system-wide
  without the Accessibility permission. macOS 15+ rejects global shortcuts that only use ⌥ or
  ⌥⇧, so ⌘ or ⌃ is required (or an F key on its own).

## Clipping warning

On every cycle the IOProc measures the input peak (what was tapped) and the output peak (what
leaves the chain) with `vDSP_maxmgv`, without locks. `AppModel` reads and resets them every 2 s.
If the output peak goes over 1.0 (0 dBFS; exactly 1.0 does not count), it records the time, the
peak and whether the input was already over 1.0 ("already in the original sound") or not
("raised by the plugins"). The icon changes for about 4 s and the menu shows the last time; the
log records it at most once a minute.

The audio is never touched: inside the chain everything is Float32 and does not clip; clipping
happens when the driver converts to the DAC's integer format.

## Update notice

`Support/UpdateChecker.swift` requests `https://api.github.com/repos/LuigiP79/SleepingFX/releases/latest`
once a day (if enabled; 20 s after launch, then every 6 h it checks whether one is due). It
compares `tag_name` with `CFBundleShortVersionString` numerically (1.10.0 > 1.9.2). It sends only
the `User-Agent: SleepingFX/<version>` header, with an ephemeral session (no cookies or disk
cache). It is the app's only network connection.

## Languages

The interface is in English and Spanish. Texts are written in English in the code, and that text
is the translation key:

- `L("Processing: %@", name)` for formatted texts and `L("…")` for the rest. Fixed SwiftUI labels
  (`Text("…")`, `Button("…")`, `Toggle("…")`, `Menu("…")`, `LabeledContent("…")`, `Link("…")`)
  use the same table.
- Never interpolate inside a translatable text: use `%@` and pass strings.
- Translations live in `SleepingFX/Resources/<language>.lproj/Localizable.strings`, and the
  permission prompt's in `InfoPlist.strings`. English is the base and fallback language.
- `Tools/check_localization.py` reports untranslated texts, translations no longer used and
  mismatched `%@` placeholders. Run it before every commit that touches texts.

To add a language: copy `es.lproj` with the language code (for example `fr.lproj`), translate the
values, and add it to `CFBundleLocalizations` in `Info.plist` and to the list the self-test
checks. Log and self-test messages are in English and are not translated.

## Robustness

- Core Audio calls run off the main thread with a timeout, so the menu does not hang even if a
  device stops responding.
- If setup fails, it is retried after 1, 2, 4, 8 and 16 s.
- A *watchdog* detects whether the IOProc stops advancing or the layout changes, and rebuilds
  the session (at most 5 times every 2 min, then it stops until something changes). The
  aggregate uses `kAudioAggregateDeviceTapAutoStartKey`, so the IOProc does not run until an app
  plays something: it only counts as stopped if another app has audio running on the output.
- If the plugins' helper process dies, renders fail with `kAudioComponentErr_InstanceInvalidated`
  and the audio passes through unprocessed. `recoverPluginHost` loads the chain again with its
  last saved state (at most 3 times every 2 min).
- The session is torn down on sleep and set up again on wake.
- If the app quits badly twice in a row, the next launch does not load the plugins
  automatically, in case one of them was the cause.
- If SleepingFX quits or crashes, macOS destroys the tap and the aggregate (they belong to the
  process) and the audio goes back to normal.

**Approximate total latency** = 2 × buffer + the device's output latency + the plugins' latency.
At 512 samples and 48 kHz that is just over 21 ms plus the plugins.

## Known limitations

- Only the output's preferred stereo pair is processed (usually 1-2). The other channels pass
  through unprocessed.
- The chain order is the slot order (reorder with **Move to ▸**). Always three slots.
- The app is signed *ad hoc*. macOS treats every build as a new app and asks for the audio
  permission again. Signing with your own certificate (for example, your Apple ID in Xcode)
  keeps the permission between builds.
- Open at login (`SMAppService`) works best with the app in /Applications.

## Building

`build.sh` compiles directly with `swiftc` and `clang` (universal arm64 + x86_64, targeting
macOS 14.2). It does not use `xcodebuild`, so the Command Line Tools are enough.

```bash
./build.sh release      # or debug
```
```bash
./make_dmg.sh           # builds release and creates build/SleepingFX-<version>.dmg
```

The version comes from `CFBundleShortVersionString` in `SleepingFX/Info.plist`. The Xcode project
is regenerated with `xcodegen generate` from `project.yml`.

## Tests

The self-tests do not touch the audio hardware: they use synthetic buffers with the real engine.

```bash
build/release/SleepingFX.app/Contents/MacOS/SleepingFX --selftest
```
```bash
build/release/SleepingFX.app/Contents/MacOS/SleepingFX --selftest --plugins
```
```bash
build/release/SleepingFX.app/Contents/MacOS/SleepingFX --selftest --plugins --only=<name>
```

- `--selftest`: routing, real-time engine, shortcuts and utilities.
- `--plugins`: also Apple's plugins (exact gain and a 3-slot chain).
- `--only=<name>`: also the installed plugins whose name contains that text (instantiate,
  render, sample rate change, state and interface).
- `--snapshot-ui=<folder>`: also draws the shortcuts and welcome windows off-screen
  (`shortcuts.png`, `welcome.png`) with generic outputs. It writes test shortcuts, so it only
  works in a copy with another `CFBundleIdentifier`. The screenshots in `docs/img` come from
  there, one per language and with macOS's blue accent:
  ```bash
  "<copy>.app/Contents/MacOS/SleepingFX" --selftest --snapshot-ui=<folder> -AppleLanguages "(en)" -AppleAccentColor 4
  ```

## Debugging

- **Log:** `~/Library/Logs/SleepingFX/SleepingFX.log` (menu → **Help ▸ Show Log…**). For more
  detail:
  ```bash
  defaults write com.sleepingfx.SleepingFX DebugLogging -bool YES
  ```
- **Isolated test copy:** with another `CFBundleIdentifier` (for example
  `com.sleepingfx.SleepingFX.test`) the app uses its own settings, log and states, without
  touching the installed one.
- **Dry run:** `DebugDryRun` runs all the logic without creating the tap (no permission needed).
  With `DebugFailStart` every setup also fails on purpose, to test the retries.
- **Remote control for testing:** with `DebugCommands` on, `Tools/sleepingfxctl.swift` sends
  commands to the running app:
  ```bash
  defaults write com.sleepingfx.SleepingFX DebugCommands -bool YES
  ```
  ```bash
  swiftc Tools/sleepingfxctl.swift -o build/sleepingfxctl
  ```
  - `sleepingfxctl status`
  - `sleepingfxctl select-slot:<n>:<key|name>`, `sleepingfxctl clear-slot:<n>`
  - `sleepingfxctl bypass-slot:<n>:on|off`
  - `sleepingfxctl open-ui:<n>`, `sleepingfxctl rescan`
  - `sleepingfxctl action:<action>` (as if its shortcut were pressed)
  - `sleepingfxctl toggle-device:<name>`, `sleepingfxctl quit`
  - `sleepingfxctl move-slot:<from>:<to>`
  - `sleepingfxctl save-preset:<name>`, `load-preset:<name>`, `delete-preset:<name>`,
    `chain-per-output:on|off`
  - `sleepingfxctl welcome`, `about`, `check-updates`
  - `sleepingfxctl simulate-clip:<input peak>:<output peak>` (linear; tests the clipping
    warning without raising the volume)
  - `sleepingfxctl snapshot:<folder>` (PNGs of the open windows)

  With `-b <bundle id>` the commands go to a test copy (default `com.sleepingfx.SleepingFX`).
  The full list is in `Support/DebugCommands.swift`.
- **Pretend version:** `defaults write <bundle id> DebugPretendVersion -string 0.9` makes the
  update notice think the app is older.
- **Open at login from the terminal:**
  ```bash
  /Applications/SleepingFX.app/Contents/MacOS/SleepingFX --login-item=on|off|status
  ```
- `Tools/setrate.swift` reads or changes a device's sample rate, and `Tools/make_icon.swift`
  generates the icon.

To go back to the defaults:

```bash
defaults delete com.sleepingfx.SleepingFX
```

## Layout

| Folder | Contents |
|---|---|
| `SleepingFX/App` | Entry point and `AppModel`, the coordinator |
| `SleepingFX/Audio` | Tap, aggregate, Core Audio utilities and the real-time engine |
| `SleepingFX/Plugin` | Audio Unit catalog, loading and state, plugin windows, presets |
| `SleepingFX/Support` | Settings, shortcuts, permissions, log, login item, languages, links, update notice and self-tests |
| `SleepingFX/Resources` | Icon and translations (`en.lproj`, `es.lproj`) |
| `SleepingFX/UI` | Menu, shortcuts and welcome windows, About, preset dialog and on-screen notice |
| `Tools` | Development tools |
