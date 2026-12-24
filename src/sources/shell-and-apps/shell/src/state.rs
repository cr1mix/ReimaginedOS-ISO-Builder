use std::cell::RefCell;
use std::rc::Rc;

use slint::VecModel;
use windows::Win32::Foundation::RECT;

use crate::apps::App;
use crate::tasks::Tasks;
use crate::taskbar::Group;
use crate::{TaskItem, TaskbarWindow, TrayItem};

pub struct Shell {
    pub bar: TaskbarWindow,
    pub task_model: Rc<VecModel<TaskItem>>,
    pub tray_model: Rc<VecModel<TrayItem>>,
    pub tasks: Tasks,
    pub apps: Vec<App>,
    pub pins: Vec<App>,
    pub start_pins: Vec<App>,
    pub groups: Vec<Group>,
    pub fg: isize,
    pub mru: Vec<isize>,
    pub monitor: RECT,
    pub bar_h: i32,
    pub bar_rect: RECT,
    pub bar_full: bool,
    pub scale: f32,
    pub fullscreen: bool,
    pub last_minute: u16,
    pub desktop_shown: Vec<isize>,
}

thread_local! {
    static SHELL: RefCell<Option<Shell>> = const { RefCell::new(None) };
}

pub fn install(s: Shell) {
    SHELL.with(|c| *c.borrow_mut() = Some(s));
}

pub fn with<R>(f: impl FnOnce(&mut Shell) -> R) -> Option<R> {
    SHELL.with(|c| match c.try_borrow_mut() {
        Ok(mut g) => g.as_mut().map(f),
        Err(_) => {
            crate::util::log("state busy (re-entrant call skipped)");
            None
        }
    })
}

pub fn shutdown() {
    crate::hotkeys::uninstall();
    crate::session::unregister_folder_handler();
}
