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
    GUI_REQUEST = 2, // text is an address, a the request for doom_gui_respond
    GUI_CLOSE = 3,   // somebody wants to close the window
    GUI_CLOSED = 4,
    GUI_RESIZED = 5, // to a times b
    GUI_FOCUS = 6,   // a is 1 when the window got it
    GUI_LOADED = 7,
    GUI_WAKE = 8,
    GUI_MENU = 9, // a is the item
    GUI_LINK = 10, // text is an address outside of the program
    GUI_QUIT = 11,
    GUI_FAILED = 12, // text is what went wrong
};

typedef void (*doom_gui_event)(void *context, int32_t kind, int64_t window, int64_t a, int64_t b, const uint8_t *text);

enum doom_gui_flag {
    GUI_RESIZABLE = 1,
    GUI_FRAMELESS = 2,
    GUI_HIDDEN = 4,
    GUI_INSPECTOR = 8,
    GUI_ON_TOP = 16,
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
};

enum doom_gui_fact {
    GUI_WIDTH = 1,
    GUI_HEIGHT = 2,
    GUI_IS_MAXIMIZED = 3,
    GUI_IS_FULLSCREEN = 4,
    GUI_IS_VISIBLE = 5,
    GUI_IS_FOCUSED = 6,
};

enum doom_gui_text { GUI_TITLE = 1, GUI_ADDRESS = 2, GUI_SCRIPT = 3 };

enum doom_gui_dialog_kind { GUI_OPEN_FILE = 1, GUI_OPEN_FILES = 2, GUI_OPEN_DIRECTORY = 3, GUI_SAVE_FILE = 4 };

enum doom_gui_menu_kind { GUI_MENU_CLEAR = 0, GUI_MENU_TITLE = 1, GUI_MENU_ITEM = 2, GUI_MENU_LINE = 3, GUI_MENU_DONE = 4 };

// Keys of menus: a character or 0x100 + n for Fn, and these bits.
enum doom_gui_key { GUI_KEY_MAIN = 1, GUI_KEY_SHIFT = 2, GUI_KEY_ALT = 4 };

// 0 for success, 1 without a screen, and 2 without a web view.
int32_t doom_gui_start(const uint8_t *name, const uint8_t *origin, doom_gui_event event, void *context);
// Another origin whose pages may open in a window, such as a development server.
void doom_gui_allow(const uint8_t *origin);
void doom_gui_run(void);
void doom_gui_stop(void);
void doom_gui_wake(void);

bool doom_gui_open(int64_t window, const uint8_t *title, int32_t width, int32_t height, uint32_t flags, const uint8_t *script);
void doom_gui_order(int64_t window, int32_t order, int64_t a, int64_t b);
int64_t doom_gui_fact(int64_t window, int32_t fact);
void doom_gui_set_text(int64_t window, int32_t what, const uint8_t *text);
void doom_gui_respond(int64_t request, int32_t status, const uint8_t *type, const uint8_t *policy, const uint8_t *bytes, uintptr_t length);

void doom_gui_menu(int32_t kind, const uint8_t *title, int32_t id, int32_t key, int32_t modifiers);
// Paths, one on each line, or NULL. The filter is like "Images|png,jpg|Text|txt".
uint8_t *doom_gui_file_dialog(int64_t window, int32_t kind, const uint8_t *title, const uint8_t *name, const uint8_t *filter);
// 1 for the first button, and 0 for the other one or a closed dialog.
int32_t doom_gui_message(int64_t window, int32_t warning, const uint8_t *title, const uint8_t *text, const uint8_t *yes, const uint8_t *no);
uint8_t *doom_gui_clipboard(void);
void doom_gui_set_clipboard(const uint8_t *text);
bool doom_gui_open_link(const uint8_t *address);
void doom_gui_free(uint8_t *text);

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

#endif
