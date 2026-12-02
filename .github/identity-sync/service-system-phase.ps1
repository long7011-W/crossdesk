param([string]$Workspace,[string]$RunId,[string]$Fixture,[string]$Phase,[string]$Port)
$ErrorActionPreference='Stop'
$env:GITHUB_ACTIONS='true'
$env:RUNNER_ENVIRONMENT='github-hosted'
$env:GITHUB_WORKSPACE=$Workspace
$env:GITHUB_RUN_ID=$RunId
$env:CROSSDESK_SERVICE_E2E='isolated-406-v1'
$arguments=@($Phase)
if ($Phase -eq 'switch') { $arguments+= $Port }
$state=Join-Path $Workspace '.service-406-fixture'
$process406=Start-Process -FilePath $Fixture -ArgumentList $arguments -WindowStyle Hidden -Wait -PassThru -RedirectStandardOutput (Join-Path $state 'system-console.log') -RedirectStandardError (Join-Path $state 'system-error.log')
@{ExitCode=$process406.ExitCode} | ConvertTo-Json | Set-Content (Join-Path $state 'task-exit.json')
