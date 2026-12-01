<p align="center"><img src="assets/icon-1024.png" width="160" alt="FritzMeter icon"></p>

# FritzMeter

A tiny macOS menu bar app that shows the **live internet upload and download rate of your FRITZ!Box** — the traffic of your whole network, not just your Mac. Think MenuMeters or iStat Menus, but for the router.

```
 0.32 ↑
 15.7 ↓
```

- Two-line readout in **Mbit/s or MB/s**, refreshed every 1–30 seconds
- Configurable colors: download, upload, and a warning color when the line is more than 80 % busy
- **Alerts:** a macOS notification when download or upload stays above your threshold for a chosen time (once per crossing, re-armed below 90 %)
- Menu with current rates, your line's maximum speed, a link to the FRITZ!Box UI and "Launch at Login"
- Single Swift file, no dependencies, universal binary (Apple silicon and Intel)

## How it works

FritzMeter polls the router on port 49000:

1. **Without login (default):** UPnP IGD `WANCommonInterfaceConfig#GetAddonInfos`, which returns the current byte rates. This needs *Home Network → Network → Network Settings → "Transmit status information over UPnP"* to be enabled on the box (it usually is).
2. **With username/password:** if UPnP status is disabled, it falls back to TR-064 (HTTP digest auth) and computes the rate from the byte counters. The password is stored in the macOS keychain.

The FRITZ!Box updates these values about every 2–3 seconds, so refreshing faster than that won't show more detail.

## Install

Requires macOS 13 or later and the Xcode command line tools (`xcode-select --install`).

```sh
git clone https://github.com/CR34L/FritzMeter.git
cd FritzMeter
./build.sh
```

`build.sh` compiles a universal app, signs it ad hoc, copies it to `~/Applications/FritzMeter.app` and starts it. On first start the settings window opens; enter your box address (`fritz.box` or e.g. `192.168.178.1`) and click **Test**.

### Local network permission

macOS asks whether FritzMeter may access devices on your local network. Click **Allow**, otherwise it shows `–` and the menu says *FRITZ!Box not reachable*. You can change this later in *System Settings → Privacy & Security → Local Network*.

If you enable alerts, macOS also asks for permission to show notifications.

Because the app is signed ad hoc, macOS treats every rebuild as a new app and asks again.

## Not affiliated with AVM

FRITZ!Box is a trademark of AVM GmbH. This project is not affiliated with or endorsed by AVM.

## License

MIT
