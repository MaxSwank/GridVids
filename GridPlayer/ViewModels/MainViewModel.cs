using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using GridVids.Models;
using GridVids.Services;
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Linq;
using System.Threading.Tasks;
using Avalonia.Controls;
using GridVids.Interop;

namespace GridVids.ViewModels
{
    public partial class MainViewModel : ObservableObject
    {
        private readonly SettingsService _settingsService;
        private readonly VideoLibraryService _videoLibraryService;
        private readonly PlaybackService _playbackService;
        private List<string> _currentVideoBatch = new();
        public IReadOnlyList<string> CurrentVideoBatch => _currentVideoBatch;

        public ObservableCollection<VideoSlotViewModel> VideoSlots { get; } = new();
        public ObservableCollection<VideoSlotViewModel> StackSlots { get; } = new();
        public ObservableCollection<VideoSlotViewModel> ScrollSlots { get; } = new();

        public MainViewModel() : this(new SettingsService())
        {
        }

        public MainViewModel(SettingsService settingsService)
        {
            _settingsService = settingsService;
            _videoLibraryService = new VideoLibraryService();
            _playbackService = new PlaybackService();

            // Load Settings
            var settings = _settingsService.LoadSettings();
            _isSwapEnabled = settings.IsSwapEnabled;
            _isSingleVidEnabled = settings.IsSingleVidEnabled;
            _isRandomStartEnabled = settings.IsRandomStartEnabled;
            _isMuted = settings.IsMuted;
            _volume = Math.Clamp(settings.Volume, 0, 100);
            _selectedGrid1 = !string.IsNullOrEmpty(settings.SelectedGrid1) ? settings.SelectedGrid1 : "2x2";
            _selectedGrid2 = !string.IsNullOrEmpty(settings.SelectedGrid2) ? settings.SelectedGrid2 : "3x3";
            _selectedRandomize = !string.IsNullOrEmpty(settings.SelectedRandomize) ? settings.SelectedRandomize : "None";
            _isRandomSwapEnabled = settings.IsRandomSwapEnabled || (_selectedRandomize != "None");
            if (_isRandomSwapEnabled && _selectedRandomize == "None")
            {
                _selectedRandomize = "Multiple";
            }
            _isStackableEnabled = settings.IsStackableEnabled;
            _isScrollEnabled = settings.IsScrollEnabled;
            _isBoomerangEnabled = settings.IsBoomerangEnabled;
            _scrollSpeed = settings.ScrollSpeed > 0 ? settings.ScrollSpeed : 80.0;
            _selectedScrollDirection = !string.IsNullOrEmpty(settings.SelectedScrollDirection) ? settings.SelectedScrollDirection : "Up";
            _isScrollDown = _selectedScrollDirection == "Down";
            _selectedDelay = settings.SelectedDelay > 0 ? settings.SelectedDelay : 10.0;
            _swapDelay = settings.SwapDelay > 0 ? settings.SwapDelay : 2.0;
            _boomerangDelay = settings.BoomerangDelay > 0 ? settings.BoomerangDelay : 10.0;
            _stackDelay = settings.StackDelay > 0 ? settings.StackDelay : 2.0;
            _isAutoHideEnabled = settings.IsAutoHideEnabled;
            _isLongPressZoomEnabled = settings.IsLongPressZoomEnabled;
            _isDebugEnabled = settings.IsDebugEnabled;
            ShouldAutoPlayOnStart = settings.IsPlaying;

            _isGridVisible = !_isScrollEnabled;

            _isSloMoEnabled = settings.IsSloMoEnabled;

            _playbackService.IsRandomStartEnabled = _isRandomStartEnabled;
            _playbackService.IsMuted = _isMuted;
            _playbackService.Volume = _volume;
            _playbackService.IsSloMo = _isSloMoEnabled;

            InitializeOptions();
            InitializeSwapTimer();
            InitializeRandomizeTimer();
            InitializeStackTimer();
            InitializeBoomerangTimer();

            _rows = settings.Rows > 0 ? settings.Rows : 2;
            _columns = settings.Columns > 0 ? settings.Columns : 2;
            _videoPath = settings.VideoPath ?? string.Empty;

            if (!string.IsNullOrEmpty(_videoPath))
            {
                // Ensure cache is populated before first playback
                _ = _videoLibraryService.RefreshCacheAsync(_videoPath).ContinueWith(t =>
                {
                        if (!t.IsFaulted && ShouldAutoPlayOnStart)
                        {
                            if (IsScrollEnabled) StartScroll();
                            else _ = ExecutePlayback();
                        }
                }, TaskScheduler.FromCurrentSynchronizationContext());
            }

            UpdateGrid();
            ValidateDelay();
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private int _rows = 2;

        private bool _suppressAutoRun = false;

        partial void OnRowsChanged(int value)
        {
            if (!_suppressAutoRun)
            {
                int bestCols = CalculateBestColumnsFor16x9(value);
                if (bestCols != Columns)
                {
                    _suppressAutoRun = true;
                    try { Columns = bestCols; }
                    finally { _suppressAutoRun = false; }
                }
            }

            UpdateGrid();
            ValidateDelay();
            SaveSettings();

            if (IsStackableEnabled)
            {
                _stackQuadrantStep = 0;
                ClearStackSlots();
            }

            if (IsScrollEnabled && !_suppressAutoRun)
            {
                var batch = GetCurrentActiveVideoBatch();
                if (batch.Count == 0 && _currentVideoBatch.Count > 0) batch = _currentVideoBatch.ToList();
                StartScroll(batch);
            }
            else if (!IsScrollEnabled && !string.IsNullOrEmpty(VideoPath) && !_suppressAutoRun)
            {
                _ = ExecutePlayback(GetCurrentActiveVideoBatch());
            }
        }

        private int CalculateBestColumnsFor16x9(int rows)
        {
            if (rows <= 0) return 2;

            double containerW = ContainerWidth > 100 ? ContainerWidth : 1600.0;
            double containerH = ContainerHeight > 100 ? ContainerHeight : 900.0;

            const double targetRatio = 16.0 / 9.0;

            int bestCols = 1;
            double minDiff = double.MaxValue;

            for (int c = 1; c <= 8; c++)
            {
                double cellW = containerW / c;
                double cellH = containerH / rows;
                double ratio = cellW / cellH;

                double diff = Math.Abs(ratio - targetRatio);
                if (diff < minDiff)
                {
                    minDiff = diff;
                    bestCols = c;
                }
            }

            return bestCols;
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private int _columns = 2;

        partial void OnColumnsChanged(int value)
        {
            UpdateGrid();
            ValidateDelay();
            SaveSettings();

            if (IsStackableEnabled)
            {
                _stackQuadrantStep = 0;
                ClearStackSlots();
            }

            if (IsScrollEnabled && !_suppressAutoRun)
            {
                var batch = GetCurrentActiveVideoBatch();
                if (batch.Count == 0 && _currentVideoBatch.Count > 0) batch = _currentVideoBatch.ToList();
                StartScroll(batch);
            }
            else if (!IsScrollEnabled && !string.IsNullOrEmpty(VideoPath) && !_suppressAutoRun)
            {
                _ = ExecutePlayback(GetCurrentActiveVideoBatch());
            }
        }

        [ObservableProperty]
        private string _videoPath = string.Empty;

        partial void OnVideoPathChanged(string value)
        {
            SaveSettings();
            if (!string.IsNullOrEmpty(value))
            {
                _ = _videoLibraryService.RefreshCacheAsync(value).ContinueWith(t =>
                {
                    if (!t.IsFaulted)
                    {
                        if (IsScrollEnabled) StartScroll();
                        else _ = ExecutePlayback();
                    }
                }, TaskScheduler.FromCurrentSynchronizationContext());
            }
        }

        public Func<Task<string?>>? ShowFolderPickerAsync { get; set; }

        [RelayCommand]
        public async Task SelectVideoFolder()
        {
            if (ShowFolderPickerAsync != null)
            {
                var path = await ShowFolderPickerAsync();
                Debug.WriteLine($"Selected Path: {path}");
                if (!string.IsNullOrEmpty(path))
                {
                    VideoPath = path;
                }
            }
        }

        public void SaveSettings()
        {
            ValidateDelay();
            var settings = new AppSettings
            {
                Rows = Rows,
                Columns = Columns,
                VideoPath = VideoPath,
                IsSwapEnabled = IsSwapEnabled,
                IsSingleVidEnabled = IsSingleVidEnabled,
                IsRandomStartEnabled = IsRandomStartEnabled,
                IsMuted = IsMuted,
                Volume = Volume,
                IsSloMoEnabled = IsSloMoEnabled,
                SelectedGrid1 = SelectedGrid1,
                SelectedGrid2 = SelectedGrid2,
                SelectedDelay = SelectedDelay,
                SwapDelay = SwapDelay,
                BoomerangDelay = BoomerangDelay,
                StackDelay = StackDelay,
                SelectedRandomize = SelectedRandomize,
                IsRandomSwapEnabled = IsRandomSwapEnabled,
                IsStackableEnabled = IsStackableEnabled,
                IsScrollEnabled = IsScrollEnabled,
                IsBoomerangEnabled = IsBoomerangEnabled,
                ScrollSpeed = ScrollSpeed,
                SelectedScrollDirection = SelectedScrollDirection,
                IsAutoHideEnabled = IsAutoHideEnabled,
                IsLongPressZoomEnabled = IsLongPressZoomEnabled,
                IsDebugEnabled = IsDebugEnabled,
                IsPlaying = ShouldAutoPlayOnStart
            };
            _settingsService.SaveSettings(settings);
        }

        [ObservableProperty]
        private double _containerWidth = 1500; // Default fallback

        partial void OnContainerWidthChanged(double oldValue, double newValue)
        {
            RescaleScrollSlots(oldValue, ContainerHeight, newValue, ContainerHeight);
            RescaleStackSlots(oldValue, ContainerHeight, newValue, ContainerHeight);
        }

        [ObservableProperty]
        private double _containerHeight = 800; // Default fallback

        partial void OnContainerHeightChanged(double oldValue, double newValue)
        {
            RescaleScrollSlots(ContainerWidth, oldValue, ContainerWidth, newValue);
            RescaleStackSlots(ContainerWidth, oldValue, ContainerWidth, newValue);
        }

        private Random _rnd = new Random();

        private async Task ExecutePlayback(List<string>? specificVideoList = null)
        {
            if (_suppressAutoRun && IsVideoPlaying) return;

            Debug.WriteLine($"ExecutePlayback called. VideoPath: '{VideoPath}'");

            if (string.IsNullOrWhiteSpace(VideoPath))
            {
                Debug.WriteLine("Error: No video path selected.");
                return;
            }

            var handles = VideoSlots.Select(s => s.WindowHandle).ToList();
            if (handles.Any(h => h == IntPtr.Zero))
            {
                Debug.WriteLine("Warning: Some slots don't have handles yet. Waiting up to 2s...");
                var sw = Stopwatch.StartNew();
                while (sw.ElapsedMilliseconds < 2000 && handles.Any(h => h == IntPtr.Zero))
                {
                    await Task.Delay(100);
                    handles = VideoSlots.Select(s => s.WindowHandle).ToList();
                }

                if (handles.Any(h => h == IntPtr.Zero))
                {
                    Debug.WriteLine("Error: Some handles still zero after waiting; aborting script start.");
                    return;
                }
            }

            // Select videos for the slots (keep specificVideoList if passed)
            List<string> selectedVideos;
            if (specificVideoList != null && specificVideoList.Count > 0)
            {
                if (IsSingleVidEnabled)
                {
                    selectedVideos = Enumerable.Repeat(specificVideoList[0], VideoSlots.Count).ToList();
                }
                else
                {
                    var distinctInitial = specificVideoList.Distinct().ToList();
                    selectedVideos = new List<string>(distinctInitial);
                    if (selectedVideos.Count < VideoSlots.Count)
                    {
                        int idx = 0;
                        while (selectedVideos.Count < VideoSlots.Count && distinctInitial.Count > 0)
                        {
                            selectedVideos.Add(distinctInitial[idx % distinctInitial.Count]);
                            idx++;
                        }
                    }
                    else if (selectedVideos.Count > VideoSlots.Count)
                    {
                        selectedVideos = selectedVideos.Take(VideoSlots.Count).ToList();
                    }
                }
            }
            else
            {
                selectedVideos = await _videoLibraryService.GetRandomVideosAsync(VideoSlots.Count, null, IsSingleVidEnabled);
            }

            if (selectedVideos.Count > 0)
            {
                _currentVideoBatch = selectedVideos.ToList();
                for (int i = 0; i < VideoSlots.Count && i < selectedVideos.Count; i++)
                {
                    VideoSlots[i].CurrentVideoPath = selectedVideos[i];
                }
            }

            bool isMultipleSingleVid = IsSingleVidEnabled && (SelectedRandomize == "Multiple" || SelectedRandomize == "Randomize Multiple" || SelectedRandomize == "Randomize multiple");
            if (isMultipleSingleVid && selectedVideos.Count > 0)
            {
                _currentSingleVidForMultiple = selectedVideos[0];
                _slotsUpdatedInCycle.Clear();
            }

            // Phase 1: Start all new instances concurrently and update immediately
            IsVideoPlaying = true;
            IsControlBarVisible = false;
            IsTitleBarVisible = false;
            UpdateVisibility();

            await _playbackService.PlayAsync(VideoSlots, selectedVideos);

            if (IsBoomerangEnabled)
            {
                StartBoomerang();
            }

            if (SelectedRandomize != "None")
            {
                _ = PreloadNextSlotAsync();
            }
        }

        [ObservableProperty]
        private Avalonia.Controls.SystemDecorations _windowDecorations = Avalonia.Controls.SystemDecorations.Full;

        [ObservableProperty]
        private bool _isTitleBarVisible = true;

        [ObservableProperty]
        private bool _isControlBarVisible = true;

        [ObservableProperty]
        private bool _isAutoHideEnabled = true;

        partial void OnIsAutoHideEnabledChanged(bool value)
        {
            SaveSettings();
        }

        [ObservableProperty]
        private bool _isLongPressZoomEnabled = true;

        partial void OnIsLongPressZoomEnabledChanged(bool value)
        {
            SaveSettings();
            if (!value)
            {
                ForceCancelZoom();
            }
        }

        [ObservableProperty]
        private bool _isVideoPlaying = false;

        public bool ShouldAutoPlayOnStart { get; private set; } = true;

        [RelayCommand]
        public async Task Play()
        {
            if (string.IsNullOrWhiteSpace(VideoPath)) return;

            var existingBatch = GetCurrentActiveVideoBatch();
            StopPlaybackOnly();

            await Task.Delay(150);

            ShouldAutoPlayOnStart = true;
            IsVideoPlaying = true;
            SaveSettings();

            if (IsScrollEnabled)
            {
                IsGridVisible = false;
                StartScroll(existingBatch);
            }
            else
            {
                IsGridVisible = true;
                await ExecutePlayback(existingBatch);
            }

            if (IsSwapEnabled) _swapTimer?.Start();
            if (IsStackableEnabled) UpdateStackTimer();
            if (IsBoomerangEnabled) StartBoomerang();

            if (SelectedRandomize != "None")
            {
                UpdateRandomizeTimer();
            }
        }

        private void StopPlaybackOnly()
        {
            ForceCancelZoom();
            _swapTimer?.Stop();
            _randomizeTimer?.Stop();
            _stackTimer?.Stop();
            _scrollTimer?.Stop();
            _boomerangTimer?.Stop();
            _playbackService.StopAll(VideoSlots, StackSlots);
            _playbackService.Stop(ScrollSlots);
            ClearStackSlots();
            ClearScrollSlots();
            ClearPreloadedSlot();
            IsVideoPlaying = false;
        }

        [RelayCommand]
        public void Stop()
        {
            StopPlaybackOnly();
            ShouldAutoPlayOnStart = false;
            SaveSettings();
        }

        public void CleanupAllProcesses()
        {
            ForceCancelZoom();
            DestroyZoomPopupWindow();
            _swapTimer?.Stop();
            _randomizeTimer?.Stop();
            _stackTimer?.Stop();
            _scrollTimer?.Stop();
            _boomerangTimer?.Stop();
            _playbackService.StopAll(VideoSlots, StackSlots);
            _playbackService.Stop(ScrollSlots);
            StackSlots.Clear();
            ScrollSlots.Clear();
        }

        public ObservableCollection<string> GridSizeOptions { get; } = new();
        public ObservableCollection<double> DelayOptions { get; } = new();
        public ObservableCollection<string> RandomizeOptions { get; } = new()
        {
            "Multiple",
            "None"
        };

        public string ActiveModesSummary
        {
            get
            {
                var active = new List<string>();
                if (IsSwapEnabled) active.Add("Auto-Swap");
                if (IsBoomerangEnabled) active.Add("Boomerang");
                if (IsScrollEnabled) active.Add("Scrolling Wall");
                if (IsStackableEnabled) active.Add("Stackable");
                return active.Count > 0 ? string.Join(" + ", active) : "Grid";
            }
        }

        private void InitializeOptions()
        {
            for (int c = 2; c <= 8; c++) GridSizeOptions.Add($"2x{c}");
            for (int c = 3; c <= 8; c++) GridSizeOptions.Add($"3x{c}");
            for (int c = 4; c <= 8; c++) GridSizeOptions.Add($"4x{c}");

            DelayOptions.Add(0.5);
            for (int d = 1; d <= 4; d++) DelayOptions.Add(d);
            for (int d = 5; d <= 200; d += 5) DelayOptions.Add(d);
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(ActiveModesSummary))]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        [NotifyPropertyChangedFor(nameof(DebugActiveSlotsCount))]
        private bool _isSwapEnabled;

        partial void OnIsSwapEnabledChanged(bool value)
        {
            SaveSettings();

            if (value)
            {
                if (!IsScrollEnabled)
                {
                    UpdateGrid();
                    if (IsVideoPlaying && !string.IsNullOrEmpty(VideoPath))
                    {
                        bool needsPlayback = VideoSlots.Any(s => string.IsNullOrEmpty(s.CurrentVideoPath) || s.CurrentProcess == null || s.CurrentProcess.HasExited);
                        if (needsPlayback)
                        {
                            var batch = GetCurrentActiveVideoBatch();
                            _ = ExecutePlayback(batch.Count > 0 ? batch : null);
                        }
                    }
                }
                if (_swapTimer != null)
                {
                    _swapTimer.Interval = TimeSpan.FromSeconds(Math.Max(0.1, SwapDelay));
                    _swapTimer.Start();
                }
            }
            else
            {
                _swapTimer?.Stop();
                _isShowingGrid1 = true;
                if (!IsScrollEnabled)
                {
                    UpdateGrid();
                }
            }

            UpdateRandomizeTimer();
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsDelayEnabled))]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private bool _isRandomSwapEnabled = false;

        partial void OnIsRandomSwapEnabledChanged(bool value)
        {
            SelectedRandomize = value ? "Multiple" : "None";
            _randomSlotQueue.Clear();
            _currentSingleVidForMultiple = null;
            _slotsUpdatedInCycle.Clear();
            ClearPreloadedSlot();
            SaveSettings();
            UpdateRandomizeTimer();
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(IsDelayEnabled))]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private string _selectedRandomize = "None";

        partial void OnSelectedRandomizeChanged(string value)
        {
            bool swapEnabled = value != "None";
            if (IsRandomSwapEnabled != swapEnabled)
            {
                IsRandomSwapEnabled = swapEnabled;
            }

            _randomSlotQueue.Clear();
            _currentSingleVidForMultiple = null;
            _slotsUpdatedInCycle.Clear();
            ClearPreloadedSlot();

            SaveSettings();
            UpdateRandomizeTimer();
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private bool _isSingleVidEnabled;

        partial void OnIsSingleVidEnabledChanged(bool value)
        {
            SaveSettings();
            UpdateGrid();
            if (IsScrollEnabled)
            {
                StartScroll();
            }
            else if (!string.IsNullOrEmpty(VideoPath) && !_suppressAutoRun)
            {
                _ = ExecutePlayback();
            }
        }

        [ObservableProperty]
        private bool _isRandomStartEnabled = true;

        partial void OnIsRandomStartEnabledChanged(bool value)
        {
            SaveSettings();
            if (_playbackService != null)
            {
                _playbackService.IsRandomStartEnabled = value;
            }
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(DebugActiveSlotsCount))]
        [NotifyPropertyChangedFor(nameof(DebugRecycledBatchCount))]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private bool _isDebugEnabled;

        partial void OnIsDebugEnabledChanged(bool value)
        {
            SaveSettings();
            OnPropertyChanged(nameof(DebugActiveSlotsCount));
            OnPropertyChanged(nameof(DebugRecycledBatchCount));
            SyncDebugMetadataOverlays();
        }

        public void SyncDebugMetadataOverlays()
        {
            foreach (var slot in VideoSlots.Concat(StackSlots).Concat(ScrollSlots))
            {
                bool shouldShow = IsDebugEnabled && !slot.IsZoomed && slot.IsEffectiveVisible && !string.IsNullOrEmpty(slot.FileName);
                slot.UpdateOverlay(shouldShow);
            }
        }

        public int DebugActiveSlotsCount
        {
            get
            {
                int baseCount = IsScrollEnabled
                    ? ScrollSlots.Count(s => s.IsEffectiveVisible)
                    : VideoSlots.Count(s => s.IsVisible);
                int stackCount = IsStackableEnabled
                    ? StackSlots.Count(s => s.IsEffectiveVisible)
                    : 0;
                return baseCount + stackCount;
            }
        }

        public int DebugRecycledBatchCount => _currentVideoBatch.Count;

        public string DebugModeDetails
        {
            get
            {
                var parts = new List<string>();
                parts.Add($"Grid: {Rows}x{Columns}");
                if (IsSwapEnabled) parts.Add($"Auto-Swap: {SelectedGrid1} ↔ {SelectedGrid2} ({SwapDelay}s)");
                if (IsBoomerangEnabled) parts.Add($"Boomerang ({BoomerangDelay}s)");
                if (IsScrollEnabled) parts.Add($"Scroll: {ScrollSpeed:0} ({SelectedScrollDirection})");
                if (IsStackableEnabled) parts.Add($"Stackable ({StackDelay}s)");
                if (IsRandomSwapEnabled) parts.Add($"Random Swap ({SelectedDelay}s)");
                if (IsSingleVidEnabled) parts.Add("SingleVid: On");
                return string.Join(" • ", parts);
            }
        }

        [ObservableProperty]
        private bool _isMuted = true;

        partial void OnIsMutedChanged(bool value)
        {
            SaveSettings();
            if (_playbackService != null)
            {
                var allSlots = VideoSlots.Concat(ScrollSlots).Concat(StackSlots);
                _playbackService.UpdateVolume(allSlots, value, Volume);
            }
        }

        [ObservableProperty]
        private int _volume = 10;

        partial void OnVolumeChanged(int value)
        {
            SaveSettings();
            if (_playbackService != null)
            {
                var allSlots = VideoSlots.Concat(ScrollSlots).Concat(StackSlots);
                _playbackService.UpdateVolume(allSlots, IsMuted, value);
            }
        }

        [ObservableProperty]
        private bool _isSloMoEnabled = false;

        partial void OnIsSloMoEnabledChanged(bool value)
        {
            SaveSettings();
            if (_playbackService != null)
            {
                var allSlots = VideoSlots.Concat(ScrollSlots).Concat(StackSlots);
                _playbackService.UpdateSpeed(allSlots, value);
            }
        }

        [ObservableProperty]
        private bool _isFullScreen = false;

        public bool IsDelayEnabled => IsRandomSwapEnabled;

        private bool _isGridVisible = true;
        public bool IsGridVisible
        {
            get => _isGridVisible;
            set => SetProperty(ref _isGridVisible, value);
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(ActiveModesSummary))]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private bool _isBoomerangEnabled = false;

        partial void OnIsBoomerangEnabledChanged(bool value)
        {
            SaveSettings();
            if (value)
            {
                StartBoomerang();
            }
            else
            {
                StopBoomerang();
            }
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(ActiveModesSummary))]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        [NotifyPropertyChangedFor(nameof(DebugActiveSlotsCount))]
        private bool _isStackableEnabled = false;

        partial void OnIsStackableEnabledChanged(bool value)
        {
            SaveSettings();
            if (value)
            {
                if (!IsScrollEnabled && IsVideoPlaying && !string.IsNullOrEmpty(VideoPath))
                {
                    bool needsPlayback = VideoSlots.Any(s => string.IsNullOrEmpty(s.CurrentVideoPath) || s.CurrentProcess == null || s.CurrentProcess.HasExited);
                    if (needsPlayback)
                    {
                        var batch = GetCurrentActiveVideoBatch();
                        _ = ExecutePlayback(batch.Count > 0 ? batch : null);
                    }
                }
                UpdateStackTimer();
            }
            else
            {
                _stackTimer?.Stop();
                ClearStackSlots();
            }
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(ActiveModesSummary))]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        [NotifyPropertyChangedFor(nameof(DebugActiveSlotsCount))]
        private bool _isScrollEnabled = false;

        partial void OnIsScrollEnabledChanged(bool value)
        {
            SaveSettings();

            var existingBatch = GetCurrentActiveVideoBatch();
            if (existingBatch.Count == 0 && _currentVideoBatch.Count > 0)
            {
                existingBatch = _currentVideoBatch.ToList();
            }

            if (value)
            {
                if (existingBatch.Count > 0)
                {
                    _currentVideoBatch = existingBatch.ToList();
                }

                if (!string.IsNullOrEmpty(VideoPath))
                {
                    _ = StartScrollAndHideGridAsync(existingBatch);
                }
                else
                {
                    IsGridVisible = false;
                }

                UpdateRandomizeTimer();
            }
            else
            {
                // Transitioning from Scrolling Wall back to base Grid (preserving Swap, Boomerang, Stackable states)
                _scrollTimer?.Stop();
                CleanUpOffScreenScrollSlots();

                double effectiveH = ContainerHeight > 100 ? ContainerHeight : 800;
                var dockedSlots = ScrollSlots
                    .Where(s => s.CollageY >= -2.0 && s.CollageY < (effectiveH - 0.5))
                    .OrderBy(s => Math.Round(s.CollageY))
                    .ThenBy(s => s.CollageX)
                    .ToList();

                if (dockedSlots.Count == 0)
                {
                    dockedSlots = ScrollSlots
                        .Where(s => (s.CollageY + s.CollageHeight) > 0 && s.CollageY < effectiveH)
                        .OrderBy(s => s.CollageY)
                        .ThenBy(s => s.CollageX)
                        .ToList();
                }

                if (dockedSlots.Count > 0)
                {
                    existingBatch = dockedSlots
                        .Select(s => s.CurrentVideoPath)
                        .Where(p => !string.IsNullOrEmpty(p))
                        .ToList();
                }
                if (existingBatch.Count == 0 && _currentVideoBatch.Count > 0)
                {
                    existingBatch = _currentVideoBatch.ToList();
                }
                if (existingBatch.Count > 0)
                {
                    _currentVideoBatch = existingBatch.ToList();
                }

                bool canReuseScrollProcesses = !IsSwapEnabled &&
                                               dockedSlots.Count > 0 &&
                                               dockedSlots.Any(s => s.CurrentProcess != null && !s.CurrentProcess.HasExited);

                if (canReuseScrollProcesses)
                {
                    _isShowingGrid1 = true;
                    UpdateGrid();

                    int count = Math.Min(dockedSlots.Count, VideoSlots.Count);
                    for (int i = 0; i < count; i++)
                    {
                        VideoSlots[i].CurrentVideoPath = dockedSlots[i].CurrentVideoPath;
                    }

                    _suppressAutoRun = true;
                    _ = Task.Run(async () =>
                    {
                        try
                        {
                            int retries = 0;
                            while (VideoSlots.Any(s => s.WindowHandle == IntPtr.Zero) && retries < 40)
                            {
                                await Task.Delay(25);
                                retries++;
                            }

                            for (int i = 0; i < count; i++)
                            {
                                var source = dockedSlots[i];
                                var target = VideoSlots[i];

                                if (source.WindowHandle != IntPtr.Zero && target.WindowHandle != IntPtr.Zero)
                                {
                                    IntPtr mpvHwnd = Win32Interop.FindWindowEx(source.WindowHandle, IntPtr.Zero, null, null);
                                    if (mpvHwnd != IntPtr.Zero)
                                    {
                                        Win32Interop.SetParent(mpvHwnd, target.WindowHandle);
                                        Win32Interop.SetWindowPos(mpvHwnd, IntPtr.Zero, 0, 0, 0, 0,
                                            Win32Interop.SWP_NOZORDER | Win32Interop.SWP_NOACTIVATE | Win32Interop.SWP_SHOWWINDOW);
                                    }
                                }

                                var proc = source.CurrentProcess;
                                var video = source.CurrentVideoPath;
                                var ipc = source.IpcPipeName;

                                source.CurrentProcess = null;
                                target.UpdateProcess(proc, video, ipc);
                            }

                            Avalonia.Threading.Dispatcher.UIThread.Post(() =>
                            {
                                _suppressAutoRun = true;
                                try
                                {
                                    IsGridVisible = true;
                                    StopScroll();
                                    UpdateRandomizeTimer();
                                }
                                finally
                                {
                                    _suppressAutoRun = false;
                                }
                            });
                        }
                        catch
                        {
                            _suppressAutoRun = false;
                        }
                    });
                }
                else
                {
                    IsGridVisible = true;
                    StopScroll();
                    if (!IsSwapEnabled) _isShowingGrid1 = true;
                    UpdateGrid();

                    if (existingBatch.Count > 0)
                    {
                        int count = Math.Min(existingBatch.Count, VideoSlots.Count);
                        for (int i = 0; i < count; i++)
                        {
                            VideoSlots[i].CurrentVideoPath = existingBatch[i];
                        }
                    }

                    if (!string.IsNullOrEmpty(VideoPath))
                    {
                        _suppressAutoRun = true;
                        _ = Task.Run(async () =>
                        {
                            try
                            {
                                await ExecutePlayback(existingBatch);
                            }
                            finally
                            {
                                _suppressAutoRun = false;
                            }
                        });
                    }
                }

                UpdateRandomizeTimer();
            }
        }

        private async Task StartScrollAndHideGridAsync(List<string> existingBatch)
        {
            await StartScrollAsync(existingBatch);
            await Task.Delay(600);
            if (!IsScrollEnabled) return;

            if (VideoSlots.Any(s => s.CurrentProcess != null && !s.CurrentProcess.HasExited))
            {
                _playbackService.Stop(VideoSlots);
            }
            IsGridVisible = false;
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private string _selectedGrid1 = "2x2";
        partial void OnSelectedGrid1Changed(string value)
        {
            ValidateDelay();
            SaveSettings();
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private string _selectedGrid2 = "3x3";
        partial void OnSelectedGrid2Changed(string value)
        {
            ValidateDelay();
            SaveSettings();
        }

        public bool IsGridSizeTwo()
        {
            if (IsSwapEnabled)
            {
                int c1 = GetGridCount(SelectedGrid1);
                int c2 = GetGridCount(SelectedGrid2);
                return c1 == 2 || c2 == 2 || (c1 + c2) == 2;
            }
            return (Rows * Columns == 2) || (VideoSlots.Count == 2);
        }

        public void ValidateDelay()
        {
            if (IsGridSizeTwo() && SelectedDelay < 2.0)
            {
                SelectedDelay = 2.0;
            }
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private double _selectedDelay = 10.0;
        partial void OnSelectedDelayChanged(double value)
        {
            if (IsGridSizeTwo() && value < 2.0)
            {
                SelectedDelay = 2.0;
                return;
            }

            if (_randomizeTimer != null) _randomizeTimer.Interval = TimeSpan.FromSeconds(Math.Max(0.1, value));
            SaveSettings();
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private double _swapDelay = 2.0;
        partial void OnSwapDelayChanged(double value)
        {
            if (value < 0.5)
            {
                SwapDelay = 0.5;
                return;
            }
            if (_swapTimer != null) _swapTimer.Interval = TimeSpan.FromSeconds(Math.Max(0.1, value));
            SaveSettings();
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private double _boomerangDelay = 10.0;
        partial void OnBoomerangDelayChanged(double value)
        {
            if (value < 0.5)
            {
                BoomerangDelay = 0.5;
                return;
            }
            SaveSettings();
        }

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(DebugModeDetails))]
        private double _stackDelay = 2.0;
        partial void OnStackDelayChanged(double value)
        {
            if (value < 0.5)
            {
                StackDelay = 0.5;
                return;
            }
            if (_stackTimer != null) _stackTimer.Interval = TimeSpan.FromSeconds(Math.Max(0.1, value));
            SaveSettings();
        }
    }
}
