#!/usr/bin/env zsh

show_help() {
  cat <<'HELP'
Usage: rig-probe [command]

Commands:
  menu      Open interactive diagnostic menu (default when no args)
  all       Run battery, CPU, and GPU checks once
  battery   Inspect AC0/BAT0 sysfs and upower status
  cpu       Inspect power profile, governor, EPP, boost, and core clocks
  gpu       Inspect NVIDIA GPU state and active processes
  help      Show this help message
HELP
}

check_battery() {
  print "=== Power Supply & Battery (AC0 / BAT0) ==="
  for ps_dir in /sys/class/power_supply/*(/N); do
    local name="${ps_dir:t}"
    local type_val online_val status_val cap_val en_now_val pwr_now_val volt_val thresh_val
    type_val="$(<"$ps_dir/type" 2>/dev/null)"
    online_val="$(<"$ps_dir/online" 2>/dev/null)"
    status_val="$(<"$ps_dir/status" 2>/dev/null)"
    cap_val="$(<"$ps_dir/capacity" 2>/dev/null)"
    en_now_val="$(<"$ps_dir/energy_now" 2>/dev/null)"
    pwr_now_val="$(<"$ps_dir/power_now" 2>/dev/null)"
    volt_val="$(<"$ps_dir/voltage_now" 2>/dev/null)"
    thresh_val="$(<"$ps_dir/charge_control_end_threshold" 2>/dev/null)"

    print -r -- "- ${name} (type=${type_val:-n/a}): online=${online_val:-n/a} status=${status_val:-n/a} cap=${cap_val:-n/a}% energy_now=${en_now_val:-n/a} power_now=${pwr_now_val:-n/a} volt_now=${volt_val:-n/a} end_thresh=${thresh_val:-n/a}"
  done

  if command -v upower >/dev/null 2>&1; then
    local bat_dev
    bat_dev="$(upower -e 2>/dev/null | grep -iE 'BAT|battery' | head -n 1)"
    if [[ -n "$bat_dev" ]]; then
      print "--- upower summary ($bat_dev) ---"
      upower -i "$bat_dev" 2>/dev/null | grep -E "state:|energy:|energy-full:|energy-rate:|percentage:|charge-start-threshold:|charge-end-threshold:"
    fi
  fi
}

check_cpu() {
  print "=== CPU Power Profile & Clocks ==="
  if command -v powerprofilesctl >/dev/null 2>&1; then
    print "Active profile: $(powerprofilesctl get 2>/dev/null)"
  fi

  local driver gov epp min_khz max_khz
  driver="$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver 2>/dev/null)"
  gov="$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)"
  epp="$(cat /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference 2>/dev/null)"
  min_khz="$(cat /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_min_freq 2>/dev/null)"
  max_khz="$(cat /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq 2>/dev/null)"

  print "Driver: ${driver:-n/a} | Governor: ${gov:-n/a} | EPP: ${epp:-n/a}"
  if [[ -n "$min_khz" && -n "$max_khz" ]]; then
    awk -v lo="$min_khz" -v hi="$max_khz" 'BEGIN { printf "Hardware limits: %.1f MHz - %.2f GHz\n", lo/1000, hi/1000000 }'
  fi
  if [[ -f /sys/devices/system/cpu/intel_pstate/no_turbo ]]; then
    if [[ "$(</sys/devices/system/cpu/intel_pstate/no_turbo)" == "1" ]]; then
      print "Turbo Boost: off (no_turbo=1)"
    else
      print "Turbo Boost: on (no_turbo=0)"
    fi
  fi

  awk '{printf "cpu%d: %.1f MHz  ", i++, $1/1000; if (i%4==0) printf "\n"} END {if (i%4!=0) printf "\n"}' /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq 2>/dev/null
}

check_gpu() {
  print "=== GPU Status ==="
  if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi --query-gpu=name,pstate,temperature.gpu,power.draw,power.limit,memory.used,memory.total,utilization.gpu --format=csv,noheader 2>/dev/null
    print "--- Active GPU Compute/Graphics Processes ---"
    nvidia-smi --query-compute-apps=pid,process_name,used_gpu_memory --format=csv,noheader 2>/dev/null
    ps -eo pid,comm,args --sort=-pcpu 2>/dev/null | grep -E "plasmashell|kwin_wayland|firefox|kitty|systemsettings" | head -n 10
  else
    print "nvidia-smi not found."
  fi
}

run_menu() {
  local choice
  while true; do
    print ""
    print "╔══════════════════════════════════════════════════════╗"
    print "║           RIG-PROBE: DIAGNOSTIC MENU                 ║"
    print "╚══════════════════════════════════════════════════════╝"
    print "1) Run full check (battery + CPU + GPU)"
    print "2) Check AC0 / BAT0 battery & power supply"
    print "3) Check power profile, governor, boost & CPU clocks"
    print "4) Check NVIDIA GPU state & active processes"
    print "5) Show CLI help"
    print "6) Exit"
    vared -p "Choose [1-6]: " choice

    case "$choice" in
      1) print ""; check_battery; print ""; check_cpu; print ""; check_gpu ;;
      2) print ""; check_battery ;;
      3) print ""; check_cpu ;;
      4) print ""; check_gpu ;;
      5) print ""; show_help ;;
      6|q|Q) break ;;
      *) print "Invalid choice: $choice" ;;
    esac
  done
}

case "${1:-menu}" in
  menu) run_menu ;;
  all) check_battery; print ""; check_cpu; print ""; check_gpu ;;
  battery) check_battery ;;
  cpu) check_cpu ;;
  gpu) check_gpu ;;
  help|-h|--help) show_help ;;
  *) print -u2 "Unknown command: $1"; show_help; exit 1 ;;
esac
