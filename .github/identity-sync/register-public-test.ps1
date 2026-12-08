$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:CROSSDESK_SERVICE_E2E -ne 'isolated-406-v1'){throw 'Disposable hosted CI only'}
# One explicitly authorized disposable registration. Never print the credential.
$socket=[Net.WebSockets.ClientWebSocket]::new()
$deadline=[Threading.CancellationTokenSource]::new(90000)
try {
  $socket.ConnectAsync([Uri]'wss://api.crossdesk.cn:9099/',$deadline.Token).GetAwaiter().GetResult()
  $request=[Text.Encoding]::UTF8.GetBytes('{"type":"login","user_id":""}')
  $socket.SendAsync([ArraySegment[byte]]::new($request),[Net.WebSockets.WebSocketMessageType]::Text,$true,$deadline.Token).GetAwaiter().GetResult()
  $buffer=New-Object byte[] 65536
  while($true){
    $message=[IO.MemoryStream]::new()
    try {
      do {
        $received=$socket.ReceiveAsync([ArraySegment[byte]]::new($buffer),$deadline.Token).GetAwaiter().GetResult()
        if($received.MessageType -ne [Net.WebSockets.WebSocketMessageType]::Text){throw 'Public test registration closed or returned non-text data'}
        $message.Write($buffer,0,$received.Count)
        if($message.Length -gt 65536){throw 'Public test response exceeded bound'}
      } while(!$received.EndOfMessage)
      $response=[Text.Encoding]::UTF8.GetString($message.ToArray())|ConvertFrom-Json
      if($response.type -eq 'login'){
        if($response.status -ne 'success' -or $response.user_id -notmatch '^\d{9}@[A-Za-z0-9]{6}$'){throw 'Public test registration was not successful'}
        $env:CROSSDESK_514_PUBLIC_IDENTITY=$response.user_id
        break
      }
    } finally {$message.Dispose()}
  }
  $socket.CloseAsync([Net.WebSockets.WebSocketCloseStatus]::NormalClosure,'isolated test registration complete',$deadline.Token).GetAwaiter().GetResult()
  Write-Output 'Authorized disposable public identity registered; credential retained only for the owned test profile'
} finally {$socket.Dispose();$deadline.Dispose()}
