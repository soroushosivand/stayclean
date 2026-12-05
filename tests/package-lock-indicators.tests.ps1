$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "..\windows\package-lock-indicators.ps1")

function Assert-True {
  param([bool]$Condition, [string]$Message)
  if (-not $Condition) { throw "FAIL: $Message" }
  Write-Output "ok - $Message"
}

Assert-True ($script:CompromisedPackages.Count -eq 24) "all 24 compromised releases are listed"

$temp = Join-Path ([IO.Path]::GetTempPath()) ("stayclean-lock-tests-" + [guid]::NewGuid().ToString("N"))
[void][IO.Directory]::CreateDirectory($temp)

try {
  $v3 = [ordered]@{
    lockfileVersion = 3
    packages = [ordered]@{
      "" = [ordered]@{ name = "root-project"; version = "1.0.0" }
      "node_modules/chalk" = [ordered]@{ version = "5.6.1" }
      "node_modules/@nx/devkit" = [ordered]@{ version = "20.9.0" }
      "node_modules/clean-package" = [ordered]@{ version = "1.2.3" }
      "node_modules/parent/node_modules/debug" = [ordered]@{ version = "4.4.2" }
    }
  } | ConvertTo-Json -Depth 10
  $v3Path = Join-Path $temp "package-lock-v3.json"
  Set-Content -LiteralPath $v3Path -Value $v3 -Encoding UTF8

  $v3Versions = @(Get-PackageLockVersions -Path $v3Path)
  Assert-True ($v3Versions.Count -eq 5) "v3 packages include root, direct, scoped, nested, and clean entries"
  $v3Hits = @(Find-CompromisedPackages -Versions $v3Versions)
  Assert-True ($v3Hits.Count -eq 3) "v3 detects chalk, @nx/devkit, and nested debug"
  Assert-True (($v3Hits | ForEach-Object { $_.Package }) -contains "@nx/devkit@20.9.0") "scoped package name is derived from its lock path"

  $v1 = [ordered]@{
    lockfileVersion = 1
    dependencies = [ordered]@{
      nx = [ordered]@{
        version = "21.8.0"
        dependencies = [ordered]@{
          "@nx/key" = [ordered]@{ version = "3.2.0" }
        }
      }
      "clean-package" = [ordered]@{ version = "4.5.6" }
    }
  } | ConvertTo-Json -Depth 10
  $v1Path = Join-Path $temp "package-lock-v1.json"
  Set-Content -LiteralPath $v1Path -Value $v1 -Encoding UTF8

  $v1Versions = @(Get-PackageLockVersions -Path $v1Path)
  $v1Hits = @(Find-CompromisedPackages -Versions $v1Versions)
  Assert-True ($v1Versions.Count -eq 3) "v1 recursively enumerates nested dependencies"
  Assert-True ($v1Hits.Count -eq 2) "v1 detects nx and nested @nx/key"

  $invalidPath = Join-Path $temp "package-lock-invalid.json"
  Set-Content -LiteralPath $invalidPath -Value "{not json" -Encoding UTF8
  $parseFailed = $false
  try {
    Get-PackageLockVersions -Path $invalidPath | Out-Null
  } catch {
    $parseFailed = $true
  }
  Assert-True $parseFailed "malformed lock files raise an error for the scanner's warning path"

  Write-Output "PASS: package-lock indicator tests"
} finally {
  [IO.Directory]::Delete($temp, $true)
}
