param([Parameter(Mandatory)][string]$ClientDirectory,[Parameter(Mandatory)][string]$ServerFixture,[Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$ExpectedClientCommit)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:CROSSDESK_SERVICE_E2E -ne 'isolated-406-v1') { throw 'Disposable hosted CI only' }
$workspace=(Resolve-Path $env:GITHUB_WORKSPACE).Path
$tool=(Resolve-Path '.github/identity-sync/bin/service_process_fixture.exe').Path
$phaseScript=(Resolve-Path '.github/identity-sync/service-system-phase.ps1').Path
$server=(Resolve-Path $ServerFixture).Path
if ($env:GITHUB_RUN_ID -notmatch '^\d+$') { throw 'Unexpected run identity' }
Add-Type 'using System.Runtime.InteropServices; public class Console406 { [DllImport("kernel32.dll")] public static extern uint WTSGetActiveConsoleSessionId(); }'
$session=[Diagnostics.Process]::GetCurrentProcess().SessionId
$active=[Console406]::WTSGetActiveConsoleSessionId()
$report=@{process_session=$session;active_console=$active;passed=$false;client_source_commit=$ExpectedClientCommit;configuration_method='offline snapshot between real service restarts; no GUI settings click'}
$reportPath=Join-Path $workspace 'service-process-result.json'
$state=Join-Path $workspace '.service-406-fixture'
$install=Join-Path $env:ProgramFiles ('CrossDesk406-' + $env:GITHUB_RUN_ID)
$guiCache=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'CrossDesk/cache'
$guiLogs=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'CrossDesk/logs'
$servers406=@(); $roots406=@(); $rules406=@(); $gui406=$null; $prepared406=$false; $service406=$null
function RunSystem406([string]$Phase,[string]$Port='') {
  $name='CrossDesk406Process-' + $env:GITHUB_RUN_ID
  if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) { throw 'Preserve existing task' }
  $exit=Join-Path $state 'task-exit.json'
  if (Test-Path $exit) { Remove-Item -LiteralPath $exit }
  $arguments='-NoProfile -File "'+$phaseScript+'" -Workspace "'+$workspace+'" -RunId "'+$env:GITHUB_RUN_ID+'" -Fixture "'+$tool+'" -Phase "'+$Phase+'" -Port "'+$Port+'"'
  $action=New-ScheduledTaskAction -Execute "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" -Argument $arguments
  $principal=New-ScheduledTaskPrincipal -UserId SYSTEM -LogonType ServiceAccount -RunLevel Highest
  Register-ScheduledTask -TaskName $name -Action $action -Principal $principal | Out-Null
  try {
    Start-ScheduledTask -TaskName $name
    for($i=0;$i -lt 60;$i++){ if(Test-Path $exit){break}; Start-Sleep 1 }
    if (!(Test-Path $exit) -or (Get-Content $exit -Raw|ConvertFrom-Json).ExitCode -ne 0) { throw "SYSTEM $Phase failed" }
  } finally { Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue; Unregister-ScheduledTask -TaskName $name -Confirm:$false }
}
function ReadOnline406 {
  $status=Join-Path $env:ProgramData 'CrossDeskUnattended/status.json'
  for($i=0;$i -lt 90;$i++) {
    if(Test-Path $status){ try { $value=Get-Content $status -Raw|ConvertFrom-Json; $host406=Get-Process -Id $value.process_id -ErrorAction SilentlyContinue; if($value.online -and $value.device_id -match '^\d{9}$' -and $host406 -and $host406.Path -eq (Join-Path $install 'crossdesk.exe')){return $value.device_id} } catch {} }
    Start-Sleep 1
  }
  throw 'Real SYSTEM host did not log in'
}
function VerifyGui406([string]$Port,[string]$Id) {
  $before406=0
  if(Test-Path $guiLogs){$before406=@(Get-ChildItem $guiLogs -File -Filter '*.log*' | Select-String -SimpleMatch 'GUI connected to the persistent host channel').Count}
  $script:gui406=Start-Process -FilePath (Join-Path $install 'crossdesk.exe') -ArgumentList '--child' -WorkingDirectory $install -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $state 'gui-out.log') -RedirectStandardError (Join-Path $state 'gui-error.log')
  $connected=$false
  for($i=0;$i -lt 60;$i++){
    if($gui406.HasExited){throw 'Real GUI exited before attaching'}
    if(Test-Path $guiLogs){ $connected=@(Get-ChildItem $guiLogs -File -Filter '*.log*' | Select-String -SimpleMatch 'GUI connected to the persistent host channel').Count -gt $before406 }
    if($connected -and (Test-Path (Join-Path $guiCache 'server_identities.json'))){break}
    Start-Sleep 1
  }
  if(!$connected){throw 'Real GUI IPC attachment not observed; do not substitute fixture IPC'}
  & $tool verify $Port $Id
  if($LASTEXITCODE -ne 0){throw 'Actual GUI cache verification failed'}
  $gui406.Kill(); $gui406.WaitForExit(); $script:gui406=$null
  Start-Sleep 3
  if((ReadOnline406) -ne $Id){throw 'Closing GUI changed persistent host identity'}
}
function StartMigrationGui406 {
  $script:gui406=Start-Process -FilePath (Join-Path $install 'crossdesk.exe') -ArgumentList '--child' -WorkingDirectory $install -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $state 'migration-gui-out.log') -RedirectStandardError (Join-Path $state 'migration-gui-error.log')
}
function CloseMigrationGui406 {
  if($gui406 -and !$gui406.HasExited){$gui406.Kill();$gui406.WaitForExit()}
  $script:gui406=$null
}
function GuiLegacy406([string]$Action){
  & "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -File .github/identity-sync/gui-legacy-actions.ps1 -ClientPid $gui406.Id -Action $Action
  if($LASTEXITCODE -ne 0){throw "Actual GUI legacy $Action failed"}
}
function StartService406 { & $service406 --start; if($LASTEXITCODE -ne 0){throw 'Disposable service start failed'} }
function StopService406 { & $service406 --stop; if($LASTEXITCODE -ne 0){throw 'Disposable service stop failed'} }
function AssertPending406 {
  $path=Join-Path $env:ProgramData 'CrossDeskUnattended/status.json'
  for($i=0;$i -lt 20;$i++){
    Start-Sleep -Milliseconds 500
    if(Test-Path $path){$current=Get-Content $path -Raw|ConvertFrom-Json;$host406=Get-Process -Id $current.process_id -ErrorAction SilentlyContinue;if($host406 -and $host406.Path -eq (Join-Path $install 'crossdesk.exe')){break}}
  }
  if(!$host406){throw 'Pending host did not start'}
  # A readable GUI confirmation control proves the authenticated IPC is alive.
  GuiLegacy406 Wait
  for($i=0;$i -lt 8;$i++){
    $current=Get-Content $path -Raw|ConvertFrom-Json
    if($current.online){throw 'Unconfirmed legacy host went online'}
    $table=Get-Content (Join-Path $guiCache 'server_identities.json') -Raw|ConvertFrom-Json
    if(!$table.unscoped_identity -or $table.unscoped_identity.Substring(0,9) -ne $ids[0]){throw 'Fixture legacy identity must be the previously authenticated A device'}
    if(@($table.identities.PSObject.Properties).Count -or $table.legacy_choices){throw 'Unconfirmed migration wrote an identity/decision'}
    Start-Sleep -Milliseconds 500
  }
}
function VerifyMigrationOnline406([string]$Port,[string]$Expected){
  $id=ReadOnline406
  if($Expected -and $id -ne $Expected){throw 'Migration did not preserve the confirmed old ID'}
  for($i=0;$i -lt 30;$i++){
    & $tool verify $Port $id | Out-Host
    if($LASTEXITCODE -eq 0){return $id}
    Start-Sleep -Milliseconds 500
  }
  throw 'Migration result was not synchronized to the real GUI'
}
function WaitExpected514([string]$Id) {
  $path=Join-Path $env:ProgramData 'CrossDeskUnattended/status.json'
  for($i=0;$i -lt 90;$i++){
    if(Test-Path $path){
      try {
        $value=Get-Content $path -Raw|ConvertFrom-Json
        $host514=Get-Process -Id $value.process_id -ErrorAction SilentlyContinue
        if($value.online -and $value.device_id -eq $Id -and $host514 -and $host514.Path -eq (Join-Path $install 'crossdesk.exe')){return}
      } catch {}
    }
    Start-Sleep 1
  }
  throw 'Real host did not authenticate with the expected switched identity'
}
function GuiSettings514([string]$Action,[string]$Port='', [string]$Id='') {
  $arguments=@('-NoProfile','-File','.github/identity-sync/gui-settings-actions.ps1','-ClientPid',$gui406.Id,'-Action',$Action)
  if($Port){$arguments+=@('-Port',$Port)}
  if($Id){$arguments+=@('-ExpectedId',$Id)}
  & "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" @arguments
  if($LASTEXITCODE -ne 0){throw "Actual GUI settings $Action failed"}
}
try {
  if($session -eq 0 -or $active -ne $session){throw 'Runner has no matching active console for the real service/GUI; integration remains unverified'}
  if(Get-Service CrossDeskService -ErrorAction SilentlyContinue){throw 'Preserve preexisting service'}
  if((Test-Path $install) -or (Test-Path $guiCache)){throw 'Preserve preexisting installation or GUI profile'}
  $info=Get-Content (Join-Path $ClientDirectory 'build-info.json') -Raw|ConvertFrom-Json
  if($info.portable -or $info.variant -ne 'service' -or $info.source_commit -ne $ExpectedClientCommit){throw 'Unexpected nonportable client build'}
  if($env:CROSSDESK_514_PUBLIC_IDENTITY -notmatch '^\d{9}@[A-Za-z0-9]{6}$'){throw 'Authorized public test identity required'}
  $report.public_registered=$true
  New-Item -ItemType Directory -Path $install | Out-Null
  Copy-Item (Join-Path $ClientDirectory '*') -Destination $install -Recurse
  & $tool prepare
  $prepared406=Test-Path (Join-Path $state 'owner.json')
  if($LASTEXITCODE -ne 0){throw 'Service fixture preparation failed'}
  $openssl=Join-Path $env:ProgramFiles 'Git/usr/bin/openssl.exe'
  if(!(Test-Path $openssl)){throw 'OpenSSL executable unavailable'}
  foreach($item in @(@{name='a';port=19406},@{name='b';port=19407})){
    $directory=Join-Path $state $item.name
    New-Item -ItemType Directory $directory | Out-Null
    $key=Join-Path $directory 'api.crossdesk.cn.key'; $cert=Join-Path $directory 'api.crossdesk.cn_bundle.crt'
    & $openssl req -x509 -newkey rsa:2048 -nodes -keyout $key -out $cert -days 1 -subj "/CN=CrossDesk406-$($env:GITHUB_RUN_ID)-$($item.name)" -addext 'subjectAltName=IP:127.0.0.1' 2> (Join-Path $directory 'openssl.log')
    if($LASTEXITCODE -ne 0){throw 'Test TLS certificate creation failed'}
    $root=Import-Certificate -FilePath $cert -CertStoreLocation Cert:\LocalMachine\Root
    $roots406+= $root.Thumbprint
    $rule='CrossDesk406-'+$env:GITHUB_RUN_ID+'-'+$item.name
    New-NetFirewallRule -Name $rule -DisplayName $rule -Direction Inbound -Action Block -Protocol TCP -LocalPort $item.port | Out-Null
    $rules406+= $rule
    $env:CROSSDESK_ICE_SERVERS='[]'; $env:ADMIN_USERNAME=''; $env:ADMIN_PASSWORD=''
    $servers406+= Start-Process -FilePath $server -ArgumentList @($item.port,$directory) -WorkingDirectory $directory -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $directory 'console.log') -RedirectStandardError (Join-Path $directory 'error.log')
  }
  Start-Sleep 3
  if(@($servers406|Where-Object HasExited).Count){throw 'Unmodified official server fixture exited'}
  $service406=Join-Path $install 'crossdesk_service.exe'
  & $service406 --install
  if($LASTEXITCODE -ne 0){throw 'Disposable service installation failed'}
  $ids=@()
  foreach($port in @('19406','19407','19406')){
    & $service406 --start
    if($LASTEXITCODE -ne 0){throw 'Disposable service start failed'}
    $id=ReadOnline406
    VerifyGui406 $port $id
    $ids+= $id
    & $service406 --stop
    if($LASTEXITCODE -ne 0){throw 'Disposable service stop failed'}
    if($ids.Count -lt 3){RunSystem406 switch $(if($port -eq '19406'){'19407'}else{'19406'})}
  }
  if($ids[0] -eq $ids[1] -or $ids[0] -ne $ids[2]){throw 'A/B/A identity restoration failed'}
  $report.identities=$ids; $report.real_gui_ipc=$true; $report.gui_exit_preserved_host=$true
  $publicId514=$env:CROSSDESK_514_PUBLIC_IDENTITY.Substring(0,9)
  foreach($choice in @(@{port='0';id=$publicId514},@{port='19406';id=$ids[0]},@{port='0';id=$publicId514},@{port='19406';id=$ids[0]})){
    RunSystem406 switch $choice.port
    StartService406
    WaitExpected514 $choice.id
    VerifyGui406 $choice.port $choice.id
    StopService406
  }
  $report.public_self_hosted_restart_restored=$true
  # Now switch through actual settings callbacks with the same running service.
  StartService406
  WaitExpected514 $ids[0]
  StartMigrationGui406
  GuiSettings514 CheckId '' $ids[0]
  $hostBefore514=(Get-Content (Join-Path $env:ProgramData 'CrossDeskUnattended/status.json') -Raw|ConvertFrom-Json).process_id
  foreach($choice in @(@{port='19407';id=$ids[1]},@{port='19406';id=$ids[0]})){
    GuiSettings514 Port $choice.port
    WaitExpected514 $choice.id
    GuiSettings514 CheckId '' $choice.id
    & $tool verify $choice.port $choice.id
    if($LASTEXITCODE -ne 0){throw 'Hot-switched GUI cache differs from host'}
    $hostAfter514=(Get-Content (Join-Path $env:ProgramData 'CrossDeskUnattended/status.json') -Raw|ConvertFrom-Json).process_id
    if($hostAfter514 -ne $hostBefore514){throw 'GUI settings test unexpectedly restarted the host process'}
  }
  $report.gui_settings_hot_a_b_a=$true
  $report.configuration_method='Actual GUI settings edit/save for hot A/B/A; offline snapshot only for restart/public/legacy fixture preparation'
  CloseMigrationGui406
  StopService406
  RunSystem406 legacy
  StartService406
  StartMigrationGui406
  AssertPending406
  GuiLegacy406 Cancel
  AssertPending406
  CloseMigrationGui406
  StopService406
  StartService406
  StartMigrationGui406
  AssertPending406
  GuiLegacy406 Reuse
  $confirmedA=VerifyMigrationOnline406 '19406' $ids[0]
  $report.legacy_wait_cancel_restart=$true
  $report.legacy_reuse_preserved_id=$true
  CloseMigrationGui406
  StopService406
  RunSystem406 switch '19407'
  StartService406
  $scopedB=ReadOnline406
  VerifyGui406 '19407' $scopedB
  StopService406
  RunSystem406 switch '19406'
  StartService406
  if((ReadOnline406) -ne $confirmedA){throw 'Bound legacy A identity was lost after B'}
  VerifyGui406 '19406' $confirmedA
  $report.legacy_bound_a_b_a=$true
  StopService406
  RunSystem406 legacy
  RunSystem406 switch '19407'
  StartService406
  StartMigrationGui406
  AssertPending406
  GuiLegacy406 New
  $newB=VerifyMigrationOnline406 '19407' ''
  if($newB -eq $confirmedA){throw 'Explicit B registration reused A identity'}
  CloseMigrationGui406
  StopService406
  RunSystem406 switch '19406'
  StartService406
  StartMigrationGui406
  GuiLegacy406 Reuse
  if((VerifyMigrationOnline406 '19406' $confirmedA) -ne $confirmedA){throw 'Old A backup could not be reused after explicit B registration'}
  CloseMigrationGui406
  $report.legacy_explicit_new_kept_old_id=$true
  StopService406
  RunSystem406 legacy
  RunSystem406 switch '19407'
  StartService406
  StartMigrationGui406
  AssertPending406
  GuiLegacy406 Reuse
  GuiLegacy406 RecoverNew
  $recoveredB=VerifyMigrationOnline406 '19407' ''
  if($recoveredB -eq $confirmedA){throw 'Rejected A identity was reused by B'}
  $kept=Get-Content (Join-Path $guiCache 'server_identities.json') -Raw|ConvertFrom-Json
  if($kept.unscoped_identity.Substring(0,9) -ne $confirmedA){throw 'Explicit recovery deleted the old identity backup'}
  CloseMigrationGui406
  $report.legacy_rejected_reuse_explicit_new=$true
  $report.migration_confirmation_method='Actual GUI accessibility buttons through normal authenticated IPC; hosted disposable VM only'
  $report.passed=$true
} catch {
  $report.error=$_.Exception.Message
  try { if($prepared406){RunSystem406 diagnose; Copy-Item (Join-Path $state 'service-process-diagnostic.json') (Join-Path $workspace 'service-process-diagnostic.json')} }
  catch { $report.diagnostic_failed=$true }
  throw
}
finally {
  if($gui406 -and !$gui406.HasExited){$gui406.Kill();$gui406.WaitForExit()}
  try {
    if($service406 -and (Get-Service CrossDeskService -ErrorAction SilentlyContinue)){
      $registration=Get-CimInstance Win32_Service -Filter "Name='CrossDeskService'"
      if($registration.PathName -notlike ('"'+$service406+'"*')){throw 'Refuse to clean unowned service'}
      & $service406 --stop | Out-Null
      if($LASTEXITCODE -ne 0){throw 'Cannot stop owned test service'}
      & $service406 --uninstall | Out-Null
      if($LASTEXITCODE -ne 0){throw 'Cannot uninstall owned test service'}
    }
    if($prepared406){RunSystem406 cleanup}
  } catch { $report.cleanup_error=$_.Exception.Message; $report.passed=$false }
  foreach($process in $servers406){if(!$process.HasExited){$process.Kill();$process.WaitForExit()}}
  foreach($thumb in $roots406){Remove-Item -LiteralPath "Cert:\LocalMachine\Root\$thumb"}
  foreach($rule in $rules406){Remove-NetFirewallRule -Name $rule}
  $report.service_removed=!(Get-Service CrossDeskService -ErrorAction SilentlyContinue)
  $report|ConvertTo-Json -Depth 5|Set-Content $reportPath
  if($report.ContainsKey('cleanup_error')){throw 'Owned test service cleanup failed; see sanitized result'}
}
