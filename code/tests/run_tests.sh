#!/bin/bash
# Automatic tests. Usage: ./tests/run_tests.sh
# Uses a temporary folder and a fake notify-send, so it never touches
# your real logs and shows no popups. Takes about 45 seconds.

CODE_DIR=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
MONITOR="$CODE_DIR/event_monitor.sh"
PASS=0
FAIL=0

# Fake notify-send: writes its arguments to a file instead of a popup.
mkdir "$T/bin"
printf '#!/bin/bash\necho "$*" >> "%s/popups.txt"\n' "$T" > "$T/bin/notify-send"
chmod +x "$T/bin/notify-send"
export PATH="$T/bin:$PATH"

cat > "$T/test.conf" <<END
LOG_FILES=("$T/a.log" "$T/b.log")
KEYWORDS=(error failed segfault)
THRESHOLDS=(5 3 1)
URGENCY=(normal normal critical)
WINDOW=4
COOLDOWN=3
DATA_DIR="$T/data"
END
trap 'bash "$MONITOR" stop "$T/test.conf" >/dev/null 2>&1; rm -rf "$T"' EXIT

mon()    { bash "$MONITOR" "$1" "$T/test.conf" 2>&1; }
popups() { grep -c "$1" "$T/popups.txt"; }
events() { grep -c "$1" "$T/data/events.log"; }
# in_window KEYWORD -> the IN-WINDOW column of "status"
in_window() { mon status | awk -v k="$1" '$1 == k { print $2 }'; }
fresh()  {                      # restart with empty logs
    mon stop > /dev/null
    rm -rf "$T/data"; : > "$T/a.log"; : > "$T/b.log"; : > "$T/popups.txt"
    mon start > /dev/null
}
# check DESCRIPTION EXPECTED ACTUAL
check() {
    if [[ $2 == "$3" ]]; then
        echo "PASS  $1"; PASS=$(( PASS + 1 ))
    else
        echo "FAIL  $1 (expected '$2', got '$3')"; FAIL=$(( FAIL + 1 ))
    fi
}

fresh
check "start: monitor runs in the background" 0 "$(mon status >/dev/null; echo $?)"
check "a second start is refused" 1 "$(mon start | grep -c 'already running')"
check "flock refuses a second monitor process" 1 "$(mon run | grep -c 'already running')"
check "daemon has no controlling terminal" "?" "$(ps -o tty= -p "$(cat "$T/data/monitor.pid")" | tr -d ' ')"
check "log files are private (mode 600)" 600 "$(stat -c %a "$T/data/daemon.log")"

echo "systemd: Started a normal service" >> "$T/a.log"; sleep 1
check "normal lines are ignored" no "$([[ -e $T/data/events.log ]] && echo yes || echo no)"

echo "app: ERROR one" >> "$T/a.log"; echo "app: Error two" >> "$T/b.log"; sleep 1.5
check "search ignores upper/lower case" 2 "$(events '| ERROR |')"
check "source file name is recorded" 1 "$(events '| b.log |')"
check "no popup below the threshold" 0 "$(popups ERROR)"

fresh
for i in 1 2 3 4 5; do echo "app: error $i"; done >> "$T/a.log"; sleep 1.5
check "popup when the threshold is reached" 1 "$(popups ERROR)"
echo "app: error 6" >> "$T/a.log"; sleep 0.4
check "cooldown stops a repeated popup" 1 "$(popups ERROR)"
check "events during cooldown are still logged" 6 "$(events '| ERROR |')"
sleep 2.5; for i in 7 8 9 10 11; do echo "app: error $i"; done >> "$T/a.log"; sleep 1.5
check "a new popup is allowed after the cooldown" 2 "$(popups ERROR)"

fresh
echo "app: failed 1" >> "$T/a.log"; sleep 1.5
check "event is inside the window" 1 "$(in_window failed)"
sleep 4.5
check "old event leaves the window" 0 "$(in_window failed)"
for i in 2 3; do echo "app: failed $i"; done >> "$T/a.log"; sleep 1.5
check "3 events spread wider than the window: no popup" 0 "$(popups FAILED)"

fresh
echo "kernel: x[1]: segfault at 0 ip 0 sp 0 error 6 in x" >> "$T/a.log"; sleep 1.5
check "one segfault gives a critical popup" 1 "$(popups '\-u critical.*SEGFAULT')"
check "line with two keywords counts for both" 1 "$(in_window error)"

fresh
echo "app: message repeated 5 times: [ disk error ]" >> "$T/a.log"; sleep 1.5
check "'message repeated 5 times' counts as 5" 5 "$(in_window error)"

fresh
mv "$T/a.log" "$T/a.log.1"; echo "app: failed after rotation" > "$T/a.log"; sleep 2.5
check "still works after log rotation" 1 "$(events 'after rotation')"

fresh
for (( i = 0; i < 5000; i++ )); do echo "app: error number $i"; done >> "$T/a.log"
for (( i = 0; i < 300; i++ )); do (( $(events '| ERROR |') >= 5000 )) && break; sleep 0.2; done
check "burst of 5000 events: none lost" 5000 "$(events '| ERROR |')"

TAIL=$(pgrep -f "tail .*$T/a.log")
kill -KILL "$(cat "$T/data/monitor.pid")"; sleep 2.5
check "tail exits if the monitor is killed with -9" no "$(kill -0 "$TAIL" 2>/dev/null && echo yes || echo no)"
check "monitor can start again after a crash" 1 "$(mon start | grep -c 'Monitor started')"

TAIL=$(pgrep -f "tail .*$T/a.log")
check "stop: clean shutdown" "Monitor stopped" "$(mon stop)"
check "stop: PID file removed, tail gone" "no no" \
    "$([[ -e $T/data/monitor.pid ]] && echo yes || echo no) $(kill -0 "$TAIL" 2>/dev/null && echo yes || echo no)"

sed -i 's/THRESHOLDS=.*/THRESHOLDS=(5 3)/' "$T/test.conf"
check "wrong config is rejected" 1 "$(mon start | grep -c 'same number of items')"

echo
echo "Passed: $PASS   Failed: $FAIL"
(( FAIL == 0 ))
