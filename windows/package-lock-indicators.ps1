# Known compromised npm releases used by the package-lock check.
# Keep this list aligned with the npm-wallet-clipper and s1ngularity campaigns in
# stayclean-app's Sources/StayCleanCore/BuiltInIndicators.swift.
$script:CompromisedPackages = @{
  "debug@4.4.2" = "npm-wallet-clipper"
  "chalk@5.6.1" = "npm-wallet-clipper"
  "ansi-styles@6.2.2" = "npm-wallet-clipper"
  "ansi-regex@6.2.1" = "npm-wallet-clipper"
  "strip-ansi@7.1.1" = "npm-wallet-clipper"
  "supports-color@10.2.1" = "npm-wallet-clipper"

  "nx@20.9.0" = "s1ngularity"
  "nx@20.10.0" = "s1ngularity"
  "nx@20.11.0" = "s1ngularity"
  "nx@20.12.0" = "s1ngularity"
  "nx@21.5.0" = "s1ngularity"
  "nx@21.6.0" = "s1ngularity"
  "nx@21.7.0" = "s1ngularity"
  "nx@21.8.0" = "s1ngularity"
  "@nx/devkit@20.9.0" = "s1ngularity"
  "@nx/devkit@21.5.0" = "s1ngularity"
  "@nx/js@20.9.0" = "s1ngularity"
  "@nx/js@21.5.0" = "s1ngularity"
  "@nx/workspace@20.9.0" = "s1ngularity"
  "@nx/workspace@21.5.0" = "s1ngularity"
  "@nx/node@20.9.0" = "s1ngularity"
  "@nx/node@21.5.0" = "s1ngularity"
  "@nx/key@3.2.0" = "s1ngularity"
  "@nx/enterprise-cloud@3.2.0" = "s1ngularity"
}

function Get-JsonPropertyEntries {
  param([object]$Object)

  if ($null -eq $Object) { return }
  if ($Object -is [System.Collections.IDictionary]) {
    foreach ($key in $Object.Keys) {
      [pscustomobject]@{ Name = [string]$key; Value = $Object[$key] }
    }
  } else {
    foreach ($property in $Object.PSObject.Properties) {
      [pscustomobject]@{ Name = $property.Name; Value = $property.Value }
    }
  }
}

function Add-PackageLockDependencyTree {
  param(
    [object]$Dependencies,
    [System.Collections.Generic.HashSet[string]]$Versions
  )

  if ($null -eq $Dependencies) { return }
  foreach ($property in Get-JsonPropertyEntries $Dependencies) {
    $entry = $property.Value
    if ($null -ne $entry.version) {
      [void]$Versions.Add($property.Name + "@" + [string]$entry.version)
    }
    if ($null -ne $entry.dependencies) {
      Add-PackageLockDependencyTree -Dependencies $entry.dependencies -Versions $Versions
    }
  }
}

function Get-PackageLockVersions {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $json = Get-Content -Raw -LiteralPath $Path -ErrorAction Stop
  if ($PSVersionTable.PSVersion.Major -ge 6) {
    # PowerShell 7 rejects the common empty root key in packages unless it is read as a hash.
    $lock = $json | ConvertFrom-Json -AsHashtable -ErrorAction Stop
  } else {
    $lock = $json | ConvertFrom-Json -ErrorAction Stop
  }
  $versions = New-Object 'System.Collections.Generic.HashSet[string]'

  # lockfileVersion 2 and 3: one entry per installed package path.
  if ($null -ne $lock.packages) {
    foreach ($property in Get-JsonPropertyEntries $lock.packages) {
      $entry = $property.Value
      if ($null -eq $entry.version) { continue }

      $name = [string]$entry.name
      if ([string]::IsNullOrEmpty($name)) {
        $packagePath = [string]$property.Name
        $marker = "node_modules/"
        $markerIndex = $packagePath.LastIndexOf($marker, [StringComparison]::Ordinal)
        if ($markerIndex -ge 0) {
          $name = $packagePath.Substring($markerIndex + $marker.Length)
        }
      }

      if (-not [string]::IsNullOrEmpty($name)) {
        [void]$versions.Add($name + "@" + [string]$entry.version)
      }
    }
  }

  # lockfileVersion 1: nested dependencies. Also used by v2 lock files without packages.
  if ($null -ne $lock.dependencies) {
    Add-PackageLockDependencyTree -Dependencies $lock.dependencies -Versions $versions
  }

  return @($versions)
}

function Find-CompromisedPackages {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Versions
  )

  foreach ($version in $Versions | Sort-Object -Unique) {
    if ($script:CompromisedPackages.ContainsKey($version)) {
      [pscustomobject]@{
        Package = $version
        Campaign = $script:CompromisedPackages[$version]
      }
    }
  }
}
