param([string]$Workspace,[string]$RunId,[string]$FixtureExe)
$ErrorActionPreference='Stop'
$env:GITHUB_ACTIONS='true'
$env:RUNNER_ENVIRONMENT='github-hosted'
$env:GITHUB_WORKSPACE=$Workspace
$env:GITHUB_RUN_ID=$RunId
$env:CROSSDESK_IDENTITY_SYNC_CI='isolated-406-v1'
$state=Join-Path $Workspace '.identity-sync-fixture'
$process406=Start-Process -FilePath $FixtureExe -ArgumentList 'host' -WorkingDirectory $Workspace -WindowStyle Hidden -Wait -PassThru -RedirectStandardOutput (Join-Path $state 'system-console.log') -RedirectStandardError (Join-Path $state 'system-error.log')
$exit406=$process406.ExitCode
@{ExitCode=$exit406} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $state 'task-exit.json')
exit $exit406
