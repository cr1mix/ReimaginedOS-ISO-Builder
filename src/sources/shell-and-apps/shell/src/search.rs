use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use crate::apps::App;
use crate::util;

#[allow(dead_code)]
#[path = "../../calc/src/engine.rs"]
mod engine;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    App,
    Setting,
    Folder,
    File,
    Command,
    Calc,
}

#[derive(Clone)]
pub enum Action {
    App(App),
    Uri(String),
    Open(String, bool),
    Run(String),
    Copy(String),
}

#[derive(Clone)]
pub struct Hit {
    pub kind: Kind,
    pub title: String,
    pub subtitle: String,
    pub score: i32,
    pub action: Action,
}

const SETTINGS: &[(&str, &str, &str)] = &[
    ("Settings", "ms-settings:", "control preferences options"),
    ("Display", "ms-settings:display", "screen resolution scale brightness monitor hdr night light"),
    ("Sound", "ms-settings:sound", "audio volume speakers microphone output input"),
    ("Notifications", "ms-settings:notifications", "alerts focus do not disturb"),
    ("Power & battery", "ms-settings:powersleep", "sleep screen timeout energy battery"),
    ("Storage", "ms-settings:storagesense", "disk space cleanup drive"),
    ("Multitasking", "ms-settings:multitasking", "snap windows alt tab"),
    ("About this PC", "ms-settings:about", "system info specs name rename pc version winver"),
    ("Bluetooth & devices", "ms-settings:bluetooth", "devices pair headphones"),
    ("Printers & scanners", "ms-settings:printers", "printer print scanner"),
    ("Mouse", "ms-settings:mousetouchpad", "pointer cursor speed scroll"),
    ("Touchpad", "ms-settings:devices-touchpad", "gestures trackpad"),
    ("Network & internet", "ms-settings:network", "ethernet internet connection ip"),
    ("Wi-Fi", "ms-settings:network-wifi", "wireless wlan network"),
    ("VPN", "ms-settings:network-vpn", "vpn"),
    ("Proxy", "ms-settings:network-proxy", "proxy"),
    ("Background", "ms-settings:personalization-background", "wallpaper desktop picture personalize"),
    ("Colors", "ms-settings:colors", "accent dark mode light theme"),
    ("Themes", "ms-settings:themes", "theme cursor icons"),
    ("Lock screen", "ms-settings:lockscreen", "lock screen"),
    ("Fonts", "ms-settings:fonts", "font typeface"),
    ("Installed apps", "ms-settings:appsfeatures", "uninstall programs remove apps features"),
    ("Default apps", "ms-settings:defaultapps", "browser default open with association"),
    ("Startup apps", "ms-settings:startupapps", "startup boot autostart"),
    ("Optional features", "ms-settings:optionalfeatures", "features capabilities"),
    ("Your info", "ms-settings:yourinfo", "account profile picture"),
    ("Sign-in options", "ms-settings:signinoptions", "password pin hello"),
    ("Other users", "ms-settings:otherusers", "family users accounts add user"),
    ("Date & time", "ms-settings:dateandtime", "clock time zone"),
    ("Language & region", "ms-settings:regionlanguage", "language region format keyboard"),
    ("Typing", "ms-settings:typing", "keyboard autocorrect"),
    ("Game Mode", "ms-settings:gaming-gamemode", "gaming games performance"),
    ("Graphics", "ms-settings:display-advancedgraphics", "gpu graphics preference hags"),
    ("Accessibility", "ms-settings:easeofaccess", "ease of access narrator magnifier contrast"),
    ("Privacy & security", "ms-settings:privacy", "permissions camera microphone location"),
    ("Windows Security", "windowsdefender:", "defender antivirus firewall virus"),
    ("Windows Update", "ms-settings:windowsupdate", "update updates patch"),
    ("Recovery", "ms-settings:recovery", "reset restart advanced startup"),
    ("Activation", "ms-settings:activation", "product key license"),
    ("Control Panel", "control.exe", "control panel classic"),
    ("Device Manager", "devmgmt.msc", "drivers hardware devices"),
    ("Disk Management", "diskmgmt.msc", "partition format volume"),
    ("Services", "services.msc", "services"),
    ("Event Viewer", "eventvwr.msc", "logs events errors"),
    ("System properties", "sysdm.cpl", "environment variables performance virtual memory"),
    ("Network connections", "ncpa.cpl", "adapters network adapter"),
    ("Programs and Features", "appwiz.cpl", "uninstall programs"),
    ("Sound control panel", "mmsys.cpl", "playback recording devices"),
    ("Power options", "powercfg.cpl", "power plan"),
    ("Registry Editor", "regedit.exe", "registry regedit"),
    ("Task Manager", "taskmgr.exe", "processes performance task manager"),
];

struct Entry {
    name: String,
    lower: String,
    path: String,
    dir: bool,
}

struct Index {
    files: Vec<Entry>,
    built: Option<Instant>,
}

static INDEX: OnceLock<Arc<Mutex<Index>>> = OnceLock::new();
static INDEXING: AtomicBool = AtomicBool::new(false);
const MAX_FILES: usize = 30000;
const SKIP_DIRS: &[&str] = &["node_modules", ".git", "$recycle.bin", "__pycache__", ".vs", "obj", "bin", "target", ".cache"];

fn index() -> &'static Arc<Mutex<Index>> {
    INDEX.get_or_init(|| Arc::new(Mutex::new(Index { files: Vec::new(), built: None })))
}

pub fn ensure_index(done: fn()) {
    let fresh = index().lock().map(|i| i.built.is_some_and(|t| t.elapsed() < Duration::from_secs(180))).unwrap_or(false);
    if fresh || INDEXING.swap(true, Ordering::SeqCst) {
        return;
    }
    std::thread::spawn(move || {
        let home = util::profile_dir();
        let mut roots: Vec<String> = ["Desktop", "Documents", "Downloads", "Pictures", "Music", "Videos"].iter().map(|n| format!(r"{home}\{n}")).collect();
        for id in [&windows::Win32::UI::Shell::FOLDERID_Desktop, &windows::Win32::UI::Shell::FOLDERID_Documents] {
            if let Some(p) = util::known_folder(id) {
                if !roots.iter().any(|r| r.eq_ignore_ascii_case(&p)) {
                    roots.push(p);
                }
            }
        }
        let mut list = Vec::new();
        for r in roots {
            if Path::new(&r).is_dir() {
                walk(Path::new(&r), 0, &mut list);
            }
        }
        if let Ok(mut i) = index().lock() {
            i.files = list;
            i.built = Some(Instant::now());
        }
        INDEXING.store(false, Ordering::SeqCst);
        let _ = slint::invoke_from_event_loop(done);
    });
}

fn walk(dir: &Path, depth: u32, into: &mut Vec<Entry>) {
    use std::os::windows::fs::MetadataExt;
    if depth > 7 || into.len() >= MAX_FILES {
        return;
    }
    let Ok(rd) = std::fs::read_dir(dir) else { return };
    for e in rd.flatten() {
        let Ok(md) = e.metadata() else { continue };
        let attr = md.file_attributes();
        if attr & (0x2 | 0x4) != 0 {
            continue;
        }
        let name = e.file_name().to_string_lossy().into_owned();
        let is_dir = attr & 0x10 != 0;
        let lower = name.to_lowercase();
        if is_dir && (SKIP_DIRS.contains(&lower.as_str()) || attr & 0x400 != 0) {
            continue;
        }
        if lower == "desktop.ini" {
            continue;
        }
        let p = e.path();
        into.push(Entry { name, lower, path: p.to_string_lossy().into_owned(), dir: is_dir });
        if into.len() >= MAX_FILES {
            return;
        }
        if is_dir {
            walk(&p, depth + 1, into);
        }
    }
}

fn initials(t: &str) -> String {
    t.split([' ', '-', '_', '.']).filter_map(|w| w.chars().next()).collect()
}

pub fn score(t: &str, q: &str) -> i32 {
    if t.is_empty() || q.is_empty() {
        return 0;
    }
    if t == q {
        return 200;
    }
    if t.starts_with(q) {
        return 150 - (t.chars().count() as i32 - q.chars().count() as i32).min(40);
    }
    let words: Vec<&str> = q.split(' ').filter(|w| !w.is_empty()).collect();
    if words.is_empty() {
        return 0;
    }
    let mut s = 0;
    for w in &words {
        match t.find(w) {
            None => {
                if words.len() == 1 && w.len() >= 2 && initials(t).starts_with(w) {
                    return 90;
                }
                return 0;
            }
            Some(i) => {
                let word_start = i == 0 || t[..i].chars().last().is_some_and(|c| !c.is_alphanumeric());
                s += if word_start { 100 } else { 40 };
            }
        }
    }
    (s / words.len() as i32 - (t.chars().count() as i32 / 4).min(30)).max(1)
}

fn shorten(p: &str) -> String {
    let home = util::profile_dir();
    if p.len() >= home.len() && p[..home.len()].eq_ignore_ascii_case(&home) {
        format!("~{}", &p[home.len()..])
    } else {
        p.to_string()
    }
}

fn calc(q: &str) -> Option<String> {
    let ok_chars = q.chars().all(|c| c.is_ascii_digit() || " .,+-*/()%^x×÷!".contains(c) || "πe".contains(c) || c.is_ascii_alphabetic());
    let has_digit = q.chars().any(|c| c.is_ascii_digit());
    let has_op = q.chars().skip(1).any(|c| "+-*/x×÷^%!".contains(c)) || ["sqrt", "sin", "cos", "tan", "log", "ln"].iter().any(|f| q.contains(f));
    if !ok_chars || !has_digit || !has_op {
        return None;
    }
    let letters: String = q.chars().filter(|c| c.is_ascii_alphabetic()).collect();
    let stripped = ["sqrt", "sin", "cos", "tan", "log", "ln", "pi", "x", "e"].iter().fold(letters, |s, f| s.replace(f, ""));
    if !stripped.is_empty() {
        return None;
    }
    let mut c = engine::Calc::new();
    c.paste(q);
    let v = engine::evaluate(&c.expr, true).ok()?;
    Some(engine::format_num(v).replace(engine::MINUS, "-"))
}

pub fn query(q: &str, apps: &[App]) -> Vec<Hit> {
    let q = q.trim();
    let mut out = Vec::new();
    if q.is_empty() {
        return out;
    }
    let ql = q.to_lowercase();
    if let Some(v) = calc(&ql) {
        out.push(Hit { kind: Kind::Calc, title: format!("= {v}"), subtitle: format!("{q}  ·  Enter copies the result"), score: 1000, action: Action::Copy(v) });
    }
    for a in apps {
        let s = score(&a.name.to_lowercase(), &ql);
        if s > 0 {
            let sub = if a.packaged() { "App".to_string() } else if a.parsing == crate::apps::FILES { "File manager".into() } else { "App".into() };
            out.push(Hit { kind: Kind::App, title: a.name.clone(), subtitle: sub, score: s + 300, action: Action::App(a.clone()) });
        }
    }
    for (name, uri, keys) in SETTINGS {
        let s = score(&name.to_lowercase(), &ql).max(score(keys, &ql) / 2);
        if s > 0 {
            out.push(Hit { kind: Kind::Setting, title: name.to_string(), subtitle: "Settings".into(), score: s + 150, action: Action::Uri(uri.to_string()) });
        }
    }
    if ql.chars().count() >= 2 {
        if let Ok(i) = index().lock() {
            for f in &i.files {
                let s = score(&f.lower, &ql);
                if s > 0 {
                    let parent = Path::new(&f.path).parent().map(|p| shorten(&p.to_string_lossy())).unwrap_or_default();
                    out.push(Hit {
                        kind: if f.dir { Kind::Folder } else { Kind::File },
                        title: f.name.clone(),
                        subtitle: parent,
                        score: s,
                        action: Action::Open(f.path.clone(), f.dir),
                    });
                }
            }
        }
    }
    out.sort_by(|a, b| b.score.cmp(&a.score).then(a.title.len().cmp(&b.title.len())));
    out.truncate(40);

    let ex = util::expand_env(q);
    let is_path = (ex.len() >= 3 && ex.as_bytes()[1] == b':' && (ex.as_bytes()[2] == b'\\' || ex.as_bytes()[2] == b'/')) || ex.starts_with(r"\\");
    if is_path && Path::new(&ex).exists() {
        out.insert(0, Hit { kind: Kind::Command, title: format!("Open {ex}"), subtitle: String::new(), score: 2000, action: Action::Open(ex.clone(), Path::new(&ex).is_dir()) });
    } else if looks_like_url(q) {
        let url = if q.starts_with("http") { q.to_string() } else { format!("https://{q}") };
        out.push(Hit { kind: Kind::Command, title: format!("Open {q}"), subtitle: "Website".into(), score: 0, action: Action::Uri(url) });
    }
    out.push(Hit { kind: Kind::Command, title: format!("Run \"{q}\""), subtitle: "Shift+Enter runs it as administrator".into(), score: 0, action: Action::Run(q.to_string()) });
    out.push(Hit {
        kind: Kind::Command,
        title: format!("Search the web for \"{q}\""),
        subtitle: String::new(),
        score: 0,
        action: Action::Uri(format!("https://www.google.com/search?q={}", url_encode(q))),
    });
    out
}

fn looks_like_url(q: &str) -> bool {
    if q.contains(' ') || q.contains('\\') {
        return false;
    }
    let rest = q.strip_prefix("https://").or_else(|| q.strip_prefix("http://")).unwrap_or(q);
    let host = rest.split('/').next().unwrap_or("");
    let parts: Vec<&str> = host.split('.').collect();
    parts.len() >= 2 && parts.iter().all(|p| !p.is_empty() && p.chars().all(|c| c.is_alphanumeric() || c == '-')) && parts.last().is_some_and(|t| t.chars().all(|c| c.is_alphabetic()) && t.len() >= 2)
}

fn url_encode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => (b as char).to_string(),
            b' ' => "+".into(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}

pub fn run_command(cmd: &str, admin: bool) {
    let cmd = cmd.trim();
    let (mut file, mut args) = (cmd.to_string(), None::<String>);
    if let Some(rest) = cmd.strip_prefix('"') {
        if let Some(end) = rest.find('"') {
            file = rest[..end].to_string();
            let a = rest[end + 1..].trim();
            args = (!a.is_empty()).then(|| a.to_string());
        }
    } else if let Some(sp) = cmd.find(' ') {
        let whole = util::expand_env(cmd);
        if !Path::new(&whole).exists() {
            file = cmd[..sp].to_string();
            args = Some(cmd[sp + 1..].to_string());
        }
    }
    let file = util::expand_env(&file);
    let args = args.map(|a| util::expand_env(&a));
    if !admin && Path::new(&file).is_dir() {
        util::open_files(Some(&file));
        return;
    }
    util::launch(&file, args.as_deref(), admin);
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn scoring() {
        assert_eq!(score("notepad", "notepad"), 200);
        assert!(score("notepad", "note") > score("sticky notes", "note"));
        assert_eq!(score("visual studio code", "vsc"), 90);
        assert_eq!(score("calculator", "xyz"), 0);
    }
    #[test]
    fn calculator() {
        assert_eq!(calc("2+3*4").as_deref(), Some("14"));
        assert_eq!(calc("windows 11 x64"), None);
        assert_eq!(calc("hello"), None);
        assert_eq!(calc("sqrt(16)+1").as_deref(), Some("5"));
    }
    #[test]
    fn urls() {
        assert!(looks_like_url("example.com"));
        assert!(looks_like_url("https://example.com/a?b"));
        assert!(!looks_like_url("file.txt2"));
        assert!(!looks_like_url("hello world"));
    }
}
