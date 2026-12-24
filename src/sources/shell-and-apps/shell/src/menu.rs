use windows::core::{w, HSTRING, PCSTR};
use windows::Win32::Foundation::{HWND, LPARAM, POINT, WPARAM};
use windows::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};
use windows::Win32::UI::WindowsAndMessaging::{
    AppendMenuW, CreatePopupMenu, DestroyMenu, GetCursorPos, PostMessageW, SetForegroundWindow, TrackPopupMenuEx, HMENU, MF_CHECKED, MF_GRAYED,
    MF_POPUP, MF_SEPARATOR, MF_STRING, TPM_BOTTOMALIGN, TPM_LEFTALIGN, TPM_RETURNCMD, TPM_RIGHTBUTTON, WM_NULL,
};

pub enum Item {
    Cmd(u32, String),
    Disabled(u32, String),
    Check(u32, String, bool),
    Sub(String, Vec<Item>),
    Sep,
}

pub fn cmd(id: u32, s: &str) -> Item {
    Item::Cmd(id, s.to_string())
}

pub fn init_dark() {
    unsafe {
        let Ok(ux) = LoadLibraryW(w!("uxtheme.dll")) else { return };
        if let Some(f) = GetProcAddress(ux, PCSTR(135 as *const u8)) {
            let set_mode: extern "system" fn(i32) -> i32 = std::mem::transmute(f);
            set_mode(2);
        }
        if let Some(f) = GetProcAddress(ux, PCSTR(136 as *const u8)) {
            let flush: extern "system" fn() = std::mem::transmute(f);
            flush();
        }
    }
}

fn build(items: &[Item]) -> HMENU {
    unsafe {
        let m = CreatePopupMenu().unwrap_or_default();
        for it in items {
            let _ = match it {
                Item::Cmd(id, s) => AppendMenuW(m, MF_STRING, *id as usize, &HSTRING::from(s.as_str())),
                Item::Disabled(id, s) => AppendMenuW(m, MF_STRING | MF_GRAYED, *id as usize, &HSTRING::from(s.as_str())),
                Item::Check(id, s, on) => AppendMenuW(m, if *on { MF_STRING | MF_CHECKED } else { MF_STRING }, *id as usize, &HSTRING::from(s.as_str())),
                Item::Sub(s, sub) => AppendMenuW(m, MF_STRING | MF_POPUP, build(sub).0 as usize, &HSTRING::from(s.as_str())),
                Item::Sep => AppendMenuW(m, MF_SEPARATOR, 0, &HSTRING::new()),
            };
        }
        m
    }
}

pub fn track(owner: HWND, items: &[Item], above: bool) -> u32 {
    let mut p = POINT::default();
    unsafe {
        let _ = GetCursorPos(&mut p);
    }
    track_at(owner, items, p.x, p.y, above)
}

pub fn track_at(owner: HWND, items: &[Item], x: i32, y: i32, above: bool) -> u32 {
    unsafe {
        let m = build(items);
        crate::util::force_foreground(owner);
        let _ = SetForegroundWindow(owner);
        let mut flags = TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_LEFTALIGN;
        if above {
            flags |= TPM_BOTTOMALIGN;
        }
        let r = TrackPopupMenuEx(m, flags.0, x, y, owner, None);
        let _ = PostMessageW(Some(owner), WM_NULL, WPARAM(0), LPARAM(0));
        let _ = DestroyMenu(m);
        r.0 as u32
    }
}
