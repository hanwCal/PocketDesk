# Testing PocketDesk

## Local checks

Run `bin/check` from the project root on a Mac with Xcode installed. It checks shell syntax, type-checks the Mac and mobile targets, and exercises migration from a single pairing, isolated display preferences, renaming, forgetting, address collisions, key rotation, display geometry, quick bar settings and width constraints, hardware keystrokes, trackpad targeting and fractional deltas, command permissions, sleep confirmation and ordered messages with disposable keys. It does not start a remote session.

To compile without a development team, use the following local build check. The client build is unsigned and the Mac build uses an ad hoc signature. For installation, rebuild using the [setup guide](setup.md).

```sh
MAC_SIGN_ID=- bin/host-build
POCKETDESK_TEAM=EXAMPLE POCKETDESK_BUNDLE_ID=org.example.PocketDesk \
  bin/phone-build CODE_SIGNING_ALLOWED=NO
```

## Live session tests

Only run these tests on a Mac you control with a configured host and relay. They read the local pairing file and can take over an active session. Close sensitive windows first. Use a quiet desktop when testing window placement.

```sh
mkdir -p .build
swiftc -swift-version 5 Shared/Wire.swift Tests/Probe.swift -o .build/probe
swiftc -swift-version 5 Shared/Wire.swift Tests/Files.swift -o .build/files
bin/display-test-build
```

| Command | Expected result |
| --- | --- |
| `.build/probe` | An unpaired connection is refused. A paired client receives permissions and a ping reply. With screen access it also receives an H.264 keyframe. |
| `.build/probe --check-busy` | With a device already streaming, a second client's background reconnect yields. |
| `.build/probe --handoff` | The test client takes over. Select that Mac on a paired device within 45 seconds. The test client reports that it yielded to the device. |
| `.build/files` | A generated file makes a round trip through the transfer directory. The test checks duplicate handling and removes its test file. |
| `.build/DisplayProbe.app/Contents/MacOS/DisplayProbe` | A temporary test window moves to each connected display. It returns to the original position when the session ends. |

For a manual check, open **… → Switch app** while the desktop is changing. The menu should stay in place until you make a selection. Open **System Action → Sleep Mac** and tap **Cancel**. The Mac should stay awake and the session should remain connected.

## Terminal

The local checks run an interactive zsh process with startup files and history disabled for the test. They exercise job control, raw bytes, resize, output flow control, authorization, stale input and cleanup using disposable session keys.

To test the installed host, enable **Allow Terminal** on an unlocked, idle paired Mac and run the following commands. The probe declines to take over an existing connection. It sends short test strings without Return and checks for echo, switches to the desktop, resumes the shell and closes it. It prints no shell output.

```sh
swiftc -swift-version 5 Shared/Wire.swift Shared/TerminalProtocol.swift Tests/TerminalProbe.swift -o .build/terminal-probe
.build/terminal-probe
```

1. Test **Switch display → Terminal** with one and multiple monitors. Try typing, Tab completion, arrow keys and Control-C. Rotate and check that `stty size` reflects the new geometry.
2. Use **aA** to change font, size, cursor and theme. Switch to a display, then return. The session and scrollback should survive. Close the shell and check that a new one uses the saved appearance.
3. Disable **Allow Terminal** while connected. Check that the shell ends and the desktop returns. Re-enable access and verify that a fresh shell starts. Test disconnect, handoff and reconnect with a disposable shell.

## Two Macs

1. Update an existing one-Mac installation. Verify it still connects without pairing again, then disconnect.
2. [Pair another Mac](setup.md#4-add-another-mac). Check both names appear under **My Macs**. Rename one, close the app and reopen it. The name should persist locally.
3. Choose a display on the first Mac. Use **… → Switch Mac** to connect to the second. Check that it shows the correct desktop, apps and monitors. Switch back and check the original display selection.
4. While the second Mac is offline, tap it and then tap the first Mac during retries. Wait through the retry interval. The first Mac should remain connected.
5. To test removal on a disposable pairing, choose **Forget Mac** and cancel first. Then confirm, relaunch and check the other Mac is still available.

## On-screen keyboard

1. Open **Keyboard** in portrait on iPhone and landscape on iPad. Verify that the middle letter row is centered. Type with each Shift key, then tap a lowercase letter. Check that **⌫** at the top right deletes one character, repeats while held and stops on release. Verify **Return** at the bottom right.
2. Tap **123** and try the digits, slash, semicolon and right Shift with 4. Check **#+=** for symbols and **ABC** to return. Delete and Return should stay in place across pages.
3. Slide across several keys. The Mac pointer should move without typing. Switch to **Trackpad**, tap once to click at the pointer, then return to the keyboard.

## iPad keyboard

1. Connect a physical keyboard and open a disposable document on the selected Mac display. Click the document with the trackpad. Type lowercase, uppercase and punctuation, then check Return, Tab, Backspace and held arrow keys.
2. Select text with Shift and the arrow keys. Check Command-C, Command-V and Command-Z operate on the Mac once per press. Hide the touch keyboard and repeat.
3. Open **… → Type or dictate**. Type locally and cancel. The Mac document should stay unchanged. Resume typing on the desktop without reconnecting.
4. Switch displays, background the app or disconnect while holding an arrow. Repeats must stop. No keystrokes should reach the next desktop until a fresh key press.
5. With the device connected, `bin/phone-status "$DEVICE_ID"` reports `keyboardReady=true` when the remote view has keyboard focus. This flag measures focus only. No key contents go into status reports.
6. With a window focused on the selected display, press **⌥ Space** once. Verify that Mac Spotlight opens once. Dismiss it with Escape. Try **⌥ Tab** and **⇧ ⌥ Tab**. Check that the remote Mac changes apps and the iPad stays in PocketDesk.
7. Disable **… → Shortcuts → Use Option shortcuts**, reconnect and verify the setting persists. Confirm that Option-Space and Option-Tab now send Option to the Mac. Re-enable it, open **Type or dictate** and verify its keys stay local. Check plain Space and Option-Left in both modes.

## Magic Keyboard on iPad

1. Connect with a physical keyboard attached. The quick bar should show **Show keyboard**. Check `physicalKeyboard=true`, `touchKeysHidden=true` and `keyboardReady=true` with `bin/phone-status`. Tap the keyboard button to show the keys, then rotate. The keys should stay visible. Tap again to hide them.
2. While attached, open and close the touch pad. The keyboard should stay hidden. Tap **Keyboard** from the touch pad to bring up the keys. Detach and reconnect the hardware and check that the layout resets each time.
3. On a disposable document, click and immediately drag to select text, then try holding **Option** and sliding two fingers without clicking. Check for a single release at lift-off, cancellation, rotation or disconnection. Try the same over a black margin. It should leave the pointer alone.
4. On a Mac with two desktops and standard Mission Control keyboard shortcuts, hold **Control** while swiping horizontally with two fingers. Each swipe should switch a single desktop. Try the opposite direction, then verify vertical scrolling, unmodified horizontal scrolling, and the **Previous desktop** and **Next desktop** actions.
5. Enable **… → Magic Keyboard → Mac gestures** and close the sheet. Check that keyboard focus returns and that each two-finger sideways swipe over the Mac switches one desktop without holding any key. Try a long swipe in each direction, short vertical scrolls, a diagonal continuation of a vertical scroll, and swipes over the app icons. Only the two intentional sideways swipes over the Mac should change desktops.
6. Tap and release Command twice in quick succession. Check that Mac Spotlight opens once. Dismiss it, then try a single tap, a long hold, Command-C and two taps separated by opening the settings sheet. None should trigger Spotlight. Relaunch the app and verify the mode was saved. Turn it off to restore horizontal scrolling and check that double Command is inactive.
7. Optional on a test iPad with Command and Option swapped in the hardware keyboard settings, enable **I swapped Command and Option in iPad Settings**. Check physical Command-Space, Command-Tab, Command-C and Option-Left. Verify that **Use Option shortcuts** is unavailable, then undo both swaps before testing the original layout again.

## iPad trackpad and quick bar

1. Place two scrollable windows side by side. Hover over the second window with a trackpad and scroll vertically with two fingers, then horizontally in a wide document. Check that the hovered window scrolls without a click. Repeat after zooming. Scrolling over the black margins should leave the Mac alone.
2. Switch to the touch pad and scroll over it with the trackpad. The Mac pointer should stay where it was. Check that a touch drag, two-finger tap, pinch and physical keyboard still work.
3. Open **… → Customize Quick Bar**. Pin **Lock Screen**, remove **Fit window** and **Switch display**, and drag an action to the top. Verify the order and the remaining controls without activating Lock Screen. Open **…** to reach the hidden tools.
4. Hide the touch keyboard and collapse the pinned apps with **‹**. Relaunch and connect. Check that the layout persisted, expand with **›**, then switch apps. Turn off **Pin app icons** and check that icons only appear with the touch keyboard.
5. Pin enough actions to overflow in a narrow window. Scroll the actions and the icons independently. Remove every pinned action, hide Disconnect and use **… → Customize Quick Bar → Restore defaults**. Confirm the keyboard regains focus after dismissing the sheet.
