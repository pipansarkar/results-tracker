#!/usr/bin/env bash
# One-time setup of the results pipeline on a free Oracle Cloud VM (Ubuntu,
# Mumbai region). Safe to run again. Usage, on the VM:
#   bash setup.sh
# Keys go in ~/.config/results-tracker/ (never in the repo):
#   service-account.json  (Firebase service account key)
#   env                   (GEMINI_API_KEY=...)
set -euo pipefail
REPO=https://github.com/pipansarkar/results-tracker.git
APP=$HOME/results-tracker
CONF=$HOME/.config/results-tracker

sudo timedatectl set-timezone Asia/Kolkata
sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git python3-venv python3-pip >/dev/null

# The smallest free VM has 1 GB RAM: add swap so ML training can't run out.
if [ ! -f /swapfile ] && [ "$(free -m | awk '/Mem:/{print $2}')" -lt 4000 ]; then
  sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null && sudo swapon /swapfile
  echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi

[ -d "$APP/.git" ] || git clone -q "$REPO" "$APP"
git -C "$APP" pull -q --ff-only
python3 -m venv "$APP/.venv"
"$APP/.venv/bin/pip" install -q --upgrade pip
"$APP/.venv/bin/pip" install -q -r "$APP/backend/requirements.txt"

mkdir -p "$CONF" "$HOME/pipeline-logs"
chmod 700 "$CONF"
[ -f "$CONF/env" ] || { echo "GEMINI_API_KEY=" > "$CONF/env"; chmod 600 "$CONF/env"; }

# Schedule (India time), like the GitHub schedule it replaces:
# every 30 min 08:37-00:07, plus the 07:53 "today" alerts.
UNIT=/etc/systemd/system
sudo tee $UNIT/results-pipeline.service >/dev/null <<UNITEOF
[Unit]
Description=Results tracker pipeline run
Wants=network-online.target
After=network-online.target
[Service]
Type=oneshot
User=$USER
ExecStart=/bin/bash $APP/deploy/oracle/run.sh
TimeoutStartSec=100min
UNITEOF
sudo tee $UNIT/results-pipeline.timer >/dev/null <<UNITEOF
[Unit]
Description=Results tracker pipeline schedule
[Timer]
OnCalendar=*-*-* 08..23:07,37
OnCalendar=*-*-* 00:07
Persistent=false
[Install]
WantedBy=timers.target
UNITEOF
sudo tee $UNIT/results-morning.service >/dev/null <<UNITEOF
[Unit]
Description=Results tracker morning alerts
Wants=network-online.target
After=network-online.target
[Service]
Type=oneshot
User=$USER
ExecStart=/bin/bash $APP/deploy/oracle/run.sh --morning
TimeoutStartSec=30min
UNITEOF
sudo tee $UNIT/results-morning.timer >/dev/null <<UNITEOF
[Unit]
Description=Results tracker morning alerts schedule
[Timer]
OnCalendar=*-*-* 07:53
[Install]
WantedBy=timers.target
UNITEOF
sudo systemctl daemon-reload
echo "Installed. Timers are NOT enabled yet; enable with:"
echo "  sudo systemctl enable --now results-pipeline.timer results-morning.timer"
