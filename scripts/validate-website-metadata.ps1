#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)

$ErrorActionPreference = 'Stop'
$repoRoot = [System.IO.Path]::GetFullPath($RepoRoot)
$sourceRoot = Join-Path $repoRoot 'src'
$manifestPath = Join-Path $repoRoot 'keelmatrix.website.json'
$expectedRepositoryUrl = 'https://github.com/KeelMatrix/JsonDrift'

function Get-XmlPropertyValue {
    param(
        [Parameter(Mandatory = $true)][xml]$Document,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$ProjectPath
    )

    $nodes = @($Document.SelectNodes("/*[local-name()='Project']/*[local-name()='PropertyGroup']/*[local-name()='$Name']"))
    if ($nodes.Count -gt 1) {
        throw "project metadata '$Name' is ambiguous in $ProjectPath"
    }

    if ($nodes.Count -eq 0) {
        return ''
    }

    return ([string]$nodes[0].InnerText).Trim()
}

function Get-JsonPropertyCount {
    param(
        [Parameter(Mandatory = $true)][string]$Json,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $pattern = '"' + [System.Text.RegularExpressions.Regex]::Escape($Name) + '"\s*:'
    return [System.Text.RegularExpressions.Regex]::Matches($Json, $pattern).Count
}

if (-not (Test-Path -LiteralPath $sourceRoot -PathType Container)) {
    throw "package source directory is missing: $sourceRoot"
}

$projectFiles = @(Get-ChildItem -LiteralPath $sourceRoot -Filter '*.csproj' -File -Recurse)
if ($projectFiles.Count -eq 0) {
    throw "no package projects were found under $sourceRoot"
}

$packages = @()
foreach ($projectFile in $projectFiles) {
    try {
        [xml]$project = [System.IO.File]::ReadAllText($projectFile.FullName)
    }
    catch {
        throw "could not parse package project $($projectFile.FullName): $($_.Exception.Message)"
    }

    $isPackable = Get-XmlPropertyValue -Document $project -Name 'IsPackable' -ProjectPath $projectFile.FullName
    if ([string]::IsNullOrWhiteSpace($isPackable)) {
        $isPackable = 'true'
    }
    elseif ($isPackable -ine 'true' -and $isPackable -ine 'false') {
        throw "IsPackable must be true or false in $($projectFile.FullName)"
    }

    if ($isPackable -ieq 'false') {
        continue
    }

    $packageId = Get-XmlPropertyValue -Document $project -Name 'PackageId' -ProjectPath $projectFile.FullName
    if ([string]::IsNullOrWhiteSpace($packageId)) {
        throw "packable project has no PackageId: $($projectFile.FullName)"
    }

    $packages += [pscustomobject]@{
        Id = $packageId
        Path = $projectFile.FullName
        Authors = Get-XmlPropertyValue -Document $project -Name 'Authors' -ProjectPath $projectFile.FullName
        Description = Get-XmlPropertyValue -Document $project -Name 'Description' -ProjectPath $projectFile.FullName
        PackageTags = Get-XmlPropertyValue -Document $project -Name 'PackageTags' -ProjectPath $projectFile.FullName
        PackageProjectUrl = Get-XmlPropertyValue -Document $project -Name 'PackageProjectUrl' -ProjectPath $projectFile.FullName
        RepositoryUrl = Get-XmlPropertyValue -Document $project -Name 'RepositoryUrl' -ProjectPath $projectFile.FullName
        RepositoryType = Get-XmlPropertyValue -Document $project -Name 'RepositoryType' -ProjectPath $projectFile.FullName
        PackageType = Get-XmlPropertyValue -Document $project -Name 'PackageType' -ProjectPath $projectFile.FullName
        IsTool = Get-XmlPropertyValue -Document $project -Name 'IsTool' -ProjectPath $projectFile.FullName
    }
}

if ($packages.Count -eq 0) {
    throw "no packable package projects were found under $sourceRoot"
}

$packageIds = @($packages | ForEach-Object { $_.Id })
$idSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($packageId in $packageIds) {
    if (-not $idSet.Add($packageId)) {
        throw "more than one packable project declares package ID '$packageId'"
    }
}

if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    throw "website metadata manifest is missing: $manifestPath"
}

$manifestText = [System.IO.File]::ReadAllText($manifestPath)
try {
    $manifest = ConvertFrom-Json -InputObject $manifestText -ErrorAction Stop
}
catch {
    throw "website metadata manifest is not valid JSON: $($_.Exception.Message)"
}

if ($manifest -isnot [System.Management.Automation.PSCustomObject]) {
    throw 'website metadata manifest root must be a JSON object'
}

$manifestKeys = @($manifest.PSObject.Properties | ForEach-Object { $_.Name })
if ($manifestKeys.Count -ne 2 -or $manifestKeys -cnotcontains 'schemaVersion' -or $manifestKeys -cnotcontains 'packages') {
    throw 'website metadata manifest must contain only schemaVersion and packages'
}

if ((Get-JsonPropertyCount -Json $manifestText -Name 'schemaVersion') -ne 1 -or
    (Get-JsonPropertyCount -Json $manifestText -Name 'packages') -ne 1) {
    throw 'website metadata manifest contains duplicate top-level properties'
}

if (($manifest.schemaVersion -isnot [int] -and $manifest.schemaVersion -isnot [long]) -or $manifest.schemaVersion -ne 1) {
    throw 'website metadata manifest schemaVersion must be the number 1'
}

if ($manifest.packages -isnot [System.Management.Automation.PSCustomObject]) {
    throw 'website metadata manifest packages must be a JSON object'
}

$manifestPackageProperties = @($manifest.packages.PSObject.Properties)
if ($manifestPackageProperties.Count -ne $packages.Count) {
    throw "website manifest must contain exactly $($packages.Count) package entries"
}

if ((Get-JsonPropertyCount -Json $manifestText -Name 'visibility') -ne $packages.Count -or
    (Get-JsonPropertyCount -Json $manifestText -Name 'role') -ne $packages.Count) {
    throw 'website metadata manifest contains missing or duplicate classification properties'
}

$manifestPackageIds = @($manifestPackageProperties | ForEach-Object { $_.Name })
foreach ($manifestPackageId in $manifestPackageIds) {
    if ($packageIds -cnotcontains $manifestPackageId) {
        throw "website manifest names package '$manifestPackageId' that is not packable from src"
    }

    if ((Get-JsonPropertyCount -Json $manifestText -Name $manifestPackageId) -ne 1) {
        throw "website metadata manifest contains a duplicate package entry for '$manifestPackageId'"
    }
}

foreach ($package in $packages) {
    $entryProperties = @($manifestPackageProperties | Where-Object { $_.Name -ceq $package.Id })
    if ($entryProperties.Count -ne 1) {
        throw "website manifest is missing package '$($package.Id)'"
    }

    $entry = $entryProperties[0].Value
    if ($entry -isnot [System.Management.Automation.PSCustomObject]) {
        throw "website manifest entry for '$($package.Id)' must be a JSON object"
    }

    $entryKeys = @($entry.PSObject.Properties | ForEach-Object { $_.Name })
    if ($entryKeys.Count -ne 2 -or $entryKeys -cnotcontains 'visibility' -or $entryKeys -cnotcontains 'role') {
        throw "website manifest entry for '$($package.Id)' must contain only visibility and role"
    }

    $visibility = [string]$entry.visibility
    $role = [string]$entry.role
    if (@('public-product', 'internal-package') -cnotcontains $visibility) {
        throw "website manifest entry for '$($package.Id)' has an unsupported visibility"
    }
    if (@('primary', 'component') -cnotcontains $role) {
        throw "website manifest entry for '$($package.Id)' has an unsupported role"
    }

    $tags = @(([string]$package.PackageTags -split '[;\s]+') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $visibilityTags = @($tags | Where-Object { $_ -cmatch '^keelmatrix-(public-product|internal-package)$' })
    $roleTags = @($tags | Where-Object { $_ -cmatch '^keelmatrix-(primary|component)$' })
    if ($visibilityTags.Count -ne 1) {
        throw "packable package '$($package.Id)' must have exactly one lowercase website visibility sentinel"
    }
    if ($roleTags.Count -ne 1) {
        throw "packable package '$($package.Id)' must have exactly one lowercase website role sentinel"
    }

    $expectedVisibilityTag = if ($visibility -ceq 'public-product') { 'keelmatrix-public-product' } else { 'keelmatrix-internal-package' }
    $expectedRoleTag = if ($role -ceq 'primary') { 'keelmatrix-primary' } else { 'keelmatrix-component' }
    if ($visibilityTags[0] -cne $expectedVisibilityTag -or $roleTags[0] -cne $expectedRoleTag) {
        throw "package tags disagree with website manifest classification for '$($package.Id)'"
    }

    if ($package.Authors -cne 'KeelMatrix') {
        throw "packable package '$($package.Id)' must name KeelMatrix as its author"
    }
    if ([string]::IsNullOrWhiteSpace($package.Description)) {
        throw "packable package '$($package.Id)' has no description"
    }
    if ($package.PackageProjectUrl -cne $expectedRepositoryUrl -or
        $package.RepositoryUrl -cne $expectedRepositoryUrl -or
        $package.RepositoryType -cne 'git') {
        throw "packable package '$($package.Id)' must use the canonical KeelMatrix GitHub project and repository metadata"
    }
    if (-not [string]::IsNullOrWhiteSpace($package.PackageType) -and $package.PackageType -ine 'Dependency') {
        throw "packable package '$($package.Id)' must remain a Dependency package"
    }
    if (-not [string]::IsNullOrWhiteSpace($package.IsTool) -and $package.IsTool -ine 'false') {
        throw "packable package '$($package.Id)' must not be marked as a .NET tool"
    }

    $package | Add-Member -NotePropertyName Visibility -NotePropertyValue $visibility
    $package | Add-Member -NotePropertyName Role -NotePropertyValue $role
}

foreach ($family in @($packages | Group-Object -Property PackageProjectUrl)) {
    $publicPackages = @($family.Group | Where-Object { $_.Visibility -ceq 'public-product' })
    if ($publicPackages.Count -gt 0) {
        $primaryPackages = @($publicPackages | Where-Object { $_.Role -ceq 'primary' })
        if ($primaryPackages.Count -ne 1) {
            throw "public product family '$($family.Name)' must contain exactly one primary package"
        }
    }
}

Write-Host "website metadata passed: $($packages.Count) packable package(s); manifest, tags, and package metadata agree"
