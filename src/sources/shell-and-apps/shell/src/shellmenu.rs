use std::cell::{Cell, RefCell};

use windows::core::{w, Interface, HSTRING, PCSTR, PCWSTR};
use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, WPARAM};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::Shell::Common::ITEMIDLIST;
use windows::Win32::UI::Shell::{
    IContextMenu, IContextMenu2, IContextMenu3, IShellFolder, ILFree, SHBindToParent, SHParseDisplayName, CMF_EXPLORE, CMF_EXTENDEDVERBS, CMF_NORMAL,
    CMIC_MASK_PTINVOKE, CMIC_MASK_SHIFT_DOWN, CMIC_MASK_CONTROL_DOWN, CMINVOKECOMMANDINFO, CMINVOKECOMMANDINFOEX,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CreatePopupMenu, CreateWindowExW, DefWindowProcW, DestroyMenu, GetCursorPos, InsertMenuW, PostMessageW, RegisterClassW, SetForegroundWindow,
    TrackPopupMenuEx, HMENU, MF_BYPOSITION, MF_SEPARATOR, MF_STRING, TPM_RETURNCMD, TPM_RIGHTBUTTON, WM_DRAWITEM, WM_INITMENUPOPUP, WM_MEASUREITEM,
    WM_MENUCHAR, WM_NULL, WNDCLASSW, WS_EX_TOOLWINDOW, WS_POPUP, SW_SHOWNORMAL,
};

use crate::util::{self, log};

const CMIC_MASK_UNICODE: u32 = 0x4000;

thread_local! {
    static OWNER: Cell<isize> = const { Cell::new(0) };
    static ACTIVE: RefCell<Option<IContextMenu>> = const { RefCell::new(None) };
}

pub fn owner() -> HWND {
    let h = OWNER.with(|c| c.get());
    if h != 0 {
        return HWND(h as *mut _);
    }
    unsafe {
        let inst = GetModuleHandleW(None).unwrap_or_default();
        let wc = WNDCLASSW { lpfnWndProc: Some(owner_proc), hInstance: inst.into(), lpszClassName: w!("ReimaginedOS.MenuOwner"), ..Default::default() };
        RegisterClassW(&wc);
        let h = CreateWindowExW(WS_EX_TOOLWINDOW, w!("ReimaginedOS.MenuOwner"), PCWSTR::null(), WS_POPUP, 0, 0, 0, 0, None, None, Some(inst.into()), None)
            .unwrap_or_default();
        OWNER.with(|c| c.set(h.0 as isize));
        h
    }
}

unsafe extern "system" fn owner_proc(h: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if matches!(msg, WM_INITMENUPOPUP | WM_DRAWITEM | WM_MEASUREITEM | WM_MENUCHAR) {
        let cm = ACTIVE.with(|a| a.borrow().clone());
        if let Some(cm) = cm {
            if let Ok(c3) = cm.cast::<IContextMenu3>() {
                let mut r = LRESULT(0);
                if c3.HandleMenuMsg2(msg, wp, lp, Some(&mut r)).is_ok() {
                    return r;
                }
            } else if let Ok(c2) = cm.cast::<IContextMenu2>() {
                if c2.HandleMenuMsg(msg, wp, lp).is_ok() {
                    return LRESULT(0);
                }
            }
        }
    }
    DefWindowProcW(h, msg, wp, lp)
}

struct Pidl(*mut ITEMIDLIST);
impl Drop for Pidl {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe { ILFree(Some(self.0)) };
        }
    }
}

fn parse(path: &str) -> Option<Pidl> {
    let mut p: *mut ITEMIDLIST = std::ptr::null_mut();
    unsafe { SHParseDisplayName(&HSTRING::from(path), None, &mut p, 0, None).ok()? };
    (!p.is_null()).then_some(Pidl(p))
}

pub struct Extra {
    pub id: u32,
    pub text: String,
}

pub const FIRST_SHELL_ID: u32 = 1000;

pub enum Chosen {
    None,
    Extra(u32),
    Shell(String),
}

pub fn show(paths: &[String], extra: &[Extra], own_verbs: &[&str]) -> Chosen {
    if paths.is_empty() {
        return Chosen::None;
    }
    let pidls: Vec<Pidl> = paths.iter().filter_map(|p| parse(p)).collect();
    if pidls.len() != paths.len() {
        log(&format!("context menu: cannot parse {}", paths.join(", ")));
        return Chosen::None;
    }
    unsafe {
        let mut last: *mut ITEMIDLIST = std::ptr::null_mut();
        let folder: IShellFolder = match SHBindToParent(pidls[0].0, Some(&mut last)) {
            Ok(f) => f,
            Err(e) => {
                log(&format!("context menu: {e}"));
                return Chosen::None;
            }
        };
        let mut children: Vec<*const ITEMIDLIST> = vec![last];
        for p in &pidls[1..] {
            let mut l: *mut ITEMIDLIST = std::ptr::null_mut();
            if SHBindToParent::<IShellFolder>(p.0, Some(&mut l)).is_ok() {
                children.push(l);
            }
        }
        let owner = owner();
        let cm: IContextMenu = match folder.GetUIObjectOf(owner, &children, None) {
            Ok(c) => c,
            Err(e) => {
                log(&format!("context menu: GetUIObjectOf: {e}"));
                return Chosen::None;
            }
        };
        let menu = CreatePopupMenu().unwrap_or_default();
        let mut flags = CMF_NORMAL | CMF_EXPLORE;
        if util::shift_down() {
            flags |= CMF_EXTENDEDVERBS;
        }
        let _ = cm.QueryContextMenu(menu, 0, FIRST_SHELL_ID, 0x7FFF, flags);
        insert_extra(menu, extra);
        let r = track(menu, &cm, owner);
        let res = if r == 0 {
            Chosen::None
        } else if r < FIRST_SHELL_ID {
            Chosen::Extra(r)
        } else {
            let verb = verb_of(&cm, r - FIRST_SHELL_ID);
            if own_verbs.iter().any(|v| verb.eq_ignore_ascii_case(v)) {
                Chosen::Shell(verb)
            } else {
                invoke(&cm, owner, r - FIRST_SHELL_ID, paths.first().and_then(|p| std::path::Path::new(p).parent()).map(|d| d.to_string_lossy().into_owned()));
                Chosen::Shell(verb)
            }
        };
        let _ = DestroyMenu(menu);
        res
    }
}

unsafe fn insert_extra(menu: HMENU, extra: &[Extra]) {
    if extra.is_empty() {
        return;
    }
    for (i, e) in extra.iter().enumerate() {
        let _ = InsertMenuW(menu, i as u32, MF_BYPOSITION | MF_STRING, e.id as usize, &HSTRING::from(e.text.as_str()));
    }
    let _ = InsertMenuW(menu, extra.len() as u32, MF_BYPOSITION | MF_SEPARATOR, 0, PCWSTR::null());
}

unsafe fn track(menu: HMENU, cm: &IContextMenu, owner: HWND) -> u32 {
    let mut p = POINT::default();
    let _ = GetCursorPos(&mut p);
    util::force_foreground(owner);
    let _ = SetForegroundWindow(owner);
    ACTIVE.with(|a| *a.borrow_mut() = Some(cm.clone()));
    let r = TrackPopupMenuEx(menu, (TPM_RETURNCMD | TPM_RIGHTBUTTON).0, p.x, p.y, owner, None);
    ACTIVE.with(|a| *a.borrow_mut() = None);
    let _ = PostMessageW(Some(owner), WM_NULL, WPARAM(0), LPARAM(0));
    r.0 as u32
}

fn verb_of(cm: &IContextMenu, offset: u32) -> String {
    let mut buf = [0u16; 128];
    unsafe {
        if cm.GetCommandString(offset as usize, 4, None, windows::core::PSTR(buf.as_mut_ptr() as *mut u8), buf.len() as u32).is_ok() {
            return util::from_wide(&buf);
        }
    }
    String::new()
}

unsafe fn invoke(cm: &IContextMenu, owner: HWND, offset: u32, dir: Option<String>) {
    let mut p = POINT::default();
    let _ = GetCursorPos(&mut p);
    let dirw = dir.map(HSTRING::from);
    let mut mask = CMIC_MASK_UNICODE | CMIC_MASK_PTINVOKE;
    if util::shift_down() {
        mask |= CMIC_MASK_SHIFT_DOWN;
    }
    if util::ctrl_down() {
        mask |= CMIC_MASK_CONTROL_DOWN;
    }
    let ici = CMINVOKECOMMANDINFOEX {
        cbSize: std::mem::size_of::<CMINVOKECOMMANDINFOEX>() as u32,
        fMask: mask,
        hwnd: owner,
        lpVerb: PCSTR(offset as usize as *const u8),
        lpVerbW: PCWSTR(offset as usize as *const u16),
        lpDirectoryW: dirw.as_ref().map(|d| PCWSTR(d.as_ptr())).unwrap_or(PCWSTR::null()),
        nShow: SW_SHOWNORMAL.0,
        ptInvoke: p,
        ..Default::default()
    };
    let _ = windows::Win32::UI::WindowsAndMessaging::AllowSetForegroundWindow(windows::Win32::UI::WindowsAndMessaging::ASFW_ANY);
    if let Err(e) = cm.InvokeCommand(&ici as *const _ as *const CMINVOKECOMMANDINFO) {
        if e.code().0 as u32 != 0x800704C7 {
            log(&format!("context menu: invoke: {e}"));
        }
    }
}

pub fn run_verb(paths: &[String], verb: &str) {
    let pidls: Vec<Pidl> = paths.iter().filter_map(|p| parse(p)).collect();
    if pidls.is_empty() {
        return;
    }
    unsafe {
        let mut last: *mut ITEMIDLIST = std::ptr::null_mut();
        let Ok(folder) = SHBindToParent::<IShellFolder>(pidls[0].0, Some(&mut last)) else { return };
        let mut children: Vec<*const ITEMIDLIST> = vec![last];
        for p in &pidls[1..] {
            let mut l: *mut ITEMIDLIST = std::ptr::null_mut();
            if SHBindToParent::<IShellFolder>(p.0, Some(&mut l)).is_ok() {
                children.push(l);
            }
        }
        let owner = owner();
        let Ok(cm) = folder.GetUIObjectOf::<IContextMenu>(owner, &children, None) else { return };
        let menu = CreatePopupMenu().unwrap_or_default();
        let _ = cm.QueryContextMenu(menu, 0, FIRST_SHELL_ID, 0x7FFF, CMF_NORMAL);
        let v = std::ffi::CString::new(verb).unwrap_or_default();
        let vw = HSTRING::from(verb);
        let ici = CMINVOKECOMMANDINFOEX {
            cbSize: std::mem::size_of::<CMINVOKECOMMANDINFOEX>() as u32,
            fMask: CMIC_MASK_UNICODE,
            hwnd: owner,
            lpVerb: PCSTR(v.as_ptr() as *const u8),
            lpVerbW: PCWSTR(vw.as_ptr()),
            nShow: SW_SHOWNORMAL.0,
            ..Default::default()
        };
        if let Err(e) = cm.InvokeCommand(&ici as *const _ as *const CMINVOKECOMMANDINFO) {
            log(&format!("verb {verb}: {e}"));
        }
        let _ = DestroyMenu(menu);
    }
}

pub fn simple(items: &[crate::menu::Item]) -> u32 {
    crate::menu::track(owner(), items, false)
}
