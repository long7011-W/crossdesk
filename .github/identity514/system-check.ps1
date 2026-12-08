param([Parameter(Mandatory)][string]$Executable,[Parameter(Mandatory)][string]$Result)
$ErrorActionPreference='Stop'
if ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne 'S-1-5-18') { throw 'SYSTEM test only' }
$start = New-Object Diagnostics.ProcessStartInfo
$start.FileName=$Executable; $start.Arguments='--identity-migration status --scope user'
$start.UseShellExecute=$false; $start.CreateNoWindow=$true; $start.RedirectStandardOutput=$true
$process=[Diagnostics.Process]::Start($start)
if(!$process.WaitForExit(20000)){ $process.Kill(); throw 'SYSTEM check timed out' }
$summary=$process.StandardOutput.ReadToEnd()|ConvertFrom-Json
@{passed=($process.ExitCode -eq 6 -and $summary.error -eq 'user_scope_requires_original_user')}|ConvertTo-Json|Set-Content -LiteralPath $Result
