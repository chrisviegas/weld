#!/bin/sh
# Runs every suite, or the ones named: tests/run.sh [core ui ...]
# State is isolated, clipboard tools are replaced so nothing reaches the system clipboard, and git stays offline.
cd "$(dirname "$0")/.." || exit 1
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/state"
for tool in wl-copy wl-paste xclip xsel; do
  printf '#!/bin/sh\n[ -t 0 ] || cat >/dev/null\n' >"$tmp/bin/$tool"
  chmod +x "$tmp/bin/$tool"
done
export PATH="$tmp/bin:$PATH" XDG_STATE_HOME="$tmp/state" GIT_ALLOW_PROTOCOL=file

[ $# -gt 0 ] || set -- $(basename -s .lua tests/*.lua | grep -vx clipboard)
failed=0
for name in "$@"; do
  file=tests/$name.lua
  if grep -q -- "-u NONE -l $file" "$file"; then
    timeout 300 nvim --headless -u NONE -l "$file" >"$tmp/out" 2>&1
  else
    timeout 300 nvim --headless -i NONE --cmd 'set columns=160 lines=45' -u nvim-config/init.lua \
      "+luafile $file" +qa! >"$tmp/out" 2>&1
  fi
  code=$?
  if [ $code -eq 0 ]; then
    echo "ok   $name"
  else
    failed=1
    echo "FAIL $name (exit $code)"
    cat "$tmp/out"
    echo
  fi
done
exit $failed
