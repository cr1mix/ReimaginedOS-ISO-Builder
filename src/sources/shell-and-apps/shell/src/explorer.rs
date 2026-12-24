use std::time::{Duration, Instant};

use windows::core::{w, PCWSTR};
use windows::Win32::Foundation::HWND;
use windows::Win32::UI::WindowsAndMessaging::{FindWindowExW, IsWindowVisible, ShowWindow, SW_HIDE, SW_SHOWNA};

use crate::util::{self, log};

pub fn enabled() -> bool {
    util::reg_dword(false, r"Software\ReimaginedOS\Shell", "HostExplorer").unwrap_or(1) != 0
}

fn is_explorer(h: HWND) -> bool {
    let pid = util::window_pid(h);
    pid != 0
        && pid != std::process::id()
        && util::process_path(pid).is_some_and(|p| p.to_lowercase().ends_with(r"\explorer.exe"))
}

fn windows_of(class: PCWSTR) -> Vec<HWND> {
    let mut out = Vec::new();
    let mut prev: Option<HWND> = None;
    unsafe {
        while let Ok(h) = FindWindowExW(None, prev, class, PCWSTR::null()) {
            if h.is_invalid() {
                break;
            }
            if is_explorer(h) {
                out.push(h);
            }
            prev = Some(h);
        }
    }
    out
}

pub fn tray() -> Option<HWND> {
    windows_of(w!("Shell_TrayWnd")).into_iter().next()
}

pub fn ensure_started() -> bool {
    if tray().is_some() {
        hide();
        return true;
    }
    log("explorer: starting it as the hidden helper shell");
    crate::session::start_explorer();
    let t0 = Instant::now();
    while t0.elapsed() < Duration::from_secs(20) {
        std::thread::sleep(Duration::from_millis(40));
        if tray().is_some() {
            hide();
            for _ in 0..25 {
                std::thread::sleep(Duration::from_millis(40));
                hide();
            }
            log(&format!("explorer: ready after {} ms", t0.elapsed().as_millis()));
            return true;
        }
    }
    log("explorer: no taskbar after 20 s");
    false
}

pub fn hide() -> bool {
    let mut any = false;
    for class in [w!("Shell_TrayWnd"), w!("Shell_SecondaryTrayWnd"), w!("Progman"), w!("WorkerW")] {
        for h in windows_of(class) {
            unsafe {
                if IsWindowVisible(h).as_bool() {
                    let _ = ShowWindow(h, SW_HIDE);
                    any = true;
                }
            }
        }
    }
    any
}

pub fn show() {
    for class in [w!("Progman"), w!("Shell_TrayWnd"), w!("Shell_SecondaryTrayWnd")] {
        for h in windows_of(class) {
            unsafe {
                let _ = ShowWindow(h, SW_SHOWNA);
            }
        }
    }
}
