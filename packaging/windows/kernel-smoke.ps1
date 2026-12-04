function Invoke-VneRpc([string]$Method, [hashtable]$Payload = @{}) {
  $pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', 'VNE-VPN-v1', [System.IO.Pipes.PipeDirection]::InOut)
  try {
    $pipe.Connect(5000)
    $writer = [System.IO.StreamWriter]::new($pipe, [System.Text.UTF8Encoding]::new($false), 4096, $true)
    $writer.WriteLine((@{method=$Method; payload=($Payload | ConvertTo-Json -Depth 20 -Compress)} | ConvertTo-Json -Compress))
    $writer.Flush()
    $reader = [System.IO.StreamReader]::new($pipe)
    $read = $reader.ReadLineAsync()
    if (-not $read.Wait([TimeSpan]::FromSeconds(45))) { throw 'VNE service response timed out' }
    return $read.Result | ConvertFrom-Json
  } finally { $pipe.Dispose() }
}
function Test-PublicTransfer {
  $client = [System.Net.Sockets.TcpClient]::new()
  $tls = $null
  try {
    $connect = $client.ConnectAsync('1.1.1.1', 443)
    if (-not $connect.Wait([TimeSpan]::FromSeconds(3)) -or -not $client.Connected) { return $false }
    $tls = [System.Net.Security.SslStream]::new($client.GetStream(), $false)
    $auth = $tls.AuthenticateAsClientAsync('one.one.one.one')
    if (-not $auth.Wait([TimeSpan]::FromSeconds(3))) { return $false }
    $tls.ReadTimeout = 3000
    $tls.WriteTimeout = 3000
    $request = [System.Text.Encoding]::ASCII.GetBytes("GET /cdn-cgi/trace HTTP/1.1`r`nHost: one.one.one.one`r`nConnection: close`r`n`r`n")
    $tls.Write($request, 0, $request.Length)
    $buffer = [byte[]]::new(4096)
    $response = ''
    while ($response.Length -lt 16384) {
      $count = $tls.Read($buffer, 0, $buffer.Length)
      if ($count -eq 0) { break }
      $response += [System.Text.Encoding]::ASCII.GetString($buffer, 0, $count)
      if ($response.Contains('ip=')) { return $response.Contains('HTTP/1.1 200') }
    }
    return $false
  } catch { return $false } finally { if ($null -ne $tls) { $tls.Dispose() }; $client.Dispose() }
}
function Get-VneTestProfile {
  return @{
    id='ci-dead-node';country='de';protocol='realityVision';fallbacks=@();directDomains=@();directIPs=@()
    outbound=@{
      protocol='vless'
      settings=@{vnext=@(@{address='127.0.0.1';port=1;users=@(@{id='ed6ea550-6fc9-4c48-bf42-df0087598701';encryption='none'})})}
      streamSettings=@{network='tcp';security='tls';tlsSettings=@{serverName='localhost';allowInsecure=$false}}
    }
  }
}
function Test-VneKernel {
  # The endpoint is deliberately closed. These are public test fixture values,
  # never user credentials. Exercise real Wintun/WFP, not a simulated engine.
  if (-not (Test-PublicTransfer)) { throw 'Public TLS data baseline unavailable for kill-switch test' }
  $fixture = Get-VneTestProfile
  try {
    $attempt = Invoke-VneRpc 'start' $fixture
    Write-Host ('Closed endpoint result: ' + ($attempt | ConvertTo-Json -Compress))
    if ($attempt.ok) { throw 'Closed test endpoint unexpectedly connected' }
    $guard = Invoke-VneRpc 'status'
    Write-Host ('Guard status: ' + ($guard | ConvertTo-Json -Compress))
    if (-not $guard.killSwitch -or $guard.status -ne 'failed') { throw 'Failed VPN did not retain the kill switch' }
    if (Test-PublicTransfer) { throw 'Traffic escaped the WFP kill switch' }
    $oldPid = (Get-CimInstance Win32_Service -Filter "Name='VNEVpn'").ProcessId
    Stop-Process -Id $oldPid -Force
    if (Test-PublicTransfer) { throw 'Traffic escaped after the service process died' }
    if ((Get-Service VNEVpn).Status -eq 'Stopped') { Start-Service VNEVpn }
    (Get-Service VNEVpn).WaitForStatus('Running', [TimeSpan]::FromSeconds(15))
    $recovered = Invoke-VneRpc 'status'
    if (-not $recovered.killSwitch -or $recovered.status -ne 'failed') { throw 'Restarted service lost the persistent guard state' }
    if (Test-PublicTransfer) { throw 'Restarting the service opened the persistent guard' }
    # Replacing a stale TUN LUID must atomically replace the old policy.
    $retry = Invoke-VneRpc 'start' $fixture
    $rearmed = Invoke-VneRpc 'status'
    if ($retry.ok -or -not $rearmed.killSwitch -or $rearmed.since -le 0) { throw 'Persistent guard could not be rearmed on a new TUN' }
    if (Test-PublicTransfer) { throw 'Rearming the persistent guard leaked traffic' }
  } finally {
    try { $stopped = Invoke-VneRpc 'stop' }
    catch {
      # Leave the disposable runner online even if service IPC itself failed.
      $cleanup = Start-Process "$env:ProgramFiles/VNE/vne-service.exe" -ArgumentList '-clear-guard' -Wait -PassThru
      if ($cleanup.ExitCode -ne 0) { throw 'Emergency WFP cleanup failed' }
      throw
    }
    if (-not $stopped.ok -or $stopped.killSwitch) { throw 'Explicit VPN stop did not remove the guard' }
  }
  if (-not (Test-PublicTransfer)) { throw 'Explicit VPN stop did not restore ordinary networking' }
  Write-Host 'Wintun, persistent WFP blocking, service crash recovery, rearming and explicit network restoration passed'
}
