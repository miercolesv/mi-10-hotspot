#!/bin/sh
# Log battery drain to /tmp/powerlog.csv (RAM; survives unplugging USB, not
# a reboot). Usage, over SSH:
#   mi10-powerlog start [interval_s]   # default 10 s
#   (unplug the cable, wait, plug it back in)
#   mi10-powerlog stop
#   mi10-powerlog report                # average drain while discharging
# current_now is in uA; on this phone it is negative while charging.

LOG=$SCRATCH/pl.csv
PIDF=/var/run/mi10-powerlog.pid
B=/sys/class/power_supply/battery

case "$1" in
start)
	[ -f "$PIDF" ] && kill "$(cat "$PIDF")" 2>/dev/null
	echo "uptime_s,status,capacity_pct,voltage_uV,current_uA,temp_dC,cpu_online,sleep_disabled" > "$LOG"
	(
		while :; do
			echo "$(cut -d' ' -f1 /proc/uptime),$(cat $B/status),$(cat $B/capacity),$(cat $B/voltage_now),$(cat $B/current_now),$(cat $B/temp),$(cat /sys/devices/system/cpu/online),$(cat /sys/module/lpm_levels/parameters/sleep_disabled 2>/dev/null)" >> "$LOG"
			sleep "${2:-10}"
		done
	) </dev/null >/dev/null 2>&1 &
	echo $! > "$PIDF"
	echo "logging every ${2:-10}s to $LOG"
	;;
stop)
	[ -f "$PIDF" ] && kill "$(cat "$PIDF")" 2>/dev/null; rm -f "$PIDF"
	echo "stopped; $(($(wc -l < "$LOG") - 1)) samples in $LOG"
	;;
report)
	awk -F, 'NR>1 && $2=="Discharging" { n++; i+=$5; v+=$4; if (!t0) t0=$1; t1=$1; c0=c0?c0:$3; c1=$3 }
		END {
			if (!n) { print "no discharging samples"; exit }
			ma=i/n/1000; mw=(i/n/1e6)*(v/n/1e6)*1000
			printf "discharging samples: %d over %.0f s\n", n, t1-t0
			printf "average current: %.0f mA, power: %.0f mW\n", ma, mw
			printf "capacity: %d%% -> %d%%\n", c0, c1
		}' "$LOG"
	;;
*)
	echo "usage: $0 start [interval_s] | stop | report"; exit 1 ;;
esac
