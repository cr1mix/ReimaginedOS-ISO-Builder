#define WIN32_LEAN_AND_MEAN
#define UNICODE
#include <windows.h>

#define LOCK_SECONDS 8

static const WCHAR *BUL_EXTREME[] = {
    L"Install your drivers by hand: graphics, Wi-Fi, chipset, audio.",
    L"Live without Windows Update and Defender: keep drivers and apps updated yourself and watch what you run.",
    L"Turn a service or a Windows feature back on when something you need does not work.",
    L"Install apps and runtimes yourself: Visual C++, .NET, DirectX.",
    L"Repair or reinstall Windows from the USB stick: there is no recovery partition on the disk.",
    L"Find your way in Device Manager, Services, Event Viewer, Command Prompt and PowerShell.",
};
static const WCHAR *BUL_BARE[] = {
    L"Install your drivers by hand: graphics, Wi-Fi, chipset, audio.",
    L"Turn services back on yourself when something does not work: most of them are off.",
    L"Get your own browser and apps: there is no Edge, no Store and no Windows Security app.",
    L"Install runtimes yourself: Visual C++, .NET, DirectX.",
    L"Repair or reinstall Windows from the USB stick: there is no recovery partition on the disk.",
    L"Find your way in Device Manager, Services, Event Viewer, Command Prompt and PowerShell.",
};

static const WCHAR *BUL_CUSTOM[] = {
    L"There is no support for it, on Discord or anywhere else.",
    L"I'm not responsible for bugs, lost files or anything else that goes wrong. You use it at your own risk.",
    L"If you didn't build it yourself, ask the person who did what they changed.",
    L"It starts from Extreme: no Windows Update, no Defender, no recovery partition.",
};

static int    g_bare, g_custom, g_strip, g_pe, g_left = LOCK_SECONDS, g_w, g_h, g_hover = -1;
static double g_s = 1.0;
static RECT   g_btnOk, g_btnRestart;
static HFONT  g_fKicker, g_fTitle, g_fLead, g_fSub, g_fBody, g_fFinal, g_fBtn, g_fFoot;

static HFONT MakeFont(double px, int weight, const WCHAR *face)
{
    return CreateFontW(-(int)(px * g_s + 0.5), 0, 0, 0, weight, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_TT_PRECIS,
                       CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_SWISS, face);
}

static int Text(HDC dc, HFONT f, COLORREF c, const WCHAR *s, int x, int y, int width, int draw)
{
    RECT r = { x, y, x + width, y };
    SelectObject(dc, f);
    DrawTextW(dc, s, -1, &r, DT_WORDBREAK | DT_NOPREFIX | DT_CALCRECT);
    if (draw) {
        RECT d = { x, y, x + width, r.bottom };
        SetTextColor(dc, c);
        DrawTextW(dc, s, -1, &d, DT_WORDBREAK | DT_NOPREFIX);
    }
    return r.bottom - y;
}

static void Fill(HDC dc, RECT r, COLORREF c)
{
    HBRUSH b = CreateSolidBrush(c);
    FillRect(dc, &r, b);
    DeleteObject(b);
}

static void Button(HDC dc, RECT r, const WCHAR *label, int primary, int enabled, int hover)
{
    HBRUSH b; HPEN p; COLORREF fill, edge, text;
    if (primary) { fill = enabled ? (hover ? RGB(0xF0, 0x5A, 0x5F) : RGB(0xE5, 0x48, 0x4D)) : RGB(0x3A, 0x22, 0x24); edge = fill; text = enabled ? RGB(255, 255, 255) : RGB(0x9A, 0x84, 0x86); }
    else { fill = hover ? RGB(0x2A, 0x2A, 0x30) : RGB(0x1C, 0x1C, 0x21); edge = RGB(0x3C, 0x3C, 0x44); text = RGB(0xD6, 0xD6, 0xDB); }
    b = CreateSolidBrush(fill); p = CreatePen(PS_SOLID, 1, edge);
    SelectObject(dc, b); SelectObject(dc, p);
    RoundRect(dc, r.left, r.top, r.right, r.bottom, (int)(10 * g_s), (int)(10 * g_s));
    DeleteObject(b); DeleteObject(p);
    SelectObject(dc, g_fBtn);
    SetTextColor(dc, text);
    DrawTextW(dc, label, -1, &r, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
}

static int Layout(HDC dc, int top, int draw)
{
    const WCHAR **bul = g_custom ? BUL_CUSTOM : g_bare ? BUL_BARE : BUL_EXTREME;
    int nbul = g_custom ? (g_strip ? 4 : 3) : g_bare ? (int)(sizeof BUL_BARE / sizeof *BUL_BARE) : (int)(sizeof BUL_EXTREME / sizeof *BUL_EXTREME);
    int colw = (int)(980 * g_s); int x, y = top, i;
    const COLORREF white = RGB(0xF2, 0xF2, 0xF4), dim = RGB(0xB9, 0xB9, 0xC0), red = RGB(0xE5, 0x48, 0x4D);
    WCHAR lead[400];
    if (colw > g_w - (int)(96 * g_s)) colw = g_w - (int)(96 * g_s);
    x = (g_w - colw) / 2;
    lstrcpyW(lead, L"ReimaginedOS ");
    lstrcatW(lead, g_bare ? L"Baremetal" : L"Extreme");
    lstrcatW(lead, g_bare ? L" is Windows stripped down to the bone." : L" is heavily stripped-down Windows: no Windows Update, no Defender, no recovery partition.");
    lstrcatW(lead, L" You should know how to use Windows properly and how to fix your own shit.");
    if (g_custom) lstrcpyW(lead, L"Somebody picked the options for this ISO in the ReimaginedOS ISO Builder. It is not an official ReimaginedOS edition.");

    y += Text(dc, g_fKicker, red, g_custom ? L"REIMAGINEDOS CUSTOM ISO  \x00B7  READ THIS" : g_bare ? L"REIMAGINEDOS BAREMETAL  \x00B7  READ THIS" : L"REIMAGINEDOS EXTREME  \x00B7  READ THIS", x, y, colw, draw);
    y += (int)(14 * g_s);
    y += Text(dc, g_fTitle, white, g_custom ? L"THIS IS A CUSTOM ISO" : L"THIS ISO IS NOT FOR BEGINNERS", x, y, colw, draw);
    y += (int)(18 * g_s);
    if (draw) { RECT bar = { x, y, x + (int)(72 * g_s), y + (int)(4 * g_s) }; Fill(dc, bar, red); }
    y += (int)(30 * g_s);
    y += Text(dc, g_fLead, white, lead, x, y, colw, draw);
    y += (int)(30 * g_s);
    y += Text(dc, g_fSub, white, g_custom ? L"Before you go on:" : L"You should be able to do all of this on your own:", x, y, colw, draw);
    y += (int)(14 * g_s);
    for (i = 0; i < nbul; i++) {
        int ind = (int)(28 * g_s);
        if (draw) { RECT d = { x + (int)(2 * g_s), y + (int)(11 * g_s), x + (int)(10 * g_s), y + (int)(19 * g_s) }; Fill(dc, d, red); }
        y += Text(dc, g_fBody, dim, bul[i], x + ind, y, colw - ind, draw);
        y += (int)(10 * g_s);
    }
    y += (int)(22 * g_s);
    y += Text(dc, g_fFinal, RGB(0xFF, 0x7A, 0x7E), g_custom ?
              L"For an edition I test and support, build Balanced, Extreme or Baremetal with the official ReimaginedOS ISO Builder." :
              L"IF YOU DON'T KNOW WHAT YOU ARE DOING, DON'T USE THIS ISO: use ReimaginedOS Balanced. "
              L"Don't go crying on the ReimaginedOS Discord or anywhere else. Get your ass out of here.", x, y, colw, draw);
    y += (int)(40 * g_s);
    {
        int bh = (int)(48 * g_s), bw = (int)(300 * g_s), rw = (int)(200 * g_s);
        WCHAR label[64];
        const WCHAR *yes = g_custom ? L"I understand" : L"I know what I'm doing";
        if (g_left > 0) wsprintfW(label, L"%s (%d)", yes, g_left);
        else lstrcpyW(label, yes);
        SetRect(&g_btnOk, x, y, x + bw, y + bh);
        if (g_pe) SetRect(&g_btnRestart, x + bw + (int)(12 * g_s), y, x + bw + (int)(12 * g_s) + rw, y + bh);
        else SetRectEmpty(&g_btnRestart);
        if (draw) {
            Button(dc, g_btnOk, label, 1, g_left <= 0, g_hover == 0);
            if (g_pe) Button(dc, g_btnRestart, L"Restart the PC", 0, 1, g_hover == 1);
        }
        y += bh;
    }
    return y - top;
}

static void Accept(HWND hwnd) { if (g_left <= 0) DestroyWindow(hwnd); }

static void TakeFocus(HWND hwnd)
{
    HWND fg = GetForegroundWindow();
    DWORD me = GetCurrentThreadId(), other = fg ? GetWindowThreadProcessId(fg, NULL) : 0;
    if (fg == hwnd) return;
    if (other && other != me) AttachThreadInput(me, other, TRUE);
    BringWindowToTop(hwnd);
    SetForegroundWindow(hwnd);
    SetFocus(hwnd);
    if (other && other != me) AttachThreadInput(me, other, FALSE);
}

static void Restart(void)
{
    WCHAR cmd[] = L"wpeutil.exe reboot";
    STARTUPINFOW si = { sizeof si }; PROCESS_INFORMATION pi;
    if (CreateProcessW(NULL, cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) { CloseHandle(pi.hThread); CloseHandle(pi.hProcess); }
    else ExitWindowsEx(EWX_REBOOT | EWX_FORCE, 0);
}

static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    switch (msg) {
    case WM_TIMER:
        if (wp == 2) {
            static int ticks;
            TakeFocus(hwnd);
            if (++ticks >= 40) KillTimer(hwnd, 2);
            return 0;
        }
        if (g_left > 0) { g_left--; InvalidateRect(hwnd, NULL, FALSE); }
        if (g_left <= 0) KillTimer(hwnd, 1);
        return 0;
    case WM_SETCURSOR:
        SetCursor(LoadCursorW(NULL, (LPCWSTR)(g_hover >= 0 ? IDC_HAND : IDC_ARROW)));
        return TRUE;
    case WM_MOUSEMOVE: {
        POINT p = { (short)LOWORD(lp), (short)HIWORD(lp) };
        int h = PtInRect(&g_btnOk, p) && g_left <= 0 ? 0 : (PtInRect(&g_btnRestart, p) ? 1 : -1);
        if (h != g_hover) { g_hover = h; InvalidateRect(hwnd, NULL, FALSE); }
        return 0;
    }
    case WM_LBUTTONUP: {
        POINT p = { (short)LOWORD(lp), (short)HIWORD(lp) };
        if (PtInRect(&g_btnOk, p)) Accept(hwnd);
        else if (PtInRect(&g_btnRestart, p)) Restart();
        return 0;
    }
    case WM_KEYDOWN:
        if (wp == VK_RETURN || wp == VK_SPACE) Accept(hwnd);
        return 0;
    case WM_SYSCOMMAND:
        if ((wp & 0xFFF0) == SC_CLOSE) return 0;
        break;
    case WM_ERASEBKGND:
        return 1;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(hwnd, &ps);
        HDC mem = CreateCompatibleDC(dc);
        HBITMAP bmp = CreateCompatibleBitmap(dc, g_w, g_h);
        TRIVERTEX v[2] = { { 0, 0, 0x1700, 0x1700, 0x1A00, 0 }, { 0, 0, 0x0A00, 0x0A00, 0x0C00, 0 } };
        GRADIENT_RECT gr = { 0, 1 };
        int total, top;
        SelectObject(mem, bmp);
        v[1].x = g_w; v[1].y = g_h;
        GradientFill(mem, v, 2, &gr, 1, GRADIENT_FILL_RECT_V);
        SetBkMode(mem, TRANSPARENT);
        total = Layout(mem, 0, 0);
        top = (g_h - total) / 2;
        if (top < (int)(40 * g_s)) top = (int)(40 * g_s);
        Layout(mem, top, 1);
        {
            RECT f = { 0, g_h - (int)(44 * g_s), g_w - (int)(32 * g_s), g_h };
            SelectObject(mem, g_fFoot);
            SetTextColor(mem, RGB(0x6E, 0x6E, 0x76));
            DrawTextW(mem, L"ReimaginedOS  \x00B7  made by cr1mix", -1, &f, DT_RIGHT | DT_SINGLELINE | DT_NOPREFIX);
        }
        BitBlt(dc, 0, 0, g_w, g_h, mem, 0, 0, SRCCOPY);
        DeleteObject(bmp); DeleteDC(mem);
        EndPaint(hwnd, &ps);
        return 0;
    }
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static int HasWord(const WCHAR *cmd, const WCHAR *w)
{
    int n = lstrlenW(w);
    while (cmd && *cmd) {
        int len = 0;
        while (*cmd == L' ' || *cmd == L'\t') cmd++;
        while (cmd[len] && cmd[len] != L' ' && cmd[len] != L'\t') len++;
        if (len == n && CompareStringW(LOCALE_INVARIANT, NORM_IGNORECASE, cmd, len, w, n) == CSTR_EQUAL) return 1;
        cmd += len;
    }
    return 0;
}

int WINAPI wWinMain(HINSTANCE inst, HINSTANCE prev, PWSTR cmd, int show)
{
    WNDCLASSW wc = { 0 };
    HWND hwnd;
    MSG m;
    (void)prev; (void)show;
    SetProcessDPIAware();
    g_bare = HasWord(cmd, L"Baremetal");
    g_custom = HasWord(cmd, L"custom");
    g_strip = HasWord(cmd, L"extreme");
    g_pe = HasWord(cmd, L"pe");
    g_w = GetSystemMetrics(SM_CXSCREEN);
    g_h = GetSystemMetrics(SM_CYSCREEN);
    if (g_w <= 0 || g_h <= 0) return 0;
    g_s = g_h / 1080.0;
    if (g_w / 1920.0 < g_s) g_s = g_w / 1920.0 * 1.15;
    if (g_s < 0.62) g_s = 0.62;
    if (g_s > 2.2) g_s = 2.2;
    g_fKicker = MakeFont(15, FW_SEMIBOLD, L"Segoe UI Semibold");
    g_fTitle = MakeFont(54, FW_BLACK, L"Segoe UI Black");
    g_fLead = MakeFont(23, FW_LIGHT, L"Segoe UI Semilight");
    g_fSub = MakeFont(20, FW_SEMIBOLD, L"Segoe UI Semibold");
    g_fBody = MakeFont(19, FW_LIGHT, L"Segoe UI Semilight");
    g_fFinal = MakeFont(20, FW_SEMIBOLD, L"Segoe UI Semibold");
    g_fBtn = MakeFont(17, FW_SEMIBOLD, L"Segoe UI Semibold");
    g_fFoot = MakeFont(13, FW_LIGHT, L"Segoe UI Semilight");

    wc.lpfnWndProc = WndProc;
    wc.hInstance = inst;
    wc.hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW);
    wc.hbrBackground = (HBRUSH)GetStockObject(BLACK_BRUSH);
    wc.lpszClassName = L"ReimaginedOSNotice";
    if (!RegisterClassW(&wc)) return 0;
    hwnd = CreateWindowExW(WS_EX_TOPMOST, wc.lpszClassName, L"ReimaginedOS - not for beginners", WS_POPUP | WS_VISIBLE,
                           0, 0, g_w, g_h, NULL, NULL, inst, NULL);
    if (!hwnd) return 0;
    TakeFocus(hwnd);
    SetTimer(hwnd, 1, 1000, NULL);
    SetTimer(hwnd, 2, 500, NULL);
    while (GetMessageW(&m, NULL, 0, 0) > 0) { TranslateMessage(&m); DispatchMessageW(&m); }
    return 0;
}
