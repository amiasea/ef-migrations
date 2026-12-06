param(
    [Parameter(Mandatory = $true)]
    [string]$Name,

    [Parameter(Mandatory = $true)]
    [string]$Project,

    [string]$Context
)

$ErrorActionPreference = "Stop"

$MigrationRoot = Split-Path -Parent $PSScriptRoot
$StartupProject = Join-Path $MigrationRoot "src/Amiasea.EntityFrameworkCore.Migrations/Amiasea.EntityFrameworkCore.Migrations.csproj"

# Resolve relative paths against /external when mounted
$ResolvedProject = if ([System.IO.Path]::IsPathRooted($Project)) {
    $Project
} else {
    Join-Path "/external" $Project
}

if (-not (Test-Path $ResolvedProject)) {
    throw "Migration project not found: $ResolvedProject"
}

$env:MigrationProjects = $ResolvedProject

Push-Location $MigrationRoot
try {
    $efArgs = @(
        "ef", "migrations", "add", $Name,
        "--project", $ResolvedProject,
        "--startup-project", $StartupProject
    )

    if (-not [string]::IsNullOrWhiteSpace($Context)) {
        $efArgs += @("--context", $Context)
    }

    & dotnet @efArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to generate migration '$Name'."
    }
}
finally {
    Pop-Location
}
