# Builds the widget, puts it in %USERPROFILE%\pi5-widget and starts it at every sign in.   install.ps1 user@address
# Undo   Stop-Process -Name PiWidget; Unregister-ScheduledTask 'Pi 5 widget'; then delete %USERPROFILE%\pi5-widget
param([string]$Pi)
$ErrorActionPreference = 'Stop'
$to = Join-Path $env:USERPROFILE 'pi5-widget'
if (Get-Process PiWidget -ErrorAction SilentlyContinue) { Stop-Process -Name PiWidget; Start-Sleep 1 }
dotnet publish $PSScriptRoot -c Release --no-self-contained -nologo -v q -o $to
if ($LASTEXITCODE) { throw 'The build failed' }
if ($Pi) { Set-Content (Join-Path $to 'pi-ssh') $Pi }
if (-not (Test-Path (Join-Path $to 'pi-ssh'))) { throw 'Say where the Pi is:  install.ps1 user@address' }
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$start = New-ScheduledTaskTrigger -AtLogOn -User $me; $start.Delay = 'PT15S'
$how = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 0 -Priority 4 -MultipleInstances IgnoreNew   # the default priority 7 also starves the disk
Register-ScheduledTask 'Pi 5 widget' -Force -Action (New-ScheduledTaskAction -Execute (Join-Path $to 'PiWidget.exe') -WorkingDirectory $to) -Trigger $start -Settings $how -Principal (New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive) | Out-Null
Start-ScheduledTask 'Pi 5 widget'
