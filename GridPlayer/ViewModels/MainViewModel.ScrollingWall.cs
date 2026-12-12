using CommunityToolkit.Mvvm.ComponentModel;
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;

namespace GridVids.ViewModels
{
    public partial class MainViewModel
    {
        private Avalonia.Threading.DispatcherTimer? _scrollTimer;
        private DateTime _lastScrollTick;
        private bool _isSpawningScrollRow = false;
        private bool _isSwappingScrollGrid = false;
        private int _scrollVideoBatchIndex = 0;
        public ObservableCollection<string> ScrollDirectionOptions { get; } = new() { "Up", "Down" };

        [ObservableProperty]
        private string _selectedScrollDirection = "Up";
        partial void OnSelectedScrollDirectionChanged(string value)
        {
            IsScrollDown = value == "Down";
            SaveSettings();
            OnPropertyChanged(nameof(DebugModeDetails));
        }

        [ObservableProperty]
        private bool _isScrollDown = false;
        partial void OnIsScrollDownChanged(bool value)
        {
            SelectedScrollDirection = value ? "Down" : "Up";
            SaveSettings();
        }

        [ObservableProperty]
        private double _scrollSpeed = 80.0;

        partial void OnScrollSpeedChanged(double value)
        {
            SaveSettings();
            OnPropertyChanged(nameof(DebugModeDetails));
        }

        private async Task StartScrollAsync(List<string>? initialVideos = null)
        {
            if (_scrollTimer == null)
            {
                _scrollTimer = new Avalonia.Threading.DispatcherTimer
                {
                    Interval = TimeSpan.FromMilliseconds(16) // ~60 FPS ultra-smooth animation
                };
                _scrollTimer.Tick += ScrollTimer_Tick;
            }

            _scrollTimer.Stop();
            ClearScrollSlots();
            IsVideoPlaying = true;
            IsControlBarVisible = false;
            IsTitleBarVisible = false;

            int curRows = Rows > 0 ? Rows : 2;
            int curCols = Columns > 0 ? Columns : 4;

            double effectiveW = ContainerWidth > 100 ? ContainerWidth : 1500;
            double effectiveH = ContainerHeight > 100 ? ContainerHeight : 800;

            double cellW = effectiveW / (double)curCols;
            double cellH = effectiveH / (double)curRows;

            var sourceVideos = (initialVideos != null && initialVideos.Count > 0)
                ? initialVideos
                : (_currentVideoBatch.Count > 0 ? _currentVideoBatch : GetCurrentActiveVideoBatch());

            int totalInitialSlots = (curRows + 1) * curCols;
            if (sourceVideos == null || sourceVideos.Count == 0)
            {
                sourceVideos = await _videoLibraryService.GetRandomVideosAsync(totalInitialSlots, null, IsSingleVidEnabled);
            }
            else if (!IsSingleVidEnabled && sourceVideos.Distinct().Count() < totalInitialSlots)
            {
                var distinctSource = sourceVideos.Distinct().ToList();
                var excluded = new HashSet<string>(distinctSource);
                var additional = await _videoLibraryService.GetRandomVideosAsync(totalInitialSlots - distinctSource.Count, excluded, isSingleVidMode: false);
                distinctSource.AddRange(additional);
                if (distinctSource.Count < totalInitialSlots)
                {
                    var unconstrained = await _videoLibraryService.GetRandomVideosAsync(totalInitialSlots - distinctSource.Count, null, isSingleVidMode: false);
                    distinctSource.AddRange(unconstrained);
                }
                sourceVideos = distinctSource;
            }

            if (sourceVideos != null && sourceVideos.Count > 0)
            {
                _currentVideoBatch = sourceVideos.ToList();
            }

            _scrollVideoBatchIndex = 0;
            Func<List<string>?> getNextRowVideos = () =>
            {
                if (sourceVideos == null || sourceVideos.Count == 0) return null;
                var rowList = new List<string>();
                for (int c = 0; c < curCols; c++)
                {
                    rowList.Add(sourceVideos[_scrollVideoBatchIndex % sourceVideos.Count]);
                    _scrollVideoBatchIndex++;
                }
                return rowList;
            };

            // Spawn initial rows for all visible rows on screen
            for (int r = 0; r < curRows; r++)
            {
                var rowVideos = getNextRowVideos();
                await SpawnScrollRowAsync(r * cellH, cellW, cellH, curCols, rowVideos);
            }

            if (SelectedScrollDirection == "Down")
            {
                // Spawn 1 pre-loading row above viewport
                var rowVideos = getNextRowVideos();
                _ = SpawnScrollRowAsync(-cellH, cellW, cellH, curCols, rowVideos);
            }
            else
            {
                // Spawn 1 pre-loading row below viewport
                var rowVideos = getNextRowVideos();
                _ = SpawnScrollRowAsync(curRows * cellH, cellW, cellH, curCols, rowVideos);
            }

            _lastScrollTick = DateTime.Now;
            _scrollTimer.Start();

            if (IsBoomerangEnabled)
            {
                StartBoomerang();
            }
        }

        private void StartScroll(List<string>? initialVideos = null)
        {
            initialVideos ??= GetCurrentActiveVideoBatch();
            if (initialVideos == null || initialVideos.Count == 0)
            {
                initialVideos = _currentVideoBatch.Count > 0 ? _currentVideoBatch.ToList() : null;
            }
            _ = StartScrollAsync(initialVideos);
        }

        private async Task SwapScrollGridSeamlesslyAsync(List<string>? initialVideos = null)
        {
            if (_isSwappingScrollGrid) return;

            if (ScrollSlots.Count == 0)
            {
                await StartScrollAsync(initialVideos);
                return;
            }

            _isSwappingScrollGrid = true;
            var oldSlots = ScrollSlots.ToList();
            var newSlots = new List<VideoSlotViewModel>();

            try
            {
                int curRows = Rows > 0 ? Rows : 2;
                int curCols = Columns > 0 ? Columns : 4;

                double effectiveW = ContainerWidth > 100 ? ContainerWidth : 1500;
                double effectiveH = ContainerHeight > 100 ? ContainerHeight : 800;

                double cellW = effectiveW / (double)curCols;
                double cellH = effectiveH / (double)curRows;

                var sourceVideos = (initialVideos != null && initialVideos.Count > 0)
                    ? initialVideos
                    : (_currentVideoBatch.Count > 0 ? _currentVideoBatch : GetCurrentActiveVideoBatch());

                int totalInitialSlots = (curRows + 1) * curCols;
                if (sourceVideos == null || sourceVideos.Count == 0)
                {
                    sourceVideos = await _videoLibraryService.GetRandomVideosAsync(totalInitialSlots, null, IsSingleVidEnabled);
                }
                else if (!IsSingleVidEnabled && sourceVideos.Distinct().Count() < totalInitialSlots)
                {
                    var distinctSource = sourceVideos.Distinct().ToList();
                    var excluded = new HashSet<string>(distinctSource);
                    var additional = await _videoLibraryService.GetRandomVideosAsync(totalInitialSlots - distinctSource.Count, excluded, isSingleVidMode: false);
                    distinctSource.AddRange(additional);
                    if (distinctSource.Count < totalInitialSlots)
                    {
                        var unconstrained = await _videoLibraryService.GetRandomVideosAsync(totalInitialSlots - distinctSource.Count, null, isSingleVidMode: false);
                        distinctSource.AddRange(unconstrained);
                    }
                    sourceVideos = distinctSource;
                }

                if (sourceVideos != null && sourceVideos.Count > 0)
                {
                    _currentVideoBatch = sourceVideos.ToList();
                }

                _scrollVideoBatchIndex = 0;
                Func<List<string>?> getNextRowVideos = () =>
                {
                    if (sourceVideos == null || sourceVideos.Count == 0) return null;
                    var rowList = new List<string>();
                    for (int c = 0; c < curCols; c++)
                    {
                        rowList.Add(sourceVideos[_scrollVideoBatchIndex % sourceVideos.Count]);
                        _scrollVideoBatchIndex++;
                    }
                    return rowList;
                };

                // Pre-render all new rows off-screen (IsCollageVisible = false) concurrently
                // while the old scrolling wall keeps playing smoothly underneath.
                var spawnTasks = new List<Task<List<VideoSlotViewModel>>>();
                for (int r = 0; r < curRows; r++)
                {
                    var rowVideos = getNextRowVideos();
                    spawnTasks.Add(SpawnScrollRowAsync(r * cellH, cellW, cellH, curCols, rowVideos, startVisible: false));
                }

                double preloadY = SelectedScrollDirection == "Down" ? -cellH : curRows * cellH;
                spawnTasks.Add(SpawnScrollRowAsync(preloadY, cellW, cellH, curCols, getNextRowVideos(), startVisible: false));

                var spawnedRows = await Task.WhenAll(spawnTasks);
                foreach (var row in spawnedRows)
                {
                    newSlots.AddRange(row);
                }

                // Buffer delay so mpv decodes and presents initial frames into every off-screen HWND
                await Task.Delay(800);

                if (!IsScrollEnabled || !IsVideoPlaying)
                {
                    foreach (var s in newSlots) ScrollSlots.Remove(s);
                    _playbackService.Stop(newSlots);
                    return;
                }

                // Atomic cutover: reveal all pre-rendered new slots on screen simultaneously
                foreach (var s in newSlots)
                {
                    s.IsCollageVisible = true;
                }

                // If Stackable is active, reset overlays right at cutover so they re-align to the new grid
                if (IsStackableEnabled)
                {
                    _stackQuadrantStep = 0;
                    ClearStackSlots();
                }

                // Brief paint overlap before removing old scrolling slots
                await Task.Delay(100);

                foreach (var old in oldSlots)
                {
                    ScrollSlots.Remove(old);
                }
                _playbackService.Stop(oldSlots);

                _lastScrollTick = DateTime.Now;
                if (_scrollTimer != null && !_scrollTimer.IsEnabled)
                {
                    _scrollTimer.Start();
                }

                if (IsBoomerangEnabled)
                {
                    StartBoomerang();
                }
            }
            finally
            {
                _isSwappingScrollGrid = false;
            }
        }

        private void StopScroll()
        {
            _scrollTimer?.Stop();
            ClearScrollSlots();
        }

        private void ClearScrollSlots()
        {
            if (ScrollSlots.Count > 0)
            {
                var slotsToStop = ScrollSlots.ToList();
                ScrollSlots.Clear();
                _playbackService.Stop(slotsToStop);
            }
        }

        private void RescaleScrollSlots(double oldW, double oldH, double newW, double newH)
        {
            if (!IsScrollEnabled || ScrollSlots.Count == 0) return;
            if (oldW <= 100 || oldH <= 100 || newW <= 100 || newH <= 100) return;

            double scaleX = newW / oldW;
            double scaleY = newH / oldH;

            if (Math.Abs(scaleX - 1.0) < 0.0001 && Math.Abs(scaleY - 1.0) < 0.0001) return;

            foreach (var slot in ScrollSlots)
            {
                slot.CollageX *= scaleX;
                slot.CollageWidth *= scaleX;
                slot.CollageY *= scaleY;
                slot.CollageHeight *= scaleY;
            }
        }

        private void CleanUpOffScreenScrollSlots()
        {
            double effectiveH = ContainerHeight > 100 ? ContainerHeight : 800;
            var offScreen = ScrollSlots.Where(s => !s.IsZoomed && ((s.CollageY + s.CollageHeight) <= 0 || s.CollageY >= effectiveH)).ToList();
            if (offScreen.Count > 0)
            {
                foreach (var slot in offScreen)
                {
                    ScrollSlots.Remove(slot);
                }
                _playbackService.Stop(offScreen);
            }
        }

        public void AdvanceScrollPositions(double dy, double effectiveH, bool isDown)
        {
            // 1. Move visible scroll slots (leave off-screen pre-rendering swap slots parked until cutover)
            var slotsCopy = ScrollSlots.Where(s => s.IsCollageVisible).ToList();
            foreach (var slot in slotsCopy)
            {
                slot.CollageY += dy;
            }

            // Move stacked overlay slots alongside the scrolling background when Stackable is also active
            if (IsStackableEnabled && StackSlots.Count > 0)
            {
                var stackCopy = StackSlots.ToList();
                foreach (var slot in stackCopy)
                {
                    slot.CollageY += dy;
                }
            }

            // 2. Off-screen cleanup for visible ScrollSlots (preserve any slot currently popped out by Long-Press Zoom)
            List<VideoSlotViewModel> offScreen = isDown
                ? ScrollSlots.Where(s => !s.IsZoomed && s.IsCollageVisible && s.CollageY >= effectiveH).ToList()
                : ScrollSlots.Where(s => !s.IsZoomed && s.IsCollageVisible && (s.CollageY + s.CollageHeight) <= 0).ToList();

            if (offScreen.Count > 0)
            {
                foreach (var slot in offScreen)
                {
                    ScrollSlots.Remove(slot);
                }
                _playbackService.Stop(offScreen);
            }

            // Off-screen cleanup for scrolled StackSlots
            if (IsStackableEnabled && StackSlots.Count > 0)
            {
                List<VideoSlotViewModel> offScreenStack = isDown
                    ? StackSlots.Where(s => s.CollageY >= effectiveH).ToList()
                    : StackSlots.Where(s => (s.CollageY + s.CollageHeight) <= 0).ToList();

                if (offScreenStack.Count > 0)
                {
                    foreach (var slot in offScreenStack)
                    {
                        StackSlots.Remove(slot);
                    }
                    _playbackService.Stop(offScreenStack);
                }
            }
        }

        private async Task<List<VideoSlotViewModel>> SpawnScrollRowAsync(double startY, double cellW, double cellH, int cols, List<string>? rowVideos = null, bool startVisible = true)
        {
            if (string.IsNullOrWhiteSpace(VideoPath)) return new List<VideoSlotViewModel>();

            // Pre-resolve videos for these slots so CurrentVideoPath is never empty
            List<string> videos;
            if (rowVideos != null && rowVideos.Count > 0)
            {
                if (IsSingleVidEnabled)
                {
                    videos = Enumerable.Repeat(rowVideos[0], cols).ToList();
                }
                else
                {
                    videos = new List<string>(rowVideos);
                    while (videos.Count < cols)
                    {
                        videos.Add(rowVideos[videos.Count % rowVideos.Count]);
                    }
                    if (videos.Count > cols)
                    {
                        videos = videos.Take(cols).ToList();
                    }
                }
            }
            else if (_currentVideoBatch != null && _currentVideoBatch.Count > 0)
            {
                if (IsSingleVidEnabled)
                {
                    videos = Enumerable.Repeat(_currentVideoBatch[0], cols).ToList();
                }
                else
                {
                    videos = new List<string>();
                    for (int i = 0; i < cols; i++)
                    {
                        videos.Add(_currentVideoBatch[_scrollVideoBatchIndex % _currentVideoBatch.Count]);
                        _scrollVideoBatchIndex++;
                    }
                }
            }
            else
            {
                videos = await _videoLibraryService.GetRandomVideosAsync(cols, null, IsSingleVidEnabled);
                if (videos.Count > 0 && (_currentVideoBatch == null || _currentVideoBatch.Count == 0))
                {
                    _currentVideoBatch = videos.Distinct().ToList();
                }
            }

            var newSlots = new List<VideoSlotViewModel>();
            for (int c = 0; c < cols; c++)
            {
                double x1 = Math.Round(c * cellW);
                double x2 = Math.Round((c + 1) * cellW);
                double w = x2 - x1;

                string videoPath = (videos.Count > 0) ? videos[c % videos.Count] : "";

                var slot = new VideoSlotViewModel
                {
                    CollageX = x1,
                    CollageY = startY,
                    CollageWidth = w,
                    CollageHeight = cellH,
                    Opacity = 1.0,
                    CurrentVideoPath = videoPath,
                    IsCollageVisible = startVisible,
                    Index = ScrollSlots.Count + newSlots.Count
                };
                newSlots.Add(slot);
            }

            foreach (var s in newSlots) ScrollSlots.Add(s);

            // Offload handle polling and MPV process startup to background task
            await Task.Run(async () =>
            {
                int retries = 0;
                while (newSlots.Any(s => s.WindowHandle == IntPtr.Zero) && retries < 40)
                {
                    await Task.Delay(25);
                    retries++;
                }

                var validSlots = newSlots.Where(s => s.WindowHandle != IntPtr.Zero).ToList();
                if (validSlots.Count > 0 && videos.Count > 0)
                {
                    var playVideos = validSlots.Select(s => s.CurrentVideoPath).ToList();
                    await _playbackService.PlayAsync(validSlots, playVideos);
                }
            });

            // Keep any visible Stackable overlays on top of newly created ScrollSlot child HWNDs
            if (IsStackableEnabled && StackSlots.Count > 0)
            {
                Avalonia.Threading.Dispatcher.UIThread.Post(BringVisibleStackSlotsToTop);
            }

            return newSlots;
        }

        private void ScrollTimer_Tick(object? sender, EventArgs e)
        {
            if (!IsScrollEnabled || !IsVideoPlaying) return;

            var now = DateTime.Now;
            double dt = (now - _lastScrollTick).TotalSeconds;
            _lastScrollTick = now;
            if (dt > 0.05) dt = 0.05; // Cap delta time to prevent frame jumps

            double delta = ScrollSpeed * dt;

            int curRows = Rows > 0 ? Rows : 2;
            int curCols = Columns > 0 ? Columns : 4;

            double effectiveW = ContainerWidth > 100 ? ContainerWidth : 1500;
            double effectiveH = ContainerHeight > 100 ? ContainerHeight : 800;
            double cellW = effectiveW / (double)curCols;
            double cellH = effectiveH / (double)curRows;

            bool isDown = SelectedScrollDirection == "Down";
            double dy = isDown ? delta : -delta;

            // 1 & 2. Move all scroll slots (and any stacked overlay slots) and clean up off-screen slots
            AdvanceScrollPositions(dy, effectiveH, isDown);

            // 3. Preload next row
            if (!_isSpawningScrollRow && !_isSwappingScrollGrid && ScrollSlots.Count > 0)
            {
                var visibleScrollSlots = ScrollSlots.Where(s => s.IsCollageVisible).ToList();
                if (visibleScrollSlots.Count == 0) return;

                if (isDown)
                {
                    double minY = visibleScrollSlots.Min(s => s.CollageY);
                    if (minY >= -cellH * 0.5)
                    {
                        _isSpawningScrollRow = true;
                        double spawnY = minY - cellH;
                        _ = Task.Run(async () =>
                        {
                            await SpawnScrollRowAsync(spawnY, cellW, cellH, curCols);
                            _isSpawningScrollRow = false;
                        });
                    }
                }
                else
                {
                    double maxY = visibleScrollSlots.Max(s => s.CollageY);
                    if (maxY + cellH <= effectiveH + (cellH * 0.5))
                    {
                        _isSpawningScrollRow = true;
                        double spawnY = maxY + cellH;
                        _ = Task.Run(async () =>
                        {
                            await SpawnScrollRowAsync(spawnY, cellW, cellH, curCols);
                            _isSpawningScrollRow = false;
                        });
                    }
                }
            }
        }
    }
}
