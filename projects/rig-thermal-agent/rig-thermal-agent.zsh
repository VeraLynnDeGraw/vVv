#!/usr/bin/env zsh

WARN_C="${RIG_TEMP_WARN_C:-85.0}"
CRIT_C="${RIG_TEMP_CRIT_C:-95.0}"
INTERVAL_SEC="${RIG_TEMP_INTERVAL:-10}"
AUTO_SAVER="${RIG_AUTO_POWER_SAVER:-1}"
HWMON_CHIPS="${RIG_HWMON_CHIPS:-}"
HWMON_LABELS="${RIG_HWMON_LABELS:-}"

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/rig-thermal-agent"
ALERT_LOG="$STATE_DIR/alerts.log"
ALERT_STATE_FILE="$STATE_DIR/in_alert_state"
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


  for hw in /sys/class/hwmon/hwmon*(/N); do
    local chip_name inp lbl_path lbl_text
    chip_name="$(<"$hw/name" 2>/dev/null)"
    chip_name="${chip_name:-hwmon}"
    if [[ -n "$HWMON_CHIPS" ]] && ! [[ "$chip_name" =~ ^(${HWMON_CHIPS})$ ]]; then
      continue
    fi
    for inp in "$hw"/temp*_input(N); do
      raw_mc="$(<"$inp" 2>/dev/null)"
      [[ "$raw_mc" =~ ^-?[0-9]+$ ]] || continue
      lbl_path="${inp%_input}_label"
      if [[ -r "$lbl_path" ]]; then
        lbl_text="$(<"$lbl_path" 2>/dev/null)"
      else
        lbl_text="${inp:t:r}"
      fi
      if [[ -n "$HWMON_LABELS" ]] && ! [[ "$lbl_text" =~ (${HWMON_LABELS}) ]]; then
        continue
      fi
      sensor_name="${chip_name}:${lbl_text}"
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

trim_logs() {
  local max_alerts="${RIG_MAX_ALERT_LINES:-500}"
  local max_rows="${RIG_MAX_LOG_ROWS:-200}"
  local tmp_file

  if [[ -f "$ALERT_LOG" ]]; then
    tmp_file="${ALERT_LOG}.tmp.$$"
    tail -n "$max_alerts" "$ALERT_LOG" > "$tmp_file" && mv -f "$tmp_file" "$ALERT_LOG"
  fi

  if [[ -f "$VAULT_LOG" ]]; then
    tmp_file="${VAULT_LOG}.tmp.$$"
    {
      head -n 3 "$VAULT_LOG"
      tail -n +4 "$VAULT_LOG" | tail -n "$max_rows"
    } > "$tmp_file" && mv -f "$tmp_file" "$VAULT_LOG"
  fi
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
    trim_logs
  fi

  if awk -v p="$peak_c" -v crit="$CRIT_C" 'BEGIN { exit !(p + 0 >= crit + 0) }'; then
    print -r -- "[$ts] CRITICAL peak=${peak_c}C (>= ${CRIT_C}C) | ${details}" | tee -a "$ALERT_LOG" >&2
    : > "$ALERT_STATE_FILE"
    trim_logs
    if [[ "$AUTO_SAVER" == "1" ]] && command -v powerprofilesctl >/dev/null 2>&1; then
      profile_now="$(powerprofilesctl get 2>/dev/null)"
      if [[ "$profile_now" != "power-saver" ]]; then
        powerprofilesctl set power-saver 2>/dev/null && print -r -- "[$ts] Switched power profile to power-saver." >> "$ALERT_LOG"
      fi
    fi
  elif awk -v p="$peak_c" -v warn="$WARN_C" 'BEGIN { exit !(p + 0 >= warn + 0) }'; then
    print -r -- "[$ts] WARN peak=${peak_c}C (>= ${WARN_C}C) | ${details}" | tee -a "$ALERT_LOG" >&2
    : > "$ALERT_STATE_FILE"
    trim_logs
    if [[ "$AUTO_SAVER" == "1" ]] && command -v powerprofilesctl >/dev/null 2>&1; then
      profile_now="$(powerprofilesctl get 2>/dev/null)"
      if [[ "$profile_now" != "power-saver" ]]; then
        powerprofilesctl set power-saver 2>/dev/null && print -r -- "[$ts] Switched power profile to power-saver." >> "$ALERT_LOG"
      fi
    fi
  else
    if [[ -f "$ALERT_STATE_FILE" ]]; then
      rm -f "$ALERT_STATE_FILE"
      print -r -- "[$ts] SETTLE-DOWN WARNING: peak cooled back to ${peak_c}C (< ${WARN_C}C) after thermal spike | ${details}" | tee -a "$ALERT_LOG"
      trim_logs
    else
      print -r -- "[$ts] OK peak=${peak_c}C | ${details}"
    fi
  fi
}

run_loop() {
  local snap_flag="${1:-0}"
  while true; do
    step_once "$snap_flag"
    sleep "$INTERVAL_SEC"
  done
}

show_menu_board() {
  local cur_profile snap_live
  cur_profile="$(powerprofilesctl get 2>/dev/null || print -r -- "n/a")"
  snap_live="$(collect_readings)"
  local snap_peak="${snap_live#*|}"
  snap_peak="${snap_peak%%|*}"
  local snap_details="${snap_live##*|}"

  print ""
  print "=================================================================="
  print "                 RIG-THERMAL-AGENT : MENU BOARD                   "
  print "=================================================================="
  print -r -- "  Live Peak : ${snap_peak}C   |   Warn: ${WARN_C}C   |   Crit: ${CRIT_C}C"
  print -r -- "  Profile   : ${cur_profile}   |   Auto-Saver: ${AUTO_SAVER}   |   Interval: ${INTERVAL_SEC}s"
  print -r -- "  Sensors   : ${snap_details:-none}"
  print "------------------------------------------------------------------"
  print "  [1] Run single thermal check (once)"
  print "  [2] Take snapshot to vVv thermal-log.md (snap)"
  print "  [3] Start live watch loop (watch, Ctrl+C to stop)"
  print "  [4] View recent alert log (alerts)"
  print "  [5] View saved vVv thermal-log.md (log)"
  print "  [6] Open Help Menu (help)"
  print "  [7] Exit"
  print "=================================================================="
}

show_help_menu() {
  print ""
  print "=================================================================="
  print "                 RIG-THERMAL-AGENT : HELP MENU                    "
  print "=================================================================="
  print "  CLI COMMANDS:"
  print "    rig-thermal-agent              Open interactive menu board"
  print "    rig-thermal-agent menu         Open interactive menu board"
  print "    rig-thermal-agent once         Run a single temperature check"
  print "    rig-thermal-agent snap         Check and log row to vVv/notes/thermal-log.md"
  print "    rig-thermal-agent watch        Poll continuously every RIG_TEMP_INTERVAL sec"
  print "    rig-thermal-agent alerts       Print last 30 lines of alerts.log"
  print "    rig-thermal-agent log          Print last 20 lines of vVv/notes/thermal-log.md"
  print "    rig-thermal-agent help         Show this help menu"
  print ""
  print "  ENVIRONMENT VARIABLES:"
  print "    RIG_TEMP_WARN_C        Warning threshold in C (default: 85.0)"
  print "    RIG_TEMP_CRIT_C        Critical threshold in C (default: 95.0)"
  print "    RIG_TEMP_INTERVAL      Watch poll delay in seconds (default: 10)"
  print "    RIG_AUTO_POWER_SAVER   Set to 1 to switch to power-saver on threshold (default: 1)"
  print ""
  print "  PATHS:"
  print "    Vault log : /home/vlsa10011/vVv/notes/thermal-log.md"
  print "    Alert log : ${ALERT_LOG}"
  print "=================================================================="
}

run_menu() {
  local choice
  while true; do
    show_menu_board
    vared -p "Select [1-7]: " choice
    case "$choice" in
      1) print ""; step_once 0 ;;
      2) print ""; step_once 1 ;;
      3) print ""; run_loop 0 ;;
      4)
        print ""
        if [[ -f "$ALERT_LOG" ]]; then
          tail -n 30 "$ALERT_LOG"
        else
          print "No alerts logged yet."
        fi
        ;;
      5)
        print ""
        if [[ -f "$VAULT_LOG" ]]; then
          tail -n 20 "$VAULT_LOG"
        else
          print "No thermal-log.md snapshot file yet."
        fi
        ;;
      6) show_help_menu ;;
      7|q|Q) break ;;
      *) print -r -- "Invalid selection: $choice" ;;
    esac
  done
}

case "${1:-menu}" in
  menu) run_menu ;;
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
  log)
    if [[ -f "$VAULT_LOG" ]]; then
      tail -n 20 "$VAULT_LOG"
    else
      print "No thermal-log.md snapshot file yet."
    fi
    ;;
  help|-h|--help) show_help_menu ;;
  *) print -u2 -r -- "Unknown command: $1"; show_help_menu; exit 1 ;;
esac
