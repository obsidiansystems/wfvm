{ pkgs }:
let
  wfvm = import ../lib.nix { inherit pkgs; };
in
rec {
  anaconda3 = {
    name = "Anaconda3";
    script =
      let
        Anaconda3 = pkgs.fetchurl {
          name = "Anaconda3.exe";
          url = "https://repo.anaconda.com/archive/Anaconda3-2021.05-Windows-x86_64.exe";
          sha256 = "1lpk7k4gydyk524z1nk4rrninrwi20g2ias2njc9w0a40hwl5nwk";
        };
      in
      ''
        ln -s ${Anaconda3} ./Anaconda3.exe
        win-put Anaconda3.exe .
        echo Running Anaconda installer...
        win-exec 'start /wait "" .\Anaconda3.exe /S /D=%UserProfile%\Anaconda3'
        echo Anaconda installer finished
      '';
  };
  msys2 = {
    name = "MSYS2";
    buildInputs = [ pkgs.expect ];
    script =
      let
        msys2 = pkgs.fetchurl {
          name = "msys2.exe";
          url = "https://github.com/msys2/msys2-installer/releases/download/2020-06-02/msys2-x86_64-20200602.exe";
          sha256 = "1mswlfybvk42vdr4r85dypgkwhrp5ff47gcbxgjqwq86ym44xzd4";
        };
        msys2-auto-install = pkgs.fetchurl {
          url = "https://raw.githubusercontent.com/msys2/msys2-installer/7b4b35f65904d03399d5dfb8fc4e5729b0b4d81f/auto-install.js";
          sha256 = "17fq1xprbs00j8wb4m0w1x4dvb48qb5hwa3zx77snlhw8226d81y";
        };
      in
      ''
        ln -s ${msys2} ./msys2.exe
        ln -s ${msys2-auto-install} ./auto-install.js
        win-put msys2.exe .
        win-put auto-install.js .
        echo Running MSYS2 installer...
        # work around MSYS2 installer bug that prevents it from closing at the end of unattended install
        expect -c 'set timeout 600; spawn win-exec ".\\msys2.exe --script auto-install.js -v InstallPrefix=C:\\msys64"; expect FinishedPageCallback { close }'
        echo MSYS2 installer finished
      '';
  };
  msys2-packages = msys-packages: {
    name = "MSYS2-packages";
    script =
      let
        msys-packages-put = pkgs.lib.strings.concatStringsSep "\n" (
          map (package: "win-put ${package} 'msyspackages' ") msys-packages
        );
      in
      # Windows command line is so shitty it can't even do glob expansion. Why do people use Windows?
      ''
        win-exec 'mkdir msyspackages'
        ${msys-packages-put}
        cat > installmsyspackages.bat << EOF
        set MSYS=c:\msys64
        set ARCH=64
        set PATH=%MSYS%\usr\bin;%MSYS%\mingw%ARCH%\bin;%PATH%
        bash -c "pacman -U --noconfirm C:/Users/wfvm/msyspackages/*"
        EOF
        win-put installmsyspackages.bat .
        win-exec installmsyspackages
      '';
  };
  msvc = {
    # Those instructions are vaguely correct:
    # https://docs.microsoft.com/en-us/visualstudio/install/create-an-offline-installation-of-visual-studio?view=vs-2019
    name = "MSVC";
    script =
      let
        bootstrapper = pkgs.fetchurl {
          name = "RESTRICTDIST-vs_Community.exe";
          url = "https://aka.ms/vs/16/release/vs_community.exe";
          sha256 = "sha256-l4ZKFZTgHf3BmD0eFWyGwsvb4lqB/LiQYizAABOs3gg=";
        };
        # This touchy-feely "community" piece of trash seems deliberately crafted to break Wine, so we use the VM to run it.
        download-vs = wfvm.utils.wfvm-run {
          name = "download-vs";
          image = wfvm.makeWindowsImage { };
          isolateNetwork = false;
          script = ''
            ln -s ${bootstrapper} vs_Community.exe
            ${wfvm.utils.win-put}/bin/win-put vs_Community.exe
            rm vs_Community.exe
            ${wfvm.utils.win-exec}/bin/win-exec "vs_Community.exe --quiet --norestart --layout c:\vslayout --add Microsoft.VisualStudio.Workload.NativeDesktop --includeRecommended --lang en-US"
            ${wfvm.utils.win-get}/bin/win-get /c:/vslayout
          '';
        };
        cache = pkgs.stdenv.mkDerivation {
          name = "RESTRICTDIST-vs";

          outputHashAlgo = "sha256";
          outputHashMode = "recursive";
          outputHash = "sha256-GoOKzln8DXVMx52jWGEjwkOFkpSW+wEffAVmBVugIyk=";

          phases = [ "buildPhase" ];
          buildInputs = [ download-vs ];
          buildPhase = ''
            mkdir $out
            cd $out
            wfvm-run-download-vs
          '';
        };
      in
      ''
        ln -s ${cache}/vslayout vslayout
        win-put vslayout /c:/
        echo "Running Visual Studio installer"
        win-exec "cd \vslayout && start /wait vs_Community.exe --passive --wait && echo %errorlevel%"
      '';
  };
  # You need to run the IDE at least once or else most of the Visual Studio trashware won't actually work.
  # With the /ResetSettings flag, it will actually start without pestering you about opening a Microsoft account.
  msvc-ide-unbreak = {
    name = "MSVC-ide-unbreak";
    script = ''
      win-exec 'cd "C:\Program Files (x86)\Microsoft Visual Studio\2019\Community\Common7\IDE" && devenv /ResetSettings'
      sleep 40
    '';
  };
  # Disable the Windows firewall
  disable-firewall = {
    name = "disable-firewall";
    script = ''
      echo Disabling firewall
      win-exec "netsh advfirewall set allprofiles state off"
    '';
  };
  # Nix's configuration for the whole machine: %ProgramData%\nix\conf\nix.conf, which Nix on
  # Windows reads for every user and for services running as SYSTEM, like the Nix daemon
  # The text goes through the store rather than a heredoc in the script: spliced into this
  # indented string, a multi-line text left the closing EOF indented, so the heredoc never ended
  # and swallowed the rest of the layer, which then did nothing and succeeded
  nix-conf = text: {
    name = "nix-conf";
    script = ''
      cp '${builtins.toFile "nix.conf" text}' nix.conf
      win-put nix.conf .
      win-exec 'if not exist "%ProgramData%\nix\conf" mkdir "%ProgramData%\nix\conf"'
      win-exec 'copy /y nix.conf "%ProgramData%\nix\conf\nix.conf"'
    '';
  };
  # Prepend directories to the user's PATH, those not on it yet, so applying it again changes
  # nothing. A PowerShell script, as cmd's setx would truncate PATH and mix in the machine's.
  # Directories are compared normalized (in situ, busybox hands cmd a USERPROFILE with forward
  # slashes, say), case-insensitively as Windows does
  user-path = dirs: {
    name = "user-path";
    owns.userPath = dirs;
    script = ''
      cat > user-path.ps1 <<'EOF'
      function Norm($d) {
        $d = [Environment]::ExpandEnvironmentVariables($d)
        try { $d = [IO.Path]::GetFullPath($d) } catch { }
        $d.TrimEnd('\')
      }
      $path = @([Environment]::GetEnvironmentVariable('Path', 'User') -split ';' | Where-Object { $_ })
      $have = @($path | ForEach-Object { Norm $_ })
      $add = @($args | ForEach-Object { Norm $_ } | Where-Object { $have -notcontains $_ })
      if ($add) { [Environment]::SetEnvironmentVariable('Path', (($add + $path) -join ';'), 'User') }
      EOF
      win-put user-path.ps1 .
      win-exec 'powershell -NoProfile -ExecutionPolicy Bypass -File user-path.ps1 ${
        pkgs.lib.concatMapStringsSep " " (d: ''"${d}"'') dirs
      }'
    '';
  };
  # Run a command at every boot, as SYSTEM, restarted when it fails: a scheduled task, as plain
  # programs cannot be services. `command` is the body of a .cmd file (env vars may be `set`
  # first), kept in the store so no quoting passes through sh, PowerShell and cmd. Applying it
  # again replaces the task and restarts it
  boot-task =
    { name, command }:
    let
      cmd = pkgs.writeText "${name}.cmd" ("@echo off\r\n" + command + "\r\n");
      ps1 = builtins.toFile "boot-task.ps1" ''
        param($Name, $Cmd)
        $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\cmd.exe" -Argument "/c `"$Cmd`""
        $trigger = New-ScheduledTaskTrigger -AtStartup
        $settings = New-ScheduledTaskSettingsSet -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
          -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -TaskName "wfvm-$Name" -Action $action -Trigger $trigger -Settings $settings `
          -User SYSTEM -RunLevel Highest -Force | Out-Null
        Stop-ScheduledTask -TaskName "wfvm-$Name" -ErrorAction SilentlyContinue
        Start-ScheduledTask -TaskName "wfvm-$Name"
      '';
    in
    {
      name = "boot-task-${name}";
      owns.tasks = [ "wfvm-${name}" ];
      script = ''
        cp '${ps1}' boot-task.ps1
        win-put boot-task.ps1 .
        win-exec 'powershell -NoProfile -ExecutionPolicy Bypass -File boot-task.ps1 "${name}" "${cmd}"'
      '';
    };
  # A Windows service `wfvm-<name>`, as SYSTEM, started at boot and restarted 5 s after it
  # fails. `program` must speak to the Service Control Manager itself (like `nix daemon
  # --service`); `args` follow it, and `environment` is added to the service's own. The command
  # line and environment go through store files, so no quoting passes through sh, PowerShell and
  # sc.exe. Applying it again updates the service and restarts it. A scheduled task of the same
  # name, how `boot-task` ran it before, is removed, and its processes of `program` stopped
  service =
    {
      name,
      program,
      args ? [ ],
      environment ? { },
    }:
    let
      quote = s: ''"${s}"'';
      binPath = pkgs.writeText "${name}-binpath" (pkgs.lib.concatMapStringsSep " " quote ([ program ] ++ args));
      # NAME=value lines; values may use %VAR% from the machine environment, expanded when applied
      envFile = pkgs.writeText "${name}-environment" (
        pkgs.lib.concatStrings (pkgs.lib.mapAttrsToList (k: v: "${k}=${v}\n") environment)
      );
      # A repkgs program with DLLs from other packages is a launcher (`.<name>.launch` beside it)
      # that starts the real one as a child, and a child cannot talk to the Service Control
      # Manager: the real program is registered instead, with the launcher's PATH, ahead of the
      # machine's, in the service's environment
      ps1 = builtins.toFile "service.ps1" ''
        param($Name, $BinPathFile, $EnvFile)
        $svc = "wfvm-$Name"
        $binPath = (Get-Content -Raw $BinPathFile).Trim()
        $launchPath = $null
        $program = ($binPath -split '"')[1]
        $launch = Join-Path (Split-Path $program) ("." + (Split-Path -Leaf $program) + ".launch")
        if (Test-Path -LiteralPath $launch) {
          $spec = Get-Content -Raw -LiteralPath $launch | ConvertFrom-Json
          $root = Split-Path (Split-Path $program)
          $store = Split-Path $root
          $sub = { param($s) $s.Replace('{root}', $root).Replace('{store}', $store).Replace('/', '\') }
          $binPath = $binPath.Replace('"' + $program + '"', '"' + (& $sub $spec.program) + '"')
          $dirs = @($spec.env.PATH.prepend | ForEach-Object { & $sub $_ })
          $launchPath = ($dirs -join ';') + ';' + [Environment]::GetEnvironmentVariable('Path', 'Machine')
        }
        $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$svc"
        if (Get-Service $svc -ErrorAction SilentlyContinue) {
          Stop-Service $svc -Force -ErrorAction SilentlyContinue
          Set-ItemProperty -Path $key -Name ImagePath -Value $binPath
          Set-Service $svc -StartupType Automatic
        } else {
          New-Service -Name $svc -BinaryPathName $binPath -StartupType Automatic | Out-Null
        }
        sc.exe failure $svc reset= 86400 actions= restart/5000/restart/5000/restart/5000 | Out-Null
        if ($LASTEXITCODE) { throw "sc.exe failure for $svc exited with $LASTEXITCODE" }
        $vars = @(Get-Content $EnvFile | Where-Object { $_ } | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_) })
        if ($launchPath) { $vars = @("PATH=$launchPath") + $vars }
        if ($vars) {
          New-ItemProperty -Path $key -Name Environment -PropertyType MultiString -Value $vars -Force | Out-Null
        } else {
          Remove-ItemProperty -Path $key -Name Environment -ErrorAction SilentlyContinue
        }
        if (Get-ScheduledTask -TaskName $svc -ErrorAction SilentlyContinue) {
          Stop-ScheduledTask -TaskName $svc -ErrorAction SilentlyContinue
          Unregister-ScheduledTask -TaskName $svc -Confirm:$false
          $exe = [IO.Path]::GetFileName(($binPath -split '"')[1])
          Get-CimInstance Win32_Process -Filter "Name = '$exe'" | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
        }
        Start-Service $svc
      '';
    in
    {
      name = "service-${name}";
      owns.services = [ "wfvm-${name}" ];
      script = ''
        cp '${ps1}' service.ps1
        win-put service.ps1 .
        win-exec 'powershell -NoProfile -ExecutionPolicy Bypass -File service.ps1 "${name}" "${binPath}" "${envFile}"'
      '';
    };
  # Exactly these packages in the Nix profile `dir\name` (`--remove-all`, then a generation per
  # package; none listed empties it). With repkgs' own nix-env, not whatever Nix is on PATH: a
  # release one cannot replace a profile's symlink on Windows
  profile-packages =
    {
      layer,
      dir,
      name,
      packages,
      # a cmd condition each command runs under, e.g. `if exist "..."`
      when ? "",
    }:
    let
      nix-env = ''"${pkgs.nix}\bin\nix-env.exe" -p "${dir}\${name}"'';
      # one at a time: the first replaces what the profile held, the rest add to it
      install = i: p: "${nix-env} --install" + pkgs.lib.optionalString (i == 0) " --remove-all" + " \"${p}\"";
      # every repkgs package has a top-level exports.json, which collide in a profile: each one
      # installed outranks the next (whose priority is the default, 5), so the first listed wins.
      # nix-env reads a negative priority as a flag, so 0 to 4: five packages at most
      rank = i: p: "${nix-env} --set-flag priority ${toString i} ${(builtins.parseDrvName p.name).name}";
      steps = i: p: "win-exec '${when}${install i p}'\nwin-exec '${when}${rank i p}'\n";
      # nix-env locks the profile beside it, so its directory must exist first
      mkdir = ''
        win-exec '${when}if not exist "${dir}" mkdir "${dir}"'
      '';
      empty = ''
        win-exec '${when}${nix-env} --uninstall "*"'
      '';
      fill = pkgs.lib.concatStrings (
        builtins.genList (i: steps i (builtins.elemAt packages i)) (builtins.length packages)
      );
    in
    assert builtins.length packages <= 5;
    {
      name = layer;
      owns.profiles = [ "${dir}\\${name}" ];
      script = mkdir + (if packages == [ ] then empty else fill);
    };
  # Packages for every user, as NixOS' environment.systemPackages: the shared profile under Nix's
  # state directory, whose bin `machine-path` can put on everyone's PATH
  system-packages =
    packages:
    profile-packages {
      layer = "system-packages";
      dir = ''%ProgramData%\nix\var\nix\profiles'';
      name = "default";
      inherit packages;
    };
  # A user's own packages, as NixOS' users.users.<name>.packages: their profile where Nix puts it
  # with `use-xdg-base-directories`. By user name, not %LOCALAPPDATA%, as layers may be applied
  # by SYSTEM (through SSM, say). Only once Windows has made the user's profile, at their first
  # logon (its NTUSER.DAT): making C:\Users\<user> before that would have Windows put the real
  # profile in C:\Users\<user>.<machine>. Until then nothing happens, and applying again later
  # catches up
  user-packages =
    user: packages:
    profile-packages {
      layer = "user-packages-${user}";
      dir = ''C:\Users\${user}\AppData\Local\nix\state'';
      name = "profile";
      when = ''if exist "C:\Users\${user}\NTUSER.DAT" '';
      inherit packages;
    };
  # Prepend directories to the machine's PATH, as `user-path` does the user's: those not on it
  # yet, so applying it again changes nothing. New logins and services see it, running sessions
  # keep the environment they started with
  machine-path = dirs: {
    name = "machine-path";
    owns.machinePath = dirs;
    script = ''
      cp '${builtins.toFile "machine-path.ps1" ''
        function Norm($d) {
          $d = [Environment]::ExpandEnvironmentVariables($d)
          try { $d = [IO.Path]::GetFullPath($d) } catch { }
          $d.TrimEnd('\')
        }
        $path = @([Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';' | Where-Object { $_ })
        $have = @($path | ForEach-Object { Norm $_ })
        $add = @($args | ForEach-Object { Norm $_ } | Where-Object { $have -notcontains $_ })
        if ($add) { [Environment]::SetEnvironmentVariable('Path', (($add + $path) -join ';'), 'Machine') }
      ''}' machine-path.ps1
      win-put machine-path.ps1 .
      win-exec 'powershell -NoProfile -ExecutionPolicy Bypass -File machine-path.ps1 ${
        pkgs.lib.concatMapStringsSep " " (d: ''"${d}"'') dirs
      }'
    '';
  };
  # The public keys that may log in over ssh as an administrator: Windows OpenSSH reads them for
  # the administrators group from administrators_authorized_keys, and only when SYSTEM and
  # Administrators alone may write it. With password logins off, a wrong file locks everyone
  # out, so an empty list is refused and the file is replaced in one rename
  admin-keys =
    keys:
    assert keys != [ ];
    let
      file = builtins.toFile "administrators_authorized_keys" (builtins.concatStringsSep "\r\n" keys + "\r\n");
      ps1 = builtins.toFile "admin-keys.ps1" ''
        param($Keys)
        $dest = "$env:ProgramData\ssh\administrators_authorized_keys"
        $tmp = "$dest.wfvm-new"
        Copy-Item -Force $Keys $tmp
        $acl = New-Object System.Security.AccessControl.FileSecurity
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($who in "NT AUTHORITY\SYSTEM", "BUILTIN\Administrators") {
          $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($who, "FullControl", "Allow")))
        }
        Set-Acl -Path $tmp -AclObject $acl
        Move-Item -Force $tmp $dest
      '';
    in
    {
      name = "admin-keys";
      script = ''
        cp '${ps1}' admin-keys.ps1
        cp '${file}' administrators_authorized_keys
        win-put admin-keys.ps1 .
        win-put administrators_authorized_keys .
        win-exec 'powershell -NoProfile -ExecutionPolicy Bypass -File admin-keys.ps1 administrators_authorized_keys'
      '';
    };
  # Local accounts: `{ <name> = { admin = true; keys = [ <public key line> ]; }; }`. Each is
  # created if missing (no password: they log in by key) and put in Administrators; the
  # administrators' keys, together, are `admin-keys`. Accounts not listed are left alone, not
  # removed. Only administrators for now: a non-administrator's keys belong in a profile that
  # Windows creates at first logon, which wants sshd_config's help first
  users =
    accounts:
    let
      names = builtins.attrNames accounts;
      admins = builtins.filter (n: accounts.${n}.admin or false) names;
      ensure = builtins.toFile "user.ps1" ''
        param($Name)
        $ErrorActionPreference = "Stop"
        if (-not (Get-LocalUser -Name $Name -ErrorAction SilentlyContinue)) {
          New-LocalUser -Name $Name -NoPassword -AccountNeverExpires | Out-Null
        }
        if (-not (Get-LocalGroupMember -Group Administrators | Where-Object { $_.Name -like "*\$Name" })) {
          Add-LocalGroupMember -Group Administrators -Member $Name
        }
      '';
      account = n: ''
        win-exec 'powershell -NoProfile -ExecutionPolicy Bypass -File user.ps1 "${n}"'
      '';
      keys = admin-keys (builtins.concatMap (n: accounts.${n}.keys or [ ]) admins);
    in
    assert builtins.all (n: accounts.${n}.admin or false) names;
    {
      name = "users";
      script =
        ''
          cp '${ensure}' user.ps1
          win-put user.ps1 .
        ''
        + pkgs.lib.concatStrings (map account names)
        + keys.script;
    };
  # jigd, the compile cache that repkgs' jig (the `cc` of every package) talks to, at the
  # socket jig looks for next to the store, its cache under ProgramData
  jigd = service {
    name = "jigd";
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
  # The Nix daemon, for the machine's store, as SYSTEM: on its default socket under Nix's state
  # directory. Clients use it with `store = daemon`; without that they still open the store
  # directly
  nix-daemon = service {
    name = "nix-daemon";
    program = "${pkgs.nix}\\bin\\nix.exe";
    args = [
      "daemon"
      "--service"
    ];
  };
  # A Windows service stopped and disabled, as for one a config replaces with its own (Windows'
  # `sshd` by the `sshd` layer's): not removed, so `Set-Service <name> -StartupType Automatic;
  # Start-Service <name>` brings it back. Listed before the replacement, so it frees what the
  # replacement takes (a port). Apply it through SSM or a console rather than over a session the
  # service carries
  disable-service = name: {
    name = "disable-service-${name}";
    script = ''
      win-exec 'powershell -NoProfile -Command "if (Get-Service ${name} -ErrorAction SilentlyContinue) { Stop-Service ${name} -ErrorAction SilentlyContinue; Set-Service ${name} -StartupType Disabled }"'
    '';
  };
  # OpenSSH's sshd (Win32-OpenSSH, built by repkgs) as the service `wfvm-sshd`, using the
  # machine's %ProgramData%\ssh (sshd_config, host keys, administrators_authorized_keys) as
  # Windows' own sshd does. On port 22 it needs Windows' sshd out of the way
  # (`disable-service "sshd"` before it); a `port` other than 22 runs it beside Windows' sshd, to
  # try it out
  sshd =
    {
      port ? 22,
    }:
    let
      daemon = service {
        name = "sshd";
        program = "${pkgs.win32-openssh}\\bin\\sshd.exe";
        args = pkgs.lib.optionals (port != 22) [
          "-o"
          "Port=${toString port}"
        ];
      };
      # Windows' own rule lets in its own sshd.exe only, by program: ours gets a rule of its own,
      # for this port and this program (the real one the service runs), replaced on each apply
      firewall = builtins.toFile "sshd-firewall.ps1" ''
        param($Port, $Program)
        $ErrorActionPreference = "Stop"
        Remove-NetFirewallRule -Name wfvm-sshd -ErrorAction SilentlyContinue
        New-NetFirewallRule -Name wfvm-sshd -DisplayName "WFVM sshd" -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -Program $Program.Replace("/", "\") | Out-Null
      '';
      allow = ''
        cp '${firewall}' sshd-firewall.ps1
        win-put sshd-firewall.ps1 .
        win-exec 'powershell -NoProfile -ExecutionPolicy Bypass -File sshd-firewall.ps1 ${toString port} "${pkgs.win32-openssh}\bin\.real\sshd.exe"'
      '';
    in
    {
      name = "sshd";
      owns = daemon.owns // {
        firewallRules = [ "wfvm-sshd" ];
      };
      script = allow + daemon.script;
    };
  # User Account Control's policy, as DWORD values under
  # HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System: e.g.
  # `{ ConsentPromptBehaviorAdmin = 0; }` to elevate administrators without a prompt (sudo's
  # NOPASSWD), `{ LocalAccountTokenFilterPolicy = 0; }` to filter local administrators' tokens at
  # network logons. Each one given is set; those not given are left as they are
  uac =
    values:
    let
      set =
        name: value:
        "win-exec 'reg add \"HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System\" /v ${name} /t REG_DWORD /d ${toString value} /f'\n";
    in
    {
      name = "uac";
      script = pkgs.lib.concatStrings (pkgs.lib.mapAttrsToList set values);
    };
  # Microsoft Defender's real-time protection, on or off as given: it scans every file a build
  # writes and every program a build starts, which slows Nix builds on Windows severalfold, so a
  # build machine may want it off. Set either way, so a config turns it back on by saying so
  # (removing the layer would leave it as it was)
  defender-realtime =
    enable:
    let
      disable = if enable then "$false" else "$true";
    in
    {
      name = "defender-realtime";
      script = ''
        win-exec 'powershell -NoProfile -Command "Set-MpPreference -DisableRealtimeMonitoring ${disable}"'
      '';
    };
  # Disable automatic power management which causes the machine to go
  # into standby after periods without mouse wiggling.
  disable-autosleep = {
    name = "disable-autosleep";
    script = ''
      echo Disabling autosleep
      win-exec "powercfg /x -hibernate-timeout-ac 0"
      win-exec "powercfg /x -hibernate-timeout-dc 0"
      win-exec "powercfg /x -disk-timeout-ac 0"
      win-exec "powercfg /x -disk-timeout-dc 0"
      win-exec "powercfg /x -monitor-timeout-ac 0"
      win-exec "powercfg /x -monitor-timeout-dc 0"
      win-exec "powercfg /x -standby-timeout-ac 0"
      win-exec "powercfg /x -standby-timeout-dc 0"
    '';
  };
  # Turn off automatic locking of idle user sessions
  disable-autolock = {
    name = "disable-autolock";
    script = ''
      echo Disabling autolock
      win-exec "reg add HKEY_LOCAL_MACHINE\Software\Policies\Microsoft\Windows\Personalization /v NoLockScreen /t REG_DWORD /d 1"
    '';
  };
  # Don't let Windows start completely rewriting gigabytes of disk
  # space. Defragmentation increases the size of our qcow layers
  # needlessly.
  disable-scheduled-defrag = {
    name = "disable-scheduled-defrag";
    script = ''
      echo Disabling scheduled defragmentation service
      win-exec 'schtasks /Change /DISABLE /TN "\Microsoft\Windows\Defrag\ScheduledDefrag"'
    '';
  };

  # Verify internet connection through host works.
  # This should only be added to `internetInstallCommands`, which creates a script
  # to be executed outside of the sandbox, like `impureMode=true` does.
  internet-test = {
    name = "internet-test";
    script = ''
      echo Testing internet...
      win-exec 'powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Invoke-WebRequest -UseBasicParsing -TimeoutSec 15 \"http://www.msftconnecttest.com/connecttest.txt\" | Select-Object -ExpandProperty Content"'
    '';
  };

  # Chain together layers that are quick to run so that the VM does
  # not have to be started/shutdown for each.
  collapseLayers = scripts: {
    name = pkgs.lib.concatMapStringsSep "-" ({ name, ... }: name) scripts;
    script = builtins.concatStringsSep "\n" (map ({ script, ... }: script) scripts);
    # what each owns, kind by kind
    owns = builtins.foldl' (
      acc: l: acc // builtins.mapAttrs (k: v: acc.${k} or [ ] ++ v) (l.owns or { })
    ) { } scripts;
    buildInputs = builtins.concatMap (
      {
        buildInputs ? [ ],
        ...
      }:
      buildInputs
    ) scripts;
  };
}
