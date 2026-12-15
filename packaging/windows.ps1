param(
  [Parameter(Mandatory = $true)][string]$Bin,
  [Parameter(Mandatory = $true)][string]$Archive
)

$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$stage = Join-Path $env:RUNNER_TEMP ("click-craft-package-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $stage | Out-Null
try {
  $source = (& git -C $project rev-parse HEAD).Trim()
  if ($LASTEXITCODE -ne 0 -or $source -notmatch '^[0-9a-f]{40}$') { throw 'Missing source commit' }
  Set-Content -NoNewline -Encoding ascii -Path (Join-Path $stage 'SOURCE') -Value $source
  foreach ($file in @('click-craft.exe', 'click-craft-win.exe')) {
    Copy-Item (Join-Path $Bin $file) $stage
  }
  foreach ($item in @('LICENSE', 'VERSION', 'examples')) {
    Copy-Item (Join-Path $project $item) $stage -Recurse
  }
  & python (Join-Path $project 'tools/package_docs.py') $stage --project $project --source $source
  if ($LASTEXITCODE -ne 0) { throw 'Package documentation failed validation' }
  Copy-Item (Join-Path $stage 'docs/WINDOWS.md') $stage
  Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $Archive
} finally {
  Remove-Item -LiteralPath $stage -Recurse
}
