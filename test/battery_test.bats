#!/usr/bin/env bats

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../battery-test.sh"
  mkdir -p "$BATS_TEST_TMPDIR/sys/class/power_supply/BAT0" "$BATS_TEST_TMPDIR/proc" "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/output"
  BATTERY="$BATS_TEST_TMPDIR/sys/class/power_supply/BAT0"
  printf 'Battery\n' >"$BATTERY/type"
  printf 'Discharging\n' >"$BATTERY/status"
  printf '80\n' >"$BATTERY/capacity"
  printf '12500000\n' >"$BATTERY/power_now"
  printf '100.00 0.00\n' >"$BATS_TEST_TMPDIR/proc/uptime"
  printf '#!/bin/bash\nexit 1\n' >"$BATS_TEST_TMPDIR/bin/sleep"
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >>"$FLUSH_LOG"\n' >"$BATS_TEST_TMPDIR/bin/sync"
  chmod +x "$BATS_TEST_TMPDIR/bin/"*
  export ANDRASER_BATTERY_SYS_ROOT="$BATS_TEST_TMPDIR/sys"
  export ANDRASER_BATTERY_PROC_ROOT="$BATS_TEST_TMPDIR/proc"
  export FLUSH_LOG="$BATS_TEST_TMPDIR/flush.log"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

@test "logs reported power and flushes header and sample" {
  run bash "$SCRIPT" --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ] # Mock sleep ends the otherwise unlimited test.
  file=("$BATS_TEST_TMPDIR/output/"*.csv)
  [ "$(wc -l <"${file[0]}")" -eq 2 ]
  [[ "$(tail -n 1 "${file[0]}")" == *'"0","0","BAT0","Discharging","80","12.500"'* ]]
  [ "$(wc -l <"$FLUSH_LOG")" -eq 2 ]
}

@test "charge-only batteries calculate watts and missing readings stay empty" {
  rm "$BATTERY/power_now"
  printf '2000000\n' >"$BATTERY/current_now"
  printf '12000000\n' >"$BATTERY/voltage_now"
  printf 'Charging\n' >"$BATTERY/status"
  run bash "$SCRIPT" --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
  file=("$BATS_TEST_TMPDIR/output/"*.csv)
  [[ "$(tail -n 1 "${file[0]}")" == *'"","","BAT0","Charging","80","24.000","","","","","","","12000000","2000000","fixture",""' ]]
}

@test "rejects invalid intervals and absent batteries without creating logs" {
  run bash "$SCRIPT" --id fixture --interval 0 --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'Interval must'* ]]
  printf '0\n' >"$BATTERY/present"
  run bash "$SCRIPT" --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'No battery'* ]]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/output")" ]
}

@test "refuses a RAM-backed default output directory" {
  printf '#!/bin/bash\nprintf "tmpfs\\n"\n' >"$BATS_TEST_TMPDIR/bin/findmnt"
  chmod +x "$BATS_TEST_TMPDIR/bin/findmnt"
  run bash "$SCRIPT" --id fixture
  [ "$status" -eq 1 ]
  [[ "$output" == *'writable USB scripts directory'* ]]
}

@test "previous results report the last complete sample and ignore a torn row" {
  run bash "$SCRIPT" --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
  file=("$BATS_TEST_TMPDIR/output/"*.csv)
  printf '"incomplete' >>"${file[0]}"
  run bash "$SCRIPT" --id fixture --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Battery: BAT0'* ]]
  [[ "$output" == *'Charge: 80%'* ]]
  [[ "$output" == *'Time since unplugging: 0h 00m 00s'* ]]
  [ "$(wc -l <"$FLUSH_LOG")" -eq 2 ]
}

@test "timer starts at unplugging and stores one elapsed value" {
  printf 'Charging\n' >"$BATTERY/status"
  cat >"$BATS_TEST_TMPDIR/bin/sleep" <<'MOCK'
#!/bin/bash
if [[ -f "$ANDRASER_BATTERY_PROC_ROOT/stepped" ]]; then exit 1; fi
printf 'Discharging\n' >"$ANDRASER_BATTERY_SYS_ROOT/class/power_supply/BAT0/status"
printf '110.0 0.0\n' >"$ANDRASER_BATTERY_PROC_ROOT/uptime"
touch "$ANDRASER_BATTERY_PROC_ROOT/stepped"
MOCK
  run bash "$SCRIPT" --id fixture --interval 1 --output-dir "$BATS_TEST_TMPDIR/output"
  file=("$BATS_TEST_TMPDIR/output/"*.csv)
  [ "$(wc -l <"${file[0]}")" -eq 3 ]
  [[ "$(tail -n 1 "${file[0]}")" == *'"0","0","BAT0","Discharging"'* ]]
  [ "$(wc -l <"$FLUSH_LOG")" -eq 3 ]
}

@test "prompts for a nonempty run ID and stores it in filename and CSV" {
  run bash "$SCRIPT" --start --output-dir "$BATS_TEST_TMPDIR/output" <<'INPUT'

LAPTOP-42
INPUT
  [ "$status" -eq 1 ]
  [[ "$output" == *'Run ID cannot be empty.'* ]]
  file=("$BATS_TEST_TMPDIR/output/battery-test-LAPTOP-42-"*.csv)
  [ -f "${file[0]}" ]
  [[ "$(tail -n 1 "${file[0]}")" == *'"LAPTOP-42",""' ]]
}

@test "rejects an unsafe ID without creating a file" {
  run bash "$SCRIPT" --start --id '../laptop' --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'Run ID must'* ]]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/output")" ]
}

result_row() {
  printf '"2026-10-05T00:00:00Z","%s","%s","%s","%s","%s","%s","","50000000","60000000","","","","","","LAPTOP-42",""\n' "$1" "$1" "$2" "$3" "$4" "$5"
}

@test "integrates varying consumption into Wh and compares with reported capacity" {
  file="$BATS_TEST_TMPDIR/output/battery-test-estimate.csv"
  printf 'header\n' >"$file"
  result_row 0 BAT0 Discharging 100 10 >>"$file"
  result_row 3600 BAT0 Discharging 80 14 >>"$file"
  result_row 0 BAT1 Discharging 100 20 >>"$file"
  result_row 1800 BAT1 Discharging 80 28 >>"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Run ID: LAPTOP-42'* ]]
  [ "$(printf '%s' "$output" | grep -c 'Estimated full capacity: 60.00 Wh')" -eq 2 ]
  [ "$(printf '%s' "$output" | grep -c 'Estimated health (estimated/design): 100.0%')" -eq 2 ]
  [[ "$output" == *'Time since unplugging: 1h 00m 00s'* ]]
  [ "$(printf '%s' "$output" | grep -c 'System full capacity: 50.00 Wh')" -eq 2 ]
  [ "$(printf '%s' "$output" | grep -c 'System design capacity: 60.00 Wh')" -eq 2 ]
  [[ "$output" != *'Sampled discharged energy:'* ]]
}

@test "does not estimate across charging or missing readings" {
  file="$BATS_TEST_TMPDIR/output/battery-test-gaps.csv"
  printf 'header\n' >"$file"
  result_row 0 BAT0 Discharging 100 10 >>"$file"
  result_row 360 BAT0 Discharging 95 10 >>"$file"
  result_row 720 BAT0 Charging 95 10 >>"$file"
  result_row 1080 BAT0 Discharging 80 10 >>"$file"
  result_row 1440 BAT0 Discharging 75 '' >>"$file"
  result_row 1800 BAT0 Discharging 60 10 >>"$file"
  result_row 2160 BAT0 Discharging 55 10 >>"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Estimated full capacity: unavailable'* ]]
  [[ "$output" == *'Estimated health (estimated/design): unavailable'* ]]
  [[ "$output" != *'Sampled discharged energy:'* ]]
}

@test "legacy files remain readable and charge capacity uses nominal voltage" {
  file="$BATS_TEST_TMPDIR/output/battery-test-legacy.csv"
  printf 'header\n"UTC","0","0","BAT0","Discharging","80","10","","50000000","60000000","","","","",""\n' >"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Run ID: legacy (no ID)'* ]]
  [[ "$output" == *'System full capacity: 50.00 Wh'* ]]
  printf '4000000\n' >"$BATTERY/charge_full"
  printf '5000000\n' >"$BATTERY/charge_full_design"
  printf '12000000\n' >"$BATTERY/voltage_min_design"
  run bash "$SCRIPT" --id charge-only --output-dir "$BATS_TEST_TMPDIR/output"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'System full capacity: 48.00 Wh (nominal)'* ]]
  [[ "$output" == *'System design capacity: 60.00 Wh (nominal)'* ]]
}

@test "defaults to laptop serial and shows charge health power and time left" {
  mkdir -p "$ANDRASER_BATTERY_SYS_ROOT/class/dmi/id"
  printf 'SERIAL42\n' >"$ANDRASER_BATTERY_SYS_ROOT/class/dmi/id/product_serial"
  printf '25000000\n' >"$BATTERY/energy_now"
  printf '50000000\n' >"$BATTERY/energy_full"
  printf '60000000\n' >"$BATTERY/energy_full_design"
  printf '123\n' >"$BATTERY/cycle_count"
  run bash "$SCRIPT" --start --output-dir "$BATS_TEST_TMPDIR/output" </dev/null
  file=("$BATS_TEST_TMPDIR/output/battery-test-SERIAL42-"*.csv)
  [ -f "${file[0]}" ]
  [[ "$output" == *'Charge: 80%'* ]]
  [[ "$output" == *'Health (full/design): 83.3%'* ]]
  [[ "$output" == *'Cycle count: 123'* ]]
  [[ "$output" == *'Battery power: 12.500 W'* ]]
  [[ "$output" == *'Estimated time left: 2h 00m'* ]]
}

@test "placeholder serial falls back to prompt and charging has no projected runtime" {
  mkdir -p "$ANDRASER_BATTERY_SYS_ROOT/class/dmi/id"
  printf 'To Be Filled By O.E.M.\n' >"$ANDRASER_BATTERY_SYS_ROOT/class/dmi/id/product_serial"
  printf 'Charging\n' >"$BATTERY/status"
  printf '25000000\n' >"$BATTERY/energy_now"
  run bash "$SCRIPT" --start --output-dir "$BATS_TEST_TMPDIR/output" <<'INPUT'
MANUAL42
INPUT
  file=("$BATS_TEST_TMPDIR/output/battery-test-MANUAL42-"*.csv)
  [ -f "${file[0]}" ]
  [[ "$output" == *'Run ID (serial unavailable)'* ]]
  [[ "$output" == *'Estimated time left: unavailable'* ]]
}

@test "charge-only runtime and health work without energy attributes" {
  printf '2000000\n' >"$BATTERY/charge_now"
  printf '4000000\n' >"$BATTERY/charge_full"
  printf '5000000\n' >"$BATTERY/charge_full_design"
  printf '12500000\n' >"$BATTERY/voltage_now"
  run bash "$SCRIPT" --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
  [[ "$output" == *'Health (full/design): 80.0%'* ]]
  [[ "$output" == *'Estimated time left: 2h 00m'* ]]
}

@test "zero power gives unavailable runtime and result stats stay on short lines" {
  printf '0\n' >"$BATTERY/power_now"
  printf '25000000\n' >"$BATTERY/energy_now"
  run bash "$SCRIPT" --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
  [[ "$output" == *'Estimated time left: unavailable'* ]]
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | awk 'length > 80 { n++ } END { print n+0 }')" -eq 0 ]
}
