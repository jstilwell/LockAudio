# Changelog

All notable changes to this project will be documented in this file.

## 2.4.0 - 12-07-2026

### Changed

- Turning on Device Priority now opens the priority window every time, so you can check the order straight away.
- Set Up Device Priority… is now Configure Device Priority…, and only appears in the menu while Device Priority is on.
- The About window now lists contact@lockaudio.com for support.

## 2.3.0 - 12-06-2026

### Added

- Device Priority: rank your input and output devices once, and each lock uses the best one that's connected. It steps down to the next device when one disconnects and moves back up when it returns. Turn it on from the menu, and set the order with Set Up Device Priority….
- Reorder devices by dragging them or with the arrow buttons. Devices that aren't connected can be ranked ahead of time (tick Show disconnected devices) or forgotten.
- A device you pick from the menu still wins until you disconnect it; then the priority list takes over again.
- Optional, for input and output separately: when your top-ranked device disconnects, LockAudio can mute the device it falls back to, so nothing plays through your speakers or listens through another mic until it's back.

### Changed

- Updated the Sparkle update framework to 2.10.1.

## 2.2.0 - 11-10-2026

### Added

- Opening LockAudio again while it is running now shows its menu at the pointer, so you can still reach it when macOS hides the menu bar icon (for example behind the notch on a full menu bar).
- While your locked input device is disconnected, AirPods or another Bluetooth headset can no longer take over the microphone. LockAudio switches the input back to the built-in mic and tells you. A device you pick that isn't Bluetooth is still left alone.

### Fixed

- Starting or updating LockAudio while your locked device is disconnected no longer switches you to the built-in device.
- A switch that keeps failing (for example while a device is still settling) is retried properly every time, not just the first time.
- No more false notification that another device took over when macOS briefly can't report the current device.
- The lock picks up again after the macOS audio service restarts.

### Changed

- Each lock now has one switch, "Lock Input" and "Lock Output". They replace "Show Input Options", "Show Output Options" and the separate pause items, which did nearly the same thing in two places. Turning a lock off keeps your chosen device for when you turn it back on. A lock you had paused is now off.
- Plainer wording: the menu and notifications say "lock" and "switched back" instead of "forced".
- The version number moved out of the menu. It is still in About LockAudio, which is now the standard macOS About window.
- The copyright holder is Jesse Stilwell, and the app no longer says "All rights reserved", which didn't fit the MIT license.

## 2.1.1 - 10-11-2026

### Fixed

- The icons next to menu actions are back on macOS 27, which hides menu icons unless an app asks for them.
- About LockAudio now opens on the first click instead of sometimes appearing behind other windows.

## 2.1.0 - 10-02-2026

### Added

- The menu bar icon now shows whether your locks are active, paused, or need attention (for example when the locked device is disconnected), and hovering over it lists each lock's state.
- If another app keeps switching your device back, LockAudio stops the tug-of-war for a minute, tells you, and then tries again instead of fighting it endlessly.
- A locked device that is disconnected stays listed in the menu as "(not connected)", so it's clear what the lock is waiting for.

### Fixed

- A stolen input or output is now switched back almost instantly, shortening the glitch when AirPods or another headset connects.
- While your locked device is disconnected, a device you pick yourself is no longer switched back to the built-in speakers or mic. LockAudio still falls back to the built-in device at the moment of disconnect.
- Notifications replace the previous one instead of piling up in Notification Center, and they now appear even while a LockAudio window is open.
- Turning on a notification option when notifications are blocked for LockAudio now explains how to allow them.
- Open at Login now explains what to do when it has been switched off in System Settings, and reports errors instead of failing silently.
- Choosing a device that macOS won't accept as the default now shows an error instead of appearing to work.

### Changed

- New app icon and menu bar icon: a padlock with sound bars replaces the AirPods artwork, since LockAudio works with any audio device. The menu bar icon opens its shackle when a lock is paused and shows a slash when it needs attention.
- Menu items use standard macOS wording, such as "Check for Updates…" and "Quit LockAudio", and Quit has the usual Command-Q shortcut.
- Updates are verified more strictly: the update feed is now signed, and downloads are checked before they are unpacked.

## 2.0.3 - 09-01-2026


### Fixed

- On Apple Silicon Macs a fresh install now defaults the forced input to the built-in microphone, as intended. The default was previously found by looking for "Built-in" in the device name, which only Intel Macs use, so new installs on modern hardware forced nothing until a device was picked by hand.
- The update feed now advertises the app's real minimum macOS version, so updates are no longer offered to Macs that can't run them.
- Device enumeration is now robust to CoreAudio read failures (for example while the audio system restarts).

### Changed

- Requires macOS 13 (Ventura) or later. The shipped 2.0.x builds already required macOS 15.6 while the documentation said 10.14; this release lowers the real requirement and states it accurately.
- Bursts of device changes (such as AirPods connecting) are coalesced into a single menu rebuild, cutting CoreAudio traffic and redundant re-forcing.
- Updated Sparkle to 2.9.6, which includes several security fixes and brings the update window to the front reliably for menu bar apps.
- Diagnostic logging now uses the unified logging system at debug level, so release builds no longer write a log entry for every audio event.


## 2.0.2 - 06-26-2026

### Fixed

- When a forced device disconnects, audio now falls back to the built-in device (MacBook speakers for output, built-in mic for input) instead of letting macOS jump to an arbitrary other device. Previously, disconnecting a forced output such as AirPods could send sound to whatever else was connected (for example a USB microphone that also acts as an output) rather than the laptop speakers. Your locked device is still remembered, so the lock re-applies the moment it reconnects.

## 2.0.1 - 06-24-2026

### Fixed

- Forced output is now reliably restored after the locked device disconnects and reconnects. Previously a forced output device (e.g. AirPods) could be forgotten on reconnect because recovery matched on the device's display name, which some devices change between connections. Recovery now keys on the device's stable system identifier, so the lock re-applies to the right device every time. Forced input is restored the same way.
- A device whose name is momentarily unreadable while it reconnects no longer disappears from the menu — if it's the one you've locked, it stays listed and checked so you can always see what's forced.

## 2.0.0 - 06-21-2026

### Added

- Output locking: in addition to forcing the input device, you can now lock the system's audio output to a device of your choice. Input and output locks are fully independent, so you can keep your mic on the built-in input while locking output wherever you like. Output options are hidden by default (input locking is the common case) — turn on "Show Output Options" to reveal the "Forced output:" section and pick a device.
- "Show Input Options" and "Show Output Options" toggles let you hide the controls for a direction you don't use. Hiding a direction also pauses its lock; showing it again restores it.
- "Notify on forced output" toggle (off by default), mirroring the existing input notification. When the locked output is taken over by another device, the app forces it back and — if enabled — posts a notification naming both devices.
- Per-lock pause: "Pause Input Lock" and "Pause Output Lock" let you temporarily disable forcing in each direction independently. Pause state, device choices, and the show/hide toggles all persist across quitting the app and rebooting.

### Changed

- The app is now called LockAudio (formerly Mac Audio Input Locker). The website has moved to lockaudio.com and support is now contact@lockaudio.com.
- Menu controls (pause, notifications, open-at-login) now show icons, so app actions are easy to tell apart from the selectable device rows.
- "Sound settings…" now opens the general Sound pane (covering both input and output) instead of the Input tab.

## 1.1.3 - 05-15-2026

### Fixed

- Suppress forced-input notifications while the screen is locked. Forcing the input still happens — only the user-visible notification is suppressed.

## 1.1.2 - 04-22-2026

### Fixed

- Suppress misleading "Forced input active" notifications when the selected forced input is not connected. The app now tracks whether the forced device is present in the current device list and skips the force-set call (and its notification) when it isn't, instead of silently no-op'ing the CoreAudio set and still firing the notification. When the device reconnects, the existing name-recovery path restores forcing automatically.
- Only post the forced-input notification when `AudioObjectSetPropertyData` actually returns `noErr`, so other silent-failure cases can't produce a misleading notification either
- Don't post a forced-input notification when the user picks a device from the menu. Previously the CoreAudio property listener could see the old default briefly after a user switch and re-force the new selection, firing a "Forced input active" notification as if an external device had taken control. User-initiated switches now set a one-shot suppression flag consumed by the next `listDevices` rebuild.

## 1.1.1 - 04-22-2026

### Added

- "About" menu item (replaces "Hide") opening a window with the app version, website, GitHub, support email, and copyright
- SF Symbol icons on the "Sound settings…", "Check for updates", "About", and "Quit" menu items (macOS 11+)

### Changed

- Appcast update feed moved to `https://updates.macaudioinputlocker.com/appcast.xml` (the legacy `mac-audio-input-locker.jesse.id` host will keep serving older versions during a transition period)
- Copyright string in Info.plist corrected to "Jesse Stilwell"
- `build-release.sh` preflights notarization credentials and Apple agreement status before starting the build, and surfaces the underlying notarytool error if the submission fails (instead of a generic message)

## 1.1.0 - 04-22-2026

### Added

- Optional notification every time the app forces the input back to the selected device (toggle: "Notify on forced input", enabled by default). Notification body names both the interloping device and the restored device, e.g. "AirPods took input control. Forced input back to HyperX."
- 2-second minimum gap between forced-input notifications to suppress CoreAudio churn (e.g. AirPods reconnecting fires the default-input callback multiple times in quick succession). Manually picking a device from the menu always bypasses the gap so rapid user-driven switching still fires every notification.
- "Sound settings…" menu item that opens the system Sound pane directly to the Input tab (macOS 13+) or the Sound preference pane (older versions)

### Fixed

- Clear the device name → ID lookup table at the start of each menu rebuild so stale entries from disconnected devices can't be selected

## 1.0.7 - 03-31-2026

### Fixed

- Forced input selection is now persistent across device disconnects and reconnects — the app saves the device name and automatically restores the selection when the same device reappears with a new system ID

## 1.0.6 - 03-30-2026

### Fixed

- Detect USB-C microphones connected or reconnected while the app is running (added listener for device list changes, not just default input changes)

## 1.0.5 - 02-12-2026

### Changed

- Eliminated recursive menu rebuild loop: when forcing the input device back, the CoreAudio property listener callback now handles the subsequent menu refresh instead of manually dispatching a redundant `listDevices` call
- Moved `setMenu:` call outside the device enumeration loop so it runs once after all devices are processed, not on every iteration
- Dynamically allocate device array based on actual device count instead of using a fixed-size `dev_array[64]` buffer
- Scoped `deviceName` buffer to inside the loop where it's used instead of declaring it at the top of the method
- Replaced `printf` with `NSLog` in CoreAudio callback so log output goes to the system log instead of invisible stdout
- Removed redundant `[prefs synchronize]` calls (unnecessary since macOS 10.8)
- Removed unused `defaults` instance variable (a second `prefs` local was used instead)

### Added

- `CHANGELOG.md` to track project changes
- `.env.example` for Cloudflare R2 configuration
- Automatic appcast.xml upload to Cloudflare R2 in build script
- Build script automatically syncs `SUFeedURL` in Info.plist from `.env` configuration

### Infrastructure

- Build script (`bin/build-release.sh`) now loads R2 configuration from `.env` file
- Update feed URL changed to `https://mac-audio-input-locker.jesse.id/appcast.xml`
- Added `.env` to `.gitignore`
