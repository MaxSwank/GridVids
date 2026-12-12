using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using GridVids.Services;
using GridVids.ViewModels;
using Xunit;
using Xunit.Abstractions;

namespace GridVids.Tests
{
    public class ScrollingWallTests
    {
        private readonly ITestOutputHelper _output;

        public ScrollingWallTests(ITestOutputHelper output)
        {
            _output = output;
        }

        private MainViewModel CreateIsolatedViewModel()
        {
            string tempPath = Path.Combine(Path.GetTempPath(), $"gridvids_test_{Guid.NewGuid()}.json");
            var settingsService = new SettingsService(tempPath);
            return new MainViewModel(settingsService);
        }

        [Fact]
        public void Test_EnablingScrollingWall_ReusesExistingVideoBatch()
        {
            var vm = CreateIsolatedViewModel();

            var initialVideos = new List<string>
            {
                @"C:\Videos\clip1.mp4",
                @"C:\Videos\clip2.mp4",
                @"C:\Videos\clip3.mp4",
                @"C:\Videos\clip4.mp4"
            };

            for (int i = 0; i < initialVideos.Count; i++)
            {
                vm.VideoSlots.Add(new VideoSlotViewModel
                {
                    Index = i,
                    CurrentVideoPath = initialVideos[i],
                    IsVisible = true
                });
            }

            var batchBefore = vm.GetCurrentActiveVideoBatch();
            Assert.Equal(initialVideos, batchBefore);

            // Toggle Scrolling Wall on
            vm.IsScrollEnabled = true;

            Assert.True(vm.IsScrollEnabled);
            Assert.Equal("Scrolling Wall", vm.ActiveModesSummary);
            Assert.Equal(initialVideos, vm.CurrentVideoBatch);
        }

        [Fact]
        public void Test_RandomizeTimer_Runs_DuringScrollingWall_When_RandomSwapEnabled()
        {
            var vm = CreateIsolatedViewModel();

            vm.IsScrollEnabled = true;
            vm.IsRandomSwapEnabled = false;
            Assert.False(vm.IsRandomizeTimerRunning);

            vm.IsRandomSwapEnabled = true;
            Assert.True(vm.IsRandomizeTimerRunning);

            vm.SelectedRandomize = "None";
            Assert.False(vm.IsRandomizeTimerRunning);

            vm.SelectedRandomize = "Multiple";
            Assert.True(vm.IsRandomizeTimerRunning);
        }

        [Fact]
        public async Task Test_ScrollingWall_RandomSwap_ReplacesSingleSlotVideo()
        {
            string tempDir = Path.Combine(Path.GetTempPath(), $"gridvids_test_vids_{Guid.NewGuid()}");
            Directory.CreateDirectory(tempDir);
            var videoFiles = new List<string>();
            try
            {
                for (int i = 0; i < 10; i++)
                {
                    string filePath = Path.Combine(tempDir, $"video_{i:D2}.mp4");
                    File.WriteAllText(filePath, "dummy video content");
                    videoFiles.Add(filePath);
                }

                var vm = CreateIsolatedViewModel();
                vm.VideoPath = tempDir;
                vm.IsScrollEnabled = true;
                vm.Stop();
                vm.IsVideoPlaying = true;
                vm.IsRandomSwapEnabled = true;
                vm.SelectedDelay = 2.0;

                vm.ScrollSlots.Clear();
                var initialSlotVideos = new List<string> { videoFiles[0], videoFiles[1], videoFiles[2], videoFiles[3] };
                for (int i = 0; i < initialSlotVideos.Count; i++)
                {
                    vm.ScrollSlots.Add(new VideoSlotViewModel
                    {
                        Index = i,
                        CurrentVideoPath = initialSlotVideos[i],
                        CollageX = (i % 2) * 400.0,
                        CollageY = (i / 2) * 300.0,
                        CollageWidth = 400.0,
                        CollageHeight = 300.0,
                        IsCollageVisible = true
                    });
                }

                await vm.TriggerRandomSwapForTestingAsync();

                var afterSlotVideos = vm.ScrollSlots.Select(s => s.CurrentVideoPath).ToList();

                int changedCount = 0;
                int changedIndex = -1;
                for (int i = 0; i < initialSlotVideos.Count; i++)
                {
                    if (initialSlotVideos[i] != afterSlotVideos[i])
                    {
                        changedCount++;
                        changedIndex = i;
                    }
                }

                Assert.Equal(1, changedCount);
                Assert.True(changedIndex >= 0);

                string newVideo = afterSlotVideos[changedIndex];
                Assert.Contains(newVideo, videoFiles);
                Assert.DoesNotContain(newVideo, initialSlotVideos);
                Assert.Equal(4, afterSlotVideos.Distinct().Count());
            }
            finally
            {
                if (Directory.Exists(tempDir))
                {
                    try { Directory.Delete(tempDir, true); } catch { }
                }
            }
        }

        [Fact]
        public void Test_RowAndColumnChanges_DoNotEraseExistingBatch_WhenScrollEnabled()
        {
            var vm = CreateIsolatedViewModel();

            var initialVideos = new List<string>
            {
                @"C:\Videos\videoA.mp4",
                @"C:\Videos\videoB.mp4",
                @"C:\Videos\videoC.mp4"
            };

            foreach (var vid in initialVideos)
            {
                vm.VideoSlots.Add(new VideoSlotViewModel
                {
                    CurrentVideoPath = vid,
                    IsVisible = true
                });
            }

            vm.GetCurrentActiveVideoBatch();
            Assert.Equal(initialVideos, vm.CurrentVideoBatch);

            vm.IsScrollEnabled = true;
            Assert.Equal(initialVideos, vm.CurrentVideoBatch);

            vm.Rows = 3;
            Assert.Equal(initialVideos, vm.CurrentVideoBatch);

            vm.Columns = 5;
            Assert.Equal(initialVideos, vm.CurrentVideoBatch);
        }

        [Fact]
        public void Test_BatchPreserved_AcrossCombinedToggles()
        {
            var vm = CreateIsolatedViewModel();

            var initialVideos = new List<string>
            {
                @"C:\Videos\clip1.mp4",
                @"C:\Videos\clip2.mp4",
                @"C:\Videos\clip3.mp4"
            };

            for (int i = 0; i < initialVideos.Count; i++)
            {
                vm.VideoSlots.Add(new VideoSlotViewModel
                {
                    Index = i,
                    CurrentVideoPath = initialVideos[i],
                    IsVisible = true
                });
            }

            var batch = vm.GetCurrentActiveVideoBatch();
            Assert.Equal(initialVideos.Count, batch.Count);
            Assert.Equal(initialVideos, vm.CurrentVideoBatch);

            vm.IsSwapEnabled = true;
            Assert.Equal(initialVideos, vm.CurrentVideoBatch);

            vm.IsStackableEnabled = true;
            Assert.Equal(initialVideos, vm.CurrentVideoBatch);

            vm.IsBoomerangEnabled = true;
            Assert.Equal(initialVideos, vm.CurrentVideoBatch);

            vm.IsScrollEnabled = true;
            Assert.Equal(initialVideos, vm.CurrentVideoBatch);
        }

        [Fact]
        public void Test_RandomSwap_Checkbox_Toggles_Timer_And_Settings()
        {
            var vm = CreateIsolatedViewModel();

            Assert.False(vm.IsRandomSwapEnabled);
            Assert.Equal("None", vm.SelectedRandomize);
            Assert.False(vm.IsRandomizeTimerRunning);

            vm.IsRandomSwapEnabled = true;
            Assert.True(vm.IsRandomSwapEnabled);
            Assert.Equal("Multiple", vm.SelectedRandomize);
            Assert.True(vm.IsRandomizeTimerRunning);

            vm.IsRandomSwapEnabled = false;
            Assert.False(vm.IsRandomSwapEnabled);
            Assert.Equal("None", vm.SelectedRandomize);
            Assert.False(vm.IsRandomizeTimerRunning);
        }

        [Fact]
        public void Test_SingleVid_Only_Active_When_Checked()
        {
            var vm = CreateIsolatedViewModel();

            Assert.False(vm.IsSingleVidEnabled);

            var videos = new List<string> { @"C:\Videos\a.mp4", @"C:\Videos\b.mp4", @"C:\Videos\c.mp4", @"C:\Videos\d.mp4" };
            for (int i = 0; i < videos.Count; i++)
            {
                vm.VideoSlots.Add(new VideoSlotViewModel { Index = i, CurrentVideoPath = videos[i], IsVisible = true });
            }

            var batch = vm.GetCurrentActiveVideoBatch();
            Assert.Equal(4, batch.Count);
            Assert.Equal(4, batch.Distinct().Count());

            vm.IsSingleVidEnabled = true;
            Assert.True(vm.IsSingleVidEnabled);

            vm.IsSingleVidEnabled = false;
            Assert.False(vm.IsSingleVidEnabled);
        }

        [Fact]
        public void Test_ScrollingWall_ActiveBatch_PrioritizesDockedRows()
        {
            var vm = CreateIsolatedViewModel();
            vm.IsScrollEnabled = true;
            vm.ContainerHeight = 800;
            vm.Rows = 2;
            vm.Columns = 2;

            vm.ScrollSlots.Add(new VideoSlotViewModel { CurrentVideoPath = @"C:\Videos\row0_col0.mp4", CollageX = 0, CollageY = 0, CollageWidth = 400, CollageHeight = 400 });
            vm.ScrollSlots.Add(new VideoSlotViewModel { CurrentVideoPath = @"C:\Videos\row0_col1.mp4", CollageX = 400, CollageY = 0, CollageWidth = 400, CollageHeight = 400 });
            vm.ScrollSlots.Add(new VideoSlotViewModel { CurrentVideoPath = @"C:\Videos\row1_col0.mp4", CollageX = 0, CollageY = 400, CollageWidth = 400, CollageHeight = 400 });
            vm.ScrollSlots.Add(new VideoSlotViewModel { CurrentVideoPath = @"C:\Videos\row1_col1.mp4", CollageX = 400, CollageY = 400, CollageWidth = 400, CollageHeight = 400 });
            vm.ScrollSlots.Add(new VideoSlotViewModel { CurrentVideoPath = @"C:\Videos\rowOff_top.mp4", CollageX = 0, CollageY = -400, CollageWidth = 400, CollageHeight = 400 });
            vm.ScrollSlots.Add(new VideoSlotViewModel { CurrentVideoPath = @"C:\Videos\rowOff_bottom.mp4", CollageX = 0, CollageY = 800, CollageWidth = 400, CollageHeight = 400 });

            var batch = vm.GetCurrentActiveVideoBatch();

            Assert.Equal(4, batch.Count);
            Assert.Equal(@"C:\Videos\row0_col0.mp4", batch[0]);
            Assert.Equal(@"C:\Videos\row0_col1.mp4", batch[1]);
            Assert.Equal(@"C:\Videos\row1_col0.mp4", batch[2]);
            Assert.Equal(@"C:\Videos\row1_col1.mp4", batch[3]);
        }

        [Fact]
        public void Test_ScrollingWall_WorksWhenNotMaximized_AndRescalesOnResize()
        {
            var vm = CreateIsolatedViewModel();
            vm.IsFullScreen = false;
            vm.ContainerWidth = 1000;
            vm.ContainerHeight = 600;
            vm.Rows = 2;
            vm.Columns = 2;

            vm.IsScrollEnabled = true;
            vm.IsStackableEnabled = true;

            Assert.True(vm.IsScrollEnabled);
            Assert.True(vm.IsStackableEnabled);
            Assert.Equal("Scrolling Wall + Stackable", vm.ActiveModesSummary);

            vm.ScrollSlots.Clear();
            vm.ScrollSlots.Add(new VideoSlotViewModel
            {
                CollageX = 0,
                CollageY = 0,
                CollageWidth = 500,
                CollageHeight = 300
            });
            vm.ScrollSlots.Add(new VideoSlotViewModel
            {
                CollageX = 500,
                CollageY = 300,
                CollageWidth = 500,
                CollageHeight = 300
            });

            vm.StackSlots.Clear();
            vm.StackSlots.Add(new VideoSlotViewModel
            {
                CollageX = 0,
                CollageY = 0,
                CollageWidth = 250,
                CollageHeight = 150
            });

            // Resize windowed container
            vm.ContainerWidth = 1200;
            vm.ContainerHeight = 900;

            Assert.Equal(0, vm.ScrollSlots[0].CollageX, 3);
            Assert.Equal(0, vm.ScrollSlots[0].CollageY, 3);
            Assert.Equal(600, vm.ScrollSlots[0].CollageWidth, 3);
            Assert.Equal(450, vm.ScrollSlots[0].CollageHeight, 3);

            Assert.Equal(600, vm.ScrollSlots[1].CollageX, 3);
            Assert.Equal(450, vm.ScrollSlots[1].CollageY, 3);
            Assert.Equal(600, vm.ScrollSlots[1].CollageWidth, 3);
            Assert.Equal(450, vm.ScrollSlots[1].CollageHeight, 3);

            // StackSlots also rescale smoothly
            Assert.Equal(300, vm.StackSlots[0].CollageWidth, 3);
            Assert.Equal(225, vm.StackSlots[0].CollageHeight, 3);
        }

        [Fact]
        public void Test_ScrollingWall_WithStackable_ScrollsStackedSlotsInLockstep_AndCleansUpOffScreen()
        {
            var vm = CreateIsolatedViewModel();
            vm.ContainerWidth = 1000;
            vm.ContainerHeight = 600;
            vm.IsScrollEnabled = true;
            vm.IsStackableEnabled = true;

            vm.ScrollSlots.Clear();
            vm.StackSlots.Clear();

            var bgSlot = new VideoSlotViewModel
            {
                CollageX = 0,
                CollageY = 100,
                CollageWidth = 500,
                CollageHeight = 300,
                IsCollageVisible = true
            };
            var stackSlotTopLeft = new VideoSlotViewModel
            {
                CollageX = 0,
                CollageY = 100,
                CollageWidth = 250,
                CollageHeight = 150,
                IsCollageVisible = true
            };
            var stackSlotOffScreenSoon = new VideoSlotViewModel
            {
                CollageX = 0,
                CollageY = -140,
                CollageWidth = 250,
                CollageHeight = 150,
                IsCollageVisible = true
            };

            vm.ScrollSlots.Add(bgSlot);
            vm.StackSlots.Add(stackSlotTopLeft);
            vm.StackSlots.Add(stackSlotOffScreenSoon);

            // Scroll Up by 20px (dy = -20)
            vm.AdvanceScrollPositions(dy: -20, effectiveH: 600, isDown: false);

            // Background and stacked slot both moved up by 20px in lockstep
            Assert.Equal(80, bgSlot.CollageY, 3);
            Assert.Equal(80, stackSlotTopLeft.CollageY, 3);

            // The stacked slot that scrolled completely past top (-140 - 20 + 150 = -10 <= 0) was cleaned up
            Assert.Single(vm.StackSlots);
            Assert.Same(stackSlotTopLeft, vm.StackSlots[0]);
        }

        [Fact]
        public void Test_PreRenderingScrollSwapSlots_StayParkedWhileOldSlotsKeepScrolling()
        {
            var vm = CreateIsolatedViewModel();
            vm.ContainerWidth = 1000;
            vm.ContainerHeight = 600;
            vm.IsScrollEnabled = true;

            vm.ScrollSlots.Clear();

            var oldVisibleSlot = new VideoSlotViewModel
            {
                CollageX = 0,
                CollageY = 100,
                CollageWidth = 500,
                CollageHeight = 300,
                IsCollageVisible = true
            };
            var preRenderSlot = new VideoSlotViewModel
            {
                CollageX = 0,
                CollageY = 0,
                CollageWidth = 333,
                CollageHeight = 200,
                IsCollageVisible = false // parked off-screen at EffectiveX/Y = -10000 while mpv buffers
            };

            vm.ScrollSlots.Add(oldVisibleSlot);
            vm.ScrollSlots.Add(preRenderSlot);

            Assert.Equal(-10000, preRenderSlot.EffectiveX);
            Assert.Equal(-10000, preRenderSlot.EffectiveY);

            // Advance scroll while swap is pre-rendering
            vm.AdvanceScrollPositions(dy: -30, effectiveH: 600, isDown: false);

            // Old visible slot keeps scrolling smoothly
            Assert.Equal(70, oldVisibleSlot.CollageY, 3);
            // Pre-rendering slot stays parked at its target grid position ready for cutover
            Assert.Equal(0, preRenderSlot.CollageY, 3);
            Assert.Contains(preRenderSlot, vm.ScrollSlots);

            // Upon cutover, revealing preRenderSlot moves it onto screen at exact (0, 0)
            preRenderSlot.IsCollageVisible = true;
            Assert.Equal(0, preRenderSlot.EffectiveX);
            Assert.Equal(0, preRenderSlot.EffectiveY);
        }

        [Fact]
        public void Test_LongPressZoom_CapsAtVideoResolution_AndExpandsTowardScreenCenter()
        {
            // 1. Video 2688x1509 on a large 3840x2160 container (90% max = 3456x1944, 5% pad = 192x108):
            //    Zoom width must NOT exceed 2688 and height must NOT exceed 1509 (not full screen).
            //    Top-left tile (0, 0, 640, 360) zooms DOWN & RIGHT toward center with 5% screen padding.
            var topLeft = MainViewModel.CalculateZoomRect(
                srcX: 0, srcY: 0, srcW: 640, srcH: 360,
                containerW: 3840, containerH: 2160,
                videoWidth: 2688, videoHeight: 1509,
                renderScaling: 1.0);

            Assert.Equal(2688, topLeft.W);
            Assert.Equal(1509, topLeft.H);
            Assert.Equal(192, topLeft.X);
            Assert.Equal(108, topLeft.Y);

            // 2. Bottom-right tile (3200, 1800, 640, 360) zooms UP & LEFT toward center with 5% padding.
            var bottomRight = MainViewModel.CalculateZoomRect(
                srcX: 3200, srcY: 1800, srcW: 640, srcH: 360,
                containerW: 3840, containerH: 2160,
                videoWidth: 2688, videoHeight: 1509,
                renderScaling: 1.0);

            Assert.Equal(2688, bottomRight.W);
            Assert.Equal(1509, bottomRight.H);
            Assert.Equal(3840 - 192 - 2688, bottomRight.X);
            Assert.Equal(2160 - 108 - 1509, bottomRight.Y);

            // 3. Video 2688x1509 on a 5120x1440 screen:
            //    Height is capped at 90% of 1440 = 1296 (10% smaller than screen height) with 72px top/bottom padding.
            var ultrawide = MainViewModel.CalculateZoomRect(
                srcX: 300, srcY: 0, srcW: 640, srcH: 360,
                containerW: 5120, containerH: 1440,
                videoWidth: 2688, videoHeight: 1509,
                renderScaling: 1.0);

            Assert.True(ultrawide.W <= 2688);
            Assert.Equal(1296, ultrawide.H);
            Assert.Equal(300, ultrawide.X);
            Assert.Equal(72, ultrawide.Y);
        }

        [Fact]
        public void Test_LongPressZoom_ScrollSlotMarkedZoomed_IsNotCleanedUpOffScreen()
        {
            var vm = CreateIsolatedViewModel();
            vm.ContainerWidth = 1000;
            vm.ContainerHeight = 600;
            vm.IsScrollEnabled = true;

            var zoomedSlot = new VideoSlotViewModel
            {
                CollageX = 0,
                CollageY = -580,
                CollageWidth = 500,
                CollageHeight = 300,
                IsCollageVisible = true,
                IsZoomed = true
            };
            vm.ScrollSlots.Add(zoomedSlot);

            // Scroll up past top edge: zoomed slot must remain in ScrollSlots until released
            vm.AdvanceScrollPositions(dy: -40, effectiveH: 600, isDown: false);
            Assert.Single(vm.ScrollSlots);
            Assert.Same(zoomedSlot, vm.ScrollSlots[0]);
        }

        [Fact]
        public void Test_MetadataOverlay_ShownIfAndOnlyIfDebugModeIsChecked()
        {
            var vm = CreateIsolatedViewModel();
            var slot = new VideoSlotViewModel
            {
                FileName = "sample.mp4",
                IsVisible = true
            };
            vm.VideoSlots.Add(slot);

            // Debug off -> overlay hidden
            vm.IsDebugEnabled = false;
            vm.SyncDebugMetadataOverlays();
            Assert.False(slot.ShowMetadataOverlay);

            // Debug on -> overlay shown
            vm.IsDebugEnabled = true;
            Assert.True(slot.ShowMetadataOverlay);

            // Debug off again -> overlay hidden immediately
            vm.IsDebugEnabled = false;
            Assert.False(slot.ShowMetadataOverlay);
        }
    }
}
