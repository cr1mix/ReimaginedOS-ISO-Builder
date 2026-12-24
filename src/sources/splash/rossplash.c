#define WIN32_LEAN_AND_MEAN
#define UNICODE
#include <windows.h>

#define FADE_IN   700u
#define HOLD_END  3200u
#define FADE_OUT  650u
#define HARD_CAP  7000u

static HDC   g_frame;
static HDC   g_back;
static int   g_w, g_h;
static DWORD g_start, g_outAt = HOLD_END;

static BYTE AlphaNow(DWORD t)
{
    if (t < FADE_IN) return (BYTE)(255u * t / FADE_IN);
    if (t < g_outAt) return 255;
    if (t < g_outAt + FADE_OUT) return (BYTE)(255u - 255u * (t - g_outAt) / FADE_OUT);
    return 0;
}

static void Skip(void)
{
    DWORD t = GetTickCount() - g_start;
    if (t < g_outAt) g_outAt = t < FADE_IN ? FADE_IN : t;
}

static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    switch (msg) {
    case WM_TIMER: {
        DWORD t = GetTickCount() - g_start;
        if (t >= g_outAt + FADE_OUT || t >= HARD_CAP) { DestroyWindow(hwnd); return 0; }
        InvalidateRect(hwnd, NULL, FALSE);
        return 0;
    }
    case WM_KEYDOWN: case WM_LBUTTONDOWN: case WM_RBUTTONDOWN:
        Skip();
        return 0;
    case WM_ERASEBKGND:
        return 1;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(hwnd, &ps);
        DWORD t = GetTickCount() - g_start;
        BLENDFUNCTION bf = { AC_SRC_OVER, 0, 0, 0 };
        BYTE a = AlphaNow(t);
        bf.SourceConstantAlpha = a;
        PatBlt(g_back, 0, 0, g_w, g_h, BLACKNESS);
        if (a) AlphaBlend(g_back, 0, 0, g_w, g_h, g_frame, 0, 0, g_w, g_h, bf);
        BitBlt(dc, 0, 0, g_w, g_h, g_back, 0, 0, SRCCOPY);
        EndPaint(hwnd, &ps);
        return 0;
    }
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

int WINAPI wWinMain(HINSTANCE inst, HINSTANCE prev, PWSTR cmd, int show)
{
    WCHAR path[MAX_PATH];
    WCHAR *slash;
    HBITMAP img, frameBmp, backBmp;
    BITMAP bm;
    HDC screen, src;
    WNDCLASSW wc = { 0 };
    HWND hwnd;
    MSG m;
    double sx, sy, s;
    int dw, dh;
    (void)prev; (void)show;

    SetProcessDPIAware();
    if (cmd && *cmd) lstrcpynW(path, cmd, MAX_PATH);
    else {
        if (!GetModuleFileNameW(NULL, path, MAX_PATH)) return 0;
        slash = path + lstrlenW(path);
        while (slash > path && *slash != L'\\') slash--;
        lstrcpyW(slash + 1, L"rossplash.bmp");
    }
    img = (HBITMAP)LoadImageW(NULL, path, IMAGE_BITMAP, 0, 0, LR_LOADFROMFILE | LR_CREATEDIBSECTION);
    if (!img || !GetObjectW(img, sizeof bm, &bm) || bm.bmWidth <= 0 || bm.bmHeight <= 0) return 0;

    g_w = GetSystemMetrics(SM_CXSCREEN);
    g_h = GetSystemMetrics(SM_CYSCREEN);
    if (g_w <= 0 || g_h <= 0) return 0;

    screen = GetDC(NULL);
    g_frame = CreateCompatibleDC(screen);
    g_back = CreateCompatibleDC(screen);
    src = CreateCompatibleDC(screen);
    frameBmp = CreateCompatibleBitmap(screen, g_w, g_h);
    backBmp = CreateCompatibleBitmap(screen, g_w, g_h);
    ReleaseDC(NULL, screen);
    if (!g_frame || !g_back || !src || !frameBmp || !backBmp) return 0;
    SelectObject(g_frame, frameBmp);
    SelectObject(g_back, backBmp);
    SelectObject(src, img);
    sx = (double)g_w / bm.bmWidth; sy = (double)g_h / bm.bmHeight; s = sx > sy ? sx : sy;
    dw = (int)(bm.bmWidth * s + 0.5); dh = (int)(bm.bmHeight * s + 0.5);
    PatBlt(g_frame, 0, 0, g_w, g_h, BLACKNESS);
    SetStretchBltMode(g_frame, HALFTONE);
    SetBrushOrgEx(g_frame, 0, 0, NULL);
    StretchBlt(g_frame, (g_w - dw) / 2, (g_h - dh) / 2, dw, dh, src, 0, 0, bm.bmWidth, bm.bmHeight, SRCCOPY);
    DeleteDC(src);
    DeleteObject(img);

    wc.lpfnWndProc = WndProc;
    wc.hInstance = inst;
    wc.hCursor = NULL;
    wc.hbrBackground = (HBRUSH)GetStockObject(BLACK_BRUSH);
    wc.lpszClassName = L"ReimaginedOSSplash";
    if (!RegisterClassW(&wc)) return 0;
    hwnd = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW, wc.lpszClassName, L"ReimaginedOS", WS_POPUP | WS_VISIBLE,
                           0, 0, g_w, g_h, NULL, NULL, inst, NULL);
    if (!hwnd) return 0;
    ShowCursor(FALSE);
    SetForegroundWindow(hwnd);
    g_start = GetTickCount();
    SetTimer(hwnd, 1, 15, NULL);
    while (GetMessageW(&m, NULL, 0, 0) > 0) { TranslateMessage(&m); DispatchMessageW(&m); }
    ShowCursor(TRUE);
    return 0;
}
