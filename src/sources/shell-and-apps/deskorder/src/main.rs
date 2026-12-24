#![windows_subsystem = "windows"]

use std::time::{Duration, Instant};

use windows::core::Interface;
use windows::Win32::Foundation::PROPERTYKEY;
use windows::Win32::Storage::EnhancedStorage::PKEY_ItemTypeText;
use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, IServiceProvider, CLSCTX_ALL, COINIT_APARTMENTTHREADED};
use windows::Win32::System::Variant::VARIANT;
use windows::Win32::UI::Shell::{
    IFolderView2, IShellBrowser, IShellWindows, ShellWindows, FWF_AUTOARRANGE, SID_STopLevelBrowser, SORTCOLUMN, SORT_ASCENDING,
    SVGIO_ALLVIEW, SWC_DESKTOP, SWFO_NEEDDISPATCH,
};

fn desktop_view() -> Option<IFolderView2> {
    unsafe {
        let sw: IShellWindows = CoCreateInstance(&ShellWindows, None, CLSCTX_ALL).ok()?;
        let loc = VARIANT::from(0i32);
        let root = VARIANT::default();
        let mut hwnd = 0i32;
        let disp = sw.FindWindowSW(&loc, &root, SWC_DESKTOP, &mut hwnd, SWFO_NEEDDISPATCH).ok()?;
        let sp: IServiceProvider = disp.cast().ok()?;
        let browser: IShellBrowser = sp.QueryService(&SID_STopLevelBrowser).ok()?;
        let view = browser.QueryActiveShellView().ok()?;
        view.cast::<IFolderView2>().ok()
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.iter().any(|a| a == "--spawn") {
        if let Ok(exe) = std::env::current_exe() {
            let _ = std::process::Command::new(exe).spawn();
        }
        return;
    }
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
    }
    let end = Instant::now() + Duration::from_secs(120);
    let view = loop {
        if let Some(v) = desktop_view() {
            break v;
        }
        if Instant::now() > end {
            return;
        }
        std::thread::sleep(Duration::from_millis(30));
    };
    let col = SORTCOLUMN { propkey: PROPERTYKEY { fmtid: PKEY_ItemTypeText.fmtid, pid: PKEY_ItemTypeText.pid }, direction: SORT_ASCENDING };
    unsafe {
        let _ = view.SetCurrentFolderFlags(FWF_AUTOARRANGE.0 as u32, FWF_AUTOARRANGE.0 as u32);
        let _ = view.SetSortColumns(&[col]);
    }
    let settle = Instant::now() + Duration::from_secs(30);
    let mut last = -1i32;
    let mut since = Instant::now();
    while Instant::now() < settle {
        let n = unsafe { view.ItemCount(SVGIO_ALLVIEW) }.unwrap_or(-1);
        if n != last {
            last = n;
            since = Instant::now();
        } else if n > 0 && since.elapsed() >= Duration::from_secs(2) {
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    unsafe {
        let _ = view.SetSortColumns(&[col]);
        let _ = view.SetCurrentFolderFlags(FWF_AUTOARRANGE.0 as u32, 0);
    }
}
