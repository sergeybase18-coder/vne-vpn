$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/kernel-smoke.ps1"
$setup = Join-Path $PWD 'packaging/windows/out/VNE-Setup-Windows-x64.exe'
$installed = Start-Process $setup -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=install.log' -Wait -PassThru
if ($installed.ExitCode -ne 0) { throw 'Installer did not complete' }
# Installing over a running service must stop it before replacing locked files
# and start a fresh service token with the configured service SID.
$upgraded = Start-Process $setup -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=upgrade.log' -Wait -PassThru
if ($upgraded.ExitCode -ne 0) { Get-Content upgrade.log; throw 'Installer upgrade did not complete' }
$task = Get-ScheduledTask -TaskName 'VNE VPN' -ErrorAction SilentlyContinue
if (-not $task -or $task.Principal.RunLevel -ne 'Highest') { Get-Content upgrade.log; throw 'VNE launch task (no UAC prompt) is missing' }
if ($task.Actions[0].Execute -notlike '*vne_client.exe*') { throw 'VNE launch task points to the wrong program' }
$service = Get-Service VNEVpn
if ($service.Status -ne 'Running') { Get-Content install.log; throw 'VNE service is not running' }
$pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', 'VNE-VPN-v1', [System.IO.Pipes.PipeDirection]::InOut)
$pipe.Connect(5000)
$writer = [System.IO.StreamWriter]::new($pipe, [System.Text.UTF8Encoding]::new($false), 4096, $true)
$writer.WriteLine('{"method":"status","payload":"{}"}')
$writer.Flush()
$reader = [System.IO.StreamReader]::new($pipe)
$reply = $reader.ReadLine() | ConvertFrom-Json
if ($reply.status -ne 'stopped' -or -not $reply.ok) { throw 'Service IPC smoke test failed' }
$pipe.Dispose()
Test-VneKernel
$env:VNE_STARTUP_TRACE = Join-Path $PWD 'vne-startup.log'
$app = Start-Process "$env:ProgramFiles/VNE/vne_client.exe" -PassThru
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class VneWindowTest {
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
}
'@
$visible = $false
for ($i=0; $i -lt 30; $i++) {
  Start-Sleep -Milliseconds 500
  $app.Refresh()
  if ($app.HasExited) { throw 'VNE UI exited before its first frame' }
  if ($app.MainWindowHandle -ne [IntPtr]::Zero -and [VneWindowTest]::IsWindowVisible($app.MainWindowHandle)) { $visible=$true; break }
}
if (-not $visible) { Get-Content vne-startup.log -ErrorAction SilentlyContinue; throw 'VNE Flutter window never displayed its first frame' }
foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
  if (-not (Test-Path "$env:ProgramFiles/VNE/$dll")) { throw "Missing application-local runtime: $dll" }
}
foreach ($module in $app.Modules) {
  if ($module.ModuleName -in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
    if (-not $module.FileName.StartsWith("$env:ProgramFiles\VNE\", [StringComparison]::OrdinalIgnoreCase)) { throw 'VNE loaded the developer-machine MSVC runtime' }
  }
}
Stop-Process -Id $app.Id -Force
if ((Get-Service VNEVpn).Status -ne 'Running') { throw 'Closing VNE UI stopped the VPN service' }
Stop-Service VNEVpn
# A demand-start service is stopped after a reboot. Opening VNE must
# start the already installed service without manual sc.exe commands.
$resumed = Start-Process "$env:ProgramFiles/VNE/vne_client.exe" -PassThru
(Get-Service VNEVpn).WaitForStatus('Running', [TimeSpan]::FromSeconds(15))
$resumed.Refresh()
if ($resumed.HasExited) { throw 'VNE exited while starting its installed service' }
Stop-Process -Id $resumed.Id -Force
Stop-Service VNEVpn
# Uninstall must also release an active persistent policy, before removing
# the service binary that can recover it.
Start-Service VNEVpn
$blocked = Invoke-VneRpc 'start' (Get-VneTestProfile)
if ($blocked.ok -or (Test-PublicTransfer)) { throw 'Uninstall fixture was not guarded' }
$removed = Start-Process "$env:ProgramFiles/VNE/unins000.exe" -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
if ($removed.ExitCode -ne 0) { throw 'VNE uninstall failed' }
if (Get-Service VNEVpn -ErrorAction SilentlyContinue) { throw 'Uninstaller left the VNE service behind' }
if (-not (Test-PublicTransfer)) { throw 'Uninstaller left a persistent traffic block' }
