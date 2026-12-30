use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

use ros_common::icons::{self, Buffer};
use slint::{ComponentHandle, ModelRc, VecModel};
use windows::Win32::Foundation::HWND;

use crate::apps::{self, App};
use crate::menu::{self, Item};
use crate::search::{self, Action, Hit, Kind};
use crate::session::{self, Power};
use crate::util::{self, log};
use crate::{state, taskbar, AppRow, AppTile, ResultRow, StartWindow};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Page {
    Apps,
    Search,
}

struct Start {
    ui: StartWindow,
    pins: Rc<VecModel<AppTile>>,
    all: Rc<VecModel<AppRow>>,
    results: Rc<VecModel<ResultRow>>,
    hits: Vec<Hit>,
    visible: bool,
    icon_cache: HashMap<String, Option<Buffer>>,
}

thread_local! {
    static START: RefCell<Option<Start>> = const { RefCell::new(None) };
}

fn with<R>(f: impl FnOnce(&mut Start) -> R) -> Option<R> {
    START.with(|c| match c.try_borrow_mut() {
        Ok(mut g) => {
            if g.is_none() {
                *g = create();
            }
            g.as_mut().map(f)
        }
        Err(_) => None,
    })
}

fn img(b: &Option<Buffer>) -> (slint::Image, bool) {
    match b {
        Some(b) => (slint::Image::from_rgba8(b.clone()), true),
        None => (slint::Image::default(), false),
    }
}

fn create() -> Option<Start> {
    let ui = match StartWindow::new() {
        Ok(u) => u,
        Err(e) => {
            log(&format!("start: {e}"));
            return None;
        }
    };
    let pins = Rc::new(VecModel::default());
    let all = Rc::new(VecModel::default());
    let results = Rc::new(VecModel::default());
    ui.set_pins(ModelRc::from(pins.clone()));
    ui.set_all_apps(ModelRc::from(all.clone()));
    ui.set_results(ModelRc::from(results.clone()));
    let name = util::user_name();
    ui.set_user_name(name.clone().into());
    ui.set_initial(name.chars().next().map(|c| c.to_uppercase().to_string()).unwrap_or_else(|| "?".into()).into());
    if let Some(a) = avatar() {
        ui.set_avatar(slint::Image::from_rgba8(a));
        ui.set_has_avatar(true);
    }

    ui.on_query_changed(|q| {
        let q = q.to_string();
        if !q.trim().is_empty() {
            search::ensure_index(reindexed);
        }
        run_query(&q);
    });
    ui.on_pin_clicked(|i| {
        if let Some(a) = state::with(|s| s.start_pins.get(i as usize).cloned()).flatten() {
            log(&format!("start: pin {i} {}", a.name));
            hide();
            a.launch(false);
        }
    });
    ui.on_pin_right_clicked(|i| {
        if let Some(a) = state::with(|s| s.start_pins.get(i as usize).cloned()).flatten() {
            app_menu(&a);
        }
    });
    ui.on_app_clicked(|i| {
        if let Some(a) = state::with(|s| s.apps.get(i as usize).cloned()).flatten() {
            hide();
            a.launch(false);
        }
    });
    ui.on_app_right_clicked(|i| {
        if let Some(a) = state::with(|s| s.apps.get(i as usize).cloned()).flatten() {
            app_menu(&a);
        }
    });
    ui.on_result_activated(|i, shift| activate_result(i as usize, shift));
    ui.on_result_right_clicked(|i| result_menu(i as usize));
    ui.on_folder_clicked(|i| {
        hide();
        use windows::Win32::UI::Shell::{FOLDERID_Documents, FOLDERID_Downloads, FOLDERID_Music, FOLDERID_Pictures, FOLDERID_Videos};
        let p = match i {
            0 => util::known_folder(&FOLDERID_Documents),
            1 => util::known_folder(&FOLDERID_Downloads),
            2 => util::known_folder(&FOLDERID_Pictures),
            3 => util::known_folder(&FOLDERID_Music),
            4 => util::known_folder(&FOLDERID_Videos),
            _ => Some("::{20D04FE0-3AEA-1069-A2D8-08002B30309D}".to_string()),
        };
        util::open_files(p.as_deref());
    });
    ui.on_tray_clicked(|id, kind| crate::taskbar::tray_clicked(id, kind));
    ui.on_layout_clicked(crate::switch_layout);
    ui.on_status_clicked(|| {
        let x = right_edge();
        crate::flyouts::toggle_quick_at(crate::flyouts::At::Screen(x));
    });
    ui.on_clock_clicked(|| {
        let x = right_edge();
        crate::flyouts::toggle_calendar_at(crate::flyouts::At::Screen(x));
    });
    ui.on_settings_clicked(|| {
        hide();
        util::launch("ms-settings:", None, false);
    });
    ui.on_user_clicked(|| {
        hide();
        util::launch("ms-settings:yourinfo", None, false);
    });
    ui.on_power_clicked(power_button_menu);
    ui.on_closed(hide);
    Some(Start { ui, pins, all, results, hits: Vec::new(), visible: false, icon_cache: HashMap::new() })
}

fn avatar() -> Option<Buffer> {
    let sid = user_sid()?;
    let key = format!(r"SOFTWARE\Microsoft\Windows\CurrentVersion\AccountPicture\Users\{sid}");
    let path = ["Image96", "Image192", "Image64", "Image48"].iter().find_map(|n| util::reg_string(true, &key, n)).filter(|p| std::path::Path::new(p).exists())?;
    icons::shell_item_image(&path, 64, true)
}

fn user_sid() -> Option<String> {
    use windows::Win32::Foundation::{CloseHandle, HANDLE, HLOCAL, LocalFree};
    use windows::Win32::Security::Authorization::ConvertSidToStringSidW;
    use windows::Win32::Security::{GetTokenInformation, TokenUser, TOKEN_QUERY, TOKEN_USER};
    use windows::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};
    unsafe {
        let mut tok = HANDLE::default();
        OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut tok).ok()?;
        let mut buf = vec![0u8; 256];
        let mut len = 0u32;
        let ok = GetTokenInformation(tok, TokenUser, Some(buf.as_mut_ptr() as *mut _), buf.len() as u32, &mut len).is_ok();
        let _ = CloseHandle(tok);
        if !ok {
            return None;
        }
        let tu = &*(buf.as_ptr() as *const TOKEN_USER);
        let mut s = windows::core::PWSTR::null();
        ConvertSidToStringSidW(tu.User.Sid, &mut s).ok()?;
        let r = s.to_string().ok();
        let _ = LocalFree(Some(HLOCAL(s.0 as *mut _)));
        r
    }
}

pub fn apps_changed() {
    let Some((pins, all)) = state::with(|s| (s.start_pins.clone(), s.apps.clone())) else { return };
    with(|st| {
        st.ui.set_loading(false);
        util::sync_model(
            &st.pins,
            pins.iter()
                .map(|a| {
                    let (icon, has_icon) = img(&a.icon);
                    AppTile { name: a.name.clone().into(), icon, has_icon }
                })
                .collect::<Vec<_>>(),
        );
        let mut rows = Vec::new();
        let mut last = String::new();
        for (i, a) in all.iter().enumerate() {
            let first = a.name.chars().next().map(|c| if c.is_alphabetic() { c.to_uppercase().to_string() } else { "#".into() }).unwrap_or_default();
            if first != last {
                rows.push(AppRow { name: first.clone().into(), icon: Default::default(), has_icon: false, header: true, index: -1 });
                last = first;
            }
            let (icon, has_icon) = img(&a.icon);
            rows.push(AppRow { name: a.name.clone().into(), icon, has_icon, header: false, index: i as i32 });
        }
        util::sync_model(&st.all, rows);
    });
}

fn reindexed() {
    let q = with(|st| st.ui.get_query().to_string()).unwrap_or_default();
    if !q.trim().is_empty() {
        run_query(&q);
    }
}

fn run_query(q: &str) {
    let hits = state::with(|s| search::query(q, &s.apps)).unwrap_or_default();
    with(|st| {
        let rows: Vec<ResultRow> = hits
            .iter()
            .map(|h| {
                let icon: Option<Buffer> = match (&h.action, h.kind) {
                    (Action::App(a), _) => a.icon.clone(),
                    (Action::Open(_, true), _) => cached_icon(&mut st.icon_cache, "<dir>", || icons::file_icon(&util::windows_dir(), false, false)),
                    (Action::Open(p, false), Kind::File | Kind::Command) => {
                        let ext = std::path::Path::new(p).extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
                        if ["exe", "lnk", "ico", "url", "msc", "cpl"].contains(&ext.as_str()) {
                            icons::file_icon(p, false, false)
                        } else {
                            cached_icon(&mut st.icon_cache, &ext, || icons::file_icon(p, false, true))
                        }
                    }
                    _ => None,
                };
                let (icon, has_icon) = img(&icon);
                ResultRow {
                    title: h.title.clone().into(),
                    subtitle: h.subtitle.clone().into(),
                    icon,
                    has_icon,
                    kind: match h.kind {
                        Kind::App => 0,
                        Kind::Setting => 1,
                        Kind::Folder => 2,
                        Kind::File => 3,
                        Kind::Command => 4,
                        Kind::Calc => 5,
                    },
                }
            })
            .collect();
        util::sync_model(&st.results, rows);
        st.hits = hits;
        if st.ui.get_selected() as usize >= st.hits.len() {
            st.ui.set_selected(0);
        }
    });
}

fn cached_icon(c: &mut HashMap<String, Option<Buffer>>, k: &str, f: impl FnOnce() -> Option<Buffer>) -> Option<Buffer> {
    c.entry(k.to_string()).or_insert_with(f).clone()
}

pub fn toggle(p: Page) {
    let fg = unsafe { windows::Win32::UI::WindowsAndMessaging::GetForegroundWindow() };
    let visible = with(|st| st.visible && ros_common::hwnd_of(st.ui.window()).is_some_and(|w| w == fg)).unwrap_or(false);
    if !visible && with(|st| st.visible).unwrap_or(false) {
        hide();
    }
    if visible {
        if p == Page::Search {
            with(|st| st.ui.invoke_focus_search());
            return;
        }
        hide();
    } else {
        crate::flyouts::hide_all();
        show(p);
    }
}

pub fn set_clock(time: &str, date: &str) {
    peek(|st| {
        st.ui.set_time(time.into());
        st.ui.set_date(date.into());
    });
}

pub fn set_status(net: i32, vol: i32, bat: i32, charging: bool, tip: &str, layout: &str) {
    peek(|st| {
        st.ui.set_layout_name(layout.into());
        st.ui.set_net(net);
        st.ui.set_vol(vol);
        st.ui.set_bat(bat);
        st.ui.set_charging(charging);
        st.ui.set_status_tip(tip.into());
    });
}

fn peek<R>(f: impl FnOnce(&mut Start) -> R) -> Option<R> {
    START.with(|c| c.try_borrow_mut().ok().and_then(|mut g| g.as_mut().map(f)))
}

fn right_edge() -> i32 {
    with(|st| {
        let w = st.ui.window();
        w.position().x + w.size().width as i32
    })
    .unwrap_or(-1)
}

fn show(p: Page) {
    let Some((mon, bar_h, scale, full, tray, time, date, status)) = state::with(|s| {
        let g = s.bar.global::<crate::Status>();
        let status = (g.get_net(), g.get_vol(), g.get_bat(), g.get_charging(), g.get_tip());
        (s.monitor, s.bar_h, s.scale, s.bar_full, s.tray_model.clone(), s.bar.get_time(), s.bar.get_date(), status)
    }) else {
        return;
    };
    search::ensure_index(reindexed);
    with(|st| {
        st.ui.set_show_status(!full);
        st.ui.set_tray(ModelRc::from(tray));
        st.ui.set_time(time);
        st.ui.set_date(date);
        st.ui.set_net(status.0);
        st.ui.set_vol(status.1);
        st.ui.set_bat(status.2);
        st.ui.set_charging(status.3);
        st.ui.set_status_tip(status.4);
        st.ui.invoke_clear_search();
        st.results.set_vec(Vec::<ResultRow>::new());
        st.hits.clear();
        st.ui.set_page(0);
        if st.pins.row_count_is_zero() {
            st.ui.set_loading(true);
        }
        let w = st.ui.window();
        let avail_h = (mon.bottom - mon.top - bar_h) as f32 / scale;
        let (lw, lh) = (620.0f32.min((mon.right - mon.left) as f32 / scale - 24.0), 700.0f32.min(avail_h - 24.0));
        let (pw, ph) = ((lw * scale) as i32, (lh * scale) as i32);
        let m = (12.0 * scale) as i32;
        w.set_size(slint::PhysicalSize::new(pw as u32, ph as u32));
        let x = mon.left + ((mon.right - mon.left) - pw) / 2;
        w.set_position(slint::PhysicalPosition::new(x.max(mon.left + m), mon.bottom - bar_h - ph - m));
        let _ = st.ui.show();
        st.visible = true;
        if let Some(h) = ros_common::hwnd_of(w) {
            util::make_tool_window(h, false, true);
            round_corners(h);
            util::force_foreground(h);
        }
        st.ui.invoke_focus_search();
    });
    state::with(|s| s.bar.set_start_open(p == Page::Apps));
    state::with(|s| s.bar.set_search_open(p == Page::Search));
    let _ = p;
}

pub fn hide() {
    let was = with(|st| {
        let v = st.visible;
        if v {
            let _ = st.ui.hide();
            st.visible = false;
        }
        v
    })
    .unwrap_or(false);
    if was {
        state::with(|s| {
            s.bar.set_start_open(false);
            s.bar.set_search_open(false);
        });
    }
}

pub const RADIUS: i32 = 12;

pub fn round_corners(h: HWND) {
    use windows::Win32::Foundation::RECT;
    use windows::Win32::UI::WindowsAndMessaging::GetWindowRect;
    frameless(h);
    let mut r = RECT::default();
    if unsafe { GetWindowRect(h, &mut r) }.is_ok() {
        shape(h, r.right - r.left, r.bottom - r.top);
    }
}

pub fn frameless(h: HWND) {
    use windows::Win32::Graphics::Dwm::{DwmSetWindowAttribute, DWMWINDOWATTRIBUTE};
    use windows::Win32::UI::WindowsAndMessaging::{
        GetWindowLongPtrW, SetWindowLongPtrW, SetWindowPos, GWL_STYLE, SWP_FRAMECHANGED, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SWP_NOZORDER, WS_BORDER,
        WS_CAPTION, WS_MAXIMIZEBOX, WS_MINIMIZEBOX, WS_POPUP, WS_SYSMENU, WS_THICKFRAME,
    };
    unsafe {
        let dark: i32 = 1;
        let _ = DwmSetWindowAttribute(h, DWMWINDOWATTRIBUTE(20), &dark as *const _ as _, 4);
        let _ = windows::Win32::UI::Shell::SetWindowSubclass(h, Some(no_caption_proc), 0x524F53, 0);
        let st = GetWindowLongPtrW(h, GWL_STYLE);
        let strip = (WS_CAPTION | WS_SYSMENU | WS_THICKFRAME | WS_BORDER | WS_MINIMIZEBOX | WS_MAXIMIZEBOX).0 as isize;
        if st & strip != 0 {
            SetWindowLongPtrW(h, GWL_STYLE, (st & !strip) | WS_POPUP.0 as isize);
            let _ = SetWindowPos(h, None, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
        }
    }
}

unsafe extern "system" fn no_caption_proc(
    h: HWND,
    msg: u32,
    wp: windows::Win32::Foundation::WPARAM,
    lp: windows::Win32::Foundation::LPARAM,
    _id: usize,
    _data: usize,
) -> windows::Win32::Foundation::LRESULT {
    use windows::Win32::Foundation::LPARAM;
    use windows::Win32::UI::Shell::DefSubclassProc;
    use windows::Win32::UI::WindowsAndMessaging::{
        GWL_STYLE, STYLESTRUCT, WM_NCACTIVATE, WM_STYLECHANGING, WS_BORDER, WS_CAPTION, WS_MAXIMIZEBOX, WS_MINIMIZEBOX, WS_POPUP, WS_SYSMENU, WS_THICKFRAME,
    };
    if msg == WM_STYLECHANGING && wp.0 as i32 == GWL_STYLE.0 && lp.0 != 0 {
        let ss = &mut *(lp.0 as *mut STYLESTRUCT);
        ss.styleNew &= !(WS_CAPTION | WS_SYSMENU | WS_THICKFRAME | WS_BORDER | WS_MINIMIZEBOX | WS_MAXIMIZEBOX).0;
        ss.styleNew |= WS_POPUP.0;
    }
    if msg == WM_NCACTIVATE {
        return DefSubclassProc(h, msg, wp, LPARAM(-1));
    }
    DefSubclassProc(h, msg, wp, lp)
}

pub fn shape(h: HWND, w: i32, ht: i32) {
    use windows::Win32::Graphics::Gdi::{CreateRoundRectRgn, SetWindowRgn};
    use windows::Win32::UI::HiDpi::GetDpiForWindow;
    unsafe {
        let d = 2 * RADIUS * GetDpiForWindow(h).max(96) as i32 / 96;
        let rgn = CreateRoundRectRgn(0, 0, w + 1, ht + 1, d, d);
        SetWindowRgn(h, Some(rgn), true);
    }
}

pub fn on_foreground(h: isize) {
    let hw = HWND(h as *mut _);
    if hw == crate::host::hwnd() {
        return;
    }
    let now = unsafe { windows::Win32::UI::WindowsAndMessaging::GetForegroundWindow() };
    let mine = with(|st| st.visible && ros_common::hwnd_of(st.ui.window()).is_some_and(|w| w == hw || w == now)).unwrap_or(true);
    if !mine {
        if with(|st| st.visible).unwrap_or(false) && crate::host::win_just_pressed() {
            let mut cls = [0u16; 64];
            let n = unsafe { windows::Win32::UI::WindowsAndMessaging::GetClassNameW(hw, &mut cls) } as usize;
            if String::from_utf16_lossy(&cls[..n]) == "Windows.UI.Core.CoreWindow" && crate::util::window_pid(hw) != std::process::id() {
                crate::util::log("start: took the foreground back from a system flyout");
                if let Some(w) = with(|st| ros_common::hwnd_of(st.ui.window())).flatten() {
                    crate::util::force_foreground(w);
                }
                return;
            }
        }
        hide();
    }
}

trait RowCount {
    fn row_count_is_zero(&self) -> bool;
}
impl RowCount for Rc<VecModel<AppTile>> {
    fn row_count_is_zero(&self) -> bool {
        use slint::Model;
        self.row_count() == 0
    }
}

fn activate_result(i: usize, shift: bool) {
    let Some(h) = with(|st| st.hits.get(i).cloned()).flatten() else { return };
    match h.action {
        Action::Copy(v) => {
            set_clipboard(&v);
            return;
        }
        Action::App(a) => {
            hide();
            a.launch(shift);
        }
        Action::Uri(u) => {
            hide();
            util::launch(&u, None, false);
        }
        Action::Open(p, dir) => {
            hide();
            if dir {
                util::open_files(Some(&p));
            } else {
                util::launch(&p, None, shift);
            }
        }
        Action::Run(c) => {
            hide();
            search::run_command(&c, shift);
        }
    }
}

const M_OPEN: u32 = 1;
const M_ADMIN: u32 = 2;
const M_PIN_START: u32 = 3;
const M_PIN_BAR: u32 = 4;
const M_LOCATION: u32 = 5;
const M_UNINSTALL: u32 = 6;
const M_COPY_PATH: u32 = 7;

fn app_menu(a: &App) {
    let (in_start, in_bar) = state::with(|s| (s.start_pins.iter().any(|p| p.key == a.key), s.pins.iter().any(|p| p.key == a.key))).unwrap_or((false, false));
    let mut items = vec![menu::cmd(M_OPEN, "Open")];
    if a.parsing != apps::FILES {
        items.push(menu::cmd(M_ADMIN, "Run as administrator"));
    }
    items.push(Item::Sep);
    items.push(menu::cmd(M_PIN_START, if in_start { "Unpin from Start" } else { "Pin to Start" }));
    items.push(menu::cmd(M_PIN_BAR, if in_bar { "Unpin from taskbar" } else { "Pin to taskbar" }));
    if a.target.as_deref().is_some_and(|t| std::path::Path::new(t).exists()) {
        items.push(Item::Sep);
        items.push(menu::cmd(M_LOCATION, "Open file location"));
    }
    if a.parsing != apps::FILES {
        items.push(menu::cmd(M_UNINSTALL, "Uninstall…"));
    }
    match menu::track(crate::host::hwnd(), &items, false) {
        M_OPEN => {
            hide();
            a.launch(false);
        }
        M_ADMIN => {
            hide();
            a.launch(true);
        }
        M_PIN_START => {
            state::with(|s| {
                if let Some(p) = s.start_pins.iter().position(|p| p.key == a.key) {
                    s.start_pins.remove(p);
                } else {
                    s.start_pins.push(a.clone());
                }
                apps::save_pins("start.txt", &s.start_pins);
            });
            apps_changed();
        }
        M_PIN_BAR => {
            state::with(|s| taskbar::toggle_pin(s, a));
        }
        M_LOCATION => {
            hide();
            if let Some(t) = &a.target {
                open_location(t);
            }
        }
        M_UNINSTALL => {
            hide();
            util::launch("ms-settings:appsfeatures", None, false);
        }
        _ => {}
    }
    reactivate();
}

fn result_menu(i: usize) {
    let Some(h) = with(|st| st.hits.get(i).cloned()).flatten() else { return };
    match &h.action {
        Action::App(a) => app_menu(a),
        Action::Open(p, dir) => {
            let mut items = vec![menu::cmd(M_OPEN, "Open")];
            if !dir {
                items.push(menu::cmd(M_ADMIN, "Run as administrator"));
            }
            items.push(menu::cmd(M_LOCATION, "Open file location"));
            items.push(menu::cmd(M_COPY_PATH, "Copy as path"));
            match menu::track(crate::host::hwnd(), &items, false) {
                M_OPEN => activate_result(i, false),
                M_ADMIN => activate_result(i, true),
                M_LOCATION => {
                    hide();
                    open_location(p);
                }
                M_COPY_PATH => set_clipboard(&format!("\"{p}\"")),
                _ => {}
            }
            reactivate();
        }
        _ => {}
    }
}

fn reactivate() {
    with(|st| {
        if st.visible {
            if let Some(h) = ros_common::hwnd_of(st.ui.window()) {
                util::force_foreground(h);
            }
        }
    });
}

fn open_location(path: &str) {
    util::open_files_select(path);
}

pub fn set_clipboard(text: &str) {
    use windows::Win32::Foundation::HANDLE;
    use windows::Win32::System::DataExchange::{CloseClipboard, EmptyClipboard, OpenClipboard, SetClipboardData};
    use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE};
    let w: Vec<u16> = text.encode_utf16().chain(Some(0)).collect();
    unsafe {
        if OpenClipboard(Some(crate::host::hwnd())).is_err() {
            return;
        }
        let _ = EmptyClipboard();
        if let Ok(g) = GlobalAlloc(GMEM_MOVEABLE, w.len() * 2) {
            let p = GlobalLock(g) as *mut u16;
            if !p.is_null() {
                std::ptr::copy_nonoverlapping(w.as_ptr(), p, w.len());
                let _ = GlobalUnlock(g);
                let _ = SetClipboardData(13, Some(HANDLE(g.0)));
            }
        }
        let _ = CloseClipboard();
    }
}

const X_APPS: u32 = 1;
const X_POWER_OPT: u32 = 2;
const X_EVENTS: u32 = 3;
const X_SYSTEM: u32 = 4;
const X_DEVICES: u32 = 5;
const X_NETWORK: u32 = 6;
const X_DISKS: u32 = 7;
const X_COMPUTER: u32 = 8;
const X_TERMINAL: u32 = 9;
const X_TERMINAL_ADMIN: u32 = 10;
const X_TASKMGR: u32 = 11;
const X_SETTINGS: u32 = 12;
const X_FILES: u32 = 13;
const X_SEARCH: u32 = 14;
const X_RUN: u32 = 15;
const X_DESKTOP: u32 = 16;
const P_LOCK: u32 = 20;
const P_SIGNOUT: u32 = 21;
const P_SLEEP: u32 = 22;
const P_RESTART: u32 = 23;
const P_SHUTDOWN: u32 = 24;

fn power_items() -> Vec<Item> {
    let mut v = vec![menu::cmd(P_LOCK, "Lock"), menu::cmd(P_SIGNOUT, "Sign out")];
    if session::can_sleep() {
        v.push(menu::cmd(P_SLEEP, "Sleep"));
    }
    v.push(menu::cmd(P_RESTART, "Restart"));
    v.push(menu::cmd(P_SHUTDOWN, "Shut down"));
    v
}

fn do_power(id: u32) -> bool {
    let p = match id {
        P_LOCK => Power::Lock,
        P_SIGNOUT => Power::SignOut,
        P_SLEEP => Power::Sleep,
        P_RESTART => Power::Restart,
        P_SHUTDOWN => Power::ShutDown,
        _ => return false,
    };
    hide();
    session::power(p);
    true
}

fn power_button_menu() {
    let id = menu::track(crate::host::hwnd(), &power_items(), true);
    if !do_power(id) {
        reactivate();
    }
}

pub fn power_menu() {
    hide();
    let items = vec![
        menu::cmd(X_APPS, "Installed apps"),
        menu::cmd(X_POWER_OPT, "Power options"),
        menu::cmd(X_EVENTS, "Event Viewer"),
        menu::cmd(X_SYSTEM, "System"),
        menu::cmd(X_DEVICES, "Device Manager"),
        menu::cmd(X_NETWORK, "Network connections"),
        menu::cmd(X_DISKS, "Disk Management"),
        menu::cmd(X_COMPUTER, "Computer Management"),
        menu::cmd(X_TERMINAL, "Terminal"),
        menu::cmd(X_TERMINAL_ADMIN, "Terminal (Admin)"),
        Item::Sep,
        menu::cmd(X_TASKMGR, "Task Manager"),
        menu::cmd(X_SETTINGS, "Settings"),
        menu::cmd(X_FILES, "Files"),
        menu::cmd(X_SEARCH, "Search"),
        menu::cmd(X_RUN, "Run"),
        Item::Sep,
        Item::Sub("Shut down or sign out".into(), power_items()),
        menu::cmd(X_DESKTOP, "Desktop"),
    ];
    let (x, y) = state::with(|s| taskbar::anchor(s, 6.0)).unwrap_or((0, 0));
    let mut cur = windows::Win32::Foundation::POINT::default();
    unsafe {
        let _ = windows::Win32::UI::WindowsAndMessaging::GetCursorPos(&mut cur);
    }
    let on_bar = state::with(|s| cur.y >= s.monitor.bottom - s.bar_h).unwrap_or(false);
    let (mx, my) = if on_bar { (cur.x, y) } else { (x, y) };
    let id = menu::track_at(crate::host::hwnd(), &items, mx, my, true);
    let home = util::profile_dir();
    match id {
        X_APPS => util::launch("ms-settings:appsfeatures", None, false),
        X_POWER_OPT => util::launch("ms-settings:powersleep", None, false),
        X_EVENTS => util::launch("eventvwr.msc", None, false),
        X_SYSTEM => util::launch("ms-settings:about", None, false),
        X_DEVICES => util::launch("devmgmt.msc", None, false),
        X_NETWORK => util::launch("ncpa.cpl", None, false),
        X_DISKS => util::launch("diskmgmt.msc", None, false),
        X_COMPUTER => util::launch("compmgmt.msc", None, false),
        X_TERMINAL => util::terminal(&home, false),
        X_TERMINAL_ADMIN => util::terminal(&home, true),
        X_TASKMGR => util::launch("taskmgr.exe", None, false),
        X_SETTINGS => util::launch("ms-settings:", None, false),
        X_FILES => util::open_files(None),
        X_SEARCH => toggle(Page::Search),
        X_RUN => crate::host::run_dialog(),
        X_DESKTOP => {
            state::with(taskbar::show_desktop);
        }
        other => {
            do_power(other);
        }
    }
}
