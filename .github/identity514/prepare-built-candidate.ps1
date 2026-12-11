param([Parameter(Mandatory)][string]$ArtifactDirectory,[Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$CompiledCommit)
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:CROSSDESK_514_TEST -ne 'disposable-hosted-v1'){throw 'Disposable hosted runner only'}
if($env:GITHUB_RUN_ID -notmatch '^\d+$'){throw 'Unexpected run ID'}
$workspace=(Resolve-Path $env:GITHUB_WORKSPACE).Path
$artifact=(Resolve-Path $ArtifactDirectory).Path
$installer=Join-Path $artifact 'installed-candidate/installer.exe'
if(!(Test-Path -LiteralPath $installer -PathType Leaf)){throw 'Expected exact installer from the compiled run'}
$extract=Join-Path $env:RUNNER_TEMP ('CrossDesk514-extract-'+$env:GITHUB_RUN_ID)
$candidate=Join-Path $workspace 'installed-candidate'
if((Test-Path $extract) -or (Test-Path $candidate)){throw 'Preserve existing candidate or extraction directory'}
$seven=(Get-Command 7z.exe -ErrorAction SilentlyContinue).Source
if(!$seven){$seven=Join-Path $env:ProgramFiles '7-Zip/7z.exe'}
if(!(Test-Path -LiteralPath $seven -PathType Leaf)){throw 'Hosted image 7-Zip unavailable'}
# Read the NSIS payload as an archive; do not execute the installer here.
& $seven x $installer ('-o'+$extract) -y | Out-Null
if($LASTEXITCODE -ne 0){throw 'Exact installer payload extraction failed'}
$payloads=@(Get-ChildItem -LiteralPath $extract -Recurse -File -Filter CrossDesk.exe | Where-Object {
  (Test-Path (Join-Path $_.DirectoryName 'crossdesk_service.exe')) -and
  (Test-Path (Join-Path $_.DirectoryName 'crossdesk_session_helper.exe'))
})
if($payloads.Count -ne 1){throw 'Expected one complete installed payload'}
New-Item -ItemType Directory -Path $candidate | Out-Null
Copy-Item (Join-Path $payloads[0].DirectoryName '*') -Destination $candidate -Recurse
Copy-Item -LiteralPath $installer -Destination (Join-Path $candidate 'installer.exe')
if((Get-FileHash $installer).Hash -ne (Get-FileHash (Join-Path $candidate 'installer.exe')).Hash){throw 'Installer changed during preparation'}
$identity=& (Join-Path $candidate 'crossdesk_service.exe') --build-id
if($LASTEXITCODE -ne 0 -or ($identity -join '').IndexOf($CompiledCommit,[StringComparison]::Ordinal) -lt 0){throw 'Installed executable does not identify the expected compiled source'}
@{variant='service';portable=$false;source_commit=$CompiledCommit}|ConvertTo-Json|Set-Content (Join-Path $candidate 'build-info.json')
$portable=@(Get-ChildItem -LiteralPath $artifact -Recurse -File -Filter 'crossdesk-win-x64-portable-*.zip')
if($portable.Count -ne 1){throw 'Expected exact portable archive from the same compiled run'}
$destination=Join-Path $workspace ('apps/desktop/scripts/windows/'+$portable[0].Name)
if(Test-Path $destination){throw 'Preserve existing portable archive'}
Copy-Item -LiteralPath $portable[0].FullName -Destination $destination
if((Get-FileHash $portable[0].FullName).Hash -ne (Get-FileHash $destination).Hash){throw 'Portable archive changed during preparation'}
$portableRoot=Join-Path $workspace 'portable-candidate'
if(Test-Path $portableRoot){throw 'Preserve existing portable extraction directory'}
Expand-Archive -LiteralPath $destination -DestinationPath $portableRoot
$portableExe=@(Get-ChildItem -LiteralPath $portableRoot -Recurse -File -Filter crossdesk.exe)
if($portableExe.Count -ne 1){throw 'Expected one exact portable client'}
$env:CROSSDESK_514_PORTABLE_EXECUTABLE=$portableExe[0].FullName
Write-Output 'Exact installed payload revision verified; unchanged installer and portable archive prepared'
