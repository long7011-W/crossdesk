param([Parameter(Mandatory)][int]$ClientPid,[ValidateSet('Wait','Cancel','Reuse','New','RecoverNew')][string]$Action='Wait')
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:CROSSDESK_SERVICE_E2E -ne 'isolated-406-v1'){throw 'Disposable hosted CI only'}
$expected=Join-Path $env:ProgramFiles ('CrossDesk406-'+$env:GITHUB_RUN_ID+'\crossdesk.exe')
$client=Get-Process -Id $ClientPid
if($client.Path -ne $expected -or $client.SessionId -ne [Diagnostics.Process]::GetCurrentProcess().SessionId){throw 'UI Automation is restricted to the owned test client/session'}
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
Add-Type -AssemblyName System.Web.Extensions
$parser=New-Object System.Web.Script.Serialization.JavaScriptSerializer
$parser.MaxJsonLength=16777216
# Windows PowerShell 5 ConvertFrom-Json rejects valid catalog keys such as "".
$catalog=$parser.DeserializeObject((Get-Content -LiteralPath (Join-Path $env:GITHUB_WORKSPACE 'localization/catalog.json') -Raw -Encoding UTF8))
function Labels406([string]$Key){$source=$catalog['desktop'][$Key];@($source,$catalog['strings'][$source]['en'])}
$processCondition=New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ProcessIdProperty,$ClientPid)
function FindButton406([string]$Key,[bool]$ButtonOnly=$true){
  $windows=[Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children,$processCondition)
  $condition=if($ButtonOnly){New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Button)}else{[Windows.Automation.Condition]::TrueCondition}
  $labels=Labels406 $Key
  foreach($window in $windows){
    $buttons=$window.FindAll([Windows.Automation.TreeScope]::Descendants,$condition)
    foreach($button in $buttons){if($button.Current.Name -in $labels -and $button.Current.IsEnabled -and !$button.Current.IsOffscreen){return $button}}
  }
  return $null
}
function WaitButton406([string]$Key,[bool]$ButtonOnly=$true){for($i=0;$i -lt 40;$i++){$button=FindButton406 $Key $ButtonOnly;if($button){return $button};Start-Sleep -Milliseconds 500};throw "Expected test control unavailable: $Key"}
function Invoke406($Button){$pattern=$Button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern);$pattern.Invoke();Start-Sleep -Milliseconds 500}
if($Action -eq 'RecoverNew'){
  $null=WaitButton406 'identity_rejected' $false
  Invoke406 (WaitButton406 'signal_reconnect')
  Invoke406 (WaitButton406 'register_device')
  Write-Output 'Actual GUI explicitly requested registration after rejected legacy reuse'
  exit 0
}
$confirm=WaitButton406 'confirm_legacy_identity'
if($Action -ne 'Wait'){
  Invoke406 $confirm
  $key=switch($Action){'Cancel'{'cancel'};'Reuse'{'legacy_identity_reuse'};'New'{'legacy_identity_new'}}
  Invoke406 (WaitButton406 $key)
}
Write-Output "Actual GUI legacy action observed: $Action"
