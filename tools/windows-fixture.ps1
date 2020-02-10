param(
    [Parameter(Mandatory=$true)][string]$Bin,
    [Parameter(Mandatory=$true)][string]$Examples,
    [Parameter(Mandatory=$true)][string]$Evidence,
    [Parameter(Mandatory=$true)][string]$Source
)
$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$fixture = Join-Path $Bin "click-craft-win.exe"
$root = New-Item -ItemType Directory $Evidence
$cases = @(
    @{ id = "complete";      scenario = "complete";      recipe = "first-run";  exitCode = 0 },
    @{ id = "legacy";        scenario = "complete";      recipe = "legacy";     exitCode = 0 },
    @{ id = "focus";         scenario = "focus";         recipe = "guard-hold"; exitCode = 0 },
    @{ id = "stop";          scenario = "stop";          recipe = "guard-hold"; exitCode = 0 },
    @{ id = "ready-timeout"; scenario = "ready-timeout"; recipe = "wait-ready"; exitCode = 0 },
    @{ id = "ready-release"; scenario = "ready-release"; recipe = "wait-ready"; exitCode = 0 },
    @{ id = "crash";         scenario = "crash";         recipe = "guard-hold"; exitCode = 73 }
)

foreach ($case in $cases) {
    $record = Join-Path $root.FullName $case.id
    $recipe = Join-Path $Examples ($case.recipe + ".json")
    & $fixture --fixture $recipe $record $case.scenario
    $code = $LASTEXITCODE
    if ($code -ne $case.exitCode) { throw "Windows canvas failed at $($case.id) with exit $code" }
    if ($case.scenario -eq "crash") {
        $launcher = ConvertTo-Json @{ exitCode = $code } -Compress
        Set-Content -LiteralPath (Join-Path $record "launcher.json") -Value $launcher -Encoding utf8
        $trace = Join-Path $record "observed.ndjson"
        $limit = [DateTime]::UtcNow.AddSeconds(3)
        do {
            $tail = Get-Content -LiteralPath $trace -Tail 1 -ErrorAction SilentlyContinue
            if ($tail -match '"kind":"closed"') { break }
            Start-Sleep -Milliseconds 25
        } while ([DateTime]::UtcNow -lt $limit)
    }
    & python (Join-Path $PSScriptRoot "verify_windows.py") $record --source $Source
    if ($LASTEXITCODE -ne 0) { throw "Windows independent replay failed at $($case.id)" }
}

$unsupported = Join-Path $root.FullName "rejected-pixel"
& $fixture --fixture (Join-Path $Examples "wait-pixel.json") $unsupported complete
if ($LASTEXITCODE -ne 2 -or (Test-Path -LiteralPath $unsupported)) {
    throw "Windows failed to reject a pixel recipe before starting a native session"
}
