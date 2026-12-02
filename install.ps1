<#
.SYNOPSIS
  Instalacion rapida de MaxApps Hub para Windows (Windows PowerShell 5.1 y PowerShell 7).
.DESCRIPTION
  Busca en GitHub la version de escritorio mas alta (las estables antes que las alfa),
  la descarga a %TEMP%, comprueba su SHA-256 contra la huella que GitHub guarda para el
  archivo y, solo si coincide, instala el Hub en el menu Inicio (desde la 1.0.1-alpha.11)
  o lo abre (versiones anteriores). No pide administrador, no cambia la politica
  de ejecucion y no envia datos: solo consulta api.github.com y descarga desde GitHub.
  La firma Ed25519 (.sig) NO se verifica aqui: en Windows no hay verificador sin dependencias.
  Ese aviso solo se muestra con -Verbose o con -DryRun.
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

# Texto visible con tildes y ene. Windows PowerShell 5.1 lee un .ps1 sin BOM como ANSI, asi que
# en el codigo las letras van como {a} {e} {i} {o} {u} {n} y aqui se cambian por el caracter real.
function Format-HubText([string]$text) {
    $map = @{
        'a' = [string][char]0x00E1
        'e' = [string][char]0x00E9
        'i' = [string][char]0x00ED
        'o' = [string][char]0x00F3
        'u' = [string][char]0x00FA
        'n' = [string][char]0x00F1
    }
    foreach ($key in $map.Keys) { $text = $text.Replace('{' + $key + '}', $map[$key]) }
    return $text
}

# True cuando la version elegida trae el flag --install (desde 1.0.1-alpha.11). Las anteriores
# no lo traen: se abren y el usuario instala desde Ajustes.
function Test-HubInstallFlag([string]$text) {
    $ver = ConvertTo-HubVersion $text
    if ($null -eq $ver) { return $false }
    return (Compare-HubVersion $ver (ConvertTo-HubVersion '1.0.1-alpha.11')) -ge 0
}

# Borra la carpeta temporal de la descarga. Sin error si ya no existe.
function Remove-HubDownload([string]$dir) {
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
}

# Ejecuta el Hub descargado con --install y devuelve su codigo de salida (0 = instalado).
function Invoke-HubInstall([string]$file) {
    # Start-Process sin -Wait: espera solo al proceso lanzado, no a sus descendientes
    # (el Hub instalado queda abierto). Se accede a Handle antes de WaitForExit para que ExitCode sea fiable.
    $p = Start-Process -FilePath $file -ArgumentList '--install' -PassThru
    $null = $p.Handle
    $p.WaitForExit()
    return $p.ExitCode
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
        if ($null -eq $response) { throw (Format-HubText 'Sin conexi{o}n con GitHub. Revisa la red y vuelve a ejecutar el comando.') }
        $code = [int]$response.StatusCode
        $left = Get-HubHeader $response 'X-RateLimit-Remaining'
        if (($code -eq 403 -or $code -eq 429) -and $left -eq '0') {
            $reset = Get-HubHeader $response 'X-RateLimit-Reset'
            if ($reset -match '^\d+$') {
                $when = [DateTimeOffset]::FromUnixTimeSeconds([int64]$reset).ToLocalTime().ToString('HH:mm')
                throw "GitHub limita las consultas desde esta red. Vuelve a intentarlo a las $when."
            }
            throw (Format-HubText 'GitHub limita las consultas desde esta red. Vuelve a intentarlo m{a}s tarde.')
        }
        throw (Format-HubText "GitHub respondi{o} con error $code. Vuelve a intentarlo m{a}s tarde.")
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
    if ($found.Count -eq 0) { throw (Format-HubText 'No hay ninguna versi{o}n de escritorio del Hub publicada.') }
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
        throw (Format-HubText 'El archivo descargado no tiene el tama{n}o que publica GitHub; no ejecuto nada.')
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

    Write-Host (Format-HubText 'MaxApps Hub - instalaci{o}n r{a}pida')
    Write-Host (Format-HubText 'Buscando la versi{o}n m{a}s reciente en GitHub...')
    $releases = Get-HubReleases $api $apiHeaders
    $pick = Select-HubRelease $releases $tagPrefix
    $ver = $pick.Ver.Text
    $name = [string]$pick.Asset.name

    if ($pick.OnlyAlpha) {
        Write-Host (Format-HubText "Solo hay versi{o}n alfa. Instalo la $ver, la m{a}s alta disponible.")
    } else {
        Write-Host (Format-HubText "Versi{o}n estable: $ver")
    }
    # Aviso tecnico: solo se ve con -Verbose o con -DryRun.
    $notice = 'Aviso: la firma Ed25519 (.sig) no se verifica en este script; solo la huella SHA-256 de GitHub.'
    Write-Verbose $notice
    if ($DryRun) { Write-Host $notice }

    $dir = Join-Path $env:TEMP ('maxapps-hub-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $file = Join-Path $dir $name
    try {
        Write-Host "Descargando $name ..."
        Invoke-WebRequest -Uri ([string]$pick.Asset.browser_download_url) -OutFile $file -Headers $downloadHeaders -UseBasicParsing -TimeoutSec 900
        Test-HubFile $file ([string]$pick.Asset.digest) ([long]$pick.Asset.size)
        Write-Host 'Huella SHA-256 correcta.'
    } catch {
        Remove-HubDownload $dir
        throw
    }

    if ($DryRun) {
        Remove-HubDownload $dir
        Write-Host (Format-HubText "Comprobaci{o}n correcta ($ver): descarga y huella verificadas. Modo -DryRun: no abr{i} ni instal{e} nada.")
        return
    }

    # Desde 1.0.1-alpha.11 el propio Hub se instala en el menu Inicio. Si sale bien, la copia de %TEMP% sobra.
    if (Test-HubInstallFlag $ver) {
        Write-Host (Format-HubText 'Instalando el Hub en el men{u} Inicio...')
        $code = Invoke-HubInstall $file
        if ($code -ne 0) {
            throw (Format-HubText "El Hub no se instal{o} (c{o}digo de salida $code). Cierra MaxApps Hub si est{a} abierto y vuelve a ejecutar el comando. El archivo queda en: $dir")
        }
        Remove-HubDownload $dir
        Write-Host (Format-HubText "MaxApps Hub $ver instalado: est{a} en el men{u} Inicio.")
        return
    }

    Write-Host 'Abriendo el Hub...'
    Start-Process -FilePath $file | Out-Null
    Start-Sleep -Seconds 5
    $processName = [IO.Path]::GetFileNameWithoutExtension($file)
    $open = @(Get-Process -Name $processName -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $file }).Count -gt 0
    if ($open) {
        Write-Host (Format-HubText "El Hub se abri{o} ($ver).")
    } else {
        Write-Host 'No pude confirmar que el Hub se haya abierto. Busca su ventana o su icono en la bandeja; si no aparece, vuelve a ejecutar el comando.'
    }
    Write-Host ''
    Write-Host (Format-HubText 'Para dejarlo instalado (men{u} Inicio y Aplicaciones instaladas):')
    Write-Host '  1. En el Hub, abre Ajustes.'
    Write-Host (Format-HubText '  2. En la fila "Men{u} Inicio", pulsa Instalar.')
    Write-Host "El archivo descargado queda en: $dir"
}

try {
    Install-MaxAppsHub -DryRun:$DryRun
} catch {
    Write-Host (Format-HubText "No se instal{o}: $($_.Exception.Message)") -ForegroundColor Red
}
