#!/bin/zsh
# Runs scripts/update-engine.sh every day as a launch agent (only while you're logged in, so signing works).
#
#   scripts/schedule-daily.sh install [HH:MM]   default 09:00; a missed run happens at next wake/login
#   scripts/schedule-daily.sh remove
#   scripts/schedule-daily.sh status
#   scripts/schedule-daily.sh run-now           start a run in the background, as launchd would
#
# Output goes to ~/Library/Logs/MeTube/update-engine.log; notifications report updates and failures.

set -eu
ROOT="${0:A:h:h}"
LABEL="dev.metube.update-engine"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

case "${1:-status}" in
  install)
    TIME="${2:-09:00}"
    HOUR=$((10#${TIME%%:*})) MINUTE=$((10#${TIME##*:}))
    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs/MeTube"
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/zsh</string>
		<string>$ROOT/scripts/update-engine.sh</string>
	</array>
	<key>StartCalendarInterval</key>
	<dict><key>Hour</key><integer>$HOUR</integer><key>Minute</key><integer>$MINUTE</integer></dict>
	<key>StandardOutPath</key><string>$HOME/Library/Logs/MeTube/launchd.log</string>
	<key>StandardErrorPath</key><string>$HOME/Library/Logs/MeTube/launchd.log</string>
	<key>ProcessType</key><string>Background</string>
	<key>LowPriorityIO</key><true/>
</dict>
</plist>
EOF
    plutil -lint "$PLIST" >/dev/null
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    launchctl bootstrap "$DOMAIN" "$PLIST"
    printf "Daily engine update scheduled at %02d:%02d.\n" $HOUR $MINUTE
    ;;
  remove)
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"
    echo "Daily engine update removed."
    ;;
  status)
    if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
      echo "Scheduled: $(plutil -extract StartCalendarInterval.Hour raw "$PLIST"):$(printf %02d "$(plutil -extract StartCalendarInterval.Minute raw "$PLIST")") daily"
      launchctl print "$DOMAIN/$LABEL" | grep -E "last exit code|state =" | sed 's/^\s*/  /'
    else
      echo "Not scheduled. Run: scripts/schedule-daily.sh install"
    fi
    grep "^===" "$HOME/Library/Logs/MeTube/update-engine.log" 2>/dev/null | tail -1 | sed 's/^/Last run: /' || true
    ;;
  run-now)
    launchctl kickstart "$DOMAIN/$LABEL" && echo "Started; follow ~/Library/Logs/MeTube/update-engine.log"
    ;;
  *)
    sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
