use std::cell::RefCell;
use std::rc::Rc;

use slint::{ComponentHandle, ModelRc, SharedString, VecModel};
use windows::core::PCWSTR;
use windows::Win32::Foundation::{HWND, SYSTEMTIME};
use windows::Win32::Globalization::{GetDateFormatEx, GetLocaleInfoEx, ENUM_DATE_FORMATS_FLAGS, LOCALE_IFIRSTDAYOFWEEK, LOCALE_SSHORTESTDAYNAME1};

use crate::util::{self, log};
use crate::{state, status, taskbar, CalendarWindow, DayCell, QuickWindow};

struct Flyouts {
    quick: Option<QuickWindow>,
    quick_open: bool,
    cal: Option<CalendarWindow>,
    cal_open: bool,
    days: Rc<VecModel<DayCell>>,
    month: (i32, i32),
}

thread_local! {
    static F: RefCell<Flyouts> = RefCell::new(Flyouts { quick: None, quick_open: false, cal: None, cal_open: false, days: Rc::new(VecModel::default()), month: (0, 0) });
}

fn with<R>(f: impl FnOnce(&mut Flyouts) -> R) -> Option<R> {
    F.with(|c| c.try_borrow_mut().ok().map(|mut g| f(&mut g)))
}

#[derive(Clone, Copy)]
pub enum At {
    Bar(f32),
    Screen(i32),
}

fn place(w: &slint::Window, at: At, lw: f32, lh: f32) -> Option<HWND> {
    let (mon, bar_h, scale, ax) = state::with(|s| {
        let ax = match at {
            At::Bar(x) if x >= 0.0 => taskbar::anchor(s, x).0,
            At::Screen(px) if px >= 0 => px,
            _ => s.bar_rect.right,
        };
        (s.monitor, s.bar_h, s.scale, ax)
    })?;
    let (pw, ph) = ((lw * scale) as i32, (lh * scale) as i32);
    let m = (12.0 * scale) as i32;
    let right = ax.min(mon.right - m).max(mon.left + pw + m);
    w.set_size(slint::PhysicalSize::new(pw as u32, ph as u32));
    w.set_position(slint::PhysicalPosition::new(right - pw, mon.bottom - bar_h - ph - m));
    None
}

fn after_show(w: &slint::Window) {
    if let Some(h) = ros_common::hwnd_of(w) {
        util::make_tool_window(h, false, true);
        crate::start::round_corners(h);
        util::force_foreground(h);
    }
}

pub fn hide_all() {
    hide_quick();
    hide_calendar();
}

pub fn on_foreground(h: isize) {
    let hw = HWND(h as *mut _);
    if hw == crate::host::hwnd() {
        return;
    }
    let now = unsafe { windows::Win32::UI::WindowsAndMessaging::GetForegroundWindow() };
    let (q, c) = with(|f| {
        let qh = f.quick.as_ref().and_then(|w| ros_common::hwnd_of(w.window()));
        let ch = f.cal.as_ref().and_then(|w| ros_common::hwnd_of(w.window()));
        let q = f.quick_open && qh != Some(hw) && qh != Some(now);
        let c = f.cal_open && ch != Some(hw) && ch != Some(now);
        (q, c)
    })
    .unwrap_or((false, false));
    if q {
        hide_quick();
    }
    if c {
        hide_calendar();
    }
}

fn create_quick() -> Option<QuickWindow> {
    let ui = QuickWindow::new().map_err(|e| log(&format!("quick settings: {e}"))).ok()?;
    ui.on_tile(|i| {
        hide_quick();
        let uri = match i {
            0 => "ms-settings:network",
            1 => "ms-settings:bluetooth",
            2 => "ms-settings:display",
            3 => "ms-settings:sound",
            4 => "ms-settings:powersleep",
            _ => "ms-settings:easeofaccess",
        };
        util::launch(uri, None, false);
    });
    ui.on_volume_changed(|v| {
        status::set_volume(v);
        with(|f| {
            if let Some(q) = &f.quick {
                q.set_muted(false);
            }
        });
        state::with(taskbar::update_status);
    });
    ui.on_mute_clicked(|| {
        let m = status::volume().map(|(_, m)| m).unwrap_or(false);
        status::set_mute(!m);
        refresh_quick();
        state::with(taskbar::update_status);
    });
    ui.on_settings_clicked(|| {
        hide_quick();
        util::launch("ms-settings:", None, false);
    });
    ui.on_power_clicked(|| {
        hide_quick();
        crate::start::power_menu();
    });
    ui.on_closed(hide_quick);
    Some(ui)
}

fn refresh_quick() {
    let net = status::network();
    let vol = status::volume();
    let bat = status::battery();
    with(|f| {
        let Some(q) = &f.quick else { return };
        q.set_net(match net {
            status::Net::None => 0,
            status::Net::Wired => 1,
            status::Net::Wifi => 2,
        });
        q.set_net_label(match net {
            status::Net::Wifi => "Wi-Fi",
            status::Net::Wired => "Ethernet",
            status::Net::None => "Network",
        }
        .into());
        q.set_net_detail(if net == status::Net::None { "Not connected" } else { "Connected" }.into());
        q.set_has_audio(vol.is_some());
        if let Some((v, m)) = vol {
            q.set_volume(v);
            q.set_muted(m);
        }
        match bat {
            Some((p, ch)) => {
                q.set_battery(p as i32);
                q.set_charging(ch);
                q.set_battery_text(format!("{p}%{}", if ch { " · charging" } else { "" }).into());
            }
            None => q.set_battery(-1),
        }
    });
}

pub fn toggle_quick(x: f32) {
    toggle_quick_at(At::Bar(x));
}

pub fn toggle_quick_at(at: At) {
    if with(|f| f.quick_open).unwrap_or(false) {
        hide_quick();
        return;
    }
    crate::start::hide();
    hide_calendar();
    with(|f| {
        if f.quick.is_none() {
            f.quick = create_quick();
        }
    });
    refresh_quick();
    let shown = with(|f| {
        let q = f.quick.as_ref()?;
        place(q.window(), at, 380.0, 392.0);
        let _ = q.show();
        after_show(q.window());
        f.quick_open = true;
        Some(())
    })
    .flatten();
    if shown.is_some() {
        state::with(|s| s.bar.set_status_open(true));
    }
}

fn hide_quick() {
    let was = with(|f| {
        let w = f.quick_open;
        if w {
            if let Some(q) = &f.quick {
                let _ = q.hide();
            }
            f.quick_open = false;
        }
        w
    })
    .unwrap_or(false);
    if was {
        state::with(|s| s.bar.set_status_open(false));
    }
}

fn locale_string(lctype: u32) -> String {
    let mut b = [0u16; 128];
    let n = unsafe { GetLocaleInfoEx(PCWSTR::null(), lctype, Some(&mut b)) };
    if n > 0 {
        util::from_wide(&b)
    } else {
        String::new()
    }
}

fn first_day_of_week() -> i32 {
    locale_string(LOCALE_IFIRSTDAYOFWEEK).trim().parse().unwrap_or(0).clamp(0, 6)
}

fn days_in_month(y: i32, m: i32) -> i32 {
    match m {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        _ if (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 => 29,
        _ => 28,
    }
}

fn weekday(y: i32, m: i32, d: i32) -> i32 {
    const T: [i32; 12] = [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4];
    let y = if m < 3 { y - 1 } else { y };
    let w = (y + y / 4 - y / 100 + y / 400 + T[(m - 1) as usize] + d) % 7;
    (w + 6) % 7
}

fn month_title(y: i32, m: i32) -> String {
    let st = SYSTEMTIME { wYear: y as u16, wMonth: m as u16, wDay: 1, ..Default::default() };
    let fmt: Vec<u16> = "MMMM yyyy".encode_utf16().chain(Some(0)).collect();
    let mut b = [0u16; 64];
    let n = unsafe { GetDateFormatEx(PCWSTR::null(), ENUM_DATE_FORMATS_FLAGS(0), Some(&st), PCWSTR(fmt.as_ptr()), Some(&mut b), PCWSTR::null()) };
    if n > 0 {
        util::from_wide(&b)
    } else {
        format!("{y}-{m:02}")
    }
}

fn fill_month(f: &mut Flyouts) {
    let (y, m) = f.month;
    let now = status::clock().st;
    let first = first_day_of_week();
    let lead = (weekday(y, m, 1) - first + 7) % 7;
    let (py, pm) = if m == 1 { (y - 1, 12) } else { (y, m - 1) };
    let prev_days = days_in_month(py, pm);
    let mut cells = Vec::with_capacity(42);
    for i in 0..lead {
        cells.push(DayCell { day: prev_days - lead + 1 + i, current: false, today: false });
    }
    for d in 1..=days_in_month(y, m) {
        let today = y == now.wYear as i32 && m == now.wMonth as i32 && d == now.wDay as i32;
        cells.push(DayCell { day: d, current: true, today });
    }
    let mut d = 1;
    while cells.len() < 42 {
        cells.push(DayCell { day: d, current: false, today: false });
        d += 1;
    }
    f.days.set_vec(cells);
    if let Some(c) = &f.cal {
        c.set_month_title(month_title(y, m).into());
    }
}

fn shift_month(delta: i32) {
    with(|f| {
        let (y, m) = f.month;
        let idx = y * 12 + (m - 1) + delta;
        f.month = (idx.div_euclid(12), idx.rem_euclid(12) + 1);
        fill_month(f);
    });
}

fn create_calendar(days: &Rc<VecModel<DayCell>>) -> Option<CalendarWindow> {
    let ui = CalendarWindow::new().map_err(|e| log(&format!("calendar: {e}"))).ok()?;
    ui.set_days(ModelRc::from(days.clone()));
    let first = first_day_of_week();
    let names: Vec<SharedString> = (0..7).map(|i| locale_string(LOCALE_SSHORTESTDAYNAME1 + ((first + i) % 7) as u32).into()).collect();
    ui.set_weekdays(ModelRc::from(Rc::new(VecModel::from(names))));
    ui.on_prev_month(|| shift_month(-1));
    ui.on_next_month(|| shift_month(1));
    ui.on_today(|| {
        let now = status::clock().st;
        with(|f| {
            f.month = (now.wYear as i32, now.wMonth as i32);
            fill_month(f);
        });
    });
    ui.on_settings_clicked(|| {
        hide_calendar();
        util::launch("ms-settings:dateandtime", None, false);
    });
    ui.on_closed(hide_calendar);
    Some(ui)
}

pub fn toggle_calendar(x: f32) {
    toggle_calendar_at(At::Bar(x));
}

pub fn toggle_calendar_at(at: At) {
    if with(|f| f.cal_open).unwrap_or(false) {
        hide_calendar();
        return;
    }
    crate::start::hide();
    hide_quick();
    let c = status::clock();
    let shown = with(|f| {
        if f.cal.is_none() {
            f.cal = create_calendar(&f.days);
        }
        f.month = (c.st.wYear as i32, c.st.wMonth as i32);
        fill_month(f);
        let cal = f.cal.as_ref()?;
        cal.set_time(c.time.clone().into());
        cal.set_long_date(c.long_date.clone().into());
        place(cal.window(), at, 360.0, 500.0);
        let _ = cal.show();
        after_show(cal.window());
        f.cal_open = true;
        Some(())
    })
    .flatten();
    if shown.is_some() {
        state::with(|s| s.bar.set_calendar_open(true));
    }
}

fn hide_calendar() {
    let was = with(|f| {
        let w = f.cal_open;
        if w {
            if let Some(c) = &f.cal {
                let _ = c.hide();
            }
            f.cal_open = false;
        }
        w
    })
    .unwrap_or(false);
    if was {
        state::with(|s| s.bar.set_calendar_open(false));
    }
}

pub fn tick(time: &str) {
    with(|f| {
        if f.cal_open {
            if let Some(c) = &f.cal {
                c.set_time(time.into());
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn weekdays() {
        assert_eq!(weekday(2026, 12, 17), 3);
        assert_eq!(weekday(2024, 2, 29), 3);
        assert_eq!(weekday(2000, 1, 1), 5);
        assert_eq!(days_in_month(2024, 2), 29);
        assert_eq!(days_in_month(2100, 2), 28);
    }
}
