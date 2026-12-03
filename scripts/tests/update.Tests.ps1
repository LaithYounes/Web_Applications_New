#Requires -Version 5.1
# Real Git and Compose config, with all Docker runtime operations mocked.
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('ecommerce-updater-tests-' + [guid]::NewGuid().ToString('N'))
$checkout = Join-Path $testRoot 'checkout'
$origin = Join-Path $testRoot 'origin'
$base = '5d6007c'
$global:EcommerceUpdateTestCommands = [Collections.Generic.List[string]]::new()
$global:EcommerceUpdateTestFailure = $false
$global:EcommerceUpdateTestDocker = (Get-Command docker.exe -CommandType Application).Source

function Assert-That {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function docker {
    if ('config' -in $args) {
        & $global:EcommerceUpdateTestDocker @args
        return
    }
    $command = $args -join ' '
    $global:EcommerceUpdateTestCommands.Add($command)
    $global:LASTEXITCODE = 0
    if ($global:EcommerceUpdateTestFailure -and $command -like '*artisan migrate --force') {
        $global:LASTEXITCODE = 42
    }
}

git clone --quiet --shared $projectRoot $origin
Assert-That ($LASTEXITCODE -eq 0) 'Could not create test origin.'
Copy-Item (Join-Path $projectRoot 'scripts/update.ps1'), (Join-Path $projectRoot 'scripts/post-merge') -Destination (Join-Path $origin 'scripts')

Push-Location $origin
try {
    git add scripts/update.ps1 scripts/post-merge
    git -c user.name='Update Test' -c user.email='test@example.invalid' commit -qm 'Test updater'
    Assert-That ($LASTEXITCODE -eq 0) 'Could not commit test updater.'
} finally {
    Pop-Location
}

git clone --quiet $origin $checkout
Assert-That ($LASTEXITCODE -eq 0) 'Could not create test checkout.'
Push-Location $checkout
try {
    New-Item -ItemType File main-app/laravel/.env | Out-Null
    $migrate = 'compose run --rm --no-deps -T app php artisan migrate --force'
    $rabbit = 'compose run --rm --no-deps -T app php artisan rabbitmq:setup'
    $expectedUp = 'compose up -d --no-deps --no-build --wait --wait-timeout 120 app checkout-recovery grafana notification-worker order-email-worker prometheus reverb'
    $expectedInventory = 'compose up -d --no-deps --no-build --wait --wait-timeout 120 inventory-service'
    $state = git rev-parse --path-format=absolute --git-path ecommerce-docker-revision
    $head = git rev-parse HEAD

    $global:EcommerceUpdateTestFailure = $true
    & ./scripts/update.ps1 -SkipPull -FromCommit $base
    Assert-That ($LASTEXITCODE -ne 0) 'Expected migration failure.'
    Assert-That ($global:EcommerceUpdateTestCommands.Contains($migrate) -and -not $global:EcommerceUpdateTestCommands.Contains($expectedUp)) 'Started services after failed migration.'
    Assert-That ((Get-Content -Raw -LiteralPath $state) -eq (git rev-parse $base)) 'Lost the pending update baseline.'
    Write-Host 'PASS migration failure preserves the baseline and stops before startup'

    $global:EcommerceUpdateTestFailure = $false
    $global:EcommerceUpdateTestCommands.Clear()
    & ./scripts/update.ps1 -SkipPull -EnablePullHook
    Assert-That ($LASTEXITCODE -eq 0) 'Selective update retry failed.'
    $steps = @(
        'compose build inventory-service'
        $expectedInventory
        'compose stop app checkout-recovery notification-worker order-email-worker reverb'
        'compose run --rm --no-deps -T -e COMPOSER_ALLOW_SUPERUSER=1 app composer install --no-interaction --prefer-dist'
        'compose run --rm --no-deps -T app php artisan config:clear'
        'compose run --rm --no-deps -T app php -r *'
        $migrate
        $rabbit
        $expectedUp
    )
    $runtime = @($global:EcommerceUpdateTestCommands | Where-Object { $_ -like 'compose *' })
    Assert-That ($runtime.Count -eq $steps.Count) "Unexpected Docker commands: $($runtime -join ', ')"
    for ($i = 0; $i -lt $steps.Count; $i++) {
        Assert-That ($runtime[$i] -like $steps[$i]) "Expected $($steps[$i]), got $($runtime[$i])."
    }
    Assert-That ((Get-Content -Raw -LiteralPath $state) -eq $head) 'Successful retry did not record the new baseline.'
    Write-Host 'PASS only affected services update and no database or broker service restarts'

    $global:EcommerceUpdateTestCommands.Clear()
    & ./scripts/update.ps1 -SkipPull
    Assert-That ($LASTEXITCODE -eq 0 -and $global:EcommerceUpdateTestCommands.Count -eq 0) 'An already applied update invoked Docker.'
    Write-Host 'PASS repeat update is a no-op'

    Push-Location $origin
    try {
        Add-Content -LiteralPath README.md -Value ''
        git add README.md
        git -c user.name='Update Test' -c user.email='test@example.invalid' commit -qm 'Documentation only'
        Assert-That ($LASTEXITCODE -eq 0) 'Could not commit documentation fixture.'
    } finally {
        Pop-Location
    }
    git pull --ff-only
    Assert-That ($LASTEXITCODE -eq 0) 'Fast-forward Git pull failed.'
    Assert-That ((Get-Content -Raw -LiteralPath $state) -eq (git rev-parse HEAD)) 'Fast-forward did not run the real post-merge hook.'
    Write-Host 'PASS git pull runs the opt-in hook on a fast-forward update'

    $global:EcommerceUpdateTestCommands.Clear()
    $provider = 'grafana/provisioning/dashboards/provider.yml'
    Add-Content -LiteralPath $provider -Value '# Reload fixture'
    git add $provider
    git -c user.name='Update Test' -c user.email='test@example.invalid' commit -qm 'Change Grafana provider only'
    Assert-That ($LASTEXITCODE -eq 0) 'Could not commit Grafana fixture.'
    & ./scripts/update.ps1 -SkipPull
    Assert-That ($LASTEXITCODE -eq 0) 'Grafana-only update failed.'
    $runtime = @($global:EcommerceUpdateTestCommands | Where-Object { $_ -like 'compose *' })
    Assert-That ($runtime.Count -eq 1 -and $runtime[0] -eq 'compose restart --no-deps grafana') 'Grafana-only change touched another service.'
    Write-Host 'PASS Grafana provisioning-only change reloads only Grafana'
} finally {
    Pop-Location
}
