using Microsoft.EntityFrameworkCore.Design;
using Microsoft.EntityFrameworkCore.Migrations.Design;
using Microsoft.Extensions.DependencyInjection;

namespace Amiasea.EntityFrameworkCore.Migrations.Design;

public sealed class MigrationDesignTimeServices : IDesignTimeServices
{
    public void ConfigureDesignTimeServices(IServiceCollection services)
    {
        services.AddSingleton<
            IMigrationsCodeGenerator,
            QualifiedCSharpMigrationsGenerator>();
    }
}