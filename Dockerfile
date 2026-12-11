# Stage 1: Clean tooling shell (published as -source and used as base for dev/release builds)
FROM mcr.microsoft.com/dotnet/sdk:11.0-resolute AS source

WORKDIR /app

COPY .config/ ./.config/
COPY scripts/ ./scripts/

RUN dotnet tool restore

ENTRYPOINT ["pwsh", "-NoLogo", "-NoProfile", "-File", "/app/scripts/run-bundles.ps1"]
