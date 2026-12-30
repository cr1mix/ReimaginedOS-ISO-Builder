#![windows_subsystem = "windows"]

mod apps;
mod desktop;
mod explorer;
mod fileops;
mod files;
mod flyouts;
mod host;
mod hotkeys;
mod keyboard;
mod menu;
mod search;
mod session;
mod shellmenu;
mod start;
mod state;
mod status;
mod taskbar;
mod tasks;
mod tray;
mod util;

use std::time::Duration;

use slint::ComponentHandle;
use windows::core::HSTRING;
use windows::Win32::Foundation::{GetLastError, ERROR_ALREADY_EXISTS};
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::UI::WindowsAndMessaging::FindWindowW;

use util::log;

slint::include_modules!();

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(|s| s.to_lowercase()).as_deref() {
        Some("--shell") => std::process::exit(run_shell()),
        Some("--files") => std::process::exit(files::main(&args[1..])),
        _ => {
            if util::is_oobe() {
                log("OOBE / setup in progress: starting Explorer instead");
                session::start_explorer();
                return;
            }
            std::process::exit(session::watchdog());
        }
    }
}

fn single_instance(name: &str) -> bool {
    unsafe {
        let _ = CreateMutexW(None, true, &HSTRING::from(name));
        GetLastError() != ERROR_ALREADY_EXISTS
    }
}

fn run_shell() -> i32 {
    if !single_instance(r"Local\ReimaginedOS.Shell") {
        log("--shell: already running");
        return 0;
    }
    let hosting = explorer::enabled();
    if hosting {
        if !explorer::ensure_started() {
            log("--shell: Explorer did not start; going on without it");
        }
    } else if unsafe { FindWindowW(&HSTRING::from("Shell_TrayWnd"), None) }.is_ok_and(|h| !h.is_invalid()) {
        log("--shell: Explorer's taskbar is running; exiting");
        return 0;
    }
    let explorer_runs = hosting && explorer::tray().is_some();
    log(&format!("--shell: start (explorer helper: {explorer_runs})"));
    util::init_com();
    menu::init_dark();
    session::hide_minimized_windows();

    let bar = match taskbar::create() {
        Ok(b) => b,
        Err(e) => {
            log(&format!("taskbar: {e}"));
            return 2;
        }
    };
    let (task_model, tray_model) = taskbar::models();
    taskbar::attach_models(&bar, &task_model, &tray_model);
    let full = taskbar::read_full();
    bar.set_full(full);
    state::install(state::Shell {
        bar,
        task_model,
        tray_model,
        tasks: Default::default(),
        apps: Vec::new(),
        pins: Vec::new(),
        start_pins: Vec::new(),
        groups: Vec::new(),
        fg: 0,
        mru: Vec::new(),
        monitor: Default::default(),
        bar_h: 0,
        bar_rect: Default::default(),
        bar_full: full,
        scale: taskbar::system_scale(),
        fullscreen: false,
        last_minute: 99,
        desktop_shown: Vec::new(),
    });

    state::with(|s| {
        taskbar::place(s);
        taskbar::update_clock(s, true);
        taskbar::update_status(s);
        let _ = s.bar.show();
        if let Some(h) = taskbar::bar_hwnd(s) {
            util::make_tool_window(h, true, true);
            s.bar_rect = Default::default();
            taskbar::fit(s);
            let sc = s.bar.window().scale_factor();
            if (sc - s.scale).abs() > 0.01 {
                s.scale = sc;
                taskbar::place(s);
            }
        }
        taskbar::refresh_tasks(s);
        taskbar::rebuild(s);
    });

    desktop::start();
    host::start(on_host_event);
    tray::start(|| {
        state::with(taskbar::update_tray);
    });
    if explorer_runs {
        host::watch_win_key(
            || start::toggle(start::Page::Apps),
            |vk| match vk {
                0x45 => on_hotkey(hotkeys::Hotkey::Files),
                0x53 if util::shift_down() => on_hotkey(hotkeys::Hotkey::Snip),
                0x53 | 0x51 => on_hotkey(hotkeys::Hotkey::Search),
                0x20 => on_hotkey(hotkeys::Hotkey::Layout),
                0x2C => on_hotkey(hotkeys::Hotkey::Snip),
                _ => {}
            },
        );
    } else {
        hotkeys::install(on_hotkey);
    }

    load_apps();

    if session::first_start_this_session() && !explorer_runs {
        std::thread::spawn(|| {
            std::thread::sleep(Duration::from_millis(1500));
            session::run_startup_apps();
        });
    }
    session::register_folder_handler();
    session::signal_shell_ready();

    let t_clock = slint::Timer::default();
    t_clock.start(slint::TimerMode::Repeated, Duration::from_secs(1), || {
        state::with(|s| taskbar::update_clock(s, false));
    });
    let t_poll = slint::Timer::default();
    t_poll.start(slint::TimerMode::Repeated, Duration::from_secs(2), move || {
        state::with(|s| {
            taskbar::refresh_tasks(s);
            taskbar::keep_on_top(s);
            taskbar::check_options(s);
            taskbar::update_status(s);
        });
        desktop::keep_at_bottom();
        if hosting {
            keep_explorer_hidden();
        }
    });
    let t_tray = slint::Timer::default();
    t_tray.start(slint::TimerMode::Repeated, Duration::from_secs(10), tray::prune);
    slint::Timer::single_shot(Duration::from_secs(20), trim_memory);

    let r = slint::run_event_loop_until_quit();
    log(&format!("--shell: event loop ended ({r:?})"));
    state::shutdown();
    0
}

pub fn load_apps() {
    std::thread::spawn(|| {
        let list = apps::load(48);
        let _ = slint::invoke_from_event_loop(move || {
            state::with(|s| {
                s.pins = apps::load_pins("taskbar.txt", apps::TASKBAR_DEFAULTS, &list);
                s.start_pins = apps::load_pins("start.txt", apps::START_DEFAULTS, &list);
                s.apps = list;
                taskbar::rebuild(s);
            });
            start::apps_changed();
        });
    });
}

fn keep_explorer_hidden() {
    thread_local!(static LAST_TRAY: std::cell::Cell<isize> = const { std::cell::Cell::new(0) });
    let now = explorer::tray().map(|h| h.0 as isize).unwrap_or(0);
    let restarted = now != 0 && LAST_TRAY.with(|c| c.replace(now)) != now;
    if explorer::hide() || restarted {
        tray::raise(restarted);
        state::with(taskbar::place);
        desktop::place();
    }
}

fn trim_memory() {
    unsafe {
        let _ = windows::Win32::System::ProcessStatus::EmptyWorkingSet(windows::Win32::System::Threading::GetCurrentProcess());
    }
}

fn on_host_event(e: host::HostEvent) {
    use host::HostEvent as E;
    match e {
        E::Shell(code, h) => {
            const HSHELL_WINDOWCREATED: u32 = 1;
            const HSHELL_WINDOWACTIVATED: u32 = 4;
            const HSHELL_RUDEAPPACTIVATED: u32 = 0x8004;
            const HSHELL_FLASH: u32 = 0x8006;
            const HSHELL_REDRAW: u32 = 6;
            state::with(|s| match code {
                HSHELL_FLASH => {
                    taskbar::refresh_tasks(s);
                    if s.fg != h && s.tasks.set_flashing(h, true) {
                        taskbar::rebuild(s);
                    }
                }
                HSHELL_WINDOWACTIVATED | HSHELL_RUDEAPPACTIVATED => {
                    taskbar::refresh_tasks(s);
                    if h != 0 {
                        taskbar::on_foreground(s, h);
                    }
                }
                HSHELL_REDRAW => {
                    s.tasks.reload_icon(h);
                    s.tasks.refresh();
                    taskbar::rebuild(s);
                }
                _ => taskbar::refresh_tasks(s),
            });
            if code == HSHELL_WINDOWCREATED {
                desktop::keep_at_bottom();
            }
        }
        E::Foreground(h) => {
            state::with(|s| {
                taskbar::refresh_tasks(s);
                taskbar::on_foreground(s, h);
            });
            start::on_foreground(h);
            flyouts::on_foreground(h);
        }
        E::Display => {
            state::with(|s| {
                s.scale = s.bar.window().scale_factor();
                taskbar::place(s);
            });
            desktop::place();
            desktop::reload_wallpaper();
        }
        E::Setting(what) => {
            if what == "intl" || what.eq_ignore_ascii_case("Policy") {
                state::with(|s| taskbar::update_clock(s, true));
            }
            if what == "spi:20" {
                desktop::reload_wallpaper();
            }
            if what == "spi:47" {
            }
        }
        E::Power => {
            state::with(taskbar::update_status);
        }
    }
}

pub fn switch_layout() {
    keyboard::next();
    slint::Timer::single_shot(Duration::from_millis(120), || {
        state::with(taskbar::update_status);
    });
}

fn on_hotkey(k: hotkeys::Hotkey) {
    use hotkeys::Hotkey as H;
    log(&format!("hotkey {k:?}"));
    unsafe {
        let _ = windows::Win32::UI::WindowsAndMessaging::AllowSetForegroundWindow(windows::Win32::UI::WindowsAndMessaging::ASFW_ANY);
    }
    match k {
        H::Start => start::toggle(start::Page::Apps),
        H::Layout => switch_layout(),
        H::Search => start::toggle(start::Page::Search),
        H::Files => util::open_files(None),
        H::Run => host::run_dialog(),
        H::Desktop => {
            state::with(taskbar::show_desktop);
        }
        H::MinimizeAll => {
            state::with(taskbar::minimize_all);
        }
        H::Settings => util::launch("ms-settings:", None, false),
        H::PowerMenu => start::power_menu(),
        H::QuickSettings => flyouts::toggle_quick(-1.0),
        H::Snip => {
            let snip = format!(r"{}\ReimaginedOS\Apps\reimaginedos_snip.exe", util::windows_dir());
            if std::path::Path::new(&snip).exists() { util::launch(&snip, None, false) } else { util::launch("ms-screenclip:", None, false) }
        }
        H::TaskManager => util::launch("taskmgr.exe", None, false),
    }
}
