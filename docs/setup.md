# Set up PocketDesk

Use Macs you administer and an iPhone or iPad you trust. Each paired device can see the desktop and control the signed-in Mac account. Start with one Mac, then [add other Macs](#4-add-another-mac) to the same app. Repeat the client step for each additional iPhone or iPad.

## What you need

- A Mac running macOS 26 or later with Xcode 27.3 (or an equivalent toolchain with the iOS 27.1+ SDK), its command-line tools and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
- An iPhone or iPad running iOS or iPadOS 26 or later. Enable Developer Mode, connect the device by USB and trust the Mac.
- An Apple development team configured in Xcode and an Apple Development signing identity available in Keychain.
- A DNS name, a TLS reverse proxy with WebSocket support, and an SSH account on the relay that permits loopback remote forwarding. The example uses Caddy.

Run the `bin/` commands from the project root on the Mac. The example names below are placeholders. Use your own DNS name, SSH alias, team ID, app identifier and device ID. Keep these values out of version control.

## 1. Route one WebSocket endpoint

```text
iPhone / iPad
    │  wss://desk.example.com/pocketdesk/v1
    ▼
HTTPS reverse proxy  ──►  127.0.0.1:18894 on the relay
                                   │
                          reverse SSH tunnel
                                   │
                                   ▼
                          127.0.0.1:8894 on the Mac
```

Point the DNS name at your relay. On the relay, adapt [Caddyfile.example](Caddyfile.example) to your domain. The example is a complete site block for a dedicated hostname. If you already serve other routes there, merge only the matcher and its proxy handler. Keep both forwarding ports bound to loopback. Check that the SSH server allows remote forwarding and does not force remote listeners onto public interfaces.

Validate the merged configuration before reloading. For a Caddy service using the standard file location, run these commands on the relay.

```sh
sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
sudo systemctl reload caddy
```

Configure an alias such as `desk-relay` in the Mac's `~/.ssh/config` for your relay account. Verify its host key and arrange key-based login that works without an interactive prompt. For a one-time test, run the following command on the Mac and keep it open through setup.

```sh
ssh -NT -o BatchMode=yes -o ExitOnForwardFailure=yes \
  -R 127.0.0.1:18894:127.0.0.1:8894 desk-relay
```

For a persistent connection, stop that test with Control-C and run `bin/tunnel desk-relay`. This installs and starts a per-user launch agent that restarts SSH if it exits. Use one tunnel per Mac. The optional second argument is the relay's loopback port, which defaults to `18894`.

## 2. Build and start the Mac host

The first run of `bin/check` or `bin/phone-build` fetches the pinned [SwiftTerm release](https://github.com/migueldeicaza/SwiftTerm/tree/v1.21.0) from GitHub. The build checks its revision, caches sources locally and bundles its license with the app. For offline builds, point `SWIFTTERM_SOURCE` at an existing Git checkout of that release. For manual Xcode generation, run `bin/terminal-deps` before `xcodegen generate`.

```sh
bin/check
swift bin/icon.swift
bin/host-build
bin/host-install wss://desk.example.com/pocketdesk/v1
```

If you have multiple signing identities, set `MAC_SIGN_ID` to the specific identity when running `bin/host-build`. The installer puts the host in `~/Applications`. The first installation creates a random pairing key in the current Mac account. The URL must match the relay, including the path.

In **System Settings → Privacy & Security**, enable **Screen & System Audio Recording** and **Accessibility** for **PocketDesk Host**. Reopen the host if requested. Its menu bar item should show **Ready for a paired device**. To start the host each time you log in, run `bin/host-login`.

**Optional terminal access.** Turn on **Allow Terminal** in the PocketDesk Host menu on each Mac where you want a shell. It starts off. Every device holding the pairing key can use this feature during an active control session on the unlocked Mac. The host runs the shell as your user. Turning the option off closes any active shell. Update both the host and mobile app to use Terminal.

## 3. Sign, install and pair each device

Choose a unique reverse-DNS app identifier you can sign. Keep the same identifier and team on upgrades so the app can reuse its Keychain entry. XcodeGen creates the Xcode project locally.

```sh
export POCKETDESK_TEAM='YOUR_TEAM_ID'
export POCKETDESK_BUNDLE_ID='com.example.yourapp.pocketdesk'
xcrun devicectl list devices
```

Choose the **physical** device from the list. Verify its name and identifier before pairing. If needed, open the device in Xcode's Devices and Simulators window and let Xcode finish preparing it. Register the device with your development team before building.

```sh
export DEVICE_ID='YOUR_DEVICE_UDID'
bin/phone-build -allowProvisioningUpdates
bin/phone-install "$DEVICE_ID"
```

Keep the device unlocked. The installer launches the app and requests a connection. On later launches, tap the Mac in **My Macs**. The same build can be installed on another device covered by its provisioning profile. Set `DEVICE_ID` for that device before repeating the install.

The first pairing copies a configuration file into the signed app's container. The app imports it into the device-only Keychain and removes the staging file. If installation is interrupted, reopen the app while unlocked to finish importing. Never send the pairing file to someone else.

## 4. Add another Mac

Keep the first Mac, its key and its existing endpoint unchanged. Each additional Mac needs its own key, exact WebSocket path and free relay port. Every Mac listens locally on `127.0.0.1:8894`.

| Mac | Address used by the app | Tunnel command on that Mac |
| --- | --- | --- |
| First Mac | `wss://desk.example.com/pocketdesk/v1` | `bin/tunnel desk-relay` |
| Studio | `wss://desk.example.com/pocketdesk/v1/studio` | `bin/tunnel desk-relay 18895` |

1. On the relay, merge the second route from [Caddyfile.multi.example](Caddyfile.multi.example) into your site, then validate and reload as in step 1. Pick a different relay port between 1024 and 65535 if `18895` is taken. Change it in both the Caddy route and the tunnel command. The public TLS port is separate. For example, a relay serving TLS on port 8443 uses `wss://desk.example.com:8443/pocketdesk/v1/studio`.
2. On the **second Mac**, configure its own SSH access to the relay, install the build tools and signing identity, then run the following commands. The suffix must be one path segment of up to 63 lowercase letters, digits, hyphens or underscores, starting with a letter or digit.

   ```sh
   bin/tunnel desk-relay 18895
   swift bin/icon.swift
   bin/host-build
   bin/host-install wss://desk.example.com/pocketdesk/v1/studio
   ```

3. Grant the Mac permissions from step 2. Keep the **same signed PocketDesk app** on the phone or tablet. If it predates multi-Mac support, [update it](#updates) once on the original signing Mac with the same team and bundle ID before pairing another host.
4. Disconnect any active session. Plug the unlocked device into the second Mac, trust it, and verify the physical device UDID. Tap **Add Mac** in **My Macs** to see the pairing command with the installed app’s bundle ID.

   ```sh
   xcrun devicectl list devices
   export DEVICE_ID='YOUR_DEVICE_UDID'
   export POCKETDESK_BUNDLE_ID='com.example.yourapp.pocketdesk'
   bin/pair-device "$DEVICE_ID" "$POCKETDESK_BUNDLE_ID"
   ```

The pairing helper copies only this Mac’s pairing file directly into the existing app and launches it. It does not reinstall the app. Let the import finish before pairing the next Mac. Never copy a key between Macs or put one on the relay. The app learns the Mac’s name when it connects.

In **My Macs**, tap a saved Mac to connect. Open its **…** menu and choose **Rename** to give it a local name or **Forget Mac** to remove it from this device. Neither action changes the Mac or any other device.

If the app asks to replace a key at an existing address, choose **Replace pairing** only if you deliberately rotated that Mac’s key. If you meant to add a different Mac, choose **Keep existing** and correct the conflicting route and endpoint. Pairing the same key at a new, unused address updates its saved address.

## Updates

For an existing installation, reuse your signing settings, rebuild the changed targets and run the corresponding update commands.

```sh
bin/host-build
bin/host-install
bin/phone-build -allowProvisioningUpdates
bin/phone-update "$DEVICE_ID"
```

The host keeps its pairing on update. A development build needs signing again when its provisioning profile expires.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| Cannot reach the Mac | Check that the Mac is awake, signed in and online, and access is enabled in the menu bar. Check the endpoint path, TLS certificate and SSH forwarding. The tunnel agent logs to `~/Library/Logs/PocketDeskTunnel.log`. |
| The second Mac fails to connect | Check that each relay port is unique and its Caddy route matches the exact path. The relay port is the second argument to `bin/tunnel`. |
| Pairing helper cannot find the app | Verify the physical device UDID, exact installed bundle ID and Developer Mode. Keep the phone or tablet unlocked and let Xcode finish preparing it on this Mac. |
| Terminal unavailable | Update the Mac host, unlock its screen, check **Allow Terminal** in PocketDesk Host and verify the app has a live desktop with control. Reopen the display picker. |
| Connected but no video | Check Screen Recording access for the installed host, restart it and select a connected display. Practice mode tests the link without sharing your desktop. |
| Video but no input | Check Accessibility for the same host app. |
| Pairing prompt | Unlock the device and tap **Check pairing**. For a new device, use `bin/phone-install`. |
| A window stays on another screen | Leave its full-screen Space on the Mac, then choose the app again. Some apps restrict window placement or size. |
| No volume adjustment | Some external audio outputs have hardware-only controls. |

With the original local build available and the device connected, run `bin/phone-status "$DEVICE_ID"` to see connection flags. Review diagnostic output before sharing it.

## Pausing, changing the endpoint and revoking access

Choose **Pause access** from the Mac menu bar when idle or **Disconnect and pause** in the **LIVE** menu during a session. The pause persists when the host restarts. Paired devices can exchange files in `~/PocketDesk Transfers` even when desktop permissions are off. Pause the host to stop all remote access through PocketDesk.

**Change the address only.** Pause and quit the affected host, update the relay route and tunnel, then run `bin/host-install --change-endpoint wss://desk.example.com/pocketdesk/v1/studio` on that Mac with the new URL. This keeps the existing key. Run `bin/pair-device "$DEVICE_ID" "$POCKETDESK_BUNDLE_ID"` for each trusted device, choose **Resume access** on the Mac and reconnect. An address change does not revoke access.

**Revoke access.** All clients paired to a given Mac share that Mac’s key. After losing a device, repeat this process on every Mac it could access. Pause and quit the host. Delete only `~/Library/Application Support/PocketDesk/pair.json` on that Mac. Run `bin/host-install` with its current endpoint to generate a fresh key. Use `bin/pair-device` on each remaining trusted device, confirm the key replacement and choose **Resume access** on the Mac. Tap the Mac in **My Macs** on each device after resuming. Old pairings will no longer work.

To remove the deployment, quit the host. If installed, unload the two jobs with `launchctl bootout "gui/$(id -u)/org.pocketdesk.tunnel"` and `launchctl bootout "gui/$(id -u)/org.pocketdesk.login"`. Remove their corresponding plists from `~/Library/LaunchAgents`, the host app, the pairing file and the relay route. Keep any documents you want from `~/PocketDesk Transfers`.
