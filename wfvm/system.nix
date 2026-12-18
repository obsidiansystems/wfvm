# A Windows machine described declaratively and configured in situ, from inside it, as NixOS'
# `nixos-rebuild switch`: the description (a plain attrset, below) is evaluated into one
# output, `wfvm-system`, holding the machine's software as Nix profiles' contents, the
# description resolved to store paths (share\wfvm\config.psd1), and one activation script that
# converges the machine to it:
#
#   <out>\bin\wfvm-activate.cmd [-DryRun] [-From <previous out>]
#
# Generations: activating makes the output the newest generation of the Nix profile
# C:\ProgramData\nix\var\nix\profiles\wfvm, so `nix-env -p <it> --list-generations` lists them
# and `<it>-<n>-link\bin\wfvm-activate.cmd` rolls back to generation n.
#
# Converging creates or updates whatever is declared, and removes what the current generation
# declared and this one does not, of what WFVM manages: its services and firewall rules (all
# `wfvm-*`), and the PATH entries it put on the machine's PATH and users' PATHs itself (recorded in
# C:\ProgramData\wfvm\path-added.json: an entry already there when declared, Windows' own say, is
# never taken off), and files it wrote, if unchanged since. Nothing undeclared is ever touched, so
# the first activation removes nothing.
# Not removed, by choice:
#  - accounts: created and kept in Administrators, never deleted or demoted (a wrong removal
#    could lock everyone out); a user taken out keeps their account and profile;
#  - registry values and Defender: there is no "previous value" to go back to; a value taken out
#    stays as it is (the script says so);
#
# Registry values are strings, numbers (DWORDs) or lists of strings (REG_MULTI_SZ, the whole value).
# A user's `registry` is as the machine's, its keys relative to their hive (`Software\\...`).
#  - `disabledServices`: a service taken out of the list stays disabled (the script says so);
#  - `drivers`: a driver package taken out stays in Windows' driver store, and on the devices
#    using it (the script says so; `pnputil /delete-driver oem<n>.inf /uninstall` removes it).
#
# `drivers = [ <package> ... ]` are driver packages, directories of .inf files with what they
# name, each added to the driver store with `pnputil /add-driver <it>\*.inf /subdirs /install`
# once, when its store path is new to the generation, and installed on whatever devices here it
# matches. One matching none is only staged, not an error, so one description serves machines
# with and without the hardware: Windows installs it when a matching device turns up.
#
# Order: services and firewall rules no longer declared go first, so a renamed one never finds the old
# one holding what it wants (a port); then the `wfvm` profile is switched, before converging,
# so that if converging fails the profile already records what may have been made and the next
# activation (or rollback) removes against it; then everything declared, with Windows services
# disabled before WFVM's services start (Windows' sshd frees port 22 for WFVM's).
#
# `-DryRun` prints what activating would change and changes nothing. `-From` compares with
# another output's description instead of the current generation's.
{ pkgs, config }:
let
  inherit (pkgs) lib;

  known = [
    "nix"
    "environment"
    "machinePath"
    "users"
    "services"
    "firewall"
    "registry"
    "files"
    "disabledServices"
    "drivers"
    "defender"
    "jigd"
    "nix-daemon"
    "sshd"
  ];
  unknown = builtins.filter (n: !(builtins.elem n known)) (builtins.attrNames config);

  profiles = ''C:\ProgramData\nix\var\nix\profiles'';

  # One Nix profile's contents, as nixpkgs' buildEnv: every file of every package, symlinked
  # (the launchers of repkgs' programs find their real programs through the symlink), the first
  # listed winning a collision. Each repkgs package's top-level exports.json is build metadata,
  # not something to install, and every package has one: skipped
  env =
    name: packages:
    pkgs.runCommand name { } (
      ''
        mkdir -p $out
        for p in ${lib.concatMapStringsSep " " (p: "'${p}'") packages}; do
          (cd "$p" && find . ! -path . | sed "s|^\./||") | while read -r f; do
            case "$f" in
              exports.json) ;;
              *)
                if [ -d "$p/$f" ] && [ ! -L "$p/$f" ]; then
                  mkdir -p "$out/$f"
                elif [ -e "$out/$f" ] || [ -L "$out/$f" ]; then
                  echo "collision: $f of $p, keeping $(readlink "$out/$f")"
                else
                  ln -s "$p/$f" "$out/$f"
                fi
                ;;
            esac
          done
        done
      ''
    );

  # A service `wfvm-<name>`, as SYSTEM, started at boot and restarted 5 s after it fails.
  # `program` must speak to the Service Control Manager itself (like `nix daemon --service`)
  service =
    {
      program,
      args ? [ ],
      environment ? { },
    }:
    {
      inherit program args environment;
    };

  # convenience services: jigd (the compile cache every repkgs build uses), the Nix daemon, and
  # repkgs' sshd with its firewall rule (Windows' own rule lets in Windows' sshd.exe only). sshd
  # on port 22 needs Windows' sshd disabled: `disabledServices = [ "sshd" ]`
  sshdPort = config.sshd.port or 22;
  conveniences =
    lib.optional (config.jigd.enable or false) {
      name = "jigd";
      value = service {
        program = "${pkgs.jigd}\\bin\\jigd.exe";
        args = [
          "--service"
          "${builtins.storeDir}\\..\\var\\nix\\jigd\\socket"
        ];
        environment = {
          NIX_STORE_DIR = builtins.storeDir;
          XDG_CACHE_HOME = "%ProgramData%";
        };
      };
    }
    ++ lib.optional (config.nix-daemon.enable or false) {
      name = "nix-daemon";
      value = service {
        program = "${pkgs.nix}\\bin\\nix.exe";
        args = [
          "daemon"
          "--service"
        ];
      };
    }
    ++ lib.optional (config.sshd.enable or false) {
      name = "sshd";
      value = service {
        program = "${pkgs.win32-openssh}\\bin\\sshd.exe";
        args = lib.optionals (sshdPort != 22) [
          "-o"
          "Port=${toString sshdPort}"
        ];
      };
    };
  firewallConveniences = lib.optional (config.sshd.enable or false) {
    name = "sshd";
    value = {
      port = sshdPort;
      # activation resolves a launcher to the real program
      program = "${pkgs.win32-openssh}\\bin\\sshd.exe";
    };
  };

  users = builtins.mapAttrs (
    name: u:
    let
      admin = u.admin or false;
    in
    assert admin || throw "user ${name}: only administrators for now";
    {
      inherit admin;
      keys = u.keys or [ ];
      # their profile where Nix puts it with `use-xdg-base-directories`, set once Windows has made
      # their profile (NTUSER.DAT, at first logon), and its bin on their PATH
      profile = if u ? packages then env "wfvm-user-${name}" u.packages else null;
      path = lib.optional (u ? packages) "%LOCALAPPDATA%\\nix\\state\\profile\\bin" ++ u.path or [ ];
      # as `registry`, the keys relative to their hive (their HKCU), set once they have a profile
      registry = u.registry or { };
    }
  ) (config.users or { });

  admins = builtins.filter (n: users.${n}.admin) (builtins.attrNames users);
  adminKeys = builtins.concatMap (n: users.${n}.keys) admins;

  systemPackages = config.environment.systemPackages or [ ];

  description = {
    nixEnv = "${pkgs.nix}\\bin\\nix-env.exe";
    nixConf = config.nix.conf or null;
    # the shared profile, as NixOS' environment.systemPackages, its bin leading the machine PATH
    systemProfile = {
      path = "${profiles}\\default";
      env = env "wfvm-system-packages" systemPackages;
    };
    machinePath = [ "${profiles}\\default\\bin" ] ++ config.machinePath or [ ];
    inherit users;
    # administrators_authorized_keys, wholly WFVM's once any administrator has keys: with
    # password logins off, an empty one would lock everyone out, so none means left alone
    adminKeys = if adminKeys == [ ] then null else adminKeys;
    services = builtins.listToAttrs conveniences // builtins.mapAttrs (_: service) (config.services or { });
    # inbound TCP rules `wfvm-<name>`: `{ port; program ? null; }`
    firewall = builtins.listToAttrs firewallConveniences // config.firewall or { };
    # `{ "HKLM:\\SOFTWARE\\..." = { <value> = <int: DWORD, string: REG_SZ>; }; }`
    registry = config.registry or { };
    # `{ "<path>".text = "..."; }`, the path absolute, environment variables (%SystemRoot%) allowed
    files = builtins.mapAttrs (_: f: f.text) (config.files or { });
    # Windows' own services to stop and disable (not remove), as for one a WFVM service replaces
    disabledServices = config.disabledServices or [ ];
    # driver packages, each a directory of .inf files and the files they name, by store path
    drivers = map (d: "${d}") (config.drivers or [ ]);
    # Defender's real-time protection on or off; null leaves it alone
    defenderRealtime = config.defender.realtime or null;
  };

  # a PowerShell data file, not JSON: store paths of content-addressed derivations are put into
  # it at build time, unescaped; single-quoted strings take backslashes as they are
  quote = s: "'" + builtins.replaceStrings [ "'" ] [ "''" ] s + "'";
  toPsd1 =
    v:
    if v == null then
      "$null"
    else if builtins.isBool v then
      (if v then "$true" else "$false")
    else if builtins.isInt v then
      toString v
    else if builtins.isList v then
      "@(" + lib.concatMapStringsSep ", " toPsd1 v + ")"
    else if builtins.isAttrs v && !(v ? outPath) then
      "@{ " + lib.concatMapStringsSep "; " (k: "${quote k} = ${toPsd1 v.${k}}") (builtins.attrNames v) + " }"
    else
      quote "${v}";
  descriptionFile = pkgs.writeText "wfvm-config.psd1" (toPsd1 description + "\n");
in
assert unknown == [ ] || throw "wfvm.system: unknown settings ${builtins.concatStringsSep ", " unknown}";
# share\wfvm\out is the output itself, for the `wfvm` profile: the script may be run through a
# generation's link, which is not a store path
pkgs.runCommand "wfvm-system" { } ''
  mkdir -p $out/bin $out/share/wfvm
  cp "${descriptionFile}" $out/share/wfvm/config.psd1
  cp "${./activate.ps1}" $out/share/wfvm/activate.ps1
  printf '%s' "$out" > $out/share/wfvm/out
  printf '@powershell -NoProfile -ExecutionPolicy Bypass -File "%s" %%*\r\n' "$out/share/wfvm/activate.ps1" > $out/bin/wfvm-activate.cmd
''
