#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#define UNICODE
#define _UNICODE
#include <windows.h>
#include <windowsx.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include "CraftWindowsBridge.h"

#define CCW_MARK_RELEASE UINT32_MAX
#define CCW_MESSAGE_FINISH (WM_APP + 19)
#define CCW_MESSAGE_DECOY (WM_APP + 20)
#define CCW_MESSAGE_READY (WM_APP + 21)
#define CCW_RECEIPT_BASE 0x43434654
#define CCW_TOKEN_PROPERTY L"ClickCraft.Token"
#define CCW_GENERATION_PROPERTY L"ClickCraft.Generation"
#define CCW_READY_PROPERTY L"ClickCraft.Ready"
#define CCW_CANVAS_CLASS L"ClickCraft.InertCanvas.1"
#define CCW_MAX_EVENTS 120000
#define CCW_INDEX_BITS 17
#define CCW_INDEX_MASK ((1U << CCW_INDEX_BITS) - 1U)
#define CCW_MAX_GENERATION (UINT32_MAX >> CCW_INDEX_BITS)

typedef struct {
    FILE *trace;
    HANDLE owner;
    HWND decoy;
    uint32_t owner_pid;
    uint32_t token;
    uint32_t generation;
    uint32_t last;
    uint32_t count;
    uint32_t rejected;
    uint64_t held_since;
    POINT last_point;
    int held;
    int armed;
    int stopped;
    int ready;
    int failed;
    const char *ending;
} Canvas;

uint64_t ccw_now(void) {
    LARGE_INTEGER counter, frequency;
    if (!QueryPerformanceCounter(&counter) || !QueryPerformanceFrequency(&frequency) || frequency.QuadPart <= 0) {
        return GetTickCount64() * 1000000ULL;
    }
    uint64_t ticks = (uint64_t)counter.QuadPart;
    uint64_t hz = (uint64_t)frequency.QuadPart;
    return (ticks / hz) * 1000000000ULL + ((ticks % hz) * 1000000000ULL) / hz;
}

uint32_t ccw_pid(void) { return GetCurrentProcessId(); }

void ccw_terminate_fixture_controller(void) {
    TerminateProcess(GetCurrentProcess(), 73);
}

void ccw_setup(void) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
}

void ccw_sleep(uint32_t milliseconds) { Sleep(milliseconds); }

static const char *button_name(int button) {
    switch (button) {
        case CCW_LEFT: return "left";
        case CCW_RIGHT: return "right";
        default: return "";
    }
}

static void reset(Canvas *canvas, const char *reason) {
    if (!canvas->held) return;
    if (fprintf(canvas->trace, "{\"kind\":\"reset\",\"token\":%lu,\"pid\":%lu,\"receivedNs\":%llu,"
                        "\"button\":\"%s\",\"detail\":\"%s\"}\n",
                (unsigned long)canvas->token, (unsigned long)ccw_pid(), (unsigned long long)ccw_now(),
                button_name(canvas->held), reason) < 0 || fflush(canvas->trace) != 0) {
        canvas->failed = 1;
    }
    canvas->held = 0;
}

static void invalidate(HWND window, Canvas *canvas, const char *reason) {
    ++canvas->generation;
    if (!SetPropW(window, CCW_GENERATION_PROPERTY, (HANDLE)(uintptr_t)canvas->generation)) canvas->failed = 1;
    if (canvas->armed &&
        (fprintf(canvas->trace, "{\"kind\":\"guard\",\"token\":%lu,\"pid\":%lu,\"receivedNs\":%llu,"
                                "\"detail\":\"%s\"}\n",
                 (unsigned long)canvas->token, (unsigned long)ccw_pid(), (unsigned long long)ccw_now(), reason) < 0 ||
         fflush(canvas->trace) != 0)) {
        canvas->failed = 1;
    }
    reset(canvas, reason);
}

static int decode_mouse(UINT message, WPARAM wparam, const char **kind, int *button, int *value) {
    switch (message) {
        case WM_LBUTTONDOWN: case WM_LBUTTONDBLCLK:
            *kind = "down"; *button = CCW_LEFT; *value = message == WM_LBUTTONDBLCLK ? 2 : 1; return CCW_DOWN;
        case WM_RBUTTONDOWN: case WM_RBUTTONDBLCLK:
            *kind = "down"; *button = CCW_RIGHT; *value = message == WM_RBUTTONDBLCLK ? 2 : 1; return CCW_DOWN;
        case WM_LBUTTONUP:
            *kind = "up"; *button = CCW_LEFT; *value = HIWORD(wparam); return CCW_UP;
        case WM_RBUTTONUP:
            *kind = "up"; *button = CCW_RIGHT; *value = HIWORD(wparam); return CCW_UP;
        case WM_MOUSEMOVE:
            *kind = "drag"; *button = (LOWORD(wparam) & MK_RBUTTON) ? CCW_RIGHT : CCW_LEFT; return CCW_DRAG;
        case WM_MOUSEWHEEL:
            *kind = "scroll"; *value = GET_WHEEL_DELTA_WPARAM(wparam) / WHEEL_DELTA; return CCW_SCROLL;
        default: return 0;
    }
}

static LRESULT observe(HWND window, Canvas *canvas, UINT message, WPARAM wparam, LPARAM lparam) {
    uint32_t envelope = (uint32_t)(((uint64_t)wparam) >> 32);
    if (!envelope) return DefWindowProcW(window, message, wparam, lparam);
    const char *kind = "";
    int button = 0, value = 0;
    int operation = decode_mouse(message, wparam, &kind, &button, &value);
    if (!operation) return 0;
    if (envelope == CCW_MARK_RELEASE) {
        if (operation != CCW_UP || !canvas->held || canvas->held != button) return 0;
        if (fprintf(canvas->trace, "{\"kind\":\"cleanup\",\"token\":%lu,\"pid\":%lu,\"receivedNs\":%llu,"
                            "\"button\":\"%s\"}\n",
                    (unsigned long)canvas->token, (unsigned long)ccw_pid(), (unsigned long long)ccw_now(),
                    button_name(button)) < 0) canvas->failed = 1;
        reset(canvas, "backend-release");
        InvalidateRect(window, NULL, FALSE);
        return canvas->failed ? 0 : (LRESULT)CCW_RECEIPT_BASE;
    }
    uint32_t marker = envelope & CCW_INDEX_MASK;
    uint32_t generation = envelope >> CCW_INDEX_BITS;
    canvas->armed = 1;
    RECT region;
    POINT point = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
    if (operation == CCW_SCROLL && !ScreenToClient(window, &point)) return 0;
    const char *invalid = NULL;
    if (canvas->failed || canvas->stopped || GetForegroundWindow() != window ||
        WaitForSingleObject(canvas->owner, 0) != WAIT_TIMEOUT) {
        invalid = "unavailable";
    } else if (generation != canvas->generation || !marker) {
        invalid = "generation-changed";
    } else if (!GetClientRect(window, &region) || !PtInRect(&region, point) || region.right <= 0 || region.bottom <= 0) {
        invalid = "outside-canvas";
    } else if (marker <= canvas->last || marker > CCW_MAX_EVENTS) {
        invalid = "stale";
    } else if ((operation == CCW_DOWN || operation == CCW_SCROLL) && canvas->held) {
        invalid = "button-already-held";
    } else if ((operation == CCW_UP || operation == CCW_DRAG) && canvas->held != button) {
        invalid = "button-not-held";
    }
    if (invalid) {
        if (fprintf(canvas->trace, "{\"kind\":\"rejected\",\"index\":%lu,\"token\":%lu,\"pid\":%lu,\"receivedNs\":%llu,"
                            "\"detail\":\"%s\"}\n",
                    (unsigned long)(marker ? marker - 1 : 0), (unsigned long)canvas->token, (unsigned long)ccw_pid(),
                    (unsigned long long)ccw_now(), invalid) < 0 || fflush(canvas->trace) != 0) {
            canvas->failed = 1;
        }
        ++canvas->rejected;
        return 0;
    }
    uint64_t received = ccw_now();
    if (operation == CCW_DOWN) {
        canvas->held = button;
        canvas->held_since = received;
    } else if (operation == CCW_UP) {
        canvas->held = 0;
    }
    canvas->last = marker;
    canvas->last_point = point;
    ++canvas->count;
    int wrote = fprintf(canvas->trace, "{\"kind\":\"%s\",\"index\":%lu,\"token\":%lu,\"pid\":%lu,\"receivedNs\":%llu,"
                               "\"point\":{\"x\":%.9f,\"y\":%.9f},\"button\":\"%s\",\"value\":%d}\n",
                        kind, (unsigned long)(marker - 1), (unsigned long)canvas->token, (unsigned long)ccw_pid(),
                        (unsigned long long)received, (double)point.x / region.right, (double)point.y / region.bottom,
                        button_name(button), value);
    if (wrote < 0 || fflush(canvas->trace) != 0) canvas->failed = 1;
    InvalidateRect(window, NULL, FALSE);
    return canvas->failed ? 0 : (LRESULT)CCW_RECEIPT_BASE;
}

static int publish_ready(HWND window, Canvas *canvas, int ready) {
    if (fprintf(canvas->trace, "{\"kind\":\"ready\",\"token\":%lu,\"pid\":%lu,\"receivedNs\":%llu,\"value\":%d}\n",
                (unsigned long)canvas->token, (unsigned long)ccw_pid(),
                (unsigned long long)ccw_now(), ready) < 0 || fflush(canvas->trace) != 0 ||
        !SetPropW(window, CCW_READY_PROPERTY, (HANDLE)(uintptr_t)(ready + 1))) {
        canvas->failed = 1;
        RemovePropW(window, CCW_READY_PROPERTY);
        return 0;
    }
    canvas->ready = ready;
    InvalidateRect(window, NULL, FALSE);
    return 1;
}

static void paint(HWND window, Canvas *canvas) {
    PAINTSTRUCT paint;
    HDC dc = BeginPaint(window, &paint);
    RECT bounds;
    GetClientRect(window, &bounds);
    FillRect(dc, &bounds, GetSysColorBrush(COLOR_WINDOW));
    SetTextColor(dc, GetSysColor(COLOR_WINDOWTEXT));
    SetBkMode(dc, TRANSPARENT);
    wchar_t text[112];
    swprintf_s(text, sizeof(text) / sizeof(text[0]), L"Received %lu events   |   Ready %ls   |   R toggles   |   Esc stops",
               (unsigned long)canvas->count, canvas->ready ? L"on" : L"off");
    TextOutW(dc, 18, 15, text, (int)wcslen(text));
    if (canvas->count) {
        int radius = canvas->held ? 8 : 5;
        HGDIOBJ before = SelectObject(dc, GetSysColorBrush(COLOR_HIGHLIGHT));
        Ellipse(dc, canvas->last_point.x - radius, canvas->last_point.y - radius,
                canvas->last_point.x + radius, canvas->last_point.y + radius);
        SelectObject(dc, before);
    }
    EndPaint(window, &paint);
}

static LRESULT CALLBACK canvas_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    if (message == WM_NCCREATE) {
        CREATESTRUCTW *configuration = (CREATESTRUCTW *)lparam;
        Canvas *canvas = (Canvas *)configuration->lpCreateParams;
        SetWindowLongPtrW(window, GWLP_USERDATA, (LONG_PTR)canvas);
        return DefWindowProcW(window, message, wparam, lparam);
    }
    Canvas *canvas = (Canvas *)GetWindowLongPtrW(window, GWLP_USERDATA);
    if (!canvas) return DefWindowProcW(window, message, wparam, lparam);
    switch (message) {
        case WM_PAINT: paint(window, canvas); return 0;
        case WM_KILLFOCUS: invalidate(window, canvas, "focus-loss"); return 0;
        case WM_MOVE: case WM_SIZE: case WM_DPICHANGED: case WM_DISPLAYCHANGE:
            invalidate(window, canvas, "geometry-change"); break;
        case WM_KEYDOWN:
            if (wparam == 'R' && !(lparam & (1L << 30))) {
                publish_ready(window, canvas, !canvas->ready);
                return 0;
            }
            if (wparam == VK_ESCAPE) {
                canvas->stopped = 1;
                canvas->ending = "operator-stop";
                DestroyWindow(window);
                return 0;
            }
            break;
        case WM_TIMER:
            if (WaitForSingleObject(canvas->owner, 0) != WAIT_TIMEOUT) {
                canvas->ending = "controller-exited";
                DestroyWindow(window);
            } else if (canvas->held && ccw_now() - canvas->held_since > 2100000000ULL) {
                canvas->stopped = 1;
                invalidate(window, canvas, "hold-watchdog");
            }
            return 0;
        case CCW_MESSAGE_DECOY:
            if (wparam == canvas->token && lparam == (LPARAM)canvas->owner_pid && GetForegroundWindow() == window) {
                canvas->decoy = CreateWindowExW(0, L"STATIC", L"Click Craft Windows Focus Decoy",
                                               WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, 360, 160,
                                               NULL, NULL, GetModuleHandleW(NULL), NULL);
                if (canvas->decoy) {
                    ShowWindow(canvas->decoy, SW_SHOWNORMAL);
                    SetForegroundWindow(canvas->decoy);
                    if (GetForegroundWindow() == canvas->decoy) return CCW_RECEIPT_BASE;
                }
            }
            return 0;
        case CCW_MESSAGE_READY:
            if (wparam == canvas->token && lparam == (LPARAM)canvas->owner_pid && GetForegroundWindow() == window) {
                if (canvas->ready || publish_ready(window, canvas, 1)) return CCW_RECEIPT_BASE;
            }
            return 0;
        case CCW_MESSAGE_FINISH:
            if (wparam == canvas->token && lparam == (LPARAM)canvas->owner_pid) {
                canvas->ending = "finished";
                DestroyWindow(window);
                return CCW_RECEIPT_BASE;
            }
            return 0;
        case WM_CLOSE: canvas->ending = "operator-close"; DestroyWindow(window); return 0;
        case WM_DESTROY:
            canvas->armed = 0;
            if (canvas->decoy && IsWindow(canvas->decoy)) DestroyWindow(canvas->decoy);
            KillTimer(window, 1);
            reset(canvas, canvas->ending);
            RemovePropW(window, CCW_TOKEN_PROPERTY);
            RemovePropW(window, CCW_GENERATION_PROPERTY);
            RemovePropW(window, CCW_READY_PROPERTY);
            if (fprintf(canvas->trace, "{\"kind\":\"closed\",\"token\":%lu,\"pid\":%lu,\"receivedNs\":%llu,"
                                     "\"value\":%lu,\"rejected\":%lu,\"detail\":\"%s\"}\n",
                        (unsigned long)canvas->token, (unsigned long)ccw_pid(), (unsigned long long)ccw_now(),
                        (unsigned long)canvas->count, (unsigned long)canvas->rejected, canvas->ending) < 0 ||
                fflush(canvas->trace) != 0) canvas->failed = 1;
            PostQuitMessage(canvas->failed ? 2 : 0);
            return 0;
        case WM_LBUTTONDOWN: case WM_LBUTTONUP: case WM_LBUTTONDBLCLK:
        case WM_RBUTTONDOWN: case WM_RBUTTONUP: case WM_RBUTTONDBLCLK:
        case WM_MOUSEMOVE: case WM_MOUSEWHEEL:
            return observe(window, canvas, message, wparam, lparam);
        default: break;
    }
    return DefWindowProcW(window, message, wparam, lparam);
}

int ccw_canvas(const char *path, uint32_t token, uint32_t owner, int ready) {
    if (!path || !token || !owner) return 2;
    wchar_t trace_path[1024];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, trace_path, 1024)) return 2;
    Canvas canvas = {0};
    canvas.ending = "closed";
    canvas.owner_pid = owner;
    canvas.token = token;
    canvas.generation = 1;
    canvas.owner = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, owner);
    if (!canvas.owner) return 2;
    wchar_t controller_path[1024], canvas_path[1024];
    DWORD controller_size = 1024;
    DWORD canvas_size = GetModuleFileNameW(NULL, canvas_path, 1024);
    if (!canvas_size || canvas_size >= 1024 ||
        !QueryFullProcessImageNameW(canvas.owner, 0, controller_path, &controller_size) ||
        CompareStringOrdinal(controller_path, -1, canvas_path, -1, TRUE) != CSTR_EQUAL) {
        CloseHandle(canvas.owner);
        return 2;
    }
    if (_wfopen_s(&canvas.trace, trace_path, L"wbx") != 0 || !canvas.trace) {
        CloseHandle(canvas.owner);
        return 2;
    }
    HINSTANCE instance = GetModuleHandleW(NULL);
    WNDCLASSW type = {0};
    type.lpfnWndProc = canvas_proc;
    type.hInstance = instance;
    type.hCursor = LoadCursorW(NULL, IDC_ARROW);
    type.lpszClassName = CCW_CANVAS_CLASS;
    int result = 2;
    if (RegisterClassW(&type)) {
        HWND window = CreateWindowExW(0, type.lpszClassName, L"Click Craft Windows Canvas",
                                      WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, 680, 500,
                                      NULL, NULL, instance, &canvas);
        if (window && SetPropW(window, CCW_TOKEN_PROPERTY, (HANDLE)(uintptr_t)token) &&
            SetPropW(window, CCW_GENERATION_PROPERTY, (HANDLE)(uintptr_t)canvas.generation) &&
            publish_ready(window, &canvas, ready ? 1 : 0) && SetTimer(window, 1, 20, NULL)) {
            ShowWindow(window, SW_SHOWNORMAL);
            SetForegroundWindow(window);
            UpdateWindow(window);
            MSG message;
            BOOL state;
            while ((state = GetMessageW(&message, NULL, 0, 0)) > 0) {
                TranslateMessage(&message);
                DispatchMessageW(&message);
            }
            if (!state) result = (int)message.wParam;
        }
        if (window && IsWindow(window)) DestroyWindow(window);
        UnregisterClassW(type.lpszClassName, instance);
    }
    if (fclose(canvas.trace) != 0) result = 2;
    CloseHandle(canvas.owner);
    return result;
}

static int identity(HWND window, uint32_t pid, uint32_t token) {
    DWORD actual = 0;
    wchar_t type[64];
    return IsWindow(window) && GetWindowThreadProcessId(window, &actual) && actual == pid &&
           GetClassNameW(window, type, 64) && wcscmp(type, CCW_CANVAS_CLASS) == 0 &&
           (uint32_t)(uintptr_t)GetPropW(window, CCW_TOKEN_PROPERTY) == token;
}

static BOOL CALLBACK find_canvas(HWND window, LPARAM pointer) {
    CCWinTarget *target = (CCWinTarget *)pointer;
    if (!identity(window, target->pid, target->token)) return TRUE;
    target->handle = (uint64_t)(uintptr_t)window;
    return FALSE;
}

static int snapshot(CCWinTarget *target) {
    HWND window = (HWND)(uintptr_t)target->handle;
    if (!identity(window, target->pid, target->token)) return CCW_UNAVAILABLE;
    if (!IsWindowVisible(window) || IsIconic(window) || GetForegroundWindow() != window) return CCW_FOCUS_LOST;
    RECT size;
    POINT corner = {0, 0};
    if (!GetClientRect(window, &size) || !ClientToScreen(window, &corner)) return CCW_UNAVAILABLE;
    target->generation = (uint32_t)(uintptr_t)GetPropW(window, CCW_GENERATION_PROPERTY);
    target->left = corner.x;
    target->top = corner.y;
    target->width = size.right;
    target->height = size.bottom;
    target->dpi = GetDpiForWindow(window);
    if (!target->generation || !target->dpi || target->width < 2 || target->height < 2 ||
        target->width > SHRT_MAX || target->height > SHRT_MAX) return CCW_GEOMETRY;
    return CCW_OK;
}

int ccw_find(uint32_t canvas, uint32_t token, CCWinTarget *target) {
    if (!canvas || !token || !target) return CCW_UNAVAILABLE;
    memset(target, 0, sizeof(*target));
    target->pid = canvas;
    target->token = token;
    EnumWindows(find_canvas, (LPARAM)target);
    return target->handle ? snapshot(target) : CCW_UNAVAILABLE;
}

int ccw_check(const CCWinTarget *target) {
    CCWinTarget live = *target;
    int status = snapshot(&live);
    if (status != CCW_OK) return status;
    if (live.generation != target->generation || live.left != target->left || live.top != target->top ||
        live.width != target->width || live.height != target->height || live.dpi != target->dpi) return CCW_GEOMETRY;
    return CCW_OK;
}

static int send(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    DWORD_PTR receipt = 0;
    SetLastError(ERROR_SUCCESS);
    if (!SendMessageTimeoutW(window, message, wparam, lparam, SMTO_ABORTIFHUNG | SMTO_ERRORONEXIT | SMTO_BLOCK,
                             45, &receipt)) {
        return GetLastError() == ERROR_ACCESS_DENIED ? CCW_ACCESS_DENIED : CCW_TIMEOUT;
    }
    return receipt == CCW_RECEIPT_BASE ? CCW_OK : CCW_REJECTED;
}

int ccw_emit(const CCWinTarget *target, uint32_t marker, int kind, int button, int value, double x, double y) {
    int check = ccw_check(target);
    if (check != CCW_OK) return check;
    if (!marker || (marker != CCW_MARK_RELEASE && marker > CCW_MAX_EVENTS) ||
        !(x >= 0.001 && x <= 0.999 && y >= 0.001 && y <= 0.999)) return CCW_REJECTED;
    HWND window = (HWND)(uintptr_t)target->handle;
    POINT point = {(LONG)(x * target->width), (LONG)(y * target->height)};
    unsigned short modifier = button == CCW_RIGHT ? MK_RBUTTON : MK_LBUTTON;
    unsigned short payload = (unsigned short)value;
    UINT message;
    switch (kind) {
        case CCW_DOWN:
            message = button == CCW_RIGHT ? (value == 2 ? WM_RBUTTONDBLCLK : WM_RBUTTONDOWN)
                                          : (value == 2 ? WM_LBUTTONDBLCLK : WM_LBUTTONDOWN);
            break;
        case CCW_UP:
            message = button == CCW_RIGHT ? WM_RBUTTONUP : WM_LBUTTONUP;
            modifier = 0;
            break;
        case CCW_DRAG: message = WM_MOUSEMOVE; break;
        case CCW_SCROLL:
            if (!value || value < -12 || value > 12 || !ClientToScreen(window, &point)) return CCW_REJECTED;
            message = WM_MOUSEWHEEL;
            modifier = 0;
            payload = (unsigned short)(value * WHEEL_DELTA);
            break;
        default: return CCW_REJECTED;
    }
    if (point.x < SHRT_MIN || point.x > SHRT_MAX || point.y < SHRT_MIN || point.y > SHRT_MAX) return CCW_GEOMETRY;
    if (target->generation >= CCW_MAX_GENERATION) return CCW_GEOMETRY;
    uint32_t envelope = marker == CCW_MARK_RELEASE ? marker : (target->generation << CCW_INDEX_BITS) | marker;
    WPARAM wparam = (WPARAM)(((uint64_t)envelope << 32) | (uint64_t)(uint32_t)MAKEWPARAM(modifier, payload));
    return send(window, message, wparam, MAKELPARAM(point.x, point.y));
}

int ccw_switch_to_decoy(const CCWinTarget *target) {
    HWND window = (HWND)(uintptr_t)target->handle;
    if (ccw_check(target) != CCW_OK) return CCW_UNAVAILABLE;
    return send(window, CCW_MESSAGE_DECOY, target->token, (LPARAM)ccw_pid());
}

int ccw_ready(const CCWinTarget *target) {
    if (ccw_check(target) != CCW_OK) return 0;
    return (uintptr_t)GetPropW((HWND)(uintptr_t)target->handle, CCW_READY_PROPERTY) == 2;
}

int ccw_enable_ready(const CCWinTarget *target) {
    if (ccw_check(target) != CCW_OK) return CCW_UNAVAILABLE;
    return send((HWND)(uintptr_t)target->handle, CCW_MESSAGE_READY, target->token, (LPARAM)ccw_pid());
}

int ccw_finish(const CCWinTarget *target) {
    HWND window = (HWND)(uintptr_t)target->handle;
    if (!identity(window, target->pid, target->token)) return CCW_UNAVAILABLE;
    return send(window, CCW_MESSAGE_FINISH, target->token, (LPARAM)ccw_pid());
}
