# Stage 1: Clean tooling shell (published as -source and used as base for dev/release builds)
FROM mcr.microsoft.com/dotnet/sdk:11.0-resolute AS source

WORKDIR /app

COPY .config/ ./.config/
COPY scripts/ ./scripts/

RUN dotnet tool restore

ENTRYPOINT ["pwsh", "-NoLogo", "-NoProfile"]

# Stage 2a (Local Dev): Bind-mount local repos and build from MigrationProjects
FROM source AS dev

ARG MigrationProjects=""
ENV MigrationProjects=${MigrationProjects}

RUN --mount=type=bind,from=external,target=/external,readonly \
    pwsh -NoLogo -NoProfile -File /app/scripts/build-bundles.ps1 -Configuration Debug && \
    chmod +x /app/artifacts/bundles/* && \
    mkdir -p /app/bundles && \
    mv /app/artifacts/bundles/* /app/bundles/ && \
    rm -rf /app/artifacts

ENTRYPOINT ["pwsh", "-NoLogo", "-NoProfile", "-File", "/app/scripts/run-bundles.ps1"]

# Stage 2b (Release): Build from MigrationPackages
FROM source AS release

ARG MigrationPackages=""
ENV MigrationPackages=${MigrationPackages}

RUN pwsh -NoLogo -NoProfile -File /app/scripts/build-bundles.ps1 -Configuration Release && \
    chmod +x /app/artifacts/bundles/* && \
    mkdir -p /app/bundles && \
    mv /app/artifacts/bundles/* /app/bundles/ && \
    rm -rf /app/artifacts

ENTRYPOINT ["pwsh", "-NoLogo", "-NoProfile", "-File", "/app/scripts/run-bundles.ps1"]
