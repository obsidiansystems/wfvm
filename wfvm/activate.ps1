# WFVM's activation (system.nix): converges this machine to the description beside this script
# (config.psd1), removing what the previous generation's description had and this one's does
# not, of what WFVM manages. Windows PowerShell 5.1, which every Windows has.
param([switch]$DryRun, [string]$From)
$ErrorActionPreference = "Stop"

$Out = (Get-Content -Raw -LiteralPath "$PSScriptRoot\out").Trim()
$WfvmProfile = "$env:ProgramData\nix\var\nix\profiles\wfvm"
# A PowerShell data file, not JSON: store paths of content-addressed derivations are put into
# it at build time, unescaped, and only single-quoted strings take backslashes as they are
$New = Import-PowerShellDataFile -LiteralPath "$PSScriptRoot\config.psd1"
$OldFile = if ($From) { "$From\share\wfvm\config.psd1" } else { "$WfvmProfile\share\wfvm\config.psd1" }
$Old = $null
if (Test-Path -LiteralPath $OldFile) {
  $Old = Import-PowerShellDataFile -LiteralPath $OldFile
} else {
  Write-Output "no previous generation ($OldFile): nothing will be removed"
}
if ($DryRun) { Write-Output "dry run: nothing is changed" }

# What WFVM itself put on PATHs, by PATH ("machine", "user:<name>"): only these are ever taken
# off, and only once no longer declared. An entry that was there before WFVM wanted it (Windows'
# own, or one put there by hand or by the older layers) is never recorded, so never taken off
$StateFile = "$env:ProgramData\wfvm\path-added.json"
$State = @{}
if (Test-Path -LiteralPath $StateFile) {
  (Get-Content -Raw -LiteralPath $StateFile | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $State[$_.Name] = @($_.Value) }
}
function SaveState {
  New-Item -ItemType Directory -Force -Path (Split-Path $StateFile) | Out-Null
  [IO.File]::WriteAllText($StateFile, ($State | ConvertTo-Json -Depth 3))
}

# Every change goes through here, so a dry run only says what it would do
function Act($ActWhat, [scriptblock]$ActDo) {
  if ($DryRun) { Write-Output "would $ActWhat" } else { Write-Output $ActWhat; & $ActDo }
}
function Check($what) { if ($LASTEXITCODE) { throw "$what exited with $LASTEXITCODE" } }
# a description's tables are hashtables: their keys in a stable order
function Names($o) { if ($null -eq $o) { @() } else { @($o.Keys | Sort-Object) } }
function Field($o, $name) { if ($null -eq $o) { $null } else { $o[$name] } }

# A directory as Windows would compare it: variables expanded (a user's own as theirs), full,
# no trailing backslash. -eq and -contains ignore case, as Windows does
function Norm($d, $UserHome) {
  if ($UserHome) { $d = $d -ireplace '%USERPROFILE%', $UserHome -ireplace '%LOCALAPPDATA%', "$UserHome\AppData\Local" }
  $d = [Environment]::ExpandEnvironmentVariables($d)
  try { $d = [IO.Path]::GetFullPath($d) } catch { }
  $d.TrimEnd('\')
}

# The PATH in the Environment key `$key`: `$want` leading it, and what the previous generation
# declared (`$was`) and no longer wants taken off, if WFVM put it there (`$State[$stateKey]`);
# everything else kept in its order
function ConvergePath($key, $stateKey, $label, $want, $was, $UserHome) {
  $cur = ""
  if (Test-Path -LiteralPath $key) { $cur = (Get-Item -LiteralPath $key).GetValue('Path', '', 'DoNotExpandEnvironmentNames') }
  $path = @($cur -split ';' | Where-Object { $_ })
  $ours = @($State[$stateKey] | Where-Object { $_ } | ForEach-Object { Norm $_ $UserHome })
  $wantN = @($want | ForEach-Object { Norm $_ $UserHome })
  $drop = @($was | ForEach-Object { Norm $_ $UserHome } | Where-Object { $wantN -notcontains $_ -and $ours -contains $_ })
  $haveN = @($path | ForEach-Object { Norm $_ $UserHome })
  $add = @()
  foreach ($w in $want) {
    $n = Norm $w $UserHome
    if ($haveN -notcontains $n -and @($add | ForEach-Object { Norm $_ $UserHome }) -notcontains $n) {
      if ($UserHome) { $w = $w -ireplace '%USERPROFILE%', $UserHome -ireplace '%LOCALAPPDATA%', "$UserHome\AppData\Local" }
      $add += $w
    }
  }
  foreach ($w in @($was | Where-Object { $wantN -notcontains (Norm $_ $UserHome) -and $ours -notcontains (Norm $_ $UserHome) })) {
    if ($haveN -contains (Norm $w $UserHome)) { Write-Output "note: $w no longer declared but not put on the $label PATH by WFVM: left on it" }
  }
  $gone = @($path | Where-Object { $drop -contains (Norm $_ $UserHome) })
  $kept = @($path | Where-Object { $drop -notcontains (Norm $_ $UserHome) })
  if ($add.Count -eq 0 -and $gone.Count -eq 0) { return }
  $value = (@($add) + $kept) -join ';'
  $recorded = @(@($State[$stateKey] | Where-Object { $_ -and $drop -notcontains (Norm $_ $UserHome) }) + $add)
  $change = @(@($add | ForEach-Object { "put $_ on" }) + @($gone | ForEach-Object { "take $_ off" })) -join ", "
  Act "change the $label PATH: $change" {
    if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key | Out-Null }
    New-ItemProperty -LiteralPath $key -Name Path -PropertyType ExpandString -Value $value -Force | Out-Null
    $State[$stateKey] = $recorded
    SaveState
  }
}

# A link's target, followed through the generation link to the store
function LinkTarget($p) {
  for ($i = 0; $i -lt 4; $i++) {
    $it = Get-Item -LiteralPath $p -ErrorAction SilentlyContinue
    if (-not $it -or -not $it.LinkType) { break }
    $t = @($it.Target)[0]
    if (-not [IO.Path]::IsPathRooted($t)) { $t = Join-Path (Split-Path $p) $t }
    $p = $t
  }
  $p.Replace('/', '\').TrimEnd('\')
}

# The Nix profile `$p` at `$target`, as a new generation, unless it is there already
function SetProfile($p, $target) {
  if ((LinkTarget $p) -eq $target.Replace('/', '\').TrimEnd('\')) { return }
  Act "set profile $p to $target" {
    $dir = Split-Path $p
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    & $New.nixEnv -p $p --set $target
    Check "nix-env -p $p --set"
  }
}

# The registry values `$want` (`{ <key> = { <value> = ... } }`), each key under `$root`, shown
# under `$shown`; one the previous generation declared (`$was`) and this one does not is left
function ConvergeRegistry($root, $shown, $want, $was) {
  foreach ($key in Names $want) {
    $values = $want.$key
    $path = "$root$key"
    foreach ($v in Names $values) {
      $w = $values.$v
      $type = if ($w -is [array]) { "MultiString" } elseif ($w -is [string]) { "String" } else { "DWord" }
      $cur = (Get-ItemProperty -LiteralPath $path -Name $v -ErrorAction SilentlyContinue).$v
      if ($null -ne $cur -and "$cur" -ceq "$w") { continue }
      Act "set $shown$key $v to $w" {
        if (-not (Test-Path -LiteralPath $path)) { New-Item -Path $path -Force | Out-Null }
        New-ItemProperty -LiteralPath $path -Name $v -PropertyType $type -Value $w -Force | Out-Null
      }
    }
  }
  foreach ($key in Names $was) {
    foreach ($v in Names $was.$key) {
      if ((Names (Field $want $key)) -notcontains $v) { Write-Output "note: $shown$key $v no longer declared, left as it is" }
    }
  }
}

# Runs `$body` with the root of user `$name`'s hive and their home, loading their hive if
# they are not logged on; nothing if Windows has not made their profile yet (first logon)
function WithUser($name, [scriptblock]$body) {
  try {
    $sid = (New-Object Security.Principal.NTAccount($name)).Translate([Security.Principal.SecurityIdentifier]).Value
  } catch {
    Write-Output "user ${name}: no account (yet), so nothing of theirs"
    return
  }
  $UserHome = (Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid" -ErrorAction SilentlyContinue).ProfileImagePath
  if (-not $UserHome -or -not (Test-Path -LiteralPath "$UserHome\NTUSER.DAT")) {
    Write-Output "user ${name}: no profile until their first logon, so nothing of theirs yet"
    return
  }
  if (Test-Path -LiteralPath "Registry::HKEY_USERS\$sid") {
    & $body "Registry::HKEY_USERS\$sid" $UserHome
  } else {
    reg.exe load "HKU\wfvm-$name" "$UserHome\NTUSER.DAT" | Out-Null
    Check "reg load of ${name}'s hive"
    try {
      & $body "Registry::HKEY_USERS\wfvm-$name" $UserHome
    } finally {
      [gc]::Collect()
      [gc]::WaitForPendingFinalizers()
      reg.exe unload "HKU\wfvm-$name" | Out-Null
    }
  }
}

# --- 1. what the new description no longer has, of the services and firewall rules ---------------
# first, so a renamed one never finds the old one holding what it wants (a port)

foreach ($name in Names $Old.services) {
  if ((Names $New.services) -contains $name) { continue }
  $svc = "wfvm-$name"
  if (-not (Get-Service $svc -ErrorAction SilentlyContinue)) { continue }
  Act "remove service $svc" {
    Stop-Service $svc -Force -ErrorAction SilentlyContinue
    sc.exe delete $svc | Out-Null
    Check "sc.exe delete $svc"
  }
}
foreach ($name in Names $Old.firewall) {
  if ((Names $New.firewall) -contains $name) { continue }
  if (-not (Get-NetFirewallRule -Name "wfvm-$name" -ErrorAction SilentlyContinue)) { continue }
  Act "remove firewall rule wfvm-$name" { Remove-NetFirewallRule -Name "wfvm-$name" }
}

# --- 2. the new generation --------------------------------------------------------------------------
# before converging, so that if converging fails, the profile already records what it may have made

SetProfile $WfvmProfile $Out

# --- 3. everything declared ---------------------------------------------------------------------------

# Nix's configuration for the whole machine, read by every user and by services as SYSTEM
if ($null -ne $New.nixConf) {
  $conf = "$env:ProgramData\nix\conf\nix.conf"
  $cur = if (Test-Path -LiteralPath $conf) { [IO.File]::ReadAllText($conf) } else { $null }
  if ($cur -cne $New.nixConf) {
    Act "write $conf" {
      New-Item -ItemType Directory -Force -Path (Split-Path $conf) | Out-Null
      [IO.File]::WriteAllText($conf, $New.nixConf)
    }
  }
}

ConvergeRegistry "" "" $New.registry (Field $Old 'registry')

# Files, by path (environment variables expanded), with exactly the declared text. One no longer
# declared is removed only if it still holds what the old generation wrote; otherwise someone has
# changed it since, and it is left alone
function Expand($p) { [Environment]::ExpandEnvironmentVariables($p) }
function Read-Text($p) { if (Test-Path -LiteralPath $p -PathType Leaf) { [IO.File]::ReadAllText($p) } else { $null } }
foreach ($path in Names $New.files) {
  $p = Expand $path
  $want = $New.files.$path
  if ((Read-Text $p) -ceq $want) { continue }
  Act "write $p" {
    New-Item -ItemType Directory -Force -Path (Split-Path $p) | Out-Null
    [IO.File]::WriteAllText($p, $want)
  }
}
foreach ($path in Names $Old.files) {
  if ((Names $New.files) -contains $path) { continue }
  $p = Expand $path
  $cur = Read-Text $p
  if ($null -eq $cur) { continue }
  if ($cur -ceq $Old.files.$path) {
    Act "remove $p" { Remove-Item -LiteralPath $p -Force }
  } else {
    Write-Output "note: $p no longer declared, but changed since WFVM wrote it: left as it is"
  }
}

if ($null -ne $New.defenderRealtime) {
  $disable = -not $New.defenderRealtime
  if ((Get-MpPreference).DisableRealtimeMonitoring -ne $disable) {
    Act "turn Defender's real-time protection $(if ($disable) { 'off' } else { 'on' })" {
      Set-MpPreference -DisableRealtimeMonitoring $disable
    }
  }
} elseif ($Old -and $null -ne $Old.defenderRealtime) {
  Write-Output "note: Defender's real-time protection no longer declared, left as it is"
}

# Driver packages, added to the driver store and installed on the devices they match, once per
# store path: one the previous generation had is not added again. pnputil exits 0 for a
# package only staged, no device here matching it (Server 2025), as for one installed; 3010
# (ERROR_SUCCESS_REBOOT_REQUIRED) when a reboot finishes the job, and 259 (ERROR_NO_MORE_ITEMS)
# where a Windows says no device took it: none is a failure, as no machine is expected to have
# every device. One no longer declared is left in the driver store
$oldDrivers = @(Field $Old 'drivers' | Where-Object { $_ })
foreach ($d in @($New.drivers | Where-Object { $_ })) {
  if ($oldDrivers -contains $d) { continue }
  $dir = $d.Replace('/', '\')
  Act "add driver package $dir" {
    pnputil.exe /add-driver "$dir\*.inf" /subdirs /install
    switch ($LASTEXITCODE) {
      0 { }
      3010 { Write-Output "note: driver package $dir needs a reboot to finish installing" }
      259 { Write-Output "note: driver package $dir staged, no device here installed it" }
      default { Check "pnputil /add-driver $dir" }
    }
  }
}
foreach ($d in $oldDrivers) {
  if (@($New.drivers) -notcontains $d) { Write-Output "note: driver package $d no longer declared, left in the driver store" }
}

# accounts: created and kept administrators; never removed nor demoted
foreach ($name in Names $New.users) {
  if (-not (Get-LocalUser -Name $name -ErrorAction SilentlyContinue)) {
    Act "create account $name" { New-LocalUser -Name $name -NoPassword -AccountNeverExpires | Out-Null }
  }
  if ($New.users.$name.admin -and -not (Get-LocalGroupMember -Group Administrators | Where-Object { $_.Name -like "*\$name" })) {
    Act "add $name to Administrators" { Add-LocalGroupMember -Group Administrators -Member $name }
  }
}
foreach ($name in Names $Old.users) {
  if ((Names $New.users) -notcontains $name) { Write-Output "note: user $name no longer declared: account and profile kept" }
}

# administrators_authorized_keys: OpenSSH reads it only when SYSTEM and Administrators alone may
# write it. Replaced in one rename, as a wrong one locks everyone out
if ($null -ne $New.adminKeys) {
  $dest = "$env:ProgramData\ssh\administrators_authorized_keys"
  $text = (@($New.adminKeys) -join "`r`n") + "`r`n"
  $cur = if (Test-Path -LiteralPath $dest) { [IO.File]::ReadAllText($dest) } else { $null }
  if ($cur -cne $text) {
    Act "write $dest ($(@($New.adminKeys).Count) keys)" {
      $tmp = "$dest.wfvm-new"
      [IO.File]::WriteAllText($tmp, $text)
      $acl = New-Object System.Security.AccessControl.FileSecurity
      $acl.SetAccessRuleProtection($true, $false)
      foreach ($who in "NT AUTHORITY\SYSTEM", "BUILTIN\Administrators") {
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($who, "FullControl", "Allow")))
      }
      Set-Acl -Path $tmp -AclObject $acl
      Move-Item -Force $tmp $dest
    }
  }
}

SetProfile $New.systemProfile.path $New.systemProfile.env
ConvergePath "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment" "machine" "machine" @($New.machinePath) @(Field $Old 'machinePath') $null

# users' profiles, PATHs and registry values; a user no longer declared has what WFVM put on their
# PATH taken off
$userNames = @(Names $New.users) + @(Names $Old.users | Where-Object { (Names $New.users) -notcontains $_ })
foreach ($name in $userNames) {
  $u = Field $New.users $name
  $was = Field (Field $Old.users $name) 'path'
  $wasRegistry = Field (Field $Old.users $name) 'registry'
  WithUser $name {
    param($hive, $UserHome)
    if ($u -and $u.profile) { SetProfile "$UserHome\AppData\Local\nix\state\profile" $u.profile }
    $want = if ($u) { @($u.path) } else { @() }
    ConvergePath "$hive\Environment" "user:$name" "${name}'s" $want @($was) $UserHome
    ConvergeRegistry "$hive\" "${name}'s HKCU:\" (Field $u 'registry') $wasRegistry
  }
}

# Windows' own services a WFVM one replaces: stopped and disabled before WFVM's start
foreach ($name in @($New.disabledServices)) {
  $s = Get-Service $name -ErrorAction SilentlyContinue
  if ($s -and ($s.StartType -ne 'Disabled' -or $s.Status -ne 'Stopped')) {
    Act "stop and disable service $name" {
      Stop-Service $name -Force -ErrorAction SilentlyContinue
      Set-Service $name -StartupType Disabled
    }
  }
}
foreach ($name in @(Field $Old 'disabledServices')) {
  if ($name -and @($New.disabledServices) -notcontains $name) {
    Write-Output "note: $name no longer in disabledServices, left disabled: Set-Service $name -StartupType Automatic; Start-Service $name"
  }
}

# A repkgs program with runtime dependencies on PATH is a launcher (`.<name>.launch` beside it)
# that starts the real one as a child; others are the program itself. The real program, and the
# PATH its launcher would give it ($null without a launcher), for what must name the real one: a
# service (a child cannot talk to the Service Control Manager) or a firewall rule
function Resolve-Launcher($program) {
  $launch = Join-Path (Split-Path $program) ("." + (Split-Path -Leaf $program) + ".launch")
  if (-not (Test-Path -LiteralPath $launch)) { return @($program, $null) }
  $spec = Get-Content -Raw -LiteralPath $launch | ConvertFrom-Json
  $root = Split-Path (Split-Path $program)
  $store = Split-Path $root
  $sub = { param($x) $x.Replace('{root}', $root).Replace('{store}', $store).Replace('/', '\') }
  $dirs = @($spec.env.PATH.prepend | ForEach-Object { & $sub $_ })
  @((& $sub $spec.program), (($dirs -join ';') + ';' + [Environment]::GetEnvironmentVariable('Path', 'Machine')))
}

foreach ($name in Names $New.firewall) {
  $r = $New.firewall.$name
  $desc = "WFVM: TCP $($r.port) for $($r.program)"
  $have = Get-NetFirewallRule -Name "wfvm-$name" -ErrorAction SilentlyContinue
  if ($have -and $have.Description -eq $desc) { continue }
  Act "(re)create firewall rule wfvm-$name, $desc" {
    Remove-NetFirewallRule -Name "wfvm-$name" -ErrorAction SilentlyContinue
    $prog = @{}
    if ($r.program) { $prog.Program = (Resolve-Launcher $r.program.Replace('/', '\'))[0] }
    New-NetFirewallRule -Name "wfvm-$name" -DisplayName "WFVM $name" -Description $desc -Direction Inbound -Action Allow -Protocol TCP -LocalPort $r.port @prog | Out-Null
  }
}

# The Nix daemon's socket: those allowed get write on files in its directory (inherit-only), which
# the socket the daemon makes inherits, and an existing socket lacking it has its ACL reset to what
# it inherits, so the daemon is never restarted for this (that would kill running builds). Those
# no longer allowed lose the grant. `*` is Authenticated Users; others are account or group names
function Sid($who) {
  if ($who -eq '*') { return 'S-1-5-11' }
  (New-Object Security.Principal.NTAccount $who).Translate([Security.Principal.SecurityIdentifier]).Value
}
function HasWrite($path, $sid, [switch]$Inheritable) {
  @((Get-Acl -LiteralPath $path).Access | Where-Object {
    $_.AccessControlType -eq 'Allow' -and
    ($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::WriteData) -and
    $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq $sid -and
    (-not $Inheritable -or (-not $_.IsInherited -and
      ($_.InheritanceFlags -band [Security.AccessControl.InheritanceFlags]::ObjectInherit)))
  }).Count -gt 0
}
$sock = Field $New 'daemonSocket'
$oldSock = Field $Old 'daemonSocket'
if ($sock) {
  $dir = [IO.Path]::GetFullPath($sock.dir)
  $sockFile = "$dir\socket"
  $haveDir = Test-Path -LiteralPath $dir
  if (-not $haveDir) { Act "create $dir" { New-Item -ItemType Directory -Force -Path $dir | Out-Null } }
  $sids = @($sock.allowed | ForEach-Object { Sid $_ })
  foreach ($who in @($sock.allowed)) {
    $sid = Sid $who
    if ($haveDir -and (HasWrite $dir $sid -Inheritable)) { continue }
    Act "grant $who write on the Nix daemon's socket (files in $dir)" {
      icacls $dir /grant "*${sid}:(OI)(IO)(W)" | Out-Null
      Check "icacls $dir"
    }
  }
  $dropped = @(@(Field $oldSock 'allowed') | Where-Object { $_ -and $sids -notcontains (Sid $_) })
  foreach ($who in $dropped) {
    if (-not ($haveDir -and (HasWrite $dir (Sid $who) -Inheritable))) { continue }
    Act "take $who's write on the Nix daemon's socket away (files in $dir)" {
      icacls $dir /remove:g "*$(Sid $who)" | Out-Null
      Check "icacls $dir"
    }
  }
  # a socket made before the grants (or after one now dropped) does not have the directory's
  if (Test-Path -LiteralPath $sockFile) {
    $stale = @($sids | Where-Object { -not (HasWrite $sockFile $_) }) +
      @($dropped | Where-Object { HasWrite $sockFile (Sid $_) })
    if ($stale) {
      Act "reset $sockFile's ACL to what it inherits (the daemon is not restarted)" {
        icacls $sockFile /reset | Out-Null
        Check "icacls $sockFile"
      }
    }
  }
}

# User rights (`SeCreateSymbolicLinkPrivilege` ...): those declared are added to whoever holds the
# right, and those the previous generation declared and this one does not are taken off it, never
# Administrators. Through secedit, which every Windows has: the current assignment is exported,
# and each right that changes is configured back whole
function RightHolders($right) {
  $cfg = [IO.Path]::GetTempFileName()
  secedit /export /cfg $cfg /areas USER_RIGHTS /quiet | Out-Null
  Check "secedit /export"
  $line = @(Get-Content -LiteralPath $cfg | Where-Object { $_ -match "^$right\s*=" })
  Remove-Item -LiteralPath $cfg
  if (-not $line) { return @() }
  # holders are `*<sid>`, or a name where secedit found no SID
  @(($line[0] -split '=', 2)[1].Split(',') | ForEach-Object { $_.Trim().TrimStart('*') } | Where-Object { $_ })
}
function SetRightHolders($right, $sids) {
  $cfg = [IO.Path]::GetTempFileName()
  $db = [IO.Path]::ChangeExtension([IO.Path]::GetTempFileName(), 'sdb')
  Set-Content -LiteralPath $cfg -Encoding Unicode -Value @(
    '[Unicode]', 'Unicode=yes', '[Version]', 'signature="$CHICAGO$"', 'Revision=1',
    '[Privilege Rights]', "$right = $(($sids | ForEach-Object { "*$_" }) -join ',')")
  secedit /configure /db $db /cfg $cfg /areas USER_RIGHTS /quiet | Out-Null
  Check "secedit /configure ($right)"
  Remove-Item -LiteralPath $cfg, $db -ErrorAction SilentlyContinue
}
$rights = Field $New 'userRights'
$oldRights = Field $Old 'userRights'
foreach ($right in @(@(Names $rights) + @(Names $oldRights) | Sort-Object -Unique)) {
  $want = @(@(Field $rights $right) | Where-Object { $_ })
  $wantSids = @($want | ForEach-Object { Sid $_ })
  $holders = [Collections.ArrayList]@(RightHolders $right)
  $changes = @()
  foreach ($who in $want) {
    $sid = Sid $who
    if ($holders -contains $sid) { continue }
    [void]$holders.Add($sid); $changes += "grant $who $right"
  }
  foreach ($who in @(@(Field $oldRights $right) | Where-Object { $_ })) {
    $sid = Sid $who
    if ($sid -eq 'S-1-5-32-544' -or $wantSids -contains $sid -or $holders -notcontains $sid) { continue }
    $holders.Remove($sid); $changes += "take $right from $who"
  }
  if (-not $changes) { continue }
  Act "$($changes -join '; ') (at their next logon)" { SetRightHolders $right @($holders) }
}

# Services, restarted only when what they run changes. For a launcher the real program is
# registered, with the launcher's PATH, ahead of the machine's, in the service's environment
foreach ($name in Names $New.services) {
  $s = $New.services.$name
  $svc = "wfvm-$name"
  $program, $launchPath = Resolve-Launcher $s.program
  $binPath = (@($program) + @($s.args) | ForEach-Object { '"' + $_ + '"' }) -join ' '
  $vars = @(Names $s.environment | ForEach-Object { "$_=" + [Environment]::ExpandEnvironmentVariables($s.environment.$_) })
  if ($launchPath) { $vars = @("PATH=$launchPath") + $vars }
  $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$svc"
  $have = Get-Service $svc -ErrorAction SilentlyContinue
  if ($have) {
    $p = Get-ItemProperty -LiteralPath $key
    $curVars = if ($p.Environment) { @($p.Environment) } else { @() }
    if ($p.ImagePath -eq $binPath -and ($curVars -join "`n") -ceq ($vars -join "`n") -and $have.StartType -eq 'Automatic') {
      if ($have.Status -ne 'Running') { Act "start service $svc" { Start-Service $svc } }
      continue
    }
  }
  Act "$(if ($have) { 'update and restart' } else { 'create and start' }) service $svc" {
    if ($have) {
      Stop-Service $svc -Force -ErrorAction SilentlyContinue
      Set-ItemProperty -LiteralPath $key -Name ImagePath -Value $binPath
      Set-Service $svc -StartupType Automatic
    } else {
      New-Service -Name $svc -BinaryPathName $binPath -StartupType Automatic | Out-Null
    }
    sc.exe failure $svc reset= 86400 actions= restart/5000/restart/5000/restart/5000 | Out-Null
    Check "sc.exe failure $svc"
    if ($vars) {
      New-ItemProperty -LiteralPath $key -Name Environment -PropertyType MultiString -Value $vars -Force | Out-Null
    } else {
      Remove-ItemProperty -LiteralPath $key -Name Environment -ErrorAction SilentlyContinue
    }
    Start-Service $svc
  }
}

# --- 4. impure settings: unpinned, converged by a vendor's installer ----------------------------------
# last, as the slowest and least predictable. Each only checks whether the machine has what is
# declared, and runs the vendor's installer if not; what that installs is the vendor's say

# Office by Click-to-Run: installed when ClickToRun's ProductReleaseIds lack a declared product,
# by the Office Deployment Tool, which downloads it from Microsoft. Run from a copy in a temporary
# directory, as it writes beside itself. An installed Office is never changed to match the
# description (channel, languages, excluded apps), nor removed once no longer declared
if ($New.office) {
  Write-Output "note: impure.office is not pinned: Click-to-Run installs whatever Microsoft serves, and Office may update itself"
  $c2r = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction SilentlyContinue
  $have = @(if ($c2r -and $c2r.ProductReleaseIds) { $c2r.ProductReleaseIds -split ',' })
  $missing = @($New.office.products | Where-Object { $have -notcontains $_ })
  if ($missing) {
    Act "install Office $($missing -join ', ') by Click-to-Run, downloading from Microsoft (unpinned)" {
      $tmp = Join-Path $env:TEMP "wfvm-office-$PID"
      New-Item -ItemType Directory -Force -Path $tmp | Out-Null
      Copy-Item -LiteralPath $New.office.setup.Replace('/', '\') -Destination "$tmp\setup.exe"
      Copy-Item -LiteralPath $New.office.config.Replace('/', '\') -Destination "$tmp\configuration.xml"
      $p = Start-Process -FilePath "$tmp\setup.exe" -ArgumentList '/configure', "`"$tmp\configuration.xml`"" -WorkingDirectory $tmp -Wait -PassThru
      Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
      if ($p.ExitCode) { throw "Office Deployment Tool exited with $($p.ExitCode)" }
    }
  } else {
    Write-Output "Office $(@($New.office.products) -join ', ') already installed (Click-to-Run, version $($c2r.VersionToReport)): left as it is"
  }
} elseif ($Old -and $Old.office) {
  Write-Output "note: impure.office no longer declared, Office left installed"
}

Write-Output "$(if ($DryRun) { 'dry run done' } else { 'activated' }): $Out"
