using Avalonia.Threading;
using GridVids.Interop;
using System;

namespace GridVids.ViewModels
{
    public partial class MainViewModel
    {
        private VideoSlotViewModel? _zoomSourceSlot;
        private IntPtr _zoomedMpvHwnd;
        private IntPtr _zoomPopupHwnd;
        private IntPtr _zoomPopupOwnerHwnd;
        private DispatcherTimer? _zoomAnimTimer;
        private DateTime _zoomAnimStart;
        private bool _isZoomReversing;
        private (double X, double Y, double W, double H) _zoomAnimFrom;
        private (double X, double Y, double W, double H) _zoomAnimTo;
        private (double X, double Y, double W, double H) _zoomSourceScreenRect;
        private (double X, double Y, double W, double H) _zoomCurrentScreenRect;

        private const double ZoomAnimationMs = 150.0;

        public bool IsSlotCurrentlyZoomed => _zoomSourceSlot != null;

        /// <summary>
        /// Computes the zoomed rectangle capped at the video's native pixel resolution (and container bounds),
        /// expanding in the direction of the center of the screen/container.
        /// </summary>
        public static (double X, double Y, double W, double H) CalculateZoomRect(
            double srcX,
            double srcY,
            double srcW,
            double srcH,
            double containerW,
            double containerH,
            int videoWidth,
            int videoHeight,
            double renderScaling = 1.0)
        {
            double safeScale = renderScaling > 0.1 ? renderScaling : 1.0;
            double safeSrcW = Math.Max(1.0, srcW);
            double safeSrcH = Math.Max(1.0, srcH);
            double safeContW = Math.Max(safeSrcW, containerW);
            double safeContH = Math.Max(safeSrcH, containerH);

            double nativeW = videoWidth > 0 ? videoWidth / safeScale : safeContW * 0.75;
            double nativeH = videoHeight > 0 ? videoHeight / safeScale : nativeW * (safeSrcH / safeSrcW);

            // Cap zoom at both the video's native resolution (1.0x) and 90% of the container
            // so there is always ~10% total padding (5% per side) around the zoomed video.
            double maxZoomW = safeContW * 0.90;
            double maxZoomH = safeContH * 0.90;
            double fitScale = Math.Min(1.0, Math.Min(maxZoomW / nativeW, maxZoomH / nativeH));
            double targetW = Math.Max(safeSrcW, Math.Round(nativeW * fitScale));
            double targetH = Math.Max(safeSrcH, Math.Round(nativeH * fitScale));

            if (targetW > safeContW)
            {
                double ratio = safeContW / targetW;
                targetW = safeContW;
                targetH = Math.Round(targetH * ratio);
            }
            if (targetH > safeContH)
            {
                double ratio = safeContH / targetH;
                targetH = safeContH;
                targetW = Math.Round(targetW * ratio);
            }

            double midX = safeContW / 2.0;
            double midY = safeContH / 2.0;
            double srcCenterX = srcX + (safeSrcW / 2.0);
            double srcCenterY = srcY + (safeSrcH / 2.0);

            double targetX;
            if (Math.Abs(srcCenterX - midX) <= 2.0)
            {
                targetX = midX - (targetW / 2.0);
            }
            else if (srcCenterX < midX)
            {
                // Left half -> zoom rightward towards center
                targetX = srcX;
            }
            else
            {
                // Right half -> zoom leftward towards center
                targetX = (srcX + safeSrcW) - targetW;
            }

            double targetY;
            if (Math.Abs(srcCenterY - midY) <= 2.0)
            {
                targetY = midY - (targetH / 2.0);
            }
            else if (srcCenterY < midY)
            {
                // Top half -> zoom downward towards center
                targetY = srcY;
            }
            else
            {
                // Bottom half -> zoom upward towards center
                targetY = (srcY + safeSrcH) - targetH;
            }

            double padX = Math.Min(Math.Round(safeContW * 0.05), Math.Max(0.0, (safeContW - targetW) / 2.0));
            double padY = Math.Min(Math.Round(safeContH * 0.05), Math.Max(0.0, (safeContH - targetH) / 2.0));

            targetX = Math.Clamp(Math.Round(targetX), padX, Math.Max(padX, safeContW - padX - targetW));
            targetY = Math.Clamp(Math.Round(targetY), padY, Math.Max(padY, safeContH - padY - targetH));

            return (targetX, targetY, Math.Round(targetW), Math.Round(targetH));
        }

        private IntPtr EnsureZoomPopupWindow(IntPtr ownerHwnd)
        {
            if (_zoomPopupHwnd != IntPtr.Zero && _zoomPopupOwnerHwnd == ownerHwnd)
            {
                return _zoomPopupHwnd;
            }

            DestroyZoomPopupWindow();
            _zoomPopupHwnd = Win32Interop.CreateOwnedPopupWindow(ownerHwnd);
            _zoomPopupOwnerHwnd = ownerHwnd;
            return _zoomPopupHwnd;
        }

        public void DestroyZoomPopupWindow()
        {
            if (_zoomPopupHwnd != IntPtr.Zero)
            {
                Win32Interop.DestroyWindow(_zoomPopupHwnd);
                _zoomPopupHwnd = IntPtr.Zero;
                _zoomPopupOwnerHwnd = IntPtr.Zero;
            }
        }

        /// <summary>
        /// Pops out the live mpv HWND into a dedicated owned top-level WS_POPUP window (guaranteed by Windows DWM
        /// to render above MainWindow and every sibling child video/DXGI swapchain) and zooms toward screen center.
        /// All coordinates are physical screen pixels.
        /// </summary>
        public void BeginLongPressZoom(
            VideoSlotViewModel slot,
            IntPtr ownerHwnd,
            double srcScreenX,
            double srcScreenY,
            double srcPxW,
            double srcPxH,
            double containerScreenX,
            double containerScreenY,
            double containerPxW,
            double containerPxH)
        {
            if (!IsLongPressZoomEnabled || _zoomSourceSlot != null) return;
            if (slot.WindowHandle == IntPtr.Zero || ownerHwnd == IntPtr.Zero) return;

            IntPtr mpvHwnd = Win32Interop.FindWindowEx(slot.WindowHandle, IntPtr.Zero, null, null);
            if (mpvHwnd == IntPtr.Zero) return;

            IntPtr popupHwnd = EnsureZoomPopupWindow(ownerHwnd);
            if (popupHwnd == IntPtr.Zero) return;

            if (slot.VideoWidth <= 0 && !string.IsNullOrEmpty(slot.CurrentVideoPath))
            {
                var meta = new Services.ScriptOrchestrator().GetVideoMetadata(slot.CurrentVideoPath);
                slot.VideoWidth = meta.Width;
                slot.VideoHeight = meta.Height;
            }

            _zoomSourceSlot = slot;
            _zoomedMpvHwnd = mpvHwnd;
            _zoomSourceScreenRect = (srcScreenX, srcScreenY, srcPxW, srcPxH);
            _zoomCurrentScreenRect = _zoomSourceScreenRect;
            slot.IsZoomed = true;
            slot.UpdateOverlay(false);

            // Compute target rect in physical pixels relative to the video container
            var relTarget = CalculateZoomRect(
                srcScreenX - containerScreenX,
                srcScreenY - containerScreenY,
                srcPxW,
                srcPxH,
                containerPxW,
                containerPxH,
                slot.VideoWidth,
                slot.VideoHeight,
                renderScaling: 1.0);

            var targetScreenRect = (
                containerScreenX + relTarget.X,
                containerScreenY + relTarget.Y,
                relTarget.W,
                relTarget.H);

            // Place owned popup directly over the tile, reparent mpv into it, and show on top
            Win32Interop.SetWindowPos(
                popupHwnd,
                IntPtr.Zero, // HWND_TOP
                (int)Math.Round(srcScreenX),
                (int)Math.Round(srcScreenY),
                Math.Max(1, (int)Math.Round(srcPxW)),
                Math.Max(1, (int)Math.Round(srcPxH)),
                Win32Interop.SWP_NOACTIVATE | Win32Interop.SWP_SHOWWINDOW);

            Win32Interop.SetParent(mpvHwnd, popupHwnd);
            Win32Interop.SetWindowPos(
                mpvHwnd,
                IntPtr.Zero,
                0,
                0,
                Math.Max(1, (int)Math.Round(srcPxW)),
                Math.Max(1, (int)Math.Round(srcPxH)),
                Win32Interop.SWP_NOZORDER | Win32Interop.SWP_NOACTIVATE | Win32Interop.SWP_SHOWWINDOW);

            StartZoomAnimation(_zoomSourceScreenRect, targetScreenRect, reversing: false);
        }

        public void EndLongPressZoom()
        {
            if (_zoomSourceSlot == null || _isZoomReversing) return;

            var snapTarget = _zoomSourceScreenRect;
            if (_zoomSourceSlot.WindowHandle != IntPtr.Zero &&
                Win32Interop.GetWindowRect(_zoomSourceSlot.WindowHandle, out var liveRect))
            {
                double liveW = liveRect.Right - liveRect.Left;
                double liveH = liveRect.Bottom - liveRect.Top;
                if (liveW > 10 && liveH > 10 && liveRect.Left > -5000 && liveRect.Top > -5000)
                {
                    snapTarget = (liveRect.Left, liveRect.Top, liveW, liveH);
                }
            }

            StartZoomAnimation(_zoomCurrentScreenRect, snapTarget, reversing: true);
        }

        public void ForceCancelZoom()
        {
            _zoomAnimTimer?.Stop();
            RestoreZoomedSlotImmediate();
        }

        private void StartZoomAnimation(
            (double X, double Y, double W, double H) from,
            (double X, double Y, double W, double H) to,
            bool reversing)
        {
            if (_zoomAnimTimer == null)
            {
                _zoomAnimTimer = new DispatcherTimer
                {
                    Interval = TimeSpan.FromMilliseconds(16)
                };
                _zoomAnimTimer.Tick += ZoomAnimTimer_Tick;
            }

            _zoomAnimFrom = from;
            _zoomAnimTo = to;
            _zoomAnimStart = DateTime.UtcNow;
            _isZoomReversing = reversing;
            _zoomAnimTimer.Start();
        }

        private void ZoomAnimTimer_Tick(object? sender, EventArgs e)
        {
            double elapsed = (DateTime.UtcNow - _zoomAnimStart).TotalMilliseconds;
            double t = Math.Clamp(elapsed / ZoomAnimationMs, 0.0, 1.0);
            double ease = 1.0 - Math.Pow(1.0 - t, 3.0);

            double x = _zoomAnimFrom.X + ((_zoomAnimTo.X - _zoomAnimFrom.X) * ease);
            double y = _zoomAnimFrom.Y + ((_zoomAnimTo.Y - _zoomAnimFrom.Y) * ease);
            double w = _zoomAnimFrom.W + ((_zoomAnimTo.W - _zoomAnimFrom.W) * ease);
            double h = _zoomAnimFrom.H + ((_zoomAnimTo.H - _zoomAnimFrom.H) * ease);

            _zoomCurrentScreenRect = (x, y, w, h);

            int pxX = (int)Math.Round(x);
            int pxY = (int)Math.Round(y);
            int pxW = Math.Max(1, (int)Math.Round(w));
            int pxH = Math.Max(1, (int)Math.Round(h));

            if (_zoomPopupHwnd != IntPtr.Zero)
            {
                Win32Interop.SetWindowPos(
                    _zoomPopupHwnd,
                    IntPtr.Zero, // HWND_TOP
                    pxX,
                    pxY,
                    pxW,
                    pxH,
                    Win32Interop.SWP_NOACTIVATE | Win32Interop.SWP_SHOWWINDOW);
            }

            if (_zoomedMpvHwnd != IntPtr.Zero)
            {
                Win32Interop.SetWindowPos(
                    _zoomedMpvHwnd,
                    IntPtr.Zero,
                    0,
                    0,
                    pxW,
                    pxH,
                    Win32Interop.SWP_NOZORDER | Win32Interop.SWP_NOACTIVATE);
            }

            if (t >= 1.0)
            {
                _zoomAnimTimer?.Stop();
                if (_isZoomReversing)
                {
                    RestoreZoomedSlotImmediate();
                }
            }
        }

        private void RestoreZoomedSlotImmediate()
        {
            var slot = _zoomSourceSlot;
            var mpvHwnd = _zoomedMpvHwnd;
            _zoomSourceSlot = null;
            _zoomedMpvHwnd = IntPtr.Zero;
            _isZoomReversing = false;

            if (slot != null)
            {
                slot.IsZoomed = false;
                if (mpvHwnd != IntPtr.Zero && slot.WindowHandle != IntPtr.Zero)
                {
                    Win32Interop.SetParent(mpvHwnd, slot.WindowHandle);
                    int w = Math.Max(1, (int)Math.Round(_zoomSourceScreenRect.W));
                    int h = Math.Max(1, (int)Math.Round(_zoomSourceScreenRect.H));
                    if (Win32Interop.GetWindowRect(slot.WindowHandle, out var rect))
                    {
                        w = Math.Max(1, rect.Right - rect.Left);
                        h = Math.Max(1, rect.Bottom - rect.Top);
                    }
                    Win32Interop.SetWindowPos(
                        mpvHwnd,
                        IntPtr.Zero,
                        0,
                        0,
                        w,
                        h,
                        Win32Interop.SWP_NOZORDER | Win32Interop.SWP_NOACTIVATE | Win32Interop.SWP_SHOWWINDOW);
                }
            }

            if (_zoomPopupHwnd != IntPtr.Zero)
            {
                Win32Interop.ShowWindow(_zoomPopupHwnd, Win32Interop.SW_HIDE);
            }
        }
    }
}
