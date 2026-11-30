using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Threading.Tasks;

namespace GridVids.ViewModels
{
    public partial class MainViewModel
    {
        private Avalonia.Threading.DispatcherTimer? _stackTimer;
        private int _stackQuadrantStep = 0; // 0 = reveal Quad 1, 1 = reveal Quad 2, 2 = reveal Quad 3, 3 = reveal Quad 4
        private bool _isStackRunning = false;

        private void InitializeStackTimer()
        {
            _stackTimer = new Avalonia.Threading.DispatcherTimer
            {
                Interval = TimeSpan.FromSeconds(Math.Max(0.1, StackDelay))
            };
            _stackTimer.Tick += StackTimer_Tick;
            UpdateStackTimer();
        }

        private void UpdateStackTimer()
        {
            if (_stackTimer == null) return;

            if (IsStackableEnabled)
            {
                _stackQuadrantStep = 0;
                _isStackRunning = false;
                _stackTimer.Interval = TimeSpan.FromSeconds(Math.Max(0.1, StackDelay));
                _stackTimer.Stop();
                _stackTimer.Start();
            }
            else
            {
                _stackTimer.Stop();
                ClearStackSlots();
            }
        }

        private void ClearStackSlots()
        {
            _isStackRunning = false;
            if (StackSlots.Count > 0)
            {
                var slotsToStop = StackSlots.ToList();
                StackSlots.Clear();
                _playbackService.Stop(slotsToStop);
            }
        }

        private void RescaleStackSlots(double oldW, double oldH, double newW, double newH)
        {
            if (!IsStackableEnabled || StackSlots.Count == 0) return;
            if (oldW <= 100 || oldH <= 100 || newW <= 100 || newH <= 100) return;

            double scaleX = newW / oldW;
            double scaleY = newH / oldH;

            if (Math.Abs(scaleX - 1.0) < 0.0001 && Math.Abs(scaleY - 1.0) < 0.0001) return;

            foreach (var slot in StackSlots)
            {
                slot.CollageX *= scaleX;
                slot.CollageWidth *= scaleX;
                slot.CollageY *= scaleY;
                slot.CollageHeight *= scaleY;
            }
        }

        private async void StackTimer_Tick(object? sender, EventArgs e)
        {
            if (!IsStackableEnabled || !IsVideoPlaying || string.IsNullOrWhiteSpace(VideoPath))
            {
                return;
            }

            if (_isStackRunning) return;
            _isStackRunning = true;

            try
            {
                double effectiveW = ContainerWidth > 100 ? ContainerWidth : 1500;
                double effectiveH = ContainerHeight > 100 ? ContainerHeight : 800;

                int curRows = Rows > 0 ? Rows : 2;
                int curCols = Columns > 0 ? Columns : 2;
                double cellW = effectiveW / curCols;
                double cellH = effectiveH / curRows;
                double quadW = cellW / 2.0;
                double quadH = cellH / 2.0;

                if (_stackQuadrantStep >= 0 && _stackQuadrantStep < 4)
                {
                    // Quadrant offsets (Clockwise: 0=Top-Left, 1=Top-Right, 2=Bottom-Right, 3=Bottom-Left)
                    int quadIndex = _stackQuadrantStep;
                    _stackQuadrantStep++;

                    double qOffsetX = 0;
                    double qOffsetY = 0;

                    switch (quadIndex)
                    {
                        case 0: // Top-Left
                            qOffsetX = 0;
                            qOffsetY = 0;
                            break;
                        case 1: // Top-Right
                            qOffsetX = quadW;
                            qOffsetY = 0;
                            break;
                        case 2: // Bottom-Right
                            qOffsetX = quadW;
                            qOffsetY = quadH;
                            break;
                        case 3: // Bottom-Left
                            qOffsetX = 0;
                            qOffsetY = quadH;
                            break;
                    }

                    await LoadAndDisplayQuadrantSlotsAsync(quadIndex, qOffsetX, qOffsetY, quadW, quadH, curRows, curCols, cellW, cellH);
                }
                else
                {
                    // The 4 stack videos have completed.
                    _stackQuadrantStep = 0;

                    if (!IsScrollEnabled)
                    {
                        // Refresh base grid videos
                        await ExecutePlayback();
                    }

                    // Buffer delay: wait for base videos to decode and present frames before clearing overlays
                    await Task.Delay(1000);

                    // Clear the overlays from the previous 4-stack cycle
                    ClearStackSlots();
                }
            }
            catch (Exception ex)
            {
                Debug.WriteLine($"Stack timer error: {ex.Message}");
            }
            finally
            {
                _isStackRunning = false;
            }
        }

        private async Task LoadAndDisplayQuadrantSlotsAsync(int quadIndex, double qOffsetX, double qOffsetY, double quadW, double quadH, int curRows, int curCols, double cellW, double cellH)
        {
            var newSlots = new List<VideoSlotViewModel>();

                if (IsScrollEnabled && ScrollSlots.Count > 0)
                {
                        // Anchor stacked quadrants directly to the currently visible scrolling background cells
                        // so they align with and scroll in lockstep with each background video.
                        double effectiveH = ContainerHeight > 100 ? ContainerHeight : 800;
                    var visibleScrollSlots = ScrollSlots
                        .Where(s => (s.CollageY + s.CollageHeight) > 0 && s.CollageY < effectiveH)
                        .ToList();

                    foreach (var bgSlot in visibleScrollSlots)
                    {
                        double bgQuadW = bgSlot.CollageWidth / 2.0;
                        double bgQuadH = bgSlot.CollageHeight / 2.0;
                        double offsetX = (quadIndex == 1 || quadIndex == 2) ? bgQuadW : 0;
                        double offsetY = (quadIndex == 2 || quadIndex == 3) ? bgQuadH : 0;

                        var s = new VideoSlotViewModel
                        {
                            CollageX = Math.Round(bgSlot.CollageX + offsetX),
                            CollageY = bgSlot.CollageY + offsetY,
                            CollageWidth = Math.Round(bgQuadW),
                            CollageHeight = Math.Round(bgQuadH),
                            IsCollageVisible = false, // Start hidden off-screen while buffering
                            Opacity = 1.0,
                            Index = StackSlots.Count + newSlots.Count
                        };
                        newSlots.Add(s);
                    }
                }
                else
                {
                    for (int r = 0; r < curRows; r++)
                    {
                        for (int c = 0; c < curCols; c++)
                        {
                            double posX = Math.Round((c * cellW) + qOffsetX);
                            double posY = Math.Round((r * cellH) + qOffsetY);
                            double width = Math.Round(quadW);
                            double height = Math.Round(quadH);

                            var s = new VideoSlotViewModel
                            {
                                CollageX = posX,
                                CollageY = posY,
                                CollageWidth = width,
                                CollageHeight = height,
                                IsCollageVisible = false, // Start hidden off-screen while buffering
                                Opacity = 1.0,
                                Index = StackSlots.Count + newSlots.Count
                            };
                            newSlots.Add(s);
                        }
                    }
                }

            foreach (var s in newSlots)
            {
                StackSlots.Add(s);
            }

            // Wait for window handles to be created
            var sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < 2500 && newSlots.Any(s => s.WindowHandle == IntPtr.Zero))
            {
                await Task.Delay(50);
            }

            var validSlots = newSlots.Where(s => s.WindowHandle != IntPtr.Zero).ToList();
            var invalidSlots = newSlots.Where(s => s.WindowHandle == IntPtr.Zero).ToList();
            foreach (var inv in invalidSlots)
            {
                StackSlots.Remove(inv);
            }

            if (validSlots.Count > 0 && IsStackableEnabled)
            {
                var excluded = VideoSlots.Concat(ScrollSlots).Concat(StackSlots)
                    .Select(s => s.CurrentVideoPath)
                    .Where(p => !string.IsNullOrEmpty(p))
                    .Cast<string>()
                    .ToHashSet();

                List<string> vids;
                if (IsSingleVidEnabled)
                {
                    vids = await GetRecycledOrFreshVideosAsync(validSlots.Count, excluded, preferExclusion: false);
                }
                else
                {
                    // Random stacked videos for each grid slot
                    vids = await _videoLibraryService.GetRandomVideosAsync(validSlots.Count, excluded, isSingleVidMode: false);
                    if (vids.Count < validSlots.Count)
                    {
                        // If library has fewer videos than needed after excluding active ones, fetch unconstrained random
                        int remaining = validSlots.Count - vids.Count;
                        var fallback = await _videoLibraryService.GetRandomVideosAsync(remaining, null, isSingleVidMode: false);
                        vids.AddRange(fallback);
                    }
                }

                if (vids.Count > 0)
                {
                    for (int i = 0; i < validSlots.Count && i < vids.Count; i++)
                    {
                        validSlots[i].CurrentVideoPath = vids[i];
                    }
                    await _playbackService.PlayAsync(validSlots, vids);

                    // Buffer Delay: Wait for MPV to initialize, decode, and render frames before displaying
                    await Task.Delay(1000);

                    if (!IsStackableEnabled) return;

                    // Reveal all quadrant slots on screen simultaneously, already playing
                    foreach (var s in validSlots)
                    {
                        s.IsCollageVisible = true;
                    }
                }
                else
                {
                    foreach (var s in validSlots)
                    {
                        StackSlots.Remove(s);
                    }
                }
            }
            else if (validSlots.Count == 0)
            {
                // No slots obtained window handles; remove all newSlots
                foreach (var s in newSlots)
                {
                    StackSlots.Remove(s);
                }
            }
        }
    }
}
