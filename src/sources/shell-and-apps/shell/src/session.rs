use std::time::{Duration, Instant};

use windows::core::{HSTRING, PCWSTR};
use windows::Win32::Foundation::{CloseHandle, HANDLE, LUID, RECT};
use windows::Win32::Security::{AdjustTokenPrivileges, LookupPrivilegeValueW, SE_PRIVILEGE_ENABLED, TOKEN_ADJUST_PRIVILEGES, TOKEN_PRIVILEGES, TOKEN_QUERY};
use windows::Win32::System::Registry::{
    RegCloseKey, RegCreateKeyExW, RegDeleteTreeW, RegDeleteValueW, RegEnumValueW, RegOpenKeyExW, RegQueryValueExW, RegSetValueExW, HKEY,
    HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, KEY_ALL_ACCESS, KEY_READ, KEY_SET_VALUE, KEY_WOW64_32KEY, KEY_WOW64_64KEY, REG_DWORD,
    REG_OPTION_NON_VOLATILE, REG_OPTION_VOLATILE, REG_SZ, REG_VALUE_TYPE,
};
use windows::Win32::System::Shutdown::{ExitWindowsEx, LockWorkStation, EWX_LOGOFF, EWX_POWEROFF, EWX_REBOOT, EXIT_WINDOWS_FLAGS, SHTDN_REASON_FLAG_PLANNED};
use windows::Win32::System::Threading::{
    CreateProcessW, GetCurrentProcess, OpenEventW, OpenProcessToken, SetEvent, PROCESS_CREATION_FLAGS, PROCESS_INFORMATION, STARTUPINFOW,
    SYNCHRONIZATION_ACCESS_RIGHTS,
};
use windows::Win32::UI::WindowsAndMessaging::{
    GetSystemMetrics, SystemParametersInfoW, MINIMIZEDMETRICS, SM_SHUTTINGDOWN, SPIF_SENDCHANGE, SPI_GETMINIMIZEDMETRICS, SPI_SETMINIMIZEDMETRICS,
    SPI_SETWORKAREA, SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS,
};

use crate::util::{self, log};

pub fn watchdog() -> i32 {
    log("watchdog: start");
    let exe = util::exe_path();
    let mut crashes: Vec<Instant> = Vec::new();
    loop {
        let status = match std::process::Command::new(&exe).arg("--shell").status() {
            Ok(s) => s,
            Err(e) => {
                log(&format!("watchdog: cannot start the shell: {e}"));
                break;
            }
        };
        if unsafe { GetSystemMetrics(SM_SHUTTINGDOWN) } != 0 {
            return 0;
        }
        if status.success() {
            log("watchdog: shell exited normally");
            return 0;
        }
        crashes.push(Instant::now());
        crashes.retain(|t| t.elapsed() < Duration::from_secs(120));
        log(&format!("watchdog: shell ended with {:?}, restart #{}", status.code(), crashes.len()));
        if crashes.len() >= 4 {
            break;
        }
        std::thread::sleep(Duration::from_millis(800));
    }
    log("watchdog: falling back to Explorer");
    if crate::explorer::tray().is_some() {
        crate::explorer::show();
    } else {
        start_explorer();
    }
    1
}

pub fn start_explorer() {
    let _ = std::process::Command::new(format!(r"{}\explorer.exe", util::windows_dir())).spawn();
}

fn open(root: HKEY, path: &str, access: windows::Win32::System::Registry::REG_SAM_FLAGS) -> Option<HKEY> {
    let mut k = HKEY::default();
    unsafe { RegOpenKeyExW(root, &HSTRING::from(path), None, access, &mut k).ok().ok().map(|_| k) }
}

fn create(root: HKEY, path: &str, volatile: bool) -> Option<HKEY> {
    let mut k = HKEY::default();
    let opt = if volatile { REG_OPTION_VOLATILE } else { REG_OPTION_NON_VOLATILE };
    unsafe { RegCreateKeyExW(root, &HSTRING::from(path), None, PCWSTR::null(), opt, KEY_ALL_ACCESS, None, &mut k, None).ok().ok().map(|_| k) }
}

fn set_sz(k: HKEY, name: &str, val: &str) {
    let w: Vec<u16> = val.encode_utf16().chain(Some(0)).collect();
    let b = unsafe { std::slice::from_raw_parts(w.as_ptr() as *const u8, w.len() * 2) };
    unsafe {
        let _ = RegSetValueExW(k, &HSTRING::from(name), None, REG_SZ, Some(b));
    }
}

fn values(k: HKEY) -> Vec<(String, Vec<u8>, REG_VALUE_TYPE)> {
    let mut out = Vec::new();
    for i in 0.. {
        let mut name = [0u16; 512];
        let mut nlen = name.len() as u32;
        let mut ty = REG_VALUE_TYPE::default();
        let mut data = vec![0u8; 8192];
        let mut dlen = data.len() as u32;
        let r = unsafe { RegEnumValueW(k, i, Some(windows::core::PWSTR(name.as_mut_ptr())), &mut nlen, None, Some(&mut ty.0), Some(data.as_mut_ptr()), Some(&mut dlen)) };
        if r.is_err() {
            break;
        }
        data.truncate(dlen as usize);
        out.push((String::from_utf16_lossy(&name[..nlen as usize]), data, ty));
    }
    out
}

fn wide_bytes_to_string(b: &[u8]) -> String {
    let w: Vec<u16> = b.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
    util::from_wide(&w)
}

pub fn first_start_this_session() -> bool {
    if let Some(p) = create(HKEY_CURRENT_USER, r"Software\ReimaginedOS", false) {
        unsafe {
            let _ = RegCloseKey(p);
        }
    }
    let Some(k) = create(HKEY_CURRENT_USER, r"Software\ReimaginedOS\Session", true) else { return true };
    let mut ty = REG_VALUE_TYPE::default();
    let seen = unsafe { RegQueryValueExW(k, &HSTRING::from("StartupRan"), None, Some(&mut ty), None, None).is_ok() };
    if !seen {
        let one = 1u32.to_le_bytes();
        unsafe {
            let _ = RegSetValueExW(k, &HSTRING::from("StartupRan"), None, REG_DWORD, Some(&one));
        }
    }
    unsafe {
        let _ = RegCloseKey(k);
    }
    !seen
}

pub fn run_startup_apps() {
    let approved = |sub: &str, name: &str| -> bool {
        for root in [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE] {
            if let Some(k) = open(root, &format!(r"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\{sub}"), KEY_READ) {
                let v = values(k);
                unsafe {
                    let _ = RegCloseKey(k);
                }
                if let Some((_, d, _)) = v.iter().find(|(n, _, _)| n.eq_ignore_ascii_case(name)) {
                    if d.first().is_some_and(|b| b & 1 == 1) {
                        return false;
                    }
                }
            }
        }
        true
    };
    let mut n = 0;
    for (root, wow, sub) in [(HKEY_LOCAL_MACHINE, KEY_WOW64_64KEY, "Run"), (HKEY_LOCAL_MACHINE, KEY_WOW64_32KEY, "Run32"), (HKEY_CURRENT_USER, KEY_WOW64_64KEY, "Run")] {
        if let Some(k) = open(root, r"Software\Microsoft\Windows\CurrentVersion\Run", KEY_READ | wow) {
            for (name, data, _) in values(k) {
                if approved(sub, &name) && run_command(&wide_bytes_to_string(&data)) {
                    n += 1;
                }
            }
            unsafe {
                let _ = RegCloseKey(k);
            }
        }
    }
    for root in [HKEY_LOCAL_MACHINE, HKEY_CURRENT_USER] {
        if let Some(k) = open(root, r"Software\Microsoft\Windows\CurrentVersion\RunOnce", KEY_READ | KEY_SET_VALUE) {
            for (name, data, _) in values(k) {
                unsafe {
                    let _ = RegDeleteValueW(k, &HSTRING::from(name.as_str()));
                }
                if run_command(&wide_bytes_to_string(&data)) {
                    n += 1;
                }
            }
            unsafe {
                let _ = RegCloseKey(k);
            }
        }
    }
    let folders = [
        util::known_folder(&windows::Win32::UI::Shell::FOLDERID_CommonStartup),
        util::known_folder(&windows::Win32::UI::Shell::FOLDERID_Startup),
    ];
    for dir in folders.into_iter().flatten() {
        if let Ok(rd) = std::fs::read_dir(&dir) {
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                if name.eq_ignore_ascii_case("desktop.ini") || !approved("StartupFolder", &name) {
                    continue;
                }
                util::launch(&e.path().to_string_lossy(), None, false);
                n += 1;
            }
        }
    }
    log(&format!("startup apps started: {n}"));
}

fn run_command(cmd: &str) -> bool {
    let line = util::expand_env(cmd.trim());
    if line.is_empty() {
        return false;
    }
    let mut w: Vec<u16> = line.encode_utf16().chain(Some(0)).collect();
    let si = STARTUPINFOW { cb: std::mem::size_of::<STARTUPINFOW>() as u32, ..Default::default() };
    let mut pi = PROCESS_INFORMATION::default();
    let ok = unsafe { CreateProcessW(PCWSTR::null(), Some(windows::core::PWSTR(w.as_mut_ptr())), None, None, false, PROCESS_CREATION_FLAGS(0), None, PCWSTR::null(), &si, &mut pi) };
    match ok {
        Ok(()) => {
            unsafe {
                let _ = CloseHandle(pi.hProcess);
                let _ = CloseHandle(pi.hThread);
            }
            true
        }
        Err(_) => {
            util::launch(&line, None, false);
            true
        }
    }
}

pub fn signal_shell_ready() {
    for name in ["ShellDesktopSwitchEvent", "msgina: ShellReadyEvent", "Global\\msgina: ShellReadyEvent"] {
        unsafe {
            if let Ok(h) = OpenEventW(SYNCHRONIZATION_ACCESS_RIGHTS(0x0002), false, &HSTRING::from(name)) {
                let _ = SetEvent(h);
                let _ = CloseHandle(h);
            }
        }
    }
}

pub fn register_folder_handler() {
    let cmd = format!("\"{}\" --files \"%1\"", util::exe_path());
    for verb in ["open", "explore"] {
        if let Some(k) = create(HKEY_CURRENT_USER, &format!(r"Software\Classes\Folder\shell\{verb}"), false) {
            if verb == "open" {
                set_sz(k, "MultiSelectModel", "Document");
            }
            unsafe {
                let _ = RegCloseKey(k);
            }
        }
        if let Some(k) = create(HKEY_CURRENT_USER, &format!(r"Software\Classes\Folder\shell\{verb}\command"), false) {
            set_sz(k, "", &cmd);
            set_sz(k, "DelegateExecute", "");
            unsafe {
                let _ = RegCloseKey(k);
            }
        }
    }
    log("folder handler registered");
}

pub fn unregister_folder_handler() {
    for verb in ["open", "explore"] {
        unsafe {
            let _ = RegDeleteTreeW(HKEY_CURRENT_USER, &HSTRING::from(format!(r"Software\Classes\Folder\shell\{verb}")));
        }
    }
}

pub fn hide_minimized_windows() {
    unsafe {
        let mut mm = MINIMIZEDMETRICS { cbSize: std::mem::size_of::<MINIMIZEDMETRICS>() as u32, ..Default::default() };
        let _ = SystemParametersInfoW(SPI_GETMINIMIZEDMETRICS, mm.cbSize, Some(&mut mm as *mut _ as *mut _), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0));
        mm.iArrange = windows::Win32::UI::WindowsAndMessaging::MINIMIZEDMETRICS_ARRANGE(mm.iArrange.0 | 0x0008);
        let _ = SystemParametersInfoW(SPI_SETMINIMIZEDMETRICS, mm.cbSize, Some(&mut mm as *mut _ as *mut _), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0));
    }
}

pub fn set_work_area(r: RECT) {
    let mut r = r;
    unsafe {
        let _ = SystemParametersInfoW(SPI_SETWORKAREA, 0, Some(&mut r as *mut _ as *mut _), SPIF_SENDCHANGE);
    }
}

pub enum Power {
    Lock,
    SignOut,
    Sleep,
    Restart,
    ShutDown,
}

pub fn power(p: Power) {
    unsafe {
        match p {
            Power::Lock => {
                let _ = LockWorkStation();
            }
            Power::SignOut => {
                unregister_folder_handler();
                let _ = ExitWindowsEx(EWX_LOGOFF, SHTDN_REASON_FLAG_PLANNED);
            }
            Power::Sleep => {
                let _ = windows::Win32::System::Power::SetSuspendState(false, false, false);
            }
            Power::Restart => exit_windows(EWX_REBOOT),
            Power::ShutDown => exit_windows(EWX_POWEROFF),
        }
    }
}

fn exit_windows(f: EXIT_WINDOWS_FLAGS) {
    unsafe {
        let mut tok = HANDLE::default();
        if OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &mut tok).is_ok() {
            let mut luid = LUID::default();
            if LookupPrivilegeValueW(PCWSTR::null(), &HSTRING::from("SeShutdownPrivilege"), &mut luid).is_ok() {
                let mut tp = TOKEN_PRIVILEGES { PrivilegeCount: 1, ..Default::default() };
                tp.Privileges[0].Luid = luid;
                tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
                let _ = AdjustTokenPrivileges(tok, false, Some(&tp), 0, None, None);
            }
            let _ = CloseHandle(tok);
        }
        unregister_folder_handler();
        if ExitWindowsEx(f, SHTDN_REASON_FLAG_PLANNED).is_err() {
            log("power: ExitWindowsEx failed");
        }
    }
}

pub fn can_sleep() -> bool {
    let mut caps = windows::Win32::System::Power::SYSTEM_POWER_CAPABILITIES::default();
    unsafe {
        if !windows::Win32::System::Power::GetPwrCapabilities(&mut caps) {
            return false;
        }
    }
    caps.SystemS1 || caps.SystemS2 || caps.SystemS3 || caps.AoAc
}
