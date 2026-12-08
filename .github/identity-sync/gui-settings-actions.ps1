param([Parameter(Mandatory)][int]$ClientPid,[ValidateSet('Port','CheckId')][string]$Action,[ValidateSet('19406','19407')][string]$Port,[ValidatePattern('^\d{9}$')][string]$ExpectedId)
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:CROSSDESK_SERVICE_E2E -ne 'isolated-406-v1'){throw 'Disposable hosted CI only'}
$expected=Join-Path $env:ProgramFiles ('CrossDesk406-'+$env:GITHUB_RUN_ID+'\crossdesk.exe')
$client=Get-Process -Id $ClientPid
if($client.Path -ne $expected -or $client.SessionId -ne [Diagnostics.Process]::GetCurrentProcess().SessionId){throw 'UI Automation is restricted to the owned test client/session'}
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Web.Extensions
$parser=New-Object System.Web.Script.Serialization.JavaScriptSerializer
$parser.MaxJsonLength=16777216
$catalog=$parser.DeserializeObject((Get-Content -LiteralPath (Join-Path $env:GITHUB_WORKSPACE 'localization/catalog.json') -Raw -Encoding UTF8))
$processCondition=New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ProcessIdProperty,$ClientPid)
function Elements514 {
  foreach($window in [Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children,$processCondition)){
    foreach($element in $window.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)){$element}
  }
}
function Labels514([string]$Key){
  $source=if($Key -match '^slint:(\d+)$'){$catalog['slint'][[int]$Matches[1]]}else{$catalog['desktop'][$Key]}
  if(!$source){throw 'Unknown test label'}
  @($source,$catalog['strings'][$source]['en'])
}
function Button514([string]$Key){
  $labels=Labels514 $Key
  for($i=0;$i -lt 40;$i++){
    foreach($element in (Elements514)){
      if($element.Current.ControlType -eq [Windows.Automation.ControlType]::Button -and $element.Current.Name -in $labels -and $element.Current.IsEnabled){
        # Invoke the application's accessibility action, including scroll content.
        $element.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        Start-Sleep -Milliseconds 700
        return
      }
    }
    if($Key -eq 'slint:118'){
      foreach($element in (Elements514)){
        $scroll=$null
        if($element.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern,[ref]$scroll) -and $scroll.Current.VerticallyScrollable){
          $scroll.Scroll([Windows.Automation.ScrollAmount]::NoAmount,[Windows.Automation.ScrollAmount]::LargeIncrement)
          break
        }
        if($element.Current.ControlType -eq [Windows.Automation.ControlType]::ScrollBar){
          $range=$null
          if($element.TryGetCurrentPattern([Windows.Automation.RangeValuePattern]::Pattern,[ref]$range) -and !$range.Current.IsReadOnly){
            $range.SetValue([Math]::Min($range.Current.Maximum,$range.Current.Value+[Math]::Max($range.Current.LargeChange,1)))
            break
          }
        }
      }
    }
    Start-Sleep -Milliseconds 500
  }
  # Fixed non-sensitive capabilities help distinguish viewport automation limits.
  $scrollCount=0;$rangeCount=0;$knownButtons=@()
  foreach($element in (Elements514)){
    $pattern=$null
    if($element.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern,[ref]$pattern)){$scrollCount++}
    if($element.Current.ControlType -eq [Windows.Automation.ControlType]::ScrollBar){$rangeCount++}
    foreach($known in @('slint:113','slint:118','slint:34','settings','ok')){if($element.Current.Name -in (Labels514 $known)){$knownButtons+=$known}}
  }
  Write-Output ('Owned UI capability counts: scroll='+$scrollCount+'; scrollbar='+$rangeCount+'; known='+($knownButtons -join ','))
  throw "Expected test control unavailable: $Key"
}
if($Action -eq 'CheckId'){
  if(!$ExpectedId){throw 'Expected test ID required'}
  for($i=0;$i -lt 40;$i++){
    foreach($element in (Elements514)){
      if(($element.Current.Name -replace '\s','') -eq $ExpectedId -and !$element.Current.IsOffscreen){Write-Output 'Actual GUI displays the expected current device ID';exit 0}
    }
    Start-Sleep -Milliseconds 500
  }
  throw 'Actual GUI current device ID did not match'
}
if(!$Port){throw 'Expected test port required'}
Button514 'slint:68'
Button514 'settings'
Button514 'slint:118'
$changed=$false
foreach($element in (Elements514)){
  if($element.Current.ControlType -ne [Windows.Automation.ControlType]::Edit -or $element.Current.IsPassword -or !$element.Current.IsEnabled){continue}
  $pattern=$null
  if($element.TryGetCurrentPattern([Windows.Automation.ValuePattern]::Pattern,[ref]$pattern) -and $pattern.Current.Value -in @('19406','19407')){
    $pattern.SetValue($Port);$changed=$true;break
  }
}
if(!$changed){throw 'Owned self-hosted test port editor unavailable'}
Button514 'ok'
Button514 'slint:34'
Write-Output 'Actual GUI edited and saved the self-hosted server port'
