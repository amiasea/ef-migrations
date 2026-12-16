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

        [Parameter(Mandatory = $true)]
        [string]$BuildConfiguration,

        [Parameter(Mandatory = $true)]
        [string]$Filter,

        [Parameter(Mandatory = $true)]
        [string]$OutputDir
    )

    $efTargetArgs = @("--project", $ProjectPath)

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

        $output = Join-Path $OutputDir "$name.bundle"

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

        dotnet tool restore @restoreArgs
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to restore .NET tools."
        }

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
            $globalPackagesOutput = dotnet nuget locals global-packages --list
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to locate the NuGet global packages directory."
            }

            $globalPackagesMatch = [regex]::Match(
                ($globalPackagesOutput -join "`n"),
                '(?m)^global-packages:\s*(.+)$')
            if (-not $globalPackagesMatch.Success) {
                throw "Could not parse the NuGet global packages directory."
            }
            $globalPackagesPath = $globalPackagesMatch.Groups[1].Value.Trim()

            foreach ($pkgSpec in $packages) {
                $parts = $pkgSpec.Trim() -split '=', 2
                if ($parts.Count -ne 2 -or [string]::IsNullOrWhiteSpace($parts[0]) -or [string]::IsNullOrWhiteSpace($parts[1])) {
                    throw "Invalid MigrationPackages entry '$pkgSpec'. Expected 'PackageId=Version'."
                }

                $packageId = $parts[0].Trim()
                $packageVersion = $parts[1].Trim()
                if ($packageId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
                    throw "Invalid NuGet package ID in MigrationPackages entry '$pkgSpec'."
                }

                $packageDir = Join-Path `
                    (Join-Path $globalPackagesPath $packageId.ToLowerInvariant()) `
                    $packageVersion.ToLowerInvariant()
                $packageBundleDir = Join-Path $packageDir "tools/ef-migrations"
                $restoreDir = Join-Path $tempRoot $packageId
                New-Item -ItemType Directory -Force -Path $restoreDir | Out-Null

                $restoreProject = Join-Path $restoreDir "MigrationPackageRestore.csproj"
                $packageIdXml = [System.Security.SecurityElement]::Escape($packageId)
                $packageVersionXml = [System.Security.SecurityElement]::Escape($packageVersion)
                @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net11.0</TargetFramework>
    <ManagePackageVersionsCentrally>false</ManagePackageVersionsCentrally>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="$packageIdXml" Version="$packageVersionXml" />
  </ItemGroup>
</Project>
"@ | Set-Content -Path $restoreProject -Encoding UTF8

                Write-Host "Restoring migration bundle package: $packageId ($packageVersion)"
                dotnet restore $restoreProject @restoreArgs
                if ($LASTEXITCODE -ne 0) {
                    throw "Restore failed for package: $packageId ($packageVersion)"
                }

                if (-not (Test-Path $packageBundleDir)) {
                    throw "Migration bundle files not found in package '$packageId' ($packageVersion): $packageBundleDir"
                }

                $packageBundles = @(
                    Get-ChildItem -Path $packageBundleDir -Filter "*.bundle" -File -Recurse |
                        Sort-Object FullName
                )
                if ($packageBundles.Count -eq 0) {
                    throw "Migration package '$packageId' ($packageVersion) contains no .bundle files."
                }

                foreach ($bundle in $packageBundles) {
                    $destination = Join-Path $BundleDirectory "$packageId-$($bundle.BaseName).bundle"
                    Copy-Item -LiteralPath $bundle.FullName -Destination $destination -Force
                    $totalMatchedContexts++
                    Write-Host "Staged migration bundle: $destination"
                }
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
