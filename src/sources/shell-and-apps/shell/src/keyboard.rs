use windows::core::PCWSTR;
use windows::Win32::Foundation::{HWND, LPARAM, WPARAM};
use windows::Win32::Globalization::{GetLocaleInfoEx, LCIDToLocaleName, LOCALE_SISO639LANGNAME};
use windows::Win32::UI::Input::KeyboardAndMouse::{ActivateKeyboardLayout, GetKeyboardLayout, GetKeyboardLayoutList, HKL, KLF_SETFORPROCESS};
use windows::Win32::UI::WindowsAndMessaging::{GetForegroundWindow, GetGUIThreadInfo, GetWindowThreadProcessId, PostMessageW, GUITHREADINFO, WM_INPUTLANGCHANGEREQUEST};

use crate::util::log;

fn layouts() -> Vec<HKL> {
    unsafe {
        let n = GetKeyboardLayoutList(None);
        let mut v = vec![HKL::default(); n.max(0) as usize];
        if !v.is_empty() {
            let n = GetKeyboardLayoutList(Some(&mut v));
            v.truncate(n.max(0) as usize);
        }
        v
    }
}

fn front() -> (HWND, u32) {
    unsafe {
        let fg = GetForegroundWindow();
        let tid = if fg.is_invalid() { 0 } else { GetWindowThreadProcessId(fg, None) };
        let mut g = GUITHREADINFO { cbSize: std::mem::size_of::<GUITHREADINFO>() as u32, ..Default::default() };
        if tid != 0 && GetGUIThreadInfo(tid, &mut g).is_ok() && !g.hwndFocus.is_invalid() {
            return (g.hwndFocus, tid);
        }
        (fg, tid)
    }
}

fn current(tid: u32) -> HKL {
    unsafe { GetKeyboardLayout(tid) }
}

pub fn label() -> String {
    if layouts().len() < 2 {
        return String::new();
    }
    let lang = (current(front().1).0 as usize & 0xFFFF) as u32;
    unsafe {
        let mut name = [0u16; 85];
        if LCIDToLocaleName(lang, Some(&mut name), 0) == 0 {
            return String::new();
        }
        let mut b = [0u16; 16];
        if GetLocaleInfoEx(PCWSTR(name.as_ptr()), LOCALE_SISO639LANGNAME, Some(&mut b)) == 0 {
            return String::new();
        }
        crate::util::from_wide(&b).to_uppercase()
    }
}

pub fn next() {
    let list = layouts();
    if list.len() < 2 {
        return;
    }
    let (h, tid) = front();
    let cur = current(tid);
    let i = list.iter().position(|l| *l == cur).map(|i| i + 1).unwrap_or(0) % list.len();
    let to = list[i];
    unsafe {
        let posted = !h.is_invalid() && PostMessageW(Some(h), WM_INPUTLANGCHANGEREQUEST, WPARAM(0), LPARAM(to.0 as isize)).is_ok();
        if !posted {
            let _ = ActivateKeyboardLayout(to, KLF_SETFORPROCESS);
        }
        log(&format!("keyboard: layout {:x} -> {:x}{}", cur.0 as usize, to.0 as usize, if posted { "" } else { " (own process)" }));
    }
}
