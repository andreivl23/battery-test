# Battery test

A standalone Bash tool for unattended laptop battery runtime testing from an
andRaser live USB. Start on AC power, unplug power, and let the laptop run until
it shuts down. Read saved results after reconnecting power.

This tool is maintained separately from andRaser. It uses andRaser's existing
writable USB mounts and custom-script launcher; it does not modify andRaser,
mount disks itself, or require an image rebuild. Keep development changes in
this folder. Do not add references to the andRaser repository or commit/push
this tool there.

## Using it with andRaser

Copy `battery-test.sh` to the USB's custom-script directory:

| USB layout | Path on the USB | Mounted path in the live system |
| --- | --- | --- |
| Prepared andRaser USB (`ANDR_FILES`) | `/scripts` | `/mnt/andraser-files/scripts` |
| Ventoy | `/andraser/scripts` | `/mnt/ventoy/andraser/scripts` |

In andRaser, open **Advanced tools -> Run custom script**, select
`battery-test.sh`, and choose **Start battery test**. The launch screen shows current charge, battery health (full/design), reported
capacities, and cycle count for each battery. Accept the suggested laptop serial
number as the run ID with Enter, or supply another ID such as `LAPTOP-42`.
Then unplug AC power when ready.
A large ASCII timer counts from the first observed discharge, usually just after
the charging cable is unplugged. It updates every second alongside battery
statistics, power in watts, and projected time remaining.
Stop early with Ctrl+C, or leave the laptop running until power loss.

The script creates a unique `battery-test-ID-*.csv` beside itself. The ID is also
stored in each CSV row and shown in the timer and results. Relaunch it and
choose **Read previous results** to see the last complete reading for each
battery in each saved run. Results display elapsed time as hours, minutes, and
seconds, plus one stat per line for estimated and reported capacity and battery
health. CSV files can also be read from the writable USB
partition on Windows. Results are stored separately from andRaser audit logs.

Keep the lid open and ensure the machine stays awake. This is an idle-runtime
test: the script does not generate load or change suspend, display, lid, or
critical-battery policies. Firmware or OS shutdown can end the test before the
battery is completely empty.

## Command line

```bash
# Interactive start/results menu
bash battery-test.sh

# Start immediately, with a 30-second sampling interval
bash battery-test.sh --start --id LAPTOP-42 --interval 30

# Save to an existing persistent directory
bash battery-test.sh --start --id LAPTOP-42 --output-dir /mnt/andraser-files/logs

# Read tests saved in that directory
bash battery-test.sh --results --output-dir /mnt/andraser-files/logs

bash battery-test.sh --help
```

The default sample interval is 10 seconds; `--interval` accepts integer values
from 1 to 3600. Without an explicit action, interactive input opens the menu;
non-interactive input starts logging. The ID defaults to the system serial from
`/sys/class/dmi/id/product_serial`. Interactive launches offer this as a prompt
default; non-interactive launches use it automatically. `--id` overrides it.
If the serial is missing, unreadable, or a known placeholder, a manual ID is
required. Serial characters unsuitable for filenames become underscores; the
default is limited to 64 characters. IDs must be 1-64 characters, start with a letter or
digit, and contain only ASCII letters, digits, dots, underscores, or hyphens.
Repeated IDs are allowed; timestamps and random filename suffixes distinguish
runs. Reading results does not require an ID. Output directories must already exist
and be writable. No root access is needed if the readings and output directory
are accessible to the current user.

The default output directory is the script's directory. RAM-backed and live-image
filesystem types are refused by default. An explicit `--output-dir` bypasses
that filesystem-type check: select persistent storage to retain results after
shutdown.

## Readings and interpretation

Each CSV sample contains one row per detected battery:

- Run ID, nominal battery voltage where available, UTC timestamp, and elapsed
  seconds since the first observed `Discharging` status. The two existing time
  columns are retained for CSV compatibility and contain the same value.
- Battery name, status, percentage, and instantaneous power in watts.
- Available raw energy readings in micro-watt-hours, charge readings in
  micro-amp-hours, voltage in microvolts, and current in microamps.

Missing or unsupported numeric readings remain blank. Power uses `power_now`
when available, otherwise `current_now * voltage_now`. It describes battery-side
power rather than wall consumption. Results integrate those readings to estimate
discharged energy, as described below.
The timer starts when any battery first reports `Discharging`, within
approximately one sampling interval of unplugging. It continues if AC power is
reconnected. Before discharge is detected, the live timer shows that it is
waiting for the charging cable to be unplugged.

### Live statistics

Health is the system-reported full capacity divided by design capacity, using
energy attributes or, for charge-only batteries, charge attributes. This is a
reported wear indicator, separate from the capacity estimated from a test.
Missing values display as unavailable; no firmware health rating is inferred.

Projected time remaining is remaining energy divided by current battery power.
Charge-only batteries use remaining charge times instantaneous voltage. It is
shown only while discharging with positive power and usable remaining-energy
readings. It estimates time to empty at the present rate, not the exact shutdown
time; changing load and firmware reserve affect it. Statistics refresh every
second in the live terminal view. Predictions are separate for each battery,
not a combined laptop runtime. They are not added to the CSV schema.

### Estimated versus reported capacity

Previous results show estimated full capacity in Wh and as a percentage of
system-reported design capacity, beside the system-reported full and design
capacities. The sampled discharged energy is used to calculate the estimate and
is not shown separately.
For example, 12 Wh delivered over a 20-percentage-point drop estimates a full
capacity of 60 Wh. This accounts for differing laptop power consumption instead
of comparing runtime alone.

Discharged energy is calculated by trapezoidal integration: average the power
at consecutive samples, multiply by elapsed hours, and sum. Full capacity is
that energy multiplied by `100 / percentage-point drop`. Estimates require a
continuous discharge segment with valid power and percentage readings and at
least a 10-percentage-point drop. Charging, missing readings, percentage rises,
or non-increasing timestamps break a segment. The segment with the largest
eligible percentage drop supplies the estimate. Calculations are separate for
each battery.

This is a sensor-based estimate, not an independent laboratory measurement.
Percentage rounding, sensor errors, sparse sampling, and shutdown reserve affect
accuracy. A larger observed drop is more useful; small or incomplete tests show
an unavailable estimate. Missing power readings cannot be replaced by runtime
alone. Energy is calculated when reading results from the flushed CSV samples,
so abrupt shutdown does not require a final summary write.

System-reported energy capacities are converted from micro-watt-hours to Wh.
Charge-only batteries use charge capacity times `voltage_min_design` to estimate
reported Wh; without nominal voltage they display mAh instead. Instantaneous
voltage is not used to convert full/design charge capacity. Older 15-column CSV
files remain readable and are labeled `legacy (no ID)`; new files append ID and
nominal voltage columns to the original schema.

The header and every sample are flushed with `sync -f`. Abrupt power loss can
still lose the latest sample or damage an exFAT filesystem. Use the last complete
row as an approximate runtime endpoint; the script cannot record the exact
instant power disappears. The results reader ignores incomplete rows. Sampling
and filesystem writes add some overhead to the measured runtime.

## Development context for agents

Files:

- `battery-test.sh`: standalone implementation, CLI, menu, timer, CSV logger,
  and previous-results reader.
- `test/battery_test.bats`: regression tests using disposable files and mocked
  commands. No real battery discharge or storage-device operations are needed.

Runtime requirements are Linux, Bash, coreutils (including `sync -f` and `fold`), `awk`,
and `findmnt` from util-linux, plus `/sys/class/power_supply` and `/proc/uptime`.
These tools are available in the andRaser live environment.

Install development tools on Debian:

```bash
sudo apt-get install --no-install-recommends ripgrep shellcheck shfmt bats
```

Run focused verification from this folder:

```bash
bash -n battery-test.sh
shellcheck battery-test.sh
shfmt -d -i 2 -ci battery-test.sh
bats test/battery_test.bats
```

Tests override the input roots with `ANDRASER_BATTERY_SYS_ROOT` and
`ANDRASER_BATTERY_PROC_ROOT`. They use a mocked `sleep` to end the continuous
logger and a mocked `sync` to check flushing. Tests cover serial-number defaults and placeholder fallback, launch health
statistics, runtime predictions and unavailable readings, short result lines,
run ID prompting, validation and storage, integration of variable
power draw and multiple batteries, interruptions and missing readings, legacy
results and nominal-voltage conversion, as well as power readings,
current/voltage fallback, invalid options and absent batteries, refusal of a
RAM-backed default directory, previous results with a torn final row, and the
start/discharge timers. A terminal smoke check was also performed with a fixture
battery to verify the interactive menu and large timer.

Preserve `set -Eeuo pipefail`, quoted expansions, two-space indentation, and
ASCII script text. Keep this a simple standalone tool. Preserve per-sample
flushing, explicit units, blank unavailable readings, and compatibility with
`noexec` USB mounts by invoking the script through Bash. Update this README and
`--help` when changing user-visible behavior. Use fixtures for verification;
do not run drive erase commands, probe unrelated storage, or build an andRaser
live image as part of this tool's development.
