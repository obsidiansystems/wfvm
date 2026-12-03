# Configure the Windows machine this runs on, from inside it, rather than an image in a fresh
# VM: as `nixos-rebuild switch` is to NixOS' image builders. Layers are the same as for
# makeWindowsImage, unchanged: their scripts only reach the machine through win-put, win-get,
# win-exec and win-wait, which here act on this machine, in `dir`, instead of going over ssh
# into a VM. Built by Nix on the Windows machine itself (pkgs from repkgs.nix with
# `system = "x86_64-windows"`), which is what makes this possible at all. Fresh images stay the
# default ("cattle not pets"); this is for machines that already exist.
#
#   <out>\bin\wfvm-activate.cmd
{
  pkgs,
  layers,
  # where win-put puts and win-exec runs, as the VM user's home is over ssh. Not the WFVM
  # checkout people keep at %USERPROFILE%\wfvm
  dir ? "$USERPROFILE/.wfvm",
}:
let
  inherit (pkgs) lib;

  layerScripts = map (l: pkgs.writeText "wfvm-layer-${l.name}" l.script) layers;

  activate = pkgs.writeText "wfvm-activate.sh" (
    ''
      set -eu
      WFVM_DIR=''${WFVM_DIR:-${dir}}
      mkdir -p "$WFVM_DIR"
      win-put() { echo "win-put $1 -> $2"; cp -r "$1" "$WFVM_DIR/$2"; }
      win-get() { echo "win-get $1"; cp -r "$WFVM_DIR/$1" .; }
      # via a .cmd file: cmd's own command line quoting would mangle the command
      win-exec() {
        (cd "$WFVM_DIR" && printf '@echo off\r\n%s\r\nexit /b %%errorlevel%%\r\n' "$1" > .wfvm-exec.cmd && cmd.exe /c .wfvm-exec.cmd)
      }
      win-wait() { :; }
    ''
    + lib.concatMapStringsSep "\n" (s: ''
      echo "Applying layer $(basename '${s}')..."
      (cd "$(mktemp -d)" && . '${s}')
    '') layerScripts
  );
in
pkgs.runCommand "wfvm-in-situ" { } ''
  mkdir -p $out/bin
  printf '@"%s" "%s" %%*\r\n' "${pkgs.runtimeShell}" "${activate}" > $out/bin/wfvm-activate.cmd
''
