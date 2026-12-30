use std::cell::{Cell, RefCell};

use windows::core::{w, HSTRING, PCSTR, PCWSTR};
use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows::Win32::System::DataExchange::COPYDATASTRUCT;
use windows::Win32::System::LibraryLoader::{GetModuleHandleW, GetProcAddress, LoadLibraryW};
use windows::Win32::UI::Accessibility::{SetWinEventHook, HWINEVENTHOOK};
use windows::Win32::UI::Input::KeyboardAndMouse::GetAsyncKeyState;
use windows::Win32::UI::Input::{
    GetRawInputData, RegisterRawInputDevices, HRAWINPUT, RAWINPUT, RAWINPUTDEVICE, RAWINPUTHEADER, RIDEV_INPUTSINK, RID_INPUT, RIM_TYPEKEYBOARD,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, RegisterClassW, RegisterShellHookWindow, RegisterWindowMessageW, EVENT_SYSTEM_FOREGROUND, HICON, WM_DISPLAYCHANGE,
    WM_COPYDATA, WM_INPUT, WM_POWERBROADCAST, WM_SETTINGCHANGE, WNDCLASSW, WS_EX_TOOLWINDOW, WS_POPUP, WINEVENT_OUTOFCONTEXT, RI_KEY_BREAK,
};

use crate::util::log;

#[derive(Clone, Debug)]
pub enum HostEvent {
    Shell(u32, isize),
    Foreground(isize),
    Display,
    Setting(String),
    Power,
}

thread_local! {
    static HWND_: Cell<isize> = const { Cell::new(0) };
    static SHELLHOOK: Cell<u32> = const { Cell::new(0) };
    static HANDLER: RefCell<Option<Box<dyn Fn(HostEvent)>>> = const { RefCell::new(None) };
}

pub fn hwnd() -> HWND {
    HWND(HWND_.with(|h| h.get()) as *mut _)
}

fn post(e: HostEvent) {
    slint::Timer::single_shot(std::time::Duration::ZERO, move || {
        HANDLER.with(|h| {
            if let Some(f) = h.borrow().as_ref() {
                f(e.clone());
            }
        });
    });
}

pub fn start(handler: impl Fn(HostEvent) + 'static) {
    HANDLER.with(|h| *h.borrow_mut() = Some(Box::new(handler)));
    unsafe {
        let inst = GetModuleHandleW(None).unwrap_or_default();
        let wc = WNDCLASSW { lpfnWndProc: Some(host_proc), hInstance: inst.into(), lpszClassName: w!("ReimaginedOS.ShellHost"), ..Default::default() };
        RegisterClassW(&wc);
        let h = match CreateWindowExW(WS_EX_TOOLWINDOW, w!("ReimaginedOS.ShellHost"), w!("ReimaginedOS Shell"), WS_POPUP, 0, 0, 0, 0, None, None, Some(inst.into()), None) {
            Ok(h) => h,
            Err(e) => {
                log(&format!("host window: {e}"));
                return;
            }
        };
        HWND_.with(|c| c.set(h.0 as isize));
        SHELLHOOK.with(|c| c.set(RegisterWindowMessageW(w!("SHELLHOOK"))));
        if let Ok(u) = LoadLibraryW(w!("user32.dll")) {
            if let Some(f) = GetProcAddress(u, PCSTR(c"SetTaskmanWindow".as_ptr() as *const u8)) {
                let set: extern "system" fn(HWND) -> i32 = std::mem::transmute(f);
                set(h);
            }
        }
        if !RegisterShellHookWindow(h).as_bool() {
            log("host: RegisterShellHookWindow failed");
        }
        let _ = SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, None, Some(on_win_event), 0, 0, WINEVENT_OUTOFCONTEXT);
    }
}

unsafe extern "system" fn on_win_event(_: HWINEVENTHOOK, ev: u32, h: HWND, obj: i32, _child: i32, _thread: u32, _time: u32) {
    if ev == EVENT_SYSTEM_FOREGROUND && obj == 0 {
        post(HostEvent::Foreground(h.0 as isize));
    }
}

unsafe extern "system" fn host_proc(h: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    let hook = SHELLHOOK.with(|c| c.get());
    if hook != 0 && msg == hook {
        post(HostEvent::Shell(wp.0 as u32, lp.0));
        return LRESULT(0);
    }
    match msg {
        WM_INPUT => raw_key(lp),
        WM_DISPLAYCHANGE => post(HostEvent::Display),
        WM_SETTINGCHANGE => {
            let s = if lp.0 != 0 { PCWSTR(lp.0 as *const u16).to_string().unwrap_or_default() } else { String::new() };
            let s = if s.is_empty() { format!("spi:{}", wp.0) } else { s };
            post(HostEvent::Setting(s));
        }
        WM_POWERBROADCAST => post(HostEvent::Power),
        WM_COPYDATA if lp.0 != 0 => {
            let cds = &*(lp.0 as *const COPYDATASTRUCT);
            if cds.dwData == ros_common::SHOW_IN_FILES && !cds.lpData.is_null() {
                let p = crate::util::from_wide(std::slice::from_raw_parts(cds.lpData as *const u16, cds.cbData as usize / 2));
                slint::Timer::single_shot(std::time::Duration::ZERO, move || crate::util::open_files_select(&p));
                return LRESULT(1);
            }
        }
        _ => {}
    }
    DefWindowProcW(h, msg, wp, lp)
}

thread_local! {
    static WIN_ALONE: Cell<(bool, bool)> = const { Cell::new((false, false)) };
    static ON_WIN: RefCell<Option<Box<dyn Fn()>>> = const { RefCell::new(None) };
    static ON_COMBO: RefCell<Option<Box<dyn Fn(u16)>>> = const { RefCell::new(None) };
    static LAST_COMBO: Cell<u16> = const { Cell::new(0) };
    static WIN_AT: Cell<Option<std::time::Instant>> = const { Cell::new(None) };
}

pub fn win_just_pressed() -> bool {
    WIN_AT.with(|c| c.get()).is_some_and(|t| t.elapsed() < std::time::Duration::from_millis(1500))
}

pub fn watch_win_key(on_win_alone: impl Fn() + 'static, on_combo: impl Fn(u16) + 'static) {
    ON_WIN.with(|c| *c.borrow_mut() = Some(Box::new(on_win_alone)));
    ON_COMBO.with(|c| *c.borrow_mut() = Some(Box::new(on_combo)));
    let dev = RAWINPUTDEVICE { usUsagePage: 0x01, usUsage: 0x06, dwFlags: RIDEV_INPUTSINK, hwndTarget: hwnd() };
    unsafe {
        if let Err(e) = RegisterRawInputDevices(&[dev], std::mem::size_of::<RAWINPUTDEVICE>() as u32) {
            log(&format!("host: raw input: {e}"));
        } else {
            log("host: watching the Win key (raw input)");
        }
    }
}

unsafe fn raw_key(lp: LPARAM) {
    let mut raw = RAWINPUT::default();
    let mut size = std::mem::size_of::<RAWINPUT>() as u32;
    let n = GetRawInputData(HRAWINPUT(lp.0 as *mut _), RID_INPUT, Some(&mut raw as *mut _ as *mut _), &mut size, std::mem::size_of::<RAWINPUTHEADER>() as u32);
    if n == u32::MAX || raw.header.dwType != RIM_TYPEKEYBOARD.0 {
        return;
    }
    let kb = raw.data.keyboard;
    let up = kb.Flags as u32 & RI_KEY_BREAK != 0;
    let is_win = kb.VKey == 0x5B || kb.VKey == 0x5C;
    if kb.VKey == crate::hotkeys::MASK_VK {
        return;
    }
    let (down, other) = WIN_ALONE.with(|c| c.get());
    if is_win {
        if !up && !down {
            WIN_ALONE.with(|c| c.set((true, false)));
            LAST_COMBO.with(|c| c.set(0));
            crate::hotkeys::mask();
        } else if up && down {
            WIN_ALONE.with(|c| c.set((false, false)));
            if !other {
                WIN_AT.with(|c| c.set(Some(std::time::Instant::now())));
                slint::Timer::single_shot(std::time::Duration::ZERO, || ON_WIN.with(|c| if let Some(f) = c.borrow().as_ref() { f() }));
            }
        }
    } else if kb.VKey == 0x2C && !up && !down && GetAsyncKeyState(0x12) >= 0 {
        if LAST_COMBO.with(|c| c.replace(0x2C)) != 0x2C {
            slint::Timer::single_shot(std::time::Duration::ZERO, || ON_COMBO.with(|c| if let Some(f) = c.borrow().as_ref() { f(0x2C) }));
        }
    } else if kb.VKey == 0x2C && up {
        LAST_COMBO.with(|c| c.set(0));
    } else if down && kb.VKey != 0xFF {
        WIN_ALONE.with(|c| c.set((true, true)));
        let vk = kb.VKey;
        if vk == 0x20 && up && LAST_COMBO.with(|c| c.replace(0)) != vk {
            slint::Timer::single_shot(std::time::Duration::ZERO, move || ON_COMBO.with(|c| if let Some(f) = c.borrow().as_ref() { f(vk) }));
            return;
        }
        if !up && LAST_COMBO.with(|c| c.replace(vk)) != vk {
            slint::Timer::single_shot(std::time::Duration::ZERO, move || ON_COMBO.with(|c| if let Some(f) = c.borrow().as_ref() { f(vk) }));
        }
    }
}

pub fn run_dialog() {
    use std::sync::atomic::{AtomicBool, Ordering};
    static OPEN: AtomicBool = AtomicBool::new(false);
    if OPEN.swap(true, Ordering::SeqCst) {
        return;
    }
    std::thread::spawn(|| unsafe {
        crate::util::init_com();
        if let Ok(sh) = LoadLibraryW(w!("shell32.dll")) {
            if let Some(f) = GetProcAddress(sh, PCSTR(61 as *const u8)) {
                let run: extern "system" fn(HWND, HICON, PCWSTR, PCWSTR, PCWSTR, u32) = std::mem::transmute(f);
                let title = HSTRING::from("Run");
                let prompt = HSTRING::from("Type the name of a program, folder, document or website.");
                let _ = windows::Win32::UI::WindowsAndMessaging::AllowSetForegroundWindow(windows::Win32::UI::WindowsAndMessaging::ASFW_ANY);
                run(HWND::default(), HICON::default(), PCWSTR::null(), PCWSTR(title.as_ptr()), PCWSTR(prompt.as_ptr()), 0);
            }
        }
        OPEN.store(false, Ordering::SeqCst);
    });
}
