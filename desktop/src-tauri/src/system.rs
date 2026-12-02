//! Start menu shortcuts and "Installed apps" entries for the programs the Hub copies onto this PC:
//! the portable apps and the Hub itself. Installers write their own, so the Hub leaves them alone.
//! Every such folder keeps an `uninstall.exe`: a copy of the Hub that runs with `--uninstall`.

use std::ffi::OsString;
use std::os::windows::ffi::OsStringExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use windows_sys::Win32::Foundation::{CloseHandle, INVALID_HANDLE_VALUE};
use windows_sys::Win32::System::Diagnostics::ToolHelp::{
    CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W, TH32CS_SNAPPROCESS,
};
use windows_sys::Win32::System::Threading::{OpenProcess, QueryFullProcessImageNameW, PROCESS_QUERY_LIMITED_INFORMATION};

use crate::i18n::tr;
use crate::install::folder_size;

/// The Start menu folder that groups the shortcuts.
const GROUP: &str = "MaxApps";
/// The uninstaller kept beside each program. The Hub copies itself under this name.
pub const UNINSTALLER: &str = "uninstall.exe";
/// The folder and program file the Hub gives itself when it is installed.
pub const HUB_FOLDER: &str = "maxapps-hub";
pub const HUB_PROGRAM: &str = "MaxAppsHub.exe";
const HUB_NAME: &str = "MaxApps Hub";
#[cfg(windows)]
const UNINSTALL_ROOT: &str = r"Software\Microsoft\Windows\CurrentVersion\Uninstall";
/// Keeps a console window from flashing up for the helper processes.
#[cfg(windows)]
const NO_WINDOW: u32 = 0x0800_0000;

/// What the Hub puts on this PC for one program.
pub struct Entry<'a> {
    /// The folder the program lives in, under the Hub's apps folder.
    pub folder: &'a str,
    pub name: &'a str,
    pub version: &'a str,
    pub dir: &'a Path,
    pub program: &'a Path,
}

/// The Windows registry name of the entry for a folder.
fn key_name(folder: &str) -> String {
    format!("MaxAppsHub-{folder}")
}

/// The command Windows runs from "Installed apps" to remove the program.
fn uninstall_command(dir: &Path) -> String {
    format!("\"{}\" --uninstall", dir.join(UNINSTALLER).display())
}

fn start_menu_dir() -> Option<PathBuf> {
    let base = std::env::var_os("APPDATA")?;
    Some(PathBuf::from(base).join("Microsoft").join("Windows").join("Start Menu").join("Programs").join(GROUP))
}

/// Puts the shortcut, the uninstaller and the "Installed apps" entry in place for one program.
pub fn register(entry: &Entry<'_>) -> Result<(), String> {
    let copy = entry.dir.join(UNINSTALLER);
    let current = std::env::current_exe().map_err(|_| tr("No encuentro el programa del Hub", "I can't find the Hub's program").to_string())?;
    if !same_file(&current, &copy) {
        std::fs::copy(&current, &copy).map_err(|_| tr("No pude copiar el desinstalador.", "I couldn't copy the uninstaller.").to_string())?;
    }
    let menu = start_menu_dir().ok_or_else(|| tr("No encuentro el menú Inicio", "I can't find the Start menu").to_string())?;
    std::fs::create_dir_all(&menu).map_err(|e| e.to_string())?;
    write_shortcut(&menu.join(format!("{}.lnk", entry.name)), entry.program, entry.dir)?;
    let size = folder_size(entry.dir).map(|bytes| (bytes / 1024) as u32).unwrap_or(0);
    write_entry(&key_name(entry.folder), entry, &uninstall_command(entry.dir), size)
}

/// Removes the shortcut and the "Installed apps" entry of a folder. The program files stay.
pub fn unregister(folder: &str) -> Result<(), String> {
    if let (Some(name), Some(menu)) = (display_name(&key_name(folder)), start_menu_dir()) {
        let _ = std::fs::remove_file(menu.join(format!("{name}.lnk")));
        let _ = std::fs::remove_dir(&menu);
    }
    remove_entry(&key_name(folder));
    Ok(())
}

/// True when the folder has its "Installed apps" entry.
pub fn is_registered(folder: &str) -> bool {
    display_name(&key_name(folder)).is_some()
}

/// Installs the Hub into its own folder, so it has a shortcut and an uninstaller too.
pub fn install_hub() -> Result<(), String> {
    let dir = crate::install::portable_dir(HUB_FOLDER).ok_or_else(|| tr("No encuentro LOCALAPPDATA", "I can't find LOCALAPPDATA").to_string())?;
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let program = dir.join(HUB_PROGRAM);
    let current = std::env::current_exe().map_err(|_| tr("No encuentro el programa del Hub", "I can't find the Hub's program").to_string())?;
    copy_program(&current, &program)?;
    register(&Entry { folder: HUB_FOLDER, name: HUB_NAME, version: env!("CARGO_PKG_VERSION"), dir: &dir, program: &program })
}

/// Copies the running program to `program`. Nothing is copied when it is already that file, so an
/// install run again from the installed copy never truncates it; otherwise the copy is refreshed.
fn copy_program(current: &Path, program: &Path) -> Result<(), String> {
    if same_file(current, program) {
        return Ok(());
    }
    std::fs::copy(current, program)
        .map(|_| ())
        .map_err(|_| tr("No pude copiar el Hub a su carpeta.", "I couldn't copy the Hub to its folder.").to_string())
}

/// The flag install.ps1 passes to the downloaded Hub (from 1.0.1-alpha.11).
pub const INSTALL_FLAG: &str = "--install";

/// True when the arguments (without the program name) include `--install`.
pub fn install_requested<I, S>(args: I) -> bool
where
    I: IntoIterator<Item = S>,
    S: AsRef<str>,
{
    args.into_iter().any(|arg| arg.as_ref() == INSTALL_FLAG)
}

/// What `--install` does: the same install as the Settings button, then the installed copy starts.
/// An open Hub is asked to close first, because its program file cannot be replaced while it runs.
pub fn install_from_flag() -> Result<(), String> {
    close_running_hub()?;
    install_hub()?;
    let dir = crate::install::portable_dir(HUB_FOLDER).ok_or_else(|| tr("No encuentro LOCALAPPDATA", "I can't find LOCALAPPDATA").to_string())?;
    std::process::Command::new(dir.join(HUB_PROGRAM)).spawn().map(|_| ()).map_err(|_| {
        tr(
            "Quedó instalado, pero no pude abrirlo. Ábrelo desde el menú Inicio.",
            "It is installed, but I couldn't open it. Open it from the Start menu.",
        )
        .to_string()
    })
}

/// Asks an open Hub to close, as a newer start does (the quit event of shell.rs), and waits until it has left.
/// Err when it is still open after the wait: its program file stays locked, so nothing can be copied over it.
#[cfg(windows)]
fn close_running_hub() -> Result<(), String> {
    use windows_sys::Win32::Foundation::{CloseHandle, GetLastError, ERROR_ALREADY_EXISTS};
    use windows_sys::Win32::System::Threading::{CreateEventW, CreateMutexW, SetEvent};
    // The same names shell.rs uses for the single-instance mutex and its quit event.
    let wide = |text: &str| -> Vec<u16> { text.encode_utf16().chain(std::iter::once(0)).collect() };
    let mutex_name = wide("Local\\MaxAppsHub.Single");
    let quit_name = wide("Local\\MaxAppsHub.Quit");
    // True while a Hub holds the single-instance mutex. Our own handle is closed at once.
    let open = || -> bool {
        // SAFETY: the name is NUL-terminated and lives across the call; the handle is closed before returning.
        unsafe {
            let mutex = CreateMutexW(std::ptr::null(), 0, mutex_name.as_ptr());
            let already = GetLastError() == ERROR_ALREADY_EXISTS;
            CloseHandle(mutex);
            already
        }
    };
    if !open() {
        return Ok(());
    }
    // SAFETY: the name is NUL-terminated; the event handle is closed right after it is set.
    unsafe {
        let quit = CreateEventW(std::ptr::null(), 0, 0, quit_name.as_ptr());
        SetEvent(quit);
        CloseHandle(quit);
    }
    if wait_until_gone(|| open(), Duration::from_secs(15), Duration::from_millis(250)) {
        Ok(())
    } else {
        Err(tr(
            "El MaxApps Hub que está abierto no se cerró; no lo he reemplazado.",
            "The MaxApps Hub that is open did not close; I didn't replace it.",
        )
        .to_string())
    }
}

#[cfg(not(windows))]
fn close_running_hub() -> Result<(), String> {
    Ok(())
}

/// True when the Hub has been installed into its own folder with its entry.
pub fn hub_installed() -> bool {
    crate::install::portable_dir(HUB_FOLDER).is_some_and(|dir| dir.join(HUB_PROGRAM).is_file()) && is_registered(HUB_FOLDER)
}

/// Runs as the uninstaller: removes the shortcut and the entry, then the folder once this program has closed.
pub fn uninstall_self() -> Result<(), String> {
    let exe = std::env::current_exe().map_err(|_| tr("No encuentro el desinstalador", "I can't find the uninstaller").to_string())?;
    let dir = exe.parent().ok_or_else(|| tr("No encuentro la carpeta de la app", "I can't find the app's folder").to_string())?.to_path_buf();
    let folder = dir.file_name().and_then(|name| name.to_str()).ok_or_else(|| tr("Carpeta sin nombre", "Folder without a name").to_string())?;
    unregister(folder)?;
    remove_folder_later(&dir)
}

/// A program cannot delete the folder it runs from, so a shell waits a moment and then removes it.
fn remove_folder_later(dir: &Path) -> Result<(), String> {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        std::process::Command::new("cmd")
            .arg("/C")
            .raw_arg(format!("ping -n 3 127.0.0.1 >nul & rmdir /S /Q \"{}\"", dir.display()))
            .creation_flags(NO_WINDOW)
            .spawn()
            .map(|_| ())
            .map_err(|_| tr("No pude borrar la carpeta de la app.", "I couldn't delete the app's folder.").to_string())
    }
    #[cfg(not(windows))]
    {
        let _ = dir;
        Err(tr("Solo funciona en Windows.", "It only works on Windows.").to_string())
    }
}

fn same_file(a: &Path, b: &Path) -> bool {
    match (std::fs::canonicalize(a), std::fs::canonicalize(b)) {
        (Ok(a), Ok(b)) => a == b,
        _ => false,
    }
}

/// True when a process is running the program at `exe`.
pub fn is_running(exe: &Path) -> bool {
    !running_pids(exe).is_empty()
}

/// The ids of the processes running the program at `exe`. Only processes with the same file name are opened.
fn running_pids(exe: &Path) -> Vec<u32> {
    let mut pids = Vec::new();
    let Some(name) = exe.file_name() else {
        return pids;
    };
    // SAFETY: the snapshot is closed before returning; the entry's size is set as the API requires.
    unsafe {
        let snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snapshot == INVALID_HANDLE_VALUE {
            return pids;
        }
        let mut entry: PROCESSENTRY32W = std::mem::zeroed();
        entry.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
        let mut more = Process32FirstW(snapshot, &mut entry) != 0;
        while more {
            let len = entry.szExeFile.iter().position(|&c| c == 0).unwrap_or(entry.szExeFile.len());
            let process = OsString::from_wide(&entry.szExeFile[..len]);
            if process.eq_ignore_ascii_case(name) && program_path(entry.th32ProcessID).is_some_and(|path| same_file(&path, exe)) {
                pids.push(entry.th32ProcessID);
            }
            more = Process32NextW(snapshot, &mut entry) != 0;
        }
        CloseHandle(snapshot);
    }
    pids
}

/// Asks the program at `exe` to close, as its close button does, and waits for it to leave.
/// Err when it is still running after the wait: the caller must not install over it.
pub fn close_running(exe: &Path) -> Result<(), String> {
    use std::os::windows::process::CommandExt;
    for pid in running_pids(exe) {
        // Without /F, taskkill asks the program's windows to close. A program that stops on a prompt stays open and fails below.
        let _ = std::process::Command::new("taskkill")
            .arg("/PID")
            .arg(pid.to_string())
            .creation_flags(NO_WINDOW)
            .status();
    }
    if wait_until_gone(|| is_running(exe), Duration::from_secs(15), Duration::from_millis(250)) {
        Ok(())
    } else {
        Err(tr("No pude cerrar la app; no la actualicé.", "I couldn't close the app; I didn't update it.").to_string())
    }
}

/// Calls `running` every `step` until it says false (true, gone) or `timeout` passes (false, still there).
fn wait_until_gone(mut running: impl FnMut() -> bool, timeout: Duration, step: Duration) -> bool {
    let deadline = Instant::now() + timeout;
    while running() {
        if Instant::now() >= deadline {
            return false;
        }
        std::thread::sleep(step);
    }
    true
}

/// The full path of a process's program, when Windows lets us read it.
fn program_path(pid: u32) -> Option<PathBuf> {
    // SAFETY: the handle is closed before returning; `size` tells the call how big the buffer is.
    unsafe {
        let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if handle.is_null() {
            return None;
        }
        let mut buffer = vec![0u16; 32768];
        let mut size = buffer.len() as u32;
        let ok = QueryFullProcessImageNameW(handle, 0, buffer.as_mut_ptr(), &mut size) != 0;
        CloseHandle(handle);
        ok.then(|| PathBuf::from(OsString::from_wide(&buffer[..size as usize])))
    }
}

/// A shortcut to the program, written by Windows Script Host. The paths go in through
/// environment variables, so no quoting can break them.
#[cfg(windows)]
fn write_shortcut(path: &Path, target: &Path, work_dir: &Path) -> Result<(), String> {
    use std::os::windows::process::CommandExt;
    let status = std::process::Command::new("powershell.exe")
        .args(["-NoProfile", "-NonInteractive", "-Command"])
        .arg("$s=(New-Object -ComObject WScript.Shell).CreateShortcut($env:LNK_PATH); $s.TargetPath=$env:LNK_TARGET; $s.WorkingDirectory=$env:LNK_DIR; $s.IconLocation=$env:LNK_TARGET; $s.Save()")
        .env("LNK_PATH", path)
        .env("LNK_TARGET", target)
        .env("LNK_DIR", work_dir)
        .creation_flags(NO_WINDOW)
        .status()
        .map_err(|_| tr("No pude crear el acceso directo.", "I couldn't create the shortcut.").to_string())?;
    if status.success() {
        Ok(())
    } else {
        Err(tr("No pude crear el acceso directo.", "I couldn't create the shortcut.").to_string())
    }
}

#[cfg(not(windows))]
fn write_shortcut(_: &Path, _: &Path, _: &Path) -> Result<(), String> {
    Err(tr("Solo funciona en Windows.", "It only works on Windows.").to_string())
}

#[cfg(windows)]
fn write_entry(key: &str, entry: &Entry<'_>, uninstall: &str, size_kb: u32) -> Result<(), String> {
    use winreg::enums::HKEY_CURRENT_USER;
    use winreg::RegKey;
    let failed = || tr("No pude guardar la entrada en Aplicaciones instaladas.", "I couldn't save the entry in Installed apps.").to_string();
    let (entry_key, _) = RegKey::predef(HKEY_CURRENT_USER).create_subkey(format!("{UNINSTALL_ROOT}\\{key}")).map_err(|_| failed())?;
    let install_location = entry.dir.display().to_string();
    let icon = entry.program.display().to_string();
    entry_key.set_value("DisplayName", &entry.name).map_err(|_| failed())?;
    entry_key.set_value("DisplayVersion", &entry.version).map_err(|_| failed())?;
    entry_key.set_value("Publisher", &"MaxApps").map_err(|_| failed())?;
    entry_key.set_value("InstallLocation", &install_location).map_err(|_| failed())?;
    entry_key.set_value("DisplayIcon", &icon).map_err(|_| failed())?;
    entry_key.set_value("UninstallString", &uninstall).map_err(|_| failed())?;
    entry_key.set_value("EstimatedSize", &size_kb).map_err(|_| failed())?;
    entry_key.set_value("NoModify", &1u32).map_err(|_| failed())?;
    entry_key.set_value("NoRepair", &1u32).map_err(|_| failed())
}

#[cfg(not(windows))]
fn write_entry(_: &str, _: &Entry<'_>, _: &str, _: u32) -> Result<(), String> {
    Err(tr("Solo funciona en Windows.", "It only works on Windows.").to_string())
}

#[cfg(windows)]
fn display_name(key: &str) -> Option<String> {
    use winreg::enums::HKEY_CURRENT_USER;
    use winreg::RegKey;
    RegKey::predef(HKEY_CURRENT_USER)
        .open_subkey(format!("{UNINSTALL_ROOT}\\{key}"))
        .ok()?
        .get_value::<String, _>("DisplayName")
        .ok()
}

#[cfg(not(windows))]
fn display_name(_: &str) -> Option<String> {
    None
}

#[cfg(windows)]
fn remove_entry(key: &str) {
    use winreg::enums::HKEY_CURRENT_USER;
    use winreg::RegKey;
    let _ = RegKey::predef(HKEY_CURRENT_USER).delete_subkey_all(format!("{UNINSTALL_ROOT}\\{key}"));
}

#[cfg(not(windows))]
fn remove_entry(_: &str) {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_uninstaller_is_named_after_its_folder_and_runs_in_uninstall_mode() {
        let dir = Path::new(r"C:\Users\Max\AppData\Local\MaxAppsHub\apps\download-lovable");
        assert_eq!(key_name("download-lovable"), "MaxAppsHub-download-lovable");
        assert_eq!(
            uninstall_command(dir),
            format!("\"{}\\uninstall.exe\" --uninstall", dir.display())
        );
    }

    #[test]
    fn the_wait_ends_once_the_program_is_gone_and_gives_up_when_it_stays() {
        let mut checks = 0;
        assert!(wait_until_gone(|| { checks += 1; checks < 3 }, Duration::from_secs(5), Duration::ZERO));
        assert_eq!(checks, 3);
        assert!(!wait_until_gone(|| true, Duration::ZERO, Duration::ZERO));
    }

    #[test]
    fn the_install_flag_is_found_only_as_its_own_argument() {
        assert!(install_requested(["--install"]));
        assert!(install_requested(["--background", "--install"]));
        assert!(!install_requested(["--install-now"]));
        assert!(!install_requested(["--uninstall"]));
        assert!(!install_requested(Vec::<&str>::new()));
    }

    #[test]
    fn running_the_install_again_refreshes_the_copy_and_never_truncates_the_running_file() {
        let root = std::env::temp_dir().join(format!("maxapps-hub-copy-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let current = root.join("downloaded.exe");
        let program = root.join(HUB_PROGRAM);
        std::fs::write(&current, b"new build").unwrap();
        std::fs::write(&program, b"old build").unwrap();
        copy_program(&current, &program).unwrap();
        assert_eq!(std::fs::read(&program).unwrap(), b"new build");
        copy_program(&current, &program).unwrap(); // a second run gives the same result, without error
        assert_eq!(std::fs::read(&program).unwrap(), b"new build");
        copy_program(&program, &program).unwrap(); // already the program file: nothing is copied
        assert_eq!(std::fs::read(&program).unwrap(), b"new build");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn the_hub_registry_entry_has_a_fixed_name_so_a_second_install_replaces_it() {
        assert_eq!(key_name(HUB_FOLDER), "MaxAppsHub-maxapps-hub");
    }
}
