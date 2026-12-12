{
  lumen,
  luatools-moon,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.nix-crab.luatools;

  lumenDir = "${config.xdg.dataHome}/Lumen";

  lumenDist = pkgs.runCommand "lumen-dist" { } ''
    mkdir -p "$out"
    ${pkgs.unzip}/bin/unzip -qo ${lumen}/dist/lumen-linux.zip -d "$out"
    chmod +x "$out/lumen"
  '';

  luatoolsDist = pkgs.runCommand "luatools-moon-dist" { } ''
    mkdir -p "$out"
    cp -r ${luatools-moon}/plugin/. "$out/"
    rm -rf "$out/backend/data" "$out/backend/temp_dl"
    rm -f "$out/backend/lua_runtime.log" \
      "$out/backend/loadedappids.txt" \
      "$out/backend/appidlogs.txt"
    chmod +x "$out/backend/scripts/"*.sh "$out/backend/bin/7zz"
  '';

  # Deploy or update the writable runtime copy. This is safe to call
  # repeatedly and preserves LuaTools runtime data.
  deployLuaTools = pkgs.writeShellScript "nix-crab-luatools-deploy" ''
        set -eu

        lumen_dir=${lib.escapeShellArg lumenDir}
        stamp_dir="$lumen_dir/.nix-crab"

        lumen_src=${lib.escapeShellArg "${lumenDist}"}
        plugin_src=${lib.escapeShellArg "${luatoolsDist}"}

        mkdir -p "$lumen_dir" "$stamp_dir"

        lumen_stamp="$stamp_dir/lumen-src"
        plugin_dir="$lumen_dir/luatools"
        plugin_stamp="$stamp_dir/luatools-src"

        # Deploy/update Lumen if missing or its Nix store source changed.
        if [ ! -x "$lumen_dir/lumen.bin" ] \
          || [ ! -x "$lumen_dir/lumen" ] \
          || [ ! -f "$lumen_stamp" ] \
          || [ "$(cat "$lumen_stamp")" != "$lumen_src" ]; then

          chmod -R u+w "$lumen_dir" 2>/dev/null || true

          cp -r "$lumen_src/." "$lumen_dir/"
          mv -f "$lumen_dir/lumen" "$lumen_dir/lumen.bin"

          cat > "$lumen_dir/lumen" <<'EOF'
    #!/bin/sh
    cd "$(dirname "$0")" || exit 1
    export LUMEN_BACKEND_DIR="$PWD/luatools/backend"
    export LUMEN_LUA_DIR="$PWD/lua"
    exec steam-run env -u LD_AUDIT -u LD_PRELOAD ./lumen.bin "$@"
    EOF
          chmod +x "$lumen_dir/lumen"

          printf '%s' "$lumen_src" > "$lumen_stamp"
        fi

        # Deploy/update the plugin without deleting runtime data or downloads.
        if [ ! -d "$plugin_dir" ] \
          || [ ! -f "$plugin_stamp" ] \
          || [ "$(cat "$plugin_stamp")" != "$plugin_src" ]; then

          mkdir -p "$plugin_dir"
          chmod -R u+w "$plugin_dir" 2>/dev/null || true
          cp -r "$plugin_src/." "$plugin_dir/"
          chmod -R u+w "$plugin_dir"

          printf '%s' "$plugin_src" > "$plugin_stamp"
        fi
  '';

  lumenLauncher = pkgs.writeShellScriptBin "lumen" ''
    ${deployLuaTools}
    exec "${lumenDir}/lumen" "$@"
  '';

  steamLauncher = pkgs.writeShellScriptBin "steam" ''
    # Find the real Steam launcher, excluding this wrapper.
    real_steam=""
    oIFS=$IFS
    IFS=:
    for d in $PATH; do
      [ -n "$d" ] || continue
      cand="$d/steam"
      [ -x "$cand" ] || continue
      [ "$cand" -ef "$0" ] && continue
      real_steam="$cand"
      break
    done
    IFS=$oIFS

    if [ -z "$real_steam" ]; then
      echo "nix-crab: system Steam launcher not found on PATH" >&2
      exit 1
    fi

    # Reconstruct Lumen if its runtime directory was deleted.
    ${deployLuaTools}

    if [ -x "${lumenDir}/lumen" ] \
      && ! ${pkgs.procps}/bin/pgrep -f "${lumenDir}/lumen" >/dev/null 2>&1; then
      ${pkgs.util-linux}/bin/setsid "${lumenDir}/lumen" \
        >/dev/null 2>&1 </dev/null &
    fi

    exec "$real_steam" "$@"
  '';
in
{
  options.programs.nix-crab.luatools.enable = lib.mkEnableOption ''
    the LuaTools stack for slsteam-moon: Lumen (backend) and the LuaTools
    plugin, placed under the XDG data directory. Requires
    programs.nix-crab.slssteam-moon.enable on the NixOS side.
  '';

  options.programs.nix-crab.luatools.lumenService = lib.mkEnableOption ''
    a systemd user service for Lumen instead of the Steam-wrapper sidecar.
  '';

  config = lib.mkIf cfg.enable {
    home.packages = [
      lumenLauncher
    ]
    ++ lib.optionals (!cfg.lumenService) [
      steamLauncher
    ];

    # Enable Steam's CEF remote-debugging endpoint.
    home.activation.luatoolsCefMarker = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      touch "$HOME/.steam/steam/.cef-enable-remote-debugging" 2>/dev/null || true
      touch "$HOME/.steam/debian-installation/.cef-enable-remote-debugging" 2>/dev/null || true
    '';

    # Initial deployment and updates during Home Manager activation.
    # Launch wrappers independently repair missing runtime files.
    home.activation.luatoolsMoon = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run ${deployLuaTools}
    '';

    systemd.user.services."nix-crab-lumen" = lib.mkIf cfg.lumenService {
      Unit = {
        Description = "Lumen backend for LuaTools (slsteam-moon)";
        After = [ "graphical-session.target" ];
      };

      Service = {
        Type = "simple";
        ExecStartPre = "${deployLuaTools}";
        ExecStart = "${lumenDir}/lumen";
        Restart = "on-failure";
      };

      Install.WantedBy = [ "default.target" ];
    };
  };
}
