// What the three systems have in common. Everything runs on the main thread,
// except for doom_gui_wake. Text is UTF-8 and ends with a zero byte.
#ifndef DOOM_GUI_H
#define DOOM_GUI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum doom_gui_event_kind {
    GUI_MESSAGE = 1, // text from the page
    GUI_REQUEST = 2, // text is an address and the header Range on a second line, a is for doom_gui_respond
    GUI_CLOSE = 3,   // somebody wants to close the window
    GUI_CLOSED = 4,
    GUI_RESIZED = 5, // to a times b
    GUI_FOCUS = 6,   // a is 1 when the window got it
    GUI_LOADED = 7,
    GUI_WAKE = 8,
    GUI_MENU = 9, // a is the item, b the menu
    GUI_LINK = 10, // text is an address outside of the program
    GUI_QUIT = 11,
    GUI_FAILED = 12, // text is what went wrong
    GUI_TRAY = 13,   // a click on the icon next to the clock
    GUI_NOTIFIED = 14, // a is the notification that was clicked
    GUI_SAVED = 15,  // a is the number of doom_gui_save, text is what went wrong
    GUI_SHORTCUT = 16, // a is the number of doom_gui_shortcut
    GUI_DROPPED = 17, // text has a path on each line, at a and b in the page
    GUI_OPENED = 18, // text is an address or path that the system passed on
    GUI_THEME = 19,  // a is 1 when the system is dark
    GUI_MOVED = 20,
};

typedef void (*doom_gui_event)(void *context, int32_t kind, int64_t window, int64_t a, int64_t b, const uint8_t *text);

enum doom_gui_flag {
    GUI_RESIZABLE = 1,
    GUI_FRAMELESS = 2,
    GUI_HIDDEN = 4,
    GUI_INSPECTOR = 8,
    GUI_ON_TOP = 16,
    GUI_TRANSPARENT = 32, // the page decides what is behind it
    GUI_MATERIAL = 64,    // a blurred background where the system has one
    GUI_OVERLAY = 128,    // on macOS, the page is also below the title bar
};

enum doom_gui_order {
    GUI_SHOW = 1,
    GUI_HIDE = 2,
    GUI_FOCUS_WINDOW = 3,
    GUI_MINIMIZE = 4,
    GUI_MAXIMIZE = 5,
    GUI_RESTORE = 6,
    GUI_FULLSCREEN = 7,
    GUI_SIZE = 8,
    GUI_MIN_SIZE = 9,
    GUI_MAX_SIZE = 10,
    GUI_CENTER = 11,
    GUI_SET_ON_TOP = 12,
    GUI_DRAG = 13,
    GUI_DESTROY = 14,
    GUI_RELOAD = 15,
    GUI_ZOOM = 16,
    GUI_POSITION = 17,
    GUI_OPEN_INSPECTOR = 18,
    GUI_PRINT = 19,
    GUI_POPUP = 20,        // the menu GUI_CONTEXT at the mouse
    GUI_OPACITY = 21,      // a in percent
    GUI_SKIP_TASKBAR = 22,
    GUI_PROGRESS = 23,     // a in percent, -1 for none and -2 for unknown
    GUI_ATTENTION = 24,
    GUI_PROTECT = 25,      // keep the window out of pictures of the screen
    GUI_BACKGROUND = 26,   // a is 0xRRGGBB, until the page paints
    GUI_SET_RESIZABLE = 27,
    GUI_IGNORE_MOUSE = 28,
    GUI_PARENT = 29,       // a is the window that this one stays above
    GUI_BACK = 30,
    GUI_FORWARD = 31,
    // These are for the program, with the window 0.
    GUI_BADGE = 40,        // a is the number on the icon
    GUI_SHOW_IN_DOCK = 41,
    GUI_KEEP_AWAKE = 42,
    GUI_PERMIT = 43,       // a has the bits of enum doom_gui_permission
};

enum doom_gui_fact {
    GUI_WIDTH = 1,
    GUI_HEIGHT = 2,
    GUI_IS_MAXIMIZED = 3,
    GUI_IS_FULLSCREEN = 4,
    GUI_IS_VISIBLE = 5,
    GUI_IS_FOCUSED = 6,
    GUI_X = 7,
    GUI_Y = 8,
    GUI_IS_MINIMIZED = 9,
    GUI_SCALE = 10, // in percent
    // With the window 0.
    GUI_IS_DARK = 20,
};

enum doom_gui_permission { GUI_CAMERA = 1, GUI_MICROPHONE = 2, GUI_LOCATION = 4 };
enum doom_gui_save_kind { GUI_PDF = 1, GUI_PICTURE = 2 };
enum doom_gui_path_kind { GUI_OPEN_PATH = 1, GUI_REVEAL = 2, GUI_TRASH = 3 };
enum doom_gui_secret_kind { GUI_SECRET_READ = 1, GUI_SECRET_WRITE = 2, GUI_SECRET_REMOVE = 3 };

enum doom_gui_text { GUI_TITLE = 1, GUI_ADDRESS = 2, GUI_SCRIPT = 3 };

enum doom_gui_dialog_kind { GUI_OPEN_FILE = 1, GUI_OPEN_FILES = 2, GUI_OPEN_DIRECTORY = 3, GUI_SAVE_FILE = 4 };

// A menu is a list of these, and doom_gui_menu shows it after GUI_MENU_DONE.
enum doom_gui_menu_kind {
    GUI_MENU_CLEAR = 0, // id is the menu
    GUI_MENU_TITLE = 1, // begins a menu inside of this one, up to GUI_MENU_END
    GUI_MENU_ITEM = 2,
    GUI_MENU_LINE = 3,
    GUI_MENU_DONE = 4,
    GUI_MENU_END = 5,
    GUI_MENU_ROLE = 6, // id is what the system does itself
};
enum doom_gui_menu_name { GUI_BAR = 0, GUI_CONTEXT = 1, GUI_TRAY_MENU = 2, GUI_MENUS = 3 };
enum doom_gui_role {
    GUI_UNDO = 1, GUI_REDO = 2, GUI_CUT = 3, GUI_COPY = 4, GUI_PASTE = 5, GUI_SELECT_ALL = 6, GUI_ROLE_MINIMIZE = 7, GUI_ROLE_MAXIMIZE = 8,
    GUI_ROLE_FULLSCREEN = 9, GUI_ROLE_CLOSE = 10, GUI_ROLE_QUIT = 11,
};

// Keys: a character, 0x100 + n for Fn, or one of these. The bits come with them.
enum doom_gui_named_key {
    GUI_UP = 0x201, GUI_DOWN, GUI_LEFT, GUI_RIGHT, GUI_ENTER, GUI_ESCAPE, GUI_TAB, GUI_BACKSPACE, GUI_DELETE, GUI_HOME, GUI_END, GUI_PAGE_UP, GUI_PAGE_DOWN,
};
enum doom_gui_key {
    GUI_KEY_MAIN = 1, GUI_KEY_SHIFT = 2, GUI_KEY_ALT = 4,
    GUI_KEY_CONTROL = 8, // also on macOS
    // Of items, not of keys.
    GUI_DISABLED = 16, GUI_CHECKABLE = 32, GUI_CHECKED = 64,
};
#define GUI_HELD 15

// 0 for success, 1 without a screen, and 2 without a web view.
int32_t doom_gui_start(const uint8_t *name, const uint8_t *identifier, const uint8_t *origin, doom_gui_event event, void *context);
// Another origin whose pages may open in a window, such as a development server.
void doom_gui_allow(const uint8_t *origin);
void doom_gui_run(void);
void doom_gui_stop(void);
void doom_gui_wake(void);

bool doom_gui_open(int64_t window, const uint8_t *title, int32_t width, int32_t height, uint32_t flags, const uint8_t *script);
void doom_gui_order(int64_t window, int32_t order, int64_t a, int64_t b);
int64_t doom_gui_fact(int64_t window, int32_t fact);
void doom_gui_set_text(int64_t window, int32_t what, const uint8_t *text);
// The headers are lines with a name, ": ", and a value.
void doom_gui_respond(int64_t request, int32_t status, const uint8_t *headers, const uint8_t *bytes, uintptr_t length);

void doom_gui_menu(int32_t kind, const uint8_t *title, int32_t id, int32_t key, int32_t modifiers);
// Paths, one on each line, or NULL. The filter is like "Images|png,jpg|Text|txt".
uint8_t *doom_gui_file_dialog(int64_t window, int32_t kind, const uint8_t *title, const uint8_t *name, const uint8_t *filter);
// 1 for the first button, and 0 for the other one or a closed dialog.
int32_t doom_gui_message(int64_t window, int32_t warning, const uint8_t *title, const uint8_t *text, const uint8_t *yes, const uint8_t *no);
uint8_t *doom_gui_clipboard(void);
void doom_gui_set_clipboard(const uint8_t *text);
bool doom_gui_open_link(const uint8_t *address);

// The icon next to the clock, as a PNG. Without bytes, it goes away. A template
// is black and transparent, and macOS gives it the color of the menu bar.
bool doom_gui_tray(const uint8_t *bytes, uintptr_t length, const uint8_t *tooltip, bool is_template, bool hears_clicks);
// The number of the notification, or 0 when the system does not show it.
int64_t doom_gui_notify(const uint8_t *title, const uint8_t *text);
// Listen to a key everywhere. The key 0 stops that. False when it is taken.
bool doom_gui_shortcut(int64_t number, int32_t key, int32_t modifiers);
// Write the page to a file, and answer with GUI_SAVED.
void doom_gui_save(int64_t window, int32_t kind, int64_t number, const uint8_t *path);
bool doom_gui_path(int32_t kind, const uint8_t *path);
// "x y width height" of each screen and of its free part, its scale in percent,
// and whether it is the main one, with a line for each.
uint8_t *doom_gui_screens(void);
// A text in the key store of the system. Writing and removing return "" or NULL.
uint8_t *doom_gui_secret(int32_t kind, const uint8_t *service, const uint8_t *account, const uint8_t *value);
// Only for Windows, the others have files: 0 asks whether the program starts when
// the user logs in, 1 sets that, and 2 removes it.
bool doom_gui_at_login(int32_t kind, const uint8_t *name, const uint8_t *command);
// The icon of windows and of the program while it runs, as a PNG.
void doom_gui_icon(const uint8_t *bytes, uintptr_t length);
void doom_gui_free(uint8_t *text);
const uint8_t *doom_gui_processor(void);

// The origins whose pages may fill a window.
#define GUI_ORIGINS 8
typedef struct gui_origins {
    char *items[GUI_ORIGINS];
    int count;
} gui_origins;

static inline char *gui_copy(const char *text) {
    size_t size = strlen(text) + 1;
    char *copy = malloc(size);
    if (copy) memcpy(copy, text, size);
    return copy;
}

static inline void gui_add_origin(gui_origins *own, const char *origin) {
    if (own->count < GUI_ORIGINS) own->items[own->count++] = gui_copy(origin);
}

// "app://localhost" allows "app://localhost/a", but not "app://localhost.example".
static inline bool gui_is_allowed(const gui_origins *own, const char *address) {
    if (!strcmp(address, "about:blank")) return true;
    for (int i = 0; i < own->count; i++) {
        size_t length = strlen(own->items[i]);
        char next = strncmp(address, own->items[i], length) ? 'x' : address[length];
        if (!next || next == '/' || next == '?' || next == '#') return true;
    }
    return false;
}

// Menus are kept as they came, and each system builds its own from them.
typedef struct gui_entry { int32_t kind, id, key, modifiers; char *title; } gui_entry;
typedef struct gui_menu { gui_entry *items; int count; } gui_menu;
static gui_menu menus[GUI_MENUS];
static int menu_name;
static void use_menu(int name);

void doom_gui_menu(int32_t kind, const uint8_t *title, int32_t id, int32_t key, int32_t modifiers) {
    if (kind == GUI_MENU_CLEAR) menu_name = id;
    gui_menu *own = &menus[menu_name];
    if (kind == GUI_MENU_CLEAR) {
        for (int i = 0; i < own->count; i++) free(own->items[i].title);
        own->count = 0;
    } else if (kind == GUI_MENU_DONE) {
        use_menu(menu_name);
    } else {
        gui_entry *more = realloc(own->items, (size_t)(own->count + 1) * sizeof *more);
        if (!more) return;
        own->items = more;
        own->items[own->count++] = (gui_entry){kind, id, key, modifiers, gui_copy((const char *)title)};
    }
}

// The kind of processor that the program was made for.
const uint8_t *doom_gui_processor(void) {
#if defined(__aarch64__) || defined(_M_ARM64)
    return (const uint8_t *)"arm64";
#elif defined(__x86_64__) || defined(_M_X64)
    return (const uint8_t *)"x86_64";
#else
    return (const uint8_t *)"other";
#endif
}

#if !defined(_WIN32)
bool doom_gui_at_login(int32_t kind, const uint8_t *name, const uint8_t *command) {
    (void)kind, (void)name, (void)command;
    return false;
}
#endif

// Whether the bar has an entry with this role.
static inline bool gui_has_role(int role) {
    for (int i = 0; i < menus[GUI_BAR].count; i++) {
        if (menus[GUI_BAR].items[i].kind == GUI_MENU_ROLE && menus[GUI_BAR].items[i].id == role) return true;
    }
    return false;
}

// Calls with the name and the value of each header.
static inline void gui_each_header(const char *headers, void (*use)(void *, const char *, const char *), void *context) {
    char *copy = gui_copy(headers), *line = copy;
    while (line && *line) {
        char *end = strchr(line, '\n'), *value = strstr(line, ": ");
        if (end) *end = 0;
        if (value) {
            *value = 0;
            use(context, line, value + 2);
        }
        line = end ? end + 1 : NULL;
    }
    free(copy);
}

#endif
