<#
.SYNOPSIS
  Instalacion rapida de MaxApps Hub para Windows (Windows PowerShell 5.1 y PowerShell 7).
.DESCRIPTION
  Busca en GitHub la version de escritorio mas alta (las estables antes que las alfa),
  la descarga a %TEMP%, comprueba su SHA-256 contra la huella que GitHub guarda para el
  archivo y, solo si coincide, abre el Hub. No pide administrador, no cambia la politica
  de ejecucion y no envia datos: solo consulta api.github.com y descarga desde GitHub.
  La firma Ed25519 (.sig) NO se verifica aqui: en Windows no hay verificador sin dependencias.
.PARAMETER DryRun
  Solo comprueba: consulta la release, descarga, verifica el SHA-256 y borra el archivo.
  No abre ni instala nada.
.EXAMPLE
  irm https://raw.githubusercontent.com/maxiusofmaximus/MaxAppsHub/main/install.ps1 | iex
.EXAMPLE
  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/maxiusofmaximus/MaxAppsHub/main/install.ps1))) -DryRun
#>
[CmdletBinding()]
param([switch]$DryRun)

# Version SemVer: "1.0.1-alpha.10" -> Core (1,0,1) y Pre "alpha.10".
function ConvertTo-HubVersion([string]$text) {
    if ($text -match '^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$') {
        return [pscustomobject]@{
            Text = $text
            Core = @([int64]$matches[1], [int64]$matches[2], [int64]$matches[3])
            Pre  = [string]$matches[4]
        }
    }
    return $null
}

# 1 si a es mayor que b, 0 si son iguales, -1 si es menor. Sigue la regla SemVer:
# una version sin prerelease es mayor que cualquiera con prerelease; los identificadores
# numericos se comparan como numeros ("alpha.10" > "alpha.9").
function Compare-HubVersion($a, $b) {
    for ($i = 0; $i -lt 3; $i++) {
        if ($a.Core[$i] -ne $b.Core[$i]) { if ($a.Core[$i] -gt $b.Core[$i]) { return 1 } else { return -1 } }
    }
    if (-not $a.Pre -and -not $b.Pre) { return 0 }
    if (-not $a.Pre) { return 1 }
    if (-not $b.Pre) { return -1 }
    $x = $a.Pre.Split('.')
    $y = $b.Pre.Split('.')
    $n = [math]::Max($x.Count, $y.Count)
    for ($i = 0; $i -lt $n; $i++) {
        if ($i -ge $x.Count) { return -1 }
        if ($i -ge $y.Count) { return 1 }
        $xNum = $x[$i] -match '^\d+$'
        $yNum = $y[$i] -match '^\d+$'
        if ($xNum -and $yNum) {
            $p = [decimal]$x[$i]
            $q = [decimal]$y[$i]
            if ($p -ne $q) { if ($p -gt $q) { return 1 } else { return -1 } }
        }
        elseif ($xNum) { return -1 }
        elseif ($yNum) { return 1 }
        else {
            $c = [string]::CompareOrdinal($x[$i], $y[$i])
            if ($c -ne 0) { return [math]::Sign($c) }
        }
    }
    return 0
}

function Get-HubHeader($response, [string]$name) {
    try {
        $value = $response.Headers[$name]
        if ($null -ne $value) { return (@($value) -join ',').Trim() }
    } catch { }
    try { return (@($response.Headers.GetValues($name)) -join ',').Trim() } catch { return '' }
}

# GET a la API de GitHub. Traduce los fallos de red y de limite de consultas a un mensaje claro.
function Invoke-HubGet([string]$url, $headers) {
    try {
        return Invoke-WebRequest -Uri $url -Headers $headers -UseBasicParsing -TimeoutSec 30
    } catch {
        $response = $_.Exception.Response
        if ($null -eq $response) { throw 'Sin conexion con GitHub. Revisa la red y vuelve a ejecutar el comando.' }
        $code = [int]$response.StatusCode
        $left = Get-HubHeader $response 'X-RateLimit-Remaining'
        if (($code -eq 403 -or $code -eq 429) -and $left -eq '0') {
            $reset = Get-HubHeader $response 'X-RateLimit-Reset'
            if ($reset -match '^\d+$') {
                $when = [DateTimeOffset]::FromUnixTimeSeconds([int64]$reset).ToLocalTime().ToString('HH:mm')
                throw "GitHub limita las consultas desde esta red. Vuelve a intentarlo a las $when."
            }
            throw 'GitHub limita las consultas desde esta red. Vuelve a intentarlo mas tarde.'
        }
        throw "GitHub respondio con error $code. Vuelve a intentarlo mas tarde."
    }
}

# Lee todas las paginas de releases (100 por pagina). No depende del orden en que GitHub las lista.
function Get-HubReleases([string]$api, $headers) {
    $all = New-Object System.Collections.ArrayList
    for ($page = 1; $page -le 20; $page++) {
        $response = Invoke-HubGet "$($api)?per_page=100&page=$page" $headers
        # Windows PowerShell 5.1 passes a JSON array down a pipeline as one object: parse first, then flatten.
        $parsed = ConvertFrom-Json $response.Content
        $items = @(@($parsed) | Where-Object { $null -ne $_ })
        foreach ($item in $items) { [void]$all.Add($item) }
        if ($items.Count -lt 100) { break }
    }
    return ,@($all)
}

# Elige la release a instalar: solo tags "desktop-v<version>" no borrador con el asset
# MaxAppsHub-<version>-desktop.exe. Si hay estables, gana la estable mas alta; si no, la alfa mas alta.
function Select-HubRelease($releases, [string]$tagPrefix) {
    $found = @()
    foreach ($release in $releases) {
        $tag = [string]$release.tag_name
        if ($release.draft -or -not $tag.StartsWith($tagPrefix)) { continue }
        $ver = ConvertTo-HubVersion $tag.Substring($tagPrefix.Length)
        if (-not $ver) { continue }
        $wanted = 'MaxAppsHub-' + $ver.Text + '-desktop.exe'
        $asset = $null
        foreach ($item in @($release.assets)) { if ($item.name -eq $wanted) { $asset = $item } }
        if (-not $asset) { continue }
        $hasSig = [bool](@($release.assets) | Where-Object { $_.name -eq ($wanted + '.sig') })
        $found += [pscustomobject]@{ Ver = $ver; Asset = $asset; HasSig = $hasSig }
    }
    if ($found.Count -eq 0) { throw 'No hay ninguna version de escritorio del Hub publicada.' }
    $stable = @($found | Where-Object { -not $_.Ver.Pre })
    $pool = if ($stable.Count -gt 0) { $stable } else { $found }
    $best = $null
    foreach ($candidate in $pool) {
        if ($null -eq $best -or (Compare-HubVersion $candidate.Ver $best.Ver) -gt 0) { $best = $candidate }
    }
    # Falla cerrado: sin huella no se instala, aunque haya otra version mas antigua con huella.
    if ([string]$best.Asset.digest -notmatch '^sha256:[0-9a-fA-F]{64}$') {
        throw "GitHub no dio la huella SHA-256 de $($best.Asset.name); no lo instalo sin comprobarla."
    }
    return [pscustomobject]@{ Ver = $best.Ver; Asset = $best.Asset; HasSig = $best.HasSig; OnlyAlpha = ($stable.Count -eq 0) }
}

# Compara el SHA-256 del archivo con la huella de GitHub y su tamano. Lanza error si no coincide.
function Test-HubFile([string]$path, [string]$digest, [long]$size) {
    $expected = $digest.Substring(7).ToLowerInvariant()
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant()
    if ($size -gt 0 -and (Get-Item -LiteralPath $path).Length -ne $size) {
        throw 'El archivo descargado no tiene el tamano que publica GitHub; no ejecuto nada.'
    }
    if ($actual -ne $expected) { throw 'La huella SHA-256 no coincide con la que publica GitHub; no ejecuto nada.' }
}

function Install-MaxAppsHub {
    [CmdletBinding()]
    param([switch]$DryRun)

    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

    $api = 'https://api.github.com/repos/maxiusofmaximus/MaxAppsHub/releases'
    $apiHeaders = @{ 'User-Agent' = 'MaxAppsHub-Instalador'; 'Accept' = 'application/vnd.github+json' }
    $downloadHeaders = @{ 'User-Agent' = 'MaxAppsHub-Instalador' }
    $tagPrefix = 'desktop-v'
    $o = [string][char]0x00F3   # o con tilde
    $u = [string][char]0x00FA   # u con tilde

    Write-Host 'MaxApps Hub - instalacion rapida'
    Write-Host 'Buscando la version mas reciente en GitHub...'
    $releases = Get-HubReleases $api $apiHeaders
    $pick = Select-HubRelease $releases $tagPrefix
    $ver = $pick.Ver.Text
    $name = [string]$pick.Asset.name

    if ($pick.OnlyAlpha) {
        Write-Host "Solo hay versi$($o)n alfa. Instalo la $ver, la mas alta disponible."
    } else {
        Write-Host "Version estable: $ver"
    }
    Write-Host 'Aviso: la firma Ed25519 (.sig) no se verifica en este script; solo la huella SHA-256 de GitHub.'

    $dir = Join-Path $env:TEMP ('maxapps-hub-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $file = Join-Path $dir $name
    try {
        Write-Host "Descargando $name ..."
        Invoke-WebRequest -Uri ([string]$pick.Asset.browser_download_url) -OutFile $file -Headers $downloadHeaders -UseBasicParsing -TimeoutSec 900
        Test-HubFile $file ([string]$pick.Asset.digest) ([long]$pick.Asset.size)
        Write-Host 'Huella SHA-256 correcta.'
    } catch {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }

    if ($DryRun) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "Comprobacion correcta ($ver): descarga y huella verificadas. Modo -DryRun: no abri ni instale nada."
        return
    }

    Write-Host 'Abriendo el Hub...'
    Start-Process -FilePath $file | Out-Null
    Start-Sleep -Seconds 5
    $processName = [IO.Path]::GetFileNameWithoutExtension($file)
    $open = @(Get-Process -Name $processName -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $file }).Count -gt 0
    if ($open) {
        Write-Host "El Hub se abrio ($ver)."
    } else {
        Write-Host 'No pude confirmar que el Hub se haya abierto. Busca su ventana o su icono en la bandeja; si no aparece, vuelve a ejecutar el comando.'
    }
    Write-Host ''
    Write-Host 'Para dejarlo instalado (menu Inicio y Aplicaciones instaladas):'
    Write-Host '  1. En el Hub, abre Ajustes.'
    Write-Host '  2. En la fila "Menu Inicio", pulsa Instalar.'
    Write-Host "El archivo descargado queda en: $dir"
}

try {
    Install-MaxAppsHub -DryRun:$DryRun
} catch {
    Write-Host "No se instalo: $($_.Exception.Message)" -ForegroundColor Red
}
