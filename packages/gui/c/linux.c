// Windows of Linux with GTK 3 and WebKitGTK. The libraries are opened while the
// program runs, so that it also starts, and can explain itself, without them.
#if defined(__linux__)
#define _GNU_SOURCE
#include "gui.h"

#include <dlfcn.h>
#include <libintl.h>
#include <limits.h>
#include <sys/syscall.h>
#include <unistd.h>

typedef struct gui_rect { int x, y, width, height; } gui_rect;
typedef struct gui_list { void *data; struct gui_list *next; } gui_list;
typedef struct gui_error { uint32_t domain; int code; char *message; } gui_error;
// GdkGeometry
typedef struct gui_limits { int min_width, min_height, max_width, max_height, base[2], step[2]; double aspect[2]; int gravity; } gui_limits;
typedef struct gui_color { double red, green, blue, alpha; } gui_color;
typedef struct gui_event { int type; void *window; int8_t was_sent; } gui_event;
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
    F(const char *, soup_message_headers_get_one, (void *, const char *)) \
    F(const char *, g_type_name_from_instance, (void *)) \
    F(void, g_object_set, (void *, const char *, ...)) \
    F(void, g_object_get, (void *, const char *, ...)) \
    F(void *, g_object_ref, (void *)) \
    F(char *, g_filename_to_uri, (const char *, const char *, gui_error **)) \
    F(char *, g_filename_from_uri, (const char *, char **, gui_error **)) \
    F(char *, g_path_get_dirname, (const char *)) \
    F(void, g_strfreev, (char **)) \
    F(const char *, g_get_user_runtime_dir, (void)) \
    F(void *, g_file_new_for_path, (const char *)) \
    F(int, g_file_trash, (void *, void *, gui_error **)) \
    F(void *, g_bus_get_sync, (int, void *, gui_error **)) \
    F(void *, g_dbus_connection_call_sync, (void *, const char *, const char *, const char *, const char *, void *, void *, int, int, void *, gui_error **)) \
    F(unsigned, g_dbus_connection_signal_subscribe, (void *, const char *, const char *, const char *, const char *, const char *, int, gui_callback, void *, gui_callback)) \
    F(int, g_dbus_connection_emit_signal, (void *, const char *, const char *, const char *, const char *, void *, gui_error **)) \
    F(void *, g_variant_new_parsed, (const char *, ...)) \
    F(void, g_variant_get, (void *, const char *, ...)) \
    F(void, g_variant_unref, (void *)) \
    F(void *, gdk_pixbuf_loader_new, (void)) \
    F(int, gdk_pixbuf_loader_write, (void *, const uint8_t *, size_t, gui_error **)) \
    F(int, gdk_pixbuf_loader_close, (void *, gui_error **)) \
    F(void *, gdk_pixbuf_loader_get_pixbuf, (void *)) \
    F(void, gtk_window_set_default_icon, (void *)) \
    F(void, gtk_window_set_icon, (void *, void *)) \
    F(void *, gtk_status_icon_new_from_pixbuf, (void *)) \
    F(void, gtk_status_icon_set_from_pixbuf, (void *, void *)) \
    F(void, gtk_status_icon_set_tooltip_text, (void *, const char *)) \
    F(void, gtk_status_icon_set_visible, (void *, int)) \
    F(void, gtk_status_icon_position_menu, (void *, int *, int *, int *, void *)) \
    F(void, gtk_menu_popup, (void *, void *, void *, void *, void *, unsigned, uint32_t)) \
    F(void, gtk_menu_popup_at_rect, (void *, void *, const gui_rect *, int, int, void *)) \
    F(void *, gtk_check_menu_item_new_with_label, (const char *)) \
    F(void, gtk_check_menu_item_set_active, (void *, int)) \
    F(void, gtk_widget_set_sensitive, (void *, int)) \
    F(void, gtk_widget_set_opacity, (void *, double)) \
    F(void, gtk_widget_set_visual, (void *, void *)) \
    F(void, gtk_widget_set_app_paintable, (void *, int)) \
    F(void, gtk_widget_input_shape_combine_region, (void *, void *)) \
    F(int, gtk_widget_get_scale_factor, (void *)) \
    F(void, gtk_box_reorder_child, (void *, void *, int)) \
    F(void, gtk_window_remove_accel_group, (void *, void *)) \
    F(void, gtk_window_set_skip_taskbar_hint, (void *, int)) \
    F(void, gtk_window_set_urgency_hint, (void *, int)) \
    F(void, gtk_window_set_transient_for, (void *, void *)) \
    F(void, gtk_window_get_position, (void *, int *, int *)) \
    F(void *, gtk_settings_get_default, (void)) \
    F(void *, gtk_print_settings_new, (void)) \
    F(void, gtk_print_settings_set, (void *, const char *, const char *)) \
    F(void, gtk_print_settings_set_printer, (void *, const char *)) \
    F(char **, gtk_selection_data_get_uris, (void *)) \
    F(void *, gdk_screen_get_default, (void)) \
    F(void *, gdk_screen_get_rgba_visual, (void *)) \
    F(void *, gdk_get_default_root_window, (void)) \
    F(void, gdk_window_add_filter, (void *, int (*)(void *, void *, void *), void *)) \
    F(void *, gdk_window_get_device_position, (void *, void *, int *, int *, int *)) \
    F(void *, gdk_event_new, (int)) \
    F(void, gdk_event_set_device, (void *, void *)) \
    F(void, gdk_event_free, (void *)) \
    F(int, gdk_display_get_n_monitors, (void *)) \
    F(void *, gdk_display_get_monitor, (void *, int)) \
    F(void *, gdk_display_get_primary_monitor, (void *)) \
    F(void, gdk_monitor_get_geometry, (void *, gui_rect *)) \
    F(int, gdk_monitor_get_scale_factor, (void *)) \
    F(void *, cairo_region_create, (void)) \
    F(void, cairo_region_destroy, (void *)) \
    F(int, cairo_surface_write_to_png, (void *, const char *)) \
    F(void, cairo_surface_destroy, (void *)) \
    F(void, webkit_web_view_set_background_color, (void *, const gui_color *)) \
    F(void, webkit_web_view_execute_editing_command, (void *, const char *)) \
    F(void, webkit_web_view_go_back, (void *)) \
    F(void, webkit_web_view_go_forward, (void *)) \
    F(void, webkit_web_view_get_snapshot, (void *, int, int, void *, void *, void *)) \
    F(void *, webkit_web_view_get_snapshot_finish, (void *, void *, gui_error **)) \
    F(void *, webkit_print_operation_new, (void *)) \
    F(void, webkit_print_operation_set_print_settings, (void *, void *)) \
    F(int, webkit_print_operation_run_dialog, (void *, void *)) \
    F(void, webkit_print_operation_print, (void *)) \
    F(int, webkit_user_media_permission_is_for_audio_device, (void *)) \
    F(int, webkit_user_media_permission_is_for_video_device, (void *)) \
    F(void, webkit_permission_request_allow, (void *)) \
    F(void, webkit_permission_request_deny, (void *)) \
    F(void, soup_message_headers_append, (void *, const char *, const char *))

// Only in some versions.
#define OPTIONAL(F) \
    F(void *, webkit_uri_scheme_request_get_http_headers, (void *)) \
    F(void *, gdk_x11_display_get_xdisplay, (void *)) \
    F(void, gdk_x11_display_error_trap_push, (void *)) \
    F(int, gdk_x11_display_error_trap_pop, (void *)) \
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
    void *window, *box, *bar, *keys, *view;
    gui_limits limits;
    int width, height, x, y;
    uint32_t flags;
    // Files that are being dragged over the page.
    char *dragged;
    bool resize_is_waiting, has_failed;
    struct gui_window *next;
} gui_window;

static gui_window *windows;
static doom_gui_event on_event;
static void *event_context;
static gui_origins origins;
static char *app_name, *app_identifier, *icon_file;
static uint32_t permissions;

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
static int was_moved(void *widget, void *event, void *data) {
    (void)event;
    gui_window *own = find(NUMBER(data));
    int x = 0, y = 0;
    gtk_window_get_position(widget, &x, &y);
    if (own && (x != own->x || y != own->y)) {
        own->x = x;
        own->y = y;
        tell(GUI_MOVED, own->id, x, y, NULL);
    }
    return 0;
}

// Files that are dropped onto a page. The view asks for them while they are over
// it, and gives the page its own event.
static void got_dragged(void *view, void *drag, int x, int y, void *selection, unsigned info, unsigned time, void *data) {
    (void)view, (void)drag, (void)x, (void)y, (void)info, (void)time;
    gui_window *own = find(NUMBER(data));
    char **addresses = own ? gtk_selection_data_get_uris(selection) : NULL;
    if (!addresses) return;
    char *paths = NULL;
    size_t size = 0;
    for (char **one = addresses; *one; one++) {
        char *path = g_filename_from_uri(*one, NULL, NULL);
        if (!path) continue;
        char *more = realloc(paths, size + strlen(path) + 2);
        if (more) {
            paths = more;
            size += (size_t)sprintf(paths + size, "%s%s", size ? "\n" : "", path);
        }
        g_free(path);
    }
    g_strfreev(addresses);
    free(own->dragged);
    own->dragged = paths;
}
typedef struct gui_drop { int64_t window; int x, y; char *paths; } gui_drop;
static int tell_dropped(void *data) {
    gui_drop *drop = data;
    tell(GUI_DROPPED, drop->window, drop->x, drop->y, drop->paths);
    free(drop->paths);
    free(drop);
    return 0;
}
static int got_drop(void *view, void *drag, int x, int y, unsigned time, void *data) {
    (void)view, (void)drag, (void)time;
    gui_window *own = find(NUMBER(data));
    gui_drop *drop = own && own->dragged ? calloc(1, sizeof *drop) : NULL;
    if (drop) {
        *drop = (gui_drop){own->id, x, y, own->dragged};
        own->dragged = NULL;
        g_idle_add_full(0, tell_dropped, drop, NULL);
    }
    return 0;
}
static int wants_permission(void *view, void *request, void *data) {
    (void)view, (void)data;
    const char *kind = g_type_name_from_instance(request);
    uint32_t wanted = 0;
    if (!strcmp(kind, "WebKitUserMediaPermissionRequest")) {
        if (webkit_user_media_permission_is_for_audio_device(request)) wanted |= GUI_MICROPHONE;
        if (webkit_user_media_permission_is_for_video_device(request)) wanted |= GUI_CAMERA;
    } else if (!strcmp(kind, "WebKitGeolocationPermissionRequest")) {
        wanted = GUI_LOCATION;
    }
    if (wanted && (permissions & wanted) == wanted) webkit_permission_request_allow(request);
    else webkit_permission_request_deny(request);
    return 1;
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
    // Files that the page makes, which are saved.
    if (!strncmp(address, "blob:", 5)) address += 5;
    if (!leaves || (kind != 1 && (gui_is_allowed(&origins, address) || !strncmp(address, "data:", 5)))) return 0;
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
    void *headers = webkit_uri_scheme_request_get_http_headers ? webkit_uri_scheme_request_get_http_headers(request) : NULL;
    const char *range = headers ? soup_message_headers_get_one(headers, "Range") : NULL, *address = webkit_uri_scheme_request_get_uri(request);
    size_t size = strlen(address) + (range ? strlen(range) : 0) + 2;
    char *both = own ? malloc(size) : NULL;
    if (both) {
        snprintf(both, size, "%s\n%s", address, range ? range : "");
        tell(GUI_REQUEST, own->id, (int64_t)(intptr_t)request, 0, both);
    }
    free(both);
    if (current_request) doom_gui_respond((int64_t)(intptr_t)request, 404, (const uint8_t *)"Content-Type: text/plain\n", (const uint8_t *)"", 0);
}

static void add_header(void *headers, const char *name, const char *value) { soup_message_headers_append(headers, name, value); }

void doom_gui_respond(int64_t request, int32_t status, const uint8_t *lines, const uint8_t *bytes, uintptr_t length) {
    void *task = (void *)(intptr_t)request;
    if (!task || task != current_request) return;
    current_request = NULL;
    void *copy = g_malloc(length + 1);
    if (length) memcpy(copy, bytes, length);
    void *stream = g_memory_input_stream_new_from_data(copy, (ptrdiff_t)length, g_free);
    void *response = webkit_uri_scheme_response_new(stream, (int64_t)length);
    void *headers = soup_message_headers_new(1);
    gui_each_header((const char *)lines, add_header, headers);
    // Some versions look here, and others at the headers.
    const char *type = soup_message_headers_get_one(headers, "Content-Type");
    if (type) webkit_uri_scheme_response_set_content_type(response, type);
    webkit_uri_scheme_response_set_status(response, (unsigned)status, NULL);
    // The response owns the headers from here on.
    webkit_uri_scheme_response_set_http_headers(response, headers);
    webkit_uri_scheme_request_finish_with_response(task, response);
    g_object_unref(response);
    g_object_unref(stream);
}

// Menus

static void chose(void *item, void *data) {
    (void)item;
    tell(GUI_MENU, 0, NUMBER(data) & 0xfffff, NUMBER(data) >> 20, NULL);
}
static void do_role(void *item, void *data) {
    static const char *const edits[] = {"", "Undo", "Redo", "Cut", "Copy", "Paste", "SelectAll"};
    (void)item;
    int role = (int)NUMBER(data);
    if (role == GUI_ROLE_QUIT) {
        tell(GUI_QUIT, 0, 0, 0, NULL);
        return;
    }
    gui_window *own = windows;
    while (own && !gtk_window_is_active(own->window)) own = own->next;
    // While its menu is open, no window is active.
    if (!own) own = windows;
    if (!own) return;
    if (role <= GUI_SELECT_ALL) webkit_web_view_execute_editing_command(own->view, edits[role]);
    else if (role == GUI_ROLE_MINIMIZE) doom_gui_order(own->id, GUI_MINIMIZE, 0, 0);
    else if (role == GUI_ROLE_MAXIMIZE) doom_gui_order(own->id, gtk_window_is_maximized(own->window) ? GUI_RESTORE : GUI_MAXIMIZE, 0, 0);
    else if (role == GUI_ROLE_FULLSCREEN) doom_gui_order(own->id, GUI_FULLSCREEN, !doom_gui_fact(own->id, GUI_IS_FULLSCREEN), 0);
    else if (role == GUI_ROLE_CLOSE) tell(GUI_CLOSE, own->id, 0, 0, NULL);
}

static unsigned key_symbol(int32_t key) {
    static const unsigned named[] = {0xff52, 0xff54, 0xff51, 0xff53, 0xff0d, 0xff1b, 0xff09, 0xff08, 0xffff, 0xff50, 0xff57, 0xff55, 0xff56};
    if (key >= GUI_UP && key <= GUI_PAGE_DOWN) return named[key - GUI_UP];
    if (key >= 0x100) return 0xffbe + (unsigned)key - 0x101;
    return (unsigned)(key >= 'A' && key <= 'Z' ? key + 32 : key);
}
static int held_keys(int32_t modifiers) {
    return (modifiers & GUI_KEY_SHIFT ? 1 : 0) | (modifiers & (GUI_KEY_MAIN | GUI_KEY_CONTROL) ? 4 : 0) | (modifiers & GUI_KEY_ALT ? 8 : 0);
}

static void fill_menu(void *menu, int name, int *at, void *keys) {
    while (*at < menus[name].count) {
        const gui_entry *entry = &menus[name].items[(*at)++];
        if (entry->kind == GUI_MENU_END) return;
        void *item = entry->kind == GUI_MENU_LINE ? gtk_separator_menu_item_new()
            : entry->modifiers & GUI_CHECKABLE    ? gtk_check_menu_item_new_with_label(entry->title)
                                                  : gtk_menu_item_new_with_label(entry->title);
        gtk_menu_shell_append(menu, item);
        if (entry->kind == GUI_MENU_LINE) continue;
        if (entry->kind == GUI_MENU_TITLE) {
            void *inner = gtk_menu_new();
            gtk_menu_item_set_submenu(item, inner);
            fill_menu(inner, name, at, keys);
            continue;
        }
        if (entry->modifiers & GUI_DISABLED) gtk_widget_set_sensitive(item, 0);
        // Before anybody listens, because this counts as a choice.
        if (entry->modifiers & GUI_CHECKED) gtk_check_menu_item_set_active(item, 1);
        if (entry->kind == GUI_MENU_ROLE) connect(item, "activate", (void *)do_role, entry->id);
        else connect(item, "activate", (void *)chose, entry->id | (int64_t)name << 20);
        if (entry->key && keys) gtk_widget_add_accelerator(item, "activate", keys, key_symbol(entry->key), held_keys(entry->modifiers), 1);
    }
}
static void show_bar(gui_window *own) {
    if (own->bar) {
        gtk_widget_destroy(own->bar);
        gtk_window_remove_accel_group(own->window, own->keys);
        own->bar = own->keys = NULL;
    }
    if (!menus[GUI_BAR].count || own->flags & GUI_FRAMELESS) return;
    int at = 0;
    own->bar = gtk_menu_bar_new();
    own->keys = gtk_accel_group_new();
    gtk_window_add_accel_group(own->window, own->keys);
    // The window keeps it.
    g_object_unref(own->keys);
    fill_menu(own->bar, GUI_BAR, &at, own->keys);
    gtk_box_pack_start(own->box, own->bar, 0, 0, 0);
    gtk_box_reorder_child(own->box, own->bar, 0);
    gtk_widget_show_all(own->bar);
}

static void show_tray_menu(void);
static void use_menu(int name) {
    if (name == GUI_TRAY_MENU) show_tray_menu();
    for (gui_window *own = windows; own && name == GUI_BAR; own = own->next) show_bar(own);
}

static void pop_up(gui_window *own) {
    static void *open;
    if (open) g_object_unref(open);
    int at = 0;
    open = g_object_ref_sink(gtk_menu_new());
    fill_menu(open, GUI_CONTEXT, &at, NULL);
    gtk_widget_show_all(open);
    void *inner = gtk_widget_get_window(own->window), *pointer = gdk_seat_get_pointer(gdk_display_get_default_seat(gdk_display_get_default()));
    gui_rect place = {0, 0, 1, 1};
    gdk_window_get_device_position(inner, pointer, &place.x, &place.y, NULL);
    // GTK wants to know which click a menu belongs to.
    gui_event *event = gdk_event_new(4);
    event->window = g_object_ref(inner);
    gdk_event_set_device(event, pointer);
    gtk_menu_popup_at_rect(open, inner, &place, 1, 1, event);
    gdk_event_free(event);
}

// The bus that programs of the desktop talk over

static void *bus(void) {
    static void *found;
    static bool was_asked;
    if (!was_asked) found = g_bus_get_sync(2, NULL, NULL);
    was_asked = true;
    return found;
}
// The arguments are released. NULL when nobody answers.
static void *call(const char *name, const char *path, const char *interface, const char *method, void *arguments) {
    if (!bus()) return NULL;
    gui_error *error = NULL;
    void *result = g_dbus_connection_call_sync(bus(), name, path, interface, method, arguments, NULL, 0, 2000, NULL, &error);
    if (error) g_error_free(error);
    return result;
}

// Which icons go into files, because other programs show them.
static char *write_icon(const char *what, const uint8_t *bytes, uintptr_t length) {
    static int count;
    const char *root = g_get_user_runtime_dir();
    size_t size = strlen(root) + strlen(app_identifier) + strlen(what) + 40;
    char *path = malloc(size);
    if (!path) return NULL;
    snprintf(path, size, "%s/%s-%d-%s-%d.png", root, app_identifier, getpid(), what, ++count);
    FILE *file = fopen(path, "wb");
    bool is_fine = file && fwrite(bytes, 1, length, file) == length;
    if (file) is_fine = !fclose(file) && is_fine;
    if (is_fine) return path;
    free(path);
    return NULL;
}
static void remove_icon(char **path) {
    if (*path) unlink(*path);
    free(*path);
    *path = NULL;
}
static void *picture_of(const uint8_t *bytes, uintptr_t length) {
    void *loader = gdk_pixbuf_loader_new(), *picture = NULL;
    bool is_fine = gdk_pixbuf_loader_write(loader, bytes, length, NULL);
    is_fine = gdk_pixbuf_loader_close(loader, NULL) && is_fine;
    if (is_fine) picture = gdk_pixbuf_loader_get_pixbuf(loader);
    if (picture) g_object_ref(picture);
    g_object_unref(loader);
    return picture;
}

// X11, for what GTK has no functions for. Not on Wayland.
static struct {
    void *display;
    unsigned char (*key_code)(void *, unsigned long);
    int (*grab)(void *, int, unsigned, unsigned long, int, int, int);
    int (*ungrab)(void *, int, unsigned, unsigned long);
    unsigned long (*root)(void *);
    unsigned long (*atom)(void *, const char *, int);
    unsigned long (*owner)(void *, unsigned long);
} x11;
static bool has_x11(void) {
    static bool was_asked;
    if (was_asked) return x11.display;
    was_asked = true;
    void *display = gdk_display_get_default(), *library = dlopen("libX11.so.6", RTLD_NOW | RTLD_LOCAL);
    if (!library || strcmp(g_type_name_from_instance(display), "GdkX11Display") || !gdk_x11_display_get_xdisplay || !gdk_x11_display_error_trap_push
        || !gdk_x11_display_error_trap_pop) return false;
    *(void **)&x11.key_code = dlsym(library, "XKeysymToKeycode");
    *(void **)&x11.grab = dlsym(library, "XGrabKey");
    *(void **)&x11.ungrab = dlsym(library, "XUngrabKey");
    *(void **)&x11.root = dlsym(library, "XDefaultRootWindow");
    *(void **)&x11.atom = dlsym(library, "XInternAtom");
    *(void **)&x11.owner = dlsym(library, "XGetSelectionOwner");
    if (x11.key_code && x11.grab && x11.ungrab && x11.root && x11.atom && x11.owner) x11.display = gdk_x11_display_get_xdisplay(display);
    return x11.display;
}

// The icon next to the clock. New desktops have a protocol for it, which a small
// library speaks, and older ones a place for windows of 24 dots.

static struct {
    void *(*create)(const char *, const char *, int);
    void (*status)(void *, int);
    void (*menu)(void *, void *);
    void (*icon)(void *, const char *, const char *);
    void (*title)(void *, const char *);
} indicator;
static void *tray, *status_icon, *tray_menu;
static char *tray_file;
static bool tray_hears;

static void clicked_tray(void *item, void *data) {
    (void)item;
    if (NUMBER(data) == 1 && !tray_hears && tray_menu) {
        gtk_menu_popup(tray_menu, NULL, NULL, (void *)gtk_status_icon_position_menu, status_icon, 0, 0);
    } else {
        tell(GUI_TRAY, 0, 0, 0, NULL);
    }
}
static void opened_tray(void *icon, unsigned button, unsigned time, void *data) {
    (void)data;
    if (tray_menu) gtk_menu_popup(tray_menu, NULL, NULL, (void *)gtk_status_icon_position_menu, icon, button, time);
}
static void show_tray_menu(void) {
    int at = 0;
    void *old = tray_menu;
    tray_menu = g_object_ref_sink(gtk_menu_new());
    fill_menu(tray_menu, GUI_TRAY_MENU, &at, NULL);
    if (!at) {
        // Icons without a menu do not appear, and clicks are not passed on.
        void *item = gtk_menu_item_new_with_label(app_name);
        connect(item, "activate", (void *)clicked_tray, 0);
        gtk_menu_shell_append(tray_menu, item);
    }
    gtk_widget_show_all(tray_menu);
    if (tray) indicator.menu(tray, tray_menu);
    if (old) g_object_unref(old);
}
static bool has_indicators(void) {
    static bool is_ready;
    if (!is_ready) {
        void *library = dlopen("libayatana-appindicator3.so.1", RTLD_NOW | RTLD_LOCAL);
        if (!library) library = dlopen("libappindicator3.so.1", RTLD_NOW | RTLD_LOCAL);
        if (!library) return false;
        *(void **)&indicator.create = dlsym(library, "app_indicator_new");
        *(void **)&indicator.status = dlsym(library, "app_indicator_set_status");
        *(void **)&indicator.menu = dlsym(library, "app_indicator_set_menu");
        *(void **)&indicator.icon = dlsym(library, "app_indicator_set_icon_full");
        *(void **)&indicator.title = dlsym(library, "app_indicator_set_title");
        is_ready = indicator.create && indicator.status && indicator.menu && indicator.icon && indicator.title;
    }
    void *answer = is_ready ? call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
        g_variant_new_parsed("('org.kde.StatusNotifierWatcher',)")) : NULL;
    int is_there = 0;
    if (answer) {
        g_variant_get(answer, "(b)", &is_there);
        g_variant_unref(answer);
    }
    return is_there;
}
bool doom_gui_tray(const uint8_t *bytes, uintptr_t length, const uint8_t *tooltip, bool is_template, bool hears_clicks) {
    (void)is_template;
    if (!length) {
        if (tray) indicator.status(tray, 0);
        if (status_icon) gtk_status_icon_set_visible(status_icon, 0);
        remove_icon(&tray_file);
        return true;
    }
    void *picture = picture_of(bytes, length);
    if (!picture) return false;
    tray_hears = hears_clicks;
    if (!tray_menu) show_tray_menu();
    bool is_shown = true;
    if (tray || has_indicators()) {
        // A new file each time, because desktops remember the old one.
        remove_icon(&tray_file);
        tray_file = write_icon("tray", bytes, length);
        if (!tray) tray = indicator.create(app_identifier, tray_file ? tray_file : "", 0);
        if (tray_file) indicator.icon(tray, tray_file, app_name);
        indicator.title(tray, *tooltip ? (const char *)tooltip : app_name);
        indicator.menu(tray, tray_menu);
        indicator.status(tray, 1);
    } else if (has_x11() && x11.owner(x11.display, x11.atom(x11.display, "_NET_SYSTEM_TRAY_S0", 0))) {
        if (!status_icon) {
            status_icon = gtk_status_icon_new_from_pixbuf(picture);
            connect(status_icon, "activate", (void *)clicked_tray, 1);
            connect(status_icon, "popup-menu", (void *)opened_tray, 0);
        }
        gtk_status_icon_set_from_pixbuf(status_icon, picture);
        gtk_status_icon_set_tooltip_text(status_icon, (const char *)tooltip);
        gtk_status_icon_set_visible(status_icon, 1);
    } else {
        is_shown = false;
    }
    g_object_unref(picture);
    return is_shown;
}

void doom_gui_icon(const uint8_t *bytes, uintptr_t length) {
    void *picture = picture_of(bytes, length);
    if (!picture) return;
    gtk_window_set_default_icon(picture);
    for (gui_window *own = windows; own; own = own->next) gtk_window_set_icon(own->window, picture);
    g_object_unref(picture);
    remove_icon(&icon_file);
    icon_file = write_icon("icon", bytes, length);
}
static void remove_icons(void) {
    remove_icon(&icon_file);
    remove_icon(&tray_file);
}

// Notifications

static void was_notified(void *from, const char *sender, const char *path, const char *interface, const char *signal, void *values, void *data) {
    (void)from, (void)sender, (void)path, (void)interface, (void)signal, (void)data;
    uint32_t number = 0;
    char *action = NULL;
    g_variant_get(values, "(us)", &number, &action);
    g_free(action);
    tell(GUI_NOTIFIED, 0, number, 0, NULL);
}
int64_t doom_gui_notify(const uint8_t *title, const uint8_t *text) {
    static const char NAME[] = "org.freedesktop.Notifications", PATH[] = "/org/freedesktop/Notifications";
    static bool is_ready;
    if (!bus()) return 0;
    if (!is_ready) g_dbus_connection_signal_subscribe(bus(), NAME, NAME, "ActionInvoked", PATH, NULL, 0, (gui_callback)was_notified, NULL, NULL);
    is_ready = true;
    // The text can have marks for bold and links there, which this one has not.
    char *plain = calloc(strlen((const char *)text) + 1, 5), *at = plain;
    if (!plain) return 0;
    for (const char *from = (const char *)text; *from; from++) {
        if (*from == '&') at += sprintf(at, "&amp;");
        else if (*from == '<') at += sprintf(at, "&lt;");
        else *at++ = *from;
    }
    void *answer = call(NAME, PATH, NAME, "Notify", g_variant_new_parsed("(%s, @u 0, %s, %s, %s, ['default', 'Open'], {'desktop-entry': <%s>}, -1)",
        app_name, icon_file ? icon_file : "", (const char *)title, plain, app_identifier));
    free(plain);
    if (!answer) return 0;
    uint32_t number = 0;
    g_variant_get(answer, "(u)", &number);
    g_variant_unref(answer);
    return number;
}

// Numbers and progress on the icon, for the docks that know them.
static void tell_dock(void *values) {
    if (bus()) g_dbus_connection_emit_signal(bus(), NULL, "/", "com.canonical.Unity.LauncherEntry", "Update", values, NULL);
}

// Keys for the whole system

typedef struct shortcut { int64_t number; int code; unsigned held; struct shortcut *next; } shortcut;
static shortcut *shortcuts;
// What XEvent has for keys.
typedef struct gui_x_key { int type; unsigned long serial; int was_sent; void *display; unsigned long window, root, inner, time; int x, y, root_x, root_y; unsigned state, code; } gui_x_key;
static int saw_event(void *event, void *unused, void *data) {
    (void)unused, (void)data;
    const gui_x_key *key = event;
    if (key->type != 2) return 0;
    for (shortcut *own = shortcuts; own; own = own->next) {
        if (own->code != (int)key->code || own->held != (key->state & (1 | 4 | 8 | 64))) continue;
        tell(GUI_SHORTCUT, 0, own->number, 0, NULL);
        return 2;
    }
    return 0;
}
bool doom_gui_shortcut(int64_t number, int32_t key, int32_t modifiers) {
    // The locks of the keyboard count as keys that are held.
    static const unsigned locks[] = {0, 2, 16, 18};
    static bool is_ready;
    if (!has_x11()) return false;
    unsigned long root = x11.root(x11.display);
    for (shortcut **at = &shortcuts; *at; at = &(*at)->next) {
        if ((*at)->number != number) continue;
        shortcut *old = *at;
        for (int i = 0; i < 4; i++) x11.ungrab(x11.display, old->code, old->held | locks[i], root);
        *at = old->next;
        free(old);
        break;
    }
    if (!key) return true;
    if (!is_ready) gdk_window_add_filter(gdk_get_default_root_window(), saw_event, NULL);
    is_ready = true;
    int code = x11.key_code(x11.display, key_symbol(key));
    shortcut *own = code ? calloc(1, sizeof *own) : NULL;
    if (!own) return false;
    void *display = gdk_display_get_default();
    *own = (shortcut){number, code, (unsigned)held_keys(modifiers), shortcuts};
    gdk_x11_display_error_trap_push(display);
    for (int i = 0; i < 4; i++) x11.grab(x11.display, code, own->held | locks[i], root, 0, 1, 1);
    if (gdk_x11_display_error_trap_pop(display)) {
        free(own);
        return false;
    }
    shortcuts = own;
    return true;
}

// Dark and light

static bool is_dark(void) {
    void *answer = call("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings", "Read",
        g_variant_new_parsed("('org.freedesktop.appearance', 'color-scheme')"));
    if (answer) {
        void *outer = NULL, *inner = NULL;
        uint32_t scheme = 0;
        g_variant_get(answer, "(v)", &outer);
        g_variant_get(outer, "v", &inner);
        g_variant_get(inner, "u", &scheme);
        g_variant_unref(inner);
        g_variant_unref(outer);
        g_variant_unref(answer);
        if (scheme) return scheme == 1;
    }
    char *theme = NULL;
    int prefers = 0;
    g_object_get(gtk_settings_get_default(), "gtk-theme-name", &theme, "gtk-application-prefer-dark-theme", &prefers, NULL);
    bool dark = prefers || (theme && strcasestr(theme, "dark"));
    g_free(theme);
    return dark;
}
// Menus and pages follow this setting.
static void follow_theme(void) { g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme", (int)is_dark(), NULL); }
static int tell_theme(void *data) {
    (void)data;
    follow_theme();
    tell(GUI_THEME, 0, is_dark(), 0, NULL);
    return 0;
}
static void changed_setting(void *from, const char *sender, const char *path, const char *interface, const char *signal, void *values, void *data) {
    (void)from, (void)sender, (void)path, (void)interface, (void)signal, (void)data;
    char *space = NULL, *name = NULL;
    void *value = NULL;
    g_variant_get(values, "(ssv)", &space, &name, &value);
    if (!strcmp(space, "org.freedesktop.appearance") && !strcmp(name, "color-scheme")) g_idle_add_full(0, tell_theme, NULL, NULL);
    g_free(space);
    g_free(name);
    g_variant_unref(value);
}

// The program

int32_t doom_gui_start(const uint8_t *name, const uint8_t *identifier, const uint8_t *origin, doom_gui_event event, void *context) {
    if (syscall(SYS_gettid) != getpid()) return 1;
    if (!load_functions()) return 2;
    on_event = event;
    event_context = context;
    gui_add_origin(&origins, (const char *)origin);
    app_name = gui_copy((const char *)name);
    app_identifier = gui_copy((const char *)identifier);
    // Desktops find the entry of the program by this name.
    g_set_prgname(app_identifier);
    g_set_application_name((const char *)name);
    if (!gtk_init_check(NULL, NULL)) return 1;
    void *web = webkit_web_context_get_default();
    webkit_web_context_register_uri_scheme(web, "app", (gui_callback)got_request, NULL, NULL);
    void *security = webkit_web_context_get_security_manager(web);
    webkit_security_manager_register_uri_scheme_as_secure(security, "app");
    webkit_security_manager_register_uri_scheme_as_cors_enabled(security, "app");
    follow_theme();
    if (bus()) {
        g_dbus_connection_signal_subscribe(bus(), "org.freedesktop.portal.Desktop", "org.freedesktop.portal.Settings", "SettingChanged",
            "/org/freedesktop/portal/desktop", NULL, 0, (gui_callback)changed_setting, NULL, NULL);
    }
    atexit(remove_icons);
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
    own->flags = flags;
    own->window = gtk_window_new(0);
    own->limits.max_width = own->limits.max_height = SHRT_MAX;
    void *box = own->box = gtk_box_new(1, 0);
    gtk_container_add(own->window, box);
    show_bar(own);

    void *manager = webkit_user_content_manager_new();
    connect(manager, "script-message-received::doom", (void *)got_message, number);
    webkit_user_content_manager_register_script_message_handler(manager, "doom");
    void *code = webkit_user_script_new((const char *)script, 1, 0, NULL, NULL);
    webkit_user_content_manager_add_script(manager, code);
    webkit_user_script_unref(code);
    own->view = webkit_web_view_new_with_user_content_manager(manager);
    g_object_unref(manager);
    void *settings = webkit_web_view_get_settings(own->view);
    if (permissions & (GUI_CAMERA | GUI_MICROPHONE)) g_object_set(settings, "enable-media-stream", 1, NULL);
    if (flags & GUI_TRANSPARENT) {
        void *visual = gdk_screen_get_rgba_visual(gdk_screen_get_default());
        if (visual) gtk_widget_set_visual(own->window, visual);
        gtk_widget_set_app_paintable(own->window, 1);
        gui_color none = {0, 0, 0, 0};
        webkit_web_view_set_background_color(own->view, &none);
    }
    if (flags & GUI_INSPECTOR) {
        webkit_settings_set_enable_developer_extras(settings, 1);
        webkit_settings_set_enable_write_console_messages_to_stdout(settings, 1);
    }
    gtk_box_pack_start(box, own->view, 1, 1, 0);
    own->next = windows;
    windows = own;

    connect(own->window, "delete-event", (void *)wants_close, number);
    connect(own->window, "focus-in-event", (void *)got_focus, number);
    connect(own->window, "focus-out-event", (void *)lost_focus, number);
    connect(own->window, "configure-event", (void *)was_moved, number);
    connect(own->view, "drag-data-received", (void *)got_dragged, number);
    connect(own->view, "drag-drop", (void *)got_drop, number);
    connect(own->view, "permission-request", (void *)wants_permission, number);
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
    free(own->dragged);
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

static void order_program(int32_t order, int64_t a) {
    static uint32_t awake;
    static const char SAVER[] = "org.freedesktop.ScreenSaver";
    if (order == GUI_BADGE) {
        char entry[300];
        snprintf(entry, sizeof entry, "application://%s.desktop", app_identifier);
        tell_dock(g_variant_new_parsed("(%s, {'count': <%x>, 'count-visible': <%b>})", entry, a, a != 0));
    } else if (order == GUI_PERMIT) {
        permissions = (uint32_t)a;
        int captures = (permissions & (GUI_CAMERA | GUI_MICROPHONE)) != 0;
        for (gui_window *own = windows; own; own = own->next) g_object_set(webkit_web_view_get_settings(own->view), "enable-media-stream", captures, NULL);
    } else if (order == GUI_KEEP_AWAKE && (a != 0) != (awake != 0)) {
        void *arguments = a ? g_variant_new_parsed("(%s, 'in use')", app_name) : g_variant_new_parsed("(%u,)", awake);
        void *answer = call(SAVER, "/org/freedesktop/ScreenSaver", SAVER, a ? "Inhibit" : "UnInhibit", arguments);
        awake = 0;
        if (answer && a) g_variant_get(answer, "(u)", &awake);
        if (answer) g_variant_unref(answer);
    }
}

typedef struct gui_save { int64_t number; void *operation; bool has_failed; char *path; } gui_save;
static void end_save(gui_save *task, const char *problem) {
    tell(GUI_SAVED, 0, task->number, 0, problem);
    if (task->operation) g_object_unref(task->operation);
    free(task->path);
    free(task);
}
static void took_picture(void *view, void *result, void *data) {
    gui_save *task = data;
    void *picture = webkit_web_view_get_snapshot_finish(view, result, NULL);
    // The numbers of cairo start with 0 for success.
    bool is_fine = picture && !cairo_surface_write_to_png(picture, task->path);
    if (picture) cairo_surface_destroy(picture);
    end_save(task, is_fine ? NULL : "the picture was not written");
}
static void print_failed(void *operation, gui_error *error, void *data) {
    (void)operation, (void)error;
    ((gui_save *)data)->has_failed = true;
}
static int end_print(void *data) {
    gui_save *task = data;
    end_save(task, task->has_failed ? "the page was not written" : NULL);
    return 0;
}
static void printed(void *operation, void *data) {
    (void)operation;
    g_idle_add_full(0, end_print, data, NULL);
}
void doom_gui_save(int64_t window, int32_t kind, int64_t number, const uint8_t *path) {
    gui_window *own = find(window);
    gui_save *task = calloc(1, sizeof *task);
    if (!task) return;
    task->number = number;
    task->path = gui_copy((const char *)path);
    if (!own) {
        end_save(task, "the window is closed");
        return;
    }
    if (kind == GUI_PICTURE) {
        webkit_web_view_get_snapshot(own->view, 0, 0, NULL, (void *)took_picture, task);
        return;
    }
    char *address = g_filename_to_uri(task->path, NULL, NULL);
    if (!address) {
        end_save(task, "the path is not complete");
        return;
    }
    void *settings = gtk_print_settings_new();
    // This printer has a name in the language of the user.
    gtk_print_settings_set_printer(settings, dgettext("gtk30", "Print to File"));
    gtk_print_settings_set(settings, "output-uri", address);
    gtk_print_settings_set(settings, "output-file-format", "pdf");
    task->operation = webkit_print_operation_new(own->view);
    webkit_print_operation_set_print_settings(task->operation, settings);
    g_signal_connect_data(task->operation, "failed", (gui_callback)print_failed, task, NULL, 0);
    g_signal_connect_data(task->operation, "finished", (gui_callback)printed, task, NULL, 0);
    webkit_print_operation_print(task->operation);
    g_object_unref(settings);
    g_free(address);
}

void doom_gui_order(int64_t number, int32_t order, int64_t a, int64_t b) {
    if (!number) order_program(order, a);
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
    case GUI_PRINT: {
        void *operation = webkit_print_operation_new(own->view);
        webkit_print_operation_run_dialog(operation, window);
        g_object_unref(operation);
        break;
    }
    case GUI_POPUP: pop_up(own); break;
    case GUI_OPACITY: gtk_widget_set_opacity(window, (double)a / 100); break;
    case GUI_SKIP_TASKBAR: gtk_window_set_skip_taskbar_hint(window, a != 0); break;
    case GUI_PROGRESS: {
        char entry[300];
        snprintf(entry, sizeof entry, "application://%s.desktop", app_identifier);
        tell_dock(g_variant_new_parsed("(%s, {'progress': <%d>, 'progress-visible': <%b>})", entry, a < 0 ? 0.0 : (double)a / 100, a >= 0));
        break;
    }
    case GUI_ATTENTION: gtk_window_set_urgency_hint(window, 1); break;
    case GUI_BACKGROUND: {
        gui_color color = {(double)(a >> 16 & 255) / 255, (double)(a >> 8 & 255) / 255, (double)(a & 255) / 255, 1};
        webkit_web_view_set_background_color(own->view, &color);
        break;
    }
    case GUI_SET_RESIZABLE:
        // Otherwise, GTK makes it as small as its contents.
        if (!a) gtk_widget_set_size_request(own->view, own->width, own->height);
        else gtk_widget_set_size_request(own->view, -1, -1);
        gtk_window_set_resizable(window, a != 0);
        break;
    case GUI_IGNORE_MOUSE: {
        void *nothing = a ? cairo_region_create() : NULL;
        gtk_widget_input_shape_combine_region(window, nothing);
        if (nothing) cairo_region_destroy(nothing);
        break;
    }
    case GUI_PARENT: {
        gui_window *parent = find(a);
        gtk_window_set_transient_for(window, parent ? parent->window : NULL);
        break;
    }
    case GUI_BACK: webkit_web_view_go_back(own->view); break;
    case GUI_FORWARD: webkit_web_view_go_forward(own->view); break;
    default: break;
    }
}

int64_t doom_gui_fact(int64_t number, int32_t fact) {
    if (fact == GUI_IS_DARK) return is_dark();
    gui_window *own = find(number);
    if (!own) return 0;
    switch (fact) {
    case GUI_WIDTH: return gtk_widget_get_allocated_width(own->view);
    case GUI_HEIGHT: return gtk_widget_get_allocated_height(own->view);
    case GUI_IS_MAXIMIZED: return gtk_window_is_maximized(own->window) != 0;
    case GUI_IS_FULLSCREEN: return is_fullscreen(own);
    case GUI_IS_VISIBLE: return gtk_widget_get_visible(own->window) != 0;
    case GUI_IS_FOCUSED: return gtk_window_is_active(own->window) != 0;
    case GUI_X:
    case GUI_Y: {
        int x = 0, y = 0;
        gtk_window_get_position(own->window, &x, &y);
        return fact == GUI_X ? x : y;
    }
    case GUI_IS_MINIMIZED: {
        void *inner = gtk_widget_get_window(own->window);
        return inner && gdk_window_get_state(inner) & 2;
    }
    case GUI_SCALE: return gtk_widget_get_scale_factor(own->window) * 100;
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

static bool open_file(const char *path) {
    char *address = g_filename_to_uri(path, NULL, NULL);
    bool is_fine = address && doom_gui_open_link((const uint8_t *)address);
    g_free(address);
    return is_fine;
}
bool doom_gui_path(int32_t kind, const uint8_t *path) {
    const char *name = (const char *)path;
    if (access(name, F_OK)) return false;
    if (kind == GUI_OPEN_PATH) return open_file(name);
    if (kind == GUI_TRASH) {
        void *file = g_file_new_for_path(name);
        bool is_fine = g_file_trash(file, NULL, NULL);
        g_object_unref(file);
        return is_fine;
    }
    static const char MANAGER[] = "org.freedesktop.FileManager1";
    char *address = g_filename_to_uri(name, NULL, NULL);
    void *answer = address ? call(MANAGER, "/org/freedesktop/FileManager1", MANAGER, "ShowItems", g_variant_new_parsed("([%s], '')", address)) : NULL;
    g_free(address);
    if (answer) {
        g_variant_unref(answer);
        return true;
    }
    char *parent = g_path_get_dirname(name);
    bool is_fine = open_file(parent);
    g_free(parent);
    return is_fine;
}

uint8_t *doom_gui_screens(void) {
    void *display = gdk_display_get_default(), *primary = gdk_display_get_primary_monitor(display);
    int count = gdk_display_get_n_monitors(display);
    char *text = calloc((size_t)count + 1, 200), *at = text;
    for (int i = 0; text && i < count; i++) {
        void *monitor = gdk_display_get_monitor(display, i);
        gui_rect whole, area;
        gdk_monitor_get_geometry(monitor, &whole);
        gdk_monitor_get_workarea(monitor, &area);
        at += sprintf(at, "%d %d %d %d %d %d %d %d %d %d\n", whole.x, whole.y, whole.width, whole.height, area.x, area.y, area.width, area.height,
            gdk_monitor_get_scale_factor(monitor) * 100, primary ? monitor == primary : i == 0);
    }
    return (uint8_t *)text;
}

// Passwords in the key store of the desktop, by way of its library
uint8_t *doom_gui_secret(int32_t kind, const uint8_t *service, const uint8_t *account, const uint8_t *value) {
    static const struct {
        const char *name;
        int flags;
        struct { const char *name; int type; } attributes[32];
        void *reserved[8];
    } schema = {"org.doom_lang.gui", 0, {{"service", 0}, {"account", 0}}, {0}};
    void *library = dlopen("libsecret-1.so.0", RTLD_NOW | RTLD_LOCAL);
    if (!library) return NULL;
    gui_error *error = NULL;
    uint8_t *result = NULL;
    if (kind == GUI_SECRET_READ) {
        char *(*look)(const void *, void *, gui_error **, ...) = (char *(*)(const void *, void *, gui_error **, ...))dlsym(library, "secret_password_lookup_sync");
        void (*release)(char *) = (void (*)(char *))dlsym(library, "secret_password_free");
        char *found = look(&schema, NULL, &error, "service", service, "account", account, NULL);
        if (found) {
            result = (uint8_t *)gui_copy(found);
            release(found);
        }
    } else if (kind == GUI_SECRET_WRITE) {
        int (*store)(const void *, const char *, const char *, const char *, void *, gui_error **, ...) =
            (int (*)(const void *, const char *, const char *, const char *, void *, gui_error **, ...))dlsym(library, "secret_password_store_sync");
        if (store(&schema, NULL, app_name, (const char *)value, NULL, &error, "service", service, "account", account, NULL)) result = (uint8_t *)gui_copy("");
    } else {
        int (*clear)(const void *, void *, gui_error **, ...) = (int (*)(const void *, void *, gui_error **, ...))dlsym(library, "secret_password_clear_sync");
        clear(&schema, NULL, &error, "service", service, "account", account, NULL);
        if (!error) result = (uint8_t *)gui_copy("");
    }
    if (error) g_error_free(error);
    return result;
}

void doom_gui_free(uint8_t *text) { free(text); }

#else
typedef int doom_gui_linux_is_empty;
#endif
