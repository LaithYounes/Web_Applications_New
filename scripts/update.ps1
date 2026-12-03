#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$SkipPull,
    [string]$FromCommit,
    [switch]$EnablePullHook,
    [switch]$PlanOnly
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot

function Invoke-Checked {
    param([string]$Program, [string[]]$CommandArguments)
    & $Program @CommandArguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program $($CommandArguments -join ' ') failed (exit $LASTEXITCODE)."
    }
}

function Invoke-Compose {
    Invoke-Checked docker (@('compose') + $args) | Out-Host
}

function Get-ComposeServices {
    param([string[]]$Options)
    $model = Invoke-Checked docker (@('compose') + $Options + @('config', '--format', 'json')) | Out-String | ConvertFrom-Json
    $services = @{}
    foreach ($service in $model.services.PSObject.Properties) {
        $services[$service.Name] = ConvertTo-Json -InputObject $service.Value -Depth 100 -Compress
    }
    return $services
}

function Install-PullHook {
    $branch = Invoke-Checked git @('symbolic-ref', '--quiet', '--short', 'HEAD')
    if (git config --get core.hooksPath) {
        throw 'This clone uses a custom Git hooks directory. Continue using update.cmd for pull and update.'
    }
    $hookPath = Invoke-Checked git @('rev-parse', '--path-format=absolute', '--git-path', 'hooks/post-merge')
    $hookSource = Join-Path $PSScriptRoot 'post-merge'
    if ((Test-Path -LiteralPath $hookPath) -and
        ((Get-Content -Raw -LiteralPath $hookPath) -cne (Get-Content -Raw -LiteralPath $hookSource))) {
        throw 'A post-merge hook already exists. Continue using update.cmd for pull and update.'
    }
    New-Item -ItemType Directory -Path (Split-Path -Parent $hookPath) -Force | Out-Null
    # Git for Windows runs this hook in sh, which requires LF and no BOM.
    $hook = (Get-Content -Raw -LiteralPath $hookSource).Replace("`r`n", "`n")
    [IO.File]::WriteAllText($hookPath, $hook)
    [IO.File]::WriteAllText("$statePath.hook", $branch)
    Write-Host 'Automatic updates enabled for this checkout. Use git pull --ff-only.'
}

Push-Location -LiteralPath $projectRoot
try {
    if ($PlanOnly -and -not $SkipPull) { throw 'Use -PlanOnly with -SkipPull.' }
    if (-not (Test-Path -LiteralPath 'main-app/laravel/.env')) {
        throw 'Complete the first-time setup in README.md before using this updater.'
    }
    if (Invoke-Checked git @('status', '--porcelain', '--untracked-files=no')) {
        throw 'Preserve your tracked local changes before updating.'
    }

    $statePath = Invoke-Checked git @('rev-parse', '--path-format=absolute', '--git-path', 'ecommerce-docker-revision')
    if (Test-Path -LiteralPath $statePath) {
        $base = (Get-Content -Raw -LiteralPath $statePath).Trim()
    } elseif ($FromCommit) {
        $base = Invoke-Checked git @('rev-parse', '--verify', "$FromCommit^{commit}")
    } elseif ($SkipPull) {
        throw 'Pass -FromCommit with the revision installed in Docker before the pull.'
    } else {
        $base = Invoke-Checked git @('rev-parse', 'HEAD')
    }

    if (-not $PlanOnly -and -not (Test-Path -LiteralPath $statePath)) {
        [IO.File]::WriteAllText($statePath, $base)
    }
    if (-not $SkipPull) {
        $previousSkipHook = $env:ECOMMERCE_SKIP_PULL_HOOK
        try {
            $env:ECOMMERCE_SKIP_PULL_HOOK = '1'
            Invoke-Checked git @('pull', '--ff-only') | Out-Host
        } finally {
            $env:ECOMMERCE_SKIP_PULL_HOOK = $previousSkipHook
        }
    }

    $head = Invoke-Checked git @('rev-parse', 'HEAD')
    Invoke-Checked git @('merge-base', '--is-ancestor', $base, $head)
    $paths = @(Invoke-Checked git @('diff', '--name-only', '--no-renames', $base, $head))
    $build = @()
    $up = @()
    $reload = @()
    $phpServices = @('app', 'checkout-recovery', 'notification-worker', 'order-email-worker', 'reverb')

    if ($paths -contains 'docker-compose.yml') {
        $previousFile = [IO.Path]::GetTempFileName()
        try {
            $previousYaml = Invoke-Checked git @('show', "${base}:docker-compose.yml")
            [IO.File]::WriteAllLines($previousFile, [string[]]$previousYaml)
            $options = @('--project-directory', $projectRoot, '-f', $previousFile)
            foreach ($override in @('docker-compose.override.yml', 'docker-compose.override.yaml')) {
                if (Test-Path -LiteralPath $override) {
                    $options += @('-f', $override)
                    break
                }
            }
            $old = Get-ComposeServices $options
            $new = Get-ComposeServices
        } finally {
            Remove-Item -LiteralPath $previousFile
        }
        $removed = @($old.Keys | Where-Object { -not $new.ContainsKey($_) })
        if ($removed.Count) { throw "Resolve removed Compose services before updating: $($removed -join ', ')." }
        $up += @($new.Keys | Sort-Object | Where-Object { $new[$_] -cne $old[$_] })
    }

    $composer = [bool]($paths -match '^main-app/laravel/composer\.(json|lock)$')
    $migrations = [bool]($paths -match '^main-app/laravel/database/migrations/')
    $phpRuntime = $paths -match '^main-app/laravel/(Dockerfile$|docker/)'
    $phpBootstrap = $composer -or ($paths -match '^main-app/laravel/(bootstrap/|config/|app/(Providers|Support)/)')
    $rabbitSetup = 'prometheus' -in $up -or ($paths -match '^main-app/laravel/app/(Console/Commands/SetupRabbitMq\.php$|Modules/Notifications/Services/RabbitMqPublisher\.php$)')

    if ($phpRuntime) {
        $build += 'app'
        $up += $phpServices
    }
    if ($paths -match '^(inventory-service/(Dockerfile$|pom\.xml$|src/)|proto/)') {
        $build += 'inventory-service'
        $up += 'inventory-service'
    }
    if ($phpBootstrap) { $reload += $phpServices | Where-Object { $_ -ne 'app' } }
    if ($paths -match '^main-app/laravel/(routes/console\.php$|app/Console/Commands/(PublishOrderEmails|RecoverCheckouts)\.php$|app/Modules/(Orders|Inventory)/)') { $reload += 'checkout-recovery' }
    if ($paths -match '^main-app/laravel/app/(Jobs/|Modules/Notifications/)') { $reload += 'notification-worker' }
    if ($paths -match '^main-app/laravel/app/(Console/Commands/ConsumeOrderEmails\.php$|Modules/Notifications/)') { $reload += 'order-email-worker' }

    if ($paths -match '^nginx/') { $reload += 'nginx' }
    if ($paths -match '^prometheus/') { $reload += 'prometheus' }
    if ($paths -match '^grafana/') { $reload += 'grafana' }

    $up = @($up | Sort-Object -Unique)
    $reload = @($reload | Sort-Object -Unique | Where-Object { $_ -notin $up })
    $pause = @()
    if ($composer -or $migrations) {
        $pause = @($phpServices | Where-Object { $_ -eq 'app' -or $_ -in $reload -or $_ -in $up })
        $up = @(($up + $pause) | Sort-Object -Unique)
        $reload = @($reload | Where-Object { $_ -notin $pause })
    }

    Write-Host "Compose build: $($build -join ', ')"
    Write-Host "Compose up: $($up -join ', ')"
    Write-Host "Compose restart: $($reload -join ', ')"
    Write-Host "PHP dependency install: $composer; database migrations: $migrations; RabbitMQ queue setup: $([bool]$rabbitSetup)"
    if ($PlanOnly) { return }

    if ($build.Count -or $up.Count -or $reload.Count -or $rabbitSetup) {
        Invoke-Compose config --quiet
        Invoke-Checked docker @('info', '--format', '{{.ServerVersion}}') | Out-Host
        if ($build.Count) { Invoke-Compose build @build }

        # Bring up changed infrastructure before running one-off application jobs.
        $early = @($up | Where-Object { $_ -in @('mysql', 'inventory-db', 'rabbitmq', 'inventory-service') })
        if ($early.Count) { Invoke-Compose up -d --no-deps --no-build --wait --wait-timeout 120 @early }
        if ($pause.Count) { Invoke-Compose stop @pause }

        if ($composer) {
            # The named vendor volume survives image rebuilds.
            Invoke-Compose run --rm --no-deps -T -e COMPOSER_ALLOW_SUPERUSER=1 app composer install --no-interaction --prefer-dist
        }
        if ($composer -or $migrations -or $phpBootstrap -or $phpRuntime) {
            Invoke-Compose run --rm --no-deps -T app php artisan config:clear
        }
        if ('inventory-service' -in $early -or $migrations) {
            $inventoryProbe = @'
require 'vendor/autoload.php';
$app = require 'bootstrap/app.php';
$app->make(\Illuminate\Contracts\Console\Kernel::class)->bootstrap();
for ($attempt = 0; $attempt < 30; $attempt++) {
    try {
        app(\App\Modules\Inventory\Services\InventoryGrpcClient::class)->getStock(1);
        echo 'Inventory gRPC is ready.' . PHP_EOL;
        exit(0);
    } catch (\Throwable $error) {
        sleep(2);
    }
}
fwrite(STDERR, 'Inventory readiness failed. Inspect docker compose logs inventory-service.' . PHP_EOL);
exit(1);
'@
            Invoke-Compose run --rm --no-deps -T app php -r $inventoryProbe
        }
        if ($migrations) {
            Invoke-Compose run --rm --no-deps -T app php artisan migrate --force
        }
        if ($rabbitSetup) {
            Invoke-Compose run --rm --no-deps -T app php artisan rabbitmq:setup
        }

        $remaining = @($up | Where-Object { $_ -notin $early })
        if ($remaining.Count) { Invoke-Compose up -d --no-deps --no-build --wait --wait-timeout 120 @remaining }
        if ($reload.Count) { Invoke-Compose restart --no-deps @reload }
    }

    [IO.File]::WriteAllText($statePath, $head)
    Write-Host 'Update completed.' -ForegroundColor Green
    if ($EnablePullHook) { Install-PullHook }
} catch {
    Write-Host "Update failed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Resolve the error and run update.cmd -SkipPull again to retry the pending Docker update.'
    exit 1
} finally {
    Pop-Location
}
