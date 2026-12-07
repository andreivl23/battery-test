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
  [[ "$(tail -n 1 "${file[0]}")" == *'"","","BAT0","Charging","80","24.000","","","","","","","12000000","2000000","fixture","","idle","idle","","",""' ]]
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
  [[ "$(tail -n 1 "${file[0]}")" == *'"LAPTOP-42","","idle","idle","","",""' ]]
}

@test "rejects an unsafe ID without creating a file" {
  run bash "$SCRIPT" --start --id '../laptop' --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'Run ID must'* ]]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/output")" ]
}

result_row() {
  printf '"%s","%s","%s","%s","%s","%s","%s","","50000000","60000000","","","","","","LAPTOP-42",""\n' "${6:-2026-10-05T00:00:00Z}" "$1" "$1" "$2" "$3" "$4" "$5"
}

mock_stress() {
  export STRESS_LOG="$BATS_TEST_TMPDIR/stress.log"
  cat >"$BATS_TEST_TMPDIR/bin/stress-ng" <<'MOCK'
#!/bin/bash
if [[ "$1" == --version ]]; then printf 'stress-ng, version 0.19.02\n'; exit 0; fi
trap 'printf "stop %s\n" "$$" >>"$STRESS_LOG"; exit 0' TERM
printf 'start %s %s\n' "$$" "$*" >>"$STRESS_LOG"
while [[ ! -f "$STRESS_LOG.finish.$$" ]]; do /bin/sleep 0.01; done
printf 'done %s\n' "$$" >>"$STRESS_LOG"
MOCK
  chmod +x "$BATS_TEST_TMPDIR/bin/stress-ng"
}

mock_load_sleep() {
  cat >"$BATS_TEST_TMPDIR/bin/sleep" <<'MOCK'
#!/bin/bash
wait_starts() {
  local attempt
  for ((attempt = 0; attempt < 200; attempt++)); do
    if [[ -f "$STRESS_LOG" ]] &&
      [[ "$(awk '/^start / { n++ } END { print n+0 }' "$STRESS_LOG")" -ge "$1" ]]; then
      return
    fi
    /bin/sleep 0.01
  done
  exit 2
}
finish_latest() {
  local pid attempt
  pid="$(awk '/^start / { pid=$2 } END { print pid }' "$STRESS_LOG")"
  touch "$STRESS_LOG.finish.$pid"
  for ((attempt = 0; attempt < 200; attempt++)); do
    if ! kill -0 "$pid" 2>/dev/null; then return; fi
    /bin/sleep 0.01
  done
  exit 2
}
MOCK
  printf '%s\n' "$1" >>"$BATS_TEST_TMPDIR/bin/sleep"
}

assert_load_stopped() {
  local event pid args
  while read -r event pid args; do
    if [[ "$event" == start ]]; then
      ! kill -0 "$pid" 2>/dev/null
    fi
  done <"$STRESS_LOG"
}

load_sequence() {
  mock_stress
  printf 'Charging\n' >"$BATTERY/status"
  mock_load_sleep '
step=0
[[ ! -f "$ANDRASER_BATTERY_PROC_ROOT/step" ]] || read -r step <"$ANDRASER_BATTERY_PROC_ROOT/step"
case "$step" in
  0) state=Discharging; seconds=101 ;;
  1) wait_starts 1; finish_latest; state=Discharging; seconds=111 ;;
  2) state=Discharging; seconds=130 ;;
  3) state=Discharging; seconds=131 ;;
  4) wait_starts 2; state=Discharging; seconds=161 ;;
  5) finish_latest; state=Discharging; seconds=162 ;;
  6) state=Charging; seconds=163 ;;
  7) state=Discharging; seconds=200 ;;
  8) wait_starts 3; exit 1 ;;
esac
printf "%s\n" "$state" >"$ANDRASER_BATTERY_SYS_ROOT/class/power_supply/BAT0/status"
printf "%s.0 0.0\n" "$seconds" >"$ANDRASER_BATTERY_PROC_ROOT/uptime"
printf "%s\n" "$((step + 1))" >"$ANDRASER_BATTERY_PROC_ROOT/step"
'
}

@test "idle remains default and records workload without starting stress-ng" {
  mock_stress
  run bash "$SCRIPT" --start --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [ ! -f "$STRESS_LOG" ]
  file=("$BATS_TEST_TMPDIR/output/"*.csv)
  [[ "$(head -n 1 "${file[0]}")" == *'"workload_profile","workload_phase","work_ops","work_period_seconds","stress_ng_version"' ]]
  [[ "$(tail -n 1 "${file[0]}")" == *'"idle","idle","","",""' ]]
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Workload: idle'* ]]
}

@test "loaded tests validate options and dependency before creating a CSV" {
  run bash "$SCRIPT" --start --load turbo --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'Load must be idle, light, medium or heavy.'* ]]
  run bash "$SCRIPT" --load
  [ "$status" -eq 1 ]
  [[ "$output" == *'Missing value for --load.'* ]]
  mkdir "$BATS_TEST_TMPDIR/limited-bin"
  ln -s "$(command -v dirname)" "$BATS_TEST_TMPDIR/limited-bin/dirname"
  ln -s "$(command -v awk)" "$BATS_TEST_TMPDIR/limited-bin/awk"
  for level in light medium heavy; do
    run env PATH="$BATS_TEST_TMPDIR/limited-bin" /bin/bash "$SCRIPT" --start --load "$level" --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"${level^} load requires stress-ng"* ]]
  done
  run env PATH="$BATS_TEST_TMPDIR/limited-bin" /bin/bash "$SCRIPT" --results --load light --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'No previous battery tests'* ]]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/output")" ]
}

@test "light load completes fixed batches, rests, skips overruns and pauses on AC" {
  load_sequence
  run bash "$SCRIPT" --start --load light --id fixture --interval 1 --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [ "$(awk '/^start / { print $8 }' "$STRESS_LOG")" = $'100000\n100000\n100000' ]
  [ "$(awk '/^done / { n++ } END { print n+0 }' "$STRESS_LOG")" -eq 2 ]
  [ "$(awk '/^stop / { n++ } END { print n+0 }' "$STRESS_LOG")" -eq 1 ]
  [ "$(awk '/^start / && $3 == "--cpu" && $4 == 1 && $5 == "--cpu-method" && $6 == "int64" && $9 == "--seed" && $10 == 1 { n++ } END { print n+0 }' "$STRESS_LOG")" -eq 3 ]
  [[ "$(cat "$STRESS_LOG")" != *'--cpu-load'* ]]
  assert_load_stopped
  file=("$BATS_TEST_TMPDIR/output/"*.csv)
  [ "$(awk -F '","' 'NR > 1 { print $19 }' "${file[0]}")" = $'paused\nworking\nresting\nresting\nworking\nworking\nresting\npaused\nworking' ]
  [ "$(awk -F '","' 'NR > 1 && $18 == "light-fixed-v2" && $20 == 100000 && $21 == 30 { n++ } END { print n+0 }' "${file[0]}")" -eq 9 ]
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Workload: light-fixed-v2'* ]]
  [[ "$output" == *'One CPU: 100000 int64 operations every 30s; discharge only.'* ]]
  [[ "$output" == *'stress-ng version: 0.19.02'* ]]
}

@test "light load responds every second independently of sampling interval" {
  load_sequence
  run bash "$SCRIPT" --start --load light --id fixture --interval 60 --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [ "$(awk '/^start / { print $8 }' "$STRESS_LOG")" = $'100000\n100000\n100000' ]
  [ "$(awk '/^done / { n++ } END { print n+0 }' "$STRESS_LOG")" -eq 2 ]
  [ "$(awk '/^stop / { n++ } END { print n+0 }' "$STRESS_LOG")" -eq 1 ]
  assert_load_stopped
  file=("$BATS_TEST_TMPDIR/output/"*.csv)
  [ "$(wc -l <"${file[0]}")" -eq 2 ]
}

@test "fixed work validates batch size and period before creating logs" {
  for value in '' 0 -1 abc 010 100000001 1000000000; do
    run bash "$SCRIPT" --load light --work-ops "$value" --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
    [ "$status" -eq 1 ]
    [[ "$output" == *'Work operations must be an integer'* ]]
  done
  for value in '' 0 -1 abc 030 3601 10000; do
    run bash "$SCRIPT" --load light --work-period "$value" --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
    [ "$status" -eq 1 ]
    [[ "$output" == *'Work period must be an integer'* ]]
  done
  for option in --work-ops --work-period; do
    run bash "$SCRIPT" "$option"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Missing value for $option."* ]]
  done
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/output")" ]
}

@test "fixed work uses custom settings and rests until the scheduled start" {
  mock_stress
  mock_load_sleep '
step=0
[[ ! -f "$ANDRASER_BATTERY_PROC_ROOT/step" ]] || read -r step <"$ANDRASER_BATTERY_PROC_ROOT/step"
case "$step" in
  0) wait_starts 1; finish_latest; seconds=101 ;;
  1) seconds=110 ;;
  2) wait_starts 2; exit 1 ;;
esac
printf "%s.0 0.0\n" "$seconds" >"$ANDRASER_BATTERY_PROC_ROOT/uptime"
printf "%s\n" "$((step + 1))" >"$ANDRASER_BATTERY_PROC_ROOT/step"
'
  run bash "$SCRIPT" --start --load light --work-ops 1234 --work-period 10 --id fixture --interval 1 --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [ "$(awk '/^start / { print $8 }' "$STRESS_LOG")" = $'1234\n1234' ]
  file=("$BATS_TEST_TMPDIR/output/"*.csv)
  [ "$(awk -F '","' 'NR > 1 { print $19 }' "${file[0]}")" = $'working\nresting\nworking' ]
  [ "$(awk -F '","' 'NR > 1 && $20 == 1234 && $21 == 10 && $22 == "0.19.02\"" { n++ } END { print n+0 }' "${file[0]}")" -eq 3 ]
  assert_load_stopped
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'One CPU: 1234 int64 operations every 10s; discharge only.'* ]]
}

@test "all loaded tests cancel on AC and restart a full batch on discharge" {
  mock_stress
  mock_load_sleep '
step=0
[[ ! -f "$ANDRASER_BATTERY_PROC_ROOT/step" ]] || read -r step <"$ANDRASER_BATTERY_PROC_ROOT/step"
case "$step" in
  0) wait_starts 1; state=Charging; seconds=101 ;;
  1) state=Discharging; seconds=102 ;;
  2) wait_starts 2; exit 1 ;;
esac
printf "%s\n" "$state" >"$ANDRASER_BATTERY_SYS_ROOT/class/power_supply/BAT0/status"
printf "%s.0 0.0\n" "$seconds" >"$ANDRASER_BATTERY_PROC_ROOT/uptime"
printf "%s\n" "$((step + 1))" >"$ANDRASER_BATTERY_PROC_ROOT/step"
'
  for level in light medium heavy; do
    run bash "$SCRIPT" --start --load "$level" --id fixture --interval 1 --output-dir "$BATS_TEST_TMPDIR/output"
    [ "$status" -eq 1 ]
    [ "$(awk '/^start / { n++ } END { print n+0 }' "$STRESS_LOG")" -eq 2 ]
    [ "$(awk '/^stop / { n++ } END { print n+0 }' "$STRESS_LOG")" -eq 2 ]
    assert_load_stopped
    rm "$STRESS_LOG" "$ANDRASER_BATTERY_PROC_ROOT/step"
  done
}

@test "fixed work CSV preserves estimates, sudden drops and ignores incomplete metadata" {
  file="$BATS_TEST_TMPDIR/output/battery-test-fixed.csv"
  printf 'header\n' >"$file"
  result_row 0 BAT0 Discharging 100 10 | sed 's/$/,"light-fixed-v2","working","1234","10","0.19.02"/' >>"$file"
  result_row 30 BAT0 Discharging 90 14 | sed 's/$/,"light-fixed-v2","resting","1234","10","0.19.02"/' >>"$file"
  result_row 40 BAT0 Discharging 0 0 | sed 's/$/,"light-fixed-v2","working","1234"/' >>"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Workload: light-fixed-v2'* ]]
  [[ "$output" == *'One CPU: 1234 int64 operations every 10s; discharge only.'* ]]
  [[ "$output" == *'stress-ng version: 0.19.02'* ]]
  [[ "$output" == *'Workload phase: resting'* ]]
  [[ "$output" == *'Charge: 90%'* ]]
  [[ "$output" == *'Estimated full capacity: 1.00 Wh'* ]]
  [[ "$output" == *'System full capacity: 50.00 Wh'* ]]
  [[ "$output" == *'Sudden charge drops: 1'* ]]
}

@test "light load runs when any detected battery is discharging" {
  mock_stress
  mock_load_sleep 'wait_starts 1; exit 1'
  printf 'Charging\n' >"$BATTERY/status"
  mkdir "$ANDRASER_BATTERY_SYS_ROOT/class/power_supply/BAT1"
  printf 'Battery\n' >"$ANDRASER_BATTERY_SYS_ROOT/class/power_supply/BAT1/type"
  printf 'Discharging\n' >"$ANDRASER_BATTERY_SYS_ROOT/class/power_supply/BAT1/status"
  run bash "$SCRIPT" --start --load light --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [ "$(awk '/^start / { n++ } END { print n+0 }' "$STRESS_LOG")" -eq 1 ]
  assert_load_stopped
}

@test "light load aborts if stress-ng fails" {
  mock_stress
  cat >"$BATS_TEST_TMPDIR/bin/stress-ng" <<'MOCK'
#!/bin/bash
if [[ "$1" == --version ]]; then printf 'stress-ng, version 0.19.02\n'; exit 0; fi
printf 'start %s %s\n' "$$" "$*" >>"$STRESS_LOG"
exit 7
MOCK
  mock_load_sleep '
wait_starts 1
read -r event pid args <"$STRESS_LOG"
for ((attempt = 0; attempt < 200; attempt++)); do
  if ! kill -0 "$pid" 2>/dev/null; then exit 0; fi
  /bin/sleep 0.01
done
exit 2
'
  run bash "$SCRIPT" --start --load light --id fixture --interval 1 --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'Light workload failed; test aborted.'* ]]
  assert_load_stopped
}

@test "light load stops its worker on INT and TERM" {
  mock_stress
  mock_load_sleep '
wait_starts "$EXPECTED_STARTS"
kill -s "$TEST_SIGNAL" "$PPID"
/bin/sleep 0.05
'
  EXPECTED_STARTS=0
  for TEST_SIGNAL in INT TERM; do
    EXPECTED_STARTS=$((EXPECTED_STARTS + 1))
    export TEST_SIGNAL EXPECTED_STARTS
    run bash "$SCRIPT" --start --load light --id fixture --output-dir "$BATS_TEST_TMPDIR/output"
    if [[ "$TEST_SIGNAL" == INT ]]; then
      [ "$status" -eq 130 ]
    else
      [ "$status" -eq 143 ]
    fi
    assert_load_stopped
  done
  [ "$(awk '/^stop / { n++ } END { print n+0 }' "$STRESS_LOG")" -eq 2 ]
}

@test "interactive test submenu offers idle through heavy" {
  mock_stress
  mock_load_sleep 'wait_starts 1; exit 1'
  for selection in 2 3 4; do
    case "$selection" in
      2) profile=light-fixed-v2 ;;
      3) profile=medium-fixed-v1 ;;
      4) profile=heavy-fixed-v1 ;;
    esac
    run bash -c 'printf "1\n%s\n" "$3" | script -q -e -c "bash \"$1\" --id fixture --output-dir \"$2\"" /dev/null' _ "$SCRIPT" "$BATS_TEST_TMPDIR/output" "$selection"
    [ "$status" -eq 1 ]
    [[ "$output" == *'2) Read previous results'* ]]
    [[ "$output" == *'1) Idle'* ]]
    [[ "$output" == *'2) Light'* ]]
    [[ "$output" == *'3) Medium'* ]]
    [[ "$output" == *'4) Heavy'* ]]
    [[ "$output" == *"Workload: $profile"* ]]
    assert_load_stopped
    rm "$STRESS_LOG"
  done
}

@test "interactive defaults start idle and results bypass the load submenu" {
  mock_stress
  run bash -c 'printf "\n\n" | script -q -e -c "bash \"$1\" --id fixture --output-dir \"$2\"" /dev/null' _ "$SCRIPT" "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 1 ]
  [[ "$output" == *'Workload: idle'* ]]
  [ ! -f "$STRESS_LOG" ]
  run bash -c 'printf "2\n" | script -q -e -c "bash \"$1\" --output-dir \"$2\"" /dev/null' _ "$SCRIPT" "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Run ID: fixture'* ]]
  [[ "$output" != *'Select test load:'* ]]
}

@test "medium and heavy presets record settings and support explicit overrides" {
  mock_stress
  mock_load_sleep 'wait_starts 1; exit 1'
  for level in medium heavy; do
    case "$level" in
      medium) ops=1000000; period=10 ;;
      heavy) ops=10000000; period=1 ;;
    esac
    run bash "$SCRIPT" --start --load "$level" --id "$level" --output-dir "$BATS_TEST_TMPDIR/output"
    [ "$status" -eq 1 ]
    [[ "$(cat "$STRESS_LOG")" == *"--cpu 1 --cpu-method int64 --cpu-ops $ops --seed 1 --quiet"* ]]
    file=("$BATS_TEST_TMPDIR/output/battery-test-$level-"*.csv)
    [[ "$(tail -n 1 "${file[0]}")" == *"\"$level-fixed-v1\",\"working\",\"$ops\",\"$period\",\"0.19.02\"" ]]
    assert_load_stopped
    run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Workload: $level-fixed-v1"* ]]
    [[ "$output" == *"One CPU: $ops int64 operations every ${period}s; discharge only."* ]]
    rm "$STRESS_LOG"
    run bash "$SCRIPT" --start --load "$level" --work-ops 1234 --work-period 7 --id custom --output-dir "$BATS_TEST_TMPDIR/output"
    [ "$status" -eq 1 ]
    [[ "$(cat "$STRESS_LOG")" == *'--cpu-ops 1234'* ]]
    [[ "$output" == *'One CPU: 1234 int64 operations every 7s'* ]]
    assert_load_stopped
    rm "$STRESS_LOG"
  done
}

@test "older duty-cycle workload CSV preserves capacity estimates and sudden drops" {
  file="$BATS_TEST_TMPDIR/output/battery-test-load.csv"
  printf 'header\n' >"$file"
  result_row 0 BAT0 Discharging 100 10 | sed 's/$/,"light-v1","baseline"/' >>"$file"
  result_row 30 BAT0 Discharging 90 14 | sed 's/$/,"light-v1","burst"/' >>"$file"
  printf '"torn","row"' >>"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Run ID: LAPTOP-42'* ]]
  [[ "$output" == *'Workload: light-v1'* ]]
  [[ "$output" == *'Workload phase: burst'* ]]
  [[ "$output" == *'One CPU: 15% baseline; 80% for 2s every 30s; discharge only.'* ]]
  [[ "$output" == *'Estimated full capacity: 1.00 Wh'* ]]
  [[ "$output" == *'System full capacity: 50.00 Wh'* ]]
  [[ "$output" == *'Sudden charge drops: 1'* ]]
  [[ "$output" == *'100% -> 90% (10 percentage points)'* ]]
}

@test "sudden drops report details once and keep separate events" {
  file="$BATS_TEST_TMPDIR/output/battery-test-drops.csv"
  printf 'header\n' >"$file"
  result_row 0 BAT0 Discharging 31 10 >>"$file"
  result_row 10 BAT0 Discharging 31 10 2026-10-05T00:00:10Z >>"$file"
  result_row 20 BAT0 Discharging 7 10 2026-10-05T00:00:20Z >>"$file"
  result_row 30 BAT0 Discharging 7 10 >>"$file"
  result_row 100 BAT0 Discharging 50 10 >>"$file"
  result_row 110 BAT0 Discharging 40 10 >>"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Sudden charge drops: 2'* ]]
  [[ "$output" == *'Drop 1: 31% -> 7% (24 percentage points)'* ]]
  [[ "$output" == *'Duration: 10 seconds'* ]]
  [[ "$output" == *'From: 2026-10-05T00:00:10Z'* ]]
  [[ "$output" == *'To: 2026-10-05T00:00:20Z'* ]]
  [[ "$output" == *'Drop 2: 50% -> 40% (10 percentage points)'* ]]
  [[ "$output" != *'Drop 3:'* ]]
}

@test "sudden drops detect cumulative threshold and group overlapping windows" {
  file="$BATS_TEST_TMPDIR/output/battery-test-window.csv"
  printf 'header\n' >"$file"
  result_row 0 BAT0 Discharging 100 10 >>"$file"
  result_row 10 BAT0 Discharging 97 10 >>"$file"
  result_row 20 BAT0 Discharging 94 10 >>"$file"
  result_row 30 BAT0 Discharging 90 10 >>"$file"
  result_row 40 BAT0 Discharging 87 10 >>"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Sudden charge drops: 1'* ]]
  [[ "$output" == *'Drop 1: 100% -> 87% (13 percentage points)'* ]]
  [[ "$output" == *'Duration: 40 seconds'* ]]
}

@test "sudden drops exclude small changes and windows beyond thirty seconds" {
  file="$BATS_TEST_TMPDIR/output/battery-test-normal.csv"
  printf 'header\n' >"$file"
  result_row 0 BAT0 Discharging 100 10 >>"$file"
  result_row 10 BAT0 Discharging 91 10 >>"$file"
  result_row 41 BAT0 Discharging 70 10 >>"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Sudden charge drops: none detected'* ]]
}

@test "sudden drops isolate batteries and reset at invalid readings and time resets" {
  file="$BATS_TEST_TMPDIR/output/battery-test-invalid.csv"
  printf 'header\n' >"$file"
  result_row 0 BAT0 Discharging 100 10 >>"$file"
  result_row 10 BAT1 Discharging 10 10 >>"$file"
  result_row 10 BAT0 Discharging '' 10 >>"$file"
  result_row 20 BAT0 Discharging 80 10 >>"$file"
  result_row 20 BAT1 Discharging 10 10 >>"$file"
  result_row 20 BAT0 Discharging 60 10 >>"$file"
  result_row 10 BAT0 Discharging 40 10 >>"$file"
  result_row 20 BAT0 Discharging 101 10 >>"$file"
  result_row 30 BAT0 Discharging 10 10 >>"$file"
  result_row '' BAT0 Discharging 5 10 >>"$file"
  result_row 40 BAT0 Discharging 0 10 >>"$file"
  printf '"incomplete' >>"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | grep -c 'Sudden charge drops: none detected')" -eq 2 ]
}

@test "sudden drops work without power readings and with legacy CSVs" {
  file="$BATS_TEST_TMPDIR/output/battery-test-legacy-drop.csv"
  printf 'header\n"UTC","0","0","BAT0","Discharging","31","","","","","","","","",""\n"UTC","30","30","BAT0","Discharging","21","","","","","","","","",""\n' >"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Run ID: legacy (no ID)'* ]]
  [[ "$output" == *'Drop 1: 31% -> 21% (10 percentage points)'* ]]
  [[ "$output" == *'Duration: 30 seconds'* ]]
  [[ "$output" == *'Estimated full capacity: unavailable'* ]]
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
  [[ "$output" == *'Average power: 12.000 W'* ]]
  [[ "$output" == *'Average power: 24.000 W'* ]]
  [ "$(printf '%s' "$output" | grep -c 'System full capacity: 50.00 Wh')" -eq 2 ]
  [ "$(printf '%s' "$output" | grep -c 'System design capacity: 60.00 Wh')" -eq 2 ]
  [[ "$output" != *'Sampled discharged energy:'* ]]
}

@test "saved results time-weight power and exclude charging and missing readings" {
  file="$BATS_TEST_TMPDIR/output/battery-test-average.csv"
  printf 'header\n' >"$file"
  result_row '' BAT0 Charging 100 500 >>"$file"
  result_row 0 BAT0 Discharging 100 10 >>"$file"
  result_row 10 BAT0 Discharging '' 20 >>"$file"
  result_row 40 BAT0 Discharging 99 40 >>"$file"
  result_row 50 BAT0 Charging 99 500 >>"$file"
  result_row 60 BAT0 Discharging 99 500 >>"$file"
  result_row 70 BAT0 Discharging 99 '' >>"$file"
  result_row 80 BAT0 Discharging 99 0 >>"$file"
  result_row 90 BAT0 Discharging 99 0 >>"$file"
  printf '"incomplete' >>"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Average power: 21.000 W'* ]]
  [[ "$output" != *$'\n  Power:'* ]]
}

@test "saved average requires a valid interval and resets at invalid times and power" {
  file="$BATS_TEST_TMPDIR/output/battery-test-average-invalid.csv"
  printf 'header\n' >"$file"
  result_row 0 BAT0 Discharging 100 0 >>"$file"
  result_row 10 BAT0 Discharging 99 0 >>"$file"
  result_row 10 BAT0 Discharging 99 500 >>"$file"
  result_row 5 BAT0 Discharging 99 500 >>"$file"
  result_row '' BAT0 Discharging 99 500 >>"$file"
  result_row 20 BAT0 Discharging 99 500 >>"$file"
  result_row 30 BAT0 Discharging 99 invalid >>"$file"
  result_row 40 BAT0 Discharging 99 500 >>"$file"
  result_row 0 BAT1 Discharging 100 20 >>"$file"
  result_row 10 BAT1 Charging 100 20 >>"$file"
  run bash "$SCRIPT" --results --output-dir "$BATS_TEST_TMPDIR/output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'Average power: 0.000 W'* ]]
  [[ "$output" == *'Average power: unavailable'* ]]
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
