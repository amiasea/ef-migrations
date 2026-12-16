param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Debug",

    [string]$ContextFilter = ".*",

    [string]$NuGetConfig = "/run/config/NuGet.Config"
)

$ErrorActionPreference = "Stop"

$MigrationRoot = Split-Path -Parent $PSScriptRoot
$BundleDirectory = Join-Path $MigrationRoot "artifacts/bundles"

Write-Host "=== Amiasea EF Core Migrations Build Bundles Starting ==="
Write-Host "Configuration: $Configuration"
Write-Host "Mounted NuGet Config Exists ($NuGetConfig): $(Test-Path $NuGetConfig)"

$restoreArgs = @()
if (Test-Path $NuGetConfig) {
    $restoreArgs += @("--configfile", $NuGetConfig)
}

function Invoke-BundleGeneration {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectPath,

        [string]$AssemblyPath,

        [Parameter(Mandatory = $true)]
        [string]$BuildConfiguration,

        [Parameter(Mandatory = $true)]
        [string]$Filter,

        [Parameter(Mandatory = $true)]
        [string]$OutputDir
    )

    $efTargetArgs = @("--project", $ProjectPath)
    if (-not [string]::IsNullOrWhiteSpace($AssemblyPath)) {
        $efTargetArgs += @("--assembly", $AssemblyPath)
    }

    $rawJson = dotnet ef dbcontext list `
        @efTargetArgs `
        --configuration $BuildConfiguration `
        --no-build `
        --json

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to list DbContext types for '$ProjectPath'."
    }

    Write-Host "DbContext discovery output for '$ProjectPath':"
    $rawJson | ForEach-Object { Write-Host $_ }

    $jsonStartLine = $rawJson | Select-String -Pattern '^\s*\[' | Select-Object -First 1
    if ($null -eq $jsonStartLine) {
        return 0
    }

    $contexts = @(
        ($rawJson | Select-Object -Skip ($jsonStartLine.LineNumber - 1) | Out-String | ConvertFrom-Json) |
        Where-Object { $_.fullName -match $Filter }
    )

    foreach ($context in $contexts) {
        $fullName = $context.fullName
        $name = $context.name

        Write-Host "Processing DbContext: $fullName"

        dotnet ef migrations has-pending-model-changes `
            @efTargetArgs `
            --context $fullName `
            --configuration $BuildConfiguration `
            --no-build

        if ($LASTEXITCODE -ne 0) {
            throw "Migration model check failed: $fullName"
        }

        $output = Join-Path $OutputDir $name

        dotnet ef migrations bundle `
            @efTargetArgs `
            --context $fullName `
            --output $output `
            --configuration $BuildConfiguration `
            --no-build `
            --self-contained `
            --target-runtime linux-x64 `
            --verbose

        if ($LASTEXITCODE -ne 0) {
            throw "Migration bundle failed: $fullName"
        }
    }

    return $contexts.Count
}

Push-Location $MigrationRoot

try {
    dotnet tool restore @restoreArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to restore .NET tools."
    }

    if (Test-Path $BundleDirectory) {
        Remove-Item $BundleDirectory -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $BundleDirectory | Out-Null

    $totalMatchedContexts = 0

    if ($Configuration -eq "Debug") {
        if ([string]::IsNullOrWhiteSpace($env:MigrationProjects)) {
            throw "MigrationProjects must be supplied when Configuration is Debug."
        }

        Write-Host "MigrationProjects: '$env:MigrationProjects'"
        $projects = @($env:MigrationProjects -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

        foreach ($project in $projects) {
            $projectPath = $project.Trim()
            if (-not (Test-Path $projectPath)) {
                throw "Migration project not found: $projectPath"
            }

            Write-Host "Restoring migration project: $projectPath ($Configuration)"
            dotnet restore $projectPath @restoreArgs
            if ($LASTEXITCODE -ne 0) {
                throw "Restore failed: $projectPath"
            }

            Write-Host "Building migration project: $projectPath ($Configuration)"
            dotnet build $projectPath --configuration $Configuration --no-restore
            if ($LASTEXITCODE -ne 0) {
                throw "Build failed: $projectPath"
            }

            $matched = Invoke-BundleGeneration `
                -ProjectPath $projectPath `
                -BuildConfiguration $Configuration `
                -Filter $ContextFilter `
                -OutputDir $BundleDirectory

            $totalMatchedContexts += $matched
        }
    }
    elseif ($Configuration -eq "Release") {
        if ([string]::IsNullOrWhiteSpace($env:MigrationPackages)) {
            throw "MigrationPackages must be supplied when Configuration is Release."
        }

        Write-Host "MigrationPackages: '$env:MigrationPackages'"
        $packages = @($env:MigrationPackages -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("ef-pkg-harness-" + [Guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null

        try {
            foreach ($pkgSpec in $packages) {
                $parts = $pkgSpec.Trim() -split '=', 2
                if ($parts.Count -ne 2 -or [string]::IsNullOrWhiteSpace($parts[0]) -or [string]::IsNullOrWhiteSpace($parts[1])) {
                    throw "Invalid MigrationPackages entry '$pkgSpec'. Expected 'PackageId=Version'."
                }

                $packageId = $parts[0].Trim()
                $packageVersion = $parts[1].Trim()
                $harnessDir = Join-Path $tempRoot $packageId
                New-Item -ItemType Directory -Force -Path $harnessDir | Out-Null

                $harnessProj = Join-Path $harnessDir "MigrationPackageHarness.csproj"
                @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net11.0</TargetFramework>
    <ImplicitUsings>enable</ImplicitUsings>
    <Nullable>enable</Nullable>
    <CopyLocalLockFileAssemblies>true</CopyLocalLockFileAssemblies>
    <ManagePackageVersionsCentrally>false</ManagePackageVersionsCentrally>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="$packageId" Version="$packageVersion" />
    <PackageReference Include="Microsoft.EntityFrameworkCore.Design" Version="11.0.0" />
  </ItemGroup>
</Project>
"@ | Set-Content -Path $harnessProj -Encoding UTF8

                Write-Host "Restoring migration package harness: $packageId ($packageVersion)"
                dotnet restore $harnessProj @restoreArgs
                if ($LASTEXITCODE -ne 0) {
                    throw "Restore failed for package: $packageId ($packageVersion)"
                }

                Write-Host "Building migration package harness: $packageId ($packageVersion)"
                dotnet build $harnessProj --configuration $Configuration --no-restore
                if ($LASTEXITCODE -ne 0) {
                    throw "Build failed for package: $packageId ($packageVersion)"
                }

                $pkgAssemblyPath = Join-Path $harnessDir "bin/$Configuration/net11.0/$packageId.dll"
                if (-not (Test-Path $pkgAssemblyPath)) {
                    throw "Expected migration package assembly not found at: $pkgAssemblyPath"
                }

                $matched = Invoke-BundleGeneration `
                    -ProjectPath $harnessProj `
                    -AssemblyPath $pkgAssemblyPath `
                    -BuildConfiguration $Configuration `
                    -Filter $ContextFilter `
                    -OutputDir $BundleDirectory

                $totalMatchedContexts += $matched
            }
        }
        finally {
            if (Test-Path $tempRoot) {
                Remove-Item $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    if ($totalMatchedContexts -eq 0) {
        throw "No DbContext types matched filter '$ContextFilter'."
    }
}
finally {
    Pop-Location
}
