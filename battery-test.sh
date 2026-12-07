#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
  cat <<'HELP'
Usage: bash battery-test.sh [--start | --results]
                          [--load idle|light|medium|heavy] [--id RUN_ID]
                          [--work-ops N] [--work-period SECONDS]
                          [--interval SECONDS] [--output-dir DIR]

Log battery readings until interrupted or the laptop loses power.
Default interval: 10 seconds. Default output: beside this script on the USB.
Each CSV sample is flushed to storage. Power settings are not changed.
Default workload: idle. Loaded tests require stress-ng and use one CPU worker.
Fixed int64 operations / spacing: light 100000 / 30s, medium 1000000 / 10s,
heavy 10000000 / 1s. Workers rest after completing each batch.
--work-ops sets batch size (1-100000000); --work-period sets spacing (1-3600s).
One worker; no overlapping batches or catch-up work if a batch runs long.
Load runs only while discharging and pauses on AC; workers stop on exit.
Interactive launch offers tests or previous results, then idle through heavy.
Start on AC power, then unplug it. Stop with Ctrl+C.
--results shows saved readings, capacity estimates, and sudden charge drops.
Sudden drops: at least 10 percentage points within 30 seconds.
Run ID defaults to the laptop serial number; --id overrides it.
Launch displays charge/health; live view shows watts and estimated time left.
IDs: 1-64 characters; start with a letter/digit, then letters/digits/dot/_/-.
HELP
}

fail() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

read_value() {
  local value
  if [[ -r "$1" ]] && IFS= read -r value <"$1"; then
    printf '%s' "$value"
  fi
}

number() {
  local value
  value="$(read_value "$1")"
  [[ "$value" =~ ^[0-9]+$ ]] && printf '%s' "$value"
  return 0
}

csv_row() {
  local value separator=''
  for value in "$@"; do
    value="${value//$'\r'/ }"
    value="${value//$'\n'/ }"
    value="${value//\"/\"\"}"
    printf '%s"%s"' "$separator" "$value"
    separator=,
  done
  printf '\n'
}

uptime_seconds() {
  local uptime rest
  read -r uptime rest <"$PROC_ROOT/uptime"
  [[ "$uptime" =~ ^[0-9]+([.][0-9]+)?$ ]] || fail 'Invalid uptime reading.'
  printf '%s' "${uptime%%.*}"
}

format_duration() {
  local seconds="$1"
  printf '%dh %02dm %02ds' "$((seconds / 3600))" "$((seconds / 60 % 60))" "$((seconds % 60))"
}

battery_watts() {
  local battery="$1" power current voltage
  power="$(number "$battery/power_now")"
  current="$(number "$battery/current_now")"
  voltage="$(number "$battery/voltage_now")"
  awk -v p="$power" -v c="$current" -v v="$voltage" 'BEGIN {
    if (p != "") printf "%.3f", p / 1e6
    else if (c != "" && v != "") printf "%.3f", c * v / 1e12
  }'
}

battery_stats() {
  local battery="$1" status
  status="$(read_value "$battery/status")"
  printf '\nBattery: %s\n  Status: %s\n' "${battery##*/}" "${status:-unavailable}"
  awk -v pct="$(number "$battery/capacity")" -v w="$(battery_watts "$battery")" \
    -v en="$(number "$battery/energy_now")" -v ef="$(number "$battery/energy_full")" \
    -v ed="$(number "$battery/energy_full_design")" -v cn="$(number "$battery/charge_now")" \
    -v cf="$(number "$battery/charge_full")" -v cd="$(number "$battery/charge_full_design")" \
    -v v="$(number "$battery/voltage_now")" -v nominal="$(number "$battery/voltage_min_design")" \
    -v cycles="$(number "$battery/cycle_count")" -v status="$status" ' 
    function capacity(e, c) {
      if (e != "") return sprintf("%.2f Wh", e / 1e6)
      if (c != "" && nominal > 0) return sprintf("%.2f Wh", c * nominal / 1e12)
      if (c != "") return sprintf("%.0f mAh", c / 1000)
      return "unavailable"
    }
    BEGIN {
      printf "  Charge: %s\n", (pct != "" ? pct "%" : "unavailable")
      printf "  Reported full: %s\n", capacity(ef, cf)
      printf "  Design capacity: %s\n", capacity(ed, cd)
      health = "unavailable"
      if (ef != "" && ed > 0) health = sprintf("%.1f%%", ef / ed * 100)
      else if (cf != "" && cd > 0) health = sprintf("%.1f%%", cf / cd * 100)
      printf "  Health (full/design): %s\n", health
      printf "  Cycle count: %s\n", (cycles != "" ? cycles : "unavailable")
      printf "  Battery power: %s\n", (w != "" ? w " W" : "unavailable")
      remaining = -1
      if (status == "Discharging" && w > 0) {
        if (en != "") remaining = en / 1e6 / w * 3600
        else if (cn != "" && v > 0) remaining = cn * v / 1e12 / w * 3600
      }
      if (remaining >= 0)
        printf "  Estimated time left: %dh %02dm\n", int(remaining / 3600), int(remaining / 60) % 60
      else print "  Estimated time left: unavailable"
    }'
}

serial_id() {
  local value
  value="$(read_value "$SYS_ROOT/class/dmi/id/product_serial")"
  case "${value,,}" in
    '' | *'to be filled'* | *'default string'* | unknown | none | 'not available' | 'n/a' | 'not specified' | 'system serial number' | '0') return ;;
  esac
  [[ ! "$value" =~ ^0+$ ]] || return
  value="${value//[^a-zA-Z0-9._-]/_}"
  [[ "$value" =~ ^[a-zA-Z0-9] ]] || value="serial_$value"
  printf '%s' "${value:0:64}"
}

show_results() {
  local directory="$1" file found=0
  for file in "$directory"/battery-test-*.csv; do
    [[ -f "$file" ]] || continue
    found=1
    printf '\nFile:\n'
    printf '%s\n' "${file##*/}" | fold -w 78
    awk -F '","' '
      function reported(energy, charge, nominal) {
        if (energy ~ /^[0-9]+$/ && energy > 0) return sprintf("%.2f Wh", energy / 1000000)
        if (charge ~ /^[0-9]+$/ && charge > 0) {
          if (nominal ~ /^[0-9]+$/ && nominal > 0)
            return sprintf("%.2f Wh (nominal)", charge * nominal / 1e12)
          return sprintf("%.0f mAh", charge / 1000)
        }
        return "unavailable"
      }
      function duration(seconds) {
        return sprintf("%dh %02dm %02ds", int(seconds / 3600), int(seconds / 60) % 60, seconds % 60)
      }
      function capacity_wh(energy, charge, nominal) {
        if (energy ~ /^[0-9]+$/ && energy > 0) return energy / 1000000
        if (charge ~ /^[0-9]+$/ && charge > 0 && nominal ~ /^[0-9]+$/ && nominal > 0)
          return charge * nominal / 1e12
        return 0
      }
      function sudden_drop(b, t, p, utc, valid, reset, i, start, event) {
        valid = t ~ /^[0-9]+$/ && p ~ /^[0-9]+$/ && p <= 100
        if (!(b in window_head)) window_head[b] = 1
        reset = !valid || (window_tail[b] >= window_head[b] &&
          (t <= sample_time[b, window_tail[b]] || p > sample_percent[b, window_tail[b]]))
        if (reset) active_event[b] = 0
        while (window_head[b] <= window_tail[b] &&
          (reset || t - sample_time[b, window_head[b]] > 30)) {
          i = window_head[b]++
          delete sample_time[b, i]
          delete sample_percent[b, i]
          delete sample_utc[b, i]
        }
        if (!valid) return
        if (window_tail[b] >= window_head[b] && p < sample_percent[b, window_tail[b]]) {
          for (i = window_head[b]; i <= window_tail[b]; i++)
            if (p + 10 <= sample_percent[b, i] &&
              (!start || sample_percent[b, i] >= sample_percent[b, start])) start = i
          if (start) {
            event = active_event[b]
            if (!event || sample_time[b, start] > drop_end_time[b, event]) {
              event = ++drop_count[b]
              active_event[b] = event
              drop_start_time[b, event] = sample_time[b, start]
              drop_start_percent[b, event] = sample_percent[b, start]
              drop_start_utc[b, event] = sample_utc[b, start]
            }
            drop_end_time[b, event] = t
            drop_end_percent[b, event] = p
            drop_end_utc[b, event] = utc
          }
        }
        i = ++window_tail[b]
        sample_time[b, i] = t
        sample_percent[b, i] = p
        sample_utc[b, i] = utc
      }
      NR > 1 && (NF == 15 || NF == 17 || NF == 19 || NF == 22) && /"$/ {
        gsub(/^"|"$/, "")
        id = NF >= 17 ? $16 : "legacy (no ID)"
        workload = NF >= 19 ? $18 : "not recorded (older CSV)"
        operations = NF == 22 ? $20 : ""
        period = NF == 22 ? $21 : ""
        stress_version = NF == 22 ? $22 : ""
        b = $4
        sudden_drop(b, $2, $6, $1)
        last[b] = "  Last reading: " $1 "\n  Status: " $5 "\n  Charge: " ($6 != "" ? $6 "%" : "unavailable") "\n  Time since unplugging: " ($3 != "" ? duration($3) : "not observed")
        if (NF >= 19) last[b] = last[b] "\n  Workload phase: " $19
        health[b] = "unavailable"
        if ($9 != "" && $10 > 0) health[b] = sprintf("%.1f%%", $9 / $10 * 100)
        else if ($12 != "" && $13 > 0) health[b] = sprintf("%.1f%%", $12 / $13 * 100)
        full[b] = reported($9, $12, NF >= 17 ? $17 : "")
        design[b] = reported($10, $13, NF >= 17 ? $17 : "")
        design_wh[b] = capacity_wh($10, $13, NF >= 17 ? $17 : "")
        valid_power = $5 == "Discharging" && $7 ~ /^[0-9]+([.][0-9]+)?$/ && $2 ~ /^[0-9]+$/
        if (valid_power && previous_power[b] && $2 > time[b]) {
          seconds = $2 - time[b]
          total[b] += (power[b] + $7) / 2 * seconds / 3600
          discharge_seconds[b] += seconds
        }
        previous_power[b] = valid_power
        valid = valid_power && $6 ~ /^[0-9]+$/ && $6 <= 100
        if (valid && previous[b] && $2 > time[b] && $6 <= percent[b]) {
          wh = (power[b] + $7) / 2 * ($2 - time[b]) / 3600
          segment[b] += wh
          drop = initial[b] - $6
          if (drop >= 10 && drop >= best_drop[b]) {
            estimate[b] = segment[b] * 100 / drop
            best_drop[b] = drop
          }
        } else {
          segment[b] = 0
          initial[b] = $6
        }
        previous[b] = valid
        time[b] = $2; power[b] = $7; percent[b] = $6
      }
      END {
        if (id != "") {
          print "Run ID: " id
          print "Workload: " workload
          if (workload == "light-v1")
            print "  One CPU: 15% baseline; 80% for 2s every 30s; discharge only."
          if (workload == "light-fixed-v2" || workload == "medium-fixed-v1" || workload == "heavy-fixed-v1") {
            printf "  One CPU: %s int64 operations every %ss; discharge only.\n", operations, period
            print "  stress-ng version: " stress_version
          }
        }
        for (b in last) {
          print "\nBattery: " b
          print last[b]
          printf "  Average power: %s\n", (discharge_seconds[b] > 0 ? sprintf("%.3f W", total[b] * 3600 / discharge_seconds[b]) : "unavailable")
          printf "  Estimated full capacity: %s\n", (best_drop[b] >= 10 ? sprintf("%.2f Wh", estimate[b]) : "unavailable")
          printf "  Estimated health (estimated/design): %s\n", (best_drop[b] >= 10 && design_wh[b] > 0 ? sprintf("%.1f%%", estimate[b] / design_wh[b] * 100) : "unavailable")
          if (best_drop[b] < 10) print "  Needs continuous readings and >=10-point drop."
          printf "  System full capacity: %s\n", full[b]
          printf "  System design capacity: %s\n", design[b]
          printf "  Health (full/design): %s\n", health[b]
          printf "  Sudden charge drops: %s\n", (drop_count[b] ? drop_count[b] : "none detected")
          for (event = 1; event <= drop_count[b]; event++) {
            printf "    Drop %d: %d%% -> %d%% (%d percentage points)\n", event, drop_start_percent[b, event], drop_end_percent[b, event], drop_start_percent[b, event] - drop_end_percent[b, event]
            printf "    Duration: %d seconds\n", drop_end_time[b, event] - drop_start_time[b, event]
            printf "    From: %s\n", drop_start_utc[b, event]
            printf "    To: %s\n", drop_end_utc[b, event]
          }
        }
        if (id == "") print "  No complete samples."
      }
    ' "$file"
  done
  ((found)) || printf 'No previous battery tests in %s\n' "$directory"
  printf '\nResults end at the last saved sample.\nPower loss has no final record.\n'
}

big_timer() {
  local seconds="$1" text digit row pattern
  local -a glyphs=(
    ' ### |#   #|#   #|#   #| ### '
    '  #  | ##  |  #  |  #  | ### '
    ' ### |#   #|   # |  #  |#####'
    '#### |    #| ### |    #|#### '
    '#   #|#   #|#####|    #|    #'
    '#####|#    |#### |    #|#### '
    ' ### |#    |#### |#   #| ### '
    '#####|    #|   # |  #  | #   '
    ' ### |#   #| ### |#   #| ### '
    ' ### |#   #| ####|    #| ### '
  )
  printf -v text '%02d:%02d:%02d' "$((seconds / 3600))" "$((seconds / 60 % 60))" "$((seconds % 60))"
  printf '\033[H\033[2JTime since unplugging: %s\n\n' "$text"
  for ((row = 0; row < 5; row++)); do
    for ((digit = 0; digit < ${#text}; digit++)); do
      if [[ "${text:digit:1}" == : ]]; then
        pattern='     |  #  |     |  #  |     '
      else
        pattern="${glyphs[${text:digit:1}]}"
      fi
      printf '%s  ' "${pattern:row*6:5}"
    done
    printf '\n'
  done
}

# Worker state must survive main's scope for the EXIT trap.
load_pid=''

stop_load() {
  if [[ -n "$load_pid" ]]; then
    kill -TERM "$load_pid" 2>/dev/null || true
    wait "$load_pid" 2>/dev/null || true
    load_pid=''
  fi
}

update_load() {
  [[ "$workload" != idle ]] || return 0
  local now="$1" battery discharging=0
  shift
  if [[ -n "$load_pid" ]] && ! kill -0 "$load_pid" 2>/dev/null; then
    if wait "$load_pid"; then
      load_pid=''
    else
      load_pid=''
      fail "${workload^} workload failed; test aborted."
    fi
  fi
  for battery in "$@"; do
    if [[ "$(read_value "$battery/status")" == Discharging ]]; then
      discharging=1
      break
    fi
  done
  if ((discharging == 0)); then
    stop_load
    load_next=''
    load_phase=paused
    return
  fi
  load_phase=resting
  [[ -z "$load_pid" ]] || load_phase=working
  [[ -n "$load_next" ]] || load_next="$now"
  ((now >= load_next)) || return 0
  # Advance to the next future slot, skipping starts while a batch is running.
  load_next=$((load_next + ((now - load_next) / work_period + 1) * work_period))
  [[ -z "$load_pid" ]] || return 0
  stress-ng --cpu 1 --cpu-method int64 --cpu-ops "$work_ops" --seed 1 --quiet &
  load_pid=$!
  load_phase=working
}

main() {
  local output_dir interval=10 explicit_output=0 filesystem file battery action=auto choice tick default_id run_id=''
  local now elapsed='' discharge_start='' timestamp status
  local current voltage watts present timer_text
  local workload=idle load_profile=idle load_phase=idle load_next=''
  local work_ops='' work_period='' saved_ops='' saved_period='' stress_version=''
  local explicit_ops=0 explicit_period=0
  local load_choice default_load_choice
  local -a batteries=()
  output_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
  SYS_ROOT="${ANDRASER_BATTERY_SYS_ROOT:-/sys}"
  PROC_ROOT="${ANDRASER_BATTERY_PROC_ROOT:-/proc}"
  while (($#)); do
    case "$1" in
      --help | -h)
        usage
        return
        ;;
      --start)
        action=start
        shift
        ;;
      --results)
        action=results
        shift
        ;;
      --load)
        (($# >= 2)) || fail "Missing value for $1."
        workload="$2"
        shift 2
        ;;
      --work-ops | --work-period)
        (($# >= 2)) || fail "Missing value for $1."
        if [[ "$1" == --work-ops ]]; then
          work_ops="$2"
          explicit_ops=1
        else
          work_period="$2"
          explicit_period=1
        fi
        shift 2
        ;;
      --id)
        (($# >= 2)) || fail "Missing value for $1."
        run_id="$2"
        shift 2
        ;;
      --interval | --output-dir)
        (($# >= 2)) || fail "Missing value for $1."
        if [[ "$1" == --interval ]]; then
          interval="$2"
        else
          output_dir="$2"
          explicit_output=1
        fi
        shift 2
        ;;
      *) fail "Unknown option: $1" ;;
    esac
  done
  if [[ ! "$interval" =~ ^[1-9][0-9]{0,3}$ ]] || ((interval > 3600)); then
    fail 'Interval must be an integer from 1 to 3600 seconds.'
  fi
  case "$workload" in
    idle | light | medium | heavy) ;;
    *) fail 'Load must be idle, light, medium or heavy.' ;;
  esac
  if ((explicit_ops)) && { [[ ! "$work_ops" =~ ^[1-9][0-9]{0,8}$ ]] || ((work_ops > 100000000)); }; then
    fail 'Work operations must be an integer from 1 to 100000000.'
  fi
  if ((explicit_period)) && { [[ ! "$work_period" =~ ^[1-9][0-9]{0,3}$ ]] || ((work_period > 3600)); }; then
    fail 'Work period must be an integer from 1 to 3600 seconds.'
  fi
  [[ -d "$output_dir" && -w "$output_dir" ]] || fail 'Output directory must exist and be writable.'
  printf 'Current battery statistics\n'
  for battery in "$SYS_ROOT"/class/power_supply/*; do
    [[ "$(read_value "$battery/type")" == Battery ]] || continue
    [[ "$(read_value "$battery/present")" != 0 ]] || continue
    battery_stats "$battery"
  done
  printf '\n'
  if [[ "$action" == auto && -t 0 ]]; then
    printf '1) Start battery test\n2) Read previous results\nChoice [1]: '
    IFS= read -r choice || return 1
    case "$choice" in
      1 | '')
        action=start
        case "$workload" in
          idle) default_load_choice=1 ;;
          light) default_load_choice=2 ;;
          medium) default_load_choice=3 ;;
          heavy) default_load_choice=4 ;;
        esac
        printf '\nSelect test load:\n1) Idle\n2) Light\n3) Medium\n4) Heavy\nChoice [%s]: ' "$default_load_choice"
        IFS= read -r load_choice || return 1
        case "${load_choice:-$default_load_choice}" in
          1) workload=idle ;;
          2) workload=light ;;
          3) workload=medium ;;
          4) workload=heavy ;;
          *) fail 'Choose 1, 2, 3 or 4 for the test load.' ;;
        esac
        ;;
      2) action=results ;;
      *) fail 'Choose 1 or 2.' ;;
    esac
  fi
  if [[ "$action" == results ]]; then
    show_results "$output_dir"
    return
  fi
  case "$workload" in
    idle | light)
      work_ops="${work_ops:-100000}"
      work_period="${work_period:-30}"
      load_profile="$workload"
      [[ "$workload" != light ]] || load_profile=light-fixed-v2
      ;;
    medium)
      work_ops="${work_ops:-1000000}"
      work_period="${work_period:-10}"
      load_profile=medium-fixed-v1
      ;;
    heavy)
      work_ops="${work_ops:-10000000}"
      work_period="${work_period:-1}"
      load_profile=heavy-fixed-v1
      ;;
  esac
  if [[ "$workload" != idle ]]; then
    command -v stress-ng >/dev/null || fail "${workload^} load requires stress-ng; install it in the live environment."
    stress_version="$(stress-ng --version | awk 'NR == 1 { gsub(/,/, "", $3); print $3 }')" || fail 'Cannot read stress-ng version.'
    [[ -n "$stress_version" ]] || fail 'Cannot read stress-ng version.'
    load_phase=paused
    saved_ops="$work_ops"
    saved_period="$work_period"
  fi
  if ((explicit_output == 0)); then
    filesystem="$(findmnt -n -o FSTYPE -T "$output_dir")" || fail 'Cannot identify output filesystem.'
    case "$filesystem" in
      tmpfs | ramfs | overlay | squashfs | iso9660 | aufs | '')
        fail 'Copy this script to the writable USB scripts directory, or choose a persistent --output-dir.'
        ;;
    esac
  fi
  for battery in "$SYS_ROOT"/class/power_supply/*; do
    [[ "$(read_value "$battery/type")" == Battery ]] || continue
    present="$(read_value "$battery/present")"
    [[ "$present" != 0 ]] || continue
    batteries+=("$battery")
  done
  ((${#batteries[@]})) || fail 'No battery reported by Linux.'
  default_id="$(serial_id)"
  if [[ -z "$run_id" && -n "$default_id" ]]; then
    if [[ -t 0 ]]; then
      printf 'Run ID [%s]: ' "$default_id"
      IFS= read -r run_id || fail 'Run ID prompt interrupted.'
    fi
    run_id="${run_id:-$default_id}"
  fi
  while [[ -z "$run_id" ]]; do
    printf 'Run ID (serial unavailable): '
    IFS= read -r run_id || fail 'Run ID is required; use --id when serial is unavailable.'
    [[ -n "$run_id" ]] || printf 'Run ID cannot be empty.\n'
  done
  [[ "$run_id" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$ ]] ||
    fail 'Run ID must be 1-64 characters: letters, digits, dot, underscore or hyphen; start with a letter or digit.'
  file="$(mktemp "$output_dir/battery-test-$run_id-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX.csv")"
  csv_row utc elapsed_seconds since_first_discharge_seconds battery status capacity_percent power_w energy_now_uwh energy_full_uwh energy_full_design_uwh charge_now_uah charge_full_uah charge_full_design_uah voltage_uv current_ua run_id voltage_min_design_uv workload_profile workload_phase work_ops work_period_seconds stress_ng_version >"$file"
  sync -f "$file" || fail "Cannot flush $file."
  printf 'Saving every %s seconds to %s\nUnplug power when ready. Stop with Ctrl+C.\n' "$interval" "$file"
  printf 'Workload: %s\n' "$load_profile"
  if [[ "$workload" != idle ]]; then
    printf 'One CPU: %s int64 operations every %ss, while discharging.\n' "$work_ops" "$work_period"
    printf 'stress-ng version: %s\n' "$stress_version"
  fi
  trap stop_load EXIT
  trap 'printf "\nStopped. Saved samples: %s\n" "$file"; exit 130' INT
  trap 'exit 143' TERM
  while true; do
    now="$(uptime_seconds)"
    timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    update_load "$now" "${batteries[@]}"
    for battery in "${batteries[@]}"; do
      status="$(read_value "$battery/status")"
      if [[ "$status" == Discharging && -z "$discharge_start" ]]; then
        discharge_start="$now"
      fi
    done
    elapsed=''
    [[ -z "$discharge_start" ]] || elapsed=$((now - discharge_start))
    timer_text=waiting
    [[ -z "$elapsed" ]] || timer_text="$(format_duration "$elapsed")"
    for battery in "${batteries[@]}"; do
      status="$(read_value "$battery/status")"
      current="$(number "$battery/current_now")"
      voltage="$(number "$battery/voltage_now")"
      watts="$(battery_watts "$battery")"
      csv_row "$timestamp" "$elapsed" "$elapsed" "${battery##*/}" "$status" \
        "$(number "$battery/capacity")" "$watts" \
        "$(number "$battery/energy_now")" "$(number "$battery/energy_full")" "$(number "$battery/energy_full_design")" \
        "$(number "$battery/charge_now")" "$(number "$battery/charge_full")" "$(number "$battery/charge_full_design")" \
        "$voltage" "$current" "$run_id" "$(number "$battery/voltage_min_design")" "$load_profile" "$load_phase" "$saved_ops" "$saved_period" "$stress_version" >>"$file"
    done
    sync -f "$file" || fail "Cannot flush $file."
    printf '%s time-since-unplugging=%s; sample saved\n' "$timestamp" "$timer_text"
    for ((tick = 0; tick < interval; tick++)); do
      update_load "$(uptime_seconds)" "${batteries[@]}"
      if [[ -t 1 ]]; then
        if [[ -n "$discharge_start" ]]; then
          big_timer "$(($(uptime_seconds) - discharge_start))"
        else
          printf '\033[H\033[2JWaiting for unplugging the charging cable...\n'
        fi
        printf '\nRun ID: %s\nSaving to %s\nSample interval: %ss. Ctrl+C stops the test.\n' "$run_id" "$file" "$interval"
        printf 'Workload: %s (%s)\n' "$load_profile" "$load_phase"
        for battery in "${batteries[@]}"; do
          battery_stats "$battery"
        done
      fi
      sleep 1
    done
  done
}

main "$@"
