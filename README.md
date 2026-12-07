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
`battery-test.sh`, and choose **Start battery test**, then **Idle**, **Light**,
**Medium**, or **Heavy**. The launch screen shows current charge, battery health (full/design), reported
capacities, and cycle count for each battery. Accept the suggested laptop serial
number as the run ID with Enter, or supply another ID such as `LAPTOP-42`.
Idle remains the default. Light, medium, and heavy require `stress-ng` in the
live environment. Medium and heavy perform more frequent, larger CPU batches
for tests intended to drain the battery sooner.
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
health. Results also list sudden charge drops for each battery, including the
before/after charge, drop in percentage points, duration, and UTC timestamps.
CSV files can also be read from the writable USB
partition on Windows. Results are stored separately from andRaser audit logs.

Keep the lid open and ensure the machine stays awake. Tests run idle unless the
a loaded test is selected. The script does not change suspend, display, lid, or
critical-battery policies. Firmware or OS shutdown can end the test before the
battery is completely empty.

## Command line

```bash
# Interactive start/results menu
bash battery-test.sh

# Start immediately, with a 30-second sampling interval
bash battery-test.sh --start --id LAPTOP-42 --interval 30

# Run the optional light workload while discharging
bash battery-test.sh --start --id LAPTOP-42 --load light

# Use medium or heavy load for faster discharge
bash battery-test.sh --start --id LAPTOP-42 --load medium
bash battery-test.sh --start --id LAPTOP-42 --load heavy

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

## Test workloads

Choose **Start battery test** in the main menu to open the load selector, ordered
**Idle**, **Light**, **Medium**, **Heavy**. **Read previous results** stays in the
main menu and opens results directly. Enter selects idle by default; `--load`
changes the load selector's default. `--start --load LEVEL` starts that load
directly without opening either menu.

| Load | Profile | CPU operations per batch | Batch spacing |
| --- | --- | ---: | ---: |
| Idle | `idle` | None | None |
| Light | `light-fixed-v2` | 100,000 | 30 seconds |
| Medium | `medium-fixed-v1` | 1,000,000 | 10 seconds |
| Heavy | `heavy-fixed-v1` | 10,000,000 | 1 second |

All loaded profiles use one CPU worker, the `int64` method, and seed 1. Heavy
targets sustained work on one CPU, not all cores. Actual utilization and battery
runtime depend on how quickly the laptop completes each batch; slower laptops
may already run continuously at medium. These are workload presets, not fixed
wattage targets or guaranteed test durations.

Use `--load idle|light|medium|heavy` on the command line. Loaded tests need
`stress-ng`; a missing executable is reported before creating a CSV. On Debian,
install it in the live environment with:

```bash
sudo apt-get install --no-install-recommends stress-ng
```

The light profile's 100,000 `stress-ng` CPU bogo operations are ten times its
previous default batch size; the profile name is unchanged
because the method and scheduling are unchanged. CSV rows record the actual
batch size, so compare runs with matching settings. To reproduce the previous
default, use `--work-ops 10000 --work-period 30`.
The worker computes at full speed until the batch finishes, then exits; the
machine rests until the next scheduled start. Faster CPUs can finish sooner and
spend more time idle, while slower CPUs spend longer on the same work. The
amount of work is not scaled by core count or calibrated separately per laptop.
Bogo operations are stress-ng work units, not individual CPU instructions.

Use `--work-ops N` to set batch size (1-100000000) and `--work-period SECONDS`
to set spacing (1-3600 seconds), independently of the CSV sample interval.
These options override the selected load's defaults; omitted settings retain
that load's preset values:

```bash
bash battery-test.sh --start --id LAPTOP-42 --load light --work-ops 200000 --work-period 30
```

Defaults are starting values, not a calibrated browsing benchmark. Compare
machines using the same stress-ng version, method, seed, batch size, and spacing;
implementation and operation-counting changes between versions can affect the
amount of computation. If batches leave too little idle time on the older
machine, reduce the batch size or increase spacing equally for both machines.

The first batch starts when any detected battery reports `Discharging`. A batch
still running at the next scheduled start is allowed to finish; that start is
skipped. Batches never overlap, and missed starts are not queued for catch-up.
When none reports discharge, including when AC is reconnected, the worker is
stopped and the schedule resets. Discharge resumes with a fresh full batch.
Status, completion, and scheduled starts are checked every second, independently
of CSV sampling, with delays from sampling, flushing, and process startup.
Ctrl+C, termination, and logger errors stop and wait for the test's own worker.
Successful batch completion is normal; a nonzero worker exit aborts the test.

Light is a repeatable approximation of intermittent browsing activity. Medium
and heavy increase the CPU work to shorten discharge tests. These profiles
do not reproduce Windows runtime, browser rendering, Wi-Fi traffic, or
video decoding. Keep display brightness, power settings, and background
activity consistent when comparing machines. Use measured battery watts to
judge the load on each laptop. Short demand bursts may reveal voltage sag or
sudden charge drops, but this is not a comprehensive battery fault test.

New CSV rows record the selected profile (`idle`, `light-fixed-v2`,
`medium-fixed-v1`, or `heavy-fixed-v1`), its phase
(`idle`, `paused`, `working`, or `resting`), batch size, spacing, and stress-ng
version. Results show these settings and the last saved phase. Short batches
may finish between CSV samples. Older 19-column files retain their `light-v1`
duty-cycle profile and phases when read; 15- and 17-column files show
`not recorded (older CSV)` for workload. Their readings and estimates remain
available. Idle rows leave batch settings and stress-ng version blank.

## Readings and interpretation

Each CSV sample contains one row per detected battery:

- Workload profile, phase, fixed batch size and spacing, and stress-ng version.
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

### Average power in saved results

Saved test results show average battery power during discharge for each battery.
This is a time-weighted average: integrate consecutive power readings using the
trapezoidal rule, then divide by the covered discharge time. Charging intervals,
missing or invalid power or elapsed readings, and non-increasing timestamps are
excluded without bridging those interruptions. Charge percentages are not needed.
At least two valid discharge samples with increasing timestamps are required;
otherwise the average is unavailable. Existing CSV files use the same calculation.

### Sudden charge drops

Results flag a decrease of at least 10 percentage points within 30 seconds,
including drops spread across multiple samples. For example, 31% to 7% in
10 seconds is reported as a 24-percentage-point drop. Overlapping detections
are grouped into one event; its total duration can exceed 30 seconds if the
charge continues dropping rapidly. Unchanged readings do not repeat a warning.
Each event shows the charge change, duration, and start/end UTC timestamps.

Detection uses valid charge percentages and elapsed seconds independently for
each battery and does not require power readings. Missing or invalid charge or
elapsed readings, non-increasing elapsed times, and charge increases reset the
detection window. Incomplete CSV rows are ignored. Older 15-column files are
supported. These warnings do not change the capacity-estimation calculation.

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
files remain readable and are labeled `legacy (no ID)`. The 17-column format
with ID and nominal voltage remains readable too. New files retain those columns
and append workload profile, phase, batch size, spacing, and stress-ng version,
giving 22 columns. Older 19-column files with only profile and phase remain
readable.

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
These tools are available in the andRaser live environment. Optional light-load
tests also require `stress-ng`; idle tests and results reading do not.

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
results and nominal-voltage conversion, sudden charge drops and overlapping
windows, threshold boundaries and invalid readings, as well as power readings,
current/voltage fallback, invalid options and absent batteries, refusal of a
RAM-backed default directory, previous results with a torn final row, and the
start/discharge timers. Workload tests cover idle defaults, dependency validation,
fixed batch completion and idle periods, skipped starts during overruns,
configurable work and spacing, pause/resume on AC, independence from sampling
interval, worker failures and cleanup, signal handling, menu selection, and
compatibility with older duty-cycle workload CSVs. Load tests use a mock `stress-ng`, so they do not stress the host.
A terminal smoke check was also performed with a fixture
battery to verify the interactive menu and large timer.

Preserve `set -Eeuo pipefail`, quoted expansions, two-space indentation, and
ASCII script text. Keep this a simple standalone tool. Preserve per-sample
flushing, explicit units, blank unavailable readings, and compatibility with
`noexec` USB mounts by invoking the script through Bash. Update this README and
`--help` when changing user-visible behavior. Use fixtures for verification;
do not run drive erase commands, probe unrelated storage, or build an andRaser
live image as part of this tool's development.
