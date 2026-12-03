param([Parameter(Mandatory)][int]$ClientPid,[ValidateSet('Wait','Cancel','Reuse','New')][string]$Action='Wait')
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:CROSSDESK_SERVICE_E2E -ne 'isolated-406-v1'){throw 'Disposable hosted CI only'}
$expected=Join-Path $env:ProgramFiles ('CrossDesk406-'+$env:GITHUB_RUN_ID+'\crossdesk.exe')
$client=Get-Process -Id $ClientPid
if($client.Path -ne $expected -or $client.SessionId -ne [Diagnostics.Process]::GetCurrentProcess().SessionId){throw 'UI Automation is restricted to the owned test client/session'}
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
$catalog=Get-Content -LiteralPath (Join-Path $env:GITHUB_WORKSPACE 'localization/catalog.json') -Raw -Encoding UTF8|ConvertFrom-Json
function Labels406([string]$Key){$source=$catalog.desktop.PSObject.Properties[$Key].Value;@($source,$catalog.strings.PSObject.Properties[$source].Value.en)}
$processCondition=New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ProcessIdProperty,$ClientPid)
function FindButton406([string]$Key){
  $window=[Windows.Automation.AutomationElement]::RootElement.FindFirst([Windows.Automation.TreeScope]::Children,$processCondition)
  if(!$window){return $null}
  $buttons=$window.FindAll([Windows.Automation.TreeScope]::Descendants,(New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Button)))
  $labels=Labels406 $Key
  foreach($button in $buttons){if($button.Current.Name -in $labels -and $button.Current.IsEnabled -and !$button.Current.IsOffscreen){return $button}}
  return $null
}
function WaitButton406([string]$Key){for($i=0;$i -lt 40;$i++){$button=FindButton406 $Key;if($button){return $button};Start-Sleep -Milliseconds 500};throw "Expected test button unavailable: $Key"}
function Invoke406($Button){$pattern=$Button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern);$pattern.Invoke();Start-Sleep -Milliseconds 500}
$confirm=WaitButton406 'confirm_legacy_identity'
if($Action -ne 'Wait'){
  Invoke406 $confirm
  $key=switch($Action){'Cancel'{'cancel'};'Reuse'{'legacy_identity_reuse'};'New'{'legacy_identity_new'}}
  Invoke406 (WaitButton406 $key)
}
Write-Output "Actual GUI legacy action observed: $Action"
