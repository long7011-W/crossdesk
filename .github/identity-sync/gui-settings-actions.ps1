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
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class OwnedSettingsWheel514 {
  [StructLayout(LayoutKind.Sequential)] public struct Point { public int X; public int Y; }
  [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
  public static void Down(int pid, IntPtr window, int x, int y) {
    uint owner;
    GetWindowThreadProcessId(window, out owner);
    if (owner != pid) throw new InvalidOperationException("Unexpected test window owner");
    SetForegroundWindow(window);
    GetWindowThreadProcessId(GetForegroundWindow(), out owner);
    if (owner != pid) throw new InvalidOperationException("Owned test window is not foreground");
    GetWindowThreadProcessId(WindowFromPoint(new Point { X = x, Y = y }), out owner);
    if (owner != pid || !SetCursorPos(x, y)) throw new InvalidOperationException("Wheel target is outside owned test window");
    // The only injected input is one wheel notch inside the observed settings.
    mouse_event(0x0800, 0, 0, unchecked((uint)-120), UIntPtr.Zero);
  }
}
'@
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
      $scrolled=$false
      foreach($element in (Elements514)){
        $scroll=$null
        if($element.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern,[ref]$scroll) -and $scroll.Current.VerticallyScrollable){
          $scroll.Scroll([Windows.Automation.ScrollAmount]::NoAmount,[Windows.Automation.ScrollAmount]::LargeIncrement)
          $scrolled=$true
          break
        }
        if($element.Current.ControlType -eq [Windows.Automation.ControlType]::ScrollBar){
          $range=$null
          if($element.TryGetCurrentPattern([Windows.Automation.RangeValuePattern]::Pattern,[ref]$range) -and !$range.Current.IsReadOnly){
            $range.SetValue([Math]::Min($range.Current.Maximum,$range.Current.Value+[Math]::Max($range.Current.LargeChange,1)))
            $scrolled=$true
            break
          }
        }
      }
      if(!$scrolled){
        foreach($element in (Elements514)){
          if($element.Current.ControlType -eq [Windows.Automation.ControlType]::Button -and $element.Current.Name -in (Labels514 'slint:34') -and !$element.Current.IsOffscreen){
            # Slint exposes visible controls but no ScrollPattern in this view.
            # Derive the viewport from the observed Save button, never OS UI.
            $bounds=$element.Current.BoundingRectangle
            [OwnedSettingsWheel514]::Down($ClientPid,$client.MainWindowHandle,[int]($bounds.Left-100),[int]($bounds.Top-120))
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
