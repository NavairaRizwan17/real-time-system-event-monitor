#!/bin/bash
# Writes realistic fake log lines to demo/demo.log for the demonstration.
# Usage: ./demo/generate_logs.sh {normal|error|failed|segfault|all}

LOG="$(cd "$(dirname "$0")" && pwd)/demo.log"

NORMAL=("systemd[1]: Started Daily apt download activities."
        "NetworkManager[812]: <info> device (wlan0): state change: activated"
        "CRON[2211]: (root) CMD (run-parts /etc/cron.hourly)")
ERRORS=("kernel: ata1.00: I/O error, dev sda, sector 204800"
        "apache2[1830]: [core:error] File does not exist: /var/www/favicon.ico"
        "mysqld[990]: ERROR 1045 (28000): Access denied for user 'guest'")
FAILED=("sshd[3001]: Failed password for root from 192.168.1.50 port 52144 ssh2"
        "systemd[1]: Failed to start Bluetooth service."
        "sudo: pam_unix(sudo:auth): check FAILED for user student")

# write_line MESSAGE -> append one line in syslog format
write_line() {
    local line
    line="$(date '+%b %d %H:%M:%S') mint-pc $1"
    echo "$line" >> "$LOG"
    echo "wrote: $line"
    sleep 0.3
}

# write_many COUNT MESSAGES... -> pick COUNT random messages
write_many() {
    local count=$1 i
    shift
    local messages=("$@")
    for (( i = 0; i < count; i++ )); do
        write_line "${messages[RANDOM % ${#messages[@]}]}"
    done
}

segfault_line() {
    write_line "kernel: myprog[4242]: segfault at 0 ip 000055d0 sp 00007ffc likely on CPU 1"
}

case ${1:-} in
    normal)   write_many 5 "${NORMAL[@]}" ;;
    error)    write_many 5 "${ERRORS[@]}" ;;
    failed)   write_many 3 "${FAILED[@]}" ;;
    segfault) segfault_line ;;
    all)      write_many 3 "${NORMAL[@]}"
              write_many 5 "${ERRORS[@]}"
              write_many 3 "${FAILED[@]}"
              segfault_line ;;
    *)        echo "Usage: $0 {normal|error|failed|segfault|all}"; exit 1 ;;
esac
