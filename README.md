# 📱 MaxApps Hub

## 🖥️ Instalación rápida (Windows)

Abre **PowerShell** y pega esta línea. Descarga la versión de escritorio más reciente, comprueba su huella SHA-256 con la que publica GitHub y, si coincide, instala el Hub en el menú Inicio (desde la 1.0.1-alpha.11; las versiones anteriores solo lo abren). No necesita permisos de administrador. Si solo hay versiones alfa, el script lo indica y instala la más alta.

```powershell
irm https://raw.githubusercontent.com/maxiusofmaximus/MaxAppsHub/main/install.ps1 | iex
```

Antes de ejecutarlo, puedes [leer el script](https://github.com/maxiusofmaximus/MaxAppsHub/blob/main/install.ps1). Para comprobar la descarga sin abrir nada, usa:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/maxiusofmaximus/MaxAppsHub/main/install.ps1))) -DryRun
```

Desde la versión 1.0.1-alpha.11, `irm | iex` deja el Hub instalado en el menú Inicio y en «Aplicaciones instaladas», y lo abre. Con versiones anteriores, para dejarlo instalado: ábrelo, entra en **Ajustes** y pulsa **Instalar** en la fila «Menú Inicio».

**Alternativa manual** (solo si no puedes usar PowerShell): descarga `MaxAppsHub-<versión>-desktop.exe` desde [Releases](https://github.com/maxiusofmaximus/MaxAppsHub/releases). Edge puede bloquear el archivo porque el programa no tiene firma de Windows. Aviso preciso: en Edge, tras pulsar «Conservar», SmartScreen solo muestra **Cancelar** y **Eliminar**, así que la descarga manual puede no completarse. Por eso la vía recomendada es la instalación rápida de arriba.

**Qué instala el Hub de escritorio y cómo desinstalarlo**

-   Instala una app nueva solo cuando pulsas **Instalar** en ella. Las actualizaciones de apps que ya instalaste pueden aplicarse automáticamente si **Actualizar solo** está activado. Cada app que instala crea un acceso en el menú Inicio (carpeta *MaxApps*) y una entrada en **Aplicaciones instaladas**; el Hub hace lo mismo si lo instalas en el menú Inicio desde Ajustes.
-   **Desinstalar el Hub:** Configuración › Aplicaciones › Aplicaciones instaladas › **MaxApps Hub** › Desinstalar (si lo instalaste desde el menú Inicio o con el comando de arriba). Antes, si activaste **Iniciar con Windows**, desactívalo en Ajustes: desinstalar no quita esa entrada de inicio. Tampoco borra tus ajustes ni el registro (`%LOCALAPPDATA%\MaxAppsHub\settings.json` y `hub.log`); bórralos a mano si quieres.
-   Las apps que instalaste con el Hub se desinstalan aparte, desde la misma lista de **Aplicaciones instaladas**.

**MaxApps Hub** es un launcher de Android diseñado para simplificar la gestión y actualización de tus aplicaciones APK alojadas en GitHub. Olvídate de descargar manualmente cada nueva versión; el Hub lo hace por ti.

![📱](app/src/main/res/drawable/ic_launcher_foreground.xml) <!-- Nota: Android Studio renderiza esto, en GitHub se verá el código o puedes subir un PNG -->

## 🚀 ¿Qué hace MaxApps Hub?

Este proyecto nació de la necesidad de mantener aplicaciones personalizadas siempre actualizadas de forma automática y fluida. Sus funciones principales incluyen:

-   **Actualizaciones Automáticas**: Conecta directamente con la API de GitHub para verificar si existe una nueva versión de tus aplicaciones instaladas (como "Ley de Gases").
-   **Gestión de Estados**: Identifica si una app está:
    -   **No instalada**: Ofrece el botón para descargar e instalar desde cero.
    -   **Actualizada**: Permite abrir la app directamente.
    -   **Desactualizada**: Muestra el botón de "Actualizar" para bajar la última release.
-   **Descarga Integrada**: Utiliza el gestor de descargas de Android para obtener los APKs de forma segura y eficiente.
-   **Instalación Fluida**: Una vez terminada la descarga, el Hub abre automáticamente el instalador del sistema.
-   **Gestor de Permisos**: Si no has autorizado la instalación de aplicaciones desconocidas, el Hub te guiará directamente a la pantalla de ajustes del sistema.

## 🛠️ Mejoras Recientes (v1.0.4)

-   **Canal alfa por app**: el interruptor «Incluir alfas» muestra también los prelanzamientos, comparados como semver (`1.0.5-alpha.2` < `1.0.5`).
-   **CLI por adb**: maneja el Hub desde el PC sin tocar la pantalla (ver «CLI» abajo).

## 🛠️ Mejoras Recientes (v1.0.2)

-   **APK Firmado**: Solucionado el error de "Paquete no válido" mediante el firmado digital del APK de release.
-   **Identidad Visual**: Nuevo icono adaptativo moderno y nombre oficial del proyecto integrado.
-   **Visibilidad en Android 11+**: Implementación de `<queries>` para poder detectar aplicaciones externas correctamente.
-   **Estabilidad de Red**: Inclusión de `User-Agent` en las peticiones a GitHub para evitar bloqueos del servidor.

## 📦 Instalación

1.  Ve a la sección de [Releases](https://github.com/maxiusofmaximus/MaxAppsHub/releases).
2.  Descarga el archivo `app-release.apk` de la versión más reciente.
3.  Ábrelo en tu dispositivo Android e instálalo.
4.  ¡Empieza a gestionar tus apps favoritas!

## ⌨️ CLI

Requisitos: `adb` y el móvil con depuración USB. Desde `cli/`:

```powershell
.\mah.ps1 list                        # estado de todas las apps
.\mah.ps1 channel com.flashcards.quimica alfa   # alfa | estable
.\mah.ps1 check [pkg]                 # consulta GitHub
.\mah.ps1 update com.opencode_os.app --confirm  # descarga e instala
.\mah.ps1 status                      # progreso de la última descarga
```

`mah.sh` es el mismo comando para bash (llama a `mah.ps1`). Variables: `ADB` (ruta a adb) y `ANDROID_SERIAL` (dispositivo).

Funciona con `adb shell am broadcast` hacia `CliReceiver`, protegido con `android.permission.DUMP` (solo adb lo posee). Cada comando escribe `cli-result.json` en el almacenamiento de la app, y el cliente espera a que cambie.

Limitaciones:
-   `update --force` salta la comparación de versiones (reinstalar o pasar de una build de pruebas `1.0.5` a `1.0.5-alpha.1`); Android sigue rechazando bajar de `versionCode`.
-   Android exige confirmar cada instalación. `--confirm` pulsa «Instalar»/«Actualizar» en el instalador vía `uiautomator`; sin esa opción, confírmala en el móvil.
-   El estado `instalador` de `mah status` significa que el Hub ya abrió el instalador del sistema (`startActivity` funcionó); si no pudo, el estado es `error` con el motivo. Estados: `descargando`, `instalador`, `hecho`, `error` (sin cambios en el JSON).
-   Antes de `update`, `mah` cierra (`am force-stop`) el instalador del sistema si lo identifica como `*packageinstaller*`. Con `--confirm`, si a los 25 s no hay botón, guarda un diagnóstico `mah-stall-<fecha>.txt` en el directorio temporal, reenvía `update --force` una vez y sigue esperando hasta 90 s.
-   `update` descarga en segundo plano. Si el sistema mata el proceso de la app antes de terminar la descarga, no se abre el instalador: repite el comando.
-   La pantalla del Hub no se refresca sola con cambios hechos por CLI; ábrela de nuevo o pulsa «Buscar».

## 🧪 Aplicaciones Gestionadas Actualmente
-   **Ley de Gases (Flashcards Química)**: [Repo de la App](https://github.com/maxiusofmaximus/APK-Android-Ley-de-Gases)
-   **Atlas OS**: [Repo de la App](https://github.com/maxiusofmaximus/atlas-os)
-   **Excubia**: [Repo de la App](https://github.com/maxiusofmaximus/excubia)

## 🔏 Code signing policy

Free code signing provided by SignPath.io, certificate by SignPath Foundation

Committers and reviewers: maxiusofmaximus. Approvers: maxiusofmaximus.

-   **Qué se firma:** solo el programa de escritorio (`desktop/`), compilado por GitHub Actions desde una etiqueta `desktop-v*` de este repositorio (workflow [`desktop-release.yml`](.github/workflows/desktop-release.yml), artefacto `unsigned-program`). Cada firma se aprueba a mano en SignPath. Política completa: [desktop/CODE-SIGNING.md](desktop/CODE-SIGNING.md).
-   **Sin firma hasta activar SignPath:** el workflow firma solo si el token de SignPath está configurado; si no, el programa se publica sin firma Authenticode. Las actualizaciones del Hub se comprueban con una firma Ed25519 propia.
-   **License:** GNU GPLv3 ([LICENSE](LICENSE)).

**Privacidad del Hub de escritorio.** El Hub solo se conecta a GitHub (`api.github.com` y sus descargas de releases):

-   **Por acción tuya:** al pulsar Instalar o Actualizar, y al ejecutar el instalador de PowerShell (`install.ps1`).
-   **Sin acción tuya:** mientras el Hub está abierto, unos 20 segundos después de arrancar y luego cada 2 horas, pide a GitHub las versiones del Hub y de las apps instaladas. La petición no lleva datos tuyos (solo el nombre del Hub como cliente), pero GitHub ve tu dirección IP, como en cualquier web.
-   **Cómo desactivar la instalación automática:** Ajustes › **Actualizar solo** → desactivado. Viene activado: instala una versión sola cuando lleva 7 días publicada. Las consultas periódicas no tienen ajuste propio; se paran al cerrar el Hub.
-   En el código del Hub no hay telemetría, cuentas ni otras conexiones.

**Instalar y desinstalar:** el Hub instala apps solo cuando lo pides y crea entradas en el menú Inicio. Desinstalación y detalles, en la sección «Qué instala el Hub de escritorio» de arriba.

---
Desarrollado con ❤️ para maximizar la productividad en Android.
