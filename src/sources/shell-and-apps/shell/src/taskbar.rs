use std::rc::Rc;

use slint::{ComponentHandle, Model, ModelRc, VecModel};
use windows::Win32::Foundation::{HWND, POINT, RECT};
use windows::Win32::Graphics::Gdi::{GetMonitorInfoW, MonitorFromPoint, MonitorFromWindow, MONITORINFO, MONITOR_DEFAULTTONEAREST, MONITOR_DEFAULTTOPRIMARY};
use windows::Win32::UI::HiDpi::GetDpiForSystem;
use windows::Win32::UI::WindowsAndMessaging::{
    GetClassNameW, GetCursorPos, GetDesktopWindow, GetShellWindow, GetWindowRect, SetWindowPos, HWND_NOTOPMOST, HWND_TOPMOST, SWP_NOACTIVATE, SWP_NOMOVE,
    SWP_NOSIZE,
};

use crate::apps::{self, App};
use crate::menu::{self, Item};
use crate::state::{self, Shell};
use crate::tasks::{self, Win};
use crate::util::{self, log};
use crate::{session, status, tray, Status, TaskItem, TaskbarWindow, TrayItem};

pub const BAR_HEIGHT: f32 = 48.0;

pub struct Group {
    pub key: String,
    pub app: Option<App>,
    pub pinned: bool,
    pub wins: Vec<isize>,
}

pub fn rebuild(s: &mut Shell) {
    let mut groups: Vec<Group> = s.pins.iter().map(|p| Group { key: p.key.clone(), app: Some(p.clone()), pinned: true, wins: Vec::new() }).collect();
    for w in &s.tasks.wins {
        match groups.iter_mut().find(|g| g.key == w.key) {
            Some(g) => g.wins.push(w.hwnd),
            None => {
                let app = s.apps.iter().find(|a| a.key == w.key).cloned();
                groups.push(Group { key: w.key.clone(), app, pinned: false, wins: vec![w.hwnd] });
            }
        }
    }
    let items: Vec<TaskItem> = groups
        .iter()
        .map(|g| {
            let wins: Vec<&Win> = g.wins.iter().filter_map(|h| s.tasks.wins.iter().find(|w| w.hwnd == *h)).collect();
            let icon = if g.app.as_ref().is_some_and(|a| a.packaged()) || wins.is_empty() {
                g.app.as_ref().and_then(|a| a.icon.clone()).or_else(|| wins.first().and_then(|w| w.icon.clone()))
            } else {
                wins.first().and_then(|w| w.icon.clone()).or_else(|| g.app.as_ref().and_then(|a| a.icon.clone()))
            };
            let title = match (wins.len(), &g.app) {
                (1, _) => wins[0].title.clone(),
                (_, Some(a)) => a.name.clone(),
                _ => wins.first().map(|w| w.title.clone()).unwrap_or_default(),
            };
            TaskItem {
                has_icon: icon.is_some(),
                icon: icon.map(slint::Image::from_rgba8).unwrap_or_default(),
                title: title.into(),
                running: !wins.is_empty(),
                active: g.wins.contains(&s.fg),
                count: wins.len() as i32,
                flashing: wins.iter().any(|w| w.flashing),
            }
        })
        .collect();
    s.groups = groups;
    crate::util::sync_model(&s.task_model, items);
    fit(s);
}

pub fn update_active(s: &mut Shell) {
    for (i, g) in s.groups.iter().enumerate() {
        if let Some(mut it) = s.task_model.row_data(i) {
            let a = g.wins.contains(&s.fg);
            if it.active != a {
                it.active = a;
                s.task_model.set_row_data(i, it);
            }
        }
    }
}

pub fn refresh_tasks(s: &mut Shell) {
    if s.tasks.refresh() {
        rebuild(s);
    }
}

pub fn primary_monitor() -> RECT {
    unsafe {
        let m = MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY);
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(m, &mut mi);
        mi.rcMonitor
    }
}

pub fn system_scale() -> f32 {
    unsafe { GetDpiForSystem().max(96) as f32 / 96.0 }
}

pub const BAR_GAP: f32 = 8.0;

pub fn read_full() -> bool {
    util::reg_dword(false, r"Software\ReimaginedOS\Shell", "TaskbarStatus").unwrap_or(0) != 0
}

pub fn place(s: &mut Shell) {
    let m = primary_monitor();
    s.monitor = m;
    let h = (BAR_HEIGHT * s.scale).round() as i32;
    let gap = (BAR_GAP * s.scale).round() as i32;
    s.bar_h = h + gap;
    session::set_work_area(RECT { left: m.left, top: m.top, right: m.right, bottom: m.bottom - h - gap });
    s.bar_rect = RECT::default();
    fit(s);
    let r = s.bar_rect;
    log(&format!("taskbar placed: {}x{} at {},{} (scale {}, clock and tray {})", r.right - r.left, h, r.left, r.top, s.scale, s.bar_full));
}

pub fn fit(s: &mut Shell) {
    let m = s.monitor;
    let h = (BAR_HEIGHT * s.scale).round() as i32;
    let gap = (BAR_GAP * s.scale).round() as i32;
    let want = (s.bar.get_content_width() * s.scale).ceil() as i32;
    let w = want.clamp(h, ((m.right - m.left) - 2 * gap).max(h));
    let x = m.left + ((m.right - m.left) - w) / 2;
    let y = m.bottom - gap - h;
    let r = RECT { left: x, top: y, right: x + w, bottom: y + h };
    if r == s.bar_rect {
        return;
    }
    s.bar_rect = r;
    let hw = bar_hwnd(s);
    if let Some(hw) = hw {
        crate::start::frameless(hw);
    }
    let win = s.bar.window();
    win.set_size(slint::PhysicalSize::new(w as u32, h as u32));
    win.set_position(slint::PhysicalPosition::new(x, y));
    if let Some(hw) = hw {
        unsafe {
            let _ = SetWindowPos(hw, None, x, y, w, h, SWP_NOACTIVATE | windows::Win32::UI::WindowsAndMessaging::SWP_NOZORDER);
        }
        crate::start::shape(hw, w, h);
        keep_styles(hw);
    }
    let tray_w = if s.bar_full { ((s.tray_model.row_count() as f32 * 34.0 + 190.0) * s.scale) as i32 } else { 0 };
    tray::place(r, RECT { left: (r.right - tray_w).max(r.left), top: r.top, right: r.right, bottom: r.bottom });
}

pub fn check_options(s: &mut Shell) {
    if let Some(hw) = bar_hwnd(s) {
        let mut r = RECT::default();
        if unsafe { GetWindowRect(hw, &mut r) }.is_ok() && r != s.bar_rect && s.bar_rect.right > s.bar_rect.left {
            log(&format!("taskbar: moved to {},{} {}x{}, putting it back", r.left, r.top, r.right - r.left, r.bottom - r.top));
            s.bar_rect = RECT::default();
            fit(s);
        }
    }
    let full = read_full();
    if full != s.bar_full {
        s.bar_full = full;
        s.bar.set_full(full);
        log(&format!("taskbar: clock and tray on the bar = {full}"));
        fit(s);
    }
}

pub fn bar_hwnd(s: &Shell) -> Option<HWND> {
    ros_common::hwnd_of(s.bar.window())
}

pub fn anchor(s: &Shell, x: f32) -> (i32, i32) {
    let p = s.bar.window().position();
    (p.x + (x * s.scale) as i32, p.y)
}

fn class_of(h: HWND) -> String {
    let mut b = [0u16; 128];
    let n = unsafe { GetClassNameW(h, &mut b) };
    String::from_utf16_lossy(&b[..n.max(0) as usize])
}

fn is_fullscreen(h: HWND) -> bool {
    unsafe {
        if h.is_invalid() || h == GetDesktopWindow() || h == GetShellWindow() || util::window_pid(h) == std::process::id() {
            return false;
        }
        let c = class_of(h);
        if c == "Progman" || c == "WorkerW" {
            return false;
        }
        let mut r = RECT::default();
        if GetWindowRect(h, &mut r).is_err() {
            return false;
        }
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &mut mi);
        let m = mi.rcMonitor;
        r.left <= m.left && r.top <= m.top && r.right >= m.right && r.bottom >= m.bottom
    }
}

pub fn on_foreground(s: &mut Shell, h: isize) {
    let hw = HWND(h as *mut _);
    if hw == crate::host::hwnd() || bar_hwnd(s) == Some(hw) {
        return;
    }
    s.fg = h;
    if let Some(p) = s.mru.iter().position(|x| *x == h) {
        s.mru.remove(p);
    }
    s.mru.insert(0, h);
    s.mru.truncate(64);
    if s.tasks.set_flashing(h, false) {
        rebuild(s);
    } else {
        update_active(s);
    }
    let fs = is_fullscreen(hw);
    if fs != s.fullscreen {
        s.fullscreen = fs;
        if let Some(b) = bar_hwnd(s) {
            unsafe {
                if fs {
                    let _ = SetWindowPos(b, Some(HWND_NOTOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                    let _ = SetWindowPos(b, Some(hw), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                } else {
                    let _ = SetWindowPos(b, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                }
            }
        }
    }
}

enum Act {
    Launch(App, bool),
    Activate(isize),
    Minimize(isize),
    None,
}

fn run(a: Act) {
    match a {
        Act::Launch(app, admin) => app.launch(admin),
        Act::Activate(h) => tasks::activate(HWND(h as *mut _)),
        Act::Minimize(h) => tasks::minimize(HWND(h as *mut _)),
        Act::None => {}
    }
}

fn launch_for(s: &Shell, g: &Group) -> Act {
    if let Some(a) = &g.app {
        return Act::Launch(a.clone(), false);
    }
    let exe = g.wins.first().and_then(|h| s.tasks.wins.iter().find(|w| w.hwnd == *h)).map(|w| w.exe.clone()).unwrap_or_default();
    if exe.is_empty() {
        Act::None
    } else {
        Act::Launch(apps::from_path(&exe), false)
    }
}

pub fn task_clicked(i: usize) {
    let act = state::with(|s| {
        let Some(g) = s.groups.get(i) else { return Act::None };
        if g.wins.is_empty() || util::shift_down() {
            let admin = util::shift_down() && util::ctrl_down();
            return match launch_for(s, g) {
                Act::Launch(a, _) => Act::Launch(a, admin),
                x => x,
            };
        }
        if g.wins.len() == 1 {
            let w = g.wins[0];
            return if w == s.fg && !tasks::is_minimized(HWND(w as *mut _)) { Act::Minimize(w) } else { Act::Activate(w) };
        }
        if let Some(p) = g.wins.iter().position(|w| *w == s.fg) {
            return Act::Activate(g.wins[(p + 1) % g.wins.len()]);
        }
        let recent = s.mru.iter().find(|h| g.wins.contains(h)).copied().unwrap_or(g.wins[0]);
        Act::Activate(recent)
    })
    .unwrap_or(Act::None);
    match &act {
        Act::Activate(h) => log(&format!("task {i}: activate {h:#x}")),
        Act::Minimize(h) => log(&format!("task {i}: minimize {h:#x}")),
        Act::Launch(a, _) => log(&format!("task {i}: launch {}", a.name)),
        Act::None => log(&format!("task {i}: nothing (state busy?)")),
    }
    run(act);
}

pub fn task_middle_clicked(i: usize) {
    let act = state::with(|s| s.groups.get(i).map(|g| launch_for(s, g)).unwrap_or(Act::None)).unwrap_or(Act::None);
    run(act);
}

const ID_WIN: u32 = 1000;
const ID_NEW: u32 = 1;
const ID_PIN: u32 = 2;
const ID_CLOSE: u32 = 3;
const ID_ADMIN: u32 = 4;

pub fn task_right_clicked(i: usize) {
    let Some((items, wins, app_name)) = state::with(|s| {
        let g = s.groups.get(i)?;
        let mut items = Vec::new();
        let titles: Vec<String> = g.wins.iter().map(|h| s.tasks.wins.iter().find(|w| w.hwnd == *h).map(|w| w.title.clone()).unwrap_or_default()).collect();
        for (k, t) in titles.iter().enumerate() {
            let t = if t.is_empty() { "(untitled)".to_string() } else if t.chars().count() > 60 { t.chars().take(58).collect::<String>() + "…" } else { t.clone() };
            items.push(Item::Check(ID_WIN + k as u32, t, g.wins[k] == s.fg));
        }
        if !items.is_empty() {
            items.push(Item::Sep);
        }
        let name = g.app.as_ref().map(|a| a.name.clone()).unwrap_or_else(|| titles.first().cloned().unwrap_or_default());
        let can_launch = g.app.is_some() || !g.wins.is_empty();
        if can_launch {
            items.push(menu::cmd(ID_NEW, if g.wins.is_empty() { "Open" } else { "New window" }));
            if g.app.as_ref().map_or(true, |a| a.parsing != apps::FILES) {
                items.push(menu::cmd(ID_ADMIN, "Run as administrator"));
            }
        }
        if g.app.is_some() || !g.wins.is_empty() {
            items.push(menu::cmd(ID_PIN, if g.pinned { "Unpin from taskbar" } else { "Pin to taskbar" }));
        }
        if !g.wins.is_empty() {
            items.push(Item::Sep);
            items.push(menu::cmd(ID_CLOSE, if g.wins.len() > 1 { "Close all windows" } else { "Close window" }));
        }
        Some((items, g.wins.clone(), name))
    })
    .flatten() else {
        return;
    };
    let _ = app_name;
    let id = menu::track(crate::host::hwnd(), &items, true);
    match id {
        0 => {}
        ID_NEW | ID_ADMIN => {
            let act = state::with(|s| s.groups.get(i).map(|g| launch_for(s, g)).unwrap_or(Act::None)).unwrap_or(Act::None);
            run(match act {
                Act::Launch(a, _) => Act::Launch(a, id == ID_ADMIN),
                x => x,
            });
        }
        ID_PIN => {
            state::with(|s| toggle_pin_group(s, i));
        }
        ID_CLOSE => {
            for w in wins {
                tasks::close(HWND(w as *mut _));
            }
        }
        x if x >= ID_WIN => {
            if let Some(w) = wins.get((x - ID_WIN) as usize) {
                tasks::activate(HWND(*w as *mut _));
            }
        }
        _ => {}
    }
}

fn toggle_pin_group(s: &mut Shell, i: usize) {
    let Some(g) = s.groups.get(i) else { return };
    if g.pinned {
        let key = g.key.clone();
        s.pins.retain(|p| p.key != key);
    } else {
        let app = match &g.app {
            Some(a) => a.clone(),
            None => {
                let exe = g.wins.first().and_then(|h| s.tasks.wins.iter().find(|w| w.hwnd == *h)).map(|w| w.exe.clone()).unwrap_or_default();
                if exe.is_empty() {
                    return;
                }
                apps::from_path(&exe)
            }
        };
        s.pins.push(app);
    }
    apps::save_pins("taskbar.txt", &s.pins);
    rebuild(s);
}

pub fn toggle_pin(s: &mut Shell, app: &App) {
    if let Some(p) = s.pins.iter().position(|p| p.key == app.key) {
        s.pins.remove(p);
    } else {
        s.pins.push(app.clone());
    }
    apps::save_pins("taskbar.txt", &s.pins);
    rebuild(s);
}

const ID_TM: u32 = 10;
const ID_SETTINGS: u32 = 11;
const ID_RESTART_SHELL: u32 = 12;
const ID_DESKTOP: u32 = 13;

pub fn bar_right_clicked() {
    let items = vec![
        menu::cmd(ID_DESKTOP, "Show desktop"),
        menu::cmd(ID_TM, "Task Manager"),
        Item::Sep,
        menu::cmd(ID_SETTINGS, "Personalization settings"),
        menu::cmd(ID_RESTART_SHELL, "Restart the shell"),
    ];
    match menu::track(crate::host::hwnd(), &items, true) {
        ID_DESKTOP => {
            state::with(show_desktop);
        }
        ID_TM => util::launch("taskmgr.exe", None, false),
        ID_SETTINGS => util::launch("ms-settings:personalization", None, false),
        ID_RESTART_SHELL => {
            log("restart requested from the taskbar menu");
            crate::state::shutdown();
            std::process::exit(3);
        }
        _ => {}
    }
}

pub fn show_desktop(s: &mut Shell) {
    if !s.desktop_shown.is_empty() {
        let back = std::mem::take(&mut s.desktop_shown);
        for h in back.iter().rev() {
            tasks::restore(HWND(*h as *mut _));
        }
        if let Some(h) = back.first() {
            util::force_foreground(HWND(*h as *mut _));
        }
        return;
    }
    let mut done = Vec::new();
    let mut order: Vec<isize> = s.mru.iter().copied().filter(|h| s.tasks.wins.iter().any(|w| w.hwnd == *h)).collect();
    for w in &s.tasks.wins {
        if !order.contains(&w.hwnd) {
            order.push(w.hwnd);
        }
    }
    for h in order {
        let hw = HWND(h as *mut _);
        if tasks::can_minimize(hw) {
            tasks::minimize(hw);
            done.push(h);
        }
    }
    s.desktop_shown = done;
}

pub fn minimize_all(s: &mut Shell) {
    for w in &s.tasks.wins {
        let h = w.handle();
        if tasks::can_minimize(h) {
            tasks::minimize(h);
        }
    }
    s.desktop_shown.clear();
}

pub fn update_tray(s: &mut Shell) {
    let items: Vec<TrayItem> = tray::visible_icons()
        .into_iter()
        .map(|i| TrayItem { id: i.id, icon: i.icon.map(slint::Image::from_rgba8).unwrap_or_default(), tip: i.tip.into() })
        .collect();
    crate::util::sync_model(&s.tray_model, items);
    if s.bar_full {
        fit(s);
    }
}

pub fn tray_clicked(id: i32, kind: i32) {
    let mut p = POINT::default();
    unsafe {
        let _ = GetCursorPos(&mut p);
    }
    let k = match kind {
        1 => tray::Click::Double,
        2 => tray::Click::Right,
        3 => tray::Click::Middle,
        _ => tray::Click::Left,
    };
    tray::click(id, k, p.x, p.y);
}

pub fn update_clock(s: &mut Shell, force: bool) {
    let c = status::clock();
    if !force && c.minute == s.last_minute {
        return;
    }
    s.last_minute = c.minute;
    s.bar.set_time(c.time.clone().into());
    s.bar.set_date(c.date.clone().into());
    crate::flyouts::tick(&c.time);
    s.bar.set_long_date(c.long_date.into());
    crate::start::set_clock(&c.time, &c.date);
    if s.bar_full {
        fit(s);
    }
}

pub fn update_status(s: &mut Shell) {
    let g = s.bar.global::<Status>();
    let net = status::network();
    let vol = status::volume();
    let bat = status::battery();
    g.set_net(match net {
        status::Net::None => 0,
        status::Net::Wired => 1,
        status::Net::Wifi => 2,
    });
    g.set_vol(match vol {
        None | Some((_, true)) => 0,
        Some((v, _)) if v <= 0.001 => 1,
        Some((v, _)) if v < 0.5 => 2,
        _ => 3,
    });
    match bat {
        Some((p, ch)) => {
            g.set_bat(match p {
                90.. => 4,
                60..=89 => 3,
                35..=59 => 2,
                15..=34 => 1,
                _ => 0,
            });
            g.set_charging(ch);
        }
        None => g.set_bat(-1),
    }
    let mut tip = status::network_text(net).to_string();
    match vol {
        Some((v, m)) => tip += &format!(" · Volume {}%{}", (v * 100.0).round(), if m { " (muted)" } else { "" }),
        None => tip += " · No audio device",
    }
    if let Some((p, ch)) = bat {
        tip += &format!(" · Battery {p}%{}", if ch { ", charging" } else { "" });
    }
    g.set_tip(tip.clone().into());
    let layout = crate::keyboard::label();
    g.set_layout_name(layout.clone().into());
    crate::start::set_status(g.get_net(), g.get_vol(), g.get_bat(), g.get_charging(), &tip, &layout);
}

pub fn create() -> Result<TaskbarWindow, slint::PlatformError> {
    let ui = TaskbarWindow::new()?;
    ui.window().on_close_requested(|| slint::CloseRequestResponse::KeepWindowShown);
    ui.on_task_clicked(|i| task_clicked(i as usize));
    ui.on_task_middle_clicked(|i| task_middle_clicked(i as usize));
    ui.on_task_right_clicked(|i, _x| task_right_clicked(i as usize));
    ui.on_bar_right_clicked(|_x| bar_right_clicked());
    ui.on_tray_clicked(|id, kind, _x| tray_clicked(id, kind));
    ui.on_show_desktop(|| {
        state::with(show_desktop);
    });
    ui.on_start_clicked(|| crate::start::toggle(crate::start::Page::Apps));
    ui.on_search_clicked(|| crate::start::toggle(crate::start::Page::Search));
    ui.on_start_right_clicked(|_x| crate::start::power_menu());
    ui.on_layout_clicked(crate::switch_layout);
    ui.on_status_clicked(|x| crate::flyouts::toggle_quick(x));
    ui.on_clock_clicked(|x| crate::flyouts::toggle_calendar(x));
    Ok(ui)
}

pub fn models() -> (Rc<VecModel<TaskItem>>, Rc<VecModel<TrayItem>>) {
    (Rc::new(VecModel::default()), Rc::new(VecModel::default()))
}

pub fn attach_models(ui: &TaskbarWindow, t: &Rc<VecModel<TaskItem>>, tr: &Rc<VecModel<TrayItem>>) {
    ui.set_tasks(ModelRc::from(t.clone()));
    ui.set_tray(ModelRc::from(tr.clone()));
}

fn keep_styles(b: HWND) {
    use windows::Win32::UI::WindowsAndMessaging::{GetWindowLongPtrW, GWL_EXSTYLE, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW};
    let want = (WS_EX_NOACTIVATE.0 | WS_EX_TOOLWINDOW.0) as isize;
    if unsafe { GetWindowLongPtrW(b, GWL_EXSTYLE) } & want != want {
        util::make_tool_window(b, true, false);
    }
}

pub fn keep_on_top(s: &mut Shell) {
    use windows::Win32::UI::WindowsAndMessaging::{GetWindowLongPtrW, IsWindowVisible, GWL_EXSTYLE, WS_EX_TOPMOST};
    let Some(b) = bar_hwnd(s) else { return };
    unsafe {
        if !IsWindowVisible(b).as_bool() {
            crate::util::log("taskbar: was hidden, showing it again");
            let _ = s.bar.show();
        }
        keep_styles(b);
        if !s.fullscreen && GetWindowLongPtrW(b, GWL_EXSTYLE) & WS_EX_TOPMOST.0 as isize == 0 {
            crate::util::log("taskbar: lost topmost, setting it again");
            let _ = SetWindowPos(b, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
    }
}
