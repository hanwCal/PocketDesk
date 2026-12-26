# Testing PocketDesk

## Local checks

Run `bin/check` from the project root on a Mac with Xcode installed. It checks shell syntax, type-checks the Mac and mobile targets, and exercises display geometry, command permissions, sleep confirmation and ordered messages with disposable keys. It does not start a remote session.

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
| `.build/probe --handoff` | The test client takes over. Tap **Connect** on a paired device within 45 seconds. The test client reports that it yielded to the device. |
| `.build/files` | A generated file makes a round trip through the transfer directory. The test checks duplicate handling and removes its test file. |
| `.build/DisplayProbe.app/Contents/MacOS/DisplayProbe` | A temporary test window moves to each connected display. It returns to the original position when the session ends. |

For a manual check, open **… → Switch app** while the desktop is changing. The menu should stay in place until you make a selection. Open **System Action → Sleep Mac** and tap **Cancel**. The Mac should stay awake and the session should remain connected.
