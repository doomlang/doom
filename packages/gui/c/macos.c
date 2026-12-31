// Windows of macOS with a WKWebView, by way of the Objective-C runtime. The
// frameworks are opened while the program runs, so that it needs no linker flags.
#if defined(__APPLE__)
#include "gui.h"

#include <CoreGraphics/CGGeometry.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <pthread.h>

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
    struct gui_window *next;
} gui_window;

static gui_window *windows;
static doom_gui_event on_event;
static void *event_context;
static gui_origins origins;
static id app, delegate, app_name;
static id menu_bar, open_menu;
static bool menu_is_set;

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
    if (own || kind == GUI_WAKE || kind == GUI_MENU || kind == GUI_QUIT) {
        on_event(event_context, kind, own ? own->id : 0, a, b, (const uint8_t *)(text ? text : ""));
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
static void did_choose(id self, SEL name, id item) {
    (void)self, (void)name;
    tell(GUI_MENU, NULL, SEND(long)(item, S("tag")), 0, NULL);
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
    bool is_fine = !is_page || (frame && gui_is_allowed(&origins, address));
    ((void (*)(block *, long))decision->invoke)(decision, is_fine);
    // Other frames get no way to open something outside of the window.
    if (!is_fine) tell(GUI_LINK, by_view(view), 0, 0, address);
}
static id open_other(id self, SEL name, id view, id configuration, id action, id features) {
    (void)self, (void)name, (void)view, (void)configuration, (void)action, (void)features;
    // `decide` was already asked and passed the address on.
    return NULL;
}
static long ask(gui_window *own, const char *title, const char *text, const char *yes, const char *no, bool warning) {
    id alert = get(get(CLASS("NSAlert"), "alloc"), "init");
    with(alert, "setMessageText:", text_of(title));
    with(alert, "setInformativeText:", text_of(text));
    if (warning) SEND(void, long)(alert, S("setAlertStyle:"), 2);
    with(alert, "addButtonWithTitle:", text_of(yes));
    if (no && *no) SEND(void, id)(with(alert, "addButtonWithTitle:", text_of(no)), S("setKeyEquivalent:"), text_of("\033"));
    if (own) SEND(void, id)(own->window, S("makeKeyAndOrderFront:"), NULL);
    long answer = SEND(long)(alert, S("runModal"));
    SEND(void)(alert, S("release"));
    return answer == 1000;
}
static void show_alert(id self, SEL name, id view, id message, id frame, block *done) {
    (void)self, (void)name, (void)frame;
    ask(by_view(view), utf8(app_name), utf8(message), "OK", NULL, false);
    ((void (*)(block *))done->invoke)(done);
}
static void show_confirm(id self, SEL name, id view, id message, id frame, block *done) {
    (void)self, (void)name, (void)frame;
    ((void (*)(block *, BOOL))done->invoke)(done, ask(by_view(view), utf8(app_name), utf8(message), "OK", "Cancel", false));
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
    tell(GUI_REQUEST, by_view(view), (int64_t)(intptr_t)task, 0, utf8(get(get(get(task, "request"), "URL"), "absoluteString")));
    current_request = NULL;
}
static void stop_request(id self, SEL name, id view, id task) { (void)self, (void)name, (void)view, (void)task; }

void doom_gui_respond(int64_t request, int32_t status, const uint8_t *type, const uint8_t *policy, const uint8_t *bytes, uintptr_t length) {
    id task = (id)(intptr_t)request;
    if (!task || task != current_request) return;
    id headers = get(CLASS("NSMutableDictionary"), "dictionary");
    char size[32];
    snprintf(size, sizeof size, "%llu", (unsigned long long)length);
    SEND(void, id, id)(headers, S("setObject:forKey:"), text_of((const char *)type), text_of("Content-Type"));
    SEND(void, id, id)(headers, S("setObject:forKey:"), text_of(size), text_of("Content-Length"));
    SEND(void, id, id)(headers, S("setObject:forKey:"), text_of("no-cache"), text_of("Cache-Control"));
    SEND(void, id, id)(headers, S("setObject:forKey:"), text_of("nosniff"), text_of("X-Content-Type-Options"));
    if (*policy) SEND(void, id, id)(headers, S("setObject:forKey:"), text_of((const char *)policy), text_of("Content-Security-Policy"));
    id response = SEND(id, id, long, id, id)(get(CLASS("NSHTTPURLResponse"), "alloc"), S("initWithURL:statusCode:HTTPVersion:headerFields:"),
        get(get(task, "request"), "URL"), status, text_of("HTTP/1.1"), headers);
    with(task, "didReceiveResponse:", response);
    with(task, "didReceiveData:", SEND(id, const void *, unsigned long)(CLASS("NSData"), S("dataWithBytes:length:"), bytes, length));
    SEND(void)(task, S("didFinish"));
    SEND(void)(response, S("release"));
}

// Menus

static id add_menu(id bar, const char *title) {
    id item = get(get(CLASS("NSMenuItem"), "alloc"), "init");
    id menu = with(get(CLASS("NSMenu"), "alloc"), "initWithTitle:", text_of(title));
    with(item, "setSubmenu:", menu);
    with(bar, "addItem:", item);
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

static void begin_menus(void) {
    menu_bar = get(get(CLASS("NSMenu"), "alloc"), "init");
    id menu = add_menu(menu_bar, "");
    char title[256];
    snprintf(title, sizeof title, "About %s", utf8(app_name));
    add_item(menu, title, "orderFrontStandardAboutPanel:", "", 0);
    add_line(menu);
    snprintf(title, sizeof title, "Hide %s", utf8(app_name));
    add_item(menu, title, "hide:", "h", 0);
    add_item(menu, "Hide Others", "hideOtherApplications:", "h", COMMAND | OPTION);
    add_item(menu, "Show All", "unhideAllApplications:", "", 0);
    add_line(menu);
    snprintf(title, sizeof title, "Quit %s", utf8(app_name));
    add_item(menu, title, "terminate:", "q", 0);
}
// Copying, pasting, and closing work by the keys of menus.
static void finish_menus(void) {
    id menu = add_menu(menu_bar, "Edit");
    add_item(menu, "Undo", "undo:", "z", 0);
    add_item(menu, "Redo", "redo:", "z", COMMAND | SHIFT);
    add_line(menu);
    add_item(menu, "Cut", "cut:", "x", 0);
    add_item(menu, "Copy", "copy:", "c", 0);
    add_item(menu, "Paste", "paste:", "v", 0);
    add_item(menu, "Select All", "selectAll:", "a", 0);
    menu = add_menu(menu_bar, "Window");
    add_item(menu, "Minimize", "performMiniaturize:", "m", 0);
    add_item(menu, "Zoom", "performZoom:", "", 0);
    add_item(menu, "Enter Full Screen", "toggleFullScreen:", "f", COMMAND | CONTROL);
    add_line(menu);
    add_item(menu, "Close", "performClose:", "w", 0);
    with(app, "setMainMenu:", menu_bar);
    with(app, "setWindowsMenu:", menu);
    SEND(void)(menu_bar, S("release"));
    menu_bar = open_menu = NULL;
}
void doom_gui_menu(int32_t kind, const uint8_t *title, int32_t id_, int32_t key, int32_t modifiers) {
    if (kind == GUI_MENU_CLEAR) {
        menu_is_set = true;
        begin_menus();
    } else if (kind == GUI_MENU_TITLE) {
        open_menu = add_menu(menu_bar, (const char *)title);
    } else if (kind == GUI_MENU_LINE) {
        add_line(open_menu);
    } else if (kind == GUI_MENU_DONE) {
        finish_menus();
    } else {
        id text = text_of("");
        if (key >= 0x100) {
            unsigned short function = (unsigned short)(0xF703 + key - 0x100);
            text = SEND(id, const unsigned short *, unsigned long)(CLASS("NSString"), S("stringWithCharacters:length:"), &function, 1);
        } else if (key) {
            char small[2] = {(char)(key >= 'A' && key <= 'Z' ? key + 32 : key), 0};
            text = text_of(small);
        }
        id item = add_item(open_menu, (const char *)title, "doomChoose:", "", 0);
        with(item, "setKeyEquivalent:", text);
        SEND(void, unsigned long)(item, S("setKeyEquivalentModifierMask:"),
            (modifiers & GUI_KEY_MAIN ? COMMAND : 0) | (modifiers & GUI_KEY_SHIFT ? SHIFT : 0) | (modifiers & GUI_KEY_ALT ? OPTION : 0));
        with(item, "setTarget:", delegate);
        SEND(void, long)(item, S("setTag:"), id_);
    }
}

// The program

static void add_method(Class class, const char *name, void *function, const char *types) {
    static BOOL (*add)(Class, SEL, IMP, const char *);
    if (!add) add = dlsym(RTLD_DEFAULT, "class_addMethod");
    add(class, S(name), (IMP)function, types);
}

int32_t doom_gui_start(const uint8_t *name, const uint8_t *origin, doom_gui_event event, void *context) {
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
    add_method(class, "windowDidBecomeKey:", did_focus, "v@:@");
    add_method(class, "windowDidResignKey:", did_blur, "v@:@");
    add_method(class, "applicationShouldTerminate:", should_quit, "Q@:@");
    add_method(class, "applicationShouldHandleReopen:hasVisibleWindows:", did_reopen, "c@:@c");
    add_method(class, "doomChoose:", did_choose, "v@:@");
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
    return 0;
}

void doom_gui_allow(const uint8_t *origin) { gui_add_origin(&origins, (const char *)origin); }

void doom_gui_run(void) {
    if (!menu_is_set) {
        begin_menus();
        finish_menus();
    }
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

bool doom_gui_open(int64_t number, const uint8_t *title, int32_t width, int32_t height, uint32_t flags, const uint8_t *script) {
    gui_window *own = calloc(1, sizeof *own);
    if (!own) return false;
    CGRect frame = {{0, 0}, {width, height}};
    unsigned long style = 1 | 2 | 4 | (flags & GUI_RESIZABLE ? 8 : 0) | (flags & GUI_FRAMELESS ? 1ul << 15 : 0);
    own->id = number;
    own->window = SEND(id, CGRect, unsigned long, unsigned long, BOOL)(get(CLASS("NSWindow"), "alloc"),
        S("initWithContentRect:styleMask:backing:defer:"), frame, style, 2, NO);
    set_flag(own->window, "setReleasedWhenClosed:", false);
    if (flags & GUI_FRAMELESS) {
        set_flag(own->window, "setTitlebarAppearsTransparent:", true);
        SEND(void, long)(own->window, S("setTitleVisibility:"), 1);
        for (long button = 0; button < 3; button++) set_flag(SEND(id, long)(own->window, S("standardWindowButton:"), button), "setHidden:", true);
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
    own->view = SEND(id, CGRect, id)(get(CLASS("WKWebView"), "alloc"), S("initWithFrame:configuration:"), frame, configuration);
    if (flags & GUI_INSPECTOR && SEND(BOOL, SEL)(own->view, S("respondsToSelector:"), S("setInspectable:"))) {
        set_flag(own->view, "setInspectable:", true);
    }
    with(own->view, "setNavigationDelegate:", delegate);
    with(own->view, "setUIDelegate:", delegate);
    SEND(void, unsigned long)(own->view, S("setAutoresizingMask:"), 2 | 16);
    with(own->window, "setContentView:", own->view);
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

void doom_gui_order(int64_t number, int32_t order, int64_t a, int64_t b) {
    gui_window *own = find(number);
    if (!own) return;
    CGSize size = {(double)a, (double)b};
    switch (order) {
    case GUI_SHOW:
    case GUI_FOCUS_WINDOW:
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
            SEND(void, unsigned long)(own->window, S("setCollectionBehavior:"), 1ul << 7);
            with(own->window, "toggleFullScreen:", NULL);
        }
        break;
    case GUI_SIZE: SEND(void, CGSize)(own->window, S("setContentSize:"), size); break;
    case GUI_MIN_SIZE: SEND(void, CGSize)(own->window, S("setContentMinSize:"), size); break;
    case GUI_MAX_SIZE: SEND(void, CGSize)(own->window, S("setContentMaxSize:"), size); break;
    case GUI_CENTER: SEND(void)(own->window, S("center")); break;
    case GUI_POSITION: {
        // Places count from the top left corner, those of macOS from below.
        id screen = get(own->window, "screen");
        CGRect whole = rect_of(screen ? screen : get(CLASS("NSScreen"), "mainScreen"), "frame");
        CGPoint corner = {(double)a, whole.size.height - (double)b};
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
    default: break;
    }
}

int64_t doom_gui_fact(int64_t number, int32_t fact) {
    gui_window *own = find(number);
    if (!own) return 0;
    switch (fact) {
    case GUI_WIDTH: return (int64_t)rect_of(own->view, "frame").size.width;
    case GUI_HEIGHT: return (int64_t)rect_of(own->view, "frame").size.height;
    case GUI_IS_MAXIMIZED: return SEND(BOOL)(own->window, S("isZoomed"));
    case GUI_IS_FULLSCREEN: return is_fullscreen(own);
    case GUI_IS_VISIBLE: return SEND(BOOL)(own->window, S("isVisible"));
    case GUI_IS_FOCUSED: return SEND(BOOL)(own->window, S("isKeyWindow"));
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
    return (int32_t)ask(find(number), (const char *)title, (const char *)text, (const char *)yes, (const char *)no, warning != 0);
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

void doom_gui_free(uint8_t *text) { free(text); }

#else
typedef int doom_gui_macos_is_empty;
#endif
