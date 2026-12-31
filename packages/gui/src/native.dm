// The functions of c/gui.h, which are the same on every system.
import { CString } from "std/c";

export type Listener = extern "C" (*mut void, i32, i64, i64, i64, *const u8) => void;

export extern "C" {
    function doom_gui_start(name: *const u8, origin: *const u8, event: Listener, context: *mut void): i32;
    function doom_gui_allow(origin: *const u8): void;
    function doom_gui_run(): void;
    function doom_gui_stop(): void;
    function doom_gui_wake(): void;
    function doom_gui_open(window: i64, title: *const u8, width: i32, height: i32, flags: u32, script: *const u8): bool;
    function doom_gui_order(window: i64, order: i32, a: i64, b: i64): void;
    function doom_gui_fact(window: i64, fact: i32): i64;
    function doom_gui_set_text(window: i64, what: i32, text: *const u8): void;
    function doom_gui_respond(request: i64, status: i32, type: *const u8, policy: *const u8, bytes: *const u8, length: usize): void;
    function doom_gui_menu(kind: i32, title: *const u8, id: i32, key: i32, modifiers: i32): void;
    function doom_gui_file_dialog(window: i64, kind: i32, title: *const u8, name: *const u8, filter: *const u8): *mut u8;
    function doom_gui_message(window: i64, warning: i32, title: *const u8, text: *const u8, yes: *const u8, no: *const u8): i32;
    function doom_gui_clipboard(): *mut u8;
    function doom_gui_set_clipboard(text: *const u8): void;
    function doom_gui_open_link(address: *const u8): bool;
    function doom_gui_free(text: *mut u8): void;
}

export enum Event {
    Message = 1, Request = 2, Close = 3, Closed = 4, Resized = 5, Focus = 6, Loaded = 7, Wake = 8, Menu = 9, Link = 10, Quit = 11, Failed = 12,
}

export enum Order {
    Show = 1, Hide = 2, Focus = 3, Minimize = 4, Maximize = 5, Restore = 6, Fullscreen = 7, Size = 8, MinSize = 9, MaxSize = 10, Center = 11,
    OnTop = 12, Drag = 13, Destroy = 14, Reload = 15, Zoom = 16, Position = 17, Inspector = 18,
}

export enum Fact { Width = 1, Height = 2, IsMaximized = 3, IsFullscreen = 4, IsVisible = 5, IsFocused = 6 }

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
