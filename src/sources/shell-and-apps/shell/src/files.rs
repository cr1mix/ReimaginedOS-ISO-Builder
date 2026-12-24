use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::Path;
use std::rc::Rc;

use ros_common::icons::{self, Buffer};
use slint::{ComponentHandle, Model, ModelRc, VecModel};
use windows::core::{w, Interface, HSTRING, PCWSTR};
use windows::Win32::Foundation::{GetLastError, ERROR_ALREADY_EXISTS, HWND, LPARAM, LRESULT, WPARAM};
use windows::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
use windows::Win32::System::Com::{CoTaskMemFree, IBindCtx};
use windows::Win32::System::DataExchange::COPYDATASTRUCT;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::UI::Shell::{
    IEnumShellItems, IShellItem, SHCreateItemFromParsingName, SHGetFileInfoW, BHID_EnumItems, SHFILEINFOW, SHGFI_TYPENAME,
    SHGFI_USEFILEATTRIBUTES, SIGDN_DESKTOPABSOLUTEPARSING, SIGDN_FILESYSPATH, SIGDN_NORMALDISPLAY,
};
use windows::Win32::Storage::FileSystem::FILE_FLAGS_AND_ATTRIBUTES;
use windows::Win32::UI::WindowsAndMessaging::{CreateWindowExW, DefWindowProcW, FindWindowW, RegisterClassW, SendMessageW, WM_COPYDATA, WNDCLASSW, WS_EX_TOOLWINDOW, WS_POPUP};

use windows::Win32::System::SystemServices::{SFGAO_FILESYSTEM, SFGAO_FOLDER};

use crate::menu::{self, Item};
use crate::shellmenu::{self, Chosen};
use crate::util::{self, log};
use crate::{fileops, Crumb, FileRow, FilesWindow, GridCell, GridRow, NavItem};

const THIS_PC: &str = "::{20D04FE0-3AEA-1069-A2D8-08002B30309D}";
const RECYCLE_BIN: &str = "::{645FF040-5081-101B-9F08-00AA002F954E}";
const NETWORK: &str = "::{F02C1A0D-BE21-4350-88B0-7367FC96EF3C}";

#[derive(Clone)]
struct Entry {
    name: String,
    lower: String,
    path: String,
    dir: bool,
    size: Option<u64>,
    modified: u64,
    kind: String,
    ext: String,
    note: String,
}

#[derive(Clone, PartialEq)]
enum Loc {
    Fs(String),
    Shell(String, String),
}

impl Loc {
    fn key(&self) -> String {
        match self {
            Loc::Fs(p) => p.to_lowercase(),
            Loc::Shell(p, _) => p.to_lowercase(),
        }
    }
    fn parsing(&self) -> &str {
        match self {
            Loc::Fs(p) | Loc::Shell(p, _) => p,
        }
    }
    fn title(&self) -> String {
        match self {
            Loc::Fs(p) => Path::new(p).file_name().map(|s| s.to_string_lossy().into_owned()).unwrap_or_else(|| p.clone()),
            Loc::Shell(_, n) => n.clone(),
        }
    }
}

struct Win {
    id: u32,
    ui: FilesWindow,
    rows: Rc<VecModel<FileRow>>,
    grid: Rc<VecModel<GridRow>>,
    nav_model: Rc<VecModel<NavItem>>,
    nav: Vec<Option<String>>,
    loc: Loc,
    back: Vec<Loc>,
    forward: Vec<Loc>,
    entries: Vec<Entry>,
    view: Vec<usize>,
    sel: Vec<bool>,
    anchor: usize,
    focus: usize,
    icons: Vec<Option<Buffer>>,
    generation: u64,
    sort_col: i32,
    sort_desc: bool,
    show_hidden: bool,
    cut: Vec<String>,
    pending_select: Option<String>,
    pending_rename: bool,
}

thread_local! {
    static WINS: RefCell<Vec<Win>> = const { RefCell::new(Vec::new()) };
    static NEXT: Cell<u32> = const { Cell::new(1) };
    static TYPE_NAMES: RefCell<HashMap<String, String>> = RefCell::new(HashMap::new());
}

fn with<R>(id: u32, f: impl FnOnce(&mut Win) -> R) -> Option<R> {
    WINS.with(|w| w.try_borrow_mut().ok().and_then(|mut v| v.iter_mut().find(|x| x.id == id).map(f)))
}

pub fn main(path: Option<String>) -> i32 {
    unsafe {
        let _ = CreateMutexW(None, true, &HSTRING::from(r"Local\ReimaginedOS.Files"));
        if GetLastError() == ERROR_ALREADY_EXISTS {
            if let Ok(h) = FindWindowW(w!("ReimaginedOS.FilesIPC"), PCWSTR::null()) {
                if !h.is_invalid() {
                    let p: Vec<u16> = path.clone().unwrap_or_default().encode_utf16().chain(Some(0)).collect();
                    let cds = COPYDATASTRUCT { dwData: 1, cbData: (p.len() * 2) as u32, lpData: p.as_ptr() as *mut _ };
                    let _ = windows::Win32::UI::WindowsAndMessaging::AllowSetForegroundWindow(windows::Win32::UI::WindowsAndMessaging::ASFW_ANY);
                    SendMessageW(h, WM_COPYDATA, Some(WPARAM(0)), Some(LPARAM(&cds as *const _ as isize)));
                    return 0;
                }
            }
        }
    }
    util::init_com();
    menu::init_dark();
    ipc_window();
    open_window(path.as_deref());
    let _ = slint::run_event_loop_until_quit();
    0
}

fn ipc_window() {
    unsafe {
        let inst = GetModuleHandleW(None).unwrap_or_default();
        let wc = WNDCLASSW { lpfnWndProc: Some(ipc_proc), hInstance: inst.into(), lpszClassName: w!("ReimaginedOS.FilesIPC"), ..Default::default() };
        RegisterClassW(&wc);
        let _ = CreateWindowExW(WS_EX_TOOLWINDOW, w!("ReimaginedOS.FilesIPC"), PCWSTR::null(), WS_POPUP, 0, 0, 0, 0, None, None, Some(inst.into()), None);
    }
}

unsafe extern "system" fn ipc_proc(h: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if msg == WM_COPYDATA && lp.0 != 0 {
        let cds = &*(lp.0 as *const COPYDATASTRUCT);
        if cds.dwData == 1 {
            let w = std::slice::from_raw_parts(cds.lpData as *const u16, cds.cbData as usize / 2);
            let p = util::from_wide(w);
            slint::Timer::single_shot(std::time::Duration::ZERO, move || open_window(if p.is_empty() { None } else { Some(&p) }));
            return LRESULT(1);
        }
    }
    DefWindowProcW(h, msg, wp, lp)
}

fn home_dir() -> String {
    util::profile_dir()
}

fn resolve(input: &str) -> Option<Loc> {
    let s = input.trim().trim_matches('"');
    if s.is_empty() {
        return None;
    }
    let lower = s.to_lowercase();
    if lower == "this pc" || lower == "computer" {
        return resolve(THIS_PC);
    }
    if lower == "recycle bin" {
        return resolve(RECYCLE_BIN);
    }
    let s = if s == "~" { home_dir() } else if let Some(r) = s.strip_prefix("~\\") { format!(r"{}\{r}", home_dir()) } else { util::expand_env(s) };
    let s = if s.len() == 2 && s.ends_with(':') { format!("{s}\\") } else { s };
    if Path::new(&s).is_dir() {
        return Some(Loc::Fs(s));
    }
    unsafe {
        let item: IShellItem = SHCreateItemFromParsingName(&HSTRING::from(s.as_str()), None::<&IBindCtx>).ok()?;
        if let Ok(p) = item.GetDisplayName(SIGDN_FILESYSPATH) {
            let fs = p.to_string().unwrap_or_default();
            CoTaskMemFree(Some(p.0 as *const _));
            if !fs.is_empty() && Path::new(&fs).is_dir() {
                return Some(Loc::Fs(fs));
            }
        }
        let parsing = item.GetDisplayName(SIGDN_DESKTOPABSOLUTEPARSING).ok().map(|p| {
            let r = p.to_string().unwrap_or_default();
            CoTaskMemFree(Some(p.0 as *const _));
            r
        })?;
        let name = item.GetDisplayName(SIGDN_NORMALDISPLAY).ok().map(|p| {
            let r = p.to_string().unwrap_or_default();
            CoTaskMemFree(Some(p.0 as *const _));
            r
        })?;
        let attrs = item.GetAttributes(SFGAO_FOLDER).unwrap_or_default();
        (attrs.0 & SFGAO_FOLDER.0 != 0).then_some(Loc::Shell(parsing, name))
    }
}

fn type_name(ext: &str, dir: bool) -> String {
    if dir {
        return "File folder".into();
    }
    let key = ext.to_lowercase();
    if let Some(n) = TYPE_NAMES.with(|t| t.borrow().get(&key).cloned()) {
        return n;
    }
    let mut fi = SHFILEINFOW::default();
    let name = format!("x.{key}");
    let r = unsafe {
        SHGetFileInfoW(&HSTRING::from(name), FILE_FLAGS_AND_ATTRIBUTES(0x80), Some(&mut fi), std::mem::size_of::<SHFILEINFOW>() as u32, SHGFI_TYPENAME | SHGFI_USEFILEATTRIBUTES)
    };
    let n = if r != 0 { util::from_wide(&fi.szTypeName) } else { String::new() };
    let n = if n.is_empty() { if key.is_empty() { "File".into() } else { format!("{} File", key.to_uppercase()) } } else { n };
    TYPE_NAMES.with(|t| t.borrow_mut().insert(key, n.clone()));
    n
}

fn list_fs(dir: &str, show_hidden: bool) -> Result<Vec<Entry>, String> {
    use std::os::windows::fs::MetadataExt;
    let rd = std::fs::read_dir(dir).map_err(|e| match e.kind() {
        std::io::ErrorKind::PermissionDenied => "You don't have permission to open this folder.".to_string(),
        std::io::ErrorKind::NotFound => "This folder doesn't exist any more.".to_string(),
        _ => e.to_string(),
    })?;
    let mut out = Vec::new();
    for e in rd.flatten() {
        let Ok(md) = e.metadata() else { continue };
        let attr = md.file_attributes();
        if !show_hidden && attr & (0x2 | 0x4) != 0 {
            continue;
        }
        let name = e.file_name().to_string_lossy().into_owned();
        let dir = attr & 0x10 != 0;
        let ext = if dir { String::new() } else { Path::new(&name).extension().map(|x| x.to_string_lossy().to_lowercase()).unwrap_or_default() };
        out.push(Entry {
            lower: name.to_lowercase(),
            name,
            path: e.path().to_string_lossy().into_owned(),
            dir,
            size: (!dir).then(|| md.file_size()),
            modified: md.last_write_time(),
            kind: String::new(),
            ext,
            note: String::new(),
        });
    }
    Ok(out)
}

fn list_shell(parsing: &str) -> Result<Vec<Entry>, String> {
    unsafe {
        let folder: IShellItem = SHCreateItemFromParsingName(&HSTRING::from(parsing), None::<&IBindCtx>).map_err(|e| e.message())?;
        let en: IEnumShellItems = folder.BindToHandler(None, &BHID_EnumItems).map_err(|e| e.message())?;
        let mut out = Vec::new();
        loop {
            let mut items: [Option<IShellItem>; 1] = [None];
            let mut n = 0u32;
            if en.Next(&mut items, Some(&mut n)).is_err() || n == 0 {
                break;
            }
            let Some(it) = items[0].take() else { break };
            let get = |k| {
                it.GetDisplayName(k).ok().map(|p| {
                    let r = p.to_string().unwrap_or_default();
                    CoTaskMemFree(Some(p.0 as *const _));
                    r
                })
            };
            let (Some(name), Some(path)) = (get(SIGDN_NORMALDISPLAY), get(SIGDN_DESKTOPABSOLUTEPARSING)) else { continue };
            let attrs = it.GetAttributes(SFGAO_FOLDER | SFGAO_FILESYSTEM).unwrap_or_default();
            let dir = attrs.0 & SFGAO_FOLDER.0 != 0;
            let is_drive = path.len() == 3 && path.ends_with(":\\");
            let mut note = String::new();
            let mut kind = if is_drive { "Drive".to_string() } else if dir { "Folder".to_string() } else { "Item".to_string() };
            if is_drive {
                let (mut free, mut total) = (0u64, 0u64);
                if GetDiskFreeSpaceExW(&HSTRING::from(path.as_str()), None, Some(&mut total), Some(&mut free)).is_ok() && total > 0 {
                    note = format!("{} free of {}", human_size(free), human_size(total));
                } else {
                    kind = "Removable drive".into();
                }
            }
            let (mut size, mut modified, mut ext) = (None, 0, String::new());
            if attrs.0 & SFGAO_FILESYSTEM.0 != 0 && !dir {
                if let Ok(md) = std::fs::metadata(&path) {
                    use std::os::windows::fs::MetadataExt;
                    size = Some(md.file_size());
                    modified = md.last_write_time();
                }
                ext = Path::new(&name).extension().map(|x| x.to_string_lossy().to_lowercase()).unwrap_or_default();
                kind = String::new();
            }
            out.push(Entry { lower: name.to_lowercase(), name, path, dir, size, modified, kind, ext, note });
        }
        Ok(out)
    }
}

fn human_size(b: u64) -> String {
    const U: [&str; 5] = ["bytes", "KB", "MB", "GB", "TB"];
    if b < 1024 {
        return format!("{b} bytes");
    }
    let mut v = b as f64;
    let mut i = 0;
    while v >= 1024.0 && i < U.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    if v >= 100.0 {
        format!("{v:.0} {}", U[i])
    } else if v >= 10.0 {
        format!("{v:.1} {}", U[i])
    } else {
        format!("{v:.2} {}", U[i])
    }
}

fn fmt_date(ft: u64) -> String {
    use windows::Win32::Foundation::{FILETIME, SYSTEMTIME};
    use windows::Win32::System::Time::{FileTimeToSystemTime, SystemTimeToTzSpecificLocalTime};
    if ft == 0 {
        return String::new();
    }
    unsafe {
        let f = FILETIME { dwLowDateTime: ft as u32, dwHighDateTime: (ft >> 32) as u32 };
        let (mut utc, mut loc) = (SYSTEMTIME::default(), SYSTEMTIME::default());
        if FileTimeToSystemTime(&f, &mut utc).is_err() || SystemTimeToTzSpecificLocalTime(None, &utc, &mut loc).is_err() {
            return String::new();
        }
        let mut d = [0u16; 64];
        let mut t = [0u16; 64];
        use windows::Win32::Globalization::{GetDateFormatEx, GetTimeFormatEx, DATE_SHORTDATE, TIME_NOSECONDS};
        GetDateFormatEx(PCWSTR::null(), DATE_SHORTDATE, Some(&loc), PCWSTR::null(), Some(&mut d), PCWSTR::null());
        GetTimeFormatEx(PCWSTR::null(), TIME_NOSECONDS, Some(&loc), PCWSTR::null(), Some(&mut t));
        format!("{} {}", util::from_wide(&d), util::from_wide(&t))
    }
}

const OWN_ICON_EXT: &[&str] = &["exe", "lnk", "ico", "url", "msc", "cpl", "scr", "appref-ms", "cur", "ani"];
const THUMB_EXT: &[&str] = &["jpg", "jpeg", "png", "gif", "bmp", "webp", "tif", "tiff", "heic", "mp4", "mkv", "mov", "avi", "wmv", "pdf"];

fn type_icons(entries: &[Entry], virtual_loc: bool) -> (HashMap<String, Buffer>, Option<Buffer>) {
    let mut by_ext: HashMap<String, Buffer> = HashMap::new();
    let mut folder = None;
    if virtual_loc {
        return (by_ext, folder);
    }
    for e in entries {
        if e.dir {
            if folder.is_none() {
                folder = icons::shell_item_image(&e.path, 48, false);
            }
            continue;
        }
        if OWN_ICON_EXT.contains(&e.ext.as_str()) || by_ext.contains_key(&e.ext) {
            continue;
        }
        if let Some(b) = icons::shell_item_image(&e.path, 48, false) {
            by_ext.insert(e.ext.clone(), b);
        }
    }
    (by_ext, folder)
}

fn needs_own_icon(e: &Entry, virtual_loc: bool, thumbs: bool) -> bool {
    use std::os::windows::fs::MetadataExt;
    if virtual_loc {
        return true;
    }
    if e.dir {
        return std::fs::metadata(&e.path).map(|m| m.file_attributes() & 0x5 != 0).unwrap_or(false);
    }
    OWN_ICON_EXT.contains(&e.ext.as_str()) || (thumbs && THUMB_EXT.contains(&e.ext.as_str()))
}

fn open_window(path: Option<&str>) {
    let ui = match FilesWindow::new() {
        Ok(u) => u,
        Err(e) => {
            log(&format!("files: {e}"));
            return;
        }
    };
    let id = NEXT.with(|n| {
        let v = n.get();
        n.set(v + 1);
        v
    });
    let rows = Rc::new(VecModel::default());
    let grid = Rc::new(VecModel::default());
    let nav_model = Rc::new(VecModel::default());
    ui.set_rows(ModelRc::from(rows.clone()));
    ui.set_grid(ModelRc::from(grid.clone()));
    ui.set_nav(ModelRc::from(nav_model.clone()));
    let settings = ros_common::Settings::load("Files");
    let view = settings.get_or("view", 0);
    ui.set_view(view);
    let show_hidden = settings.get_or("hidden", false);

    ui.on_back(move || go_history(id, true));
    ui.on_forward(move || go_history(id, false));
    ui.on_up(move || go_up(id));
    ui.on_refresh(move || reload(id));
    ui.on_navigate(move |t| {
        let t = t.to_string();
        match resolve(&t) {
            Some(l) => navigate(id, l, true),
            None => {
                let p = util::expand_env(t.trim().trim_matches('"'));
                if Path::new(&p).is_file() {
                    util::launch(&p, None, false);
                } else {
                    util::message_box("Files", &format!("Windows can't find \"{t}\". Check the spelling and try again."));
                }
                with(id, |w| w.ui.set_address(w.loc.parsing().into()));
            }
        }
    });
    ui.on_crumb_clicked(move |i| crumb(id, i as usize));
    ui.on_nav_clicked(move |i| {
        if let Some(Some(p)) = with(id, |w| w.nav.get(i as usize).cloned().flatten()) {
            if let Some(l) = resolve(&p) {
                navigate(id, l, true);
            }
        }
    });
    ui.on_nav_right_clicked(move |i| {
        if let Some(Some(p)) = with(id, |w| w.nav.get(i as usize).cloned().flatten()) {
            let _ = shellmenu::show(&[p], &[], &[]);
        }
    });
    ui.on_row_clicked(move |i| click(id, i as usize));
    ui.on_row_opened(move |i| {
        if let Some(e) = with(id, |w| w.view.get(i as usize).map(|&k| w.entries[k].clone())).flatten() {
            open_entry(id, &e, false);
        }
    });
    ui.on_row_right_clicked(move |i| item_menu(id, i as usize));
    ui.on_background_clicked(move || select_only(id, &[]));
    ui.on_background_right_clicked(move || background_menu(id));
    ui.on_header_clicked(move |c| {
        with(id, |w| {
            if w.sort_col == c {
                w.sort_desc = !w.sort_desc;
            } else {
                w.sort_col = c;
                w.sort_desc = c == 1 || c == 3;
            }
            w.ui.set_sort_col(w.sort_col);
            w.ui.set_sort_desc(w.sort_desc);
            apply_view(w);
        });
    });
    ui.on_key(move |k, ctrl, shift, alt| key(id, k.as_str(), ctrl, shift, alt));
    ui.on_filter_changed(move |_| {
        with(id, apply_view);
    });
    ui.on_view_changed(move |v| {
        let mut s = ros_common::Settings::load("Files");
        s.set("view", v);
        s.save();
        with(id, |w| {
            fill_models(w);
        });
        load_own_icons(id);
    });
    ui.on_cols_changed(move |_| {
        with(id, |w| {
            if w.ui.get_view() == 1 {
                fill_grid(w);
            }
        });
    });
    ui.on_rename_done(move |i, t| finish_rename(id, i as usize, t.as_str()));
    ui.on_rename_cancelled(move || {
        with(id, |w| w.ui.set_renaming(-1));
    });
    ui.on_more_clicked(move || more_menu(id));
    ui.on_new_folder(move || new_item(id, false));
    ui.window().on_close_requested(move || {
        close_window(id);
        slint::CloseRequestResponse::HideWindow
    });

    ros_common::fit_to_screen(ui.window(), 1100.0, 700.0);
    let start = path.and_then(resolve).unwrap_or_else(|| Loc::Fs(home_dir()));
    WINS.with(|v| {
        v.borrow_mut().push(Win {
            id,
            ui,
            rows,
            grid,
            nav_model,
            nav: Vec::new(),
            loc: start.clone(),
            back: Vec::new(),
            forward: Vec::new(),
            entries: Vec::new(),
            view: Vec::new(),
            sel: Vec::new(),
            anchor: 0,
            focus: 0,
            icons: Vec::new(),
            generation: 0,
            sort_col: 0,
            sort_desc: false,
            show_hidden,
            cut: Vec::new(),
            pending_select: None,
            pending_rename: false,
        })
    });
    with(id, |w| {
        let _ = w.ui.show();
        ros_common::style_window(w.ui.window());
        if let Some(h) = ros_common::hwnd_of(w.ui.window()) {
            util::force_foreground(h);
        }
        w.ui.invoke_focus_list();
    });
    fill_nav(id);
    navigate(id, start, false);
}

fn close_window(id: u32) {
    let left = WINS.with(|v| {
        let mut v = v.borrow_mut();
        v.retain(|w| w.id != id);
        v.len()
    });
    if left == 0 {
        let _ = slint::quit_event_loop();
    }
}

fn hwnd(id: u32) -> HWND {
    with(id, |w| ros_common::hwnd_of(w.ui.window())).flatten().unwrap_or_else(shellmenu::owner)
}

fn fill_nav(id: u32) {
    use windows::Win32::UI::Shell::{FOLDERID_Desktop, FOLDERID_Documents, FOLDERID_Downloads, FOLDERID_Music, FOLDERID_Pictures, FOLDERID_Videos};
    let mut items: Vec<(NavItem, Option<String>)> = Vec::new();
    let mk = |label: &str, kind: i32, detail: String| NavItem { label: label.into(), kind, header: false, active: false, detail: detail.into() };
    items.push((mk("Home", 0, String::new()), Some(home_dir())));
    for (label, kind, fid) in [
        ("Desktop", 1, &FOLDERID_Desktop),
        ("Documents", 2, &FOLDERID_Documents),
        ("Downloads", 3, &FOLDERID_Downloads),
        ("Pictures", 4, &FOLDERID_Pictures),
        ("Music", 5, &FOLDERID_Music),
        ("Videos", 6, &FOLDERID_Videos),
    ] {
        if let Some(p) = util::known_folder(fid) {
            items.push((mk(label, kind, String::new()), Some(p)));
        }
    }
    items.push((NavItem { label: "This PC".into(), kind: 7, header: true, active: false, detail: "".into() }, None));
    items.push((mk("This PC", 7, String::new()), Some(THIS_PC.into())));
    let mask = unsafe { windows::Win32::Storage::FileSystem::GetLogicalDrives() };
    for i in 0..26u32 {
        if mask & (1 << i) == 0 {
            continue;
        }
        let root = format!("{}:\\", (b'A' + i as u8) as char);
        let t = unsafe { windows::Win32::Storage::FileSystem::GetDriveTypeW(&HSTRING::from(root.as_str())) };
        let kind = if t == 2 { 9 } else { 8 };
        let label = util::display_name(&root).unwrap_or_else(|| root.clone());
        let (mut free, mut total) = (0u64, 0u64);
        let detail = unsafe {
            if GetDiskFreeSpaceExW(&HSTRING::from(root.as_str()), None, Some(&mut total), Some(&mut free)).is_ok() && total > 0 {
                format!("{}% free", free * 100 / total)
            } else {
                String::new()
            }
        };
        items.push((mk(&label, kind, detail), Some(root)));
    }
    items.push((mk("Network", 12, String::new()), Some(NETWORK.into())));
    items.push((mk("Recycle Bin", 10, String::new()), Some(RECYCLE_BIN.into())));
    with(id, |w| {
        w.nav = items.iter().map(|(_, p)| p.clone()).collect();
        w.nav_model.set_vec(items.into_iter().map(|(n, _)| n).collect::<Vec<_>>());
        mark_nav(w);
    });
}

fn mark_nav(w: &mut Win) {
    let cur = w.loc.key();
    for i in 0..w.nav_model.row_count() {
        if let Some(mut r) = w.nav_model.row_data(i) {
            let a = w.nav.get(i).cloned().flatten().is_some_and(|p| p.to_lowercase().trim_end_matches('\\') == cur.trim_end_matches('\\'));
            if r.active != a {
                r.active = a;
                w.nav_model.set_row_data(i, r);
            }
        }
    }
}

fn navigate(id: u32, loc: Loc, record: bool) {
    with(id, |w| {
        if record && w.loc != loc {
            let old = std::mem::replace(&mut w.loc, loc.clone());
            w.back.push(old);
            w.forward.clear();
        } else {
            w.loc = loc.clone();
        }
        w.ui.set_filter("".into());
        w.ui.set_renaming(-1);
        w.ui.set_list_y(0.0);
        w.pending_select = None;
    });
    reload(id);
}

fn go_history(id: u32, back: bool) {
    let target = with(id, |w| {
        let t = if back { w.back.pop() } else { w.forward.pop() }?;
        let cur = std::mem::replace(&mut w.loc, t.clone());
        if back {
            w.forward.push(cur.clone());
        } else {
            w.back.push(cur.clone());
        }
        w.pending_select = Some(cur.parsing().to_string());
        Some(t)
    })
    .flatten();
    if target.is_some() {
        with(id, |w| w.ui.set_filter("".into()));
        reload(id);
    }
}

fn parent_of(loc: &Loc) -> Option<Loc> {
    match loc {
        Loc::Fs(p) => match Path::new(p).parent() {
            Some(d) => Some(Loc::Fs(d.to_string_lossy().into_owned())),
            None => resolve(THIS_PC),
        },
        Loc::Shell(p, _) if p.eq_ignore_ascii_case(THIS_PC) => None,
        Loc::Shell(..) => resolve(THIS_PC),
    }
}

fn go_up(id: u32) {
    let Some(cur) = with(id, |w| w.loc.clone()) else { return };
    if let Some(p) = parent_of(&cur) {
        navigate(id, p, true);
        with(id, |w| w.pending_select = Some(cur.parsing().to_string()));
    }
}

fn crumbs(loc: &Loc) -> Vec<(String, Loc)> {
    let mut out = Vec::new();
    match loc {
        Loc::Fs(p) => {
            let mut cur = Some(Path::new(p).to_path_buf());
            while let Some(c) = cur {
                let s = c.to_string_lossy().into_owned();
                let label = c.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| util::display_name(&s).unwrap_or_else(|| s.clone()));
                out.push((label, Loc::Fs(s)));
                cur = c.parent().map(|p| p.to_path_buf());
            }
            if let Some(pc) = resolve(THIS_PC) {
                out.push((pc.title(), pc));
            }
            out.reverse();
        }
        Loc::Shell(_, name) => {
            if !loc.parsing().eq_ignore_ascii_case(THIS_PC) {
                if let Some(pc) = resolve(THIS_PC) {
                    if loc.parsing().to_lowercase().starts_with(&THIS_PC.to_lowercase()) {
                        out.push((pc.title(), pc));
                    }
                }
            }
            out.push((name.clone(), loc.clone()));
        }
    }
    out
}

fn crumb(id: u32, i: usize) {
    let Some(loc) = with(id, |w| crumbs(&w.loc).get(i).map(|(_, l)| l.clone())).flatten() else { return };
    let same = with(id, |w| w.loc == loc).unwrap_or(true);
    if !same {
        navigate(id, loc, true);
    }
}

fn reload(id: u32) {
    let Some((loc, show_hidden, generation, keep)) = with(id, |w| {
        w.generation += 1;
        let keep: Vec<String> = w.sel.iter().enumerate().filter(|(_, s)| **s).map(|(i, _)| w.entries[i].path.clone()).collect();
        w.ui.set_loading(true);
        w.ui.set_can_back(!w.back.is_empty());
        w.ui.set_can_forward(!w.forward.is_empty());
        w.ui.set_can_up(parent_of(&w.loc).is_some());
        w.ui.set_address(match &w.loc {
            Loc::Fs(p) => p.clone().into(),
            Loc::Shell(_, n) => n.clone().into(),
        });
        w.ui.set_window_title(format!("{} - Files", w.loc.title()).into());
        let cr: Vec<Crumb> = crumbs(&w.loc).into_iter().enumerate().map(|(i, (l, _))| Crumb { label: l.into(), index: i as i32 }).collect();
        w.ui.set_crumbs(ModelRc::from(Rc::new(VecModel::from(cr))));
        mark_nav(w);
        (w.loc.clone(), w.show_hidden, w.generation, keep)
    }) else {
        return;
    };
    std::thread::spawn(move || {
        util::init_com();
        let virtual_loc = matches!(loc, Loc::Shell(..));
        let res = match &loc {
            Loc::Fs(p) => list_fs(p, show_hidden),
            Loc::Shell(p, _) => list_shell(p),
        };
        let (by_ext, folder) = match &res {
            Ok(e) => type_icons(e, virtual_loc),
            Err(_) => (HashMap::new(), None),
        };
        let _ = slint::invoke_from_event_loop(move || {
            with(id, |w| {
                if w.generation != generation {
                    return;
                }
                w.ui.set_loading(false);
                match res {
                    Ok(mut entries) => {
                        for e in entries.iter_mut() {
                            if e.kind.is_empty() {
                                e.kind = type_name(&e.ext, e.dir);
                            }
                        }
                        w.icons = entries.iter().map(|e| if e.dir { folder.clone() } else { by_ext.get(&e.ext).cloned() }).collect();
                        let sel_paths = match w.pending_select.take() {
                            Some(p) => vec![p],
                            None => keep,
                        };
                        w.sel = entries.iter().map(|e| sel_paths.iter().any(|p| p.eq_ignore_ascii_case(&e.path))).collect();
                        w.entries = entries;
                        w.ui.set_empty_text(if virtual_loc { "Nothing here." } else { "This folder is empty." }.into());
                        apply_view(w);
                        if let Some(pos) = w.view.iter().position(|&k| w.sel[k]) {
                            w.focus = pos;
                            w.anchor = pos;
                            scroll_into_view(w, pos);
                            if w.pending_rename {
                                w.pending_rename = false;
                                let name = w.entries[w.view[pos]].name.clone();
                                w.ui.invoke_start_rename(pos as i32, name.into());
                            }
                        }
                    }
                    Err(msg) => {
                        w.entries.clear();
                        w.icons.clear();
                        w.sel.clear();
                        w.ui.set_empty_text(msg.into());
                        apply_view(w);
                    }
                }
            });
            load_own_icons(id);
        });
    });
}

fn load_own_icons(id: u32) {
    let Some((entries, generation, virtual_loc, thumbs)) =
        with(id, |w| (w.entries.clone(), w.generation, matches!(w.loc, Loc::Shell(..)), w.ui.get_view() == 1))
    else {
        return;
    };
    let todo: Vec<(usize, String, bool)> = entries
        .iter()
        .enumerate()
        .filter(|(_, e)| needs_own_icon(e, virtual_loc, thumbs))
        .take(2000)
        .map(|(i, e)| (i, e.path.clone(), thumbs && THUMB_EXT.contains(&e.ext.as_str())))
        .collect();
    if todo.is_empty() {
        return;
    }
    std::thread::spawn(move || {
        util::init_com();
        for chunk in todo.chunks(48) {
            let got: Vec<(usize, Buffer)> = chunk.iter().filter_map(|(i, p, t)| icons::shell_item_image(p, if *t { 96 } else { 48 }, *t).map(|b| (*i, b))).collect();
            let alive = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(true));
            let a2 = alive.clone();
            let _ = slint::invoke_from_event_loop(move || {
                let ok = with(id, |w| {
                    if w.generation != generation {
                        return false;
                    }
                    for (i, b) in got {
                        if let Some(slot) = w.icons.get_mut(i) {
                            *slot = Some(b);
                        }
                    }
                    refresh_icons(w);
                    true
                })
                .unwrap_or(false);
                if !ok {
                    a2.store(false, std::sync::atomic::Ordering::SeqCst);
                }
            });
            std::thread::sleep(std::time::Duration::from_millis(5));
            if !alive.load(std::sync::atomic::Ordering::SeqCst) {
                break;
            }
        }
    });
}

fn apply_view(w: &mut Win) {
    let f = w.ui.get_filter().to_lowercase();
    let mut v: Vec<usize> = (0..w.entries.len()).filter(|&i| f.is_empty() || w.entries[i].lower.contains(&f)).collect();
    let e = &w.entries;
    let virtual_loc = matches!(w.loc, Loc::Shell(..));
    let (col, desc) = (w.sort_col, w.sort_desc);
    v.sort_by(|&a, &b| {
        let (x, y) = (&e[a], &e[b]);
        if !virtual_loc && x.dir != y.dir {
            return y.dir.cmp(&x.dir);
        }
        let o = match col {
            1 => x.modified.cmp(&y.modified),
            2 => x.kind.to_lowercase().cmp(&y.kind.to_lowercase()),
            3 => x.size.unwrap_or(0).cmp(&y.size.unwrap_or(0)),
            _ => std::cmp::Ordering::Equal,
        };
        let o = if desc { o.reverse() } else { o };
        let name = util::natural_cmp(&x.name, &y.name);
        if col == 0 {
            if desc {
                name.reverse()
            } else {
                name
            }
        } else {
            o.then(name)
        }
    });
    w.view = v;
    w.focus = w.focus.min(w.view.len().saturating_sub(1));
    fill_models(w);
}

fn row_for(w: &Win, k: usize) -> FileRow {
    let e = &w.entries[k];
    let icon = w.icons.get(k).cloned().flatten();
    FileRow {
        name: e.name.clone().into(),
        has_icon: icon.is_some(),
        icon: icon.map(slint::Image::from_rgba8).unwrap_or_default(),
        date: fmt_date(e.modified).into(),
        kind: e.kind.clone().into(),
        size: if !e.note.is_empty() {
            e.note.clone().into()
        } else {
            e.size.map(|s| if s < 1024 { format!("{s} bytes") } else { format!("{} KB", s.div_ceil(1024)) }).unwrap_or_default().into()
        },
        selected: w.sel.get(k).copied().unwrap_or(false),
        cut: w.cut.iter().any(|c| c.eq_ignore_ascii_case(&e.path)),
    }
}

fn fill_models(w: &mut Win) {
    if w.ui.get_view() == 0 {
        let rows: Vec<FileRow> = w.view.iter().map(|&k| row_for(w, k)).collect();
        w.rows.set_vec(rows);
        w.grid.set_vec(Vec::<GridRow>::new());
    } else {
        let rows: Vec<FileRow> = w.view.iter().map(|&k| row_for(w, k)).collect();
        w.rows.set_vec(rows);
        fill_grid(w);
    }
    update_status(w);
}

fn fill_grid(w: &mut Win) {
    let cols = w.ui.get_cols().max(1) as usize;
    let mut out = Vec::new();
    for (r, chunk) in w.view.chunks(cols).enumerate() {
        let cells: Vec<GridCell> = chunk
            .iter()
            .enumerate()
            .map(|(c, &k)| {
                let row = row_for(w, k);
                GridCell { index: (r * cols + c) as i32, name: row.name, icon: row.icon, has_icon: row.has_icon, selected: row.selected, cut: row.cut }
            })
            .collect();
        out.push(GridRow { cells: ModelRc::from(Rc::new(VecModel::from(cells))) });
    }
    w.grid.set_vec(out);
}

fn refresh_icons(w: &mut Win) {
    if w.ui.get_view() == 0 {
        for (pos, &k) in w.view.iter().enumerate() {
            if let Some(mut r) = w.rows.row_data(pos) {
                let icon = w.icons.get(k).cloned().flatten();
                if icon.is_some() {
                    r.icon = icon.map(slint::Image::from_rgba8).unwrap_or_default();
                    r.has_icon = true;
                    w.rows.set_row_data(pos, r);
                }
            }
        }
    } else {
        fill_grid(w);
    }
}

fn update_selection_models(w: &mut Win) {
    for (pos, &k) in w.view.iter().enumerate() {
        let s = w.sel.get(k).copied().unwrap_or(false);
        if let Some(mut r) = w.rows.row_data(pos) {
            if r.selected != s {
                r.selected = s;
                w.rows.set_row_data(pos, r);
            }
        }
    }
    if w.ui.get_view() == 1 {
        let cols = w.ui.get_cols().max(1) as usize;
        for ri in 0..w.grid.row_count() {
            let Some(row) = w.grid.row_data(ri) else { continue };
            for ci in 0..row.cells.row_count() {
                if let Some(mut c) = row.cells.row_data(ci) {
                    let pos = ri * cols + ci;
                    let s = w.view.get(pos).map(|&k| w.sel[k]).unwrap_or(false);
                    if c.selected != s {
                        c.selected = s;
                        row.cells.set_row_data(ci, c);
                    }
                }
            }
        }
    }
    update_status(w);
}

fn update_status(w: &mut Win) {
    let n = w.view.len();
    let sel: Vec<usize> = w.view.iter().copied().filter(|&k| w.sel.get(k).copied().unwrap_or(false)).collect();
    let mut s = format!("{n} item{}", if n == 1 { "" } else { "s" });
    if !sel.is_empty() {
        s += &format!("   ·   {} selected", sel.len());
        let files: Vec<u64> = sel.iter().filter_map(|&k| w.entries[k].size).collect();
        if !files.is_empty() && files.len() == sel.len() {
            s += &format!("   ·   {}", human_size(files.iter().sum()));
        }
    }
    w.ui.set_status(s.into());
}

fn scroll_into_view(w: &mut Win, pos: usize) {
    let (row_h, top) = if w.ui.get_view() == 0 { (36.0, pos as f32 * 36.0) } else { (116.0, (pos / w.ui.get_cols().max(1) as usize) as f32 * 116.0) };
    let h = w.ui.get_list_h();
    let y = -w.ui.get_list_y();
    if top < y {
        w.ui.set_list_y(-top);
    } else if top + row_h > y + h {
        w.ui.set_list_y(-(top + row_h - h));
    }
}

fn select_only(id: u32, positions: &[usize]) {
    with(id, |w| {
        for s in w.sel.iter_mut() {
            *s = false;
        }
        for &p in positions {
            if let Some(&k) = w.view.get(p) {
                w.sel[k] = true;
            }
        }
        update_selection_models(w);
    });
}

fn click(id: u32, pos: usize) {
    let (ctrl, shift) = (util::ctrl_down(), util::shift_down());
    with(id, |w| {
        let Some(&k) = w.view.get(pos) else { return };
        if shift {
            let (a, b) = (w.anchor.min(pos), w.anchor.max(pos));
            if !ctrl {
                for s in w.sel.iter_mut() {
                    *s = false;
                }
            }
            for p in a..=b {
                if let Some(&kk) = w.view.get(p) {
                    w.sel[kk] = true;
                }
            }
        } else if ctrl {
            w.sel[k] = !w.sel[k];
            w.anchor = pos;
        } else {
            for s in w.sel.iter_mut() {
                *s = false;
            }
            w.sel[k] = true;
            w.anchor = pos;
        }
        w.focus = pos;
        update_selection_models(w);
    });
}

fn selected(id: u32) -> Vec<Entry> {
    with(id, |w| w.view.iter().filter(|&&k| w.sel[k]).map(|&k| w.entries[k].clone()).collect()).unwrap_or_default()
}

fn current_dir(id: u32) -> Option<String> {
    with(id, |w| match &w.loc {
        Loc::Fs(p) => Some(p.clone()),
        _ => None,
    })
    .flatten()
}

fn open_entry(id: u32, e: &Entry, new_window: bool) {
    if e.dir {
        if new_window {
            open_window(Some(&e.path));
        } else if let Some(l) = resolve(&e.path) {
            navigate(id, l, true);
        }
        return;
    }
    if e.ext == "lnk" && !new_window {
        if let Some(t) = link_target(&e.path) {
            if Path::new(&t).is_dir() {
                navigate(id, Loc::Fs(t), true);
                return;
            }
        }
    }
    util::launch(&e.path, None, false);
}

fn link_target(lnk: &str) -> Option<String> {
    use windows::Win32::System::Com::{CoCreateInstance, IPersistFile, CLSCTX_INPROC_SERVER, STGM_READ};
    use windows::Win32::UI::Shell::{IShellLinkW, ShellLink};
    unsafe {
        let l: IShellLinkW = CoCreateInstance(&ShellLink, None, CLSCTX_INPROC_SERVER).ok()?;
        l.cast::<IPersistFile>().ok()?.Load(&HSTRING::from(lnk), STGM_READ).ok()?;
        let mut b = [0u16; 520];
        l.GetPath(&mut b, std::ptr::null_mut(), 0).ok()?;
        let s = util::from_wide(&b);
        (!s.is_empty()).then(|| util::expand_env(&s))
    }
}

const M_NEW_WINDOW: u32 = 1;
const M_COPY_PATH: u32 = 2;
const M_TERMINAL: u32 = 3;

fn item_menu(id: u32, pos: usize) {
    let in_sel = with(id, |w| w.view.get(pos).is_some_and(|&k| w.sel[k])).unwrap_or(false);
    if !in_sel {
        select_only(id, &[pos]);
        with(id, |w| {
            w.anchor = pos;
            w.focus = pos;
        });
    }
    let items = selected(id);
    if items.is_empty() {
        return;
    }
    let virtual_loc = with(id, |w| matches!(w.loc, Loc::Shell(..))).unwrap_or(false);
    let paths: Vec<String> = items.iter().map(|e| e.path.clone()).collect();
    let mut extra = Vec::new();
    if items.len() == 1 && items[0].dir {
        extra.push(shellmenu::Extra { id: M_NEW_WINDOW, text: "Open in new window".into() });
        if !virtual_loc || Path::new(&items[0].path).is_dir() {
            extra.push(shellmenu::Extra { id: M_TERMINAL, text: "Open in Terminal".into() });
        }
    }
    extra.push(shellmenu::Extra { id: M_COPY_PATH, text: "Copy as path".into() });
    let own: &[&str] = if virtual_loc { &["open", "explore"] } else { &["rename", "delete", "cut", "copy", "open", "explore"] };
    let owner = hwnd(id);
    match shellmenu::show(&paths, &extra, own) {
        Chosen::Extra(M_NEW_WINDOW) => open_window(Some(&items[0].path)),
        Chosen::Extra(M_TERMINAL) => util::terminal(&items[0].path, false),
        Chosen::Extra(M_COPY_PATH) => fileops::set_text(&paths.iter().map(|p| format!("\"{p}\"")).collect::<Vec<_>>().join("\r\n"), owner),
        Chosen::Shell(v) => {
            match v.to_lowercase().as_str() {
                "rename" => begin_rename(id),
                "delete" => fileops::delete(&paths, util::shift_down(), owner),
                "cut" => cut_copy(id, true),
                "copy" => cut_copy(id, false),
                "open" | "explore" => {
                    for e in &items {
                        open_entry(id, e, items.len() > 1);
                    }
                }
                _ => {}
            }
            schedule_reload(id);
        }
        _ => {}
    }
}

fn schedule_reload(id: u32) {
    for ms in [400u64, 1500] {
        slint::Timer::single_shot(std::time::Duration::from_millis(ms), move || reload(id));
    }
}

const B_REFRESH: u32 = 1;
const B_PASTE: u32 = 2;
const B_NEW_FOLDER: u32 = 3;
const B_NEW_TEXT: u32 = 4;
const B_TERMINAL: u32 = 5;
const B_PROPERTIES: u32 = 6;
const B_SORT: u32 = 10;
const B_VIEW_DETAILS: u32 = 20;
const B_VIEW_ICONS: u32 = 21;
const B_HIDDEN: u32 = 22;
const B_SELECT_ALL: u32 = 23;
const B_NEW_WINDOW: u32 = 24;
const B_EMPTY_BIN: u32 = 25;

fn view_items(id: u32) -> Vec<Item> {
    let (view, col, hidden) = with(id, |w| (w.ui.get_view(), w.sort_col, w.show_hidden)).unwrap_or((0, 0, false));
    vec![
        Item::Sub("View".into(), vec![Item::Check(B_VIEW_DETAILS, "Details".into(), view == 0), Item::Check(B_VIEW_ICONS, "Icons".into(), view == 1)]),
        Item::Sub(
            "Sort by".into(),
            vec![
                Item::Check(B_SORT, "Name".into(), col == 0),
                Item::Check(B_SORT + 1, "Date modified".into(), col == 1),
                Item::Check(B_SORT + 2, "Type".into(), col == 2),
                Item::Check(B_SORT + 3, "Size".into(), col == 3),
            ],
        ),
        Item::Check(B_HIDDEN, "Show hidden items".into(), hidden),
    ]
}

fn background_menu(id: u32) {
    select_only(id, &[]);
    let dir = current_dir(id);
    let loc = with(id, |w| w.loc.clone());
    let mut items = view_items(id);
    items.push(menu::cmd(B_REFRESH, "Refresh"));
    if let Some(Loc::Shell(p, _)) = &loc {
        if p.eq_ignore_ascii_case(RECYCLE_BIN) {
            items.push(Item::Sep);
            items.push(menu::cmd(B_EMPTY_BIN, "Empty Recycle Bin"));
        }
    }
    if dir.is_some() {
        items.push(Item::Sep);
        items.push(if fileops::clipboard_has_files() { menu::cmd(B_PASTE, "Paste") } else { Item::Disabled(B_PASTE, "Paste".into()) });
        items.push(Item::Sub("New".into(), vec![menu::cmd(B_NEW_FOLDER, "Folder"), menu::cmd(B_NEW_TEXT, "Text Document")]));
        items.push(Item::Sep);
        items.push(menu::cmd(B_TERMINAL, "Open in Terminal"));
        items.push(menu::cmd(B_PROPERTIES, "Properties"));
    }
    let r = crate::menu::track(hwnd(id), &items, false);
    run_menu(id, r);
}

fn more_menu(id: u32) {
    let mut items = vec![menu::cmd(B_NEW_WINDOW, "New window"), menu::cmd(B_SELECT_ALL, "Select all"), Item::Sep];
    items.extend(view_items(id));
    if current_dir(id).is_some() {
        items.push(Item::Sep);
        items.push(menu::cmd(B_TERMINAL, "Open in Terminal"));
        items.push(menu::cmd(B_PROPERTIES, "Properties"));
    }
    let r = crate::menu::track(hwnd(id), &items, false);
    run_menu(id, r);
}

fn run_menu(id: u32, r: u32) {
    let dir = current_dir(id);
    let owner = hwnd(id);
    match r {
        B_REFRESH => reload(id),
        B_PASTE => {
            if let Some(d) = &dir {
                fileops::paste(d, owner);
                with(id, |w| w.cut.clear());
                schedule_reload(id);
            }
        }
        B_NEW_FOLDER => new_item(id, false),
        B_NEW_TEXT => new_item(id, true),
        B_TERMINAL => {
            if let Some(d) = &dir {
                util::terminal(d, false);
            }
        }
        B_PROPERTIES => {
            if let Some(d) = &dir {
                fileops::properties(d, owner);
            }
        }
        B_VIEW_DETAILS | B_VIEW_ICONS => {
            let v = if r == B_VIEW_DETAILS { 0 } else { 1 };
            with(id, |w| w.ui.set_view(v));
            with(id, |w| w.ui.invoke_view_changed(v));
        }
        x if (B_SORT..B_SORT + 4).contains(&x) => {
            with(id, |w| w.ui.invoke_header_clicked((x - B_SORT) as i32));
        }
        B_HIDDEN => {
            let h = with(id, |w| {
                w.show_hidden = !w.show_hidden;
                w.show_hidden
            })
            .unwrap_or(false);
            let mut s = ros_common::Settings::load("Files");
            s.set("hidden", h);
            s.save();
            reload(id);
        }
        B_SELECT_ALL => {
            let n = with(id, |w| w.view.len()).unwrap_or(0);
            select_only(id, &(0..n).collect::<Vec<_>>());
        }
        B_NEW_WINDOW => {
            let p = with(id, |w| w.loc.parsing().to_string());
            open_window(p.as_deref());
        }
        B_EMPTY_BIN => unsafe {
            let _ = windows::Win32::UI::Shell::SHEmptyRecycleBinW(Some(owner), PCWSTR::null(), 0);
            schedule_reload(id);
        },
        _ => {}
    }
}

fn new_item(id: u32, text: bool) {
    let Some(d) = current_dir(id) else { return };
    let p = if text { fileops::new_text_file(&d) } else { fileops::new_folder(&d) };
    if let Some(p) = p {
        with(id, |w| {
            w.ui.set_filter("".into());
            w.pending_select = Some(p);
            w.pending_rename = true;
        });
        reload(id);
    }
}

fn cut_copy(id: u32, cut: bool) {
    let items = selected(id);
    if items.is_empty() || current_dir(id).is_none() {
        return;
    }
    let paths: Vec<String> = items.iter().map(|e| e.path.clone()).collect();
    fileops::clipboard_set(&paths, cut, hwnd(id));
    with(id, |w| {
        w.cut = if cut { paths } else { Vec::new() };
        fill_models(w);
    });
}

fn begin_rename(id: u32) {
    with(id, |w| {
        if matches!(w.loc, Loc::Shell(..)) {
            return;
        }
        let Some(pos) = w.view.iter().position(|&k| w.sel[k]) else { return };
        let name = w.entries[w.view[pos]].name.clone();
        if w.ui.get_view() == 1 {
            w.ui.set_view(0);
            fill_models(w);
        }
        scroll_into_view(w, pos);
        w.ui.invoke_start_rename(pos as i32, name.into());
    });
}

fn finish_rename(id: u32, pos: usize, text: &str) {
    let e = with(id, |w| {
        w.ui.set_renaming(-1);
        w.view.get(pos).map(|&k| w.entries[k].clone())
    })
    .flatten();
    let Some(e) = e else { return };
    if text == e.name {
        return;
    }
    match fileops::rename(&e.path, text) {
        Ok(newp) => {
            with(id, |w| w.pending_select = Some(newp));
            reload(id);
        }
        Err(m) => util::message_box("Rename", &m),
    }
}

fn move_focus(id: u32, to: isize, shift: bool) {
    with(id, |w| {
        if w.view.is_empty() {
            return;
        }
        let pos = to.clamp(0, w.view.len() as isize - 1) as usize;
        if shift {
            for s in w.sel.iter_mut() {
                *s = false;
            }
            let (a, b) = (w.anchor.min(pos), w.anchor.max(pos));
            for p in a..=b {
                let k = w.view[p];
                w.sel[k] = true;
            }
        } else {
            for s in w.sel.iter_mut() {
                *s = false;
            }
            let k = w.view[pos];
            w.sel[k] = true;
            w.anchor = pos;
        }
        w.focus = pos;
        update_selection_models(w);
        scroll_into_view(w, pos);
    });
}

fn key(id: u32, k: &str, ctrl: bool, shift: bool, alt: bool) {
    let Some((focus, n, cols, view, page)) = with(id, |w| {
        let page = (w.ui.get_list_h() / if w.ui.get_view() == 0 { 36.0 } else { 116.0 }).floor().max(1.0) as isize;
        (w.focus as isize, w.view.len() as isize, w.ui.get_cols().max(1) as isize, w.ui.get_view(), page)
    }) else {
        return;
    };
    let step = if view == 1 { cols } else { 1 };
    let owner = hwnd(id);
    match k {
        "\u{f702}" if alt => go_history(id, true),
        "\u{f703}" if alt => go_history(id, false),
        "\u{f700}" if alt => go_up(id),
        "\u{8}" => go_up(id),
        "\u{f700}" => move_focus(id, focus - step, shift),
        "\u{f701}" => move_focus(id, if n > 0 && !with(id, |w| w.sel.iter().any(|s| *s)).unwrap_or(false) { 0 } else { focus + step }, shift),
        "\u{f702}" if view == 1 => move_focus(id, focus - 1, shift),
        "\u{f703}" if view == 1 => move_focus(id, focus + 1, shift),
        "\u{f729}" => move_focus(id, 0, shift),
        "\u{f72b}" => move_focus(id, n - 1, shift),
        "\u{f72c}" => move_focus(id, focus - page * step, shift),
        "\u{f72d}" => move_focus(id, focus + page * step, shift),
        "\n" => {
            let items = selected(id);
            for e in &items {
                open_entry(id, e, items.len() > 1);
            }
        }
        "\u{7f}" => {
            let items = selected(id);
            if !items.is_empty() {
                let paths: Vec<String> = items.iter().map(|e| e.path.clone()).collect();
                if current_dir(id).is_some() {
                    fileops::delete(&paths, shift, owner);
                } else {
                    shellmenu::run_verb(&paths, "delete");
                }
                schedule_reload(id);
            }
        }
        "\u{f705}" => begin_rename(id),
        "\u{f708}" => reload(id),
        "a" | "A" if ctrl => {
            select_only(id, &(0..n as usize).collect::<Vec<_>>());
        }
        "c" | "C" if ctrl && shift => {
            let p: Vec<String> = selected(id).iter().map(|e| format!("\"{}\"", e.path)).collect();
            fileops::set_text(&p.join("\r\n"), owner);
        }
        "c" | "C" if ctrl => cut_copy(id, false),
        "x" | "X" if ctrl => cut_copy(id, true),
        "v" | "V" if ctrl => run_menu(id, B_PASTE),
        "n" | "N" if ctrl && shift => new_item(id, false),
        "n" | "N" if ctrl => run_menu(id, B_NEW_WINDOW),
        "w" | "W" if ctrl => {
            with(id, |w| {
                let _ = w.ui.hide();
            });
            close_window(id);
        }
        "\r" => {}
        s if !ctrl && !alt && s.chars().count() == 1 && s.chars().all(|c| !c.is_control() && (c as u32) < 0xF700) => {
            let c = s.to_lowercase();
            let hit = with(id, |w| {
                let len = w.view.len();
                (1..=len).map(|d| (w.focus + d) % len).find(|&p| w.entries[w.view[p]].lower.starts_with(&c))
            })
            .flatten();
            if let Some(p) = hit {
                move_focus(id, p as isize, false);
            }
        }
        _ => {}
    }
}
