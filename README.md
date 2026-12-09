# quectel-5g-tools

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![CI](https://github.com/vjt/quectel-5g-tools/actions/workflows/ci.yml/badge.svg)](https://github.com/vjt/quectel-5g-tools/actions/workflows/ci.yml)
[![Lua](https://img.shields.io/badge/Lua-5.1-2C2D72.svg?logo=lua)](https://www.lua.org/)
[![OpenWrt](https://img.shields.io/badge/OpenWrt-22.03+-00B5E2.svg)](https://openwrt.org/)
[![GL-X3000](https://img.shields.io/badge/Hardware-GL--X3000-EB2227.svg)](https://sindro.me/posts/2026-04-30-glinet-gl-x3000-vanilla-openwrt-25-12/)

Tools for monitoring, configuring, and *babysitting* Quectel 5G modems
on OpenWrt.

Originally developed for the GL.iNet GL-X3000 (Spitz AX) with the
Quectel RM520N-GL modem and a Poynting XPOL-24 directional antenna,
but the Lua/UCI plumbing isn't device-specific — anything OpenWrt
≥ 22.03 with an RM520N-class modem on `/dev/ttyUSB2` should work.

See [`vjt/openwrt-glinet-x3000`](https://github.com/vjt/openwrt-glinet-x3000)
for a vanilla OpenWrt 25.12 build with these tools baked in (grab the
latest [release](https://github.com/vjt/openwrt-glinet-x3000/releases)
and flash the sysupgrade bin), and
[*GL-X3000 on Vanilla OpenWrt 25.12: Every Pitfall, Documented*](https://sindro.me/posts/2026-04-30-glinet-gl-x3000-vanilla-openwrt-25-12/)
for the migration story.

## Features

Both **NSA and SA** 5G deployments are supported. The two report signal
in different places and in a different field order: NSA carries an LTE
anchor with the NR figures on a `NR5G-NSA` line, while in SA the serving
cell *is* the NR cell and its `AT+QCAINFO` PCC line has no signal fields
at all. The SA values are read from `AT+QENG="servingcell"` and merged
onto the carriers, so LED bars, the watchdog and the Prometheus
collector all see real numbers on either kind of network.

- **5g-info** — one-shot CLI dump of modem state (table or JSON).
- **5g-monitor** — live TUI with colour-coded signal bars and audio
  feedback; useful when aiming a directional antenna.
- **5g-lock** — declarative band / cell locking driven from UCI.
- **5g-led-bars** — procd daemon driving the GL-X3000 panel LEDs from
  the strongest NR carrier's RSRP (falls back to LTE PCC when no NR).
- **5g-watchdog** — procd daemon that detects NSA 5G NR SCG drops via
  AT (`AT+QCAINFO`) and forces a re-attach. Fills a gap that
  ModemManager doesn't cover: when the cell silently stops
  aggregating NR while the LTE master leg stays connected, throughput
  collapses to LTE-only; the watchdog drags the modem back onto NR.
  Recovery is `bearer_reconnect` with exponential backoff, plus
  alerting when the modem stops answering AT at all.
- **at** — small AT-command wrapper.
- **Prometheus exporters** — two collectors for
  `prometheus-node-exporter-lua`: signal/cell metrics and watchdog
  state.

## Quick Start

If you already have a feed serving this package (e.g. via the
[openwrt-builder](https://github.com/vjt/openwrt-builder) flow):

```bash
# OpenWrt 25.12+ (apk)
apk update && apk add quectel-5g-tools
/etc/init.d/5g-led-bars enable && /etc/init.d/5g-led-bars start
/etc/init.d/5g-watchdog enable && /etc/init.d/5g-watchdog start

# OpenWrt ≤ 24.10 (opkg)
opkg update && opkg install quectel-5g-tools
```

Otherwise — try-it-out from the source tree:

```bash
opkg install luaposix          # or: apk add luaposix
git clone https://github.com/vjt/quectel-5g-tools.git
cd quectel-5g-tools
ln -s "$PWD/lua/quectel" /usr/lib/lua/quectel
./bin/5g-info
./bin/5g-monitor
```

![5g-info screenshot](doc/5g-info.png)

![5g-monitor screenshot](doc/5g-monitor.png)

## Installation

### Via package (recommended)

Build with [openwrt-builder](https://github.com/vjt/openwrt-builder)
or any OpenWrt SDK that points at `openwrt/quectel-5g-tools/Makefile`
in this repo. The package bakes in:

- the Lua library and CLI binaries
- both Prometheus collectors
- procd init scripts for `5g-led-bars` and `5g-watchdog`
- a UCI config skeleton at `/etc/config/quectel`
- a `mm-ignore-tty` list (see "ModemManager coexistence" below)

The package depends on `lua`, `luaposix`, `libuci-lua`, and
`modemmanager` (the watchdog drives the modem via `mmcli`).

### Manual install

```bash
# Install Lua library
rm -f /usr/lib/lua/quectel
cp -r lua/quectel /usr/lib/lua/

# Install CLI tools (rename `at` to `quectel-at` to avoid colliding
# with busybox's `at`)
cp bin/5g-info bin/5g-monitor bin/5g-led-bars bin/5g-watchdog \
   bin/5g-lock bin/modem-debug /usr/bin/
cp bin/at /usr/bin/quectel-at

# Install Prometheus collectors (optional)
cp lua/prometheus-collectors/*.lua /usr/lib/lua/prometheus-collectors/

# Install procd init scripts (optional, for the daemons)
cp etc/init.d/5g-led-bars etc/init.d/5g-watchdog /etc/init.d/
chmod +x /etc/init.d/5g-led-bars /etc/init.d/5g-watchdog

# Install UCI config (only the first time — preserves existing config
# on upgrades when shipped via package)
cp config/quectel.uci /etc/config/quectel
```

A ready-to-use Grafana dashboard (provided you have already set up
metrics exporting to Prometheus or VictoriaMetrics) is [available here](https://grafana.com/grafana/dashboards/24835)
(ID `24835`).

The dashboard is built from code by `grafana/generate.py` so the
layout, queries and thresholds stay versioned alongside the metrics
they consume — see [`grafana/README.md`](grafana/README.md). The
generated JSON lives in [`grafana/quectel-5g-monitor.json`](grafana/quectel-5g-monitor.json).

Obligatory screenshot:

![Grafana dashboard screenshot](doc/dashboard.png)

## Usage

### 5g-info

Display modem information:

```bash
5g-info                    # Full info with colors
5g-info --json             # JSON output
5g-info --section serving  # Only serving cell
5g-info --no-color         # Plain text
```

### 5g-monitor

Real-time monitoring with ANSI TUI:

```bash
5g-monitor                 # Start monitor
5g-monitor --interval 2    # 2-second refresh
5g-monitor --no-beep       # Disable audio feedback
```

Press Ctrl+C to quit.

### Band and cell locking

Set band locks with `5g-lock`; it applies them through ModemManager and
stores them in UCI:

```bash
5g-lock --lte-bands=1,3,7,20 --nr-bands=78
5g-lock --lte-bands=all                    # no LTE restriction
```

ModemManager takes one NR list for both SA and NSA; 3G bands are left
as they are. A band list that leaves a locked cell outside it is
refused: drop the cell from the lock first. luci-app-modemctl's
Bands page goes through the same command when quectel-5g-tools is
installed.

Configure cell locks (optional):

```bash
uci add_list quectel.modem.lte_cells='275,280'       # earfcn,pci
uci add_list quectel.modem.nr5g_cells='920,648768,15,78'  # pci,arfcn,scs,band
uci commit quectel
```

Then apply:

```bash
5g-lock                    # Show the configured locks and the modem's
5g-lock --apply            # Apply bands and cell locks from UCI config
5g-lock --reset            # Every band, no cell lock (UCI untouched)
5g-lock --wait=30 --apply  # Wait 30s then apply (for boot scripts)
```

The `--apply` command is declarative: it makes the modem match the UCI
config exactly, and leaves alone what already matches. It exits non-zero
if anything failed. The modem forgets cell locks at reboot;
`5g-cell-lock` re-applies bands and cells at boot, with `--verify`.

With `--verify`, `5g-lock` watches the bearer interface after applying a
cell lock, LTE or 5G NR, and clears every configured cell lock if no
service comes up within `lock_verify_seconds` (120); up to 1.11.x only
LTE locks were verified and cleared. The lists that failed are recorded
in `/etc/5g-cell-lock.failed` together with the SIM's operator, and are
not applied again on that operator until they are edited. Up to 1.11.x the
marker held the list alone: such a marker never matches, so the first
boot after the upgrade tries the list once more.

**Dual-SIM routers.** The locks are the modem's, not a SIM's. Band lists
stay in the modem across a SIM switch, with or without these tools, so a
SIM on another operator needs its bands in the list. A cell lock names
cells of one operator's network: it is applied only on the operator in
`quectel.modem.cell_lock_operator` (MCC+MNC), and cleared on a SIM of any
other. When the option is unset, `--apply --verify` (at boot, and after a
SIM switch from luci-app-modemctl) records the SIM's operator there the
first time service comes up with the lock in force. With
`lock_verify_seconds` 0 nothing is recorded: set it by hand. To move the
lock to another operator, set the option to that operator, or delete it
to record it again.

Up to 1.10.x bands were set over AT and applied at boot only with an
LTE cell lock configured; band lists without one sat unused (the default
config shipped LTE 1/3/7/20 and n78). From 1.11.0 band lists are always
applied at boot, so on upgrade lists that never were are removed from
the config and logged. The modem keeps its current bands.

### AT commands

The wrapper installs as `quectel-at` (renamed to avoid colliding
with busybox's `at`):

```bash
quectel-at                          # Run default info commands
quectel-at ATI                      # Single command
quectel-at AT+CSQ 'AT+CREG?'        # Multiple commands
```

### 5g-led-bars

procd daemon that drives the GL-X3000 panel LEDs from the strongest
NR carrier's RSRP (falls back to LTE PCC RSRP when no NR is
attached). The init script reasserts the LEDs' kernel trigger to
`none` so the netdev trigger doesn't fight the daemon's brightness
writes.

Tunables in `/etc/config/quectel` under `config led_bars 'led_bars'`:

| Option | Default | Description |
|---|---|---|
| `enabled` | `1` | Master switch — set to `0` to keep the package installed but skip starting the daemon. |
| `interval` | `10` | Poll interval in seconds. The reads come from the same AT serial port the rest of the toolkit uses, so don't poll faster than `5g-monitor` would. |

### 5g-watchdog

procd daemon that detects NSA 5G NR Secondary Cell Group (SCG) drops
and forces the modem to re-attach. Targets a real failure mode on
the RM520N: the cell can stop adding the NR leg while the LTE master
stays connected, so the bearer keeps working but throughput collapses
to LTE-only. ModemManager has no policy hook for "I expected NSA
aggregation and didn't get it" — this daemon fills that gap.

Detection reads `AT+QCAINFO` via the shared AT serial port and treats
NR as attached iff at least one reported carrier has rat=`5g`. The
`mmcli` registration surface (`access-technologies`) lies during SCG
drops and is unsafe to trust — see `feedback_nr_recovery_bearer_reconnect`
in the project memory for the rationale.

Recovery is a single action, **bearer_reconnect** — `ifdown <wwan>`,
poll `ifstatus` until `up=false && pending=false`, then `ifup <wwan>`.
That forces a fresh PDU session so the cell adds the SCG, and it works
in the real-world case where the modem's NAS re-attaches but the
existing bearer keeps a stale "no SCG" state.

netifd drops an interface's autostart on `ifdown`, so the watchdog owns
bringing it back: a failing `ifdown` or `ifup` is retried (3 attempts,
5 s apart), a slow teardown still gets its `ifup` after 30 s, and an
`ifup` that keeps failing is retried every poll, with a Telegram alert,
until the interface is up again.

There used to be a cheaper first stage, `mode_toggle`
(`mmcli --set-allowed-modes='4g'` then restore). It was removed in
1.7.0: on 2026-08-12 a `mode_toggle` wedged the RM520N's USB-side AT
server. The PCIe/MHI data path was unaffected, so the link looked
perfectly healthy while every AT consumer — this watchdog included —
went blind for 20 days. Only a host reboot cleared it; USB
re-enumeration and a `5G_reset` GPIO pulse both failed, and the GPIO
pulse additionally wedged PCIe with an AER `CmpltTO` storm. Lifetime
counters at that point stood at 99 `mode_toggle` vs 49
`bearer_reconnect`, with `bearer_reconnect` doing the actual
recovering. A recovery action that can brick the sensor it depends on
is a bad trade at any success rate.

A cycle that attaches NR is a success; otherwise it bumps the
consecutive-failed counter. Cooldown between cycles backs off
exponentially (300 s → 1800 s cap) on failures and resets on success.

**AT-probe health is tracked separately from modem health.** A failed
probe means *we could not measure*, which is not the same as *NR is
down*, and the two must never be conflated. While the probe is failing
the watchdog freezes the last known carrier figures and publishes
`probe_ok=0` rather than zeroing them — zeroes render on a dashboard
as a confident, and entirely fictional, NR outage. Alert on
`quectel_watchdog_probe_ok`.

Tunables in `/etc/config/quectel` under `config watchdog 'watchdog'`:

| Option | Default | Description |
|---|---|---|
| `enabled` | `1` | Master switch. |
| `poll_interval` | `60` | Seconds between probes. |
| `degraded_samples` | `3` | Consecutive degraded probes (default ≈ 3 min) required before action. Filters out NSA SCG flicker during mobility. |
| `recovery_wait_seconds` | `180` | Seconds to wait after a recovery action before re-checking NR-attached. |
| `cooldown_ok` | `300` | Cooldown after a successful recovery cycle. |
| `cooldown_fail` | `300` | Starting cooldown after a failed cycle; doubles each consecutive failure. |
| `cooldown_fail_max` | `1800` | Hard cap for the exponential backoff. |
| `bearer_iface` | `wwan` | netifd interface to bounce during recovery. |
| `alert_after_failed` | `0` | Send Telegram alert after N consecutive failed cycles (0 = off). |
| `alert_detach_seconds` | `0` | Send Telegram alert when NR has been detached for this many seconds (0 = off). |
| `alert_probe_fail_seconds` | `900` | Send Telegram alert when the modem has not answered AT for this long (0 = off). On by default — a mute AT port is invisible from the outside. |
| `at_mute_reboot_seconds` | `1800` | Reboot the router when AT has been mute this long **and** `bearer_iface` is down (0 = off). A mute port with a working bearer costs telemetry, not connectivity, and does not justify dropping every client — the alert covers that case. A host reboot is the only known fix for this failure mode. |
| `reboot_min_interval_seconds` | `86400` | Never auto-reboot more than once per window. Stamped in `/etc/5g-watchdog.last-reboot` so it survives the reboot it records. |
| `reboot_boot_grace_seconds` | `900` | Never auto-reboot within this long of coming up. With the above, stops a mute-from-boot modem causing a reboot loop. |
| `telegram_token` | (empty) | Bot token; empty disables Telegram alerts entirely. |
| `telegram_chat` | (empty) | Target chat id (string, supports negative supergroup ids). |

State is published every poll to `/var/run/5g-watchdog.state` (a flat
`key=value` file) — that's what the Prometheus collector reads. Logs
go to syslog (`logread | grep 5g-watchdog`) on every transition, plus
a heartbeat on each degraded sample so progress toward the threshold
is visible.

### ModemManager coexistence

When the package is installed alongside ModemManager (the default on
OpenWrt 25.12 with this toolkit's deps), `/etc/modemmanager/ignore-tty`
lists `/dev/ttyUSB0..3`, and a patched MM tty-hotplug script
(`/etc/hotplug.d/tty/25-modemmanager-tty`, shipped by the OpenWrt
fork at [vjt/openwrt](https://github.com/vjt/openwrt)) honours that
list. That keeps the four Quectel USB AT/DIAG/NMEA/AT2 ports out of
MM's hands so `5g-info`, `5g-monitor`, `5g-lock` and `5g-led-bars`
can drive them directly. MM still owns the WWAN net interface,
QMI/MBIM control channel, and bearer lifecycle.

`5g-watchdog` deliberately does *not* touch the AT bus — it uses
`mmcli` for both detection and recovery so it's MM-aware end to end.

## Prometheus Metrics

Install the collectors to `/usr/lib/lua/prometheus-collectors/`
(both `quectel.lua` and `quectel-watchdog.lua`) and they will be
picked up by `prometheus-node-exporter-lua` automatically.

### Signal & cell metrics (`quectel.lua`)

| Metric | Labels | Description |
|--------|--------|-------------|
| modem_cell_state | role, technology, band, pci, enodeb, cell_id | Connected cells (1=active) |
| modem_signal_rsrp_dbm | role, technology, band, pci | Signal strength |
| modem_signal_rsrq_db | role, technology, band, pci | Signal quality |
| modem_signal_sinr_db | role, technology, band, pci | SINR |
| modem_frequency_mhz | role, technology, band, pci | Carrier frequency |
| modem_bandwidth_mhz | role, technology, band, pci, direction | Bandwidth |
| modem_operator_info | mcc, mnc | 1 per scrape; PLMN from the LTE serving cell. Join via `* on() group_left(mcc, mnc)` to derive the network code for ENB-locator links. |

Label values:
- `role`: `pcc` (primary), `scc` (secondary), `nsa` (5G non-standalone)
- `technology`: `lte` or `5g`
- `band`: e.g., `B1`, `B3`, `n78`
- `direction`: `dl` (downlink) or `ul` (uplink)

### Watchdog metrics (`quectel-watchdog.lua`)

| Metric | Labels | Description |
|--------|--------|-------------|
| quectel_watchdog_nr_attached | — | 1 if NR is currently aggregated, 0 if SCG dropped. |
| quectel_watchdog_nr_carriers | — | Count of NR carriers reported by `AT+QCAINFO`. |
| quectel_watchdog_lte_carriers | — | Count of LTE carriers (PCC + SCCs). |
| quectel_watchdog_nr_capable | — | 1 if `5g` is in the modem's current allowed-modes. |
| quectel_watchdog_connected | — | 1 if `mmcli` reports `state=connected`. |
| quectel_watchdog_consecutive_degraded_samples | — | Consecutive polls with NR missing. Resets on recovery. |
| quectel_watchdog_actions_total | stage=`bearer_reconnect` | Cumulative recovery actions taken. |
| quectel_watchdog_probe_ok | | 1 when the last AT probe succeeded, 0 when the modem is unreachable. **The carrier gauges are last-known-good, not live, whenever this is 0** — alert on this. |
| quectel_watchdog_probe_failing_since_timestamp_seconds | | Unix ts of the first failure in the current run of probe failures (0 = healthy). |
| quectel_watchdog_last_good_probe_timestamp_seconds | | Unix ts of the last successful probe. |
| quectel_watchdog_last_action_timestamp_seconds | — | Unix ts of the most recent recovery action. |
| quectel_watchdog_cooldown_until_timestamp_seconds | — | Unix ts when the current cooldown expires. |
| quectel_watchdog_last_recovery_duration_seconds | — | Seconds between the last action and NR re-attaching (or `recovery_wait_seconds + 1` if it didn't). |
| quectel_watchdog_consecutive_failed_actions | — | Recovery cycles that failed in a row. Drives the exponential backoff. |
| quectel_watchdog_nr_detached_since_timestamp_seconds | — | Unix ts NR went detached (0 while attached). |
| quectel_watchdog_alerted_failed | — | 1 once `alert_after_failed` Telegram alert has fired; resets on recovery. |
| quectel_watchdog_alerted_detach_long | — | 1 once `alert_detach_seconds` Telegram alert has fired; resets on recovery. |
| quectel_watchdog_updated_timestamp_seconds | — | Unix ts of the last state-file update — alert if it stops moving. |

Suggested alert rules:

- `quectel_watchdog_nr_attached == 0 for 10m` — NR has been gone
  long enough that the daemon should have acted.
- `quectel_watchdog_consecutive_failed_actions >= 3` — multiple
  recovery cycles failed; likely an RF coverage issue, not software.
- `time() - quectel_watchdog_updated_timestamp_seconds > 300` —
  watchdog daemon has stalled or crashed.

## Configuration

UCI config: `/etc/config/quectel`

```
config modem 'modem'
    option device '/dev/ttyUSB2'
    option timeout '2'
    option refresh_interval '5'
    option beeps_enabled '1'
    # Band locks (no list = every band; 5g-lock --lte-bands= sets them)
    # list lte_bands '1'
    # list nr5g_bands '78'
    # Cell locks (optional, re-applied at boot by 5g-cell-lock)
    # list lte_cells '275,280'            # earfcn,pci
    # list nr5g_cells '920,648768,15,78'  # pci,arfcn,scs,band
    # option cell_lock_operator '22201'   # MCC+MNC the cell lock is for

config led_bars 'led_bars'
    option enabled '1'
    option interval '10'

config watchdog 'watchdog'
    option enabled '1'
    option poll_interval '60'
    option degraded_samples '3'
    option recovery_wait_seconds '180'
    option cooldown_ok '300'
    option cooldown_fail '300'
    option cooldown_fail_max '1800'
    option bearer_iface 'wwan'
    option alert_after_failed '0'
    option alert_detach_seconds '0'
    # option telegram_token '...'
    # option telegram_chat '-100...'
```

## Signal Quality Thresholds

| Metric | Excellent | Good | Fair | Poor |
|--------|-----------|------|------|------|
| RSRP   | > -80 dBm | > -90 dBm | > -100 dBm | < -100 dBm |
| RSRQ   | > -10 dB  | > -12 dB  | > -15 dB   | < -15 dB   |
| SINR   | > 20 dB   | > 13 dB   | > 0 dB     | < 0 dB     |

## Project Structure

```
.
├── lua/
│   ├── quectel/                       # Core Lua library
│   │   ├── init.lua                   # Main API and config loading
│   │   ├── modem.lua                  # Serial communication
│   │   ├── parser.lua                 # AT response parsing
│   │   ├── display.lua                # Terminal output formatting
│   │   ├── frequency.lua              # EARFCN/ARFCN → MHz conversion
│   │   ├── thresholds.lua             # Signal quality thresholds
│   │   ├── uci.lua                    # UCI accessor (libuci-lua)
│   │   └── utils.lua                  # Shared utilities (sleep, etc.)
│   └── prometheus-collectors/
│       ├── quectel.lua                # Signal/cell exporter
│       └── quectel-watchdog.lua       # Watchdog state exporter
├── bin/                               # Tools and daemons
│   ├── 5g-info                        # One-shot info display
│   ├── 5g-monitor                     # Real-time TUI monitor
│   ├── 5g-lock                        # Band and cell locking utility
│   ├── 5g-led-bars                    # GL-X3000 LED bars daemon
│   ├── 5g-watchdog                    # NSA NR SCG re-attach daemon
│   ├── at                             # AT command wrapper (→ quectel-at)
│   └── modem-debug                    # Debug info collection
├── etc/
│   ├── init.d/                        # procd init scripts (led-bars, watchdog)
│   └── uci-defaults/                  # First-boot UCI seed scripts
├── config/
│   ├── quectel.uci                    # UCI config template
│   └── mm-ignore-tty                  # Ports the patched MM should skip
├── tests/                             # Lua unit tests
├── doc/                               # Screenshots and reference PDFs
├── grafana/                           # Dashboard generator (Python + grafanalib)
│   ├── generate.py                    # Builds quectel-5g-monitor.json
│   └── quectel-5g-monitor.json        # Generated dashboard (checked in)
├── openwrt/quectel-5g-tools/          # OpenWrt package Makefile
└── legacy/                            # Python implementation (archived)
```

## Dependencies

- **lua**, **luaposix**, **libuci-lua** — runtime for the Lua tools.
- **modemmanager** — required by `5g-watchdog`; also the supported
  bearer manager on OpenWrt 25.12 (replaces `umbim` + the stock
  `wwan` watchdog).
- **prometheus-node-exporter-lua** — optional, for the two metric
  collectors.

## License

MIT
