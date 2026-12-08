set -eu
umask 077
if [[ $0 != */client ]]; then
  [[ $# == 0 && -n ${XDG_RUNTIME_DIR:-} && $(stat -f -c %T "$XDG_RUNTIME_DIR") == tmpfs ]] || { echo 'ephemeral sessions require a tmpfs runtime directory' >&2; exit 1; }
  d=$(mktemp -d --tmpdir="$XDG_RUNTIME_DIR" e.XXXXXX)
  mkdir "$d"/{data,state,config,cache,tmp}
  ln -s "$0" "$d/client"
  printf '%s/client\n' "$d"
  exit
fi
d=${0%/client}
export XDG_RUNTIME_DIR="$d" XDG_DATA_HOME="$d/data" XDG_STATE_HOME="$d/state" XDG_CONFIG_HOME="$d/config" XDG_CACHE_HOME="$d/cache" TMPDIR="$d/tmp"
export TERMINAL_BROWSER_DIST_ROOT="$HOME/.local/share/terminal-browser/app"
a=$TERMINAL_BROWSER_DIST_ROOT
case ${1:-} in
  open)
    [[ $# == 3 && $2 == --no-merge ]] || exit 2
    mkdir "$d/started" # never reuse an old namespace
    unset WAYLAND_DISPLAY
    export XDG_SESSION_TYPE=x11
    exec "$XVFB" -d -f "$d/auth" -s '-screen 0 1280x800x24 -nolisten tcp' "$0" _serve "$3" ;;
  _serve)
    "$a/electron/pixel" "$ENTRY" --daemon >"$d/log" 2>&1 & pid=$!
    trap 'kill "$pid" 2>/dev/null || true' EXIT
    shopt -s nullglob
    for ((i=0;i<80;i++)); do
      sockets=("$d"/terminal-browser-*/daemon.sock)
      if [[ ${#sockets[@]} == 1 && -S ${sockets[0]} ]]; then
        "$a/bin/terminal-browser" open --no-merge "$2"; exit
      fi
      kill -0 "$pid" 2>/dev/null || break; sleep .1
    done
    echo "ephemeral daemon did not start; see $d/log" >&2; exit 1 ;;
  ls|action)
    unset REX_BLOCK TERM_PROGRAM
    # agent-browser detaches from the pane. Bound its lifetime; later actions
    # reconnect to the still-open Electron tab instead of losing page state.
    export AGENT_BROWSER_IDLE_TIMEOUT_MS=30000
    exec "$a/bin/terminal-browser" "$@" ;;
  *) echo 'expected ls or action' >&2; exit 2 ;;
esac
