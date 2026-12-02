param([Parameter(Mandatory)][string]$FixtureExe)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:CROSSDESK_IDENTITY_SYNC_CI -ne 'isolated-406-v1') { throw 'Run only in the explicitly marked disposable CI machine' }
$exe=(Resolve-Path -LiteralPath $FixtureExe).Path
$helper=(Resolve-Path -LiteralPath (Join-Path $PSScriptRoot 'run-system.ps1')).Path
$workspace=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
if (!$exe.StartsWith($workspace + '\',[StringComparison]::OrdinalIgnoreCase) -or !$helper.StartsWith($workspace + '\',[StringComparison]::OrdinalIgnoreCase)) { throw 'Fixture must be built within this workspace' }
foreach ($value in @($workspace,$exe,$helper)) { if ($value.Contains('"')) { throw 'Unexpected quoted path' } }
if ($env:GITHUB_RUN_ID -notmatch '^\d+$') { throw 'Invalid run identity' }
$taskName='CrossDesk406Identity-' + $env:GITHUB_RUN_ID
if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) { throw 'Do not overwrite an existing task' }
$created=$false
$state=Join-Path $workspace '.identity-sync-fixture'
try {
    & $exe seed
    if ($LASTEXITCODE -ne 0) { throw 'Seed phase failed' }
    $arguments='-NoProfile -File "' + $helper + '" -Workspace "' + $workspace + '" -RunId "' + $env:GITHUB_RUN_ID + '" -FixtureExe "' + $exe + '"'
    $action=New-ScheduledTaskAction -Execute "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" -Argument $arguments
    $principal=New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 3)
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings | Out-Null
    $created=$true
    Start-ScheduledTask -TaskName $taskName
    $resultPath=Join-Path $state 'task-exit.json'
    for ($attempt=0;$attempt -lt 60;$attempt++) {
        if (Test-Path -LiteralPath $resultPath) { break }
        Start-Sleep -Seconds 1
    }
    if (!(Test-Path -LiteralPath $resultPath)) { throw 'SYSTEM fixture timed out' }
    Get-Content -LiteralPath (Join-Path $state 'system-console.log')
    Get-Content -LiteralPath (Join-Path $state 'system-error.log')
    if ((Get-Content -Raw -LiteralPath $resultPath | ConvertFrom-Json).ExitCode -ne 0) { throw 'SYSTEM phase failed' }
    & $exe frontend
    if ($LASTEXITCODE -ne 0) { throw 'Frontend import failed; do not mark integration passed' }
} finally {
    if ($created) {
        Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    }
    if (Test-Path -LiteralPath (Join-Path $state 'owner-result.json')) {
        & $exe cleanup
        if ($LASTEXITCODE -ne 0) { throw 'Owned fixture machine profile cleanup failed' }
    }
}
