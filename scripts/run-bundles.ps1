$ErrorActionPreference = "Stop"

$connectionString = $env:SQL_CONNECTION_STRING

if ([string]::IsNullOrWhiteSpace($connectionString)) {
    throw "SQL_CONNECTION_STRING is required."
}

$bundlesPath = if (Test-Path "/app/bundles") {
    "/app/bundles"
}
elseif (Test-Path "/app/artifacts/bundles") {
    "/app/artifacts/bundles"
}
else {
    throw "Bundles directory not found in /app/bundles or /app/artifacts/bundles."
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

    $psi = [System.Diagnostics.ProcessStartInfo]::new($bundle.FullName)
    $psi.ArgumentList.Add("--connection")
    $psi.ArgumentList.Add($connectionString)
    $psi.UseShellExecute = $false

    [PSCustomObject]@{
        Name    = $bundle.Name
        Process = [System.Diagnostics.Process]::Start($psi)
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