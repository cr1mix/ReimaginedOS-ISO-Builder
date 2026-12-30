use std::cell::RefCell;
use std::rc::Rc;
use std::time::SystemTime;

use ros_common::icons::{self, Buffer};
use slint::{ComponentHandle, Model, ModelRc, VecModel};
use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows::Win32::UI::Shell::{DefSubclassProc, SetWindowSubclass};
use windows::Win32::UI::WindowsAndMessaging::{
    GetWindow, PostMessageW, SetWindowPos, SystemParametersInfoW, GW_HWNDNEXT, GW_HWNDPREV, HWND_BOTTOM, SPI_GETDESKWALLPAPER, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE,
    SWP_NOZORDER, SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS, WINDOWPOS, WM_ACTIVATE, WM_APP, WM_WINDOWPOSCHANGED, WM_WINDOWPOSCHANGING,
};

use crate::menu::{self, Item};
use crate::shellmenu::{self, Chosen};
use crate::util::{self, log};
use crate::{fileops, state, DeskIcon, DesktopWindow};

#[derive(Clone)]
struct DItem {
    name: String,
    path: String,
    dir: bool,
    system: bool,
}

struct Desk {
    ui: DesktopWindow,
    model: Rc<VecModel<DeskIcon>>,
    items: Vec<DItem>,
    selected: Vec<usize>,
    anchor: usize,
    stamp: Vec<Option<SystemTime>>,
    loading: bool,
    pending_rename: Option<String>,
}

thread_local! {
    static D: RefCell<Option<Desk>> = const { RefCell::new(None) };
}

fn with<R>(f: impl FnOnce(&mut Desk) -> R) -> Option<R> {
    D.with(|c| c.try_borrow_mut().ok().and_then(|mut g| g.as_mut().map(f)))
}

const SYSTEM_ICONS: &[(&str, bool)] = &[
    ("{20D04FE0-3AEA-1069-A2D8-08002B30309D}", false),
    ("{59031a47-3f72-44a7-89c5-5595fe6b30ee}", false),
    ("{F02C1A0D-BE21-4350-88B0-7367FC96EF3C}", false),
    ("{5399E694-6CE5-4D6C-8FCE-1D8870FDCBA0}", false),
    ("{645FF040-5081-101B-9F08-00AA002F954E}", true),
];

fn desktop_dirs() -> Vec<String> {
    use windows::Win32::UI::Shell::{FOLDERID_Desktop, FOLDERID_PublicDesktop};
    [util::known_folder(&FOLDERID_Desktop), util::known_folder(&FOLDERID_PublicDesktop)].into_iter().flatten().collect()
}

fn stamps() -> Vec<Option<SystemTime>> {
    desktop_dirs().iter().map(|d| std::fs::metadata(d).and_then(|m| m.modified()).ok()).collect()
}

fn system_icon_shown(clsid: &str, default: bool) -> bool {
    match util::reg_dword(false, r"Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel", clsid) {
        Some(v) => v == 0,
        None => default,
    }
}

fn hide_ext() -> bool {
    util::reg_dword(false, r"Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced", "HideFileExt").unwrap_or(1) != 0
}

fn list_items() -> Vec<DItem> {
    let mut out = Vec::new();
    for (clsid, def) in SYSTEM_ICONS {
        if system_icon_shown(clsid, *def) {
            out.push(DItem { name: String::new(), path: format!("::{clsid}"), dir: true, system: true });
        }
    }
    let hide = hide_ext();
    let mut files: Vec<DItem> = Vec::new();
    for d in desktop_dirs() {
        let Ok(rd) = std::fs::read_dir(&d) else { continue };
        for e in rd.flatten() {
            use std::os::windows::fs::MetadataExt;
            let Ok(md) = e.metadata() else { continue };
            if md.file_attributes() & (0x2 | 0x4) != 0 {
                continue;
            }
            let file = e.file_name().to_string_lossy().into_owned();
            if file.eq_ignore_ascii_case("desktop.ini") {
                continue;
            }
            let dir = md.is_dir();
            let p = e.path();
            let ext = p.extension().map(|x| x.to_string_lossy().to_lowercase()).unwrap_or_default();
            let name = if !dir && (ext == "lnk" || ext == "url" || (hide && !ext.is_empty())) {
                p.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or(file)
            } else {
                file
            };
            files.push(DItem { name, path: p.to_string_lossy().into_owned(), dir, system: false });
        }
    }
    let is_url = |i: &DItem| !i.dir && i.path.to_ascii_lowercase().ends_with(".url");
    files.sort_by(|a, b| b.dir.cmp(&a.dir).then_with(|| is_url(b).cmp(&is_url(a))).then_with(|| util::natural_cmp(&a.name, &b.name)));
    out.extend(files);
    out
}

fn load_details(items: Vec<DItem>) -> Vec<(String, Option<Buffer>)> {
    util::init_com();
    items
        .iter()
        .map(|it| {
            let name = if it.system { util::display_name(&it.path).unwrap_or_else(|| it.path.clone()) } else { it.name.clone() };
            (name, icons::shell_item_image(&it.path, 48, false))
        })
        .collect()
}

pub fn reload() {
    let items = list_items();
    let st = stamps();
    let Some(()) = with(|d| {
        d.items = items.clone();
        d.stamp = st;
        d.selected.clear();
        d.loading = true;
    }) else {
        return;
    };
    std::thread::spawn(move || {
        let details = load_details(items.clone());
        let _ = slint::invoke_from_event_loop(move || {
            with(|d| {
                if d.items.len() != items.len() || d.items.iter().zip(&items).any(|(a, b)| a.path != b.path) {
                    return;
                }
                let cut = cut_paths();
                let rows: Vec<DeskIcon> = d
                    .items
                    .iter_mut()
                    .zip(details)
                    .map(|(it, (name, icon))| {
                        it.name = name;
                        DeskIcon {
                            name: it.name.clone().into(),
                            has_icon: icon.is_some(),
                            icon: icon.map(slint::Image::from_rgba8).unwrap_or_default(),
                            selected: false,
                            cut: cut.iter().any(|c| c.eq_ignore_ascii_case(&it.path)),
                        }
                    })
                    .collect();
                util::sync_model(&d.model, rows);
                d.loading = false;
            });
            let pending = with(|d| {
                let p = d.pending_rename.take()?;
                d.items.iter().position(|i| i.path.eq_ignore_ascii_case(&p))
            })
            .flatten();
            if let Some(i) = pending {
                select(&[i]);
                with(|d| d.anchor = i);
                begin_rename();
            }
        });
    });
}

fn cut_paths() -> Vec<String> {
    Vec::new()
}

fn wallpaper_path() -> String {
    let mut b = [0u16; 520];
    unsafe {
        let _ = SystemParametersInfoW(SPI_GETDESKWALLPAPER, b.len() as u32, Some(b.as_mut_ptr() as *mut _), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0));
    }
    util::from_wide(&b)
}

fn wallpaper_fit() -> i32 {
    let tile = util::reg_string(false, r"Control Panel\Desktop", "TileWallpaper").unwrap_or_default() == "1";
    if tile {
        return 4;
    }
    match util::reg_string(false, r"Control Panel\Desktop", "WallpaperStyle").unwrap_or_default().trim() {
        "6" => 1,
        "2" => 2,
        "0" => 3,
        _ => 0,
    }
}

fn background_color() -> slint::Color {
    let s = util::reg_string(false, r"Control Panel\Colors", "Background").unwrap_or_default();
    let v: Vec<u8> = s.split_whitespace().filter_map(|x| x.parse().ok()).collect();
    if v.len() == 3 {
        slint::Color::from_rgb_u8(v[0], v[1], v[2])
    } else {
        slint::Color::from_rgb_u8(0x1A, 0x11, 0x10)
    }
}

pub fn reload_wallpaper() {
    let path = wallpaper_path();
    let fit = wallpaper_fit();
    let bg = background_color();
    let size = state::with(|s| (s.monitor.right - s.monitor.left).max(s.monitor.bottom - s.monitor.top)).unwrap_or(1920);
    with(|d| {
        d.ui.set_bg(bg);
        d.ui.set_fit(fit);
        if path.is_empty() {
            d.ui.set_has_wallpaper(false);
        }
    });
    if path.is_empty() {
        return;
    }
    std::thread::spawn(move || {
        util::init_com();
        let img = icons::shell_item_image(&path, size.max(256), true);
        let _ = slint::invoke_from_event_loop(move || {
            with(|d| match img {
                Some(b) => {
                    d.ui.set_wallpaper(slint::Image::from_rgba8(b));
                    d.ui.set_has_wallpaper(true);
                }
                None => {
                    log(&format!("wallpaper: cannot load {path}"));
                    d.ui.set_has_wallpaper(false);
                }
            });
        });
    });
}

const WM_BACK_TO_BOTTOM: u32 = WM_APP + 0x51;

unsafe extern "system" fn bottom_proc(h: HWND, msg: u32, wp: WPARAM, lp: LPARAM, _id: usize, _data: usize) -> LRESULT {
    if msg == WM_WINDOWPOSCHANGING && lp.0 != 0 {
        let pos = &mut *(lp.0 as *mut WINDOWPOS);
        pos.hwndInsertAfter = HWND_BOTTOM;
        pos.flags &= !SWP_NOZORDER;
    }
    let raised = match msg {
        WM_WINDOWPOSCHANGED if lp.0 != 0 => {
            let pos = &*(lp.0 as *const WINDOWPOS);
            (pos.flags.0 & SWP_NOZORDER.0) == 0 && pos.hwndInsertAfter != HWND_BOTTOM
        }
        WM_ACTIVATE => (wp.0 & 0xFFFF) != 0,
        _ => false,
    };
    if raised {
        let _ = PostMessageW(Some(h), WM_BACK_TO_BOTTOM, WPARAM(0), LPARAM(0));
    }
    if msg == WM_BACK_TO_BOTTOM {
        thread_local!(static LOGGED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) });
        if GetWindow(h, GW_HWNDPREV).map(|p| !p.is_invalid()).unwrap_or(false) && !LOGGED.with(|l| l.replace(true)) {
            log("desktop: raised above other windows, putting it back at the bottom");
        }
        let _ = SetWindowPos(h, Some(HWND_BOTTOM), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        return LRESULT(0);
    }
    DefSubclassProc(h, msg, wp, lp)
}

pub fn keep_at_bottom() {
    let Some(h) = hwnd() else { return };
    unsafe {
        let mut next = GetWindow(h, GW_HWNDNEXT).ok();
        while let Some(n) = next.filter(|n| !n.is_invalid()) {
            if crate::tasks::is_task_window(n) {
                let _ = SetWindowPos(h, Some(HWND_BOTTOM), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                log("desktop: a program window was below it, back to the bottom");
                return;
            }
            next = GetWindow(n, GW_HWNDNEXT).ok();
        }
    }
}

fn pin_to_bottom(tries: u32) {
    match hwnd() {
        Some(h) => unsafe {
            util::make_tool_window(h, false, false);
            let ok = SetWindowSubclass(h, Some(bottom_proc), 1, 0).as_bool();
            let _ = SetWindowPos(h, Some(HWND_BOTTOM), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            log(&format!("desktop: pinned to the bottom (subclass {ok}, after {tries} tries)"));
        },
        None if tries < 200 => slint::Timer::single_shot(std::time::Duration::from_millis(50), move || pin_to_bottom(tries + 1)),
        None => log("desktop: no window after 10 s, not pinned to the bottom"),
    }
}

pub fn hwnd() -> Option<HWND> {
    with(|d| ros_common::hwnd_of(d.ui.window())).flatten()
}

pub fn start() {
    let ui = match DesktopWindow::new() {
        Ok(u) => u,
        Err(e) => {
            log(&format!("desktop: {e}"));
            return;
        }
    };
    ui.window().on_close_requested(|| {
        slint::Timer::single_shot(std::time::Duration::ZERO, crate::start::power_menu);
        slint::CloseRequestResponse::KeepWindowShown
    });
    let model = Rc::new(VecModel::default());
    ui.set_icons(ModelRc::from(model.clone()));
    ui.on_icon_clicked(|i, _, _| click(i as usize));
    ui.on_icon_opened(|i| open(i as usize));
    ui.on_icon_right_clicked(|i| item_menu(i as usize));
    ui.on_background_clicked(|| select(&[]));
    ui.on_band_select(|x, y, w, h, rows| band_select(x, y, w, h, rows.max(1) as usize));
    ui.on_background_right_clicked(background_menu);
    ui.on_key(|k, ctrl, shift| key(k.as_str(), ctrl, shift));
    ui.on_rename_done(|i, t| {
        if with(|d| d.ui.get_renaming() == i).unwrap_or(false) {
            finish_rename(i as usize, t.as_str());
        }
    });
    ui.on_rename_cancelled(|| {
        with(|d| d.ui.set_renaming(-1));
    });
    D.with(|c| *c.borrow_mut() = Some(Desk { ui, model, items: Vec::new(), selected: Vec::new(), anchor: 0, stamp: Vec::new(), loading: false, pending_rename: None }));
    place();
    with(|d| {
        let _ = d.ui.show();
    });
    pin_to_bottom(0);
    reload_wallpaper();
    reload();
    let t = slint::Timer::default();
    t.start(slint::TimerMode::Repeated, std::time::Duration::from_secs(2), || {
        let now = stamps();
        let changed = with(|d| d.stamp != now && d.ui.get_renaming() < 0).unwrap_or(false);
        if changed {
            reload();
        }
    });
    std::mem::forget(t);
}

pub fn place() {
    let Some((m, bar_h, scale)) = state::with(|s| (s.monitor, s.bar_h, s.scale)) else { return };
    with(|d| {
        let w = d.ui.window();
        w.set_position(slint::PhysicalPosition::new(m.left, m.top));
        w.set_size(slint::PhysicalSize::new((m.right - m.left) as u32, (m.bottom - m.top) as u32));
        d.ui.set_area_height((m.bottom - m.top - bar_h) as f32 / scale);
    });
}

fn select(idx: &[usize]) {
    with(|d| {
        d.selected = idx.to_vec();
        for i in 0..d.model.row_count() {
            if let Some(mut r) = d.model.row_data(i) {
                let s = idx.contains(&i);
                if r.selected != s {
                    r.selected = s;
                    d.model.set_row_data(i, r);
                }
            }
        }
        if let Some(&f) = idx.last() {
            d.ui.set_focus_index(f as i32);
        }
    });
}

fn band_select(x: f32, y: f32, w: f32, h: f32, rows: usize) {
    let (r, b) = (x + w, y + h);
    let hit = with(|d| {
        let s: Vec<usize> = (0..d.model.row_count())
            .filter(|&i| {
                let ix = 8.0 + (i / rows) as f32 * 88.0;
                let iy = 8.0 + (i % rows) as f32 * 100.0;
                ix < r && ix + 84.0 > x && iy < b && iy + 96.0 > y
            })
            .collect();
        if let Some(&f) = s.first() {
            d.anchor = f;
        }
        (s.clone() != d.selected).then_some(s)
    })
    .flatten();
    if let Some(s) = hit {
        select(&s);
    }
}

fn click(i: usize) {
    let (ctrl, shift) = (util::ctrl_down(), util::shift_down());
    let sel = with(|d| {
        let mut s = d.selected.clone();
        if shift {
            let (a, b) = (d.anchor.min(i), d.anchor.max(i));
            s = (a..=b).collect();
        } else if ctrl {
            if let Some(p) = s.iter().position(|x| *x == i) {
                s.remove(p);
            } else {
                s.push(i);
            }
            d.anchor = i;
        } else {
            s = vec![i];
            d.anchor = i;
        }
        s
    })
    .unwrap_or_default();
    select(&sel);
}

fn selected_items() -> Vec<DItem> {
    with(|d| d.selected.iter().filter_map(|i| d.items.get(*i).cloned()).collect()).unwrap_or_default()
}

fn open_item(it: &DItem) {
    if it.system {
        match it.path.as_str() {
            "::{5399E694-6CE5-4D6C-8FCE-1D8870FDCBA0}" => util::launch("control.exe", None, false),
            "::{59031a47-3f72-44a7-89c5-5595fe6b30ee}" => util::open_files(Some(&util::profile_dir())),
            p => util::open_files(Some(p)),
        }
    } else if it.dir {
        util::open_files(Some(&it.path));
    } else {
        util::launch(&it.path, None, false);
    }
}

fn open(i: usize) {
    if let Some(it) = with(|d| d.items.get(i).cloned()).flatten() {
        open_item(&it);
    }
}

const M_OPEN_FILES: u32 = 1;

fn item_menu(i: usize) {
    let in_sel = with(|d| d.selected.contains(&i)).unwrap_or(false);
    if !in_sel {
        select(&[i]);
        with(|d| d.anchor = i);
    }
    let items = selected_items();
    if items.is_empty() {
        return;
    }
    let paths: Vec<String> = items.iter().map(|i| i.path.clone()).collect();
    let extra = if items.len() == 1 && items[0].dir && !items[0].system {
        vec![shellmenu::Extra { id: M_OPEN_FILES, text: "Open in Files".into() }]
    } else {
        Vec::new()
    };
    let owner = shellmenu::owner();
    match shellmenu::show(&paths, &extra, &["rename", "delete", "cut", "copy", "open", "explore"]) {
        Chosen::Extra(M_OPEN_FILES) => open_item(&items[0]),
        Chosen::Shell(v) => match v.to_lowercase().as_str() {
            "rename" => begin_rename(),
            "delete" => fileops::delete(&file_paths(&items), util::shift_down(), owner),
            "cut" => fileops::clipboard_set(&file_paths(&items), true, owner),
            "copy" => fileops::clipboard_set(&file_paths(&items), false, owner),
            "open" | "explore" => {
                for it in &items {
                    open_item(it);
                }
            }
            _ => {}
        },
        _ => {}
    }
}

fn file_paths(items: &[DItem]) -> Vec<String> {
    items.iter().filter(|i| !i.system).map(|i| i.path.clone()).collect()
}

const B_REFRESH: u32 = 1;
const B_PASTE: u32 = 2;
const B_NEW_FOLDER: u32 = 3;
const B_NEW_TEXT: u32 = 4;
const B_TERMINAL: u32 = 5;
const B_DISPLAY: u32 = 6;
const B_PERSONALIZE: u32 = 7;
const B_ICONS: u32 = 8;
const B_SHOW_ICONS: u32 = 9;

fn user_desktop() -> String {
    util::known_folder(&windows::Win32::UI::Shell::FOLDERID_Desktop).unwrap_or_else(|| format!(r"{}\Desktop", util::profile_dir()))
}

fn background_menu() {
    select(&[]);
    let shown = with(|d| d.ui.get_show_icons()).unwrap_or(true);
    let paste = if fileops::clipboard_has_files() { menu::cmd(B_PASTE, "Paste") } else { Item::Disabled(B_PASTE, "Paste".into()) };
    let items = vec![
        Item::Sub(
            "View".into(),
            vec![Item::Check(B_SHOW_ICONS, "Show desktop icons".into(), shown), menu::cmd(B_ICONS, "Desktop icon settings")],
        ),
        menu::cmd(B_REFRESH, "Refresh"),
        Item::Sep,
        paste,
        Item::Sub("New".into(), vec![menu::cmd(B_NEW_FOLDER, "Folder"), menu::cmd(B_NEW_TEXT, "Text Document")]),
        Item::Sep,
        menu::cmd(B_TERMINAL, "Open in Terminal"),
        Item::Sep,
        menu::cmd(B_DISPLAY, "Display settings"),
        menu::cmd(B_PERSONALIZE, "Personalize"),
    ];
    let owner = shellmenu::owner();
    let dir = user_desktop();
    match shellmenu::simple(&items) {
        B_REFRESH => {
            reload_wallpaper();
            reload();
        }
        B_PASTE => fileops::paste(&dir, owner),
        B_NEW_FOLDER => {
            if let Some(p) = fileops::new_folder(&dir) {
                rename_after_reload(p);
            }
        }
        B_NEW_TEXT => {
            if let Some(p) = fileops::new_text_file(&dir) {
                rename_after_reload(p);
            }
        }
        B_TERMINAL => util::terminal(&dir, false),
        B_DISPLAY => util::launch("ms-settings:display", None, false),
        B_PERSONALIZE => util::launch("ms-settings:personalization", None, false),
        B_ICONS => util::launch("ms-settings:themes", None, false),
        B_SHOW_ICONS => {
            with(|d| d.ui.set_show_icons(!shown));
        }
        _ => {}
    }
}

fn rename_after_reload(path: String) {
    with(|d| d.pending_rename = Some(path));
    reload();
}

fn begin_rename() {
    with(|d| {
        if let Some(&i) = d.selected.first() {
            if let Some(it) = d.items.get(i) {
                if it.system {
                    return;
                }
                let file = std::path::Path::new(&it.path).file_name().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
                d.ui.invoke_start_rename(i as i32, file.into());
            }
        }
    });
}

fn finish_rename(i: usize, text: &str) {
    let it = with(|d| {
        d.ui.set_renaming(-1);
        d.items.get(i).cloned()
    })
    .flatten();
    let Some(it) = it else { return };
    if text.trim().is_empty() || std::path::Path::new(&it.path).file_name().is_some_and(|n| n.to_string_lossy() == text) {
        return;
    }
    match fileops::rename(&it.path, text) {
        Ok(_) => reload(),
        Err(e) => {
            log(&format!("rename: {e}"));
            util::message_box("Rename", &e);
        }
    }
}

fn key(k: &str, ctrl: bool, shift: bool) {
    let owner = shellmenu::owner();
    let items = selected_items();
    let count = with(|d| d.items.len()).unwrap_or(0);
    let focus = with(|d| d.selected.last().copied()).flatten();
    match k {
        "\u{7f}" => {
            let p = file_paths(&items);
            if !p.is_empty() {
                fileops::delete(&p, shift, owner);
            }
        }
        "\u{f705}" => begin_rename(),
        "\u{f708}" => {
            reload_wallpaper();
            reload();
        }
        "\n" | "\r" => {
            for it in &items {
                open_item(it);
            }
        }
        "a" | "A" if ctrl => select(&(0..count).collect::<Vec<_>>()),
        "c" | "C" if ctrl => fileops::clipboard_set(&file_paths(&items), false, owner),
        "x" | "X" if ctrl => fileops::clipboard_set(&file_paths(&items), true, owner),
        "v" | "V" if ctrl => fileops::paste(&user_desktop(), owner),
        "\u{f700}" | "\u{f701}" | "\u{f702}" | "\u{f703}" if count > 0 => {
            let rows = with(|d| ((d.ui.get_area_height() - 16.0) / 100.0).floor().max(1.0) as usize).unwrap_or(1);
            let cur = focus.unwrap_or(0) as isize;
            let n = match k {
                "\u{f700}" => cur - 1,
                "\u{f701}" => cur + 1,
                "\u{f702}" => cur - rows as isize,
                _ => cur + rows as isize,
            };
            let n = n.clamp(0, count as isize - 1) as usize;
            if focus.is_none() {
                select(&[0]);
            } else {
                select(&[n]);
            }
            with(|d| d.anchor = n);
        }
        _ => {}
    }
}
