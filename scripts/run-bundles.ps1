$ErrorActionPreference = "Stop"

$connectionString = $env:SQL_CONNECTION_STRING

if ([string]::IsNullOrWhiteSpace($connectionString)) {
    throw "SQL_CONNECTION_STRING is required."
}

$bundlesPath = "/app/bundles"

if (-not (Test-Path $bundlesPath)) {
    throw "Bundles directory not found: $bundlesPath"
}

$bundles = @(
    Get-ChildItem -Path $bundlesPath -File |
        Sort-Object Name
)

if ($bundles.Count -eq 0) {
    throw "No migration bundles found in $bundlesPath."
}

$processes = foreach ($bundle in $bundles) {
    Write-Host "Starting migration bundle: $($bundle.Name)"

    # Ensure executable permission on Linux
    chmod +x $bundle.FullName

    [PSCustomObject]@{
        Name    = $bundle.Name
        Process = Start-Process `
            -FilePath $bundle.FullName `
            -ArgumentList @("--connection", $connectionString) `
            -NoNewWindow `
            -PassThru
    }
}

$failed = @()

foreach ($entry in $processes) {
    $entry.Process.WaitForExit()
    $exitCode = $entry.Process.ExitCode
    $entry.Process.Dispose()

    if ($exitCode -ne 0) {
        Write-Error "Migration bundle '$($entry.Name)' failed with exit code $exitCode."
        $failed += $entry.Name
    }
    else {
        Write-Host "Migration bundle '$($entry.Name)' completed successfully."
    }
}

if ($failed.Count -gt 0) {
    throw "Failed migration bundle(s): $($failed -join ', ')"
}
