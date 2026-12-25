# Real-Time System Event Monitor with Alerts

A Linux-based real-time system monitoring tool developed using Bash scripting. It monitors system log files for critical events, maintains rolling event counts, generates desktop notifications when predefined thresholds are reached, and records events for reporting and analysis.

## Overview

The Real-Time System Event Monitor continuously watches Linux system log files to detect potentially critical events using predefined keywords:

- `error`
- `failed`
- `segfault`

It maintains a rolling time window to track event frequency and automatically generates desktop notifications when configured thresholds are reached.

The application supports both foreground monitoring and background daemon execution, allowing users to monitor system activity without keeping a terminal open.

## Features

- **Real-Time Log Monitoring:** Monitors multiple Linux log files using `tail -F`.
- **Keyword Detection:** Identifies error, failed, and segmentation fault events.
- **Rolling Event Window:** Tracks events within a configurable time window using Bash arrays.
- **Threshold-Based Alerts:** Generates notifications when event counts reach configured thresholds.
- **Alert Cooldown:** Prevents repeated notifications for the same keyword within a specified period.
- **Desktop Notifications:** Uses `notify-send` to display system alerts with configurable urgency levels.
- **Background Daemon:** Supports starting, stopping, restarting, and checking the status of the monitoring process.
- **Event Logging:** Records detected events, generated alerts, and daemon activity.
- **Event Reporting:** Provides summaries of detected events and alerts.
- **Log Rotation Support:** Continues monitoring when log files are rotated.
- **Automated Testing:** Includes a test suite covering monitoring, alert generation, cooldowns, rolling windows, and daemon behavior.

## Technologies Used

| Technology | Purpose |
|---|---|
| Bash Shell Scripting | Core application logic |
| Linux | Operating environment |
| `tail -F` | Continuous log monitoring |
| `notify-send` | Desktop notifications |
| `flock` | Preventing multiple monitor instances |
| `setsid` | Background daemon execution |
| Linux Signals | Graceful process termination |
| Bash Arrays | Rolling event tracking |
| `awk`, `grep`, `sed` | Log processing and reporting |

## Project Structure

```text
real-time-system-event-monitor/
│
├── README.md
│
├── code/
│   ├── event_monitor.sh
│   ├── monitor.conf
│   ├── demo.conf
│   │
│   ├── demo/
│   │   ├── generate_logs.sh
│   │   └── crash.cpp
│   │
│   └── tests/
│       └── run_tests.sh
│
├── screenshots/
│   ├── 01_setup_and_live_mode_start.png
│   ├── 02_popup_error_alert.png
│   ├── 03_popup_failed_alert.png
│   ├── 04_popup_segfault_alert.png
│   ├── 05_live_mode_events_and_alerts.png
│   ├── 06_daemon_start_and_generate_all.png
│   ├── 07_daemon_status.png
│   ├── 08_event_report.png
│   ├── 09_real_log_popup_error.png
│   ├── 10_real_log_status.png
│   ├── 11_real_segfault_popup.png
│   ├── 12_status_after_real_segfault.png
│   └── 13_automatic_tests_26_passed.png
│
└── docs/
    └── Project Report.pdf
```

## Requirements

- Linux Mint or Ubuntu
- Bash
- `libnotify-bin`
- `rsyslog`
- `g++` (required for the segmentation fault demonstration)

Install the required packages:

```bash
sudo apt update
sudo apt install libnotify-bin rsyslog g++
```

## Installation

Clone the repository:

```bash
git clone https://github.com/NavairaRizwan17/real-time-system-event-monitor.git
```

Navigate to the project directory:

```bash
cd real-time-system-event-monitor/code
```

Give execution permissions to the scripts:

```bash
chmod +x event_monitor.sh
chmod +x demo/generate_logs.sh
chmod +x tests/run_tests.sh
```

## Usage

### 1. Foreground Monitoring (Live Demo)

Start the monitor using the demonstration configuration:

```bash
./event_monitor.sh run demo.conf
```

Open another terminal in the same `code` directory and generate test events:

```bash
./demo/generate_logs.sh normal
./demo/generate_logs.sh error
./demo/generate_logs.sh failed
./demo/generate_logs.sh segfault
```

The monitor detects matching events and displays desktop notifications when thresholds are reached.

Press `Ctrl + C` to stop foreground monitoring.

### 2. Background Daemon Mode

Start the monitor as a background process:

```bash
./event_monitor.sh start demo.conf
```

Generate demonstration events:

```bash
./demo/generate_logs.sh all
```

Check the monitor status:

```bash
./event_monitor.sh status
```

View the event report:

```bash
./event_monitor.sh report
```

Stop the background monitor:

```bash
./event_monitor.sh stop
```

Other available commands:

```bash
./event_monitor.sh restart
./event_monitor.sh help
```

### 3. Monitoring Real System Logs

The default configuration monitors:

- `/var/log/syslog`
- `/var/log/auth.log`

On Ubuntu and Linux Mint, access to these files may require membership in the `adm` group.

Check your groups:

```bash
groups
```

If `adm` is missing:

```bash
sudo usermod -aG adm $USER
```

Log out and log back in for the group change to take effect.

Start monitoring:

```bash
./event_monitor.sh start
```

Generate test log entries:

```bash
for i in 1 2 3 4 5; do
    logger "test error number $i"
done
```

Check the status:

```bash
./event_monitor.sh status
```

Stop monitoring:

```bash
./event_monitor.sh stop
```

**Note:** Run the monitor as your normal user rather than using `sudo`, so desktop notifications can work correctly.

## Configuration

The monitoring behavior can be customized through `monitor.conf` and `demo.conf`.

Example configuration:

```bash
LOG_FILES=(/var/log/syslog /var/log/auth.log)

KEYWORDS=(error failed segfault)

THRESHOLDS=(5 3 1)

URGENCY=(normal normal critical)

WINDOW=60

COOLDOWN=60
```

| Setting | Description |
|---|---|
| `LOG_FILES` | Log files to monitor |
| `KEYWORDS` | Keywords to detect |
| `THRESHOLDS` | Number of events required to trigger an alert |
| `URGENCY` | Notification urgency for each keyword |
| `WINDOW` | Rolling time window in seconds |
| `COOLDOWN` | Minimum interval between repeated alerts for the same keyword |

For example, the default configuration triggers:
- An error alert after 5 matching events within 60 seconds.
- A failed alert after 3 matching events within 60 seconds.
- A critical segfault alert after 1 matching event within 60 seconds.

## How It Works

1. The monitor loads its configuration file and validates the settings.
2. It identifies readable system log files.
3. `tail -F` continuously follows the selected log files.
4. Each incoming line is checked against the configured keywords.
5. Matching events are stored in parallel Bash arrays containing event timestamps and keyword indexes.
6. Events older than the configured rolling window are removed from the active counts.
7. The current event count is compared against the corresponding threshold.
8. If the threshold is reached and the cooldown has expired, a desktop notification is generated.
9. Events and alerts are recorded in log files for future reporting.

## Testing

The project includes an automated test script:

```bash
./tests/run_tests.sh
```

The test suite uses temporary log files and a simulated `notify-send` command to test the monitoring functionality without modifying actual system logs or generating real desktop popups.

It covers:

- Background daemon startup and shutdown
- Prevention of duplicate monitor instances
- File permission handling
- Case-insensitive keyword detection
- Threshold-based notifications
- Alert cooldown functionality
- Rolling window expiration
- Multiple keyword detection
- Repeated log message handling
- Log rotation
- High-volume event processing
- Child process cleanup
- Configuration validation

The expected test result is:

```text
Passed: 26   Failed: 0
```

## Screenshots

The `screenshots/` directory contains demonstrations of:

- Live monitoring
- Error, failed, and segfault notifications
- Background daemon execution
- Monitor status and event reports
- Real system log monitoring
- Automated test results

## Learning Outcomes

Through this project, I gained practical experience with:

- Linux process management
- Bash shell scripting
- Foreground and background processes
- Process synchronization and file locking
- Linux signals and graceful termination
- Inter-process communication through pipes
- Log monitoring and text processing
- Arrays and rolling-window event tracking
- Desktop notification systems
- Automated testing in Linux environments

## Future Improvements

- Support for additional log formats and configurable keywords.
- Web-based monitoring dashboard.
- Email notifications for critical events.
- Historical event visualization and analytics.
- More advanced anomaly detection.