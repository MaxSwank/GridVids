using System;
using System.Runtime.InteropServices;

namespace GridVids.Interop
{
    public static class Win32Interop
    {
        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool GetCursorPos(out POINT lpPoint);

        [DllImport("user32.dll")]
        public static extern IntPtr WindowFromPoint(POINT point);

        [DllImport("user32.dll")]
        public static extern IntPtr GetParent(IntPtr hWnd);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("user32.dll")]
        public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern IntPtr SetParent(IntPtr hWndChild, IntPtr hWndNewParent);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern IntPtr FindWindowEx(IntPtr hwndParent, IntPtr hwndChildAfter, string? lpszClass, string? lpszWindow);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern IntPtr CreateWindowEx(
            int dwExStyle,
            string lpClassName,
            string lpWindowName,
            uint dwStyle,
            int x,
            int y,
            int nWidth,
            int nHeight,
            IntPtr hWndParent,
            IntPtr hMenu,
            IntPtr hInstance,
            IntPtr lpParam);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool DestroyWindow(IntPtr hWnd);

        [DllImport("kernel32.dll")]
        public static extern IntPtr GetModuleHandle(string? lpModuleName);

        [DllImport("user32.dll")]
        public static extern IntPtr DefWindowProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern ushort RegisterClassEx(ref WNDCLASSEX lpwc);

        [StructLayout(LayoutKind.Sequential)]
        public struct WNDCLASSEX
        {
            public uint cbSize;
            public uint style;
            public IntPtr lpfnWndProc;
            public int cbClsExtra;
            public int cbWndExtra;
            public IntPtr hInstance;
            public IntPtr hIcon;
            public IntPtr hCursor;
            public IntPtr hbrBackground;
            public string? lpszMenuName;
            public string lpszClassName;
            public IntPtr hIconSm;
        }

        public delegate IntPtr WndProcDelegate(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
        private static bool _zoomPopupClassRegistered = false;
        private static WndProcDelegate? _zoomPopupWndProc;

        public const int WS_EX_TOOLWINDOW = 0x00000080;
        public const int WS_EX_NOACTIVATE = 0x08000000;
        public const uint WS_POPUP = 0x80000000;
        public const uint WS_CLIPCHILDREN = 0x02000000;

        /// <summary>
        /// Creates a borderless top-level WS_POPUP window owned by ownerHwnd.
        /// Because it is an owned top-level window, Windows DWM always composites it strictly
        /// above ownerHwnd and all of its child HWNDs / DXGI swapchains.
        /// </summary>
        public static IntPtr CreateOwnedPopupWindow(IntPtr ownerHwnd)
        {
            if (!RuntimeInformation.IsOSPlatform(OSPlatform.Windows)) return IntPtr.Zero;

            try
            {
                if (!_zoomPopupClassRegistered)
                {
                    _zoomPopupWndProc = (h, m, w, l) => DefWindowProc(h, m, w, l);
                    var wc = new WNDCLASSEX
                    {
                        cbSize = (uint)Marshal.SizeOf<WNDCLASSEX>(),
                        style = 0x0003, // CS_HREDRAW | CS_VREDRAW
                        lpfnWndProc = Marshal.GetFunctionPointerForDelegate(_zoomPopupWndProc),
                        hInstance = GetModuleHandle(null),
                        hbrBackground = IntPtr.Zero,
                        lpszClassName = "GridVidsZoomPopup"
                    };
                    RegisterClassEx(ref wc);
                    _zoomPopupClassRegistered = true;
                }

                return CreateWindowEx(
                    WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                    "GridVidsZoomPopup",
                    "",
                    WS_POPUP | WS_CLIPCHILDREN,
                    0, 0, 1, 1,
                    ownerHwnd,
                    IntPtr.Zero,
                    GetModuleHandle(null),
                    IntPtr.Zero);
            }
            catch
            {
                return IntPtr.Zero;
            }
        }

        public const uint SWP_NOSIZE = 0x0001;
        public const uint SWP_NOMOVE = 0x0002;
        public const uint SWP_NOZORDER = 0x0004;
        public const uint SWP_NOACTIVATE = 0x0010;
        public const uint SWP_SHOWWINDOW = 0x0040;

        [DllImport("user32.dll")]
        public static extern short GetAsyncKeyState(int vKey);

        public const int VK_LBUTTON = 0x01;

        public static bool IsLeftMouseButtonDown()
        {
            if (!RuntimeInformation.IsOSPlatform(OSPlatform.Windows)) return false;
            return (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0;
        }

        public static void BringToTop(IntPtr hWnd)
        {
            if (hWnd == IntPtr.Zero || !RuntimeInformation.IsOSPlatform(OSPlatform.Windows)) return;
            try
            {
                // HWND_TOP = IntPtr.Zero
                SetWindowPos(hWnd, IntPtr.Zero, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
            catch { }
        }

        public const int SW_HIDE = 0;
        public const int SW_SHOW = 5;

        [DllImport("kernel32.dll", CharSet = CharSet.Auto, SetLastError = true)]
        public static extern uint SetThreadExecutionState(uint esFlags);

        public const uint ES_SYSTEM_REQUIRED = 0x00000001;
        public const uint ES_DISPLAY_REQUIRED = 0x00000002;
        public const uint ES_CONTINUOUS = 0x80000000;

        public static void PreventDisplaySleep()
        {
            if (!RuntimeInformation.IsOSPlatform(OSPlatform.Windows)) return;

            try
            {
                if (Avalonia.Threading.Dispatcher.UIThread.CheckAccess())
                {
                    SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED);
                }
                else
                {
                    SetThreadExecutionState(ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED);
                    Avalonia.Threading.Dispatcher.UIThread.Post(() =>
                        SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED));
                }
            }
            catch { }
        }

        public static void AllowDisplaySleep()
        {
            if (!RuntimeInformation.IsOSPlatform(OSPlatform.Windows)) return;

            try
            {
                if (Avalonia.Threading.Dispatcher.UIThread.CheckAccess())
                {
                    SetThreadExecutionState(ES_CONTINUOUS);
                }
                else
                {
                    Avalonia.Threading.Dispatcher.UIThread.Post(() =>
                        SetThreadExecutionState(ES_CONTINUOUS));
                }
            }
            catch { }
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct POINT
        {
            public int X;
            public int Y;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;
        }
    }
}
