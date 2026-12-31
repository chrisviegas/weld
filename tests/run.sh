#!/bin/sh
# Runs every suite, or the ones named: tests/run.sh [core ui ...]
# State and data are isolated (plugins and servers are only linked), clipboard tools are replaced so nothing reaches
# the system clipboard, git stays offline and no parser is downloaded. Results do not depend on the locale, the temporary
# folder or the mise shims of the shell it is started from.
cd "$(dirname "$0")/.." || exit 1
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
data=${XDG_DATA_HOME:-$HOME/.local/share}/nvim
mkdir -p "$tmp/bin" "$tmp/state" "$tmp/data/nvim/weld"
for name in lazy mason site copilot.lua weld/treesitter; do
  ln -s "$data/$name" "$tmp/data/nvim/$name"
done
for tool in wl-copy wl-paste xclip xsel; do
  printf '#!/bin/sh\n[ -t 0 ] || cat >/dev/null\n' >"$tmp/bin/$tool"
  chmod +x "$tmp/bin/$tool"
done
# mise keeps its tools in XDG_DATA_HOME: without the real folder its shims would install them again in the temporary one
export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}" MISE_AUTO_INSTALL=0
# The locale of the recorded LazyVim: 'helplang' comes from it and is empty for C, C.UTF-8 or one that is not installed
export LC_ALL=en_US.UTF-8
locale -a 2>/dev/null | grep -qi '^en_US\.utf-\?8$' ||
  echo "run.sh: the locale en_US.UTF-8 is not installed, so parity will fail on 'helplang'" >&2
unset LANGUAGE TMPDIR TMP TEMP # the last three end up in 'backupskip', which parity compares
export PATH="$tmp/bin:$PATH" XDG_STATE_HOME="$tmp/state" XDG_DATA_HOME="$tmp/data" GIT_ALLOW_PROTOCOL=file
export WELD_NO_PARSER_INSTALL=1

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
