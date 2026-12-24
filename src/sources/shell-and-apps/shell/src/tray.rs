use std::cell::{Cell, RefCell};

use ros_common::icons::{self, Buffer};
use windows::core::{w, GUID, PCWSTR};
use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, RECT, WPARAM};
use windows::Win32::System::DataExchange::COPYDATASTRUCT;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::WindowsAndMessaging::{
    AllowSetForegroundWindow, CreateWindowExW, DefWindowProcW, IsWindow, PostMessageW, RegisterClassW, RegisterWindowMessageW, SendNotifyMessageW,
    SetWindowPos, HICON, HWND_BROADCAST, HWND_TOPMOST, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SWP_NOZORDER, WINDOW_EX_STYLE, WM_COPYDATA, WNDCLASSW, WS_CHILD, WS_EX_TOOLWINDOW,
    WS_POPUP,
};

use crate::util::{self, log};

#[derive(Clone)]
pub struct TrayIcon {
    pub id: i32,
    pub owner: isize,
    pub uid: u32,
    pub guid: Option<GUID>,
    pub callback: u32,
    pub version: u32,
    pub tip: String,
    pub icon: Option<Buffer>,
    pub hidden: bool,
}

thread_local! {
    pub static ICONS: RefCell<Vec<TrayIcon>> = const { RefCell::new(Vec::new()) };
    static PENDING: RefCell<Vec<Vec<u8>>> = const { RefCell::new(Vec::new()) };
    static NEXT_ID: Cell<i32> = const { Cell::new(1) };
    static TRAY_HWND: Cell<isize> = const { Cell::new(0) };
    static NOTIFY_HWND: Cell<isize> = const { Cell::new(0) };
    pub static AREA: Cell<(i32, i32, i32, i32)> = const { Cell::new((0, 0, 0, 0)) };
    static ON_CHANGE: RefCell<Option<Box<dyn Fn()>>> = const { RefCell::new(None) };
}

const NIM_ADD: u32 = 0;
const NIM_MODIFY: u32 = 1;
const NIM_DELETE: u32 = 2;
const NIM_SETVERSION: u32 = 4;
const NIF_MESSAGE: u32 = 0x01;
const NIF_ICON: u32 = 0x02;
const NIF_TIP: u32 = 0x04;
const NIF_STATE: u32 = 0x08;
const NIF_GUID: u32 = 0x20;
const NIS_HIDDEN: u32 = 0x01;

pub fn start(on_change: impl Fn() + 'static) {
    ON_CHANGE.with(|c| *c.borrow_mut() = Some(Box::new(on_change)));
    unsafe {
        let inst = GetModuleHandleW(None).unwrap_or_default();
        let wc = WNDCLASSW { lpfnWndProc: Some(tray_proc), hInstance: inst.into(), lpszClassName: w!("Shell_TrayWnd"), ..Default::default() };
        RegisterClassW(&wc);
        let wc2 = WNDCLASSW { lpfnWndProc: Some(def_proc), hInstance: inst.into(), lpszClassName: w!("TrayNotifyWnd"), ..Default::default() };
        RegisterClassW(&wc2);
        let h = CreateWindowExW(WS_EX_TOOLWINDOW, w!("Shell_TrayWnd"), PCWSTR::null(), WS_POPUP, 0, 0, 0, 0, None, None, Some(inst.into()), None);
        match h {
            Ok(h) => {
                TRAY_HWND.with(|c| c.set(h.0 as isize));
                if let Ok(n) = CreateWindowExW(WINDOW_EX_STYLE(0), w!("TrayNotifyWnd"), PCWSTR::null(), WS_CHILD, 0, 0, 0, 0, Some(h), None, Some(inst.into()), None) {
                    NOTIFY_HWND.with(|c| c.set(n.0 as isize));
                }
                raise(true);
                log("tray: Shell_TrayWnd ready");
            }
            Err(e) => log(&format!("tray: cannot create Shell_TrayWnd: {e}")),
        }
    }
}

pub fn raise(announce: bool) {
    let t = TRAY_HWND.with(|c| c.get());
    if t == 0 {
        return;
    }
    unsafe {
        let _ = SetWindowPos(HWND(t as *mut _), Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE);
        if announce {
            let msg = RegisterWindowMessageW(w!("TaskbarCreated"));
            let _ = SendNotifyMessageW(HWND_BROADCAST, msg, WPARAM(0), LPARAM(0));
        }
    }
}

pub fn place(bar: RECT, area: RECT) {
    AREA.with(|a| a.set((area.left, area.top, area.right, area.bottom)));
    let t = TRAY_HWND.with(|c| c.get());
    let n = NOTIFY_HWND.with(|c| c.get());
    unsafe {
        if t != 0 {
            let _ = SetWindowPos(HWND(t as *mut _), None, bar.left, bar.top, bar.right - bar.left, bar.bottom - bar.top, SWP_NOACTIVATE | SWP_NOZORDER);
        }
        if n != 0 {
            let _ = SetWindowPos(HWND(n as *mut _), None, area.left - bar.left, area.top - bar.top, area.right - area.left, area.bottom - area.top, SWP_NOACTIVATE | SWP_NOZORDER);
        }
    }
}

unsafe extern "system" fn tray_proc(h: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if msg == WM_COPYDATA && lp.0 != 0 {
        let cds = &*(lp.0 as *const COPYDATASTRUCT);
        let data = if cds.lpData.is_null() { &[][..] } else { std::slice::from_raw_parts(cds.lpData as *const u8, cds.cbData as usize) };
        match cds.dwData {
            1 => {
                PENDING.with(|p| p.borrow_mut().push(data.to_vec()));
                slint::Timer::single_shot(std::time::Duration::ZERO, process_pending);
                return LRESULT(1);
            }
            3 => {
                let which = u32_at(data, 4).unwrap_or(0);
                let (l, t, r, b) = AREA.with(|a| a.get());
                let (x, y) = if which == 2 { (r, b) } else { (l, t) };
                return LRESULT(((x as u16 as u32) | ((y as u16 as u32) << 16)) as isize);
            }
            0 => {
                let m = u32_at(data, 40).unwrap_or(u32::MAX);
                return LRESULT(if m == 4 { 2 } else { 0 });
            }
            _ => return LRESULT(0),
        }
    }
    DefWindowProcW(h, msg, wp, lp)
}

fn u32_at(d: &[u8], o: usize) -> Option<u32> {
    d.get(o..o + 4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
}

fn wstr_at(d: &[u8], o: usize, chars: usize) -> String {
    let end = (o + chars * 2).min(d.len());
    if o >= end {
        return String::new();
    }
    let w: Vec<u16> = d[o..end].chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
    util::from_wide(&w)
}

fn process_pending() {
    let batch: Vec<Vec<u8>> = PENDING.with(|p| std::mem::take(&mut *p.borrow_mut()));
    if batch.is_empty() {
        return;
    }
    let mut changed = false;
    for d in &batch {
        changed |= apply(d);
    }
    if changed {
        notify();
    }
}

fn notify() {
    ON_CHANGE.with(|c| {
        if let Some(f) = c.borrow().as_ref() {
            f();
        }
    });
}

fn apply(d: &[u8]) -> bool {
    let (Some(_magic), Some(message)) = (u32_at(d, 0), u32_at(d, 4)) else { return false };
    let n = &d[8.min(d.len())..];
    let cb = (u32_at(n, 0).unwrap_or(0) as usize).min(n.len());
    let n = &n[..cb];
    let (Some(owner), Some(uid), Some(flags)) = (u32_at(n, 4), u32_at(n, 8), u32_at(n, 12)) else { return false };
    let owner = owner as i32 as isize;
    let guid = if flags & NIF_GUID != 0 && n.len() >= 952 {
        let g = &n[936..952];
        let g = GUID::from_values(
            u32::from_le_bytes([g[0], g[1], g[2], g[3]]),
            u16::from_le_bytes([g[4], g[5]]),
            u16::from_le_bytes([g[6], g[7]]),
            [g[8], g[9], g[10], g[11], g[12], g[13], g[14], g[15]],
        );
        (g != GUID::zeroed()).then_some(g)
    } else {
        None
    };
    ICONS.with(|icons| {
        let mut icons = icons.borrow_mut();
        let pos = icons.iter().position(|i| match (guid, i.guid) {
            (Some(a), Some(b)) => a == b,
            _ => i.owner == owner && i.uid == uid,
        });
        match message {
            NIM_DELETE => {
                if let Some(p) = pos {
                    icons.remove(p);
                    return true;
                }
                false
            }
            NIM_SETVERSION => {
                if let Some(p) = pos {
                    icons[p].version = u32_at(n, 800).unwrap_or(0);
                }
                false
            }
            NIM_ADD | NIM_MODIFY => {
                let p = match pos {
                    Some(p) => p,
                    None if message == NIM_ADD || flags & NIF_ICON != 0 => {
                        let id = NEXT_ID.with(|c| {
                            let v = c.get();
                            c.set(v + 1);
                            v
                        });
                        icons.push(TrayIcon { id, owner, uid, guid, callback: 0, version: 0, tip: String::new(), icon: None, hidden: false });
                        icons.len() - 1
                    }
                    None => return false,
                };
                let i = &mut icons[p];
                if flags & NIF_MESSAGE != 0 {
                    i.callback = u32_at(n, 16).unwrap_or(0);
                }
                if flags & NIF_ICON != 0 {
                    let hicon = u32_at(n, 20).unwrap_or(0) as i32 as isize;
                    if hicon != 0 {
                        if let Some(b) = icons::hicon_to_buffer(HICON(hicon as *mut _)) {
                            i.icon = Some(b);
                        }
                    }
                }
                if flags & NIF_TIP != 0 {
                    i.tip = wstr_at(n, 24, if cb <= 152 { 64 } else { 128 });
                }
                if flags & NIF_STATE != 0 {
                    let (state, mask) = (u32_at(n, 280).unwrap_or(0), u32_at(n, 284).unwrap_or(0));
                    if mask & NIS_HIDDEN != 0 {
                        i.hidden = state & NIS_HIDDEN != 0;
                    }
                }
                true
            }
            _ => false,
        }
    })
}

pub fn prune() {
    raise(false);
    let removed = ICONS.with(|icons| {
        let mut icons = icons.borrow_mut();
        let before = icons.len();
        icons.retain(|i| unsafe { IsWindow(Some(HWND(i.owner as *mut _))).as_bool() });
        before != icons.len()
    });
    if removed {
        notify();
    }
}

pub enum Click {
    Left,
    Double,
    Right,
    Middle,
}

pub fn click(id: i32, kind: Click, x: i32, y: i32) {
    let Some(i) = ICONS.with(|icons| icons.borrow().iter().find(|i| i.id == id).cloned()) else { return };
    if i.callback == 0 {
        return;
    }
    let h = HWND(i.owner as *mut _);
    unsafe {
        let _ = AllowSetForegroundWindow(util::window_pid(h));
    }
    let post = |m: u32| unsafe {
        let (wp, lp) = if i.version >= 4 {
            (((x as u16 as u32) | ((y as u16 as u32) << 16)) as usize, ((m & 0xFFFF) | (i.uid << 16)) as isize)
        } else {
            (i.uid as usize, m as isize)
        };
        let _ = PostMessageW(Some(h), i.callback, WPARAM(wp), LPARAM(lp));
    };
    const WM_LBUTTONDOWN: u32 = 0x0201;
    const WM_LBUTTONUP: u32 = 0x0202;
    const WM_LBUTTONDBLCLK: u32 = 0x0203;
    const WM_RBUTTONDOWN: u32 = 0x0204;
    const WM_RBUTTONUP: u32 = 0x0205;
    const WM_MBUTTONDOWN: u32 = 0x0207;
    const WM_MBUTTONUP: u32 = 0x0208;
    const WM_CONTEXTMENU: u32 = 0x007B;
    const NIN_SELECT: u32 = 0x0400;
    match kind {
        Click::Left => {
            post(WM_LBUTTONDOWN);
            post(WM_LBUTTONUP);
            if i.version >= 4 {
                post(NIN_SELECT);
            }
        }
        Click::Double => {
            post(WM_LBUTTONDBLCLK);
            post(WM_LBUTTONUP);
        }
        Click::Right => {
            post(WM_RBUTTONDOWN);
            post(WM_RBUTTONUP);
            if i.version >= 4 {
                post(WM_CONTEXTMENU);
            }
        }
        Click::Middle => {
            post(WM_MBUTTONDOWN);
            post(WM_MBUTTONUP);
        }
    }
}

pub fn visible_icons() -> Vec<TrayIcon> {
    ICONS.with(|icons| icons.borrow().iter().filter(|i| !i.hidden && i.icon.is_some()).cloned().collect())
}

unsafe extern "system" fn def_proc(h: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    DefWindowProcW(h, msg, wp, lp)
}
