# Configure the Windows machine this runs on, from inside it, rather than an image in a fresh
# VM: as `nixos-rebuild switch` is to NixOS' image builders. Layers are the same as for
# makeWindowsImage, unchanged: their scripts only reach the machine through win-put, win-get,
# win-exec and win-wait, which here act on this machine, in `dir`, instead of going over ssh
# into a VM. Built by Nix on the Windows machine itself (pkgs from repkgs.nix with
# `system = "x86_64-windows"`), which is what makes this possible at all. Fresh images stay the
# default ("cattle not pets"); this is for machines that already exist.
#
#   <out>\bin\wfvm-activate.cmd [--dry-run] [--from <previous out>]
#
# Generations, as NixOS' system profile: activating makes this output the newest generation of
# the Nix profile `profile`, so `nix-env -p <profile> --list-generations` lists them and
# `<profile>-<n>-link\bin\wfvm-activate.cmd` rolls back to generation n (as a new generation, as
# `nixos-rebuild switch` of an older config would).
#
# Pruning: a layer may say what it owns, `owns = { services = [ "wfvm-jigd" ]; ... }` (the
# kinds are `kinds` below), and the union is this output's share\wfvm\manifest. Activating
# removes what the current generation's manifest owns and this one's does not, so a layer taken
# out of the config takes its service, firewall rule, PATH entries... with it. Nothing else is
# ever removed: not what no manifest named (so the first activation prunes nothing), and not
# services, tasks or firewall rules outside `wfvm-*`, whatever a manifest says. Accounts are not
# owned, so never removed: a wrong removal could lock everyone out.
#
# Pruning comes first, before any layer: a service or firewall rule renamed must not have the
# old one still holding the port the new one wants, and nothing a layer applies can then be
# undone by pruning. Then the profile is switched, still before the layers, so that if one of
# them fails the profile already records what may have been made: activating again, or rolling
# back, prunes against it. `--dry-run` prints what would be pruned and which layers would be
# applied, and changes nothing. `--from` prunes against another output's manifest instead of the
# profile's, to see what activating after it would do.
{
  pkgs,
  layers,
  # where win-put puts and win-exec runs, as the VM user's home is over ssh. Not the WFVM
  # checkout people keep at %USERPROFILE%\wfvm
  dir ? "$USERPROFILE/.wfvm",
  # the Nix profile whose generations are this machine's configurations
  profile ? ''C:\ProgramData\nix\var\nix\profiles\wfvm'',
}:
let
  inherit (pkgs) lib;

  # what `owns` may list, and the kind each is recorded as in the manifest
  kinds = {
    # Windows services, `wfvm-*` only: stopped and deleted
    services = "service";
    # scheduled tasks, `wfvm-*` only: stopped and unregistered
    tasks = "task";
    # firewall rules by name, `wfvm-*` only: removed
    firewallRules = "firewall-rule";
    # directories on the machine's PATH, and on the activating user's: taken off it
    machinePath = "machine-path";
    userPath = "user-path";
    # Nix profiles: emptied (a new, empty generation), if they exist
    profiles = "profile";
  };

  ownsOf =
    l:
    let
      owns = l.owns or { };
      bad = builtins.filter (k: !(kinds ? ${k})) (builtins.attrNames owns);
    in
    if bad != [ ] then
      throw "layer ${l.name} owns unknown kinds: ${builtins.concatStringsSep ", " bad}"
    else
      builtins.concatMap (k: map (v: "${kinds.${k}} ${v}") owns.${k}) (builtins.attrNames owns);

  manifest = pkgs.writeText "wfvm-manifest" (
    lib.concatMapStringsSep "" (e: e + "\n") (lib.unique (builtins.concatMap ownsOf layers))
  );

  layerScripts = map (l: pkgs.writeText "wfvm-layer-${l.name}" l.script) layers;

  # Removes what `$Old` owns and `$New` does not; `$Old` missing means no previous generation
  prune = builtins.toFile "wfvm-prune.ps1" ''
    param($Old, $New, $NixEnv, [switch]$DryRun)
    $ErrorActionPreference = "Stop"
    function Entries($f) {
      if (-not (Test-Path -LiteralPath $f)) { return @() }
      @(Get-Content -LiteralPath $f | Where-Object { $_ })
    }
    if (-not (Test-Path -LiteralPath $Old)) {
      Write-Output "prune: no previous manifest ($Old): nothing to prune"
      exit 0
    }
    $keep = Entries $New
    $gone = @(Entries $Old | Where-Object { $keep -notcontains $_ })
    if (-not $gone) { Write-Output "prune: nothing to prune"; exit 0 }
    function Norm($d) {
      $d = [Environment]::ExpandEnvironmentVariables($d)
      try { $d = [IO.Path]::GetFullPath($d) } catch { }
      $d.TrimEnd('\')
    }
    function UnPath($scope, $dir) {
      $n = Norm $dir
      $path = @([Environment]::GetEnvironmentVariable('Path', $scope) -split ';' | Where-Object { $_ })
      $rest = @($path | Where-Object { (Norm $_) -ne $n })
      if ($rest.Count -eq $path.Count) { Write-Output "prune: $scope PATH has no $dir"; return }
      $verb = if ($DryRun) { "would take" } else { "taking" }
      Write-Output "prune: $verb $dir off the $scope PATH"
      if (-not $DryRun) { [Environment]::SetEnvironmentVariable('Path', ($rest -join ';'), $scope) }
    }
    foreach ($e in $gone) {
      $kind, $name = $e -split ' ', 2
      if (@("service", "task", "firewall-rule") -contains $kind -and -not $name.StartsWith("wfvm-")) {
        Write-Output "prune: skipping $kind $name, not wfvm-*"
        continue
      }
      $verb = if ($DryRun) { "would remove" } else { "removing" }
      switch ($kind) {
        "service" {
          if (-not (Get-Service $name -ErrorAction SilentlyContinue)) { Write-Output "prune: no service $name"; break }
          Write-Output "prune: $verb service $name"
          if (-not $DryRun) {
            Stop-Service $name -Force -ErrorAction SilentlyContinue
            sc.exe delete $name | Out-Null
            if ($LASTEXITCODE) { throw "sc.exe delete $name exited with $LASTEXITCODE" }
          }
        }
        "task" {
          if (-not (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)) { Write-Output "prune: no task $name"; break }
          Write-Output "prune: $verb scheduled task $name"
          if (-not $DryRun) {
            Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
            Unregister-ScheduledTask -TaskName $name -Confirm:$false
          }
        }
        "firewall-rule" {
          if (-not (Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue)) { Write-Output "prune: no firewall rule $name"; break }
          Write-Output "prune: $verb firewall rule $name"
          if (-not $DryRun) { Remove-NetFirewallRule -Name $name }
        }
        "machine-path" { UnPath 'Machine' $name }
        "user-path" { UnPath 'User' $name }
        "profile" {
          $p = [Environment]::ExpandEnvironmentVariables($name)
          if (-not (Test-Path -LiteralPath $p)) { Write-Output "prune: no profile $p"; break }
          Write-Output "prune: $verb everything in profile $p"
          if (-not $DryRun) {
            & $NixEnv -p $p --uninstall '*'
            if ($LASTEXITCODE) { throw "nix-env --uninstall in $p exited with $LASTEXITCODE" }
          }
        }
        default { Write-Output "prune: skipping unknown $e" }
      }
    }
  '';

  nix-env = "${pkgs.nix}\\bin\\nix-env.exe";

  # @out@ is this output, filled in below: the script cannot name the output it is part of
  activate = pkgs.writeText "wfvm-activate.sh" (
    ''
      set -eu
      DRY_RUN=
      FROM=
      while [ $# -gt 0 ]; do
        case "$1" in
          --dry-run) DRY_RUN=1 ;;
          --from) FROM=$2; shift ;;
          *) echo "wfvm-activate: unknown argument $1" >&2; exit 2 ;;
        esac
        shift
      done
      OUT='@out@'
      PROFILE='${profile}'
      OLD="''${FROM:-$PROFILE}/share/wfvm/manifest"
      WFVM_DIR=''${WFVM_DIR:-${dir}}
      mkdir -p "$WFVM_DIR"
      win-put() { echo "win-put $1 -> $2"; cp -r "$1" "$WFVM_DIR/$2"; }
      win-get() { echo "win-get $1"; cp -r "$WFVM_DIR/$1" .; }
      # via a .cmd file: cmd's own command line quoting would mangle the command
      win-exec() {
        (cd "$WFVM_DIR" && printf '@echo off\r\n%s\r\nexit /b %%errorlevel%%\r\n' "$1" > .wfvm-exec.cmd && cmd.exe /c .wfvm-exec.cmd)
      }
      win-wait() { :; }
      win-exec "powershell -NoProfile -ExecutionPolicy Bypass -File \"${prune}\" -Old \"$OLD\" -New \"$OUT/share/wfvm/manifest\" -NixEnv \"${nix-env}\"''${DRY_RUN:+ -DryRun}"
      if [ -n "$DRY_RUN" ]; then
        echo "dry run: would make $OUT the newest generation of $PROFILE, then apply:"
    ''
    + lib.concatMapStringsSep "" (l: ''
      echo '  ${l.name}'
    '') layers
    + ''
        exit 0
      fi
      win-exec "\"${nix-env}\" -p \"$PROFILE\" --set \"$OUT\""
    ''
    + lib.concatMapStringsSep "\n" (s: ''
      echo "Applying layer $(basename '${s}')..."
      (cd "$(mktemp -d)" && . '${s}')
    '') layerScripts
  );
in
pkgs.runCommand "wfvm-in-situ" { } ''
  mkdir -p $out/bin $out/share/wfvm
  cp "${manifest}" $out/share/wfvm/manifest
  sed "s|@out@|$out|" "${activate}" > $out/share/wfvm/activate.sh
  printf '@"%s" "%s" %%*\r\n' "${pkgs.runtimeShell}" "$out/share/wfvm/activate.sh" > $out/bin/wfvm-activate.cmd
''
