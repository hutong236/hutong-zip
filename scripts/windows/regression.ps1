param(
    [Parameter(Mandatory = $true)][string]$ZipArchive,
    [Parameter(Mandatory = $false)][string]$SevenZipArchive,
    [ValidateSet("explorer", "7zip", "all")][string]$Tool = "all",
    [string]$WorkRoot = "$env:TEMP\hutong-zip-win-regression"
)

$ErrorActionPreference = "Stop"

function Assert-NoMetadataArtifacts {
    param([string]$Path)

    $hits = Get-ChildItem -Path $Path -Recurse -Force | Where-Object {
        $_.Name -eq ".DS_Store" -or $_.Name -like "._*" -or $_.FullName -match "__MACOSX"
    }

    if ($hits.Count -gt 0) {
        Write-Error "Found macOS metadata artifacts:`n$($hits | ForEach-Object FullName | Out-String)"
    }
}

function Run-ExplorerValidation {
    param([string]$ArchivePath, [string]$OutDir)

    if (-not (Test-Path $ArchivePath)) {
        throw "Zip archive missing: $ArchivePath"
    }

    if (Test-Path $OutDir) {
        Remove-Item -Path $OutDir -Recurse -Force
    }
    New-Item -Path $OutDir -ItemType Directory | Out-Null

    Expand-Archive -Path $ArchivePath -DestinationPath $OutDir -Force
    Assert-NoMetadataArtifacts -Path $OutDir
    Write-Host "[PASS] Explorer extraction validation: $ArchivePath"
}

function Run-SevenZipValidation {
    param([string]$ArchivePath, [string]$OutDir)

    if (-not (Get-Command 7z -ErrorAction SilentlyContinue)) {
        throw "7z command not found. Install 7-Zip first."
    }
    if (-not (Test-Path $ArchivePath)) {
        throw "Archive missing: $ArchivePath"
    }

    if (Test-Path $OutDir) {
        Remove-Item -Path $OutDir -Recurse -Force
    }
    New-Item -Path $OutDir -ItemType Directory | Out-Null

    & 7z x $ArchivePath "-o$OutDir" -y | Out-Null
    Assert-NoMetadataArtifacts -Path $OutDir
    Write-Host "[PASS] 7-Zip extraction validation: $ArchivePath"
}

Write-Host "Windows version: $([Environment]::OSVersion.VersionString)"
Write-Host "Work root: $WorkRoot"

if (Test-Path $WorkRoot) {
    Remove-Item -Path $WorkRoot -Recurse -Force
}
New-Item -Path $WorkRoot -ItemType Directory | Out-Null

if ($Tool -eq "explorer" -or $Tool -eq "all") {
    Run-ExplorerValidation -ArchivePath $ZipArchive -OutDir "$WorkRoot\explorer"
}

if ($Tool -eq "7zip" -or $Tool -eq "all") {
    Run-SevenZipValidation -ArchivePath $ZipArchive -OutDir "$WorkRoot\7zip-zip"
    if ($SevenZipArchive) {
        Run-SevenZipValidation -ArchivePath $SevenZipArchive -OutDir "$WorkRoot\7zip-7z"
    }
}

Write-Host "Windows regression checks passed."
