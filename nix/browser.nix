# Build via: nix-build -E 'with import <nixpkgs> {}; callPackage ./nix/browser.nix {}'
# Wrap the installed upstream app, not the user-facing shim (which may itself
# be a wrapper). No installation, sandbox overrides or display server required.
{ lib, runCommand, writeShellScript, glib, nspr, nss, at-spi2-core, cups,
  dbus, cairo, gtk3, pango, libx11, libxcomposite, libxdamage, libxext,
  libxfixes, libxrandr, libgbm, expat, libxcb, libxkbcommon, systemdLibs,
  alsa-lib, coreutils, sqlite, xvfb-run }:
let
  libs = lib.makeLibraryPath [ glib nspr nss at-spi2-core cups.lib dbus cairo
    gtk3 pango libx11 libxcomposite libxdamage libxext libxfixes libxrandr
    libgbm expat libxcb libxkbcommon systemdLibs alsa-lib ];
  launcher = writeShellScript "rex-terminal-browser" ''
    app="$HOME/.local/share/terminal-browser/app/bin/terminal-browser"
    if [[ ! -x "$app" ]]; then
      echo "Install terminal-browser first: missing $app" >&2
      exit 1
    fi
    export LD_LIBRARY_PATH="${libs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    exec "$app" "$@"
  '';
  ephemeral = writeShellScript "rex-ephemeral" (''
    export LD_LIBRARY_PATH="${libs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export XVFB=${xvfb-run}/bin/xvfb-run ENTRY=${./ephemeral.cjs}
  '' + builtins.readFile ./ephemeral.sh);
in runCommand "rex-browser" {} ''
  mkdir -p "$out/bin" "$out/share/rex/rex-ladybird/bin"
  ln -s ${launcher} "$out/bin/rex-terminal-browser"
  cp ${../extensions/rex-ladybird/bin/ladyctl} "$out/share/rex/rex-ladybird/bin/ladyctl"
  substitute ${../extensions/rex-ladybird/init.lua} "$out/share/rex/rex-ladybird/init.lua" \
    --replace-fail '{ "test", ' '{ "${coreutils}/bin/test", ' \
    --replace-fail '{ "mkdir", ' '{ "${coreutils}/bin/mkdir", ' \
    --replace-fail 'run({ "sqlite3", ' 'run({ "${lib.getBin sqlite}/bin/sqlite3", '
  cat > "$out/share/rex/browser.lua" <<LUA
  dofile("$out/share/rex/rex-ladybird/init.lua").setup{ terminal_browser = "$out/bin/rex-terminal-browser", ephemeral_factory = "${ephemeral}" }
LUA
''
