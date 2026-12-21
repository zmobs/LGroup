param(
  [string]$BaseUrl = 'http://127.0.0.1:8888',
  [string]$ExePath = '',
  [string]$ModelPath = '',
  [string]$LoraPath = ''
)

$ErrorActionPreference = 'Stop'

function Write-Check {
  param([bool]$Ok, [string]$Label, [string]$Detail = '')
  $mark = if ($Ok) { 'OK  ' } else { 'FAIL' }
  $suffix = if ($Detail) { " - $Detail" } else { '' }
  Write-Host "[$mark] $Label$suffix"
}

function Test-Port {
  param([string]$HostName, [int]$Port)
  $client = New-Object System.Net.Sockets.TcpClient
  try {
    $result = $client.BeginConnect($HostName, $Port, $null, $null)
    if ($result.AsyncWaitHandle.WaitOne(2000, $false)) {
      $client.EndConnect($result)
      return $true
    }
    return $false
  } catch {
    return $false
  } finally {
    $client.Close()
  }
}

function Check-Endpoint {
  param([string]$Path, [string]$Label)
  $url = $BaseUrl.TrimEnd('/') + $Path
  try {
    $response = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 10
    $ok = $response.StatusCode -ge 200 -and $response.StatusCode -lt 300
    Write-Check $ok $Label "HTTP $($response.StatusCode)"
    if ($ok) { return $response.Content }
    return $null
  } catch {
    Write-Check $false $Label $_.Exception.Message
    return $null
  }
}

Write-Host '=== Local image generation environment check ==='
Write-Host "Service URL: $BaseUrl"
Write-Host ''

try {
  $uri = [Uri]$BaseUrl
} catch {
  Write-Check $false 'Service URL invalid' $BaseUrl
  exit 1
}
if ($uri.Scheme -notin @('http', 'https') -or [string]::IsNullOrWhiteSpace($uri.Host)) {
  Write-Check $false 'Service URL invalid' 'need a full http:// or https:// address'
  exit 1
}
Write-Check $true 'Service URL format' $BaseUrl

$port = if ($uri.Port -gt 0) { $uri.Port } else { 8888 }
if (Test-Port -HostName $uri.Host -Port $port) {
  Write-Check $true "Port $port reachable"
} else {
  Write-Check $false "Port $port timeout" 'start sd-server first'
}

$null = Check-Endpoint -Path '/v1/models' -Label 'OpenAI API /v1/models'

$lorasJson = Check-Endpoint -Path '/sdapi/v1/loras' -Label 'LoRA discovery /sdapi/v1/loras'
if ($lorasJson) {
  try {
    $loras = $lorasJson | ConvertFrom-Json
    Write-Check $true 'Available LoRAs' ("{0}" -f @($loras).Count)
    foreach ($lora in $loras) {
      Write-Host "    - $($lora.name)  [$($lora.path)]"
    }
  } catch {
    Write-Check $false 'LoRA list parse failed' $_.Exception.Message
  }
}

$files = @(
  @{ Label = 'sd-server executable'; Path = $ExePath },
  @{ Label = 'Model file'; Path = $ModelPath },
  @{ Label = 'LoRA file'; Path = $LoraPath }
)
foreach ($item in $files) {
  if ([string]::IsNullOrWhiteSpace($item.Path)) { continue }
  if (Test-Path -LiteralPath $item.Path) {
    Write-Check $true $item.Label $item.Path
  } else {
    Write-Check $false $item.Label "not found: $($item.Path)"
  }
}

Write-Host ''
Write-Host 'Startup example:'
Write-Host '  .\sd-server.exe -m .\models\checkpoints\JuggernautXL_Ragnarok_ByRunDiffusion.safetensors --listen-port 8888 --diffusion-fa'
Write-Host ''
Write-Host 'Note: port closed = service not started; port open but API fails = version mismatch.'
