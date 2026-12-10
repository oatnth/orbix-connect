#!/bin/bash
set -e
cd "$(dirname "$0")"   # run from anywhere

RUNNER_SRC="Helper/orbix-connect-runner.sh"
RUNNER_DST="/usr/local/libexec/orbix-connect-runner.sh"
SUDOERS="/etc/sudoers.d/orbix-connect"
ME="$(id -un)"

[ -f "$RUNNER_SRC" ] || { echo "missing $RUNNER_SRC"; exit 1; }

if ! command -v openconnect >/dev/null 2>&1; then
    echo "openconnect is not installed. run: brew install openconnect"
    exit 1
fi

echo "installing helper to $RUNNER_DST"
sudo mkdir -p /usr/local/libexec
sudo cp "$RUNNER_SRC" "$RUNNER_DST"
sudo chown root:wheel "$RUNNER_DST"
sudo chmod 755 "$RUNNER_DST"

echo "writing sudoers rule for $ME"
TMP="$(mktemp)"
cat > "$TMP" <<RULE
# Lets the Orbix Connect app bring the tunnel up and down without prompting.
# Scoped to this one helper script, which is root-owned and not user-writable.
$ME ALL=(root) NOPASSWD: $RUNNER_DST
RULE

sudo cp "$TMP" "$SUDOERS"
sudo chown root:wheel "$SUDOERS"
sudo chmod 440 "$SUDOERS"
rm -f "$TMP"

if sudo visudo -c -f "$SUDOERS" >/dev/null 2>&1; then
    echo "sudoers rule validated"
else
    echo "sudoers rule failed validation - removing it"
    sudo rm -f "$SUDOERS"
    exit 1
fi

echo
echo "checking that the helper responds without a password prompt"
if sudo -n "$RUNNER_DST" status >/dev/null 2>&1; then
    echo "  ok"
else
    echo "  FAILED - the app will not be able to connect"
    exit 1
fi

echo
echo "done. open \"build/Orbix Connect.app\", then use Settings... to add a profile."
