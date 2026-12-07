#!/bin/sh
# Runs the installed kittygraphics against the fake terminal in the situations
# it has to cope with: a local and a remote terminal, with and without tmux,
# with a script pasted ahead, and with the ways of finding the cell size.
#
#   tools/check.sh            all scenarios
#   tools/check.sh -v         also show what the fake terminal received
#
# Needs python3, R with kittygraphics installed, and tmux for the tmux
# scenarios.
here=$(cd "$(dirname "$0")" && pwd)
verbose=
[ "$1" = "-v" ] && verbose=1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf 'set -g allow-passthrough on\nset -g default-terminal "tmux-256color"\nset -as terminal-features ",*:RGB"\n' > "$work/tmux.conf"
failed=0
count=0

# check NAME tmux|direct [fake_terminal.py options ...]
check() {
  name=$1; where=$2; shift 2
  count=$((count + 1))
  if [ "$where" = tmux ]; then
    set -- "$@" "$here/session.R" -- tmux -L "kgcheck$$-$count" -f "$work/tmux.conf" \
      new-session "R --no-save --quiet"
  else
    set -- "$@" "$here/session.R" -- R --no-save --quiet
  fi
  if env -u TMUX -u TMUX_PANE TERM=xterm-256color python3 "$here/fake_terminal.py" "$@" \
      > "$work/out" 2>&1; then
    echo "ok      $name"
  else
    echo "FAILED  $name"
    failed=1
    [ -z "$verbose" ] && grep '^FAILED' "$work/out"
  fi
  [ -n "$verbose" ] && sed 's/^/        /' "$work/out"
  return 0
}

# session.R makes 5 images: 4 pages of plots and one kitty_image().
check "local terminal: shared memory" direct \
  --expect-images 5 --expect-transmission shm --expect-text "CELL 10 20 terminal"
check "remote terminal: inline" direct --graphics remote \
  --expect-images 5 --expect-transmission direct
check "no graphics protocol: error, no images" direct --graphics none \
  --expect-images 0 --expect-text "did not answer"
check "pasted script: nothing lost" direct --paste --expect-images 5
check "cell size from CSI 16 t" direct --no-winsize-pixels --cell 11x21 --answer 16t \
  --expect-images 5 --expect-text "CELL 11 21 query"
check "cell size from CSI 14 t and 18 t" direct --no-winsize-pixels --cell 11x21 --answer 14t,18t \
  --expect-images 5 --expect-text "CELL 11 21 query"
if command -v tmux > /dev/null; then
  check "tmux, local terminal: shared memory" tmux \
    --expect-images 5 --expect-transmission shm
  check "tmux, remote terminal: inline" tmux --graphics remote \
    --expect-images 5 --expect-transmission direct
  check "tmux, pasted script: nothing lost" tmux --paste \
    --expect-images 5 --expect-transmission shm
  check "tmux, cell size through the passthrough" tmux --no-winsize-pixels --cell 11x21 \
    --answer 16t --delay 0.8 --expect-images 5 --expect-text "CELL 11 21 query"
  check "tmux, terminal silent about its size" tmux --no-winsize-pixels --answer "" \
    --expect-images 5 --expect-text "CELL 16 32 default"
else
  echo "skipped tmux scenarios: tmux not found"
fi
exit $failed
