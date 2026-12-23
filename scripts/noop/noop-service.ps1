# Run `noop run` as an auto-start Windows service "noop" (via nssm), as the current user.
#   noop-service install primary|worker [noop init args...]
#   noop-service start|stop|restart|status|uninstall
param(
    [Parameter(Position = 0)][ValidateSet('install', 'uninstall', 'start', 'stop', 'restart', 'status')][string]$Action = 'status',
    [switch]$Elevated,
    [Parameter(Position = 1, ValueFromRemainingArguments)][string[]]$Rest = @()
)
$ErrorActionPreference = 'Stop'
$Name = 'noop'
$Exe = Join-Path $PSScriptRoot 'noop.exe'
# scoop's "current" junction, so the service survives `scoop update noop`
$CurrentExe = $Exe -replace '\\noop\\[^\\]+\\noop\.exe$', '\noop\current\noop.exe'
$NoopHome = if ($env:NOOP_HOME) { $env:NOOP_HOME } else { Join-Path $env:USERPROFILE '.noop' }

if ($Action -eq 'status') { & sc.exe query $Name; exit $LASTEXITCODE }

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    # same user, elevated: ~/.noop and agent logins stay the user's own
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", $Action, '-Elevated') + ($Rest | ForEach-Object { "`"$_`"" })
    $p = Start-Process powershell -Verb RunAs -Wait -PassThru -ArgumentList $argList
    exit $p.ExitCode
}

function Invoke-Nssm { & nssm @args | Out-Null; if ($LASTEXITCODE) { throw "nssm $($args[0..2] -join ' ') failed ($LASTEXITCODE)" } }
$exists = [bool](Get-Service $Name -ErrorAction SilentlyContinue)

try {
    switch ($Action) {
        'install' {
            $role = $Rest | Select-Object -First 1
            if ($role -notin 'primary', 'worker') { throw 'usage: noop-service install primary|worker [noop init args...]' }
            $initArgs = @($Rest | Select-Object -Skip 1)
            if (Test-Path (Join-Path $NoopHome 'noop.toml')) {
                Write-Host "already initialized ($NoopHome), skipping noop init"
            } else {
                if ($role -eq 'primary') { $initArgs = @('--primary') + $initArgs }
                & $Exe init @initArgs
                if ($LASTEXITCODE) { throw "noop init failed ($LASTEXITCODE)" }
            }
            if ($exists) { & nssm stop $Name | Out-Null; Invoke-Nssm remove $Name confirm }

            $cred = Get-Credential -UserName "$env:USERDOMAIN\$env:USERNAME" -Message 'Windows password for the account the noop service runs as'
            Invoke-Nssm install $Name $CurrentExe run
            Invoke-Nssm set $Name DisplayName "Noop ($role)"
            Invoke-Nssm set $Name Description "noop run - $role"
            Invoke-Nssm set $Name ObjectName $cred.UserName $cred.GetNetworkCredential().Password
            Invoke-Nssm set $Name Start SERVICE_AUTO_START
            Invoke-Nssm set $Name AppDirectory $env:USERPROFILE
            if ($env:NOOP_HOME) { Invoke-Nssm set $Name AppEnvironmentExtra "NOOP_HOME=$env:NOOP_HOME" }
            # Ctrl-C, then wait up to 60 min for running agents (noop finishes tasks before exiting)
            Invoke-Nssm set $Name AppStopMethodConsole 3600000
            New-Item -ItemType Directory -Force $NoopHome | Out-Null
            Invoke-Nssm set $Name AppStdout (Join-Path $NoopHome 'service.log')
            Invoke-Nssm set $Name AppStderr (Join-Path $NoopHome 'service.log')
            Invoke-Nssm set $Name AppRotateFiles 1
            Invoke-Nssm set $Name AppRotateBytes 10485760
            Invoke-Nssm start $Name
            Write-Host "service '$Name' ($role) installed, started, and set to start at boot"
        }
        'uninstall' { if ($exists) { & nssm stop $Name | Out-Null; Invoke-Nssm remove $Name confirm }; Write-Host "service '$Name' removed" }
        'start' { Invoke-Nssm start $Name }
        'stop' { if ($exists) { & nssm stop $Name | Out-Null } }
        'restart' { Invoke-Nssm restart $Name }
    }
    $code = 0
} catch {
    Write-Host $_ -ForegroundColor Red
    $code = 1
}
if ($Elevated -and ($code -or $Action -eq 'install')) { Read-Host 'press Enter to close' }
exit $code
