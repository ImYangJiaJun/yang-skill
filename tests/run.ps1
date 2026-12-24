$ErrorActionPreference = 'Stop'
$core = Join-Path $PSScriptRoot 'run.core.sh'

$bash = $null
$candidates = @()
if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Git\bin\bash.exe') }
if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Git\usr\bin\bash.exe') }
if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Git\bin\bash.exe') }
if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe') }
foreach ($candidate in $candidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) {
        $bash = $candidate
        break
    }
}
if (-not $bash) {
    $cmd = Get-Command bash -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { $bash = $cmd.Source }
}
if (-not $bash) {
    [Console]::Error.WriteLine('tests\run.ps1: Git Bash (bash.exe) not found. Install Git for Windows or add bash to PATH.')
    exit 127
}

try {
    & $bash $core @args
} catch {
    [Console]::Error.WriteLine('tests\run.ps1: failed to launch bash: ' + $_.Exception.Message)
    exit 127
}
exit $LASTEXITCODE
