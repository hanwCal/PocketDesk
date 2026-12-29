# PocketDesk

Control your Macs from an iPhone or iPad. Switch between displays and an interactive terminal, slide across the keyboard to move the pointer, tap to type, and bring a window from another monitor onto the screen you're viewing.

[Set up PocketDesk](docs/setup.md) · [Add another Mac](docs/setup.md#4-add-another-mac) · [Compute](#compute) · [Terminal](#terminal) · [Touch controls](#touch-controls) · [Magic Keyboard](#magic-keyboard-on-ipad) · [Quick bar](#customize-the-quick-bar) · [How it connects](#how-it-connects) · [Troubleshooting](docs/setup.md#troubleshooting)

<p align="center">
  <img src="docs/screenshots/ipad-session.png" alt="PocketDesk on iPad in landscape, with a poster editor above the app switcher and Mac keyboard" width="86%">
</p>

## From your phone

| 1 · Connect | 2 · Work on your Mac | 3 · Control the system |
| :---: | :---: | :---: |
| ![My Macs with three paired computers](docs/screenshots/iphone-home.png) | ![A Mac workspace with keyboard shortcuts, app icons and a pointer](docs/screenshots/iphone-session.png) | ![System Action menu with Lock Screen, Sleep Mac and audio controls](docs/screenshots/iphone-system.png) |
| Tap a paired computer in **My Macs**. | Pick an app, zoom in or use the keyboard as a trackpad. | Open **… → System Action** to lock, sleep or change the volume. |

*Screenshots show the native app in the iPhone and iPad simulators with a sample desktop, artwork and terminal output.*

### Compute

Delegate work to trusted Macs from Claude Code, Codex, or **My Macs → Compute**. Pick a worker or let PocketDesk choose by queue depth, available slots, CPU and memory. A lead can plan independent tasks, run them in separate Git checkouts on its Mac, integrate the results and review the changes while the controller is offline.

<p align="center">
  <img src="docs/screenshots/iphone-compute.png" width="32%" alt="Two worker Macs with resource gauges and recent agent jobs">
  &nbsp;&nbsp;
  <img src="docs/screenshots/iphone-compute-new.png" width="32%" alt="Choose automatic scheduling, a project, a provider and an optional lead">
</p>

The screenshots use simulator sample data. [Set up the first worker or hand over a second Mac](docs/compute.md). The optional **Allow Compute** setting grants all devices paired to that host access to manage jobs, including while its screen is locked. Agent jobs can incur provider charges. Turning it off closes mobile access. Already accepted work continues on its worker.

### Terminal

On a Mac you trust, open the **PocketDesk Host** menu and turn on **Allow Terminal**. This gives every device paired to that Mac shell access as the signed-in user during a control session. Leave it off on Macs where you only want desktop access.

Tap the **monitor button → Terminal** on your iPhone or iPad. The picker works with a single monitor too. If the button is hidden, use **… → Switch display → Terminal**. An interactive zsh shell opens in the Mac account’s home directory.

<p align="center">
  <img src="docs/screenshots/iphone-terminal.png" alt="Terminal showing sample colored command output and a keyboard with Escape, Control, Tab and arrows" width="35%">
  <img src="docs/screenshots/iphone-terminal-appearance.png" alt="Terminal appearance settings with a live preview, font controls, cursor options and four themes" width="35%">
</p>

- Tap **aA** for font, size, cursor and theme. PocketDesk saves your choices on this device. [See the iPad layout at 21 pt](docs/screenshots/ipad-terminal.png).
- Choose a display to return to the desktop. Select **Terminal** again to resume the same shell with its scrollback. Desktop video and audio transmission pause while Terminal is visible.
- Use **… → Close terminal** to end the shell. Disconnecting, changing Macs, handing control to another device, locking the Mac or revoking access also ends it. Save your work before leaving the app.

PocketDesk uses [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm/tree/v1.21.0) for local rendering. Terminal traffic travels through the existing paired connection. There is no extra listening port or SSH account to configure.

### Touch controls

| To do this | Gesture or control |
| --- | --- |
| Click, right-click or drag | Tap, tap with two fingers, or hold and move. |
| Scroll or zoom | Slide two fingers to scroll. Pinch to zoom and pan the enlarged desktop. |
| Scroll with a trackpad | Point at a Mac window and slide two fingers up, down or sideways. Over the touch pad, scrolling uses the current Mac pointer. |
| Type with a Magic Keyboard | Click a text field on the Mac, then type. On iPad, attaching a keyboard hides the touch keys. Tap **Keyboard** on the quick bar to bring them back. Use Command shortcuts for Mac editing, Option with arrows to move by word and Shift with arrows to select. |
| Drag on the Mac from an iPad trackpad | Click and drag, or hold **Option** and slide two fingers over the remote desktop. Lift your fingers to drop. |
| Switch Mac desktops (Spaces) | Swipe sideways with two fingers over the remote desktop with **Mac gestures** on. With it off, hold **Control** while swiping. You can also pin **Previous desktop** and **Next desktop** on the quick bar. |
| Open Mac Spotlight | With **Mac gestures** on, tap Command twice quickly. You can also press **⌥ Space** or pin **Spotlight** on the quick bar. |
| Switch Mac apps from the keyboard | Press **⌥ Tab** to switch or **⇧ ⌥ Tab** to switch backward. |
| Type on the screen | Tap either Shift key for a capital. Hold **⌫** at the top right to keep deleting. **Return** stays at the bottom right. |
| Type punctuation | Comma and period flank the space bar. Tap **123** for numbers, slash and semicolon, **#+=** for more symbols, and **ABC** for letters. |
| Move the pointer while typing | Slide over the keys. Tap the Mac display to click there, or switch to **Trackpad** and tap to click at the current pointer. |
| Switch to a different Mac | Open **… → Switch Mac** and choose a saved computer. The current session ends before the new one starts. |
| Change monitors | Tap the numbered monitor button. Each Mac remembers its own last display. |
| Bring a window to this monitor | Tap a Dock icon or choose **Switch app**. Resizable windows fit around the menu bar and Dock. Use **Fit / Restore** to undo the move. |
| Move to another device | Tap the same Mac on the other device. The previous session steps aside. Automatic retries leave the active session in control. |
| Transfer a file | Choose **… → Transfer files**. The Mac uses `~/PocketDesk Transfers` and accepts files up to 20 MB. Existing names are protected. |

Physical keyboard input goes to the selected Mac while you control its desktop. Menus and **Type or dictate** use the keyboard locally. If the Mac has multiple monitors, click a window on the selected display before typing.

iPadOS can take **⌘ Space** and **⌘ Tab** before they reach PocketDesk. While the Mac has keyboard focus, PocketDesk maps the Option shortcuts above to their Mac Command equivalents. To send the original Option combinations, turn off **… → Shortcuts → Use Option shortcuts**. The setting is saved on this device. Other shortcuts, including Option with the arrow keys, keep their usual modifiers.

The **…** menu also includes Mac audio, dictation, clipboard tools and shortcuts. **Sleep Mac** asks for confirmation. A fully sleeping Mac may need someone nearby to wake it. To allow display sleep while keeping the Mac available, enable **Stay reachable on power** and leave it plugged in with the lid open.

### Magic Keyboard on iPad

<p align="center">
  <img src="docs/screenshots/ipad-magic-keyboard.png" alt="Magic Keyboard settings with Mac gestures enabled, showing how to switch desktops, open Spotlight and drag" width="86%">
</p>

The Quick Bar stays visible with the touch keys hidden. Your choice to show or hide the keys survives rotation while a physical keyboard is attached. Detach it to return to the normal touch layout.

Open **… → Magic Keyboard → Mac gestures** to switch Mac desktops without holding a key. This setting is saved on the iPad. With the pointer over the Mac image, swipe sideways with two fingers to switch one desktop at a time. Vertical swipes still scroll. Turn the setting off to restore horizontal scrolling. You can click and drag or use secondary click in either mode. The Mac needs another desktop on that display and its standard **Move left a space** and **Move right a space** shortcuts enabled. PocketDesk Host checks those shortcuts before switching.

iPadOS handles [multitasking gestures](https://support.apple.com/guide/ipad/trackpad-gestures-ipad66ce6358/ipados) and [system shortcuts](https://support.apple.com/en-us/102393) itself. The app receives [trackpad movement without individual finger contacts](https://developer.apple.com/videos/play/wwdc2020/10094/), so it cannot forward raw three- or four-finger gestures or mirror Mac trackpad settings.

**Optional physical Command key setup.** To use the keys labeled **⌘ Space** and **⌘ Tab** on the Magic Keyboard, [swap Command and Option in iPad Settings](https://support.apple.com/guide/ipad/ipaddf61a0c2/ipados) under **General → Keyboard → Hardware Keyboard → Modifier Keys**. This changes the keys across **all iPad apps**. Then turn on **… → Magic Keyboard → I swapped Command and Option in iPad Settings**. PocketDesk reverses that swap for shortcuts it receives during remote sessions. This takes precedence over **Use Option shortcuts**. To undo, turn it off and restore both keys in iPad Settings.

### Customize the quick bar

During a session, open **… → Customize Quick Bar**. Tap **+** beside **Lock Screen** to pin it. Tap **−** beside **Fit window** or **Switch display** to hide it. Drag the handles to reorder your buttons. Swipe along the buttons if they extend beyond the available width.

| Choose your buttons | Switch apps with the keyboard hidden |
| :---: | :---: |
| ![Quick Bar editor with toggles, remove buttons and drag handles](docs/screenshots/ipad-editor.png) | ![App icons pinned beside a Lock Screen shortcut on iPad](docs/screenshots/ipad-customized.png) |

**Pin app icons** starts on for iPad and off for iPhone. Tap **‹** to collapse the app strip and **›** to expand it. Turn pinning off to show the strip in a separate row with the touch keyboard. Each device remembers your layout, including whether you collapsed the icons.

The **…** menu stays available even if you hide every button. Use it to disconnect or go back to **Customize Quick Bar → Restore defaults**. Pinning a button in the editor is safe. Tapping **Lock Screen** on the quick bar immediately locks the Mac and ends the session.

## Get started

PocketDesk is a self-hosted Swift project. Build the macOS menu bar host and sign the universal iOS app with your own Apple development team. The deployment targets are macOS 26 and iOS or iPadOS 26. The project was built with Xcode 27.3 and XcodeGen.

1. [Set up a WebSocket endpoint](docs/setup.md#1-route-one-websocket-endpoint) on a relay you control.
2. [Install the host](docs/setup.md#2-build-and-start-the-mac-host) and grant Screen Recording and Accessibility access.
3. [Pair a device over USB](docs/setup.md#3-sign-install-and-pair-each-device) and open PocketDesk.

### Using multiple Macs

Pair each Mac once on each iPhone or iPad. **My Macs** shows the computers paired to that device, including the ones that are asleep. Tap a name to connect. The **…** button on each row lets you rename it locally or forget it. Your previous single-Mac pairing carries over automatically.

You can use a single relay for several Macs. Give each Mac a different route, loopback port and key. The [second Mac walkthrough](docs/setup.md#4-add-another-mac) uses the same installed app and leaves the first Mac's configuration intact.

## How it connects

The Mac opens an outbound SSH tunnel to the relay. The mobile app connects over a secure WebSocket. [Shared/Wire.swift](Shared/Wire.swift) encrypts session messages between the paired device and Mac with CryptoKit. The relay handles TLS and can observe connection metadata and traffic size.

Each host generates its own pairing key on first install. Devices paired to that host share its key and store it in their device-only Keychain. Treat every paired device as trusted. The Mac's red **LIVE** menu lets you disconnect and pause access. If a device is lost, [replace the pairing key](docs/setup.md#pausing-changing-the-endpoint-and-revoking-access).

## Development

Run `bin/check` to type-check both targets and test pairing migration, window placement, quick bar layout, keyboard and scroll events, action permissions and message handling. The [testing guide](docs/testing.md) covers live display switching, file transfers and handoff.

| Directory | Contents |
| --- | --- |
| [Host](Host) | macOS menu bar app, screen and audio capture, input and window placement |
| [Phone](Phone) | iPhone and iPad interface, playback, keyboard and gestures |
| [Shared](Shared) | Pairing format and session messages |
| [bin](bin) | Build, signing, pairing and launch agent scripts |
