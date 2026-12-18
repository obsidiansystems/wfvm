# WFVM on repkgs (https://github.com/repkgs-org/repkgs) instead of nixpkgs: a `pkgs` with just
# what WFVM uses, its trivial builders and `lib` written here, its packages from repkgs. The
# rest of WFVM takes this as its `pkgs` unchanged.
{
  repkgs,
  system ? builtins.currentSystem,
}:
let
  # Windows mode: building on a Windows machine itself, for configuring it in situ. repkgs has
  # no package set for a Windows build machine yet, so its builders run the Windows seed's
  # busybox-w32, and there are no packages, just the builders and lib
  windows = builtins.match ".*-windows" system != null;
  # paths, not strings: no copy of repkgs, and a Windows store path string will not import
  seed =
    ((import (repkgs + "/nix/sources.nix") { unpacker = null; }) (
      repkgs + "/pkgs/se/seed/sources.toml"
    )).fetch
      system;
  r = import repkgs { inherit system; };
  shell = if windows then "${seed}/bin/sh.exe" else "${r.bash}/bin/bash";

  lib = rec {
    inherit (builtins) concatStringsSep;
    optional = cond: x: if cond then [ x ] else [ ];
    optionals = cond: xs: if cond then xs else [ ];
    optionalString = cond: s: if cond then s else "";
    optionalAttrs = cond: as: if cond then as else { };
    concatStrings = concatStringsSep "";
    concatMapStringsSep =
      sep: f: xs:
      concatStringsSep sep (map f xs);
    mapAttrsToList = f: attrs: map (n: f n attrs.${n}) (builtins.attrNames attrs);
    makeBinPath = ps: concatMapStringsSep (if windows then ";" else ":") (p: "${p}/bin") ps;
    flatten = x: if builtins.isList x then builtins.concatMap flatten x else [ x ];
    unique = builtins.foldl' (acc: x: if builtins.elem x acc then acc else acc ++ [ x ]) [ ];
    strings = { inherit concatStringsSep; };
    attrsets = { inherit mapAttrsToList; };
  };

  # what nixpkgs' stdenv puts on PATH for a runCommand script
  baseTools =
    if windows then
      [ seed ]
    else
      [
        r.bash
        r.coreutils
        r.findutils
        r.diffutils
        r.sed
        r.grep
        r.gawk
        r.xz
      ];

  # The one stdenv shell function WFVM's scripts use: a store path's name without its hash.
  # And errexit in command substitutions too, so that a missing one fails the build rather
  # than substituting nothing
  prelude =
    if windows then
      # busybox ash: no shopt, no ${b:33}
      ''
        set -euo pipefail
        stripHash() { basename "$1" | cut -c34-; }
      ''
    else
      ''
        set -euo pipefail
        shopt -s inherit_errexit
        stripHash() { local b; b=$(basename "$1"); echo "''${b:33}"; }
      '';

  # nixpkgs' runCommand: `script` is bash, with `buildInputs` and `nativeBuildInputs` on PATH
  # and the rest of `env` in the environment. The script goes in the environment too, not
  # builtins.toFile, as it names other store paths
  runCommand =
    name: env: script:
    derivation (
      builtins.removeAttrs env [
        "buildInputs"
        "nativeBuildInputs"
      ]
      // {
        inherit name system;
        builder = shell;
        args = [
          "-c"
          ''eval "$prelude"; eval "$buildCommand"''
        ];
        inherit prelude;
        buildCommand = script;
        PATH = lib.makeBinPath (baseTools ++ env.buildInputs or [ ] ++ env.nativeBuildInputs or [ ]);
      }
    );

  writeText =
    name: text:
    runCommand name { inherit text; } ''
      printf '%s' "$text" > $out
    '';
  writeScript =
    name: text:
    runCommand name { inherit text; } ''
      printf '%s' "$text" > $out
      chmod +x $out
    '';
  writeShellScriptBin =
    name: text:
    runCommand name { inherit text; } ''
      mkdir -p $out/bin
      printf '#!%s\n%s' ${shell} "$text" > $out/bin/${name}
      chmod +x $out/bin/${name}
    '';

  hashArgs =
    a:
    if a ? sha256 then
      {
        outputHashAlgo = "sha256";
        outputHash = a.sha256;
      }
    else
      { outputHash = a.hash; };

  fetchurl =
    a:
    import <nix/fetchurl.nix> (
      {
        inherit (a) url;
      }
      // (if a ? sha256 then { inherit (a) sha256; } else { inherit (a) hash; })
      // (if a ? name then { inherit (a) name; } else { })
    );

  # nixpkgs' requireFile: a fixed-output path that has to be added to the store by hand (the
  # Windows ISO), failing with how to if it is not there
  requireFile =
    a:
    derivation (
      {
        inherit system;
        name = a.name;
        builder = shell;
        args = [
          "-c"
          ''
            echo ${
              builtins.toJSON (
                a.message or "add ${a.name}${
                  if a ? url then " (from ${a.url})" else ""
                } to the store with nix-store --add-fixed"
              )
            } >&2
            exit 1
          ''
        ];
        outputHashMode = "flat";
      }
      // hashArgs a
    );

  # p7zip's 7z, from 7-Zip's own 7zz. overrideAttrs is for WFVM setting meta, which means
  # nothing here
  p7zip =
    let
      self =
        runCommand "p7zip" { } ''
          mkdir -p $out/bin
          ln -s ${r."7zip"}/bin/7zz $out/bin/7z
        ''
        // {
          overrideAttrs = _: self;
        };
    in
    self;

  # guestfs-tools for `virt-make-fs --partition --type=fat DIR IMAGE`, all WFVM uses it for:
  # a FAT32 partition in an MBR image, written with mtools, so no libguestfs appliance
  guestfs-tools = runCommand "virt-make-fs" { } ''
    mkdir -p $out/bin
    cat > $out/bin/virt-make-fs <<'EOF'
    #!${r.bash}/bin/bash
    set -euo pipefail
    export PATH=${
      lib.makeBinPath [
        r.coreutils
        r.util-linux
        r.mtools
      ]
    }
    [ "$1 $2" = "--partition --type=fat" ] || { echo "virt-make-fs: only --partition --type=fat DIR IMAGE" >&2; exit 1; }
    dir=$3 img=$4
    # the files, 10% for FAT's own, and 64 MiB, in whole MiB
    mib=$(( ($(du -sbL "$dir" | cut -f1) * 11 / 10) / 1048576 + 64 ))
    truncate -s "$((mib + 1))M" "$img"
    echo 'start=2048, type=c' | sfdisk --quiet --label dos "$img"
    mformat -i "$img@@1M" -F -T $((mib * 2048)) ::
    mcopy -s -i "$img@@1M" "$dir"/* ::/
    EOF
    chmod +x $out/bin/virt-make-fs
  '';

  # nixpkgs' OVMF: WFVM overrides it for secure boot and takes `.fd`. repkgs' ovmf has the
  # secure boot images built in already
  OVMF =
    let
      self = {
        fd = r.ovmf;
        override = _: self;
      };
    in
    self;

  pkgs = {
    inherit
      lib
      runCommand
      writeText
      writeScript
      writeShellScriptBin
      fetchurl
      requireFile
      p7zip
      guestfs-tools
      OVMF
      ;
    inherit (r)
      qemu
      swtpm
      socat
      sshpass
      openssh
      wimlib
      go
      libxml2
      jigd
      nix
      rdp-pubkey
      ;
    # Win32-OpenSSH builds for the msvc ABI, from Visual Studio projects: repkgs' msvc variant
    win32-openssh =
      (import repkgs {
        inherit system;
        platform = "x86_64-windows-msvc";
      }).win32-openssh;
    runtimeShell = shell;
    callPackage = f: args: import f ({ inherit pkgs; } // args);
    cdrkit = throw "WFVM on repkgs: cdrkit is not packaged, so no legacy BIOS installs (efi = false)";
    expect = throw "WFVM on repkgs: expect is not packaged, so no MSYS2 layer";
    stdenv.mkDerivation = throw "WFVM on repkgs: stdenv.mkDerivation is only for the MSYS2 layer";
  };
in
pkgs
