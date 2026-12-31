// Windows of Windows with the web view of Edge, which is called WebView2. Its
// objects are used by the positions of their functions, so that a program needs
// neither the headers nor the loader of its development kit.
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#define UNICODE
#define _UNICODE
#define COBJMACROS
#undef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#define NTDDI_VERSION 0x0A000003
#define _CRT_SECURE_NO_WARNINGS
#include <windows.h>
#include <shellapi.h>
#include <shobjidl.h>

#include "gui.h"

#if defined(_MSC_VER)
#pragma comment(lib, "user32")
#pragma comment(lib, "advapi32")
#pragma comment(lib, "shell32")
#endif

// CALL(object, position, types of the arguments)(object, arguments)
#define CALL(object, position, ...) ((HRESULT(STDMETHODCALLTYPE *)(void *, ##__VA_ARGS__))(*(void ***)(object))[position])
static void release(void *object) {
    if (object) CALL(object, 2)(object);
}

typedef struct gui_window {
    int64_t id;
    HWND window;
    HMENU bar;
    void *controller, *view;
    // For a view that is still being made.
    WCHAR *address, *script;
    int zoom;
    uint32_t flags;
    int min_width, min_height, max_width, max_height;
    bool is_fullscreen;
    LONG style;
    WINDOWPLACEMENT place;
    struct gui_window *next;
} gui_window;

typedef struct gui_entry { int32_t kind, id, key, modifiers; WCHAR *title; } gui_entry;

enum { WAKE = WM_APP + 1, CHOOSE = WM_APP + 2 };

static gui_window *windows;
static doom_gui_event on_event;
static void *event_context;
static gui_origins origins;
static gui_entry *entries;
static int entry_count;
static HWND mailbox;
static WCHAR *app_name;
static WCHAR *own_pages;
static void *environment;
static bool has_failed;
static const WCHAR *const CLASS_NAME = L"DoomGuiWindow";

static HRESULT(WINAPI *co_create)(const CLSID *, IUnknown *, DWORD, const IID *, void **);
static void(WINAPI *co_free)(void *);
static IStream *(WINAPI *make_stream)(const BYTE *, UINT);
static UINT(WINAPI *dpi_of)(HWND);
static BOOL(WINAPI *adjust)(RECT *, DWORD, BOOL, DWORD, UINT);

static WCHAR *wide(const char *text) {
    int size = MultiByteToWideChar(CP_UTF8, 0, text, -1, NULL, 0);
    WCHAR *made = calloc((size_t)size + 1, sizeof *made);
    if (made) MultiByteToWideChar(CP_UTF8, 0, text, -1, made, size);
    return made;
}
static char *narrow(const WCHAR *text) {
    int size = WideCharToMultiByte(CP_UTF8, 0, text, -1, NULL, 0, NULL, NULL);
    char *made = calloc((size_t)size + 1, 1);
    if (made) WideCharToMultiByte(CP_UTF8, 0, text, -1, made, size, NULL, NULL);
    return made;
}
// Text that a function of the web view hands out.
static char *text_from(void *object, int position) {
    WCHAR *text = NULL;
    if (CALL(object, position, WCHAR **)(object, &text) < 0 || !text) return gui_copy("");
    char *made = narrow(text);
    co_free(text);
    return made;
}

static gui_window *find(int64_t id) {
    for (gui_window *own = windows; own; own = own->next) {
        if (own->id == id) return own;
    }
    return NULL;
}
static gui_window *by_window(HWND window) {
    for (gui_window *own = windows; own; own = own->next) {
        if (own->window == window) return own;
    }
    return NULL;
}
static void tell(int32_t kind, int64_t window, int64_t a, int64_t b, const char *text) {
    if (window && !find(window)) return;
    on_event(event_context, kind, window, a, b, (const uint8_t *)(text ? text : ""));
}

// Sizes of the program are the same on every screen, those of Windows are not.
static int scale_of(HWND window) { return dpi_of ? (int)dpi_of(window) : 96; }
static int to_screen(HWND window, int64_t size) { return MulDiv((int)size, scale_of(window), 96); }
static int from_screen(HWND window, int64_t size) { return MulDiv((int)size, 96, scale_of(window)); }

// The size of a window for a size of its page.
static SIZE outer(gui_window *own, int64_t width, int64_t height) {
    RECT r = {0, 0, to_screen(own->window, width), to_screen(own->window, height)};
    DWORD style = (DWORD)GetWindowLongPtrW(own->window, GWL_STYLE);
    if (adjust) adjust(&r, style, own->bar != NULL, 0, (UINT)scale_of(own->window));
    else AdjustWindowRectEx(&r, style, own->bar != NULL, 0);
    if (own->flags & GUI_FRAMELESS) r.top = 0;
    return (SIZE){r.right - r.left, r.bottom - r.top};
}

// Functions that the web view calls. An object of them is its table, a count of
// its owners, and the window that it belongs to.

typedef struct gui_handler {
    void *const *table;
    volatile LONG owners;
    int64_t window;
} gui_handler;

// Only the handlers of this file ask, and all of them have a single interface.
static HRESULT STDMETHODCALLTYPE handler_query(gui_handler *self, const IID *id, void **result) {
    static const IID agile = {0x94ea2b94, 0xe9cc, 0x49e0, {0xc0, 0xff, 0xee, 0x64, 0xca, 0x8f, 0x5b, 0x90}};
    static const IID marshal = {0x00000003, 0, 0, {0xc0, 0, 0, 0, 0, 0, 0, 0x46}};
    if (!memcmp(id, &agile, sizeof agile) || !memcmp(id, &marshal, sizeof marshal)) {
        *result = NULL;
        return E_NOINTERFACE;
    }
    InterlockedIncrement(&self->owners);
    *result = self;
    return S_OK;
}
static ULONG STDMETHODCALLTYPE handler_add(gui_handler *self) { return (ULONG)InterlockedIncrement(&self->owners); }
static ULONG STDMETHODCALLTYPE handler_release(gui_handler *self) {
    LONG left = InterlockedDecrement(&self->owners);
    if (!left) free(self);
    return (ULONG)left;
}
#define HANDLER(name) static void *const name##_table[] = {(void *)handler_query, (void *)handler_add, (void *)handler_release, (void *)name}
static gui_handler *make_handler(void *const *table, int64_t window) {
    gui_handler *made = calloc(1, sizeof *made);
    if (!made) abort();
    made->table = table;
    made->owners = 1;
    made->window = window;
    return made;
}
static void listen(void *object, int position, void *const *table, int64_t window) {
    int64_t token;
    gui_handler *handler = make_handler(table, window);
    CALL(object, position, void *, int64_t *)(object, handler, &token);
    handler_release(handler);
}

static HRESULT STDMETHODCALLTYPE got_message(gui_handler *self, void *view, void *args) {
    (void)view;
    WCHAR *text = NULL;
    // Fails for everything but text.
    if (CALL(args, 5, WCHAR **)(args, &text) < 0 || !text) return S_OK;
    char *content = narrow(text);
    co_free(text);
    tell(GUI_MESSAGE, self->window, 0, 0, content);
    free(content);
    return S_OK;
}
HANDLER(got_message);

static HRESULT STDMETHODCALLTYPE starts_navigation(gui_handler *self, void *view, void *args) {
    (void)view;
    char *address = text_from(args, 3);
    if (!gui_is_allowed(&origins, address)) {
        CALL(args, 8, BOOL)(args, TRUE);
        tell(GUI_LINK, self->window, 0, 0, address);
    }
    free(address);
    return S_OK;
}
HANDLER(starts_navigation);

static HRESULT STDMETHODCALLTYPE wants_window(gui_handler *self, void *view, void *args) {
    (void)view;
    char *address = text_from(args, 3);
    CALL(args, 6, BOOL)(args, TRUE);
    tell(GUI_LINK, self->window, 0, 0, address);
    free(address);
    return S_OK;
}
HANDLER(wants_window);

static HRESULT STDMETHODCALLTYPE ended_navigation(gui_handler *self, void *view, void *args) {
    (void)view;
    BOOL is_fine = FALSE;
    int status = 0;
    CALL(args, 3, BOOL *)(args, &is_fine);
    CALL(args, 4, int *)(args, &status);
    // Pages with a status such as 404 have no error of the network.
    if (is_fine || !status) {
        tell(GUI_LOADED, self->window, 0, 0, NULL);
    } else if (status != 9 && status != 14) {
        // Those two are pages that were left or refused on purpose.
        char text[80];
        snprintf(text, sizeof text, "the page could not be loaded (error %d of WebView2)", status);
        tell(GUI_FAILED, self->window, 0, 0, text);
    }
    return S_OK;
}
HANDLER(ended_navigation);

static HRESULT STDMETHODCALLTYPE has_crashed(gui_handler *self, void *view, void *args) {
    int kind = 0;
    CALL(args, 3, int *)(args, &kind);
    if (kind > 1) return S_OK;
    tell(GUI_FAILED, self->window, 0, 0, "the process of the page ended");
    if (kind == 1 && find(self->window)) CALL(view, 31)(view);
    return S_OK;
}
HANDLER(has_crashed);

// The files of the program

static void *current_request;
static HRESULT STDMETHODCALLTYPE got_request(gui_handler *self, void *view, void *args) {
    (void)view;
    void *request = NULL;
    if (CALL(args, 3, void **)(args, &request) < 0) return S_OK;
    char *address = text_from(request, 3);
    current_request = args;
    tell(GUI_REQUEST, self->window, (int64_t)(intptr_t)args, 0, address);
    current_request = NULL;
    free(address);
    release(request);
    return S_OK;
}
HANDLER(got_request);

void doom_gui_respond(int64_t request, int32_t status, const uint8_t *type, const uint8_t *policy, const uint8_t *bytes, uintptr_t length) {
    void *args = (void *)(intptr_t)request;
    if (!args || args != current_request || length > 0x7fffffff) return;
    size_t size = strlen((const char *)type) + strlen((const char *)policy) + 200;
    char *headers = malloc(size);
    if (!headers) return;
    snprintf(headers, size, "Content-Type: %s\r\nCache-Control: no-cache\r\nX-Content-Type-Options: nosniff%s%s", (const char *)type,
        *policy ? "\r\nContent-Security-Policy: " : "", (const char *)policy);
    WCHAR *lines = wide(headers);
    IStream *stream = make_stream(bytes, (UINT)length);
    void *response = NULL;
    CALL(environment, 4, IStream *, int, const WCHAR *, const WCHAR *, void **)(
        environment, stream, status, status == 200 ? L"OK" : L"Not Found", lines, &response);
    if (response) CALL(args, 5, void *)(args, response);
    release(response);
    release(stream);
    free(lines);
    free(headers);
}

// Menus

void doom_gui_menu(int32_t kind, const uint8_t *title, int32_t id, int32_t key, int32_t modifiers) {
    if (kind == GUI_MENU_CLEAR) {
        for (int i = 0; i < entry_count; i++) free(entries[i].title);
        entry_count = 0;
    } else if (kind != GUI_MENU_DONE) {
        gui_entry *more = realloc(entries, (size_t)(entry_count + 1) * sizeof *more);
        if (!more) return;
        entries = more;
        // The character & would mark a letter.
        char *text = calloc(strlen((const char *)title) * 2 + 40, 1), *at = text;
        if (!text) return;
        for (const char *from = (const char *)title; *from; from++) {
            if (*from == '&') *at++ = '&';
            *at++ = *from;
        }
        if (key) {
            at += sprintf(at, "\t%s%s%s", modifiers & GUI_KEY_MAIN ? "Ctrl+" : "", modifiers & GUI_KEY_ALT ? "Alt+" : "",
                modifiers & GUI_KEY_SHIFT ? "Shift+" : "");
            if (key >= 0x100) sprintf(at, "F%d", key - 0x100);
            else *at = (char)key;
        }
        entries[entry_count++] = (gui_entry){kind, id, key, modifiers, wide(text)};
        free(text);
    }
}
static HMENU make_menus(void) {
    HMENU bar = CreateMenu(), menu = NULL;
    for (int i = 0; i < entry_count; i++) {
        if (entries[i].kind == GUI_MENU_TITLE) {
            menu = CreatePopupMenu();
            AppendMenuW(bar, MF_POPUP, (UINT_PTR)menu, entries[i].title);
        } else if (entries[i].kind == GUI_MENU_LINE) {
            AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
        } else {
            // 0 stands for no choice.
            AppendMenuW(menu, MF_STRING, (UINT_PTR)entries[i].id + 1, entries[i].title);
        }
    }
    return bar;
}
static bool choose_by_key(UINT pressed) {
    int held = (GetKeyState(VK_CONTROL) < 0 ? GUI_KEY_MAIN : 0) | (GetKeyState(VK_SHIFT) < 0 ? GUI_KEY_SHIFT : 0) | (GetKeyState(VK_MENU) < 0 ? GUI_KEY_ALT : 0);
    for (int i = 0; i < entry_count; i++) {
        int key = entries[i].key;
        if (entries[i].kind != GUI_MENU_ITEM || !key || entries[i].modifiers != held) continue;
        UINT code = key >= 0x100 ? VK_F1 + (UINT)key - 0x101 : (UINT)(VkKeyScanW((WCHAR)(key >= 'A' && key <= 'Z' ? key + 32 : key)) & 0xff);
        if (code != pressed) continue;
        PostMessageW(mailbox, CHOOSE, (WPARAM)entries[i].id, 0);
        return true;
    }
    return false;
}
// Keys go to the web view, which asks here first.
static HRESULT STDMETHODCALLTYPE pressed_key(gui_handler *self, void *controller, void *args) {
    (void)self, (void)controller;
    int kind = 0;
    UINT key = 0;
    CALL(args, 3, int *)(args, &kind);
    CALL(args, 4, UINT *)(args, &key);
    if ((kind == 0 || kind == 2) && choose_by_key(key)) CALL(args, 8, BOOL)(args, TRUE);
    return S_OK;
}
HANDLER(pressed_key);

// The web view

static void fit(gui_window *own) {
    if (!own->controller) return;
    RECT area;
    GetClientRect(own->window, &area);
    CALL(own->controller, 6, RECT)(own->controller, area);
}

static HRESULT STDMETHODCALLTYPE made_view(gui_handler *self, HRESULT status, void *controller) {
    gui_window *own = find(self->window);
    if (!own) {
        if (controller) CALL(controller, 24)(controller);
        return S_OK;
    }
    if (status < 0 || !controller) {
        char text[80];
        snprintf(text, sizeof text, "the web view did not start (error %08lx)", (unsigned long)status);
        tell(GUI_FAILED, own->id, 0, 0, text);
        return S_OK;
    }
    CALL(controller, 1)(controller);
    own->controller = controller;
    CALL(controller, 25, void **)(controller, &own->view);
    void *settings = NULL, *more = NULL;
    if (CALL(own->view, 3, void **)(own->view, &settings) >= 0) {
        BOOL inspects = (own->flags & GUI_INSPECTOR) != 0;
        CALL(settings, 10, BOOL)(settings, FALSE);
        CALL(settings, 12, BOOL)(settings, inspects);
        CALL(settings, 18, BOOL)(settings, FALSE);
        CALL(settings, 20, BOOL)(settings, FALSE);
        // Keys of a browser, such as the one that prints. Copying still works.
        static const IID newer = {0xfdb5ab74, 0xaf33, 0x4854, {0x84, 0xf0, 0x0a, 0x63, 0x1d, 0xeb, 0x5e, 0xba}};
        if (!inspects && CALL(settings, 0, const IID *, void **)(settings, &newer, &more) >= 0) CALL(more, 24, BOOL)(more, FALSE);
        release(more);
        release(settings);
    }
    listen(controller, 19, pressed_key_table, own->id);
    listen(own->view, 7, starts_navigation_table, own->id);
    listen(own->view, 15, ended_navigation_table, own->id);
    listen(own->view, 25, has_crashed_table, own->id);
    listen(own->view, 34, got_message_table, own->id);
    listen(own->view, 44, wants_window_table, own->id);
    listen(own->view, 55, got_request_table, own->id);
    CALL(own->view, 57, const WCHAR *, int)(own->view, own_pages, 0);
    CALL(own->view, 27, const WCHAR *, void *)(own->view, own->script, NULL);
    CALL(controller, 8, double)(controller, own->zoom / 100.0);
    fit(own);
    CALL(controller, 4, BOOL)(controller, TRUE);
    if (GetFocus() == own->window) CALL(controller, 12, int)(controller, 0);
    if (own->address && CALL(own->view, 5, const WCHAR *)(own->view, own->address) < 0) tell(GUI_FAILED, own->id, 0, 0, "the address is not valid");
    return S_OK;
}
HANDLER(made_view);

static void make_view(gui_window *own) {
    gui_handler *handler = make_handler(made_view_table, own->id);
    CALL(environment, 3, HWND, void *)(environment, own->window, handler);
    handler_release(handler);
}

static HRESULT STDMETHODCALLTYPE made_environment(gui_handler *self, HRESULT status, void *made) {
    (void)self;
    if (status >= 0 && made) {
        CALL(made, 1)(made);
        environment = made;
    } else {
        has_failed = true;
    }
    for (gui_window *own = windows, *next; own; own = next) {
        next = own->next;
        if (environment) make_view(own);
        else tell(GUI_FAILED, own->id, 0, 0, "the web view did not start");
    }
    return S_OK;
}
HANDLER(made_environment);

// The library inside of the runtime, which Edge writes into the registry.
static HMODULE open_runtime(void) {
    static const WCHAR *const KEY = L"SOFTWARE\\Microsoft\\EdgeUpdate\\ClientState\\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}";
#if defined(_M_ARM64) || defined(__aarch64__)
    static const WCHAR *const REST = L"\\EBWebView\\arm64\\EmbeddedBrowserWebView.dll";
#elif defined(_WIN64)
    static const WCHAR *const REST = L"\\EBWebView\\x64\\EmbeddedBrowserWebView.dll";
#else
    static const WCHAR *const REST = L"\\EBWebView\\x86\\EmbeddedBrowserWebView.dll";
#endif
    HKEY roots[] = {HKEY_LOCAL_MACHINE, HKEY_CURRENT_USER};
    for (int i = 0; i < 2; i++) {
        WCHAR path[MAX_PATH + 64];
        DWORD size = MAX_PATH * sizeof(WCHAR);
        // The value is in the part of the registry for programs with 32 bits.
        if (RegGetValueW(roots[i], KEY, L"EBWebView", RRF_RT_REG_SZ | 0x00020000, NULL, path, &size)) continue;
        lstrcatW(path, REST);
        HMODULE found = LoadLibraryExW(path, NULL, LOAD_WITH_ALTERED_SEARCH_PATH);
        if (found) return found;
    }
    return NULL;
}

// Where the web view keeps its data: one directory for each program.
static WCHAR *data_directory(void) {
    WCHAR *path = calloc(MAX_PATH * 2, sizeof *path);
    if (!path) return NULL;
    DWORD length = GetEnvironmentVariableW(L"LOCALAPPDATA", path, MAX_PATH);
    if (!length || length >= MAX_PATH) length = GetTempPathW(MAX_PATH, path);
    path[length++] = '\\';
    for (const WCHAR *from = app_name; *from && length < MAX_PATH + 60; from++) {
        path[length++] = *from < 32 || wcschr(L"<>:\"/\\|?*.", *from) ? '_' : *from;
    }
    CreateDirectoryW(path, NULL);
    lstrcatW(path, L"\\WebView2");
    return path;
}

static bool start_environment(void) {
    WCHAR *data = data_directory();
    gui_handler *handler = make_handler(made_environment_table, 0);
    HRESULT status = E_FAIL;
    // A loader next to the program can choose a runtime that comes with it.
    HMODULE loader = LoadLibraryExW(L"WebView2Loader.dll", NULL, LOAD_LIBRARY_SEARCH_APPLICATION_DIR);
    FARPROC create = loader ? GetProcAddress(loader, "CreateCoreWebView2EnvironmentWithOptions") : NULL;
    if (create) {
        status = ((HRESULT(STDMETHODCALLTYPE *)(const WCHAR *, const WCHAR *, void *, void *))(void *)create)(NULL, data, NULL, handler);
    } else {
        HMODULE runtime = open_runtime();
        create = runtime ? GetProcAddress(runtime, "CreateWebViewEnvironmentWithOptionsInternal") : NULL;
        if (create) status = ((HRESULT(STDMETHODCALLTYPE *)(bool, int, const WCHAR *, void *, void *))(void *)create)(true, 0, data, NULL, handler);
    }
    handler_release(handler);
    free(data);
    return status >= 0;
}

// Windows

static bool is_dark(void) {
    DWORD light = 1, size = sizeof light;
    RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", L"AppsUseLightTheme", RRF_RT_REG_DWORD,
        NULL, &light, &size);
    return !light;
}
static void set_theme(HWND window) {
    static HRESULT(WINAPI *set)(HWND, DWORD, const void *, DWORD);
    HMODULE library = set ? NULL : LoadLibraryExW(L"dwmapi.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (library) set = (HRESULT(WINAPI *)(HWND, DWORD, const void *, DWORD))(void *)GetProcAddress(library, "DwmSetWindowAttribute");
    BOOL dark = is_dark();
    if (set) set(window, 20, &dark, sizeof dark);
}

static LRESULT CALLBACK window_event(HWND window, UINT message, WPARAM w, LPARAM l) {
    gui_window *own = by_window(window);
    if (!own) return DefWindowProcW(window, message, w, l);
    switch (message) {
    case WM_CLOSE: tell(GUI_CLOSE, own->id, 0, 0, NULL); return 0;
    case WM_SIZE:
        if (w == SIZE_MINIMIZED) return 0;
        fit(own);
        tell(GUI_RESIZED, own->id, from_screen(window, LOWORD(l)), from_screen(window, HIWORD(l)), NULL);
        return 0;
    case WM_MOVE:
        if (own->controller) CALL(own->controller, 23)(own->controller);
        return 0;
    case WM_ACTIVATE: {
        LRESULT result = DefWindowProcW(window, message, w, l);
        tell(GUI_FOCUS, own->id, LOWORD(w) != 0, 0, NULL);
        return result;
    }
    case WM_SETFOCUS:
        if (own->controller) CALL(own->controller, 12, int)(own->controller, 0);
        return 0;
    case WM_KEYDOWN:
    case WM_SYSKEYDOWN:
        if (choose_by_key((UINT)w)) return 0;
        break;
    case WM_COMMAND:
        if (!l && !HIWORD(w) && LOWORD(w)) tell(GUI_MENU, 0, LOWORD(w) - 1, 0, NULL);
        return 0;
    case WM_GETMINMAXINFO: {
        MINMAXINFO *limits = (MINMAXINFO *)l;
        SIZE least = outer(own, own->min_width, own->min_height), most = outer(own, own->max_width, own->max_height);
        if (own->min_width > 0) limits->ptMinTrackSize.x = least.cx;
        if (own->min_height > 0) limits->ptMinTrackSize.y = least.cy;
        if (own->max_width > 0) limits->ptMaxTrackSize.x = most.cx;
        if (own->max_height > 0) limits->ptMaxTrackSize.y = most.cy;
        return 0;
    }
    case WM_NCCALCSIZE:
        // Without its title bar, a window keeps the borders that resize it.
        if (own->flags & GUI_FRAMELESS && w && !own->is_fullscreen) {
            RECT *area = &((NCCALCSIZE_PARAMS *)l)->rgrc[0];
            LONG top = area->top;
            DefWindowProcW(window, message, w, l);
            area->top = top + (IsZoomed(window) ? GetSystemMetrics(SM_CYFRAME) + GetSystemMetrics(SM_CXPADDEDBORDER) : 0);
            return 0;
        }
        break;
    case WM_DPICHANGED: {
        const RECT *next = (const RECT *)l;
        SetWindowPos(window, NULL, next->left, next->top, next->right - next->left, next->bottom - next->top, SWP_NOZORDER | SWP_NOACTIVATE);
        return 0;
    }
    case WM_SETTINGCHANGE:
        if (l && !lstrcmpW((const WCHAR *)l, L"ImmersiveColorSet")) set_theme(window);
        break;
    default: break;
    }
    return DefWindowProcW(window, message, w, l);
}

static LRESULT CALLBACK mailbox_event(HWND window, UINT message, WPARAM w, LPARAM l) {
    if (message == WAKE) tell(GUI_WAKE, 0, 0, 0, NULL);
    else if (message == CHOOSE) tell(GUI_MENU, 0, (int64_t)w, 0, NULL);
    else return DefWindowProcW(window, message, w, l);
    return 0;
}

// Buttons in the style of this Windows. Programs ask for them in a manifest, and
// the one inside of a system library works for those without.
static void use_new_style(void) {
    WCHAR system[MAX_PATH];
    if (!GetSystemDirectoryW(system, MAX_PATH)) return;
    ACTCTXW wanted = {.cbSize = sizeof wanted, .dwFlags = ACTCTX_FLAG_RESOURCE_NAME_VALID | ACTCTX_FLAG_ASSEMBLY_DIRECTORY_VALID,
        .lpSource = L"shell32.dll", .lpAssemblyDirectory = system, .lpResourceName = MAKEINTRESOURCEW(124)};
    HANDLE context = CreateActCtxW(&wanted);
    ULONG_PTR cookie;
    if (context != INVALID_HANDLE_VALUE) ActivateActCtx(context, &cookie);
}

int32_t doom_gui_start(const uint8_t *name, const uint8_t *origin, doom_gui_event event, void *context) {
    HMODULE user = GetModuleHandleW(L"user32.dll");
    HMODULE ole = LoadLibraryExW(L"ole32.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32), shell = LoadLibraryExW(L"shlwapi.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    HRESULT(WINAPI * initialize)(void *, DWORD) = ole ? (HRESULT(WINAPI *)(void *, DWORD))(void *)GetProcAddress(ole, "CoInitializeEx") : NULL;
    if (!initialize || !shell) return 2;
    co_create = (HRESULT(WINAPI *)(const CLSID *, IUnknown *, DWORD, const IID *, void **))(void *)GetProcAddress(ole, "CoCreateInstance");
    co_free = (void(WINAPI *)(void *))(void *)GetProcAddress(ole, "CoTaskMemFree");
    make_stream = (IStream * (WINAPI *)(const BYTE *, UINT))(void *)GetProcAddress(shell, "SHCreateMemStream");
    dpi_of = (UINT(WINAPI *)(HWND))(void *)GetProcAddress(user, "GetDpiForWindow");
    adjust = (BOOL(WINAPI *)(RECT *, DWORD, BOOL, DWORD, UINT))(void *)GetProcAddress(user, "AdjustWindowRectExForDpi");
    if (!co_create || !co_free || !make_stream) return 2;
    // Fails when the thread was already set up for something else.
    if (initialize(NULL, 2) < 0) return 1;
    // Sharp on every screen. Without it, Windows stretches the picture.
    BOOL(WINAPI * be_sharp)(HANDLE) = (BOOL(WINAPI *)(HANDLE))(void *)GetProcAddress(user, "SetProcessDpiAwarenessContext");
    if (!be_sharp || !be_sharp((HANDLE)-4)) SetProcessDPIAware();
    use_new_style();
    // A console that was opened only for this program.
    DWORD shared[2];
    if (GetConsoleProcessList(shared, 2) == 1) FreeConsole();

    on_event = event;
    event_context = context;
    gui_add_origin(&origins, (const char *)origin);
    app_name = wide((const char *)name);
    char pages[128];
    snprintf(pages, sizeof pages, "%s/*", (const char *)origin);
    own_pages = wide(pages);
    HINSTANCE instance = GetModuleHandleW(NULL);
    WNDCLASSEXW class = {.cbSize = sizeof class, .lpfnWndProc = window_event, .hInstance = instance, .lpszClassName = CLASS_NAME};
    // The first icon among the resources of the program.
    class.hIcon = LoadIconW(instance, MAKEINTRESOURCEW(1));
    if (!class.hIcon) class.hIcon = LoadIconW(NULL, MAKEINTRESOURCEW(32512));
    class.hCursor = LoadCursorW(NULL, MAKEINTRESOURCEW(32512));
    class.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    if (!RegisterClassExW(&class)) return 1;
    WNDCLASSEXW other = {.cbSize = sizeof other, .lpfnWndProc = mailbox_event, .hInstance = instance, .lpszClassName = L"DoomGuiMailbox"};
    if (!RegisterClassExW(&other)) return 1;
    mailbox = CreateWindowExW(0, other.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, NULL, instance, NULL);
    if (!mailbox) return 1;
    return start_environment() ? 0 : 2;
}

void doom_gui_allow(const uint8_t *origin) { gui_add_origin(&origins, (const char *)origin); }

void doom_gui_run(void) {
    MSG message;
    while (GetMessageW(&message, NULL, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
}
void doom_gui_stop(void) { PostQuitMessage(0); }
void doom_gui_wake(void) { PostMessageW(mailbox, WAKE, 0, 0); }

static void center(HWND window) {
    MONITORINFO monitor = {.cbSize = sizeof monitor};
    RECT r;
    GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor);
    GetWindowRect(window, &r);
    RECT area = monitor.rcWork;
    SetWindowPos(window, NULL, area.left + (area.right - area.left - r.right + r.left) / 2, area.top + (area.bottom - area.top - r.bottom + r.top) / 2,
        0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}

bool doom_gui_open(int64_t number, const uint8_t *title, int32_t width, int32_t height, uint32_t flags, const uint8_t *script) {
    gui_window *own = calloc(1, sizeof *own);
    if (!own) return false;
    own->id = number;
    own->flags = flags;
    own->zoom = 100;
    own->script = wide((const char *)script);
    own->bar = entry_count && !(flags & GUI_FRAMELESS) ? make_menus() : NULL;
    DWORD style = WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN;
    if (!(flags & GUI_RESIZABLE)) style &= ~(DWORD)(WS_THICKFRAME | WS_MAXIMIZEBOX);
    WCHAR *name = wide((const char *)title);
    own->window = CreateWindowExW(0, CLASS_NAME, name, style, CW_USEDEFAULT, CW_USEDEFAULT, 100, 100, NULL, own->bar, GetModuleHandleW(NULL), NULL);
    free(name);
    if (!own->window) {
        free(own->script);
        free(own);
        return false;
    }
    // Resizing now goes through the functions above.
    own->next = windows;
    windows = own;
    set_theme(own->window);
    doom_gui_order(number, GUI_SIZE, width, height);
    center(own->window);
    if (flags & GUI_ON_TOP) doom_gui_order(number, GUI_SET_ON_TOP, 1, 0);
    if (!(flags & GUI_HIDDEN)) doom_gui_order(number, GUI_SHOW, 0, 0);
    if (environment) make_view(own);
    else if (has_failed) return false;
    return true;
}

static void destroy(gui_window *own) {
    for (gui_window **at = &windows; *at; at = &(*at)->next) {
        if (*at == own) {
            *at = own->next;
            break;
        }
    }
    int64_t number = own->id;
    if (own->controller) CALL(own->controller, 24)(own->controller);
    release(own->view);
    release(own->controller);
    DestroyWindow(own->window);
    free(own->address);
    free(own->script);
    free(own);
    on_event(event_context, GUI_CLOSED, number, 0, 0, (const uint8_t *)"");
}

static void set_fullscreen(gui_window *own, bool wanted) {
    if (own->is_fullscreen == wanted) return;
    HWND window = own->window;
    own->is_fullscreen = wanted;
    if (wanted) {
        MONITORINFO monitor = {.cbSize = sizeof monitor};
        own->style = (LONG)GetWindowLongPtrW(window, GWL_STYLE);
        own->place.length = sizeof own->place;
        GetWindowPlacement(window, &own->place);
        GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor);
        RECT area = monitor.rcMonitor;
        if (own->bar) SetMenu(window, NULL);
        SetWindowLongPtrW(window, GWL_STYLE, own->style & ~WS_OVERLAPPEDWINDOW);
        SetWindowPos(window, HWND_TOP, area.left, area.top, area.right - area.left, area.bottom - area.top, SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    } else {
        SetWindowLongPtrW(window, GWL_STYLE, own->style);
        if (own->bar) SetMenu(window, own->bar);
        SetWindowPlacement(window, &own->place);
        SetWindowPos(window, NULL, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    }
}

void doom_gui_order(int64_t number, int32_t order, int64_t a, int64_t b) {
    gui_window *own = find(number);
    if (!own) return;
    HWND window = own->window;
    switch (order) {
    case GUI_SHOW: ShowWindow(window, SW_SHOW); break;
    case GUI_FOCUS_WINDOW:
        ShowWindow(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
        SetForegroundWindow(window);
        break;
    case GUI_HIDE: ShowWindow(window, SW_HIDE); break;
    case GUI_MINIMIZE: ShowWindow(window, SW_MINIMIZE); break;
    case GUI_MAXIMIZE: ShowWindow(window, SW_MAXIMIZE); break;
    case GUI_RESTORE:
        if (own->is_fullscreen) set_fullscreen(own, false);
        else ShowWindow(window, SW_RESTORE);
        break;
    case GUI_FULLSCREEN: set_fullscreen(own, a != 0); break;
    case GUI_SIZE: {
        SIZE size = outer(own, a, b);
        SetWindowPos(window, NULL, 0, 0, size.cx, size.cy, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
        break;
    }
    case GUI_MIN_SIZE:
        own->min_width = (int)a;
        own->min_height = (int)b;
        break;
    case GUI_MAX_SIZE:
        own->max_width = (int)a;
        own->max_height = (int)b;
        break;
    case GUI_CENTER: center(window); break;
    case GUI_POSITION: SetWindowPos(window, NULL, to_screen(window, a), to_screen(window, b), 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE); break;
    case GUI_SET_ON_TOP: SetWindowPos(window, a ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE); break;
    case GUI_DRAG:
        ReleaseCapture();
        PostMessageW(window, WM_NCLBUTTONDOWN, HTCAPTION, 0);
        break;
    case GUI_DESTROY: destroy(own); break;
    case GUI_RELOAD:
        if (own->view) CALL(own->view, 31)(own->view);
        break;
    case GUI_ZOOM:
        own->zoom = (int)a;
        if (own->controller) CALL(own->controller, 8, double)(own->controller, (double)a / 100);
        break;
    case GUI_OPEN_INSPECTOR:
        if (own->view) CALL(own->view, 51)(own->view);
        break;
    default: break;
    }
}

int64_t doom_gui_fact(int64_t number, int32_t fact) {
    gui_window *own = find(number);
    if (!own) return 0;
    RECT area;
    GetClientRect(own->window, &area);
    switch (fact) {
    case GUI_WIDTH: return from_screen(own->window, area.right);
    case GUI_HEIGHT: return from_screen(own->window, area.bottom);
    case GUI_IS_MAXIMIZED: return IsZoomed(own->window) != 0;
    case GUI_IS_FULLSCREEN: return own->is_fullscreen;
    case GUI_IS_VISIBLE: return IsWindowVisible(own->window) != 0;
    case GUI_IS_FOCUSED: return GetForegroundWindow() == own->window;
    default: return 0;
    }
}

void doom_gui_set_text(int64_t number, int32_t what, const uint8_t *text) {
    gui_window *own = find(number);
    if (!own) return;
    WCHAR *value = wide((const char *)text);
    if (what == GUI_TITLE) {
        SetWindowTextW(own->window, value);
    } else if (what == GUI_ADDRESS) {
        free(own->address);
        own->address = value;
        if (own->view && CALL(own->view, 5, const WCHAR *)(own->view, value) < 0) tell(GUI_FAILED, own->id, 0, 0, "the address is not valid");
        return;
    } else if (own->view) {
        CALL(own->view, 29, const WCHAR *, void *)(own->view, value, NULL);
    }
    free(value);
}

// Dialogs, the clipboard, and links

// "Images|png,jpg|Text|txt" has a name before every list of endings.
static int read_filter(WCHAR *text, COMDLG_FILTERSPEC *filters, int most) {
    int count = 0;
    while (*text && count < most) {
        WCHAR *endings = wcschr(text, '|');
        if (!endings) break;
        *endings++ = 0;
        WCHAR *next = wcschr(endings, '|');
        if (next) *next++ = 0;
        WCHAR *pattern = calloc(wcslen(endings) * 3 + 4, sizeof *pattern), *at = pattern;
        if (!pattern) break;
        for (const WCHAR *from = endings; *from; from++) {
            if (from == endings || from[-1] == ',') *at++ = '*', *at++ = '.';
            *at++ = *from == ',' ? ';' : *from;
        }
        filters[count].pszName = text;
        filters[count++].pszSpec = pattern;
        if (!next) break;
        text = next;
    }
    return count;
}
static char *path_of(IShellItem *item) {
    WCHAR *path = NULL;
    if (IShellItem_GetDisplayName(item, SIGDN_FILESYSPATH, &path) < 0) return NULL;
    char *made = narrow(path);
    co_free(path);
    return made;
}

uint8_t *doom_gui_file_dialog(int64_t number, int32_t kind, const uint8_t *title, const uint8_t *name, const uint8_t *filter) {
    static const CLSID open_class = {0xdc1c5a9c, 0xe88a, 0x4dde, {0xa5, 0xa1, 0x60, 0xf8, 0x2a, 0x20, 0xae, 0xf7}};
    static const IID open_id = {0xd57c7288, 0xd4ad, 0x4768, {0xbe, 0x02, 0x9d, 0x96, 0x95, 0x32, 0xd9, 0x60}};
    static const CLSID save_class = {0xc0b4e2f3, 0xba21, 0x4773, {0x8d, 0xba, 0x33, 0x5e, 0xc9, 0x46, 0xeb, 0x8b}};
    static const IID save_id = {0x84bccd23, 0x5fde, 0x4cdb, {0xae, 0xa4, 0xaf, 0x64, 0xb8, 0x3d, 0x78, 0xab}};
    gui_window *own = find(number);
    HWND parent = own ? own->window : NULL;
    bool saves = kind == GUI_SAVE_FILE;
    IFileDialog *dialog = NULL;
    if (co_create(saves ? &save_class : &open_class, NULL, 1, saves ? &save_id : &open_id, (void **)&dialog) < 0) return NULL;
    DWORD options = 0;
    IFileDialog_GetOptions(dialog, &options);
    options |= FOS_FORCEFILESYSTEM | (kind == GUI_OPEN_FILES ? FOS_ALLOWMULTISELECT : 0) | (kind == GUI_OPEN_DIRECTORY ? FOS_PICKFOLDERS : 0);
    IFileDialog_SetOptions(dialog, options);
    WCHAR *caption = wide((const char *)title), *proposal = wide((const char *)name), *text = wide((const char *)filter);
    COMDLG_FILTERSPEC filters[16];
    int count = kind == GUI_OPEN_DIRECTORY ? 0 : read_filter(text, filters, 16);
    if (*title) IFileDialog_SetTitle(dialog, caption);
    if (saves && *name) IFileDialog_SetFileName(dialog, proposal);
    if (count) IFileDialog_SetFileTypes(dialog, (UINT)count, filters);
    if (saves && count) {
        // Files get the first ending when nobody writes one.
        WCHAR ending[32] = {0};
        for (int i = 0; i < 31 && filters[0].pszSpec[i + 2] && filters[0].pszSpec[i + 2] != ';'; i++) ending[i] = filters[0].pszSpec[i + 2];
        if (*ending != '*') IFileDialog_SetDefaultExtension(dialog, ending);
    }
    char *result = NULL;
    if (IFileDialog_Show(dialog, parent) >= 0) {
        IShellItem *item = NULL;
        IShellItemArray *all = NULL;
        DWORD found = 0;
        if (kind != GUI_OPEN_FILES) {
            if (IFileDialog_GetResult(dialog, &item) >= 0) {
                result = path_of(item);
                IShellItem_Release(item);
            }
        } else if (IFileOpenDialog_GetResults((IFileOpenDialog *)dialog, &all) >= 0) {
            IShellItemArray_GetCount(all, &found);
            for (DWORD i = 0; i < found; i++) {
                if (IShellItemArray_GetItemAt(all, i, &item) < 0) continue;
                char *path = path_of(item);
                IShellItem_Release(item);
                if (!path) continue;
                size_t used = result ? strlen(result) : 0;
                char *more = realloc(result, used + strlen(path) + 2);
                if (more) {
                    result = more;
                    sprintf(result + used, "%s%s", used ? "\n" : "", path);
                }
                free(path);
            }
            IShellItemArray_Release(all);
        }
    }
    for (int i = 0; i < count; i++) free((void *)filters[i].pszSpec);
    free(caption);
    free(proposal);
    free(text);
    IFileDialog_Release(dialog);
    return (uint8_t *)result;
}

// The usual message box, whose buttons get other names when it appears.
static const WCHAR *button_yes, *button_no;
static HHOOK button_hook;
static LRESULT CALLBACK name_buttons(int code, WPARAM w, LPARAM l) {
    if (code == HCBT_ACTIVATE && button_yes) {
        SetDlgItemTextW((HWND)w, IDOK, button_yes);
        // A box with one button gives it the number of the other.
        SetDlgItemTextW((HWND)w, IDCANCEL, *button_no ? button_no : button_yes);
        button_yes = NULL;
    }
    return CallNextHookEx(button_hook, code, w, l);
}
int32_t doom_gui_message(int64_t number, int32_t warning, const uint8_t *title, const uint8_t *text, const uint8_t *yes, const uint8_t *no) {
    gui_window *own = find(number);
    size_t size = strlen((const char *)title) + strlen((const char *)text) + 8;
    char *whole = malloc(size);
    if (!whole) return 0;
    snprintf(whole, size, "%s%s%s", (const char *)title, *title && *text ? "\n\n" : "", (const char *)text);
    WCHAR *content = wide(whole), *first = wide((const char *)yes), *second = wide((const char *)no);
    button_yes = first;
    button_no = second;
    button_hook = SetWindowsHookExW(WH_CBT, name_buttons, NULL, GetCurrentThreadId());
    int answer = MessageBoxW(own ? own->window : NULL, content, app_name, (UINT)((*no ? MB_OKCANCEL : MB_OK) | (warning ? MB_ICONWARNING : 0)));
    UnhookWindowsHookEx(button_hook);
    button_yes = button_no = NULL;
    free(content);
    free(first);
    free(second);
    free(whole);
    return answer == IDOK;
}

uint8_t *doom_gui_clipboard(void) {
    if (!OpenClipboard(mailbox)) return NULL;
    HANDLE data = GetClipboardData(CF_UNICODETEXT);
    WCHAR *text = data ? GlobalLock(data) : NULL;
    char *made = text ? narrow(text) : NULL;
    if (text) GlobalUnlock(data);
    CloseClipboard();
    return (uint8_t *)made;
}
void doom_gui_set_clipboard(const uint8_t *text) {
    WCHAR *value = wide((const char *)text);
    size_t size = (wcslen(value) + 1) * sizeof *value;
    HGLOBAL data = GlobalAlloc(GMEM_MOVEABLE, size);
    if (data && OpenClipboard(mailbox)) {
        memcpy(GlobalLock(data), value, size);
        GlobalUnlock(data);
        EmptyClipboard();
        // Windows owns the memory when this succeeds.
        if (SetClipboardData(CF_UNICODETEXT, data)) data = NULL;
        CloseClipboard();
    }
    if (data) GlobalFree(data);
    free(value);
}

bool doom_gui_open_link(const uint8_t *address) {
    WCHAR *value = wide((const char *)address);
    INT_PTR result = (INT_PTR)ShellExecuteW(NULL, L"open", value, NULL, NULL, SW_SHOWNORMAL);
    free(value);
    return result > 32;
}

void doom_gui_free(uint8_t *text) { free(text); }

#else
typedef int doom_gui_windows_is_empty;
#endif
