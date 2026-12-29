param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration
)

$ErrorActionPreference = "Stop"

$connectionString = $env:SQL_CONNECTION_STRING
if ([string]::IsNullOrWhiteSpace($connectionString)) {
    throw "SQL_CONNECTION_STRING is required."
}

$hasProjects = -not [string]::IsNullOrWhiteSpace($env:MigrationProjects)
$hasPackages = -not [string]::IsNullOrWhiteSpace($env:MigrationPackages)

if ($hasProjects -and $hasPackages) {
    throw "MigrationProjects and MigrationPackages cannot both be set."
}

# Infer Configuration if not passed via CLI or $env:Configuration
if ([string]::IsNullOrWhiteSpace($Configuration)) {
    if (-not [string]::IsNullOrWhiteSpace($env:Configuration)) {
        $Configuration = $env:Configuration
    }
    elseif ($hasProjects) {
        $Configuration = "Debug"
    }
    elseif ($hasPackages) {
        $Configuration = "Release"
    }
    else {
        throw "Either MigrationProjects or MigrationPackages must be set."
    }
}

& "$PSScriptRoot/build-bundles.ps1" -Configuration $Configuration
if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {
    throw "build-bundles.ps1 failed with exit code $LASTEXITCODE."
}

$bundlesPath = "/app/artifacts/bundles"
if (-not (Test-Path $bundlesPath)) {
    throw "Bundles directory not found at $bundlesPath."
}

$bundles = @(
    Get-ChildItem -Path $bundlesPath -Filter "*.bundle" -File |
        Sort-Object Name
)

if ($bundles.Count -eq 0) {
    throw "No migration bundles found in $bundlesPath."
}

$processes = foreach ($bundle in $bundles) {
    Write-Host "Starting migration bundle: $($bundle.Name)"

    chmod +x $bundle.FullName

    $psi = [System.Diagnostics.ProcessStartInfo]::new($bundle.FullName)
    $psi.ArgumentList.Add("--connection")
    $psi.ArgumentList.Add($connectionString)
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    $process = [System.Diagnostics.Process]::Start($psi)
    [PSCustomObject]@{
        Name       = $bundle.Name
        Process    = $process
        OutputTask = $process.StandardOutput.ReadToEndAsync()
        ErrorTask  = $process.StandardError.ReadToEndAsync()
    }
}

$failed = @()

foreach ($entry in $processes) {
    $entry.Process.WaitForExit()
    $exitCode = $entry.Process.ExitCode
    $output = $entry.OutputTask.GetAwaiter().GetResult()
    $errorOutput = $entry.ErrorTask.GetAwaiter().GetResult()
    $entry.Process.Dispose()

    if ($exitCode -ne 0) {
        if (-not [string]::IsNullOrWhiteSpace($output)) {
            Write-Host $output
        }
        if (-not [string]::IsNullOrWhiteSpace($errorOutput)) {
            Write-Error $errorOutput -ErrorAction Continue
        }
        Write-Error "Migration bundle '$($entry.Name)' failed with exit code $exitCode." -ErrorAction Continue
        $failed += $entry.Name
    }
    else {
        Write-Host "Migration bundle '$($entry.Name)' completed successfully."
    }
}

if ($failed.Count -gt 0) {
    throw "Failed migration bundle(s): $($failed -join ', ')"
}
