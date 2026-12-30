use std::collections::HashMap;

use ros_common::icons::{self, Buffer};
use windows::core::BOOL;
use windows::Win32::Foundation::{GetLastError, SetLastError, ERROR_ACCESS_DENIED, HWND, LPARAM, WIN32_ERROR, WPARAM};
use windows::Win32::Graphics::Dwm::{DwmGetWindowAttribute, DWMWA_CLOAKED};
use windows::Win32::Storage::EnhancedStorage::PKEY_AppUserModel_ID;
use windows::Win32::System::Com::CoTaskMemFree;
use windows::Win32::System::Com::StructuredStorage::PropVariantToStringAlloc;
use windows::Win32::UI::Shell::PropertiesSystem::{IPropertyStore, SHGetPropertyStoreForWindow};
use windows::Win32::UI::WindowsAndMessaging::{
    EnumWindows, GetClassLongPtrW, GetWindow, GetWindowLongPtrW, GetWindowTextLengthW, GetWindowTextW, IsIconic, IsWindow, IsWindowVisible,
    IsZoomed, PostMessageW, SendMessageTimeoutW, ShowWindowAsync, GCLP_HICON, GCLP_HICONSM, GWL_EXSTYLE, GWL_STYLE, GW_OWNER, HICON, ICON_BIG,
    ICON_SMALL, ICON_SMALL2, SMTO_ABORTIFHUNG, SMTO_BLOCK, SC_CLOSE, SC_MINIMIZE, SC_RESTORE, SHOW_WINDOW_CMD, SW_MINIMIZE, SW_RESTORE, WM_CLOSE, WM_GETICON, WM_SYSCOMMAND, WS_EX_APPWINDOW, WS_EX_NOACTIVATE,
    WS_EX_TOOLWINDOW, WS_MINIMIZEBOX,
};

use crate::util;

#[derive(Clone)]
pub struct Win {
    pub hwnd: isize,
    pub title: String,
    pub key: String,
    pub exe: String,
    pub aumid: Option<String>,
    pub icon: Option<Buffer>,
    pub flashing: bool,
}

impl Win {
    pub fn handle(&self) -> HWND {
        HWND(self.hwnd as *mut _)
    }
}

#[derive(Default)]
pub struct Tasks {
    pub wins: Vec<Win>,
    app_icons: HashMap<String, Option<Buffer>>,
}

pub fn is_task_window(h: HWND) -> bool {
    unsafe {
        if !IsWindowVisible(h).as_bool() {
            return false;
        }
        if util::window_pid(h) == std::process::id() {
            return false;
        }
        let mut cloaked = 0u32;
        if DwmGetWindowAttribute(h, DWMWA_CLOAKED, &mut cloaked as *mut _ as *mut _, 4).is_ok() && cloaked != 0 {
            return false;
        }
        let ex = GetWindowLongPtrW(h, GWL_EXSTYLE) as u32;
        if ex & WS_EX_APPWINDOW.0 != 0 {
            return true;
        }
        if GetWindow(h, GW_OWNER).is_ok_and(|o| !o.is_invalid()) {
            return false;
        }
        ex & (WS_EX_TOOLWINDOW.0 | WS_EX_NOACTIVATE.0) == 0
    }
}

unsafe extern "system" fn collect(h: HWND, lp: LPARAM) -> BOOL {
    let v = &mut *(lp.0 as *mut Vec<HWND>);
    if is_task_window(h) {
        v.push(h);
    }
    BOOL(1)
}

pub fn title_of(h: HWND) -> String {
    unsafe {
        let n = GetWindowTextLengthW(h);
        if n <= 0 {
            return String::new();
        }
        let mut b = vec![0u16; n as usize + 1];
        let got = GetWindowTextW(h, &mut b);
        String::from_utf16_lossy(&b[..got.max(0) as usize])
    }
}

fn aumid_of(h: HWND) -> Option<String> {
    unsafe {
        let store: IPropertyStore = SHGetPropertyStoreForWindow(h).ok()?;
        let v = store.GetValue(&PKEY_AppUserModel_ID).ok()?;
        let p = PropVariantToStringAlloc(&v).ok()?;
        let s = p.to_string().ok();
        CoTaskMemFree(Some(p.0 as *const _));
        s.filter(|s| !s.is_empty())
    }
}

fn window_icon(h: HWND) -> Option<Buffer> {
    unsafe {
        for kind in [ICON_BIG, ICON_SMALL2, ICON_SMALL] {
            let mut r = 0usize;
            let ok = SendMessageTimeoutW(h, WM_GETICON, WPARAM(kind as usize), LPARAM(0), SMTO_ABORTIFHUNG | SMTO_BLOCK, 100, Some(&mut r));
            if ok.0 != 0 && r != 0 {
                if let Some(b) = icons::hicon_to_buffer(HICON(r as *mut _)) {
                    return Some(b);
                }
            }
        }
        for idx in [GCLP_HICON, GCLP_HICONSM] {
            let r = GetClassLongPtrW(h, idx);
            if r != 0 {
                if let Some(b) = icons::hicon_to_buffer(HICON(r as *mut _)) {
                    return Some(b);
                }
            }
        }
        None
    }
}

impl Tasks {
    pub fn refresh(&mut self) -> bool {
        let mut now: Vec<HWND> = Vec::new();
        unsafe {
            let _ = EnumWindows(Some(collect), LPARAM(&mut now as *mut _ as isize));
        }
        let mut changed = false;
        let before = self.wins.len();
        self.wins.retain(|w| now.iter().any(|h| h.0 as isize == w.hwnd));
        changed |= self.wins.len() != before;
        for h in now.iter().rev() {
            let id = h.0 as isize;
            if let Some(w) = self.wins.iter_mut().find(|w| w.hwnd == id) {
                let t = title_of(*h);
                if t != w.title {
                    w.title = t;
                    changed = true;
                }
                continue;
            }
            let pid = util::window_pid(*h);
            let exe = util::process_path(pid).unwrap_or_default();
            let aumid = aumid_of(*h);
            let key = match &aumid {
                Some(a) if a.contains('!') => a.clone(),
                _ => exe.clone(),
            }
            .to_lowercase();
            let key = if key.is_empty() { format!("hwnd:{id}") } else { key };
            let icon = self.icon_for(*h, &exe, aumid.as_deref());
            self.wins.push(Win { hwnd: id, title: title_of(*h), key, exe, aumid, icon, flashing: false });
            changed = true;
        }
        changed
    }

    fn icon_for(&mut self, h: HWND, exe: &str, aumid: Option<&str>) -> Option<Buffer> {
        if let Some(a) = aumid {
            if a.contains('!') {
                let key = format!("aumid:{a}");
                if let Some(i) = self.app_icons.get(&key) {
                    if i.is_some() {
                        return i.clone();
                    }
                } else {
                    let i = icons::shell_item_image(&format!(r"shell:AppsFolder\{a}"), 32, false);
                    self.app_icons.insert(key, i.clone());
                    if i.is_some() {
                        return i;
                    }
                }
            }
        }
        if let Some(i) = window_icon(h) {
            return Some(i);
        }
        if exe.is_empty() {
            return None;
        }
        self.app_icons.entry(exe.to_lowercase()).or_insert_with(|| icons::file_icon(exe, true, false)).clone()
    }

    pub fn reload_icon(&mut self, id: isize) {
        let Some(i) = self.wins.iter().position(|w| w.hwnd == id) else { return };
        let (exe, aumid) = (self.wins[i].exe.clone(), self.wins[i].aumid.clone());
        let icon = self.icon_for(HWND(id as *mut _), &exe, aumid.as_deref());
        if icon.is_some() {
            self.wins[i].icon = icon;
        }
    }

    pub fn set_flashing(&mut self, id: isize, on: bool) -> bool {
        match self.wins.iter_mut().find(|w| w.hwnd == id) {
            Some(w) if w.flashing != on => {
                w.flashing = on;
                true
            }
            _ => false,
        }
    }
}

fn show(h: HWND, cmd: SHOW_WINDOW_CMD, sys: u32) {
    unsafe {
        SetLastError(WIN32_ERROR(0));
        let _ = ShowWindowAsync(h, cmd);
        if GetLastError() == ERROR_ACCESS_DENIED {
            let _ = PostMessageW(Some(h), WM_SYSCOMMAND, WPARAM(sys as usize), LPARAM(0));
        }
    }
}

pub fn activate(h: HWND) {
    unsafe {
        if IsIconic(h).as_bool() {
            show(h, SW_RESTORE, SC_RESTORE);
        }
    }
    util::force_foreground(h);
}

pub fn minimize(h: HWND) {
    show(h, SW_MINIMIZE, SC_MINIMIZE);
}

pub fn restore(h: HWND) {
    show(h, SW_RESTORE, SC_RESTORE);
}

pub fn close(h: HWND) {
    unsafe {
        if PostMessageW(Some(h), WM_CLOSE, WPARAM(0), LPARAM(0)).is_err() {
            let _ = PostMessageW(Some(h), WM_SYSCOMMAND, WPARAM(SC_CLOSE as usize), LPARAM(0));
        }
    }
}

pub fn can_minimize(h: HWND) -> bool {
    unsafe { IsWindow(Some(h)).as_bool() && !IsIconic(h).as_bool() && GetWindowLongPtrW(h, GWL_STYLE) as u32 & WS_MINIMIZEBOX.0 != 0 }
}

pub fn is_minimized(h: HWND) -> bool {
    unsafe { IsIconic(h).as_bool() }
}

#[allow(dead_code)]
pub fn is_maximized(h: HWND) -> bool {
    unsafe { IsZoomed(h).as_bool() }
}
