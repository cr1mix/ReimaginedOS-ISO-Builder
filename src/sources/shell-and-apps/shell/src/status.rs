use windows::core::PCWSTR;
use windows::Win32::Foundation::SYSTEMTIME;
use windows::Win32::Globalization::{GetDateFormatEx, GetTimeFormatEx, DATE_LONGDATE, DATE_SHORTDATE, TIME_FORMAT_FLAGS, TIME_NOSECONDS};
use windows::Win32::Media::Audio::Endpoints::IAudioEndpointVolume;
use windows::Win32::Media::Audio::{eConsole, eRender, IMMDeviceEnumerator, MMDeviceEnumerator};
use windows::Win32::NetworkManagement::IpHelper::{FreeMibTable, GetIfTable2, MIB_IF_TABLE2};
use windows::Win32::NetworkManagement::Ndis::IfOperStatusUp;
use windows::Win32::System::Com::{CoCreateInstance, CLSCTX_ALL};
use windows::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
use windows::Win32::System::SystemInformation::GetLocalTime;

fn fmt_time(st: &SYSTEMTIME) -> String {
    let mut b = [0u16; 64];
    let n = unsafe { GetTimeFormatEx(PCWSTR::null(), TIME_NOSECONDS, Some(st), PCWSTR::null(), Some(&mut b)) };
    if n > 0 {
        crate::util::from_wide(&b)
    } else {
        format!("{:02}:{:02}", st.wHour, st.wMinute)
    }
}

fn fmt_date(st: &SYSTEMTIME, long: bool) -> String {
    let mut b = [0u16; 128];
    let f = if long { DATE_LONGDATE } else { DATE_SHORTDATE };
    let n = unsafe { GetDateFormatEx(PCWSTR::null(), f, Some(st), PCWSTR::null(), Some(&mut b), PCWSTR::null()) };
    if n > 0 {
        crate::util::from_wide(&b)
    } else {
        format!("{}-{:02}-{:02}", st.wYear, st.wMonth, st.wDay)
    }
}

pub struct Clock {
    pub time: String,
    pub date: String,
    pub long_date: String,
    pub minute: u16,
    pub st: SYSTEMTIME,
}

pub fn clock() -> Clock {
    let st = unsafe { GetLocalTime() };
    Clock { time: fmt_time(&st), date: fmt_date(&st, false), long_date: fmt_date(&st, true), minute: st.wMinute, st }
}

#[allow(dead_code)]
pub fn time_with_seconds() -> String {
    let st = unsafe { GetLocalTime() };
    let mut b = [0u16; 64];
    let n = unsafe { GetTimeFormatEx(PCWSTR::null(), TIME_FORMAT_FLAGS(0), Some(&st), PCWSTR::null(), Some(&mut b)) };
    if n > 0 {
        crate::util::from_wide(&b)
    } else {
        String::new()
    }
}

fn endpoint() -> Option<IAudioEndpointVolume> {
    unsafe {
        let en: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).ok()?;
        let dev = en.GetDefaultAudioEndpoint(eRender, eConsole).ok()?;
        dev.Activate::<IAudioEndpointVolume>(CLSCTX_ALL, None).ok()
    }
}

pub fn volume() -> Option<(f32, bool)> {
    let e = endpoint()?;
    unsafe { Some((e.GetMasterVolumeLevelScalar().ok()?, e.GetMute().map(|b| b.as_bool()).unwrap_or(false))) }
}

pub fn set_volume(v: f32) {
    if let Some(e) = endpoint() {
        unsafe {
            let _ = e.SetMasterVolumeLevelScalar(v.clamp(0.0, 1.0), std::ptr::null());
            if v > 0.0 {
                let _ = e.SetMute(false, std::ptr::null());
            }
        }
    }
}

pub fn set_mute(m: bool) {
    if let Some(e) = endpoint() {
        unsafe {
            let _ = e.SetMute(m, std::ptr::null());
        }
    }
}

pub fn volume_icon(v: Option<(f32, bool)>) -> &'static str {
    match v {
        None => "volume_off",
        Some((_, true)) => "volume_off",
        Some((x, _)) if x <= 0.001 => "volume_mute",
        Some((x, _)) if x < 0.5 => "volume_down",
        _ => "volume_up",
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Net {
    None,
    Wired,
    Wifi,
}

pub fn network() -> Net {
    unsafe {
        let mut t: *mut MIB_IF_TABLE2 = std::ptr::null_mut();
        if GetIfTable2(&mut t).is_err() || t.is_null() {
            return Net::None;
        }
        let tab = &*t;
        let rows = std::slice::from_raw_parts(tab.Table.as_ptr(), tab.NumEntries as usize);
        let mut res = Net::None;
        for r in rows {
            if r.OperStatus != IfOperStatusUp || r.InterfaceAndOperStatusFlags._bitfield & 1 == 0 {
                continue;
            }
            match r.Type {
                71 => res = Net::Wifi,
                6 if res == Net::None => res = Net::Wired,
                _ => {}
            }
        }
        FreeMibTable(t as *const _);
        res
    }
}

pub fn network_icon(n: Net) -> &'static str {
    match n {
        Net::None => "wifi_off",
        Net::Wired => "lan",
        Net::Wifi => "wifi",
    }
}

pub fn network_text(n: Net) -> &'static str {
    match n {
        Net::None => "Not connected",
        Net::Wired => "Ethernet",
        Net::Wifi => "Wi-Fi",
    }
}

pub fn battery() -> Option<(u8, bool)> {
    let mut s = SYSTEM_POWER_STATUS::default();
    unsafe { GetSystemPowerStatus(&mut s).ok()? };
    if s.BatteryFlag & 128 != 0 || s.BatteryFlag == 255 || s.BatteryLifePercent > 100 {
        return None;
    }
    Some((s.BatteryLifePercent, s.ACLineStatus == 1))
}

pub fn battery_icon(b: (u8, bool)) -> &'static str {
    match b {
        (_, true) => "battery_charging_full",
        (p, _) if p >= 90 => "battery_full",
        (p, _) if p >= 60 => "battery_6_bar",
        (p, _) if p >= 35 => "battery_4_bar",
        (p, _) if p >= 15 => "battery_2_bar",
        _ => "battery_0_bar",
    }
}
