/* A window's shape on screen, and what handing its picture to macOS costs the program (#119).
 * Usage: shape.exe region|key|plain|unshaped
 *   region: the window has a region (SetWindowRgn): its left half and its bottom right quarter. A maximised
 *           window has one too, which is how Excel got here.
 *   key:    a layered window with a colour key; its top right quarter is painted in the key colour.
 *   plain:  neither.
 *   unshaped: as region, and the region is taken away again once the window has been shown with it.
 * The window is a 1400x800 popup, all red. For region and key the top right quarter must be see-through on
 * screen and the rest red; for plain and unshaped all of it is red.
 * Prints "READY" when it is painted and keeps still for 5 seconds so the runner (shape.sh) can look at the
 * screen. Then it repaints the whole window for 3 seconds and asks for the cursor position after each frame:
 * the answer comes from the Mac application's main thread, so it takes as long as that thread is busy with the
 * window's picture. Prints "CURSOR <mean ms> <longest ms> <frames>". */
#include <windows.h>
#include <stdio.h>
#include <string.h>

#define WIN_W 1400
#define WIN_H 800
#define KEY RGB(255, 0, 255)

static void pump(DWORD ms)
{
    DWORD end = GetTickCount() + ms;
    MSG msg;
    for (;;)
    {
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageA(&msg);
        DWORD now = GetTickCount();
        if (now >= end) break;
        MsgWaitForMultipleObjects(0, NULL, FALSE, end - now, QS_ALLINPUT);
    }
}

static void paint(HWND hwnd, COLORREF colour, int key)
{
    HDC dc = GetDC(hwnd);
    RECT all = {0, 0, WIN_W, WIN_H}, quarter = {WIN_W / 2, 0, WIN_W, WIN_H / 2};
    HBRUSH brush = CreateSolidBrush(colour);
    FillRect(dc, &all, brush);
    DeleteObject(brush);
    if (key)
    {
        brush = CreateSolidBrush(KEY);
        FillRect(dc, &quarter, brush);
        DeleteObject(brush);
    }
    ReleaseDC(hwnd, dc);
}

int main(int argc, char **argv)
{
    int unshaped = argc > 1 && !strcmp(argv[1], "unshaped");
    int region = unshaped || (argc > 1 && !strcmp(argv[1], "region"));
    int key = argc > 1 && !strcmp(argv[1], "key");
    WNDCLASSA wc = {0};
    wc.lpfnWndProc = DefWindowProcA;
    wc.hInstance = GetModuleHandleA(NULL);
    wc.lpszClassName = "HarborShape";
    RegisterClassA(&wc);
    HWND hwnd = CreateWindowExA(key ? WS_EX_LAYERED : 0, "HarborShape", "Harbor shape test", WS_POPUP,
                                60, 60, WIN_W, WIN_H, NULL, NULL, wc.hInstance, NULL);
    if (!hwnd) { printf("FAIL CreateWindowEx: %lu\n", GetLastError()); return 2; }
    if (key) SetLayeredWindowAttributes(hwnd, KEY, 0, LWA_COLORKEY);
    if (region)
    {
        HRGN left = CreateRectRgn(0, 0, WIN_W / 2, WIN_H), corner = CreateRectRgn(WIN_W / 2, WIN_H / 2, WIN_W, WIN_H);
        CombineRgn(left, left, corner, RGN_OR);
        DeleteObject(corner);
        SetWindowRgn(hwnd, left, TRUE);   /* the window owns the region from here */
    }
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    pump(300);
    paint(hwnd, RGB(255, 0, 0), key);
    pump(300);
    if (unshaped)
    {
        SetWindowRgn(hwnd, NULL, TRUE);
        pump(300);
        paint(hwnd, RGB(255, 0, 0), key);
        pump(300);
    }
    printf("READY\n"); fflush(stdout);
    pump(5000);

    LARGE_INTEGER freq, a, b;
    double sum = 0, longest = 0;
    int frames = 0;
    DWORD end = GetTickCount() + 3000;
    QueryPerformanceFrequency(&freq);
    while (GetTickCount() < end)
    {
        POINT pt;
        paint(hwnd, (frames & 1) ? RGB(255, 0, 0) : RGB(250, 0, 0), key);
        pump(3);   /* an idle message loop is when the window's picture is sent on */
        QueryPerformanceCounter(&a);
        GetCursorPos(&pt);
        QueryPerformanceCounter(&b);
        double ms = (b.QuadPart - a.QuadPart) * 1000.0 / freq.QuadPart;
        sum += ms; if (ms > longest) longest = ms;
        frames++;
    }
    printf("CURSOR %.2f %.2f %d\n", sum / frames, longest, frames); fflush(stdout);
    return 0;
}
