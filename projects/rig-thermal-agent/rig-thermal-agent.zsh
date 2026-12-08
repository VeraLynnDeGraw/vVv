#!/usr/bin/env zsh

WARN_C="${RIG_TEMP_WARN_C:-85.0}"
CRIT_C="${RIG_TEMP_CRIT_C:-95.0}"
INTERVAL_SEC="${RIG_TEMP_INTERVAL:-10}"
AUTO_SAVER="${RIG_AUTO_POWER_SAVER:-1}"

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/rig-thermal-agent"
ALERT_LOG="$STATE_DIR/alerts.log"
VAULT_LOG="/home/vlsa10011/vVv/notes/thermal-log.md"

mkdir -p "$STATE_DIR"

collect_readings() {
  local ts peak_c gpu_c line raw_mc sensor_name
  ts="$(date '+%F %T')"
  peak_c="0.0"
  gpu_c=""
  line=""

  for tz in /sys/class/thermal/thermal_zone*(/N); do
    raw_mc="$(<"$tz/temp" 2>/dev/null)"
    [[ "$raw_mc" =~ ^-?[0-9]+$ ]] || continue
    sensor_name="${tz:t}:$(<"$tz/type" 2>/dev/null)"
    awk -v s="$sensor_name" -v mc="$raw_mc" -v cur_peak="$peak_c" '
      BEGIN {
        c = mc / 1000.0
        peak = (c > cur_peak + 0) ? c : cur_peak
        printf "%.1f| %s=%.1fC", peak, s, c
      }
    ' | {
      IFS='|' read -r new_peak part
      peak_c="$new_peak"
      line="${line}${line:+, }${part# }"
    }
  done

  if command -v nvidia-smi >/dev/null 2>&1; then
    gpu_c="$(nvidia-smi --query-gpu=temperature.gpu --format=csv,noheader,nounits 2>/dev/null | head -n 1 | tr -d '[:space:]')"
    if [[ "$gpu_c" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
      awk -v g="$gpu_c" -v cur_peak="$peak_c" '
        BEGIN {
          peak = (g + 0 > cur_peak + 0) ? g + 0 : cur_peak
          printf "%.1f| nvidia_gpu=%.1fC", peak, g + 0
        }
      ' | {
        IFS='|' read -r new_peak part
        peak_c="$new_peak"
        line="${line}${line:+, }${part# }"
      }
    fi
  fi

  print -r -- "${ts}|${peak_c}|${line}"
}

step_once() {
  local write_vault_snapshot="${1:-0}"
  local record ts peak_c details profile_now
  record="$(collect_readings)"
  ts="${record%%|*}"
  local rest="${record#*|}"
  peak_c="${rest%%|*}"
  details="${rest#*|}"

  if [[ "$write_vault_snapshot" == "1" ]]; then
    if [[ ! -f "$VAULT_LOG" ]]; then
      printf "# Thermal Log\n\n| Timestamp | Peak (C) | Readings |\n| :--- | :---: | :--- |\n" > "$VAULT_LOG"
    fi
    printf "| %s | %s | %s |\n" "$ts" "$peak_c" "$details" >> "$VAULT_LOG"
  fi

  if awk -v p="$peak_c" -v crit="$CRIT_C" 'BEGIN { exit !(p + 0 >= crit + 0) }'; then
    print -r -- "[$ts] CRITICAL peak=${peak_c}C (>= ${CRIT_C}C) | ${details}" | tee -a "$ALERT_LOG" >&2
    if [[ "$AUTO_SAVER" == "1" ]] && command -v powerprofilesctl >/dev/null 2>&1; then
      profile_now="$(powerprofilesctl get 2>/dev/null)"
      if [[ "$profile_now" != "power-saver" ]]; then
        powerprofilesctl set power-saver 2>/dev/null && print -r -- "[$ts] Switched power profile to power-saver." >> "$ALERT_LOG"
      fi
    fi
  elif awk -v p="$peak_c" -v warn="$WARN_C" 'BEGIN { exit !(p + 0 >= warn + 0) }'; then
    print -r -- "[$ts] WARN peak=${peak_c}C (>= ${WARN_C}C) | ${details}" | tee -a "$ALERT_LOG" >&2
    if [[ "$AUTO_SAVER" == "1" ]] && command -v powerprofilesctl >/dev/null 2>&1; then
      profile_now="$(powerprofilesctl get 2>/dev/null)"
      if [[ "$profile_now" != "power-saver" ]]; then
        powerprofilesctl set power-saver 2>/dev/null && print -r -- "[$ts] Switched power profile to power-saver." >> "$ALERT_LOG"
      fi
    fi
  else
    print -r -- "[$ts] OK peak=${peak_c}C | ${details}"
  fi
}

run_loop() {
  local snap_flag="${1:-0}"
  while true; do
    step_once "$snap_flag"
    sleep "$INTERVAL_SEC"
  done
}

show_help() {
  cat <<'HELP'
Usage: rig-thermal-agent [command]

Commands:
  once      Run one thermal check now (default)
  snap      Run one check and append a row to /home/vlsa10011/vVv/notes/thermal-log.md
  watch     Poll temperatures every RIG_TEMP_INTERVAL seconds (default 10s) until Ctrl+C
  alerts    Show recent alert log entries
  help      Show this help message
HELP
}

case "${1:-once}" in
  once) step_once 0 ;;
  snap) step_once 1 ;;
  watch) run_loop 0 ;;
  alerts)
    if [[ -f "$ALERT_LOG" ]]; then
      tail -n 30 "$ALERT_LOG"
    else
      print "No alerts logged yet."
    fi
    ;;
  help|-h|--help) show_help ;;
  *) print -u2 "Unknown command: $1"; show_help; exit 1 ;;
esac
