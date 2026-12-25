#!/bin/bash
# ==============================================================
#  Real-Time System Event Monitor with Alerts
#  CSC322 Operating Systems - Project 39
#
#  Watches log files for critical keywords with a tail loop, keeps
#  a rolling count of events in arrays, sends a desktop alert with
#  notify-send when a threshold is reached, and logs every event.
#
#  Usage: ./event_monitor.sh {start|stop|restart|status|run|report} [config]
# ==============================================================

set -u          # using an undefined variable is an error
umask 077       # files we create are readable by the owner only

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT_NAME=$(basename "${BASH_SOURCE[0]}")

# ---------- Default settings (the config file overrides these) ----------
LOG_FILES=(/var/log/syslog /var/log/auth.log)
KEYWORDS=(error failed segfault)
THRESHOLDS=(5 3 1)
URGENCY=(normal normal critical)
WINDOW=60
COOLDOWN=60
DATA_DIR="$SCRIPT_DIR/data"

# ---------- Data kept by the daemon while it runs ----------
COUNTS=()        # events of each keyword inside the rolling window
TOTALS=()        # events of each keyword since the monitor started
LAST_ALERT=()    # time of the last alert for each keyword
ALERTS_SENT=()   # alerts sent for each keyword

# The rolling window is a queue made of two parallel arrays:
# event number n happened at EV_TIME[n] and belongs to keyword EV_KEY[n].
EV_TIME=()
EV_KEY=()
HEAD=0           # index of the oldest event in the queue

READABLE_LOGS=()
CURRENT_SOURCE="unknown"
RUNNING=1
STATE_CHANGED=1
FOREGROUND=0
TAIL_PID=""
START_TIME=0

# ==============================================================
#  Helper functions
# ==============================================================
timestamp() { printf '%(%Y-%m-%d %H:%M:%S)T' -1; }

die() { echo "Error: $*" >&2; exit 1; }

usage() {
    cat <<END
Usage: ./$SCRIPT_NAME COMMAND [config file]

  start     start the monitor in the background (daemon)
  stop      stop the background monitor
  restart   stop, then start again
  status    show whether it is running, and the current counts
  run       run in this terminal and print events live (Ctrl+C to stop)
  report    summarise everything logged so far

The config file is optional. The default is monitor.conf
END
}

# ==============================================================
#  Configuration
# ==============================================================
load_config() {
    [[ -r $CONFIG_FILE ]] || die "cannot read config file: $CONFIG_FILE"
    # shellcheck source=/dev/null
    source "$CONFIG_FILE" || die "the config file has a syntax error"

    local n=${#KEYWORDS[@]} value
    (( n > 0 )) || die "KEYWORDS is empty"
    (( ${#THRESHOLDS[@]} == n && ${#URGENCY[@]} == n )) ||
        die "KEYWORDS, THRESHOLDS and URGENCY must have the same number of items"

    for value in "${THRESHOLDS[@]}" "$WINDOW" "$COOLDOWN"; do
        [[ $value =~ ^[1-9][0-9]*$ ]] || die "'$value' is not a positive whole number"
    done

    KEYWORDS=("${KEYWORDS[@],,}")       # lower case, for case-insensitive search

    EVENT_LOG="$DATA_DIR/events.log"    # every matching event
    ALERT_LOG="$DATA_DIR/alerts.log"    # every alert
    DAEMON_LOG="$DATA_DIR/daemon.log"   # start, stop and error messages
    PID_FILE="$DATA_DIR/monitor.pid"
    LOCK_FILE="$DATA_DIR/monitor.lock"
    STATE_FILE="$DATA_DIR/state.txt"    # latest counts, shown by "status"
    mkdir -p "$DATA_DIR" || die "cannot create $DATA_DIR"
}

# Keep only the log files that exist and that we may read.
find_readable_logs() {
    local file
    READABLE_LOGS=()
    for file in "${LOG_FILES[@]}"; do
        if [[ -f $file && -r $file ]]; then
            READABLE_LOGS+=("$file")
        else
            echo "Warning: skipping $file (missing or no read permission)" >&2
        fi
    done
    (( ${#READABLE_LOGS[@]} > 0 )) || die "no readable log file to watch"
}

# ==============================================================
#  Rolling window
# ==============================================================
# add_event KEYWORD_INDEX TIME  -> put one event at the back of the queue
add_event() {
    EV_KEY+=("$1")
    EV_TIME+=("$2")
    COUNTS[$1]=$(( COUNTS[$1] + 1 ))
    TOTALS[$1]=$(( TOTALS[$1] + 1 ))
    STATE_CHANGED=1
}

# expire_events TIME  -> remove events older than WINDOW from the front
expire_events() {
    local oldest_allowed=$(( $1 - WINDOW )) key
    while (( ${#EV_TIME[@]} > 0 && EV_TIME[HEAD] <= oldest_allowed )); do
        key=${EV_KEY[HEAD]}
        COUNTS[key]=$(( COUNTS[key] - 1 ))
        unset "EV_TIME[HEAD]" "EV_KEY[HEAD]"
        HEAD=$(( HEAD + 1 ))
        STATE_CHANGED=1
    done
    if (( ${#EV_TIME[@]} == 0 )); then      # queue is empty: start again at 0
        EV_TIME=(); EV_KEY=(); HEAD=0
    fi
}

# ==============================================================
#  Alerts
# ==============================================================
# check_threshold KEYWORD_INDEX TIME LOG_LINE
check_threshold() {
    local i=$1 now=$2 line=$3
    (( COUNTS[i] >= THRESHOLDS[i] )) || return
    (( now - LAST_ALERT[i] >= COOLDOWN )) || return   # alerted recently: stay quiet
    LAST_ALERT[i]=$now
    ALERTS_SENT[i]=$(( ALERTS_SENT[i] + 1 ))
    send_alert "$i" "$line"
}

# send_alert KEYWORD_INDEX LOG_LINE
send_alert() {
    local i=$1 text=${2:0:150} name=${KEYWORDS[$1]^^} result="popup shown"
    local amp='&amp;' lt='&lt;'
    local summary="$name: ${COUNTS[i]} event(s) in the last $WINDOW seconds"

    # The popup understands simple HTML, so & and < must be escaped.
    text=${text//&/"$amp"}
    text=${text//</"$lt"}

    # timeout: a stuck desktop must never freeze the monitor.
    timeout 3 notify-send -u "${URGENCY[i]}" -i dialog-warning \
        "System alert - $summary" "$CURRENT_SOURCE: $text" 2>/dev/null ||
        result="popup NOT shown"

    echo "$(timestamp) | ALERT | $summary (threshold ${THRESHOLDS[i]}) | $result" >> "$ALERT_LOG"
    if (( FOREGROUND )); then
        echo "  >>> ALERT: $summary [$result]"
    fi
}

# ==============================================================
#  Handling one line that came from tail
# ==============================================================
# process_line LINE TIME
process_line() {
    local line=$1 now=$2 lower i n time_text record repeat=1

    # tail prints "==> /path/file <==" when the following lines come
    # from another file. Remember the name, it is not a log line.
    if [[ $line =~ ^==\>\ (.+)\ \<==$ ]]; then
        CURRENT_SOURCE=${BASH_REMATCH[1]##*/}
        return
    fi

    # rsyslog joins identical lines into "message repeated N times".
    if [[ $line =~ message\ repeated\ ([0-9]{1,4})\ times ]]; then
        repeat=$(( 10#${BASH_REMATCH[1]} ))
    fi

    # printf -v stores the result without starting another process, which
    # matters when thousands of lines arrive at once.
    printf -v time_text '%(%Y-%m-%d %H:%M:%S)T' "$now"
    lower=${line,,}
    for i in "${!KEYWORDS[@]}"; do
        if [[ $lower == *"${KEYWORDS[i]}"* ]]; then
            for (( n = 0; n < repeat; n++ )); do
                add_event "$i" "$now"
            done
            record="$time_text | ${KEYWORDS[i]^^} | $CURRENT_SOURCE | ${COUNTS[i]}/${THRESHOLDS[i]} | $line"
            echo "$record" >> "$EVENT_LOG"
            if (( FOREGROUND )); then echo "$record"; fi
            check_threshold "$i" "$now" "$line"
        fi
    done
}

# Save the counts for "status". Writing a temporary file and renaming it
# means a reader never sees a half-written file (rename is atomic).
write_state() {
    local i
    {
        printf 'Started    : %(%Y-%m-%d %H:%M:%S)T\n' "$START_TIME"
        echo   "Watching   : ${READABLE_LOGS[*]}"
        echo   "Window     : $WINDOW s     Cooldown: $COOLDOWN s"
        echo
        printf '%-12s %10s %10s %10s %10s\n' KEYWORD IN-WINDOW THRESHOLD TOTAL ALERTS
        for i in "${!KEYWORDS[@]}"; do
            printf '%-12s %10d %10d %10d %10d\n' "${KEYWORDS[i]}" "${COUNTS[i]}" \
                "${THRESHOLDS[i]}" "${TOTALS[i]}" "${ALERTS_SENT[i]}"
        done
    } > "$STATE_FILE.tmp"
    mv -f "$STATE_FILE.tmp" "$STATE_FILE"
    STATE_CHANGED=0
}

# ==============================================================
#  The monitor itself
# ==============================================================
cleanup() {
    [[ -n $TAIL_PID ]] && kill "$TAIL_PID" 2>/dev/null
    rm -f "$PID_FILE" "$STATE_FILE" "$STATE_FILE.tmp"
    echo "$(timestamp) monitor stopped (PID $$)" >> "$DAEMON_LOG"
}

monitor() {
    local i line="" partial="" now last_tick=0 rc

    # Only one monitor may run at a time. flock works like a mutex:
    # the first process gets the lock, a second one fails at once.
    exec 9> "$LOCK_FILE"
    flock -n 9 || die "the monitor is already running"

    trap cleanup EXIT
    trap 'RUNNING=0' TERM INT

    START_TIME=$EPOCHSECONDS
    for i in "${!KEYWORDS[@]}"; do
        COUNTS[i]=0; TOTALS[i]=0; LAST_ALERT[i]=0; ALERTS_SENT[i]=0
    done
    echo $$ > "$PID_FILE"
    echo "$(timestamp) monitor started (PID $$), watching: ${READABLE_LOGS[*]}" >> "$DAEMON_LOG"

    # tail runs as a child process and sends new lines to us through a pipe
    # that we read on file descriptor 3.
    #   -n 0   only new lines        -F      keep following after log rotation
    #   -v     print file names      --pid   exit if this monitor dies
    # "9>&-" closes the lock in the child so that only we hold it.
    exec 3< <(exec tail -n 0 -v -F --pid=$$ "${READABLE_LOGS[@]}" 2>>"$DAEMON_LOG" 9>&-)
    TAIL_PID=$!

    while (( RUNNING )); do
        # Wait up to 1 second for a line. The time limit lets us expire old
        # events and react to signals even when the logs are quiet.
        IFS= read -r -t 1 -u 3 line
        rc=$?
        now=$EPOCHSECONDS

        if (( now != last_tick )); then     # once per second
            expire_events "$now"
            (( STATE_CHANGED )) && write_state
            last_tick=$now
        fi

        if (( rc == 0 )); then              # a complete line arrived
            process_line "$partial$line" "$now"
            partial=""
        elif (( rc > 128 )); then           # time limit reached
            partial+=$line                  # keep a half-written line for later
        else                                # end of file: tail has died
            (( RUNNING )) && echo "$(timestamp) tail ended unexpectedly" >> "$DAEMON_LOG"
            break
        fi
    done
}

# ==============================================================
#  Commands
# ==============================================================
# True if the PID in the PID file is alive and really is this script.
is_running() {
    local pid
    [[ -r $PID_FILE ]] || return 1
    pid=$(< "$PID_FILE")
    [[ $pid =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null &&
        grep -qa "$SCRIPT_NAME" "/proc/$pid/cmdline" 2>/dev/null
}

cmd_start() {
    local i
    is_running && die "already running (PID $(< "$PID_FILE"))"
    find_readable_logs
    command -v notify-send >/dev/null ||
        echo "Warning: notify-send not found. Install it: sudo apt install libnotify-bin" >&2
    (( EUID == 0 )) &&
        echo "Warning: running as root, desktop popups may not appear" >&2
    rm -f "$STATE_FILE"

    # setsid starts a new session, so closing the terminal does not kill it.
    setsid bash "$SCRIPT_DIR/$SCRIPT_NAME" daemon "$CONFIG_FILE" \
        </dev/null >>"$DAEMON_LOG" 2>&1 &

    for (( i = 0; i < 50; i++ )); do        # wait until it reports its state
        if is_running && [[ -f $STATE_FILE ]]; then
            echo "Monitor started (PID $(< "$PID_FILE"))"
            echo "Watching: ${READABLE_LOGS[*]}"
            return 0
        fi
        sleep 0.1
    done
    die "the monitor did not start, see $DAEMON_LOG"
}

cmd_stop() {
    local pid i
    if ! is_running; then
        echo "Monitor is not running"
        return 0
    fi
    pid=$(< "$PID_FILE")
    kill -TERM "$pid"                       # ask politely, so it can clean up
    for (( i = 0; i < 60; i++ )); do
        kill -0 "$pid" 2>/dev/null || { echo "Monitor stopped"; return 0; }
        sleep 0.1
    done
    kill -KILL "$pid" 2>/dev/null           # last resort
    rm -f "$PID_FILE" "$STATE_FILE"
    echo "Monitor did not respond and was killed"
}

cmd_status() {
    if is_running; then
        echo "Monitor is RUNNING (PID $(< "$PID_FILE"))"
        [[ -r $STATE_FILE ]] && cat "$STATE_FILE"
    else
        echo "Monitor is NOT running"
        return 1
    fi
}

cmd_report() {
    local key
    [[ -s $EVENT_LOG ]] || { echo "No events logged yet"; return 0; }
    echo "========== EVENT REPORT ($(timestamp)) =========="
    echo "First event : $(head -n 1 "$EVENT_LOG" | cut -d'|' -f1)"
    echo "Last event  : $(tail -n 1 "$EVENT_LOG" | cut -d'|' -f1)"
    echo
    echo "Log entries per keyword:"
    for key in "${KEYWORDS[@]}"; do
        printf '  %-12s %6d\n' "$key" "$(cut -d'|' -f2 "$EVENT_LOG" | grep -c -i -x " $key ")"
    done
    echo
    echo "Log entries per source file:"
    cut -d'|' -f3 "$EVENT_LOG" | sort | uniq -c | sort -rn | sed 's/^/  /'
    echo
    echo "Last 5 alerts:"
    if [[ -s $ALERT_LOG ]]; then tail -n 5 "$ALERT_LOG" | sed 's/^/  /'; else echo "  none"; fi
}

# ==============================================================
#  Main: choose the command
# ==============================================================
COMMAND=${1:-help}
CONFIG_FILE=${2:-"$SCRIPT_DIR/monitor.conf"}
[[ $CONFIG_FILE == /* ]] || CONFIG_FILE="$PWD/$CONFIG_FILE"

case $COMMAND in
    start)    load_config; cmd_start ;;
    stop)     load_config; cmd_stop ;;
    restart)  load_config; cmd_stop; cmd_start ;;
    status)   load_config; cmd_status ;;
    report)   load_config; cmd_report ;;
    run)      load_config; find_readable_logs
              FOREGROUND=1
              echo "Watching ${READABLE_LOGS[*]} (press Ctrl+C to stop)"
              monitor
              echo; echo "Monitor stopped" ;;
    daemon)   load_config; find_readable_logs; cd / || exit 1
              monitor ;;                    # used internally by "start"
    help|-h|--help) usage ;;
    *)        usage >&2; exit 1 ;;
esac