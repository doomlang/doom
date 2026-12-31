// Windows of Linux with GTK 3 and WebKitGTK. The libraries are opened while the
// program runs, so that it also starts, and can explain itself, without them.
#if defined(__linux__)
#define _GNU_SOURCE
#include "gui.h"

#include <dlfcn.h>
#include <limits.h>
#include <sys/syscall.h>
#include <unistd.h>

typedef struct gui_rect { int x, y, width, height; } gui_rect;
typedef struct gui_list { void *data; struct gui_list *next; } gui_list;
typedef struct gui_error { uint32_t domain; int code; char *message; } gui_error;
// GdkGeometry
typedef struct gui_limits { int min_width, min_height, max_width, max_height, base[2], step[2]; double aspect[2]; int gravity; } gui_limits;
typedef int (*gui_task)(void *);
typedef void (*gui_callback)(void);

// Every function with its result and arguments.
#define FUNCTIONS(F) \
    F(void, g_free, (void *)) \
    F(void *, g_malloc, (size_t)) \
    F(void, g_error_free, (gui_error *)) \
    F(void, g_slist_free, (gui_list *)) \
    F(unsigned, g_idle_add_full, (int, gui_task, void *, gui_callback)) \
    F(void, g_set_prgname, (const char *)) \
    F(void, g_set_application_name, (const char *)) \
    F(void *, g_object_ref_sink, (void *)) \
    F(void, g_object_unref, (void *)) \
    F(unsigned long, g_signal_connect_data, (void *, const char *, gui_callback, void *, gui_callback, int)) \
    F(void *, g_memory_input_stream_new_from_data, (void *, ptrdiff_t, void (*)(void *))) \
    F(int, gtk_init_check, (int *, char ***)) \
    F(void, gtk_main, (void)) \
    F(void, gtk_main_quit, (void)) \
    F(void *, gtk_window_new, (int)) \
    F(void, gtk_window_set_title, (void *, const char *)) \
    F(void, gtk_window_set_default_size, (void *, int, int)) \
    F(void, gtk_window_set_position, (void *, int)) \
    F(void, gtk_window_set_resizable, (void *, int)) \
    F(void, gtk_window_set_decorated, (void *, int)) \
    F(void, gtk_window_set_keep_above, (void *, int)) \
    F(void, gtk_window_set_geometry_hints, (void *, void *, gui_limits *, int)) \
    F(void, gtk_window_present, (void *)) \
    F(void, gtk_window_iconify, (void *)) \
    F(void, gtk_window_deiconify, (void *)) \
    F(void, gtk_window_maximize, (void *)) \
    F(void, gtk_window_unmaximize, (void *)) \
    F(int, gtk_window_is_maximized, (void *)) \
    F(int, gtk_window_is_active, (void *)) \
    F(void, gtk_window_fullscreen, (void *)) \
    F(void, gtk_window_unfullscreen, (void *)) \
    F(void, gtk_window_resize, (void *, int, int)) \
    F(void, gtk_window_get_size, (void *, int *, int *)) \
    F(void, gtk_window_move, (void *, int, int)) \
    F(void, gtk_window_begin_move_drag, (void *, int, int, int, uint32_t)) \
    F(void, gtk_window_add_accel_group, (void *, void *)) \
    F(void *, gtk_accel_group_new, (void)) \
    F(void *, gtk_box_new, (int, int)) \
    F(void, gtk_box_pack_start, (void *, void *, int, int, unsigned)) \
    F(void, gtk_container_add, (void *, void *)) \
    F(void, gtk_widget_show_all, (void *)) \
    F(void, gtk_widget_hide, (void *)) \
    F(void, gtk_widget_destroy, (void *)) \
    F(void, gtk_widget_grab_focus, (void *)) \
    F(int, gtk_widget_get_visible, (void *)) \
    F(int, gtk_widget_get_allocated_width, (void *)) \
    F(int, gtk_widget_get_allocated_height, (void *)) \
    F(void, gtk_widget_get_preferred_height, (void *, int *, int *)) \
    F(void, gtk_widget_set_size_request, (void *, int, int)) \
    F(void *, gtk_widget_get_window, (void *)) \
    F(void, gtk_widget_add_accelerator, (void *, const char *, void *, unsigned, int, int)) \
    F(void *, gtk_menu_bar_new, (void)) \
    F(void *, gtk_menu_new, (void)) \
    F(void *, gtk_menu_item_new_with_label, (const char *)) \
    F(void *, gtk_separator_menu_item_new, (void)) \
    F(void, gtk_menu_item_set_submenu, (void *, void *)) \
    F(void, gtk_menu_shell_append, (void *, void *)) \
    F(void *, gtk_message_dialog_new, (void *, int, int, int, const char *, ...)) \
    F(void, gtk_message_dialog_format_secondary_text, (void *, const char *, ...)) \
    F(void *, gtk_dialog_add_button, (void *, const char *, int)) \
    F(void, gtk_dialog_set_default_response, (void *, int)) \
    F(int, gtk_dialog_run, (void *)) \
    F(void *, gtk_file_chooser_native_new, (const char *, void *, int, const char *, const char *)) \
    F(int, gtk_native_dialog_run, (void *)) \
    F(void, gtk_file_chooser_set_select_multiple, (void *, int)) \
    F(void, gtk_file_chooser_set_do_overwrite_confirmation, (void *, int)) \
    F(void, gtk_file_chooser_set_current_name, (void *, const char *)) \
    F(void, gtk_file_chooser_add_filter, (void *, void *)) \
    F(gui_list *, gtk_file_chooser_get_filenames, (void *)) \
    F(void *, gtk_file_filter_new, (void)) \
    F(void, gtk_file_filter_set_name, (void *, const char *)) \
    F(void, gtk_file_filter_add_pattern, (void *, const char *)) \
    F(void *, gtk_clipboard_get, (void *)) \
    F(char *, gtk_clipboard_wait_for_text, (void *)) \
    F(void, gtk_clipboard_set_text, (void *, const char *, int)) \
    F(void, gtk_clipboard_store, (void *)) \
    F(int, gtk_show_uri_on_window, (void *, const char *, uint32_t, gui_error **)) \
    F(void *, gdk_atom_intern, (const char *, int)) \
    F(int, gdk_window_get_state, (void *)) \
    F(void *, gdk_display_get_default, (void)) \
    F(void *, gdk_display_get_default_seat, (void *)) \
    F(void *, gdk_seat_get_pointer, (void *)) \
    F(void, gdk_device_get_position, (void *, void **, int *, int *)) \
    F(void *, gdk_display_get_monitor_at_window, (void *, void *)) \
    F(void, gdk_monitor_get_workarea, (void *, gui_rect *)) \
    F(void *, webkit_web_context_get_default, (void)) \
    F(void, webkit_web_context_register_uri_scheme, (void *, const char *, gui_callback, void *, gui_callback)) \
    F(void *, webkit_web_context_get_security_manager, (void *)) \
    F(void, webkit_security_manager_register_uri_scheme_as_secure, (void *, const char *)) \
    F(void, webkit_security_manager_register_uri_scheme_as_cors_enabled, (void *, const char *)) \
    F(void *, webkit_user_content_manager_new, (void)) \
    F(int, webkit_user_content_manager_register_script_message_handler, (void *, const char *)) \
    F(void, webkit_user_content_manager_add_script, (void *, void *)) \
    F(void *, webkit_user_script_new, (const char *, int, int, const char *const *, const char *const *)) \
    F(void, webkit_user_script_unref, (void *)) \
    F(void *, webkit_javascript_result_get_js_value, (void *)) \
    F(int, jsc_value_is_string, (void *)) \
    F(char *, jsc_value_to_string, (void *)) \
    F(void *, webkit_web_view_new_with_user_content_manager, (void *)) \
    F(void *, webkit_web_view_get_settings, (void *)) \
    F(void, webkit_settings_set_enable_developer_extras, (void *, int)) \
    F(void, webkit_settings_set_enable_write_console_messages_to_stdout, (void *, int)) \
    F(void, webkit_web_view_load_uri, (void *, const char *)) \
    F(void, webkit_web_view_reload, (void *)) \
    F(const char *, webkit_web_view_get_uri, (void *)) \
    F(void, webkit_web_view_set_zoom_level, (void *, double)) \
    F(void *, webkit_web_view_get_inspector, (void *)) \
    F(void, webkit_web_inspector_show, (void *)) \
    F(void *, webkit_navigation_policy_decision_get_navigation_action, (void *)) \
    F(int, webkit_navigation_action_get_navigation_type, (void *)) \
    F(void *, webkit_navigation_action_get_request, (void *)) \
    F(void *, webkit_response_policy_decision_get_request, (void *)) \
    F(const char *, webkit_uri_request_get_uri, (void *)) \
    F(void, webkit_policy_decision_ignore, (void *)) \
    F(const char *, webkit_uri_scheme_request_get_uri, (void *)) \
    F(void *, webkit_uri_scheme_request_get_web_view, (void *)) \
    F(void *, webkit_uri_scheme_response_new, (void *, int64_t)) \
    F(void, webkit_uri_scheme_response_set_status, (void *, unsigned, const char *)) \
    F(void, webkit_uri_scheme_response_set_content_type, (void *, const char *)) \
    F(void, webkit_uri_scheme_response_set_http_headers, (void *, void *)) \
    F(void, webkit_uri_scheme_request_finish_with_response, (void *, void *)) \
    F(void *, soup_message_headers_new, (int)) \
    F(void, soup_message_headers_append, (void *, const char *, const char *))

// Only in some versions.
#define OPTIONAL(F) \
    F(int, webkit_response_policy_decision_is_main_frame_main_resource, (void *)) \
    F(void, webkit_web_view_evaluate_javascript, (void *, const char *, ptrdiff_t, const char *, const char *, void *, void *, void *)) \
    F(void, webkit_web_view_run_javascript, (void *, const char *, void *, void *, void *))

#define DECLARE(result, name, arguments) static result(*name) arguments;
FUNCTIONS(DECLARE)
OPTIONAL(DECLARE)

static bool load_functions(void) {
    const char *names[] = {"libwebkit2gtk-4.1.so.0", "libwebkit2gtk-4.0.so.37"};
    void *library = NULL;
    // The other libraries are found through this one.
    for (size_t i = 0; i < 2 && !library; i++) library = dlopen(names[i], RTLD_NOW | RTLD_LOCAL);
    if (!library) return false;
#define FIND(result, name, arguments) *(void **)&name = dlsym(library, #name);
#define NEED(result, name, arguments) FIND(result, name, arguments) if (!name) return false;
    FUNCTIONS(NEED)
    OPTIONAL(FIND)
    return webkit_web_view_evaluate_javascript || webkit_web_view_run_javascript;
}

typedef struct gui_window {
    int64_t id;
    void *window, *bar, *view;
    gui_limits limits;
    int width, height;
    bool resize_is_waiting, has_failed;
    struct gui_window *next;
} gui_window;

typedef struct gui_entry { int32_t kind, id, key, modifiers; char *title; } gui_entry;

static gui_window *windows;
static doom_gui_event on_event;
static void *event_context;
static gui_origins origins;
static gui_entry *entries;
static int entry_count;

static gui_window *find(int64_t id) {
    for (gui_window *own = windows; own; own = own->next) {
        if (own->id == id) return own;
    }
    return NULL;
}
static gui_window *by_view(void *view) {
    for (gui_window *own = windows; own; own = own->next) {
        if (own->view == view) return own;
    }
    return NULL;
}
static void tell(int32_t kind, int64_t window, int64_t a, int64_t b, const char *text) {
    if (window && !find(window)) return;
    on_event(event_context, kind, window, a, b, (const uint8_t *)(text ? text : ""));
}

// Windows are known to signals by their numbers, which stay valid when a window
// is destroyed.
static void connect(void *object, const char *signal, void *callback, int64_t number) {
    g_signal_connect_data(object, signal, (gui_callback)callback, (void *)(intptr_t)number, NULL, 0);
}
#define NUMBER(data) ((int64_t)(intptr_t)(data))

// Signals

static int wants_close(void *widget, void *event, void *data) {
    (void)widget, (void)event;
    tell(GUI_CLOSE, NUMBER(data), 0, 0, NULL);
    return 1;
}
static int got_focus(void *widget, void *event, void *data) {
    (void)widget, (void)event;
    tell(GUI_FOCUS, NUMBER(data), 1, 0, NULL);
    return 0;
}
static int lost_focus(void *widget, void *event, void *data) {
    (void)widget, (void)event;
    tell(GUI_FOCUS, NUMBER(data), 0, 0, NULL);
    return 0;
}
static int tell_size(void *data) {
    gui_window *own = find(NUMBER(data));
    if (!own) return 0;
    own->resize_is_waiting = false;
    tell(GUI_RESIZED, own->id, own->width, own->height, NULL);
    return 0;
}
// GTK is in the middle of its layout here, so the program hears of it afterwards.
static void was_resized(void *widget, gui_rect *size, void *data) {
    (void)widget;
    gui_window *own = find(NUMBER(data));
    if (!own || (own->width == size->width && own->height == size->height)) return;
    own->width = size->width;
    own->height = size->height;
    if (!own->resize_is_waiting) g_idle_add_full(0, tell_size, data, NULL);
    own->resize_is_waiting = true;
}
static void got_message(void *manager, void *result, void *data) {
    (void)manager;
    void *value = webkit_javascript_result_get_js_value(result);
    if (!jsc_value_is_string(value)) return;
    char *text = jsc_value_to_string(value);
    tell(GUI_MESSAGE, NUMBER(data), 0, 0, text);
    g_free(text);
}
static void load_changed(void *view, int event, void *data) {
    (void)view;
    gui_window *own = find(NUMBER(data));
    if (!own) return;
    if (event == 0) own->has_failed = false;
    if (event == 3 && !own->has_failed) tell(GUI_LOADED, own->id, 0, 0, NULL);
}
static int load_failed(void *view, int event, const char *address, gui_error *error, void *data) {
    (void)view, (void)event, (void)address;
    gui_window *own = find(NUMBER(data));
    // 102 and 302 are pages that were left or refused on purpose.
    if (!own || error->code == 102 || error->code == 302) return 1;
    own->has_failed = true;
    tell(GUI_FAILED, own->id, 0, 0, error->message);
    return 1;
}
static void has_crashed(void *view, int reason, void *data) {
    (void)reason;
    tell(GUI_FAILED, NUMBER(data), 0, 0, "the process of the page ended");
    if (find(NUMBER(data))) webkit_web_view_reload(view);
}
static int decide(void *view, void *decision, int kind, void *data) {
    void *request;
    bool leaves;
    if (kind == 2) {
        // Only the answer tells whether it is for the whole window or a frame.
        request = webkit_response_policy_decision_get_request(decision);
        const char *address = webkit_uri_request_get_uri(request), *shown = webkit_web_view_get_uri(view);
        leaves = webkit_response_policy_decision_is_main_frame_main_resource
            ? webkit_response_policy_decision_is_main_frame_main_resource(decision)
            : shown && !strcmp(address, shown);
    } else {
        void *action = webkit_navigation_policy_decision_get_navigation_action(decision);
        request = webkit_navigation_action_get_request(action);
        // Clicked links, and everything that wants a window of its own.
        leaves = kind == 1 || webkit_navigation_action_get_navigation_type(action) == 0;
    }
    const char *address = webkit_uri_request_get_uri(request);
    if (!leaves || (kind != 1 && gui_is_allowed(&origins, address))) return 0;
    char *copy = gui_copy(address);
    webkit_policy_decision_ignore(decision);
    tell(GUI_LINK, NUMBER(data), 0, 0, copy);
    free(copy);
    return 1;
}

// The files of the program

static void *current_request;
static void got_request(void *request, void *data) {
    (void)data;
    gui_window *own = by_view(webkit_uri_scheme_request_get_web_view(request));
    current_request = request;
    // A window that is just being closed gets an empty answer.
    if (own) tell(GUI_REQUEST, own->id, (int64_t)(intptr_t)request, 0, webkit_uri_scheme_request_get_uri(request));
    if (current_request) {
        doom_gui_respond((int64_t)(intptr_t)request, 404, (const uint8_t *)"text/plain", (const uint8_t *)"", (const uint8_t *)"", 0);
    }
}

void doom_gui_respond(int64_t request, int32_t status, const uint8_t *type, const uint8_t *policy, const uint8_t *bytes, uintptr_t length) {
    void *task = (void *)(intptr_t)request;
    if (!task || task != current_request) return;
    current_request = NULL;
    void *copy = g_malloc(length + 1);
    if (length) memcpy(copy, bytes, length);
    void *stream = g_memory_input_stream_new_from_data(copy, (ptrdiff_t)length, g_free);
    void *response = webkit_uri_scheme_response_new(stream, (int64_t)length);
    void *headers = soup_message_headers_new(1);
    // With headers, the type below is only a fallback.
    soup_message_headers_append(headers, "Content-Type", (const char *)type);
    soup_message_headers_append(headers, "Cache-Control", "no-cache");
    soup_message_headers_append(headers, "X-Content-Type-Options", "nosniff");
    if (*policy) soup_message_headers_append(headers, "Content-Security-Policy", (const char *)policy);
    webkit_uri_scheme_response_set_status(response, (unsigned)status, NULL);
    webkit_uri_scheme_response_set_content_type(response, (const char *)type);
    // The response owns the headers from here on.
    webkit_uri_scheme_response_set_http_headers(response, headers);
    webkit_uri_scheme_request_finish_with_response(task, response);
    g_object_unref(response);
    g_object_unref(stream);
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
        entries[entry_count++] = (gui_entry){kind, id, key, modifiers, gui_copy((const char *)title)};
    }
}
static void chose(void *item, void *data) {
    (void)item;
    tell(GUI_MENU, 0, NUMBER(data), 0, NULL);
}
static void *make_menus(void *window) {
    void *bar = gtk_menu_bar_new(), *keys = gtk_accel_group_new(), *menu = NULL;
    gtk_window_add_accel_group(window, keys);
    for (int i = 0; i < entry_count; i++) {
        gui_entry *entry = &entries[i];
        void *item = entry->kind == GUI_MENU_LINE ? gtk_separator_menu_item_new() : gtk_menu_item_new_with_label(entry->title);
        if (entry->kind == GUI_MENU_TITLE) {
            menu = gtk_menu_new();
            gtk_menu_item_set_submenu(item, menu);
            gtk_menu_shell_append(bar, item);
            continue;
        }
        gtk_menu_shell_append(menu, item);
        if (entry->kind == GUI_MENU_LINE) continue;
        connect(item, "activate", (void *)chose, entry->id);
        if (entry->key) {
            unsigned code = (unsigned)entry->key;
            if (code >= 0x100) code = 0xffbe + code - 0x101;
            else if (code >= 'A' && code <= 'Z') code += 32;
            int held = (entry->modifiers & GUI_KEY_SHIFT ? 1 : 0) | (entry->modifiers & GUI_KEY_MAIN ? 4 : 0) | (entry->modifiers & GUI_KEY_ALT ? 8 : 0);
            gtk_widget_add_accelerator(item, "activate", keys, code, held, 1);
        }
    }
    g_object_unref(keys);
    return bar;
}

// The program

int32_t doom_gui_start(const uint8_t *name, const uint8_t *origin, doom_gui_event event, void *context) {
    if (syscall(SYS_gettid) != getpid()) return 1;
    if (!load_functions()) return 2;
    on_event = event;
    event_context = context;
    gui_add_origin(&origins, (const char *)origin);
    g_set_prgname((const char *)name);
    g_set_application_name((const char *)name);
    if (!gtk_init_check(NULL, NULL)) return 1;
    void *web = webkit_web_context_get_default();
    webkit_web_context_register_uri_scheme(web, "app", (gui_callback)got_request, NULL, NULL);
    void *security = webkit_web_context_get_security_manager(web);
    webkit_security_manager_register_uri_scheme_as_secure(security, "app");
    webkit_security_manager_register_uri_scheme_as_cors_enabled(security, "app");
    return 0;
}

void doom_gui_allow(const uint8_t *origin) { gui_add_origin(&origins, (const char *)origin); }
void doom_gui_run(void) { gtk_main(); }
void doom_gui_stop(void) { gtk_main_quit(); }

static int woken(void *data) {
    (void)data;
    tell(GUI_WAKE, 0, 0, 0, NULL);
    return 0;
}
void doom_gui_wake(void) { g_idle_add_full(0, woken, NULL, NULL); }

// Windows

// The menu bar is part of the window, but not of the size that programs give.
static int bar_height(gui_window *own) {
    int least = 0, usual = 0;
    if (own->bar) gtk_widget_get_preferred_height(own->bar, &least, &usual);
    return usual;
}

bool doom_gui_open(int64_t number, const uint8_t *title, int32_t width, int32_t height, uint32_t flags, const uint8_t *script) {
    gui_window *own = calloc(1, sizeof *own);
    if (!own) return false;
    own->id = number;
    own->window = gtk_window_new(0);
    own->limits.max_width = own->limits.max_height = SHRT_MAX;
    void *box = gtk_box_new(1, 0);
    gtk_container_add(own->window, box);
    if (entry_count && !(flags & GUI_FRAMELESS)) {
        own->bar = make_menus(own->window);
        gtk_box_pack_start(box, own->bar, 0, 0, 0);
    }

    void *manager = webkit_user_content_manager_new();
    connect(manager, "script-message-received::doom", (void *)got_message, number);
    webkit_user_content_manager_register_script_message_handler(manager, "doom");
    void *code = webkit_user_script_new((const char *)script, 1, 0, NULL, NULL);
    webkit_user_content_manager_add_script(manager, code);
    webkit_user_script_unref(code);
    own->view = webkit_web_view_new_with_user_content_manager(manager);
    g_object_unref(manager);
    if (flags & GUI_INSPECTOR) {
        void *settings = webkit_web_view_get_settings(own->view);
        webkit_settings_set_enable_developer_extras(settings, 1);
        webkit_settings_set_enable_write_console_messages_to_stdout(settings, 1);
    }
    gtk_box_pack_start(box, own->view, 1, 1, 0);
    own->next = windows;
    windows = own;

    connect(own->window, "delete-event", (void *)wants_close, number);
    connect(own->window, "focus-in-event", (void *)got_focus, number);
    connect(own->window, "focus-out-event", (void *)lost_focus, number);
    connect(own->view, "size-allocate", (void *)was_resized, number);
    connect(own->view, "load-changed", (void *)load_changed, number);
    connect(own->view, "load-failed", (void *)load_failed, number);
    connect(own->view, "web-process-terminated", (void *)has_crashed, number);
    connect(own->view, "decide-policy", (void *)decide, number);

    gtk_window_set_title(own->window, (const char *)title);
    gtk_window_set_position(own->window, 1);
    if (flags & GUI_FRAMELESS) gtk_window_set_decorated(own->window, 0);
    if (flags & GUI_ON_TOP) gtk_window_set_keep_above(own->window, 1);
    gtk_widget_show_all(box);
    if (flags & GUI_RESIZABLE) {
        gtk_window_set_default_size(own->window, width, height + bar_height(own));
    } else {
        gtk_window_set_resizable(own->window, 0);
        gtk_widget_set_size_request(own->view, width, height);
    }
    gtk_widget_grab_focus(own->view);
    if (!(flags & GUI_HIDDEN)) gtk_window_present(own->window);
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
    gtk_widget_destroy(own->window);
    free(own);
    on_event(event_context, GUI_CLOSED, number, 0, 0, (const uint8_t *)"");
}

static bool is_fullscreen(gui_window *own) {
    void *inner = gtk_widget_get_window(own->window);
    return inner && gdk_window_get_state(inner) & 16;
}

static void set_limits(gui_window *own) {
    gui_limits limits = own->limits;
    int more = bar_height(own);
    limits.min_height += more;
    if (limits.max_height < SHRT_MAX) limits.max_height += more;
    gtk_window_set_geometry_hints(own->window, NULL, &limits, 2 | 4);
}

void doom_gui_order(int64_t number, int32_t order, int64_t a, int64_t b) {
    gui_window *own = find(number);
    if (!own) return;
    void *window = own->window;
    switch (order) {
    case GUI_SHOW:
    case GUI_FOCUS_WINDOW: gtk_window_present(window); break;
    case GUI_HIDE: gtk_widget_hide(window); break;
    case GUI_MINIMIZE: gtk_window_iconify(window); break;
    case GUI_MAXIMIZE: gtk_window_maximize(window); break;
    case GUI_RESTORE:
        gtk_window_deiconify(window);
        if (is_fullscreen(own)) gtk_window_unfullscreen(window);
        else gtk_window_unmaximize(window);
        break;
    case GUI_FULLSCREEN:
        if (a) gtk_window_fullscreen(window);
        else gtk_window_unfullscreen(window);
        break;
    case GUI_SIZE: gtk_window_resize(window, (int)a, (int)b + bar_height(own)); break;
    case GUI_MIN_SIZE:
        own->limits.min_width = (int)a;
        own->limits.min_height = (int)b;
        set_limits(own);
        break;
    case GUI_MAX_SIZE:
        own->limits.max_width = a > 0 ? (int)a : SHRT_MAX;
        own->limits.max_height = b > 0 ? (int)b : SHRT_MAX;
        set_limits(own);
        break;
    case GUI_CENTER: {
        void *inner = gtk_widget_get_window(window);
        void *monitor = inner ? gdk_display_get_monitor_at_window(gdk_display_get_default(), inner) : NULL;
        if (!monitor) break;
        gui_rect area;
        int width, height;
        gdk_monitor_get_workarea(monitor, &area);
        gtk_window_get_size(window, &width, &height);
        gtk_window_move(window, area.x + (area.width - width) / 2, area.y + (area.height - height) / 2);
        break;
    }
    case GUI_POSITION: gtk_window_move(window, (int)a, (int)b); break;
    case GUI_SET_ON_TOP: gtk_window_set_keep_above(window, a != 0); break;
    case GUI_DRAG: {
        int x = 0, y = 0;
        gdk_device_get_position(gdk_seat_get_pointer(gdk_display_get_default_seat(gdk_display_get_default())), NULL, &x, &y);
        gtk_window_begin_move_drag(window, 1, x, y, 0);
        break;
    }
    case GUI_DESTROY: destroy(own); break;
    case GUI_RELOAD: webkit_web_view_reload(own->view); break;
    case GUI_ZOOM: webkit_web_view_set_zoom_level(own->view, (double)a / 100); break;
    case GUI_OPEN_INSPECTOR: webkit_web_inspector_show(webkit_web_view_get_inspector(own->view)); break;
    default: break;
    }
}

int64_t doom_gui_fact(int64_t number, int32_t fact) {
    gui_window *own = find(number);
    if (!own) return 0;
    switch (fact) {
    case GUI_WIDTH: return gtk_widget_get_allocated_width(own->view);
    case GUI_HEIGHT: return gtk_widget_get_allocated_height(own->view);
    case GUI_IS_MAXIMIZED: return gtk_window_is_maximized(own->window) != 0;
    case GUI_IS_FULLSCREEN: return is_fullscreen(own);
    case GUI_IS_VISIBLE: return gtk_widget_get_visible(own->window) != 0;
    case GUI_IS_FOCUSED: return gtk_window_is_active(own->window) != 0;
    default: return 0;
    }
}

void doom_gui_set_text(int64_t number, int32_t what, const uint8_t *text) {
    gui_window *own = find(number);
    if (!own) return;
    const char *value = (const char *)text;
    if (what == GUI_TITLE) gtk_window_set_title(own->window, value);
    else if (what == GUI_ADDRESS) webkit_web_view_load_uri(own->view, value);
    else if (webkit_web_view_evaluate_javascript) webkit_web_view_evaluate_javascript(own->view, value, -1, NULL, NULL, NULL, NULL, NULL);
    else webkit_web_view_run_javascript(own->view, value, NULL, NULL, NULL);
}

// Dialogs, the clipboard, and links

// "Images|png,jpg|Text|txt" has a name before every list of endings.
static void add_filters(void *dialog, const char *filter) {
    char *copy = gui_copy(filter), *rest = copy;
    while (rest && *rest) {
        char *name = strsep(&rest, "|"), *endings = rest ? strsep(&rest, "|") : NULL;
        if (!endings) break;
        void *made = gtk_file_filter_new();
        gtk_file_filter_set_name(made, name);
        for (char *ending; (ending = strsep(&endings, ","));) {
            char pattern[64];
            snprintf(pattern, sizeof pattern, strcmp(ending, "*") ? "*.%s" : "%s", ending);
            gtk_file_filter_add_pattern(made, pattern);
            for (char *at = pattern; *at; at++) {
                if (*at >= 'a' && *at <= 'z') *at -= 32;
            }
            gtk_file_filter_add_pattern(made, pattern);
        }
        gtk_file_chooser_add_filter(dialog, made);
    }
    free(copy);
}

uint8_t *doom_gui_file_dialog(int64_t number, int32_t kind, const uint8_t *title, const uint8_t *name, const uint8_t *filter) {
    gui_window *own = find(number);
    bool saves = kind == GUI_SAVE_FILE;
    const char *usual = saves ? "Save" : kind == GUI_OPEN_DIRECTORY ? "Choose a Folder" : "Open";
    void *dialog = gtk_file_chooser_native_new(*title ? (const char *)title : usual, own ? own->window : NULL,
        saves ? 1 : kind == GUI_OPEN_DIRECTORY ? 2 : 0, NULL, NULL);
    gtk_file_chooser_set_select_multiple(dialog, kind == GUI_OPEN_FILES);
    gtk_file_chooser_set_do_overwrite_confirmation(dialog, 1);
    if (saves && *name) gtk_file_chooser_set_current_name(dialog, (const char *)name);
    if (kind != GUI_OPEN_DIRECTORY) add_filters(dialog, (const char *)filter);
    char *result = NULL;
    if (gtk_native_dialog_run(dialog) == -3) {
        gui_list *all = gtk_file_chooser_get_filenames(dialog);
        size_t size = 1, at = 0;
        for (gui_list *one = all; one; one = one->next) size += strlen(one->data) + 1;
        result = calloc(1, size);
        for (gui_list *one = all; one; one = one->next) {
            if (result) at += (size_t)snprintf(result + at, size - at, "%s%s", at ? "\n" : "", (char *)one->data);
            g_free(one->data);
        }
        g_slist_free(all);
        if (result && !*result) {
            free(result);
            result = NULL;
        }
    }
    g_object_unref(dialog);
    return (uint8_t *)result;
}

int32_t doom_gui_message(int64_t number, int32_t warning, const uint8_t *title, const uint8_t *text, const uint8_t *yes, const uint8_t *no) {
    gui_window *own = find(number);
    void *dialog = gtk_message_dialog_new(own ? own->window : NULL, 1, warning ? 1 : 0, 0, "%s", (const char *)title);
    gtk_message_dialog_format_secondary_text(dialog, "%s", (const char *)text);
    if (*no) gtk_dialog_add_button(dialog, (const char *)no, 0);
    gtk_dialog_add_button(dialog, (const char *)yes, 1);
    gtk_dialog_set_default_response(dialog, 1);
    int answer = gtk_dialog_run(dialog);
    gtk_widget_destroy(dialog);
    return answer == 1;
}

static void *clipboard(void) { return gtk_clipboard_get(gdk_atom_intern("CLIPBOARD", 0)); }

uint8_t *doom_gui_clipboard(void) {
    char *found = gtk_clipboard_wait_for_text(clipboard());
    if (!found) return NULL;
    char *copy = gui_copy(found);
    g_free(found);
    return (uint8_t *)copy;
}
void doom_gui_set_clipboard(const uint8_t *text) {
    gtk_clipboard_set_text(clipboard(), (const char *)text, -1);
    gtk_clipboard_store(clipboard());
}

bool doom_gui_open_link(const uint8_t *address) {
    gui_error *error = NULL;
    bool is_fine = gtk_show_uri_on_window(NULL, (const char *)address, 0, &error);
    if (error) g_error_free(error);
    return is_fine;
}

void doom_gui_free(uint8_t *text) { free(text); }

#else
typedef int doom_gui_linux_is_empty;
#endif
