# Changelog

## 1.1.0 – 2026-12-08

- English and Spanish interface. It follows the Mac's language; any other language gets English.
- Welcome window on the first launch: outputs, audio permission and a first plugin.
- Move a plugin to another slot with its settings and bypass, or swap two, without a dropout.
- Chain presets: save, load and delete the whole chain with every plugin's settings.
- Option for a separate chain for each output, switched automatically when the output changes.
- Clipping warning: the icon changes when the output goes over 0 dBFS, and the menu says when,
  by how much, and whether the plugins raised it or it was already in the original sound. The
  audio is not touched.
- Update notice (a daily check of GitHub, can be turned off) and **Check for Updates…**.
- Help menu (welcome guide, tutorial, report a problem, log) and **About SleepingFX**.
- README in English (and in Spanish in README.es.md) with screenshots in both languages.

## 1.0.0 – 2026-12-08

First public release (interface in Spanish only).

- Runs all system audio through a chain of up to 3 Audio Unit plugins, only on the outputs you
  choose.
- Per-plugin and whole-chain bypass; hot plugin swapping.
- Each plugin's interface in its own window, with settings saved per slot.
- Configurable global keyboard shortcuts and an on-screen notice.
- Rescan and reload plugins.
- Handles device and sample rate changes, and the Mac going to sleep.
- Open at login.
- Requires macOS 14.2 or later.
