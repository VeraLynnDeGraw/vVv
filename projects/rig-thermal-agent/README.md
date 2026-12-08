# rig-thermal-agent

Lightweight Zsh thermal & power guard for Arch Linux (`Strix GL704GW`), stored inside `/home/vlsa10011/vVv/projects/rig-thermal-agent`.

- Monitors `/sys/class/thermal/thermal_zone*`, `/sys/class/hwmon/hwmon*`, and `nvidia-smi` GPU temperatures.
- Logs alerts to `~/.local/state/rig-thermal-agent/alerts.log` and optional snapshots to `/home/vlsa10011/vVv/notes/thermal-log.md`.
- Optionally shifts `powerprofilesctl` to `power-saver` when temperatures exceed `WARN_C` (default `85.0` C).
