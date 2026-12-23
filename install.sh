#!/bin/sh
# Plugs weld into this machine from the clone it is in; run it again after a `git pull`.
#   ./install.sh             a `weld` command beside the Neovim that is here, which stays as it is
#   ./install.sh --default   `nvim` itself opens weld; the configuration that was there is kept under another name
set -e
root=$(cd "$(dirname "$0")" && pwd -P)
config=${XDG_CONFIG_HOME:-$HOME/.config}
fail() { echo "weld: $1" >&2; exit 1; }

case $1 in
  "") app=weld ;;
  --default) app=nvim ;;
  *) sed -n '2,4s/^# *//p' "$0"; exit 1 ;;
esac
[ "$(uname)" = Linux ] || fail "only Linux is supported for now"
command -v nvim >/dev/null || fail "Neovim 0.12 or newer is needed"
nvim --headless -u NONE "+lua if vim.fn.has('nvim-0.12') == 0 then vim.cmd.cquit() end" +qa || fail "Neovim 0.12 or newer is needed"

if command -v mise >/dev/null; then
  (cd "$root" && mise trust -q mise.toml && mise exec -- cargo build --release --locked)
elif command -v cargo >/dev/null; then
  cargo build --release --locked --manifest-path "$root/Cargo.toml"
else
  fail "Rust is needed to build it: https://rustup.rs or https://mise.jdx.dev"
fi

line="dofile([[$root/nvim-config/init.lua]])"
init=$config/$app/init.lua
if ! grep -qsF "nvim-config/init.lua" "$init"; then
  if [ -e "$config/$app" ] || [ -L "$config/$app" ]; then
    old=$config/$app.before-weld-$(date +%Y%m%d-%H%M%S)
    mv "$config/$app" "$old"
    echo "weld: the old configuration is in $old"
  fi
  mkdir -p "$config/$app"
  printf -- '-- weld; what belongs only to this machine goes below\n%s\n' "$line" >"$init"
elif ! grep -qF "$line" "$init"; then
  sed -i "s|^dofile(.*nvim-config/init.lua.*|$line|" "$init" # the clone moved
fi

mkdir -p "$HOME/.local/bin"
ln -sf "$root/bin/weld-git" "$HOME/.local/bin/weld-git"
if [ $app = weld ]; then
  printf '#!/bin/sh\nNVIM_APPNAME=weld exec nvim "$@"\n' >"$HOME/.local/bin/weld"
  chmod +x "$HOME/.local/bin/weld"
fi
nvim=nvim
[ $app = nvim ] || nvim="$HOME/.local/bin/weld"
"$nvim" --headless "+lua if not pcall(function() require('weld.native').load() end) then vim.cmd.cquit() end" +qa || fail "it was installed but does not start"
echo "weld: ready, open it with \`$app\`, or its git page with \`weld-git\`. \`:checkhealth weld\` lists the language servers and formatters still missing here."
