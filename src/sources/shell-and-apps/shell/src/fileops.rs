use std::path::{Path, PathBuf};

use windows::core::{HSTRING, PCWSTR};
use windows::Win32::Foundation::{HANDLE, HGLOBAL, HWND};
use windows::Win32::System::DataExchange::{CloseClipboard, EmptyClipboard, GetClipboardData, IsClipboardFormatAvailable, OpenClipboard, RegisterClipboardFormatW, SetClipboardData};
use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalSize, GlobalUnlock, GMEM_MOVEABLE, GMEM_ZEROINIT};
use windows::Win32::UI::Shell::{DragQueryFileW, SHFileOperationW, SHObjectProperties, HDROP, SHFILEOPSTRUCTW, SHOP_FILEPATH};

use crate::util::{self, log};

const FO_MOVE: u32 = 1;
const FO_COPY: u32 = 2;
const FO_DELETE: u32 = 3;
const FO_RENAME: u32 = 4;
const FOF_ALLOWUNDO: u16 = 0x40;
const FOF_RENAMEONCOLLISION: u16 = 0x8;
const FOF_WANTNUKEWARNING: u16 = 0x4000;
const CF_HDROP: u32 = 15;

fn multi_sz(paths: &[String]) -> Vec<u16> {
    let mut v: Vec<u16> = Vec::new();
    for p in paths {
        v.extend(p.encode_utf16());
        v.push(0);
    }
    v.push(0);
    v
}

fn op(func: u32, from: Vec<String>, to: Option<String>, flags: u16, owner: HWND) {
    let owner_raw = owner.0 as isize;
    std::thread::spawn(move || {
        util::init_com();
        let f = multi_sz(&from);
        let t = to.map(|t| multi_sz(&[t]));
        let mut s = SHFILEOPSTRUCTW {
            hwnd: HWND(owner_raw as *mut _),
            wFunc: func,
            pFrom: PCWSTR(f.as_ptr()),
            pTo: t.as_ref().map(|t| PCWSTR(t.as_ptr())).unwrap_or(PCWSTR::null()),
            fFlags: flags,
            ..Default::default()
        };
        let r = unsafe { SHFileOperationW(&mut s) };
        if r != 0 && r != 0x4C7 {
            log(&format!("file operation {func} failed: {r:#x}"));
        }
    });
}

pub fn delete(paths: &[String], permanent: bool, owner: HWND) {
    let flags = if permanent { 0 } else { FOF_ALLOWUNDO | FOF_WANTNUKEWARNING };
    op(FO_DELETE, paths.to_vec(), None, flags, owner);
}

pub fn copy_to(paths: &[String], dest: &str, owner: HWND) {
    let same = paths.iter().all(|p| Path::new(p).parent().is_some_and(|d| d.to_string_lossy().eq_ignore_ascii_case(dest.trim_end_matches('\\'))));
    op(FO_COPY, paths.to_vec(), Some(dest.to_string()), FOF_ALLOWUNDO | if same { FOF_RENAMEONCOLLISION } else { 0 }, owner);
}

pub fn move_to(paths: &[String], dest: &str, owner: HWND) {
    let same = paths.iter().all(|p| Path::new(p).parent().is_some_and(|d| d.to_string_lossy().eq_ignore_ascii_case(dest.trim_end_matches('\\'))));
    if same {
        return;
    }
    op(FO_MOVE, paths.to_vec(), Some(dest.to_string()), FOF_ALLOWUNDO, owner);
}

pub fn rename(path: &str, new_name: &str) -> Result<String, String> {
    let n = new_name.trim().trim_end_matches(['.', ' ']);
    if n.is_empty() {
        return Err("The name can't be empty.".into());
    }
    if n.contains(['\\', '/', ':', '*', '?', '"', '<', '>', '|']) {
        return Err("A name can't contain any of these characters: \\ / : * ? \" < > |".into());
    }
    let p = Path::new(path);
    let target = p.parent().map(|d| d.join(n)).ok_or("No folder")?;
    if target.to_string_lossy().eq_ignore_ascii_case(path) && target.to_string_lossy() == path {
        return Ok(path.to_string());
    }
    if target.exists() && !target.to_string_lossy().eq_ignore_ascii_case(path) {
        return Err(format!("There is already an item named \"{n}\" here."));
    }
    std::fs::rename(p, &target).map_err(|e| e.to_string())?;
    Ok(target.to_string_lossy().into_owned())
}

#[allow(dead_code)]
pub fn rename_with_undo(path: &str, new_path: &str, owner: HWND) {
    op(FO_RENAME, vec![path.to_string()], Some(new_path.to_string()), FOF_ALLOWUNDO, owner);
}

pub fn unique_name(dir: &str, base: &str, ext: &str) -> PathBuf {
    let d = Path::new(dir);
    let mut p = d.join(format!("{base}{ext}"));
    let mut i = 2;
    while p.exists() {
        p = d.join(format!("{base} ({i}){ext}"));
        i += 1;
    }
    p
}

pub fn new_folder(dir: &str) -> Option<String> {
    let p = unique_name(dir, "New folder", "");
    std::fs::create_dir(&p).map_err(|e| log(&format!("new folder: {e}"))).ok()?;
    Some(p.to_string_lossy().into_owned())
}

pub fn new_text_file(dir: &str) -> Option<String> {
    let p = unique_name(dir, "New Text Document", ".txt");
    std::fs::write(&p, b"").map_err(|e| log(&format!("new file: {e}"))).ok()?;
    Some(p.to_string_lossy().into_owned())
}

pub fn properties(path: &str, owner: HWND) {
    unsafe {
        let _ = SHObjectProperties(Some(owner), SHOP_FILEPATH, &HSTRING::from(path), PCWSTR::null());
    }
}

fn drop_effect_format() -> u32 {
    unsafe { RegisterClipboardFormatW(&HSTRING::from("Preferred DropEffect")) }
}

pub fn clipboard_set(paths: &[String], cut: bool, owner: HWND) {
    if paths.is_empty() {
        return;
    }
    let list = multi_sz(paths);
    unsafe {
        if OpenClipboard(Some(owner)).is_err() {
            return;
        }
        let _ = EmptyClipboard();
        let header = 20usize;
        if let Ok(g) = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, header + list.len() * 2) {
            let p = GlobalLock(g) as *mut u8;
            if !p.is_null() {
                *(p as *mut u32) = header as u32;
                *(p.add(16) as *mut u32) = 1;
                std::ptr::copy_nonoverlapping(list.as_ptr() as *const u8, p.add(header), list.len() * 2);
                let _ = GlobalUnlock(g);
                let _ = SetClipboardData(CF_HDROP, Some(HANDLE(g.0)));
            }
        }
        if let Ok(g) = GlobalAlloc(GMEM_MOVEABLE, 4) {
            let p = GlobalLock(g) as *mut u32;
            if !p.is_null() {
                *p = if cut { 2 } else { 5 };
                let _ = GlobalUnlock(g);
                let _ = SetClipboardData(drop_effect_format(), Some(HANDLE(g.0)));
            }
        }
        let _ = CloseClipboard();
    }
}

pub fn clipboard_has_files() -> bool {
    unsafe { IsClipboardFormatAvailable(CF_HDROP).is_ok() }
}

pub fn clipboard_get(owner: HWND) -> Option<(Vec<String>, bool)> {
    unsafe {
        OpenClipboard(Some(owner)).ok()?;
        let mut out = Vec::new();
        let mut cut = false;
        if let Ok(h) = GetClipboardData(CF_HDROP) {
            let hd = HDROP(h.0);
            let n = DragQueryFileW(hd, u32::MAX, None);
            for i in 0..n {
                let len = DragQueryFileW(hd, i, None);
                let mut b = vec![0u16; len as usize + 1];
                DragQueryFileW(hd, i, Some(&mut b));
                out.push(util::from_wide(&b));
            }
        }
        if let Ok(h) = GetClipboardData(drop_effect_format()) {
            let g = HGLOBAL(h.0);
            if GlobalSize(g) >= 4 {
                let p = GlobalLock(g) as *const u32;
                if !p.is_null() {
                    cut = *p & 2 != 0;
                    let _ = GlobalUnlock(g);
                }
            }
        }
        let _ = CloseClipboard();
        (!out.is_empty()).then_some((out, cut))
    }
}

pub fn paste(dest: &str, owner: HWND) {
    let Some((files, cut)) = clipboard_get(owner) else { return };
    if cut {
        move_to(&files, dest, owner);
        unsafe {
            if OpenClipboard(Some(owner)).is_ok() {
                let _ = EmptyClipboard();
                let _ = CloseClipboard();
            }
        }
    } else {
        copy_to(&files, dest, owner);
    }
}

pub fn set_text(text: &str, owner: HWND) {
    let w: Vec<u16> = text.encode_utf16().chain(Some(0)).collect();
    unsafe {
        if OpenClipboard(Some(owner)).is_err() {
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
