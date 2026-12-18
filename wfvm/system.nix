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
# `impure.*` settings are lower quality than the rest, and named so: what they give is not pinned
# by the description, only converged to, puppet-style, by a vendor's own installer that fetches
# whatever its vendor serves at that moment and may update itself later. Activating checks
# whether the machine already has what is declared and runs the installer only if not; it never
# reconciles an installed product with a changed setting, nor removes one no longer declared.
# Used only where a vendor gives no other way in. Both a dry run and activation say so.
#
# `userRights.<right> = [ <who> ... ]` grants Windows user rights (Local Security Policy's "User
# Rights Assignment"), e.g. `SeCreateSymbolicLinkPrivilege`, "Create symbolic links", which lets
# non-elevated users make symlinks: narrower than Developer Mode, which allows that too but also
# sideloading unsigned app packages. `"*"` is every signed-in user (Authenticated Users), else
# account names and `@<group>`s. Those declared are added to whoever already holds the right
# (Windows' defaults, or anyone's grants, are kept); those the previous generation declared and
# this one does not lose it, never Administrators. A grant takes effect at the user's next logon.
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
    "impure"
    "rdp-pubkey"
    "userRights"
  ];
  unknown = builtins.filter (n: !(builtins.elem n known)) (builtins.attrNames config);

  profiles = ''C:\ProgramData\nix\var\nix\profiles'';

  # One Nix profile's contents, as nixpkgs' buildEnv: every file of every package, symlinked
  # (the launchers of repkgs' programs find their real programs through the symlink), the first
  # listed winning a collision. Each repkgs package's top-level exports.json is build metadata,
  # not something to install, and every package has one: skipped
  env =
    name: packages:
    pkgs.runCommand name { } (''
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
    '');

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
  # `nix-daemon.allowedUsers`, as NixOS' `nix.settings.allowed-users`: who may connect to the
  # daemon's socket, `"*"` (the default, as Nix's) for every signed-in user (Authenticated Users),
  # else account names and `@<group>`s. On Windows connecting to an AF_UNIX socket needs write
  # access to its file, and the daemon's chmod 0666 does nothing there: the socket takes its
  # directory's inheritable ACL, ProgramData's, which leaves Users read-only. So activation grants
  # write (not modify: no deleting the socket) on files in it, which the daemon's socket inherits
  nixDaemonSocket = lib.optionalAttrs (config.nix-daemon.enable or false) {
    dir = "${builtins.storeDir}\\..\\state\\daemon-socket";
    allowed = map (
      u: if builtins.substring 0 1 u == "@" then builtins.substring 1 (-1) u else u
    ) (config.nix-daemon.allowedUsers or [ "*" ]);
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

  # `rdp-pubkey.enable`: RDP logons with the users' SSH keys (rdp-pubkey.nix)
  rdpPubkey = import ./rdp-pubkey.nix {
    inherit pkgs users;
    cfg = config.rdp-pubkey or { };
  };

  systemPackages = config.environment.systemPackages or [ ];

  # `nix.priority = { cpu = "BelowNormal"; io = "Low"; }`: every Nix process (`nix.exe`, the
  # daemon and clients alike, as a client without `store = daemon` builds itself) starts at that
  # CPU priority class and I/O priority, and so do builders, which inherit both: builds then yield
  # to interactive sessions (RDP) on a saturated machine. Windows' Image File Execution Options
  # PerfOptions for `nix.exe`, so it needs no service restart, and applies to Nix processes
  # started afterwards. A wrapper cannot do it for the daemon: only the program the Service
  # Control Manager starts can talk to it. Each is optional, unset leaving Windows' default
  # (Normal); one taken out stays as it was, as other registry values do
  cpuPriorityClasses = {
    Idle = 1;
    Normal = 2;
    BelowNormal = 5;
    AboveNormal = 6;
  };
  ioPriorities = {
    VeryLow = 0;
    Low = 1;
    Normal = 2;
  };
  nixPriority = config.nix.priority or { };
  nixPerfOptions =
    lib.optionalAttrs (nixPriority ? cpu) {
      CpuPriorityClass =
        cpuPriorityClasses.${nixPriority.cpu}
          or (throw "nix.priority.cpu: one of ${toString (builtins.attrNames cpuPriorityClasses)}");
    }
    // lib.optionalAttrs (nixPriority ? io) {
      IoPriority =
        ioPriorities.${nixPriority.io}
          or (throw "nix.priority.io: one of ${toString (builtins.attrNames ioPriorities)}");
    };
  nixRegistry = lib.optionalAttrs (nixPerfOptions != { }) {
    "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Image File Execution Options\\nix.exe\\PerfOptions" =
      nixPerfOptions;
  };

  # `impure.office`: Microsoft Office by Click-to-Run, the only way Microsoft installs it, through
  # the Office Deployment Tool (`setup.exe /configure <xml>`), which downloads Office from
  # Microsoft's CDN at install time: which version arrives is Microsoft's say, not the
  # description's, and Office updates itself afterwards unless `updates = false`. Installed once,
  # when ClickToRun's ProductReleaseIds lack a declared product; never changed, repaired or
  # removed after. No product keys or activation here: a retail product is activated by signing
  # in, by hand.
  #   products: Click-to-Run product IDs (`HomeBusiness2024Retail`, `O365ProPlusRetail`, ...)
  #   languages ? [ "en-us" ]; excludeApps ? [ ] (`Teams`, `OneDrive`, `Outlook`, ...)
  #   channel ? "Current" (`MonthlyEnterprise`, `PerpetualVL2024`, ...); updates ? true
  officeConfig = config.impure.office or null;
  # attribute values in the configuration XML
  xmlAttr = s: builtins.replaceStrings [ "&" "\"" "<" ] [ "&amp;" "&quot;" "&lt;" ] s;
  officeProduct =
    o: id:
    "    <Product ID=\"${xmlAttr id}\">\n"
    + lib.concatMapStringsSep "" (l: "      <Language ID=\"${xmlAttr l}\" />\n") (
      o.languages or [ "en-us" ]
    )
    + lib.concatMapStringsSep "" (a: "      <ExcludeApp ID=\"${xmlAttr a}\" />\n") (
      o.excludeApps or [ ]
    )
    + "    </Product>\n";
  # AcceptEULA answers the license terms' prompt, for an unattended install; it configures no
  # licensing (keys, activation)
  officeXml =
    o:
    pkgs.writeText "office-configuration.xml" (
      ''
        <Configuration>
          <Add OfficeClientEdition="64" Channel="${xmlAttr (o.channel or "Current")}">
      ''
      + lib.concatMapStringsSep "" (officeProduct o) o.products
      + ''
          </Add>
          <Updates Enabled="${if o.updates or true then "TRUE" else "FALSE"}" />
          <Display Level="None" AcceptEULA="TRUE" />
        </Configuration>
      ''
    );
  # The Office Deployment Tool's setup.exe as Microsoft's CDN serves it, pinned by hash. The URL
  # is unversioned: a new ODT from Microsoft shows up as a hash mismatch (`impure.office.setupHash`
  # to follow it) once this one is out of the store. Microsoft's versioned download,
  # officedeploymenttool_<version>.exe, is a self-extracting cabinet around this same file (the
  # hash below is that of 20527-20150's), which a build here would need a cabinet extractor for
  officeSetup =
    o:
    builtins.fetchurl {
      url = "https://officecdn.microsoft.com/pr/wsus/setup.exe";
      sha256 = o.setupHash or "daea2a1c2beef16e88dded58916b9c4d816ff247e76ee5ebb41c3810fee16be1";
    };
  office =
    if officeConfig == null then
      null
    else
      {
        inherit (officeConfig) products;
        setup = officeSetup officeConfig;
        config = officeXml officeConfig;
      };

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
    services =
      builtins.listToAttrs conveniences // builtins.mapAttrs (_: service) (config.services or { });
    # the Nix daemon's socket directory and who may connect (`nixDaemonSocket`); null for none
    daemonSocket = if nixDaemonSocket == { } then null else nixDaemonSocket;
    # `{ <right> = [ <who> ... ]; }`, groups' `@` dropped, as `nixDaemonSocket.allowed`'s
    userRights = builtins.mapAttrs (
      _: map (u: if builtins.substring 0 1 u == "@" then builtins.substring 1 (-1) u else u)
    ) (config.userRights or { });
    # inbound TCP rules `wfvm-<name>`: `{ port; program ? null; }`
    firewall = builtins.listToAttrs firewallConveniences // config.firewall or { };
    # `{ "HKLM:\\SOFTWARE\\..." = { <value> = <int: DWORD, string: REG_SZ>; }; }`
    registry = nixRegistry // rdpPubkey.registry or { } // config.registry or { };
    # `{ "<path>".text = "..."; }`, the path absolute, environment variables (%SystemRoot%) allowed
    files = rdpPubkey.files or { } // builtins.mapAttrs (_: f: f.text) (config.files or { });
    # Windows' own services to stop and disable (not remove), as for one a WFVM service replaces
    disabledServices = config.disabledServices or [ ];
    # driver packages, each a directory of .inf files and the files they name, by store path
    drivers = map (d: "${d}") (config.drivers or [ ]);
    # Defender's real-time protection on or off; null leaves it alone
    defenderRealtime = config.defender.realtime or null;
    # Office, unpinned, converged by Microsoft's installer (`impure.office`, above); null for none
    inherit office;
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
      "@{ "
      + lib.concatMapStringsSep "; " (k: "${quote k} = ${toPsd1 v.${k}}") (builtins.attrNames v)
      + " }"
    else
      quote "${v}";
  descriptionFile = pkgs.writeText "wfvm-config.psd1" (toPsd1 description + "\n");
in
assert
  unknown == [ ] || throw "wfvm.system: unknown settings ${builtins.concatStringsSep ", " unknown}";
# share\wfvm\out is the output itself, for the `wfvm` profile: the script may be run through a
# generation's link, which is not a store path
pkgs.runCommand "wfvm-system" { } ''
  mkdir -p $out/bin $out/share/wfvm
  cp "${descriptionFile}" $out/share/wfvm/config.psd1
  cp "${./activate.ps1}" $out/share/wfvm/activate.ps1
  printf '%s' "$out" > $out/share/wfvm/out
  printf '@powershell -NoProfile -ExecutionPolicy Bypass -File "%s" %%*\r\n' "$out/share/wfvm/activate.ps1" > $out/bin/wfvm-activate.cmd
''
