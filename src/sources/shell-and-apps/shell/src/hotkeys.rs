use std::sync::atomic::{AtomicBool, AtomicIsize, Ordering};
use std::sync::OnceLock;

use windows::Win32::Foundation::{LPARAM, LRESULT, WPARAM};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::Win32::UI::Input::KeyboardAndMouse::{
    GetAsyncKeyState, SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYBD_EVENT_FLAGS, KEYEVENTF_KEYUP, VIRTUAL_KEY, VK_LWIN, VK_RWIN, VK_SHIFT,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CallNextHookEx, DispatchMessageW, GetMessageW, PostThreadMessageW, SetWindowsHookExW, UnhookWindowsHookEx, HHOOK, KBDLLHOOKSTRUCT, MSG,
    WH_KEYBOARD_LL, WM_KEYDOWN, WM_KEYUP, WM_QUIT, WM_SYSKEYDOWN, WM_SYSKEYUP,
};

use crate::util::log;

#[derive(Clone, Copy, Debug)]
pub enum Hotkey {
    Start,
    Layout,
    Files,
    Run,
    Desktop,
    MinimizeAll,
    Settings,
    Search,
    PowerMenu,
    QuickSettings,
    Snip,
    TaskManager,
}

static WIN_DOWN: AtomicBool = AtomicBool::new(false);
static OTHER_KEY: AtomicBool = AtomicBool::new(false);
static SWALLOWED: AtomicBool = AtomicBool::new(false);
static HOOK: AtomicIsize = AtomicIsize::new(0);
static HOOK_THREAD: AtomicIsize = AtomicIsize::new(0);
static EXPLORER: AtomicBool = AtomicBool::new(false);
static HANDLER: OnceLock<fn(Hotkey)> = OnceLock::new();

pub fn install(handler: fn(Hotkey)) {
    let _ = HANDLER.set(handler);
    std::thread::spawn(|| unsafe {
        HOOK_THREAD.store(GetCurrentThreadId() as isize, Ordering::Relaxed);
        hook();
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            if msg.message == WM_REHOOK && msg.hwnd.is_invalid() {
                hook();
                continue;
            }
            DispatchMessageW(&msg);
        }
    });
}

const WM_REHOOK: u32 = 0x8000 + 1;

unsafe fn hook() {
    let old = HOOK.swap(0, Ordering::Relaxed);
    let m = GetModuleHandleW(None).unwrap_or_default();
    match SetWindowsHookExW(WH_KEYBOARD_LL, Some(proc), Some(m.into()), 0) {
        Ok(h) => {
            HOOK.store(h.0 as isize, Ordering::Relaxed);
            log(&format!("hotkeys: hook set {:?} (old {old:#x})", h.0));
        }
        Err(e) => log(&format!("hotkeys: hook failed: {e}")),
    }
    if old != 0 {
        let _ = UnhookWindowsHookEx(HHOOK(old as *mut _));
    }
}

pub fn rehook() {
    let t = HOOK_THREAD.load(Ordering::Relaxed);
    if t != 0 {
        unsafe {
            let _ = PostThreadMessageW(t as u32, WM_REHOOK, WPARAM(0), LPARAM(0));
        }
    }
}

pub fn uninstall() {
    let h = HOOK.swap(0, Ordering::Relaxed);
    if h != 0 {
        unsafe {
            let _ = UnhookWindowsHookEx(HHOOK(h as *mut _));
        }
    }
    let t = HOOK_THREAD.swap(0, Ordering::Relaxed);
    if t != 0 {
        unsafe {
            let _ = PostThreadMessageW(t as u32, WM_QUIT, WPARAM(0), LPARAM(0));
        }
    }
}

pub const MASK_VK: u16 = 0xE8;

pub fn mask() {
    let key = |vk: u16, up: bool| INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT { wVk: VIRTUAL_KEY(vk), wScan: 0, dwFlags: if up { KEYEVENTF_KEYUP } else { KEYBD_EVENT_FLAGS(0) }, time: 0, dwExtraInfo: 0 },
        },
    };
    let inputs = [key(MASK_VK, false), key(MASK_VK, true)];
    unsafe {
        SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
    }
}

fn fire(k: Hotkey) {
    let _ = slint::invoke_from_event_loop(move || {
        if let Some(f) = HANDLER.get() {
            f(k);
        }
    });
}

unsafe extern "system" fn proc(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if code >= 0 && lp.0 != 0 {
        let k = &*(lp.0 as *const KBDLLHOOKSTRUCT);
        let msg = wp.0 as u32;
        let down = msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN;
        let up = msg == WM_KEYUP || msg == WM_SYSKEYUP;
        let vk = k.vkCode;
        if vk == VK_LWIN.0 as u32 || vk == VK_RWIN.0 as u32 {
            if down && !WIN_DOWN.load(Ordering::Relaxed) {
                WIN_DOWN.store(true, Ordering::Relaxed);
                OTHER_KEY.store(false, Ordering::Relaxed);
                SWALLOWED.store(false, Ordering::Relaxed);
            } else if up && WIN_DOWN.load(Ordering::Relaxed) {
                WIN_DOWN.store(false, Ordering::Relaxed);
                let alone = !OTHER_KEY.load(Ordering::Relaxed);
                if alone {
                    fire(Hotkey::Start);
                }
                if alone || SWALLOWED.load(Ordering::Relaxed) {
                    mask();
                }
            } else if up {
                log("hotkeys: Win press missed, setting the hook again");
                rehook();
            }
        } else if WIN_DOWN.load(Ordering::Relaxed) && down && vk != MASK_VK as u32 && !win_really_down() {
            WIN_DOWN.store(false, Ordering::Relaxed);
        } else if WIN_DOWN.load(Ordering::Relaxed) && down && vk != MASK_VK as u32 {
            OTHER_KEY.store(true, Ordering::Relaxed);
            let shift = GetAsyncKeyState(VK_SHIFT.0 as i32) < 0;
            let action = match vk {
                0x20 => Some(Hotkey::Layout),
                0x45 => Some(Hotkey::Files),
                0x52 => Some(Hotkey::Run),
                0x44 => Some(Hotkey::Desktop),
                0x4D if !shift => Some(Hotkey::MinimizeAll),
                0x49 => Some(Hotkey::Settings),
                0x53 if shift => Some(Hotkey::Snip),
                0x53 | 0x51 => Some(Hotkey::Search),
                0x58 => Some(Hotkey::PowerMenu),
                0x41 => Some(Hotkey::QuickSettings),
                0x4E if !EXPLORER.load(Ordering::Relaxed) => Some(Hotkey::QuickSettings),
                _ => None,
            };
            if let Some(a) = action {
                fire(a);
                SWALLOWED.store(true, Ordering::Relaxed);
                return LRESULT(1);
            }
        } else if down && vk == 0x2C && GetAsyncKeyState(0x12) >= 0 {
            fire(Hotkey::Snip);
            return LRESULT(1);
        } else if down && vk == 0x1B && GetAsyncKeyState(0x11) < 0 && GetAsyncKeyState(VK_SHIFT.0 as i32) < 0 {
            fire(Hotkey::TaskManager);
            return LRESULT(1);
        }
    }
    CallNextHookEx(None, code, wp, lp)
}

fn win_really_down() -> bool {
    unsafe { GetAsyncKeyState(VK_LWIN.0 as i32) < 0 || GetAsyncKeyState(VK_RWIN.0 as i32) < 0 }
}

pub fn set_explorer(on: bool) {
    EXPLORER.store(on, Ordering::Relaxed);
}
