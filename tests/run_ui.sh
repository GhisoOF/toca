#!/bin/sh
# Sobe Xvfb + servidor falso e roda o toca num HOME temporário.
# uso: tests/run_ui.sh [HOME_DIR]   (screenshots: import -display :99 -window root x.png)
H=${1:-/tmp/toca-home}
mkdir -p "$H/.config/toca"
[ -f "$H/.config/toca/config.json" ] || printf '{"instance":"http://localhost:14702"}' > "$H/.config/toca/config.json"
pgrep -f "Xvfb :99" >/dev/null || (Xvfb :99 -screen 0 1400x860x24 >/dev/null 2>&1 &)
pgrep -f mock_server.py >/dev/null || (python3 "$(dirname "$0")/mock_server.py" $MOCK_ARGS >/tmp/mock.log 2>&1 &)
sleep 1
DISPLAY=:99 HOME="$H" XDG_CONFIG_HOME= XDG_DATA_HOME= exec env -u WAYLAND_DISPLAY "$(dirname "$0")/../zig-out/bin/toca"
