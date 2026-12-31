// What the setup of a program needs from Windows. The rest is in main.dm.
#define UNICODE
#define _UNICODE
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <commctrl.h>
#include <initguid.h>
#include <propsys.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <urlmon.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>

// Text from DOOM as UTF-16. Everything here runs once, so nobody releases it.
static wchar_t *wide(const uint8_t *text) {
    int count = MultiByteToWideChar(CP_UTF8, 0, (const char *)text, -1, NULL, 0);
    wchar_t *out = calloc((size_t)count + 1, sizeof(wchar_t));
    if (!out) abort();
    MultiByteToWideChar(CP_UTF8, 0, (const char *)text, -1, out, count);
    return out;
}

static wchar_t *path_of(const uint8_t *text) {
    wchar_t *path = wide(text);
    for (wchar_t *at = path; *at; at++) if (*at == L'/') *at = L'\\';
    return path;
}

// The files of the program, or NULL in the program that removes them.
const uint8_t *setup_payload(uintptr_t *length) {
    HRSRC found = FindResourceW(NULL, MAKEINTRESOURCEW(1), MAKEINTRESOURCEW(10));
    HGLOBAL loaded = found ? LoadResource(NULL, found) : NULL;
    *length = loaded ? SizeofResource(NULL, found) : 0;
    return loaded ? LockResource(loaded) : NULL;
}

// The window has a thread of its own, so that it moves while files are written.
static struct { wchar_t *title, *text; HANDLE thread, ready, done; HWND window; UINT dpi; } progress;

static int scaled(int size) { return MulDiv(size, (int)progress.dpi, 96); }

static LRESULT CALLBACK on_message(HWND window, UINT message, WPARAM first, LPARAM second) {
    // Half an installation is worse than waiting for the end of it.
    if (message == WM_CLOSE && !first) return 0;
    if (message == WM_DESTROY) PostQuitMessage(0);
    if (message == WM_CTLCOLORSTATIC) {
        SetBkMode((HDC)first, TRANSPARENT);
        return (LRESULT)GetSysColorBrush(COLOR_WINDOW);
    }
    return DefWindowProcW(window, message, first, second);
}

static DWORD WINAPI show_progress(void *unused) {
    (void)unused;
    // Most programs are in place before anybody could read this.
    if (WaitForSingleObject(progress.done, 400) == WAIT_OBJECT_0) return 0;
    INITCOMMONCONTROLSEX controls = {sizeof(controls), ICC_PROGRESS_CLASS};
    InitCommonControlsEx(&controls);
    HINSTANCE program = GetModuleHandleW(NULL);
    WNDCLASSEXW kind = {.cbSize = sizeof(kind)};
    kind.lpfnWndProc = on_message;
    kind.hInstance = program;
    kind.hIcon = LoadIconW(program, MAKEINTRESOURCEW(1));
    kind.hCursor = LoadCursorW(NULL, MAKEINTRESOURCEW(32512));
    kind.hbrBackground = GetSysColorBrush(COLOR_WINDOW);
    kind.lpszClassName = L"DoomSetup";
    RegisterClassExW(&kind);
    HDC screen = GetDC(NULL);
    progress.dpi = (UINT)GetDeviceCaps(screen, LOGPIXELSX);
    ReleaseDC(NULL, screen);
    DWORD style = WS_OVERLAPPED | WS_CAPTION;
    RECT size = {0, 0, scaled(400), scaled(112)};
    AdjustWindowRectEx(&size, style, FALSE, 0);
    int width = size.right - size.left, height = size.bottom - size.top;
    HWND window = CreateWindowExW(0, L"DoomSetup", progress.title, style, (GetSystemMetrics(SM_CXSCREEN) - width) / 2,
        (GetSystemMetrics(SM_CYSCREEN) - height) / 2, width, height, NULL, NULL, program, NULL);
    HICON icon = LoadImageW(program, MAKEINTRESOURCEW(1), IMAGE_ICON, scaled(48), scaled(48), 0);
    HWND picture = CreateWindowExW(0, L"STATIC", NULL, WS_CHILD | WS_VISIBLE | SS_ICON | SS_REALSIZECONTROL, scaled(24), scaled(32), scaled(48), scaled(48),
        window, NULL, program, NULL);
    SendMessageW(picture, STM_SETICON, (WPARAM)icon, 0);
    HWND label = CreateWindowExW(0, L"STATIC", progress.text, WS_CHILD | WS_VISIBLE | SS_NOPREFIX | SS_ENDELLIPSIS, scaled(92), scaled(32), scaled(284),
        scaled(22), window, NULL, program, NULL);
    HWND bar = CreateWindowExW(0, PROGRESS_CLASSW, NULL, WS_CHILD | WS_VISIBLE | PBS_MARQUEE, scaled(92), scaled(62), scaled(284), scaled(14), window, NULL,
        program, NULL);
    SendMessageW(bar, PBM_SETMARQUEE, TRUE, 0);
    NONCLIENTMETRICSW metrics = {.cbSize = sizeof(metrics)};
    SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof(metrics), &metrics, 0);
    SendMessageW(label, WM_SETFONT, (WPARAM)CreateFontIndirectW(&metrics.lfMessageFont), TRUE);
    ShowWindow(window, SW_SHOWNORMAL);
    SetForegroundWindow(window);
    progress.window = window;
    SetEvent(progress.ready);
    MSG message;
    while (GetMessageW(&message, NULL, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    return 0;
}

void setup_open(const uint8_t *title, const uint8_t *text) {
    progress.title = wide(title);
    progress.text = wide(text);
    progress.ready = CreateEventW(NULL, TRUE, FALSE, NULL);
    progress.done = CreateEventW(NULL, TRUE, FALSE, NULL);
    progress.thread = CreateThread(NULL, 0, show_progress, NULL, 0, NULL);
}

void setup_close(void) {
    if (!progress.thread) return;
    SetEvent(progress.done);
    HANDLE either[] = {progress.thread, progress.ready};
    WaitForMultipleObjects(2, either, FALSE, 5000);
    if (progress.window) PostMessageW(progress.window, WM_CLOSE, 1, 0);
    WaitForSingleObject(progress.thread, 5000);
    progress.window = NULL;
    progress.thread = NULL;
}

// Kinds: 0 tells something, 1 is a problem, 2 asks yes or no, 3 asks to try again.
bool setup_message(int32_t kind, const uint8_t *title, const uint8_t *text) {
    const UINT styles[] = {MB_OK | MB_ICONINFORMATION, MB_OK | MB_ICONERROR, MB_YESNO | MB_ICONQUESTION, MB_RETRYCANCEL | MB_ICONWARNING};
    int answer = MessageBoxW(progress.window, wide(text), wide(title), styles[kind] | MB_SETFOREGROUND);
    return answer == IDYES || answer == IDRETRY || answer == IDOK;
}

// Values of the current user in the registry
bool setup_set(const uint8_t *key, const uint8_t *name, const uint8_t *value) {
    wchar_t *text = wide(value);
    DWORD size = (DWORD)((wcslen(text) + 1) * sizeof(wchar_t));
    return RegSetKeyValueW(HKEY_CURRENT_USER, path_of(key), *name ? wide(name) : NULL, REG_SZ, text, size) == ERROR_SUCCESS;
}

bool setup_set_number(const uint8_t *key, const uint8_t *name, uint32_t value) {
    return RegSetKeyValueW(HKEY_CURRENT_USER, path_of(key), wide(name), REG_DWORD, &value, sizeof(value)) == ERROR_SUCCESS;
}

// Whether a value is there, and starts with this text.
bool setup_starts(const uint8_t *key, const uint8_t *name, const uint8_t *start) {
    wchar_t found[2048] = L"";
    DWORD size = sizeof(found);
    wchar_t *wanted = wide(start);
    if (RegGetValueW(HKEY_CURRENT_USER, path_of(key), *name ? wide(name) : NULL, RRF_RT_REG_SZ, NULL, found, &size) != ERROR_SUCCESS) return false;
    return _wcsnicmp(found, wanted, wcslen(wanted)) == 0;
}

void setup_remove_key(const uint8_t *key) { RegDeleteTreeW(HKEY_CURRENT_USER, path_of(key)); }

void setup_remove_value(const uint8_t *key, const uint8_t *name) {
    RegDeleteKeyValueW(HKEY_CURRENT_USER, path_of(key), *name ? wide(name) : NULL);
}

// An entry of the start menu. Notifications belong to its identifier.
bool setup_shortcut(const uint8_t *file, const uint8_t *target, const uint8_t *directory, const uint8_t *identifier) {
    static const PROPERTYKEY id_key = {{0x9F4C2855, 0x9F79, 0x4B39, {0xA8, 0xD0, 0xE1, 0xD4, 0x2D, 0xE1, 0xD5, 0xF3}}, 5};
    CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    IShellLinkW *link = NULL;
    IPropertyStore *store = NULL;
    IPersistFile *disk = NULL;
    HRESULT result = CoCreateInstance(&CLSID_ShellLink, NULL, CLSCTX_INPROC_SERVER, &IID_IShellLinkW, (void **)&link);
    if (SUCCEEDED(result)) result = IShellLinkW_SetPath(link, path_of(target));
    if (SUCCEEDED(result)) result = IShellLinkW_SetWorkingDirectory(link, path_of(directory));
    if (SUCCEEDED(result)) result = IShellLinkW_QueryInterface(link, &IID_IPropertyStore, (void **)&store);
    if (SUCCEEDED(result)) {
        PROPVARIANT value = {0};
        value.vt = VT_LPWSTR;
        value.pwszVal = wide(identifier);
        result = IPropertyStore_SetValue(store, &id_key, &value);
        if (SUCCEEDED(result)) result = IPropertyStore_Commit(store);
        IPropertyStore_Release(store);
    }
    if (SUCCEEDED(result)) result = IShellLinkW_QueryInterface(link, &IID_IPersistFile, (void **)&disk);
    if (SUCCEEDED(result)) {
        result = IPersistFile_Save(disk, path_of(file), TRUE);
        IPersistFile_Release(disk);
    }
    if (link) IShellLinkW_Release(link);
    return SUCCEEDED(result);
}

// Tell the desktop about new icons and kinds of files.
void setup_refresh(void) { SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, NULL, NULL); }

void setup_wait(uint32_t process, uint32_t milliseconds) {
    HANDLE handle = OpenProcess(SYNCHRONIZE, FALSE, process);
    if (!handle) return;
    WaitForSingleObject(handle, milliseconds);
    CloseHandle(handle);
}

// Whether the web view of Windows is missing.
bool setup_needs_web_view(void) {
    const wchar_t *keys[] = {
        L"SOFTWARE\\WOW6432Node\\Microsoft\\EdgeUpdate\\Clients\\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}",
        L"SOFTWARE\\Microsoft\\EdgeUpdate\\Clients\\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}",
    };
    HKEY roots[] = {HKEY_LOCAL_MACHINE, HKEY_CURRENT_USER};
    for (int i = 0; i < 4; i++) {
        wchar_t version[64] = L"";
        DWORD size = sizeof(version);
        LSTATUS status = RegGetValueW(roots[i / 2], keys[i % 2], L"pv", RRF_RT_REG_SZ, NULL, version, &size);
        if (status == ERROR_SUCCESS && version[0] && wcscmp(version, L"0.0.0.0") != 0) return false;
    }
    return true;
}

bool setup_download(const uint8_t *address, const uint8_t *path) {
    CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    return SUCCEEDED(URLDownloadToFileW(NULL, wide(address), path_of(path), 0, NULL));
}

// Delete a file when Windows starts the next time, if the user may ask for that.
void setup_delete_later(const uint8_t *path) { MoveFileExW(path_of(path), NULL, MOVEFILE_DELAY_UNTIL_REBOOT); }
