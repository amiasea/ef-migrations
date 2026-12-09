param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Debug",

    [string]$ContextFilter = ".*",

    [string]$NuGetConfig = "/run/config/NuGet.Config"
)

$ErrorActionPreference = "Stop"

$MigrationRoot = Split-Path -Parent $PSScriptRoot
$AggregatorProject = Join-Path $MigrationRoot "src/Amiasea.EntityFrameworkCore.Migrations/Amiasea.EntityFrameworkCore.Migrations.csproj"
$BundleDirectory = Join-Path $MigrationRoot "artifacts/bundles"

Write-Host "=== Amiasea EF Core Migrations Build Bundles Starting ==="
Write-Host "Configuration: $Configuration"
Write-Host "Mounted NuGet Config Exists ($NuGetConfig): $(Test-Path $NuGetConfig)"

$restoreArgs = @()
if (Test-Path $NuGetConfig) {
    $restoreArgs += @("--configfile", $NuGetConfig)
}

$msbuildProps = @(
    "-p:Configuration=$Configuration"
)

if ($Configuration -eq "Debug") {
    if ([string]::IsNullOrWhiteSpace($env:MigrationProjects)) {
        throw "MigrationProjects must be supplied when Configuration is Debug."
    }
    Write-Host "MigrationProjects: '$env:MigrationProjects'"
    $msbuildProps += "-p:MigrationProjects=$env:MigrationProjects"
}
elseif ($Configuration -eq "Release") {
    if ([string]::IsNullOrWhiteSpace($env:MigrationPackages)) {
        throw "MigrationPackages must be supplied when Configuration is Release."
    }
    Write-Host "MigrationPackages: '$env:MigrationPackages'"
    $msbuildProps += "-p:MigrationPackages=$env:MigrationPackages"
}

Push-Location $MigrationRoot

try {
    dotnet tool restore @restoreArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to restore .NET tools."
    }

    if (-not (Test-Path $AggregatorProject)) {
        throw "Aggregator project not found: $AggregatorProject"
    }

    Write-Host "Restoring aggregator project: $AggregatorProject ($Configuration)"
    dotnet restore $AggregatorProject @restoreArgs @msbuildProps
    if ($LASTEXITCODE -ne 0) {
        throw "Restore failed: $AggregatorProject"
    }

    Write-Host "Building aggregator project: $AggregatorProject ($Configuration)"
    dotnet build $AggregatorProject --no-restore @msbuildProps
    if ($LASTEXITCODE -ne 0) {
        throw "Build failed: $AggregatorProject"
    }

    # Discover all DbContext types referenced by the aggregator
    $rawJson = dotnet ef dbcontext list `
        --project $AggregatorProject `
        --configuration $Configuration `
        --no-build `
        --json

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to list DbContext types."
    }

    Write-Host "DbContext discovery output:"
    $rawJson | ForEach-Object { Write-Host $_ }

    # Strip any non-JSON EF banner lines before parsing
    $jsonStart = ($rawJson | Select-String -Pattern '^\s*\[' | Select-Object -First 1).LineNumber
    $contexts = @(
        ($rawJson | Select-Object -Skip ($jsonStart - 1) | Out-String | ConvertFrom-Json) |
        Where-Object { $_.fullName -match $ContextFilter }
    )

    if ($contexts.Count -eq 0) {
        throw "No DbContext types matched filter '$ContextFilter'."
    }

    if (Test-Path $BundleDirectory) {
        Remove-Item $BundleDirectory -Recurse -Force
    }

    New-Item -ItemType Directory -Force -Path $BundleDirectory | Out-Null

    foreach ($context in $contexts) {
        $fullName = $context.fullName
        $name = $context.name

        Write-Host "Processing DbContext: $fullName"

        dotnet ef migrations has-pending-model-changes `
            --project $AggregatorProject `
            --context $fullName `
            --configuration $Configuration `
            --no-build

        if ($LASTEXITCODE -ne 0) {
            throw "Migration model check failed: $fullName"
        }

        $output = Join-Path $BundleDirectory $name

        dotnet ef migrations bundle `
            --project $AggregatorProject `
            --context $fullName `
            --output $output `
            --configuration $Configuration `
            --no-build `
            --self-contained `
            --target-runtime linux-x64 `
            --verbose

        if ($LASTEXITCODE -ne 0) {
            throw "Migration bundle failed: $fullName"
        }
    }
}
finally {
    Pop-Location
}