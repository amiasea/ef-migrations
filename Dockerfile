# Stage 1: Clean source & tooling shell (can be tagged, published, and run as a migration generator CLI)
FROM mcr.microsoft.com/dotnet/sdk:11.0-resolute AS source

WORKDIR /app

COPY .config/ ./.config/
COPY src/ ./src/
COPY scripts/ ./scripts/

RUN dotnet tool restore

ENTRYPOINT ["pwsh", "-NoLogo", "-NoProfile", "-File", "/app/scripts/add-migration.ps1"]

# Stage 2a (Local Dev): Bind-mount local repos and build from MigrationProjects
FROM source AS dev

ARG MigrationProjects=""
ENV MigrationProjects=${MigrationProjects}

RUN --mount=type=bind,from=external,target=/external,readonly \
    pwsh -NoLogo -NoProfile -File /app/scripts/build-bundles.ps1 -Configuration Debug && \
    chmod +x /app/artifacts/bundles/* && \
    mkdir -p /app/bundles && \
    mv /app/artifacts/bundles/* /app/bundles/ && \
    rm -rf /app/artifacts /app/src/Amiasea.EntityFrameworkCore.Migrations/bin /app/src/Amiasea.EntityFrameworkCore.Migrations/obj

ENTRYPOINT ["pwsh", "-NoLogo", "-NoProfile", "-File", "/app/scripts/run-bundles.ps1"]

# Stage 2b (Release): Mount nuget.config secret and build from MigrationPackages
FROM source AS release

ARG MigrationPackages=""
ENV MigrationPackages=${MigrationPackages}

RUN --mount=type=secret,id=nuget_config,target=/app/nuget.config \
    pwsh -NoLogo -NoProfile -File /app/scripts/build-bundles.ps1 -Configuration Release && \
    chmod +x /app/artifacts/bundles/* && \
    mkdir -p /app/bundles && \
    mv /app/artifacts/bundles/* /app/bundles/ && \
    rm -rf /app/artifacts /app/src/Amiasea.EntityFrameworkCore.Migrations/bin /app/src/Amiasea.EntityFrameworkCore.Migrations/obj

ENTRYPOINT ["pwsh", "-NoLogo", "-NoProfile", "-File", "/app/scripts/run-bundles.ps1"]
