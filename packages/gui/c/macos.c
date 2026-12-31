// Windows of macOS with a WKWebView, by way of the Objective-C runtime. The
// frameworks are opened while the program runs, so that it needs no linker flags.
#if defined(__APPLE__)
#include "gui.h"

#pragma clang diagnostic ignored "-Wmultichar"
#include <CoreGraphics/CGGeometry.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <unistd.h>

static void *(*get_class)(const char *);
static SEL (*selector)(const char *);
static void *send_message;
#if defined(__x86_64__)
static void *send_rect;
#else
#define send_rect send_message
#endif
static id (*new_pool)(void);

#define CLASS(name) ((id)get_class(name))
// SEND(result, types of further arguments)(object, name, arguments)
#define SEND(result, ...) ((result(*)(id, SEL, ##__VA_ARGS__))send_message)
#define S(name) selector(name)

static id get(id object, const char *name) { return SEND(id)(object, S(name)); }
static id with(id object, const char *name, id value) { return SEND(id, id)(object, S(name), value); }
static void set_flag(id object, const char *name, bool value) { SEND(void, BOOL)(object, S(name), value); }
static CGRect rect_of(id object, const char *name) { return ((CGRect(*)(id, SEL))send_rect)(object, S(name)); }
static id text_of(const char *text) {
    id made = SEND(id, const char *)(CLASS("NSString"), S("stringWithUTF8String:"), text);
    return made ? made : SEND(id, const char *)(CLASS("NSString"), S("stringWithUTF8String:"), "");
}
static const char *utf8(id text) {
    const char *found = text ? SEND(const char *)(text, S("UTF8String")) : NULL;
    return found ? found : "";
}
static uint8_t *copy_of(id text) { return text ? (uint8_t *)gui_copy(utf8(text)) : NULL; }

typedef struct gui_window {
    int64_t id;
    id window, view;
    int64_t parent;
    struct gui_window *next;
} gui_window;

static gui_window *windows;
static doom_gui_event on_event;
static void *event_context;
static gui_origins origins;
static id app, delegate, app_name;
static bool menu_is_set;
static uint32_t permissions;

static void *function(const char *name) { return dlsym(RTLD_DEFAULT, name); }
static bool responds(id object, const char *name) { return SEND(BOOL, SEL)(object, S("respondsToSelector:"), S(name)); }
static id create(const char *name) { return get(get(CLASS(name), "alloc"), "init"); }
static id data_of(const uint8_t *bytes, uintptr_t length) {
    return SEND(id, const void *, unsigned long)(CLASS("NSData"), S("dataWithBytes:length:"), bytes, length);
}
static id file_of(const char *path) { return with(CLASS("NSURL"), "fileURLWithPath:", text_of(path)); }
static void put(id dictionary, id key, id value) { SEND(void, id, id)(dictionary, S("setObject:forKey:"), value, key); }

static gui_window *find(int64_t id) {
    for (gui_window *own = windows; own; own = own->next) {
        if (own->id == id) return own;
    }
    return NULL;
}
static gui_window *by_window(id window) {
    for (gui_window *own = windows; own; own = own->next) {
        if (own->window == window) return own;
    }
    return NULL;
}
static gui_window *by_view(id view) {
    for (gui_window *own = windows; own; own = own->next) {
        if (own->view == view) return own;
    }
    return NULL;
}
static void tell(int32_t kind, gui_window *own, int64_t a, int64_t b, const char *text) {
    if (own || kind == GUI_WAKE || kind == GUI_MENU || kind == GUI_QUIT || kind >= GUI_TRAY) {
        if (on_event) on_event(event_context, kind, own ? own->id : 0, a, b, (const uint8_t *)(text ? text : ""));
    }
}

// The delegate of the program, its windows, and its web views

static BOOL should_close(id self, SEL name, id window) {
    (void)self, (void)name;
    tell(GUI_CLOSE, by_window(window), 0, 0, NULL);
    return NO;
}
static void did_resize(id self, SEL name, id notification) {
    (void)self, (void)name;
    gui_window *own = by_window(get(notification, "object"));
    if (!own) return;
    CGRect frame = rect_of(own->view, "frame");
    tell(GUI_RESIZED, own, (int64_t)frame.size.width, (int64_t)frame.size.height, NULL);
}
static double main_height(void) {
    return rect_of(SEND(id, unsigned long)(get(CLASS("NSScreen"), "screens"), S("objectAtIndex:"), 0), "frame").size.height;
}
// Places count from the top left corner of the main screen, those of macOS from
// the lower one.
static CGPoint place_of(gui_window *own) {
    CGRect frame = rect_of(own->window, "frame");
    return (CGPoint){frame.origin.x, main_height() - frame.origin.y - frame.size.height};
}
static void did_move(id self, SEL name, id notification) {
    (void)self, (void)name;
    gui_window *own = by_window(get(notification, "object"));
    if (own) tell(GUI_MOVED, own, (int64_t)place_of(own).x, (int64_t)place_of(own).y, NULL);
}
static void did_focus(id self, SEL name, id notification) {
    (void)self, (void)name;
    tell(GUI_FOCUS, by_window(get(notification, "object")), 1, 0, NULL);
}
static void did_blur(id self, SEL name, id notification) {
    (void)self, (void)name;
    tell(GUI_FOCUS, by_window(get(notification, "object")), 0, 0, NULL);
}
static unsigned long should_quit(id self, SEL name, id sender) {
    (void)self, (void)name, (void)sender;
    tell(GUI_QUIT, NULL, 0, 0, NULL);
    return 0;
}
static BOOL did_reopen(id self, SEL name, id sender, BOOL has_windows) {
    (void)self, (void)name, (void)sender;
    if (!has_windows && windows) SEND(void, id)(windows->window, S("makeKeyAndOrderFront:"), NULL);
    return YES;
}
// Addresses of the program and files that belong to it.
static void did_open(id self, SEL name, id sender, id addresses) {
    (void)self, (void)name, (void)sender;
    unsigned long count = SEND(unsigned long)(addresses, S("count"));
    for (unsigned long i = 0; i < count; i++) {
        id address = SEND(id, unsigned long)(addresses, S("objectAtIndex:"), i);
        tell(GUI_OPENED, NULL, 0, 0, utf8(get(address, SEND(BOOL)(address, S("isFileURL")) ? "path" : "absoluteString")));
    }
}
static bool is_dark(void) {
    id style = with(get(CLASS("NSUserDefaults"), "standardUserDefaults"), "stringForKey:", text_of("AppleInterfaceStyle"));
    return !strcmp(utf8(style), "Dark");
}
static void did_change_theme(id self, SEL name, id notification) {
    (void)self, (void)name, (void)notification;
    tell(GUI_THEME, NULL, is_dark(), 0, NULL);
}
// The tag of an item has its number and, above it, its menu.
static void did_choose(id self, SEL name, id item) {
    (void)self, (void)name;
    long tag = SEND(long)(item, S("tag"));
    tell(GUI_MENU, NULL, tag & 0xfffff, tag >> 20, NULL);
}
// Files that are dropped onto a page. The page gets its own event as well.
static BOOL did_drop(id self, SEL name, id drag) {
    id paths = with(get(drag, "draggingPasteboard"), "propertyListForType:", text_of("NSFilenamesPboardType"));
    gui_window *own = by_view(self);
    if (own && paths && SEND(unsigned long)(paths, S("count"))) {
        CGPoint at = SEND(CGPoint)(drag, S("draggingLocation"));
        double height = rect_of(self, "frame").size.height;
        tell(GUI_DROPPED, own, (int64_t)at.x, (int64_t)(height - at.y), utf8(with(paths, "componentsJoinedByString:", text_of("\n"))));
    }
    struct { id object; Class class; } parent = {self, (Class)CLASS("WKWebView")};
    return ((BOOL(*)(void *, SEL, id))function("objc_msgSendSuper"))(&parent, name, drag);
}
static void did_receive(id self, SEL name, id controller, id message) {
    (void)self, (void)name, (void)controller;
    id frame = get(message, "frameInfo"), body = get(message, "body");
    if (!SEND(BOOL)(frame, S("isMainFrame")) || !SEND(BOOL, id)(body, S("isKindOfClass:"), CLASS("NSString"))) return;
    tell(GUI_MESSAGE, by_view(get(message, "webView")), 0, 0, utf8(body));
}
static void did_load(id self, SEL name, id view, id navigation) {
    (void)self, (void)name, (void)navigation;
    tell(GUI_LOADED, by_view(view), 0, 0, NULL);
}
static void did_fail(id self, SEL name, id view, id navigation, id error) {
    (void)self, (void)name, (void)navigation;
    // -999 is a page that was left before it finished.
    if (SEND(long)(error, S("code")) != -999) tell(GUI_FAILED, by_view(view), 0, 0, utf8(get(error, "localizedDescription")));
}
static void did_crash(id self, SEL name, id view) {
    (void)self, (void)name;
    tell(GUI_FAILED, by_view(view), 0, 0, "the process of the page ended");
    SEND(id)(view, S("reload"));
}

// Blocks are structures whose third pointer is the function to call.
typedef struct block {
    void *isa;
    int32_t flags, reserved;
    void (*invoke)(void);
} block;

static void decide(id self, SEL name, id view, id action, block *decision) {
    (void)self, (void)name;
    id frame = get(action, "targetFrame");
    const char *address = utf8(get(get(get(action, "request"), "URL"), "absoluteString"));
    bool is_page = !frame || SEND(BOOL)(frame, S("isMainFrame"));
    bool is_own = gui_is_allowed(&origins, strncmp(address, "blob:", 5) ? address : address + 5) || !strncmp(address, "data:", 5);
    if (is_own && responds(action, "shouldPerformDownload") && SEND(BOOL)(action, S("shouldPerformDownload"))) {
        ((void (*)(block *, long))decision->invoke)(decision, 2);
        return;
    }
    bool is_fine = !is_page || (frame && gui_is_allowed(&origins, address));
    ((void (*)(block *, long))decision->invoke)(decision, is_fine);
    // Other frames get no way to open something outside of the window.
    if (!is_fine) tell(GUI_LINK, by_view(view), 0, 0, address);
}
static void decide_answer(id self, SEL name, id view, id response, block *decision) {
    (void)self, (void)name, (void)view;
    bool shows = SEND(BOOL)(response, S("canShowMIMEType"));
    ((void (*)(block *, long))decision->invoke)(decision, shows ? 1 : get_class("WKDownload") ? 2 : 0);
}
static void became_download(id self, SEL name, id view, id action, id download) {
    (void)name, (void)view, (void)action;
    with(download, "setDelegate:", self);
}
static void place_download(id self, SEL name, id download, id response, id file, block *done) {
    (void)self, (void)name, (void)download, (void)response;
    id panel = get(CLASS("NSSavePanel"), "savePanel"), address = NULL;
    with(panel, "setNameFieldStringValue:", file);
    if (SEND(long)(panel, S("runModal")) == 1) address = get(panel, "URL");
    // The panel asked whether to replace the file, but a download never does.
    if (address) SEND(BOOL, id, id *)(get(CLASS("NSFileManager"), "defaultManager"), S("removeItemAtURL:error:"), address, NULL);
    ((void (*)(block *, id))done->invoke)(done, address);
}
static void decide_capture(id self, SEL name, id view, id origin, id frame, long kind, block *decision) {
    (void)self, (void)name, (void)view, (void)origin;
    uint32_t wanted = kind == 0 ? GUI_CAMERA : kind == 1 ? GUI_MICROPHONE : GUI_CAMERA | GUI_MICROPHONE;
    bool is_fine = SEND(BOOL)(frame, S("isMainFrame")) && (permissions & wanted) == wanted;
    ((void (*)(block *, long))decision->invoke)(decision, is_fine ? 1 : 2);
}
static id open_other(id self, SEL name, id view, id configuration, id action, id features) {
    (void)self, (void)name, (void)view, (void)configuration, (void)action, (void)features;
    // `decide` was already asked and passed the address on.
    return NULL;
}
static long ask(gui_window *own, const char *title, const char *text, const char *yes, const char *no, bool warning, id field) {
    id alert = create("NSAlert");
    with(alert, "setMessageText:", text_of(title));
    with(alert, "setInformativeText:", text_of(text));
    if (warning) SEND(void, long)(alert, S("setAlertStyle:"), 2);
    with(alert, "addButtonWithTitle:", text_of(yes));
    if (no && *no) SEND(void, id)(with(alert, "addButtonWithTitle:", text_of(no)), S("setKeyEquivalent:"), text_of("\033"));
    if (own) SEND(void, id)(own->window, S("makeKeyAndOrderFront:"), NULL);
    if (field) {
        with(alert, "setAccessoryView:", field);
        with(get(alert, "window"), "setInitialFirstResponder:", field);
    }
    long answer = SEND(long)(alert, S("runModal"));
    SEND(void)(alert, S("release"));
    return answer == 1000;
}
static void show_alert(id self, SEL name, id view, id message, id frame, block *done) {
    (void)self, (void)name, (void)frame;
    ask(by_view(view), utf8(app_name), utf8(message), "OK", NULL, false, NULL);
    ((void (*)(block *))done->invoke)(done);
}
static void show_confirm(id self, SEL name, id view, id message, id frame, block *done) {
    (void)self, (void)name, (void)frame;
    ((void (*)(block *, BOOL))done->invoke)(done, ask(by_view(view), utf8(app_name), utf8(message), "OK", "Cancel", false, NULL));
}
static void show_prompt(id self, SEL name, id view, id message, id proposal, id frame, block *done) {
    (void)self, (void)name, (void)frame;
    CGRect area = {{0, 0}, {260, 24}};
    id field = SEND(id, CGRect)(get(CLASS("NSTextField"), "alloc"), S("initWithFrame:"), area);
    if (proposal) with(field, "setStringValue:", proposal);
    bool is_fine = ask(by_view(view), utf8(app_name), utf8(message), "OK", "Cancel", false, field);
    ((void (*)(block *, id))done->invoke)(done, is_fine ? get(field, "stringValue") : NULL);
    SEND(void)(field, S("release"));
}
static void choose_files(id self, SEL name, id view, id parameters, id frame, block *done) {
    (void)self, (void)name, (void)view, (void)frame;
    id panel = get(CLASS("NSOpenPanel"), "openPanel");
    set_flag(panel, "setAllowsMultipleSelection:", SEND(BOOL)(parameters, S("allowsMultipleSelection")));
    set_flag(panel, "setCanChooseDirectories:", SEND(BOOL)(parameters, S("allowsDirectories")));
    long answer = SEND(long)(panel, S("runModal"));
    ((void (*)(block *, id))done->invoke)(done, answer == 1 ? get(panel, "URLs") : NULL);
}

// The files of the program

static id current_request;
static void start_request(id self, SEL name, id view, id task) {
    (void)self, (void)name;
    current_request = task;
    id request = get(task, "request"), range = with(request, "valueForHTTPHeaderField:", text_of("Range"));
    const char *address = utf8(get(get(request, "URL"), "absoluteString")), *part = utf8(range);
    size_t size = strlen(address) + strlen(part) + 2;
    char *both = malloc(size);
    if (both) {
        snprintf(both, size, "%s\n%s", address, part);
        tell(GUI_REQUEST, by_view(view), (int64_t)(intptr_t)task, 0, both);
    }
    free(both);
    current_request = NULL;
}
static void stop_request(id self, SEL name, id view, id task) { (void)self, (void)name, (void)view, (void)task; }

static void add_header(void *headers, const char *name, const char *value) { put(headers, text_of(name), text_of(value)); }

void doom_gui_respond(int64_t request, int32_t status, const uint8_t *lines, const uint8_t *bytes, uintptr_t length) {
    id task = (id)(intptr_t)request;
    if (!task || task != current_request) return;
    id headers = get(CLASS("NSMutableDictionary"), "dictionary");
    char size[32];
    snprintf(size, sizeof size, "%llu", (unsigned long long)length);
    add_header(headers, "Content-Length", size);
    gui_each_header((const char *)lines, add_header, headers);
    id response = SEND(id, id, long, id, id)(get(CLASS("NSHTTPURLResponse"), "alloc"), S("initWithURL:statusCode:HTTPVersion:headerFields:"),
        get(get(task, "request"), "URL"), status, text_of("HTTP/1.1"), headers);
    with(task, "didReceiveResponse:", response);
    with(task, "didReceiveData:", data_of(bytes, length));
    SEND(void)(task, S("didFinish"));
    SEND(void)(response, S("release"));
}

// Menus

static id add_menu(id bar, const char *title) {
    id item = create("NSMenuItem");
    id menu = with(get(CLASS("NSMenu"), "alloc"), "initWithTitle:", text_of(title));
    with(item, "setTitle:", text_of(title));
    with(item, "setSubmenu:", menu);
    with(bar, "addItem:", item);
    SEND(void)(item, S("release"));
    SEND(void)(menu, S("release"));
    return menu;
}
static id add_item(id menu, const char *title, const char *action, const char *key, unsigned long modifiers) {
    id item = SEND(id, id, SEL, id)(menu, S("addItemWithTitle:action:keyEquivalent:"), text_of(title), action ? S(action) : NULL, text_of(key));
    if (modifiers) SEND(void, unsigned long)(item, S("setKeyEquivalentModifierMask:"), modifiers);
    return item;
}
static void add_line(id menu) { with(menu, "addItem:", get(CLASS("NSMenuItem"), "separatorItem")); }

#define COMMAND (1ul << 20)
#define OPTION (1ul << 19)
#define CONTROL (1ul << 18)
#define SHIFT (1ul << 17)

static void begin_menus(id bar) {
    id menu = add_menu(bar, "");
    char title[256];
    snprintf(title, sizeof title, "About %s", utf8(app_name));
    add_item(menu, title, "orderFrontStandardAboutPanel:", "", 0);
    add_line(menu);
    with(app, "setServicesMenu:", add_menu(menu, "Services"));
    add_line(menu);
    snprintf(title, sizeof title, "Hide %s", utf8(app_name));
    add_item(menu, title, "hide:", "h", 0);
    add_item(menu, "Hide Others", "hideOtherApplications:", "h", COMMAND | OPTION);
    add_item(menu, "Show All", "unhideAllApplications:", "", 0);
    add_line(menu);
    snprintf(title, sizeof title, "Quit %s", utf8(app_name));
    add_item(menu, title, "terminate:", "q", 0);
}
// Copying, pasting, and closing work by the keys of menus, so they are there
// unless the program has these menus itself.
static void finish_menus(id bar) {
    id menu;
    if (!gui_has_role(GUI_COPY)) {
        menu = add_menu(bar, "Edit");
        add_item(menu, "Undo", "undo:", "z", 0);
        add_item(menu, "Redo", "redo:", "z", COMMAND | SHIFT);
        add_line(menu);
        add_item(menu, "Cut", "cut:", "x", 0);
        add_item(menu, "Copy", "copy:", "c", 0);
        add_item(menu, "Paste", "paste:", "v", 0);
        add_item(menu, "Select All", "selectAll:", "a", 0);
    }
    if (!gui_has_role(GUI_ROLE_MINIMIZE)) {
        menu = add_menu(bar, "Window");
        add_item(menu, "Minimize", "performMiniaturize:", "m", 0);
        add_item(menu, "Zoom", "performZoom:", "", 0);
        add_item(menu, "Enter Full Screen", "toggleFullScreen:", "f", COMMAND | CONTROL);
        add_line(menu);
        add_item(menu, "Close", "performClose:", "w", 0);
        with(app, "setWindowsMenu:", menu);
    }
    with(app, "setMainMenu:", bar);
    SEND(void)(bar, S("release"));
}

// The character of a key in menus.
static id key_text(int32_t key) {
    static const unsigned short named[] = {0xF700, 0xF701, 0xF702, 0xF703, '\r', 0x1b, '\t', 0x08, 0x7f, 0xF729, 0xF72B, 0xF72C, 0xF72D};
    unsigned short text = (unsigned short)key;
    if (key >= GUI_UP && key <= GUI_PAGE_DOWN) text = named[key - GUI_UP];
    else if (key >= 0x100) text = (unsigned short)(0xF703 + key - 0x100);
    else if (key >= 'A' && key <= 'Z') text = (unsigned short)(key + 32);
    return SEND(id, const unsigned short *, unsigned long)(CLASS("NSString"), S("stringWithCharacters:length:"), &text, key ? 1 : 0);
}
static void fill_menu(id menu, int name, int *at) {
    static const char *const roles[] = {"", "undo:", "redo:", "cut:", "copy:", "paste:", "selectAll:", "performMiniaturize:", "performZoom:",
        "toggleFullScreen:", "performClose:", "terminate:"};
    while (*at < menus[name].count) {
        const gui_entry *entry = &menus[name].items[(*at)++];
        if (entry->kind == GUI_MENU_END) return;
        if (entry->kind == GUI_MENU_LINE) {
            add_line(menu);
            continue;
        }
        if (entry->kind == GUI_MENU_TITLE) {
            fill_menu(add_menu(menu, entry->title), name, at);
            continue;
        }
        bool is_role = entry->kind == GUI_MENU_ROLE;
        // Without something to do, an item is gray.
        const char *action = entry->modifiers & GUI_DISABLED ? NULL : is_role ? roles[entry->id] : "doomChoose:";
        id item = add_item(menu, entry->title, action, "", 0);
        with(item, "setKeyEquivalent:", key_text(entry->key));
        SEND(void, unsigned long)(item, S("setKeyEquivalentModifierMask:"),
            (entry->modifiers & GUI_KEY_MAIN ? COMMAND : 0) | (entry->modifiers & GUI_KEY_SHIFT ? SHIFT : 0)
                | (entry->modifiers & GUI_KEY_ALT ? OPTION : 0) | (entry->modifiers & GUI_KEY_CONTROL ? CONTROL : 0));
        if (is_role) continue;
        with(item, "setTarget:", delegate);
        SEND(void, long)(item, S("setTag:"), entry->id | (long)name << 20);
        if (entry->modifiers & GUI_CHECKED) SEND(void, long)(item, S("setState:"), 1);
    }
}

static id tray, tray_menu;
static bool tray_hears;
static void show_tray(void) {
    if (tray) with(tray, "setMenu:", tray_hears ? NULL : tray_menu);
}
static void use_menu(int name) {
    int at = 0;
    if (name == GUI_CONTEXT) return;
    id menu = create("NSMenu");
    if (name == GUI_BAR) {
        menu_is_set = true;
        begin_menus(menu);
        fill_menu(menu, name, &at);
        finish_menus(menu);
        return;
    }
    fill_menu(menu, name, &at);
    if (tray_menu) SEND(void)(tray_menu, S("release"));
    tray_menu = menu;
    show_tray();
}
static void pop_up(void) {
    int at = 0;
    id menu = create("NSMenu");
    fill_menu(menu, GUI_CONTEXT, &at);
    CGPoint mouse = SEND(CGPoint)(CLASS("NSEvent"), S("mouseLocation"));
    SEND(BOOL, id, CGPoint, id)(menu, S("popUpMenuPositioningItem:atLocation:inView:"), NULL, mouse, NULL);
    SEND(void)(menu, S("release"));
}

// The icon next to the clock

static void did_click_tray(id self, SEL name, id sender) {
    (void)self, (void)name, (void)sender;
    id event = get(app, "currentEvent");
    unsigned long kind = event ? SEND(unsigned long)(event, S("type")) : 0, held = event ? SEND(unsigned long)(event, S("modifierFlags")) : 0;
    if (tray_menu && (kind == 4 || held & CONTROL)) {
        with(tray, "setMenu:", tray_menu);
        SEND(void, id)(get(tray, "button"), S("performClick:"), NULL);
        with(tray, "setMenu:", NULL);
    } else {
        tell(GUI_TRAY, NULL, 0, 0, NULL);
    }
}
static id image_of(const uint8_t *bytes, uintptr_t length) {
    return get(with(get(CLASS("NSImage"), "alloc"), "initWithData:", data_of(bytes, length)), "autorelease");
}
bool doom_gui_tray(const uint8_t *bytes, uintptr_t length, const uint8_t *tooltip, bool is_template, bool hears_clicks) {
    id bar = get(CLASS("NSStatusBar"), "systemStatusBar");
    if (!length) {
        if (tray) {
            with(bar, "removeStatusItem:", tray);
            SEND(void)(tray, S("release"));
        }
        tray = NULL;
        return true;
    }
    id image = image_of(bytes, length);
    if (!image) return false;
    if (!tray) tray = get(SEND(id, double)(bar, S("statusItemWithLength:"), -1), "retain");
    id button = get(tray, "button");
    CGSize size = SEND(CGSize)(image, S("size"));
    // The bar has a height for its icons, and they keep their shape.
    CGSize fitting = {size.height > 0 ? size.width * 18 / size.height : 18, 18};
    SEND(void, CGSize)(image, S("setSize:"), fitting);
    set_flag(image, "setTemplate:", is_template);
    with(button, "setImage:", image);
    with(button, "setToolTip:", text_of((const char *)tooltip));
    with(button, "setTarget:", delegate);
    SEND(void, SEL)(button, S("setAction:"), S("doomTray:"));
    SEND(long, unsigned long)(button, S("sendActionOn:"), 1ul << 2 | 1ul << 4);
    tray_hears = hears_clicks;
    show_tray();
    return true;
}

// Notifications

static int64_t last_notification;
static id notification_center(void) {
    // Only programs in a bundle have one, and it stops all others.
    if (!get(get(CLASS("NSBundle"), "mainBundle"), "bundleIdentifier")) return NULL;
    static bool is_open;
    if (!is_open) is_open = dlopen("/System/Library/Frameworks/UserNotifications.framework/UserNotifications", RTLD_NOW | RTLD_GLOBAL) != NULL;
    return is_open ? get(CLASS("UNUserNotificationCenter"), "currentNotificationCenter") : NULL;
}
static void tell_notified(void *number) { tell(GUI_NOTIFIED, NULL, (int64_t)(intptr_t)number, 0, NULL); }
static void did_notify(id self, SEL name, id center, id answer, block *done) {
    (void)self, (void)name, (void)center;
    int process = 0;
    long long number = 0;
    // Those of an earlier run have no function anymore.
    sscanf(utf8(get(get(get(answer, "notification"), "request"), "identifier")), "%d-%lld", &process, &number);
    dispatch_async_f(dispatch_get_main_queue(), (void *)(intptr_t)(process == getpid() ? number : 0), tell_notified);
    ((void (*)(block *))done->invoke)(done);
}
static void will_notify(id self, SEL name, id center, id notification, block *done) {
    (void)self, (void)name, (void)center, (void)notification;
    ((void (*)(block *, unsigned long))done->invoke)(done, 2 | 8 | 16);
}
// The texts are arguments of the script, so nothing in them is run.
static void notify_by_script(id title, id text) {
    const char *lines[] = {"on run texts", "display notification (item 2 of texts) with title (item 1 of texts)", "end run"};
    id arguments = get(CLASS("NSMutableArray"), "array");
    for (int i = 0; i < 3; i++) {
        with(arguments, "addObject:", text_of("-e"));
        with(arguments, "addObject:", text_of(lines[i]));
    }
    with(arguments, "addObject:", text_of("--"));
    with(arguments, "addObject:", title);
    with(arguments, "addObject:", text);
    id task = create("NSTask");
    with(task, "setExecutableURL:", file_of("/usr/bin/osascript"));
    with(task, "setArguments:", arguments);
    SEND(BOOL, id *)(task, S("launchAndReturnError:"), NULL);
    get(task, "autorelease");
}
int64_t doom_gui_notify(const uint8_t *title, const uint8_t *text) {
    int64_t number = ++last_notification;
    id center = notification_center(), first = text_of((const char *)title), second = text_of((const char *)text);
    if (!center) {
        notify_by_script(first, second);
        return number;
    }
    char name[64];
    snprintf(name, sizeof name, "%d-%lld", getpid(), (long long)number);
    id content = create("UNMutableNotificationContent");
    with(content, "setTitle:", first);
    with(content, "setBody:", second);
    with(content, "setSound:", get(CLASS("UNNotificationSound"), "defaultSound"));
    id request = get(SEND(id, id, id, id)(CLASS("UNNotificationRequest"), S("requestWithIdentifier:content:trigger:"), text_of(name), content, NULL), "retain");
    SEND(void)(content, S("release"));
    SEND(void, unsigned long, id)(center, S("requestAuthorizationWithOptions:completionHandler:"), 2 | 4, (id)^(BOOL is_fine, id error) {
        (void)error;
        if (is_fine) SEND(void, id, id)(center, S("addNotificationRequest:withCompletionHandler:"), request, NULL);
        SEND(void)(request, S("release"));
    });
    return number;
}

// Keys for the whole system

typedef struct hot_key { uint32_t signature, number; } hot_key;
typedef struct shortcut { int64_t number; void *key; struct shortcut *next; } shortcut;
static shortcut *shortcuts;
static int32_t pressed_hot_key(void *next, void *event, void *context) {
    (void)next, (void)context;
    hot_key key = {0, 0};
    int32_t (*read)(void *, uint32_t, uint32_t, uint32_t *, unsigned long, unsigned long *, void *) = function("GetEventParameter");
    if (!read(event, '----', 'hkid', NULL, sizeof key, NULL, &key)) tell(GUI_SHORTCUT, NULL, key.number, 0, NULL);
    return 0;
}
static int key_code(int32_t key) {
    static const char places[] = "ASDFHGZXCV\1BQWERYT123465=97-80]OU[IP\2LJ'K;\\,/NM.\3 `";
    static const uint8_t functions[] = {122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90};
    static const uint8_t named[] = {126, 125, 123, 124, 36, 53, 48, 51, 117, 115, 119, 116, 121};
    if (key >= GUI_UP && key <= GUI_PAGE_DOWN) return named[key - GUI_UP];
    if (key > 0x100) return key - 0x101 < (int32_t)sizeof functions ? functions[key - 0x101] : -1;
    const char *found = key > 3 ? strchr(places, key) : NULL;
    return found ? (int)(found - places) : -1;
}
bool doom_gui_shortcut(int64_t number, int32_t key, int32_t modifiers) {
    static bool is_ready;
    if (!is_ready) {
        if (!dlopen("/System/Library/Frameworks/Carbon.framework/Carbon", RTLD_NOW | RTLD_GLOBAL)) return false;
        uint32_t kind[2] = {'keyb', 5};
        void *(*target)(void) = function("GetApplicationEventTarget");
        int32_t (*install)(void *, void *, unsigned long, const void *, void *, void *) = function("InstallEventHandler");
        is_ready = !install(target(), (void *)pressed_hot_key, 1, kind, NULL, NULL);
    }
    if (!is_ready) return false;
    for (shortcut **at = &shortcuts; *at; at = &(*at)->next) {
        if ((*at)->number != number) continue;
        shortcut *old = *at;
        ((int32_t(*)(void *))function("UnregisterEventHotKey"))(old->key);
        *at = old->next;
        free(old);
        break;
    }
    if (!key) return true;
    int code = key_code(key);
    shortcut *own = code < 0 ? NULL : calloc(1, sizeof *own);
    if (!own) return false;
    uint32_t held = (modifiers & GUI_KEY_MAIN ? 0x100 : 0) | (modifiers & GUI_KEY_SHIFT ? 0x200 : 0) | (modifiers & GUI_KEY_ALT ? 0x800 : 0)
        | (modifiers & GUI_KEY_CONTROL ? 0x1000 : 0);
    hot_key name = {'doom', (uint32_t)number};
    int32_t (*add)(uint32_t, uint32_t, hot_key, void *, uint32_t, void **) = function("RegisterEventHotKey");
    void *(*target)(void) = function("GetApplicationEventTarget");
    if (add((uint32_t)code, held, name, target(), 0, &own->key)) {
        free(own);
        return false;
    }
    own->number = number;
    own->next = shortcuts;
    shortcuts = own;
    return true;
}

// Printing and pictures

typedef struct save_task { int64_t window, number; bool saves; } save_task;
static void did_print(id self, SEL name, id operation, BOOL is_fine, void *context) {
    (void)self, (void)name, (void)operation;
    save_task *task = context;
    if (task->saves) tell(GUI_SAVED, NULL, task->number, 0, is_fine ? NULL : "the page was not written");
    free(task);
}
static id constant(const char *name) {
    id *found = function(name);
    return found ? *found : NULL;
}
static void print(gui_window *own, const char *path, int64_t number) {
    save_task *task = calloc(1, sizeof *task);
    if (!task) return;
    *task = (save_task){own->id, number, path != NULL};
    id info = get(get(get(CLASS("NSPrintInfo"), "sharedPrintInfo"), "copy"), "autorelease");
    if (path) {
        with(info, "setJobDisposition:", constant("NSPrintSaveJob"));
        put(get(info, "dictionary"), constant("NSPrintJobSavingURL"), file_of(path));
    }
    CGSize paper = SEND(CGSize)(info, S("paperSize"));
    id operation = with(own->view, "printOperationWithPrintInfo:", info);
    // It prints nothing when its view has no size.
    CGRect frame = {{0, 0}, paper};
    SEND(void, CGRect)(get(operation, "view"), S("setFrame:"), frame);
    set_flag(operation, "setShowsPrintPanel:", !path);
    set_flag(operation, "setShowsProgressPanel:", !path);
    SEND(void, id, id, SEL, void *)(operation, S("runOperationModalForWindow:delegate:didRunSelector:contextInfo:"), own->window, delegate,
        S("doomPrinted:success:context:"), task);
}
void doom_gui_save(int64_t window, int32_t kind, int64_t number, const uint8_t *path) {
    gui_window *own = find(window);
    if (!own) {
        tell(GUI_SAVED, NULL, number, 0, "the window is closed");
    } else if (kind == GUI_PDF) {
        print(own, (const char *)path, number);
    } else {
        id file = get(text_of((const char *)path), "retain");
        SEND(void, id, id)(own->view, S("takeSnapshotWithConfiguration:completionHandler:"), NULL, (id)^(id image, id error) {
            id bitmap = image ? with(CLASS("NSBitmapImageRep"), "imageRepWithData:", get(image, "TIFFRepresentation")) : NULL;
            id empty = get(CLASS("NSDictionary"), "dictionary");
            id bytes = bitmap ? SEND(id, unsigned long, id)(bitmap, S("representationUsingType:properties:"), 4, empty) : NULL;
            bool is_fine = bytes && SEND(BOOL, id, BOOL)(bytes, S("writeToFile:atomically:"), file, YES);
            tell(GUI_SAVED, NULL, number, 0, is_fine ? NULL : error ? utf8(get(error, "localizedDescription")) : "the file could not be written");
            SEND(void)(file, S("release"));
        });
    }
}

// The program

static void add_method(Class class, const char *name, void *function, const char *types) {
    static BOOL (*add)(Class, SEL, IMP, const char *);
    if (!add) add = dlsym(RTLD_DEFAULT, "class_addMethod");
    add(class, S(name), (IMP)function, types);
}

int32_t doom_gui_start(const uint8_t *name, const uint8_t *identifier, const uint8_t *origin, doom_gui_event event, void *context) {
    (void)identifier;
    if (!pthread_main_np()) return 1;
    void *runtime = dlopen("/usr/lib/libobjc.A.dylib", RTLD_NOW | RTLD_GLOBAL);
    if (!runtime || !dlopen("/System/Library/Frameworks/AppKit.framework/AppKit", RTLD_NOW | RTLD_GLOBAL)
        || !dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW | RTLD_GLOBAL)) return 2;
    get_class = dlsym(runtime, "objc_getClass");
    selector = dlsym(runtime, "sel_registerName");
    send_message = dlsym(runtime, "objc_msgSend");
#if defined(__x86_64__)
    send_rect = dlsym(runtime, "objc_msgSend_stret");
#endif
    new_pool = dlsym(runtime, "objc_autoreleasePoolPush");
    Class (*make_class)(Class, const char *, size_t) = dlsym(runtime, "objc_allocateClassPair");
    void (*register_class)(Class) = dlsym(runtime, "objc_registerClassPair");
    // For what is created before the program runs. Later, every event has a pool.
    new_pool();
    on_event = event;
    event_context = context;
    gui_add_origin(&origins, (const char *)origin);
    app = get(CLASS("NSApplication"), "sharedApplication");
    if (!app) return 1;
    app_name = get(text_of((const char *)name), "retain");
    // The name in the first menu, also without a bundle.
    id info = get(get(CLASS("NSProcessInfo"), "processInfo"), "self");
    with(info, "setProcessName:", app_name);
    SEND(BOOL, long)(app, S("setActivationPolicy:"), 0);

    Class class = make_class((Class)CLASS("NSObject"), "DoomGuiDelegate", 0);
    add_method(class, "windowShouldClose:", should_close, "c@:@");
    add_method(class, "windowDidResize:", did_resize, "v@:@");
    add_method(class, "windowDidMove:", did_move, "v@:@");
    add_method(class, "windowDidBecomeKey:", did_focus, "v@:@");
    add_method(class, "windowDidResignKey:", did_blur, "v@:@");
    add_method(class, "applicationShouldTerminate:", should_quit, "Q@:@");
    add_method(class, "applicationShouldHandleReopen:hasVisibleWindows:", did_reopen, "c@:@c");
    add_method(class, "application:openURLs:", did_open, "v@:@@");
    add_method(class, "doomChoose:", did_choose, "v@:@");
    add_method(class, "doomTray:", did_click_tray, "v@:@");
    add_method(class, "doomTheme:", did_change_theme, "v@:@");
    add_method(class, "doomPrinted:success:context:", did_print, "v@:@c^v");
    add_method(class, "userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:", did_notify, "v@:@@@?");
    add_method(class, "userNotificationCenter:willPresentNotification:withCompletionHandler:", will_notify, "v@:@@@?");
    add_method(class, "webView:decidePolicyForNavigationResponse:decisionHandler:", decide_answer, "v@:@@@?");
    add_method(class, "webView:navigationAction:didBecomeDownload:", became_download, "v@:@@@");
    add_method(class, "webView:navigationResponse:didBecomeDownload:", became_download, "v@:@@@");
    add_method(class, "download:decideDestinationUsingResponse:suggestedFilename:completionHandler:", place_download, "v@:@@@@?");
    add_method(class, "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:", decide_capture, "v@:@@@q@?");
    add_method(class, "webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:", show_prompt, "v@:@@@@@?");
    add_method(class, "userContentController:didReceiveScriptMessage:", did_receive, "v@:@@");
    add_method(class, "webView:didFinishNavigation:", did_load, "v@:@@");
    add_method(class, "webView:didFailNavigation:withError:", did_fail, "v@:@@@");
    add_method(class, "webView:didFailProvisionalNavigation:withError:", did_fail, "v@:@@@");
    add_method(class, "webViewWebContentProcessDidTerminate:", did_crash, "v@:@");
    add_method(class, "webView:decidePolicyForNavigationAction:decisionHandler:", decide, "v@:@@@?");
    add_method(class, "webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:", open_other, "@@:@@@@");
    add_method(class, "webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:", show_alert, "v@:@@@@?");
    add_method(class, "webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:", show_confirm, "v@:@@@@?");
    add_method(class, "webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:", choose_files, "v@:@@@@?");
    add_method(class, "webView:startURLSchemeTask:", start_request, "v@:@@");
    add_method(class, "webView:stopURLSchemeTask:", stop_request, "v@:@@");
    register_class(class);
    delegate = get(get((id)class, "alloc"), "init");
    with(app, "setDelegate:", delegate);
    Class view = make_class((Class)CLASS("WKWebView"), "DoomGuiView", 0);
    add_method(view, "performDragOperation:", did_drop, "c@:@");
    register_class(view);
    SEND(void, id, SEL, id, id)(get(CLASS("NSDistributedNotificationCenter"), "defaultCenter"), S("addObserver:selector:name:object:"), delegate,
        S("doomTheme:"), text_of("AppleInterfaceThemeChangedNotification"), NULL);
    // Before the program runs, for a click that starts it.
    id center = notification_center();
    if (center) with(center, "setDelegate:", delegate);
    return 0;
}

void doom_gui_allow(const uint8_t *origin) { gui_add_origin(&origins, (const char *)origin); }

void doom_gui_run(void) {
    if (!menu_is_set) use_menu(GUI_BAR);
    SEND(void, BOOL)(app, S("activateIgnoringOtherApps:"), YES);
    SEND(void)(app, S("run"));
}

void doom_gui_stop(void) {
    with(app, "stop:", NULL);
    // The loop only looks at `stop:` after an event.
    CGPoint place = {0, 0};
    id event = SEND(id, unsigned long, CGPoint, unsigned long, double, long, id, short, long, long)(CLASS("NSEvent"),
        S("otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:"), 15, place, 0, 0, 0, NULL, 0, 0, 0);
    SEND(void, id, BOOL)(app, S("postEvent:atStart:"), event, YES);
}

static void woken(void *context) {
    (void)context;
    if (on_event) tell(GUI_WAKE, NULL, 0, 0, NULL);
}
void doom_gui_wake(void) { dispatch_async_f(dispatch_get_main_queue(), NULL, woken); }

// Windows

// The page shows what is behind it where it paints nothing.
static void let_through(id view) {
    id no = SEND(id, BOOL)(CLASS("NSNumber"), S("numberWithBool:"), NO);
    SEND(void, id, id)(view, S("setValue:forKey:"), no, text_of("drawsBackground"));
}

bool doom_gui_open(int64_t number, const uint8_t *title, int32_t width, int32_t height, uint32_t flags, const uint8_t *script) {
    gui_window *own = calloc(1, sizeof *own);
    if (!own) return false;
    CGRect frame = {{0, 0}, {width, height}};
    unsigned long style = 1 | 2 | 4 | (flags & GUI_RESIZABLE ? 8 : 0) | (flags & (GUI_FRAMELESS | GUI_OVERLAY) ? 1ul << 15 : 0);
    own->id = number;
    own->window = SEND(id, CGRect, unsigned long, unsigned long, BOOL)(get(CLASS("NSWindow"), "alloc"),
        S("initWithContentRect:styleMask:backing:defer:"), frame, style, 2, NO);
    set_flag(own->window, "setReleasedWhenClosed:", false);
    if (flags & (GUI_FRAMELESS | GUI_OVERLAY)) {
        set_flag(own->window, "setTitlebarAppearsTransparent:", true);
        SEND(void, long)(own->window, S("setTitleVisibility:"), 1);
        for (long button = 0; flags & GUI_FRAMELESS && button < 3; button++) set_flag(SEND(id, long)(own->window, S("standardWindowButton:"), button), "setHidden:", true);
    }

    id configuration = get(get(CLASS("WKWebViewConfiguration"), "alloc"), "init");
    id controller = get(configuration, "userContentController");
    SEND(void, id, id)(controller, S("addScriptMessageHandler:name:"), delegate, text_of("doom"));
    id code = SEND(id, id, long, BOOL)(get(CLASS("WKUserScript"), "alloc"), S("initWithSource:injectionTime:forMainFrameOnly:"),
        text_of((const char *)script), 0, YES);
    with(controller, "addUserScript:", code);
    SEND(void, id, id)(configuration, S("setURLSchemeHandler:forURLScheme:"), delegate, text_of("app"));
    id preferences = get(configuration, "preferences"), yes = SEND(id, BOOL)(CLASS("NSNumber"), S("numberWithBool:"), YES);
    if (flags & GUI_INSPECTOR) SEND(void, id, id)(preferences, S("setValue:forKey:"), yes, text_of("developerExtrasEnabled"));
    own->view = SEND(id, CGRect, id)(get(CLASS("DoomGuiView"), "alloc"), S("initWithFrame:configuration:"), frame, configuration);
    if (flags & GUI_INSPECTOR && SEND(BOOL, SEL)(own->view, S("respondsToSelector:"), S("setInspectable:"))) {
        set_flag(own->view, "setInspectable:", true);
    }
    with(own->view, "setNavigationDelegate:", delegate);
    with(own->view, "setUIDelegate:", delegate);
    SEND(void, unsigned long)(own->view, S("setAutoresizingMask:"), 2 | 16);
    if (flags & (GUI_TRANSPARENT | GUI_MATERIAL)) let_through(own->view);
    if (flags & GUI_TRANSPARENT) {
        set_flag(own->window, "setOpaque:", false);
        with(own->window, "setBackgroundColor:", get(CLASS("NSColor"), "clearColor"));
    }
    if (flags & GUI_MATERIAL) {
        id glass = SEND(id, CGRect)(get(CLASS("NSVisualEffectView"), "alloc"), S("initWithFrame:"), frame);
        SEND(void, long)(glass, S("setMaterial:"), 21);
        with(glass, "addSubview:", own->view);
        with(own->window, "setContentView:", glass);
        SEND(void)(glass, S("release"));
    } else {
        with(own->window, "setContentView:", own->view);
    }
    with(own->window, "setTitle:", text_of((const char *)title));
    SEND(void)(code, S("release"));
    SEND(void)(configuration, S("release"));
    own->next = windows;
    windows = own;
    SEND(void)(own->window, S("center"));
    with(own->window, "setDelegate:", delegate);
    if (flags & GUI_ON_TOP) doom_gui_order(number, GUI_SET_ON_TOP, 1, 0);
    if (!(flags & GUI_HIDDEN)) doom_gui_order(number, GUI_SHOW, 0, 0);
    return true;
}

static void destroy(gui_window *own) {
    for (gui_window **at = &windows; *at; at = &(*at)->next) {
        if (*at == own) {
            *at = own->next;
            break;
        }
    }
    id controller = get(get(own->view, "configuration"), "userContentController");
    with(controller, "removeScriptMessageHandlerForName:", text_of("doom"));
    with(own->view, "setNavigationDelegate:", NULL);
    with(own->view, "setUIDelegate:", NULL);
    with(own->window, "setDelegate:", NULL);
    SEND(void)(own->view, S("stopLoading"));
    SEND(void)(own->window, S("close"));
    // An event of this window can still be on its way through the system.
    get(own->view, "autorelease");
    get(own->window, "autorelease");
    int64_t number = own->id;
    free(own);
    on_event(event_context, GUI_CLOSED, number, 0, 0, (const uint8_t *)"");
}

static bool is_fullscreen(gui_window *own) { return SEND(unsigned long)(own->window, S("styleMask")) & 1ul << 14; }

static void attach(gui_window *own) {
    gui_window *parent = find(own->parent);
    if (parent && !get(own->window, "parentWindow")) SEND(void, id, long)(parent->window, S("addChildWindow:ordered:"), own->window, 1);
}
static void add_behavior(gui_window *own, unsigned long more) {
    SEND(void, unsigned long)(own->window, S("setCollectionBehavior:"), SEND(unsigned long)(own->window, S("collectionBehavior")) | more);
}

// The icon in the dock with a bar on it.
static void show_progress(int64_t percent) {
    id tile = get(app, "dockTile");
    if (percent == -1) {
        with(tile, "setContentView:", NULL);
    } else {
        CGRect whole = {{0, 0}, SEND(CGSize)(tile, S("size"))}, low = {{8, 6}, {whole.size.width - 16, 16}};
        id picture = SEND(id, CGRect)(get(CLASS("NSImageView"), "alloc"), S("initWithFrame:"), whole);
        id bar = SEND(id, CGRect)(get(CLASS("NSProgressIndicator"), "alloc"), S("initWithFrame:"), low);
        with(picture, "setImage:", get(app, "applicationIconImage"));
        set_flag(bar, "setIndeterminate:", percent < 0);
        SEND(void, double)(bar, S("setDoubleValue:"), (double)percent);
        with(picture, "addSubview:", bar);
        with(tile, "setContentView:", picture);
        SEND(void)(bar, S("release"));
        SEND(void)(picture, S("release"));
    }
    SEND(void)(tile, S("display"));
}

static void order_program(int32_t order, int64_t a) {
    static id activity;
    if (order == GUI_BADGE) {
        char text[24];
        snprintf(text, sizeof text, "%lld", (long long)a);
        with(get(app, "dockTile"), "setBadgeLabel:", a ? text_of(text) : NULL);
    } else if (order == GUI_SHOW_IN_DOCK) {
        SEND(BOOL, long)(app, S("setActivationPolicy:"), a ? 0 : 1);
    } else if (order == GUI_PERMIT) {
        permissions = (uint32_t)a;
    } else if (order == GUI_KEEP_AWAKE && (a != 0) != (activity != NULL)) {
        id process = get(CLASS("NSProcessInfo"), "processInfo");
        if (a) {
            unsigned long long options = 1ull << 40 | 1ull << 20;
            activity = get(SEND(id, unsigned long long, id)(process, S("beginActivityWithOptions:reason:"), options, app_name), "retain");
        } else {
            with(process, "endActivity:", activity);
            SEND(void)(activity, S("release"));
            activity = NULL;
        }
    }
}

void doom_gui_order(int64_t number, int32_t order, int64_t a, int64_t b) {
    if (!number) order_program(order, a);
    gui_window *own = find(number);
    if (!own) return;
    CGSize size = {(double)a, (double)b};
    switch (order) {
    case GUI_SHOW:
    case GUI_FOCUS_WINDOW:
        attach(own);
        SEND(void, id)(own->window, S("makeKeyAndOrderFront:"), NULL);
        if (order == GUI_FOCUS_WINDOW) set_flag(app, "activateIgnoringOtherApps:", true);
        break;
    case GUI_HIDE: with(own->window, "orderOut:", NULL); break;
    case GUI_MINIMIZE: with(own->window, "miniaturize:", NULL); break;
    case GUI_MAXIMIZE:
        if (!SEND(BOOL)(own->window, S("isZoomed"))) with(own->window, "zoom:", NULL);
        break;
    case GUI_RESTORE:
        if (SEND(BOOL)(own->window, S("isMiniaturized"))) with(own->window, "deminiaturize:", NULL);
        else if (is_fullscreen(own)) with(own->window, "toggleFullScreen:", NULL);
        else if (SEND(BOOL)(own->window, S("isZoomed"))) with(own->window, "zoom:", NULL);
        break;
    case GUI_FULLSCREEN:
        if (is_fullscreen(own) != (a != 0)) {
            add_behavior(own, 1ul << 7);
            with(own->window, "toggleFullScreen:", NULL);
        }
        break;
    case GUI_SIZE: SEND(void, CGSize)(own->window, S("setContentSize:"), size); break;
    case GUI_MIN_SIZE: SEND(void, CGSize)(own->window, S("setContentMinSize:"), size); break;
    case GUI_MAX_SIZE: SEND(void, CGSize)(own->window, S("setContentMaxSize:"), size); break;
    case GUI_CENTER: SEND(void)(own->window, S("center")); break;
    case GUI_POSITION: {
        CGPoint corner = {(double)a, main_height() - (double)b};
        SEND(void, CGPoint)(own->window, S("setFrameTopLeftPoint:"), corner);
        break;
    }
    case GUI_SET_ON_TOP: SEND(void, long)(own->window, S("setLevel:"), a ? 3 : 0); break;
    case GUI_DRAG: {
        id event = get(app, "currentEvent");
        if (event) with(own->window, "performWindowDragWithEvent:", event);
        break;
    }
    case GUI_DESTROY: destroy(own); break;
    case GUI_RELOAD: get(own->view, "reload"); break;
    case GUI_ZOOM:
        if (SEND(BOOL, SEL)(own->view, S("respondsToSelector:"), S("setPageZoom:"))) SEND(void, double)(own->view, S("setPageZoom:"), (double)a / 100);
        break;
    case GUI_OPEN_INSPECTOR: {
        id inspector = SEND(BOOL, SEL)(own->view, S("respondsToSelector:"), S("_inspector")) ? get(own->view, "_inspector") : NULL;
        if (inspector) SEND(void)(inspector, S("show"));
        break;
    }
    case GUI_PRINT: print(own, NULL, 0); break;
    case GUI_POPUP: pop_up(); break;
    case GUI_OPACITY: SEND(void, double)(own->window, S("setAlphaValue:"), (double)a / 100); break;
    case GUI_SKIP_TASKBAR:
        if (a) add_behavior(own, 1ul << 3 | 1ul << 6);
        set_flag(own->window, "setExcludedFromWindowsMenu:", a != 0);
        break;
    case GUI_PROGRESS: show_progress(a); break;
    case GUI_ATTENTION: SEND(long, unsigned long)(app, S("requestUserAttention:"), 10); break;
    case GUI_PROTECT: SEND(void, unsigned long)(own->window, S("setSharingType:"), a ? 0 : 1); break;
    case GUI_BACKGROUND: {
        double red = (double)(a >> 16 & 255) / 255, green = (double)(a >> 8 & 255) / 255, blue = (double)(a & 255) / 255;
        id color = SEND(id, double, double, double, double)(CLASS("NSColor"), S("colorWithSRGBRed:green:blue:alpha:"), red, green, blue, 1);
        with(own->window, "setBackgroundColor:", color);
        let_through(own->view);
        break;
    }
    case GUI_SET_RESIZABLE: {
        unsigned long style = SEND(unsigned long)(own->window, S("styleMask"));
        SEND(void, unsigned long)(own->window, S("setStyleMask:"), a ? style | 8 : style & ~8ul);
        break;
    }
    case GUI_IGNORE_MOUSE: set_flag(own->window, "setIgnoresMouseEvents:", a != 0); break;
    case GUI_PARENT:
        own->parent = a;
        if (SEND(BOOL)(own->window, S("isVisible"))) attach(own);
        break;
    case GUI_BACK: get(own->view, "goBack"); break;
    case GUI_FORWARD: get(own->view, "goForward"); break;
    default: break;
    }
}

int64_t doom_gui_fact(int64_t number, int32_t fact) {
    if (fact == GUI_IS_DARK) return is_dark();
    gui_window *own = find(number);
    if (!own) return 0;
    switch (fact) {
    case GUI_WIDTH: return (int64_t)rect_of(own->view, "frame").size.width;
    case GUI_HEIGHT: return (int64_t)rect_of(own->view, "frame").size.height;
    case GUI_IS_MAXIMIZED: return SEND(BOOL)(own->window, S("isZoomed"));
    case GUI_IS_FULLSCREEN: return is_fullscreen(own);
    case GUI_IS_VISIBLE: return SEND(BOOL)(own->window, S("isVisible"));
    case GUI_IS_FOCUSED: return SEND(BOOL)(own->window, S("isKeyWindow"));
    case GUI_X: return (int64_t)place_of(own).x;
    case GUI_Y: return (int64_t)place_of(own).y;
    case GUI_IS_MINIMIZED: return SEND(BOOL)(own->window, S("isMiniaturized"));
    case GUI_SCALE: return (int64_t)(SEND(double)(own->window, S("backingScaleFactor")) * 100);
    default: return 0;
    }
}

void doom_gui_set_text(int64_t number, int32_t what, const uint8_t *text) {
    gui_window *own = find(number);
    if (!own) return;
    id value = text_of((const char *)text);
    if (what == GUI_TITLE) {
        with(own->window, "setTitle:", value);
    } else if (what == GUI_ADDRESS) {
        id address = with(CLASS("NSURL"), "URLWithString:", value);
        if (address) with(own->view, "loadRequest:", with(CLASS("NSURLRequest"), "requestWithURL:", address));
        else tell(GUI_FAILED, own, 0, 0, "the address is not valid");
    } else if (what == GUI_SCRIPT) {
        SEND(void, id, id)(own->view, S("evaluateJavaScript:completionHandler:"), value, NULL);
    }
}

// Dialogs, the clipboard, and links

uint8_t *doom_gui_file_dialog(int64_t number, int32_t kind, const uint8_t *title, const uint8_t *name, const uint8_t *filter) {
    gui_window *own = find(number);
    bool saves = kind == GUI_SAVE_FILE;
    id panel = saves ? get(CLASS("NSSavePanel"), "savePanel") : get(CLASS("NSOpenPanel"), "openPanel");
    if (*title) with(panel, "setMessage:", text_of((const char *)title));
    if (saves && *name) with(panel, "setNameFieldStringValue:", text_of((const char *)name));
    if (!saves) {
        set_flag(panel, "setCanChooseFiles:", kind != GUI_OPEN_DIRECTORY);
        set_flag(panel, "setCanChooseDirectories:", kind == GUI_OPEN_DIRECTORY);
        set_flag(panel, "setAllowsMultipleSelection:", kind == GUI_OPEN_FILES);
    }
    if (*filter) {
        // Every second part has endings.
        id parts = with(text_of((const char *)filter), "componentsSeparatedByString:", text_of("|"));
        id endings = get(CLASS("NSMutableArray"), "array");
        unsigned long count = SEND(unsigned long)(parts, S("count"));
        for (unsigned long i = 1; i < count; i += 2) {
            id some = with(SEND(id, unsigned long)(parts, S("objectAtIndex:"), i), "componentsSeparatedByString:", text_of(","));
            with(endings, "addObjectsFromArray:", some);
        }
        if (SEND(unsigned long)(endings, S("count")) && !SEND(BOOL, id)(endings, S("containsObject:"), text_of("*"))) {
            with(panel, "setAllowedFileTypes:", endings);
        }
    }
    long answer = SEND(long)(panel, S("runModal"));
    if (own) SEND(void, id)(own->window, S("makeKeyAndOrderFront:"), NULL);
    if (answer != 1) return NULL;
    if (saves) return copy_of(get(get(panel, "URL"), "path"));
    id paths = with(get(panel, "URLs"), "valueForKey:", text_of("path"));
    return copy_of(with(paths, "componentsJoinedByString:", text_of("\n")));
}

int32_t doom_gui_message(int64_t number, int32_t warning, const uint8_t *title, const uint8_t *text, const uint8_t *yes, const uint8_t *no) {
    return (int32_t)ask(find(number), (const char *)title, (const char *)text, (const char *)yes, (const char *)no, warning != 0, NULL);
}

uint8_t *doom_gui_clipboard(void) {
    return copy_of(with(get(CLASS("NSPasteboard"), "generalPasteboard"), "stringForType:", text_of("public.utf8-plain-text")));
}
void doom_gui_set_clipboard(const uint8_t *text) {
    id board = get(CLASS("NSPasteboard"), "generalPasteboard");
    SEND(long)(board, S("clearContents"));
    SEND(BOOL, id, id)(board, S("setString:forType:"), text_of((const char *)text), text_of("public.utf8-plain-text"));
}

bool doom_gui_open_link(const uint8_t *address) {
    id url = with(CLASS("NSURL"), "URLWithString:", text_of((const char *)address));
    return url && SEND(BOOL, id)(get(CLASS("NSWorkspace"), "sharedWorkspace"), S("openURL:"), url);
}

bool doom_gui_path(int32_t kind, const uint8_t *path) {
    id file = file_of((const char *)path), workspace = get(CLASS("NSWorkspace"), "sharedWorkspace");
    id manager = get(CLASS("NSFileManager"), "defaultManager");
    if (!SEND(BOOL, id)(manager, S("fileExistsAtPath:"), text_of((const char *)path))) return false;
    if (kind == GUI_OPEN_PATH) return SEND(BOOL, id)(workspace, S("openURL:"), file);
    if (kind == GUI_TRASH) return SEND(BOOL, id, id *, id *)(manager, S("trashItemAtURL:resultingItemURL:error:"), file, NULL, NULL);
    with(workspace, "activateFileViewerSelectingURLs:", with(CLASS("NSArray"), "arrayWithObject:", file));
    return true;
}

uint8_t *doom_gui_screens(void) {
    id all = get(CLASS("NSScreen"), "screens");
    unsigned long count = SEND(unsigned long)(all, S("count"));
    char *text = calloc(count + 1, 200);
    size_t at = 0;
    for (unsigned long i = 0; text && i < count; i++) {
        id screen = SEND(id, unsigned long)(all, S("objectAtIndex:"), i);
        CGRect areas[2] = {rect_of(screen, "frame"), rect_of(screen, "visibleFrame")};
        for (int k = 0; k < 2; k++) {
            CGRect r = areas[k];
            at += (size_t)sprintf(text + at, "%d %d %d %d ", (int)r.origin.x, (int)(main_height() - r.origin.y - r.size.height), (int)r.size.width, (int)r.size.height);
        }
        at += (size_t)sprintf(text + at, "%d %d\n", (int)(SEND(double)(screen, S("backingScaleFactor")) * 100), i == 0);
    }
    return (uint8_t *)text;
}

uint8_t *doom_gui_secret(int32_t kind, const uint8_t *service, const uint8_t *account, const uint8_t *value) {
    if (!dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW | RTLD_GLOBAL)) return NULL;
    id wanted = get(CLASS("NSMutableDictionary"), "dictionary"), data = data_of(value, strlen((const char *)value)), found = NULL;
    put(wanted, constant("kSecClass"), constant("kSecClassGenericPassword"));
    put(wanted, constant("kSecAttrService"), text_of((const char *)service));
    put(wanted, constant("kSecAttrAccount"), text_of((const char *)account));
    if (kind == GUI_SECRET_REMOVE) {
        int32_t status = ((int32_t(*)(id))function("SecItemDelete"))(wanted);
        // There was none.
        return status == 0 || status == -25300 ? (uint8_t *)gui_copy("") : NULL;
    }
    if (kind == GUI_SECRET_READ) {
        put(wanted, constant("kSecReturnData"), SEND(id, BOOL)(CLASS("NSNumber"), S("numberWithBool:"), YES));
        if (((int32_t(*)(id, id *))function("SecItemCopyMatching"))(wanted, &found) || !found) return NULL;
        id text = SEND(id, id, unsigned long)(get(CLASS("NSString"), "alloc"), S("initWithData:encoding:"), get(found, "autorelease"), 4);
        return copy_of(get(text, "autorelease"));
    }
    id change = get(CLASS("NSMutableDictionary"), "dictionary");
    put(change, constant("kSecValueData"), data);
    int32_t status = ((int32_t(*)(id, id))function("SecItemUpdate"))(wanted, change);
    if (status == -25300) {
        put(wanted, constant("kSecValueData"), data);
        status = ((int32_t(*)(id, id *))function("SecItemAdd"))(wanted, NULL);
    }
    return status ? NULL : (uint8_t *)gui_copy("");
}

void doom_gui_icon(const uint8_t *bytes, uintptr_t length) {
    id image = image_of(bytes, length);
    if (image) with(app, "setApplicationIconImage:", image);
}

void doom_gui_free(uint8_t *text) { free(text); }

#else
typedef int doom_gui_macos_is_empty;
#endif
