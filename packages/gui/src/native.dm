// The functions of c/gui.h, which are the same on every system.
import { CString, fromC } from "std/c";

export type Listener = extern "C" (*mut void, i32, i64, i64, i64, *const u8) => void;

export extern "C" {
    function doom_gui_start(name: *const u8, identifier: *const u8, origin: *const u8, event: Listener, context: *mut void): i32;
    function doom_gui_allow(origin: *const u8): void;
    function doom_gui_run(): void;
    function doom_gui_stop(): void;
    function doom_gui_wake(): void;
    function doom_gui_open(window: i64, title: *const u8, width: i32, height: i32, flags: u32, script: *const u8): bool;
    function doom_gui_order(window: i64, order: i32, a: i64, b: i64): void;
    function doom_gui_fact(window: i64, fact: i32): i64;
    function doom_gui_set_text(window: i64, what: i32, text: *const u8): void;
    function doom_gui_respond(request: i64, status: i32, headers: *const u8, bytes: *const u8, length: usize): void;
    function doom_gui_menu(kind: i32, title: *const u8, id: i32, key: i32, modifiers: i32): void;
    function doom_gui_file_dialog(window: i64, kind: i32, title: *const u8, name: *const u8, filter: *const u8): *mut u8;
    function doom_gui_message(window: i64, warning: i32, title: *const u8, text: *const u8, yes: *const u8, no: *const u8): i32;
    function doom_gui_clipboard(): *mut u8;
    function doom_gui_set_clipboard(text: *const u8): void;
    function doom_gui_open_link(address: *const u8): bool;
    function doom_gui_tray(bytes: *const u8, length: usize, tooltip: *const u8, isTemplate: bool, hearsClicks: bool): bool;
    function doom_gui_notify(title: *const u8, text: *const u8): i64;
    function doom_gui_shortcut(number: i64, key: i32, modifiers: i32): bool;
    function doom_gui_save(window: i64, kind: i32, number: i64, path: *const u8): void;
    function doom_gui_path(kind: i32, path: *const u8): bool;
    function doom_gui_screens(): *mut u8;
    function doom_gui_secret(kind: i32, service: *const u8, account: *const u8, value: *const u8): *mut u8;
    function doom_gui_at_login(kind: i32, name: *const u8, command: *const u8): bool;
    function doom_gui_icon(bytes: *const u8, length: usize): void;
    function doom_gui_free(text: *mut u8): void;
    function doom_gui_processor(): *const u8;
}

export enum Event {
    Message = 1, Request = 2, Close = 3, Closed = 4, Resized = 5, Focus = 6, Loaded = 7, Wake = 8, Menu = 9, Link = 10, Quit = 11, Failed = 12,
    Tray = 13, Notified = 14, Saved = 15, Shortcut = 16, Dropped = 17, Opened = 18, Theme = 19, Moved = 20,
}

export enum Order {
    Show = 1, Hide = 2, Focus = 3, Minimize = 4, Maximize = 5, Restore = 6, Fullscreen = 7, Size = 8, MinSize = 9, MaxSize = 10, Center = 11,
    OnTop = 12, Drag = 13, Destroy = 14, Reload = 15, Zoom = 16, Position = 17, Inspector = 18, Print = 19, Popup = 20, Opacity = 21,
    SkipTaskbar = 22, Progress = 23, Attention = 24, Protect = 25, Background = 26, SetResizable = 27, IgnoreMouse = 28, Parent = 29, Back = 30,
    Forward = 31, Badge = 40, ShowInDock = 41, KeepAwake = 42, Permit = 43,
}

export enum Fact {
    Width = 1, Height = 2, IsMaximized = 3, IsFullscreen = 4, IsVisible = 5, IsFocused = 6, X = 7, Y = 8, IsMinimized = 9, Scale = 10,
    IsDark = 20,
}

export enum Text { Title = 1, Address = 2, Script = 3 }

// Text for C, which ends at a zero byte.
export function c(text: str): CString {
    return CString.from(text) ?? CString.from(&text.replace("\0", ""))!;
}

export function order(window: i64, what: Order, a: i64 = 0, b: i64 = 0): void {
    unsafe { doom_gui_order(window, what as i32, a, b); }
}

export function setText(window: i64, what: Text, text: str): void {
    unsafe { doom_gui_set_text(window, what as i32, c(text).pointer()); }
}

export function fact(window: i64, what: Fact): i64 { return unsafe { doom_gui_fact(window, what as i32) }; }

// Text that a function of C made, which is released here.
export unsafe function take(text: *mut u8): String | null {
    if (text == null) { return null; }
    const found = fromC(text);
    doom_gui_free(text);
    return found;
}
