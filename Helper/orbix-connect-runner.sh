#!/bin/sh
#
# orbix-connect-runner.sh — privileged helper for the Orbix Connect menu bar app.
#
# Installed to /usr/local/libexec/ and owned by root. The app invokes it via
# sudo, which is why the sudoers rule can name this one exact path instead of
# handing out blanket rights to openconnect or pkill.
#
# start <app_pid> <protocol> <server> <user> <device_check_script> <log_path>
#       <servercert> <authgroup> <gateway 0|1> <client_cert_file>
#                                                   (password on stdin, one line)
# answer                 one line on stdin: the reply to whatever openconnect
#                        is asking for (a verification code, a pass phrase)
# stop
# status
#
# Everything that reaches this script came from the app, running as an ordinary
# user, and ends up in a root process. So every argument is checked here, not
# trusted: the protocol must be one openconnect knows, paths must be plain
# files, and the log can only be the app's own log in the caller's home.
#
# The watcher spawned by "start" runs as root and polls <app_pid>. When the app
# goes away — Quit, crash, SIGKILL, logout, anything — it sends SIGINT to
# openconnect so vpnc-script restores the routing table and DNS the same way a
# clean disconnect would.

set -u

# sudo starts us with an empty environment, so the locale is plain "C".
# openconnect then treats the password's bytes as an old 8-bit charset and
# re-encodes them: any character outside ASCII (§ ± £ é °, a Thai letter...)
# reaches the portal as different bytes, and a correct password is refused.
# Typing the same password in Terminal works because Terminal is UTF-8.
export LANG=en_US.UTF-8
export LC_ALL=en_US.UTF-8

OC_PIDFILE=/var/run/orbix-connect.oc.pid
# openconnect reads its stdin from this pipe: the password first, then any
# answer the app relays with "answer" (a one-time code, a pass phrase).
OC_FIFO=/var/run/orbix-connect.in
# the server of the running session, so a forced stop can still drop its route
OC_HOSTFILE=/var/run/orbix-connect.host
PROC_MATCH="openconnect --protocol="

find_openconnect() {
    for candidate in /opt/homebrew/bin/openconnect /usr/local/bin/openconnect \
                     /opt/local/bin/openconnect /usr/bin/openconnect; do
        if [ -x "$candidate" ]; then
            echo "$candidate"
            return 0
        fi
    done
    command -v openconnect 2>/dev/null
}

# Home directory of the user who ran sudo. The log may only live there.
caller_home() {
    user="${SUDO_USER:-}"
    [ -n "$user" ] || return 1
    case "$user" in *[!A-Za-z0-9._-]*) return 1 ;; esac
    home=$(dscl . -read "/Users/$user" NFSHomeDirectory 2>/dev/null | sed 's/^NFSHomeDirectory: //')
    [ -n "$home" ] || home=$(eval echo "~$user")
    [ -d "$home" ] || return 1
    echo "$home"
}

fail() {
    echo "$1" >&2
    exit 2
}

# A value that is used as one argv entry for openconnect. Control characters
# never belong in one, and a leading dash could turn it into an option.
check_plain() {
    name="$1"; value="$2"
    case "$value" in
        *[![:print:]]*) fail "$name contains control characters" ;;
        -*)             fail "$name may not start with a dash" ;;
    esac
}

stop_tunnel() {
    pid=""
    if [ -f "$OC_PIDFILE" ]; then
        pid=$(cat "$OC_PIDFILE" 2>/dev/null)
    fi

    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        kill -INT "$pid" 2>/dev/null
        n=0
        while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 10 ]; do
            sleep 1
            n=$((n + 1))
        done
        kill -9 "$pid" 2>/dev/null
    fi

    # belt and braces: anything left over that matches our invocation
    pkill -INT -f "$PROC_MATCH" 2>/dev/null
    sleep 1
    pkill -9 -f "$PROC_MATCH" 2>/dev/null

    # openconnect normally restores routes and DNS itself on SIGINT, through
    # vpnc-script. If it had to be killed, the host route to the server stays
    # behind and the next attempt fails, so drop it here as well.
    if [ -f "$OC_HOSTFILE" ]; then
        host=$(cat "$OC_HOSTFILE" 2>/dev/null)
        [ -n "$host" ] && route -n delete -host "$host" >/dev/null 2>&1
    fi

    rm -f "$OC_PIDFILE" "$OC_FIFO" "$OC_HOSTFILE"
}

case "${1:-}" in

start)
    if [ "$#" -lt 11 ]; then
        echo "start needs: app_pid protocol server user device_check_script log_path servercert authgroup gateway client_cert" >&2
        exit 2
    fi
    APP_PID="$2"
    PROTO="$3"
    SERVER="$4"
    VPN_USER="$5"
    CHECK="$6"
    LOG="$7"
    CERT="$8"
    GROUP="$9"
    GATEWAY="${10}"
    CLIENT_CERT="${11}"

    # ----- validate everything before touching anything -----
    case "$APP_PID" in ''|*[!0-9]*) fail "bad app pid" ;; esac

    case "$PROTO" in
        anyconnect|gp|fortinet|pulse|f5|array|nc) ;;
        *) fail "unknown protocol: $PROTO" ;;
    esac

    [ -n "$SERVER" ] || fail "no server address"
    case "$SERVER" in *[![:alnum:].:/_-]*) fail "server address has characters it should not" ;; esac
    case "$SERVER" in -*) fail "bad server address" ;; esac

    [ -n "$VPN_USER" ] || fail "no username"
    check_plain "username" "$VPN_USER"
    check_plain "group" "$GROUP"
    check_plain "server certificate pin" "$CERT"
    case "$GATEWAY" in 0|1) ;; *) fail "gateway must be 0 or 1" ;; esac

    HOME_DIR=$(caller_home) || fail "cannot work out who is calling"
    [ "$LOG" = "$HOME_DIR/Library/Logs/Orbix Connect.log" ] || fail "log must be the app's own log"
    if [ -e "$LOG" ] && [ ! -f "$LOG" ]; then fail "log path is not a plain file"; fi
    if [ -L "$LOG" ]; then fail "log path is a link"; fi

    if [ -n "$CHECK" ]; then
        case "$CHECK" in /*) ;; *) fail "device check script must be a full path" ;; esac
        [ -f "$CHECK" ] || fail "device check script not found: $CHECK"
    fi
    if [ -n "$CLIENT_CERT" ]; then
        case "$CLIENT_CERT" in /*) ;; *) fail "certificate file must be a full path" ;; esac
        [ -f "$CLIENT_CERT" ] || fail "certificate file not found: $CLIENT_CERT"
    fi

    OC=$(find_openconnect)
    if [ -z "$OC" ] || [ ! -x "$OC" ]; then
        echo "openconnect not found - brew install openconnect" >&2
        exit 1
    fi

    # read the password from stdin so it never lands in the process table
    IFS= read -r VPN_PASS || VPN_PASS=""

    stop_tunnel

    # ----- the command line -----
    # No --non-inter: when the server wants more than a password (a one-time
    # code, a pass phrase for the certificate file) openconnect prints the
    # question into the log and waits on stdin, and the app answers through
    # the pipe. An untrusted certificate also waits; the app notices the
    # question and stops the attempt.
    set -- --protocol="$PROTO" --user="$VPN_USER" --passwd-on-stdin
    # The device-check script lives in Homebrew, which the user can write to.
    # Run it as that user (sudo tells us who), never as root, or editing one
    # script in /opt/homebrew would be a way to run anything as root.
    [ -n "$CHECK" ] && set -- "$@" --csd-wrapper="$CHECK" --csd-user="${SUDO_USER:-nobody}"
    [ -n "$CERT" ] && set -- "$@" --servercert="$CERT"
    [ -n "$GROUP" ] && set -- "$@" --authgroup="$GROUP"
    [ -n "$CLIENT_CERT" ] && set -- "$@" --certificate="$CLIENT_CERT"
    [ "$GATEWAY" = 1 ] && [ "$PROTO" = gp ] && set -- "$@" --usergroup=gateway
    set -- "$@" "$SERVER"

    # A host route to the VPN server left behind by a session that did not
    # end cleanly (the Mac changed networks while connected, say) points at a
    # gateway that is no longer there, and every new attempt then fails with
    # "Can't assign requested address". Before we connect there is never a
    # legitimate route to the server, so drop any that exists. vpnc-script
    # adds the right one again as the tunnel comes up.
    HOST="${SERVER%%/*}"
    HOST="${HOST%%:*}"
    [ -n "$HOST" ] && route -n delete -host "$HOST" >/dev/null 2>&1
    printf '%s\n' "$HOST" > "$OC_HOSTFILE"

    rm -f "$OC_FIFO"
    mkfifo -m 600 "$OC_FIFO" || fail "cannot create the input pipe"

    # detached root watcher
    (
        # openconnect blocks opening the pipe until a writer shows up; the
        # watcher holds that writer (fd 3) open for as long as openconnect
        # lives, so a short-lived "answer" closing its end never means EOF.
        "$OC" "$@" <"$OC_FIFO" >>"$LOG" 2>&1 &
        OC_PID=$!
        echo "$OC_PID" > "$OC_PIDFILE"

        exec 3>"$OC_FIFO"
        printf '%s\n' "$VPN_PASS" >&3
        VPN_PASS=""

        while kill -0 "$APP_PID" 2>/dev/null && kill -0 "$OC_PID" 2>/dev/null; do
            sleep 2
        done

        if kill -0 "$OC_PID" 2>/dev/null; then
            echo "--- app $APP_PID gone, tearing down tunnel ---" >>"$LOG"
            kill -INT "$OC_PID" 2>/dev/null
            n=0
            while kill -0 "$OC_PID" 2>/dev/null && [ "$n" -lt 10 ]; do
                sleep 1
                n=$((n + 1))
            done
            if kill -0 "$OC_PID" 2>/dev/null; then
                kill -9 "$OC_PID" 2>/dev/null
                # killed before vpnc-script could clean up: at least the
                # host route must not survive to break the next attempt
                route -n delete -host "$HOST" >/dev/null 2>&1
            fi
        fi

        exec 3>&-
        rm -f "$OC_PIDFILE" "$OC_FIFO" "$OC_HOSTFILE"
    ) </dev/null >/dev/null 2>&1 &

    exit 0
    ;;

answer)
    # One line from the app, into openconnect's stdin. Only while openconnect
    # is alive and the pipe exists; a pipe with no reader would block forever,
    # so the write runs in the background with a short leash.
    IFS= read -r REPLY_LINE || REPLY_LINE=""
    [ -p "$OC_FIFO" ] || fail "nothing is waiting for an answer"
    pid=$(cat "$OC_PIDFILE" 2>/dev/null)
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null || fail "openconnect is not running"

    ( printf '%s\n' "$REPLY_LINE" > "$OC_FIFO" ) &
    WRITER=$!
    n=0
    while kill -0 "$WRITER" 2>/dev/null && [ "$n" -lt 50 ]; do
        sleep 0.1
        n=$((n + 1))
    done
    if kill -0 "$WRITER" 2>/dev/null; then
        kill -9 "$WRITER" 2>/dev/null
        fail "openconnect did not take the answer"
    fi
    exit 0
    ;;

stop)
    stop_tunnel
    exit 0
    ;;

status)
    if pgrep -f "$PROC_MATCH" >/dev/null 2>&1; then
        echo connected
    else
        echo disconnected
    fi
    exit 0
    ;;

*)
    echo "usage: $0 {start|answer|stop|status}" >&2
    exit 2
    ;;
esac
