use std::path::PathBuf;

use ros_common::icons::{self, Buffer};
use windows::core::{Interface, HSTRING};
use windows::Win32::Storage::EnhancedStorage::PKEY_Link_TargetParsingPath;
use windows::Win32::System::Com::{CoTaskMemFree, IBindCtx};
use windows::Win32::UI::Shell::{
    FOLDERID_CommonPrograms, FOLDERID_Programs, IEnumShellItems, IShellItem, IShellItem2, SHCreateItemFromParsingName, BHID_EnumItems, SIGDN_NORMALDISPLAY, SIGDN_PARENTRELATIVEPARSING,
};

use crate::util::{self, log};

pub const FILES: &str = "ros:files";

#[derive(Clone)]
pub struct App {
    pub name: String,
    pub parsing: String,
    pub key: String,
    pub target: Option<String>,
    pub icon: Option<Buffer>,
}

impl App {
    pub fn packaged(&self) -> bool {
        self.parsing.contains('!')
    }

    pub fn launch(&self, admin: bool) {
        if self.parsing == FILES {
            util::open_files(None);
        } else if self.parsing.contains('\\') && !self.parsing.starts_with('{') && std::path::Path::new(&self.parsing).exists() {
            util::launch(&self.parsing, None, admin);
        } else {
            util::launch(&format!(r"shell:AppsFolder\{}", self.parsing), None, admin);
        }
    }

    pub fn pin_line(&self) -> String {
        if self.parsing == FILES {
            FILES.into()
        } else if std::path::Path::new(&self.parsing).is_absolute() {
            self.parsing.clone()
        } else {
            format!("app:{}", self.parsing)
        }
    }
}

pub fn files_app() -> App {
    App {
        name: "Files".into(),
        parsing: FILES.into(),
        key: util::exe_path().to_lowercase(),
        target: None,
        icon: files_icon(48).or_else(|| icons::file_icon(&util::windows_dir(), true, false)),
    }
}

pub fn from_path(path: &str) -> App {
    let name = std::path::Path::new(path).file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_else(|| path.into());
    App { name, parsing: path.into(), key: path.to_lowercase(), target: Some(path.into()), icon: icons::file_icon(path, true, false) }
}

fn skip(name: &str) -> bool {
    let n = name.to_lowercase();
    n.starts_with("uninstall") || n.contains("readme") || n.ends_with(" help") || n.ends_with(" website") || n == "desktop" || n.contains("release notes")
        || n == "file explorer" || n == "reimaginedos shell"
}

unsafe fn display_name(i: &IShellItem, kind: windows::Win32::UI::Shell::SIGDN) -> Option<String> {
    let p = i.GetDisplayName(kind).ok()?;
    let s = p.to_string().ok();
    CoTaskMemFree(Some(p.0 as *const _));
    s
}

pub fn load(icon_size: i32) -> Vec<App> {
    util::init_com();
    let mut out = vec![files_app()];
    let mut seen = std::collections::HashSet::new();
    seen.insert("files".to_string());
    unsafe {
        let folder: IShellItem = match SHCreateItemFromParsingName(&HSTRING::from("shell:AppsFolder"), None::<&IBindCtx>) {
            Ok(f) => f,
            Err(e) => {
                log(&format!("apps: AppsFolder: {e}"));
                return out;
            }
        };
        let en: IEnumShellItems = match folder.BindToHandler(None, &BHID_EnumItems) {
            Ok(e) => e,
            Err(e) => {
                log(&format!("apps: enum: {e}"));
                return out;
            }
        };
        loop {
            let mut items: [Option<IShellItem>; 1] = [None];
            let mut n = 0u32;
            if let Err(e) = en.Next(&mut items, Some(&mut n)) {
                log(&format!("apps: enum next: {e}"));
                break;
            }
            if n == 0 {
                break;
            }
            let Some(item) = items[0].take() else { break };
            let (Some(name), Some(parsing)) = (display_name(&item, SIGDN_NORMALDISPLAY), display_name(&item, SIGDN_PARENTRELATIVEPARSING)) else {
                continue;
            };
            if name.is_empty() || skip(&name) || parsing.starts_with("http") || !seen.insert(name.to_lowercase()) {
                continue;
            }
            let target = item.cast::<IShellItem2>().ok().and_then(|i2| {
                let p = i2.GetString(&PKEY_Link_TargetParsingPath).ok()?;
                let s = p.to_string().ok();
                CoTaskMemFree(Some(p.0 as *const _));
                s.filter(|s| !s.is_empty()).map(|s| util::expand_env(&s))
            });
            let key = if parsing.contains('!') {
                parsing.to_lowercase()
            } else if let Some(t) = &target {
                t.to_lowercase()
            } else {
                parsing.to_lowercase()
            };
            let icon = icons::shell_item_image(&format!(r"shell:AppsFolder\{parsing}"), icon_size, false);
            out.push(App { name, parsing, key, target, icon });
        }
    }
    let from_folder = out.len();
    for root in [util::known_folder(&FOLDERID_CommonPrograms), util::known_folder(&FOLDERID_Programs)].into_iter().flatten() {
        scan_programs(std::path::Path::new(&root), 0, icon_size, &mut seen, &mut out);
    }
    out.sort_by_key(|a| a.name.to_lowercase());
    log(&format!("apps: {} ({} from AppsFolder)", out.len(), from_folder));
    out
}

fn pins_dir() -> PathBuf {
    let base = std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    base.join("ReimaginedOS").join("Shell")
}

pub const TASKBAR_DEFAULTS: &[&str] = &[FILES, "browser"];
pub const START_DEFAULTS: &[&str] = &[
    FILES,
    "app:windows.immersivecontrolpanel_cw5n1h2txyewy!microsoft.windows.immersivecontrolpanel",
    "browser",
    "ReimaginedOS ToolBox",
    "Notepad",
    "Calculator",
    "Image Viewer",
    "Terminal",
    "Task Manager",
    "Control Panel",
    "Snipping Tool",
];

fn resolve(line: &str, all: &[App]) -> Option<App> {
    let l = line.trim();
    if l.is_empty() {
        return None;
    }
    if l == "browser" {
        return ["Brave", "Firefox", "Google Chrome", "Microsoft Edge", "Chromium", "LibreWolf", "Opera"]
            .iter()
            .find_map(|n| all.iter().find(|a| a.name.eq_ignore_ascii_case(n)).cloned());
    }
    if l == FILES {
        return all.iter().find(|a| a.parsing == FILES).cloned().or_else(|| Some(files_app()));
    }
    if let Some(p) = l.strip_prefix("app:").or_else(|| l.strip_prefix("aumid:")) {
        return all.iter().find(|a| a.parsing.eq_ignore_ascii_case(p)).cloned();
    }
    if l.contains('\\') {
        let lower = l.to_lowercase();
        if let Some(a) = all.iter().find(|a| a.key == lower || a.parsing.eq_ignore_ascii_case(l) || a.target.as_deref().is_some_and(|t| t.eq_ignore_ascii_case(l))) {
            return Some(a.clone());
        }
        return std::path::Path::new(l).exists().then(|| from_path(l));
    }
    all.iter().find(|a| a.name.eq_ignore_ascii_case(l)).cloned()
}

pub fn load_pins(file: &str, defaults: &[&str], all: &[App]) -> Vec<App> {
    let path = pins_dir().join(file);
    let text = std::fs::read_to_string(&path).ok();
    let lines: Vec<String> = match &text {
        Some(t) => t.lines().map(|s| s.to_string()).collect(),
        None => defaults.iter().map(|s| s.to_string()).collect(),
    };
    let mut out: Vec<App> = Vec::new();
    for l in &lines {
        if let Some(a) = resolve(l, all) {
            if !out.iter().any(|p| p.key == a.key) {
                out.push(a);
            }
        }
    }
    out
}

pub fn save_pins(file: &str, pins: &[App]) {
    let d = pins_dir();
    let _ = std::fs::create_dir_all(&d);
    let s: String = pins.iter().map(|p| p.pin_line() + "\r\n").collect();
    if let Err(e) = std::fs::write(d.join(file), s) {
        log(&format!("pins: {e}"));
    }
}

fn scan_programs(dir: &std::path::Path, depth: u32, icon_size: i32, seen: &mut std::collections::HashSet<String>, out: &mut Vec<App>) {
    let Ok(rd) = std::fs::read_dir(dir) else { return };
    for e in rd.flatten() {
        let p = e.path();
        let Ok(ft) = e.file_type() else { continue };
        if ft.is_dir() {
            let n = e.file_name().to_string_lossy().to_lowercase();
            if depth < 3 && n != "startup" {
                scan_programs(&p, depth + 1, icon_size, seen, out);
            }
            continue;
        }
        if !p.extension().is_some_and(|x| x.eq_ignore_ascii_case("lnk")) {
            continue;
        }
        let path = p.to_string_lossy().into_owned();
        let name = unsafe { SHCreateItemFromParsingName::<_, _, IShellItem>(&HSTRING::from(path.as_str()), None::<&IBindCtx>).ok().and_then(|i| display_name(&i, SIGDN_NORMALDISPLAY)) }
            .filter(|n| !n.is_empty())
            .or_else(|| p.file_stem().map(|s| s.to_string_lossy().into_owned()))
            .unwrap_or_default();
        let target = link_target(&path);
        let key = target.as_deref().unwrap_or(&path).to_lowercase();
        if name.is_empty() || skip(&name) || !seen.insert(name.to_lowercase()) {
            continue;
        }
        let icon = icons::shell_item_image(&path, icon_size, false);
        out.push(App { name, parsing: path, key, target, icon });
    }
}

fn link_target(lnk: &str) -> Option<String> {
    unsafe {
        let i2: IShellItem2 = SHCreateItemFromParsingName(&HSTRING::from(lnk), None::<&IBindCtx>).ok()?;
        let p = i2.GetString(&PKEY_Link_TargetParsingPath).ok()?;
        let s = p.to_string().ok();
        CoTaskMemFree(Some(p.0 as *const _));
        s.filter(|s| !s.is_empty()).map(|s| util::expand_env(&s))
    }
}

fn files_icon(size: u32) -> Option<Buffer> {
    use resvg::{tiny_skia, usvg};
    let tree = usvg::Tree::from_data(include_bytes!("../assets/files.svg"), &usvg::Options::default()).ok()?;
    let mut pm = tiny_skia::Pixmap::new(size, size)?;
    let s = size as f32 / tree.size().width();
    resvg::render(&tree, tiny_skia::Transform::from_scale(s, s), &mut pm.as_mut());
    let mut buf = Buffer::new(size, size);
    for (d, p) in buf.make_mut_slice().iter_mut().zip(pm.pixels()) {
        let c = p.demultiply();
        *d = slint::Rgba8Pixel { r: c.red(), g: c.green(), b: c.blue(), a: c.alpha() };
    }
    Some(buf)
}
