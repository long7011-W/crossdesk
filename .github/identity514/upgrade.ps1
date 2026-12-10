param([Parameter(Mandatory)][string]$Candidate,[Parameter(Mandatory)][string]$NativeFixture,[string]$PortableExecutable='build/windows/x64/release/crossdesk.exe')
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:CROSSDESK_514_TEST -ne 'disposable-hosted-v1' -or $env:GITHUB_RUN_ID -notmatch '^\d+$') { throw 'Disposable hosted runner only' }
$result = [ordered]@{candidate_built=$true;readonly_status=$false;admin_user_access=$false;portable_installed_scope=$false;system_scope=$false;installer_refused_before_replace=$false;installer_explicit_reuse=$false;machine_preserved=$false;user_preserved=$false;passed=$false}
$candidatePath = (Resolve-Path $Candidate).Path
$tool = (Resolve-Path '.github/identity514/bin/machine_fixture.exe').Path
$install = Join-Path $env:ProgramFiles ('CrossDesk514-' + $env:GITHUB_RUN_ID)
$userCache = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'CrossDesk/cache'
$state = Join-Path $env:RUNNER_TEMP 'upgrade-514'
$machine = Join-Path $env:ProgramData 'CrossDeskUnattended/shared-identity.json'
$taskName = 'CrossDesk514-' + $env:GITHUB_RUN_ID
function Check514([bool]$Value) { if (!$Value) { $line=(Get-PSCallStack)[1].ScriptLineNumber; throw "Isolated upgrade assertion failed at line $line" } }
function Cli514([string]$Executable,[string[]]$CliArgs,[int]$ExitCode=0) {
  $start = [Diagnostics.ProcessStartInfo]::new($Executable)
  $start.UseShellExecute = $false; $start.CreateNoWindow = $true
  $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
  foreach($argument in $CliArgs){$start.ArgumentList.Add($argument)}
  $process = [Diagnostics.Process]::Start($start)
  if (!$process.WaitForExit(20000)) { $process.Kill(); throw 'Maintenance timed out' }
  $output = $process.StandardOutput.ReadToEnd(); $errorText = $process.StandardError.ReadToEnd()
  if($process.ExitCode -ne $ExitCode){throw "Maintenance exit code $($process.ExitCode), expected $ExitCode"}
  Check514 (!$errorText -and !$output.Contains('abcd12'))
  return $output | ConvertFrom-Json
}
try {
  Check514 (!(Get-Service CrossDeskService -ErrorAction SilentlyContinue) -and !(Test-Path $machine) -and !(Test-Path $install) -and !(Test-Path $userCache) -and !(Test-Path $state))
  New-Item -ItemType Directory -Path $state,$install,$userCache | Out-Null
  $exe = Join-Path $candidatePath 'crossdesk.exe'
  & $tool prepare
  Check514 ($LASTEXITCODE -eq 0)
  foreach($name in 'config.ini','secure_cache_v3.enc'){Copy-Item (Join-Path $NativeFixture $name) (Join-Path $userCache $name)}
  Set-Content (Join-Path $userCache 'saved-history.txt') 'synthetic history'
  $beforeUser = @{}; foreach($file in Get-ChildItem $userCache -File){$beforeUser[$file.Name]=(Get-FileHash $file.FullName).Hash}
  $beforeMachine = (Get-FileHash $machine).Hash
  $status = Cli514 $exe @('--identity-migration','status','--scope','machine') 3
  Check514 ($status.server -eq 'a.example:443' -and $status.legacy_device -eq '123456789')
  $null = Cli514 $exe @('--identity-migration','status','--scope','user') 3
  $result.admin_user_access = $true
  $portable = (Resolve-Path $PortableExecutable).Path
  $portableData = Join-Path (Split-Path $portable) 'data'
  Check514 (!(Test-Path $portableData))
  $null = Cli514 $portable @('--identity-migration','status','--scope','user')
  $preview = Cli514 $portable @('--identity-migration','status','--scope','installed-user') 3
  Check514 ($preview.server -eq $status.server -and $preview.legacy_device -eq $status.legacy_device -and !(Test-Path $portableData))
  $null = Cli514 $exe @('--identity-migration','reuse','--scope','machine','--server','a.example:443','--device','123456789','--check')
  Check514 ((Get-FileHash $machine).Hash -eq $beforeMachine)
  foreach($name in $beforeUser.Keys){Check514 ((Get-FileHash (Join-Path $userCache $name)).Hash -eq $beforeUser[$name])}
  $result.readonly_status = $true
  $systemScript = (Resolve-Path '.github/identity514/system-check.ps1').Path
  $action = New-ScheduledTaskAction -Execute "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" -Argument ('-NoProfile -File "'+$systemScript+'" -Executable "'+$exe+'" -Result "'+$state+'/system.json"')
  $principal = New-ScheduledTaskPrincipal -UserId SYSTEM -LogonType ServiceAccount -RunLevel Highest
  Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal | Out-Null
  Start-ScheduledTask -TaskName $taskName
  for($i=0;$i -lt 30 -and !(Test-Path "$state/system.json");$i++){Start-Sleep 1}
  Check514 ((Get-Content "$state/system.json" -Raw|ConvertFrom-Json).passed -eq $true)
  $result.system_scope = $true
  Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
  Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
  Set-Content (Join-Path $install 'CrossDesk.exe') 'old-binary-sentinel'
  $sentinel = (Get-FileHash (Join-Path $install 'CrossDesk.exe')).Hash
  $installer = Join-Path $candidatePath 'installer.exe'
  $process = Start-Process -FilePath $installer -ArgumentList "/S /CROSSDESK_UPDATE /D=$install" -WindowStyle Hidden -PassThru -Wait
  Write-Host "Installer preflight exit code: $($process.ExitCode)"
  Check514 ($process.ExitCode -ne 0)
  Check514 ((Get-FileHash (Join-Path $install 'CrossDesk.exe')).Hash -eq $sentinel -and (Get-FileHash $machine).Hash -eq $beforeMachine)
  $result.installer_refused_before_replace = $true
  $process = Start-Process -FilePath $installer -ArgumentList "/S /CROSSDESK_UPDATE /IDENTITY_REUSE=a.example:443 /IDENTITY_DEVICE=123456789 /D=$install" -WindowStyle Hidden -PassThru -Wait
  Write-Host "Installer consent exit code: $($process.ExitCode)"
  Check514 ($process.ExitCode -eq 0)
  $installed = Join-Path $install 'CrossDesk.exe'
  Check514 ((Get-FileHash $installed).Hash -eq (Get-FileHash $exe).Hash)
  $null = Cli514 $installed @('--identity-migration','status','--scope','machine')
  $null = Cli514 $installed @('--identity-migration','status','--scope','user')
  $result.installer_explicit_reuse = $true
  & $tool verify
  Check514 ($LASTEXITCODE -eq 0)
  $result.machine_preserved = $true
  foreach($name in $beforeUser.Keys){Check514 ((Get-FileHash (Join-Path $userCache $name)).Hash -eq $beforeUser[$name])}
  $table = Get-Content (Join-Path $userCache 'server_identities.json') -Raw|ConvertFrom-Json
  Check514 ($table.legacy_choices.'a.example:443' -eq 'reuse')
  $result.user_preserved = $true
  $machineAfter = (Get-FileHash $machine).Hash
  $written = Cli514 $portable @('--identity-migration','reuse','--scope','installed-user','--server','a.example:443','--device','123456789')
  Check514 ($written.written -and !$written.authentication_attempted -and !(Test-Path $portableData) -and (Get-FileHash $machine).Hash -eq $machineAfter)
  $result.portable_installed_scope = $true
  $result.passed = $true
} finally {
  $result | ConvertTo-Json | Set-Content migration-results.json
  # This job is disposable. Only unregister the task created by this run.
  if(Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue){Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue;Unregister-ScheduledTask -TaskName $taskName -Confirm:$false}
  if (Test-Path (Join-Path $install 'crossdesk_service.exe')) {
    & (Join-Path $install 'crossdesk_service.exe') --stop | Out-Null
    & (Join-Path $install 'crossdesk_service.exe') --uninstall | Out-Null
  }
}
