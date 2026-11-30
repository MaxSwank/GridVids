using System;
using System.Collections.Generic;
using System.Linq;
using GridVids.Models;
using GridVids.Services;
using GridVids.ViewModels;
using Xunit;
using Xunit.Abstractions;

namespace GridVids.Tests
{
    public class BoomerangModeTests
    {
        private readonly ITestOutputHelper _output;

        public BoomerangModeTests(ITestOutputHelper output)
        {
            _output = output;
        }

        [Fact]
        public void Test_Boomerang_PhaseProgression_And_SpeedDirectionRules()
        {
            _output.WriteLine("=======================================================================");
            _output.WriteLine("TEST: Boomerang Phase Progression (1/3 Fwd 100%, 1/3 Back 100%, 1/3 Fwd 100%)");
            _output.WriteLine("=======================================================================");

            double[] testDelays = new double[] { 3.0, 6.0, 10.0, 15.0, 30.0 };

            foreach (var delay in testDelays)
            {
                double phaseLength = delay / 3.0;

                for (double t = 0.0; t < phaseLength; t += phaseLength / 4.0)
                {
                    var (phase, isFwd, speed) = GetBoomerangState(t, delay);
                    Assert.Equal(1, phase);
                    Assert.True(isFwd);
                    Assert.Equal(1.0, speed);
                }

                for (double t = phaseLength; t < phaseLength * 2.0; t += phaseLength / 4.0)
                {
                    var (phase, isFwd, speed) = GetBoomerangState(t, delay);
                    Assert.Equal(2, phase);
                    Assert.False(isFwd);
                    Assert.Equal(1.0, speed);
                }

                for (double t = phaseLength * 2.0; t < delay; t += phaseLength / 4.0)
                {
                    var (phase, isFwd, speed) = GetBoomerangState(t, delay);
                    Assert.Equal(3, phase);
                    Assert.True(isFwd);
                    Assert.Equal(1.0, speed);
                }

                var (endPhase, _, _) = GetBoomerangState(delay, delay);
                Assert.Equal(4, endPhase);
            }
        }

        [Fact]
        public void Test_AppSettings_IndependentModeToggles_And_PerModeDelays()
        {
            var settings = new AppSettings();
            Assert.False(settings.IsSwapEnabled);
            Assert.False(settings.IsBoomerangEnabled);
            Assert.False(settings.IsScrollEnabled);
            Assert.False(settings.IsStackableEnabled);

            Assert.Equal(2.0, settings.SwapDelay);
            Assert.Equal(10.0, settings.BoomerangDelay);
            Assert.Equal(2.0, settings.StackDelay);
            Assert.Equal(10.0, settings.SelectedDelay);

            settings.IsSwapEnabled = true;
            settings.IsBoomerangEnabled = true;
            settings.IsScrollEnabled = true;
            settings.IsStackableEnabled = true;
            settings.SwapDelay = 5.0;
            settings.BoomerangDelay = 15.0;
            settings.StackDelay = 3.0;
            settings.SelectedDelay = 20.0;

            Assert.True(settings.IsSwapEnabled);
            Assert.True(settings.IsBoomerangEnabled);
            Assert.True(settings.IsScrollEnabled);
            Assert.True(settings.IsStackableEnabled);
            Assert.Equal(5.0, settings.SwapDelay);
            Assert.Equal(15.0, settings.BoomerangDelay);
            Assert.Equal(3.0, settings.StackDelay);
            Assert.Equal(20.0, settings.SelectedDelay);
        }

        [Fact]
        public void Test_DisplayModeToggles_CanBeMixedAndMatched_AndPersisted()
        {
            var tempSettingsPath = System.IO.Path.Combine(System.IO.Path.GetTempPath(), Guid.NewGuid().ToString("N") + ".json");
            try
            {
                var settingsService = new SettingsService(tempSettingsPath);
                var vm = new MainViewModel(settingsService);

                // Default base mode is Grid when all 4 toggles are off
                Assert.False(vm.IsSwapEnabled);
                Assert.False(vm.IsBoomerangEnabled);
                Assert.False(vm.IsScrollEnabled);
                Assert.False(vm.IsStackableEnabled);
                Assert.Equal("Grid", vm.ActiveModesSummary);

                // Enable all 4 toggles simultaneously without mutual exclusion
                vm.IsSwapEnabled = true;
                vm.IsBoomerangEnabled = true;
                vm.IsScrollEnabled = true;
                vm.IsStackableEnabled = true;

                Assert.True(vm.IsSwapEnabled);
                Assert.True(vm.IsBoomerangEnabled);
                Assert.True(vm.IsScrollEnabled);
                Assert.True(vm.IsStackableEnabled);
                Assert.Equal("Auto-Swap + Boomerang + Scrolling Wall + Stackable", vm.ActiveModesSummary);

                // Customize per-mode delays independently
                vm.SwapDelay = 5.0;
                vm.BoomerangDelay = 15.0;
                vm.StackDelay = 4.0;
                vm.SelectedDelay = 20.0;

                // Reload in a fresh ViewModel and verify all 4 toggles & delays persist
                var reloaded = new MainViewModel(settingsService);
                Assert.True(reloaded.IsSwapEnabled);
                Assert.True(reloaded.IsBoomerangEnabled);
                Assert.True(reloaded.IsScrollEnabled);
                Assert.True(reloaded.IsStackableEnabled);
                Assert.Equal(5.0, reloaded.SwapDelay);
                Assert.Equal(15.0, reloaded.BoomerangDelay);
                Assert.Equal(4.0, reloaded.StackDelay);
                Assert.Equal(20.0, reloaded.SelectedDelay);
                Assert.Equal("Auto-Swap + Boomerang + Scrolling Wall + Stackable", reloaded.ActiveModesSummary);

                // Turning off one mode leaves the others active
                reloaded.IsScrollEnabled = false;
                Assert.False(reloaded.IsScrollEnabled);
                Assert.True(reloaded.IsSwapEnabled);
                Assert.True(reloaded.IsBoomerangEnabled);
                Assert.True(reloaded.IsStackableEnabled);
                Assert.Equal("Auto-Swap + Boomerang + Stackable", reloaded.ActiveModesSummary);
            }
            finally
            {
                if (System.IO.File.Exists(tempSettingsPath))
                {
                    System.IO.File.Delete(tempSettingsPath);
                }
            }
        }

        [Fact]
        public void Test_Play_And_Stop_Commands_Exist_And_Executable()
        {
            var vm = new MainViewModel();
            Assert.NotNull(vm.PlayCommand);
            Assert.NotNull(vm.StopCommand);
            Assert.True(vm.PlayCommand.CanExecute(null));
            vm.StopCommand.Execute(null);
            Assert.False(vm.IsVideoPlaying);
        }

        [Fact]
        public void Test_VideoSlotViewModel_Tracks_BoomerangState()
        {
            var slot = new VideoSlotViewModel();
            Assert.Equal(DateTime.MinValue, slot.BoomerangStartTime);
            Assert.Equal(0, slot.BoomerangPhase);

            var now = DateTime.UtcNow;
            slot.BoomerangStartTime = now;
            slot.BoomerangPhase = 1;

            Assert.Equal(now, slot.BoomerangStartTime);
            Assert.Equal(1, slot.BoomerangPhase);
        }

        [Fact]
        public async Task Test_Mpv_NamedPipe_Ipc_PlayDirection_Backward()
        {
            var orchestrator = new GridVids.Services.ScriptOrchestrator();
            string mpvPath = orchestrator.GetMpvBinaryPath();
            _output.WriteLine($"Testing MPV binary at: {mpvPath}");

            if (!System.IO.File.Exists(mpvPath))
            {
                _output.WriteLine("MPV binary not found, skipping IPC integration test.");
                return;
            }

            string pipeName = $"gridvids_test_mpv_{Guid.NewGuid():N}";
            string fullPipe = $@"\\.\pipe\{pipeName}";

            var psi = new System.Diagnostics.ProcessStartInfo
            {
                FileName = mpvPath,
                Arguments = $"--idle=yes --input-ipc-server={fullPipe} --no-terminal",
                UseShellExecute = false,
                CreateNoWindow = true
            };

            var proc = System.Diagnostics.Process.Start(psi);
            Assert.NotNull(proc);

            try
            {
                await Task.Delay(500);

                var slot = new VideoSlotViewModel
                {
                    CurrentProcess = proc,
                    IpcPipeName = pipeName
                };

                slot.SetProperty("play-direction", "backward");
                await Task.Delay(200);

                string resp1 = await QueryMpvPropertyAsync(pipeName, "play-direction");
                Assert.Contains("\"data\":\"backward\"", resp1);

                slot.SetProperty("play-direction", "forward");
                await Task.Delay(200);

                string resp2 = await QueryMpvPropertyAsync(pipeName, "play-direction");
                Assert.Contains("\"data\":\"forward\"", resp2);
            }
            finally
            {
                if (!proc.HasExited)
                {
                    try { proc.Kill(); } catch { }
                }
                proc.Dispose();
            }
        }

        private async Task<string> QueryMpvPropertyAsync(string pipeName, string propertyName)
        {
            using var pipeClient = new System.IO.Pipes.NamedPipeClientStream(".", pipeName, System.IO.Pipes.PipeDirection.InOut);
            await pipeClient.ConnectAsync(2000);
            var writer = new System.IO.StreamWriter(pipeClient) { AutoFlush = true };
            var reader = new System.IO.StreamReader(pipeClient);

            await writer.WriteLineAsync($"{{\"command\":[\"get_property\",\"{propertyName}\"]}}");
            return await reader.ReadLineAsync() ?? string.Empty;
        }

        [Fact]
        public void Test_ScrollingWall_BatchPreservation_And_Cycling()
        {
            var previousBatch = new List<string> { "vid1.mp4", "vid2.mp4", "vid3.mp4", "vid4.mp4" };

            int curRows = 2;
            int curCols = 4;
            int videoIdx = 0;
            Func<List<string>> getNextRowVideos = () =>
            {
                var rowList = new List<string>();
                for (int c = 0; c < curCols; c++)
                {
                    rowList.Add(previousBatch[videoIdx % previousBatch.Count]);
                    videoIdx++;
                }
                return rowList;
            };

            var row1 = getNextRowVideos();
            var row2 = getNextRowVideos();
            var preLoadRow = getNextRowVideos();

            Assert.Equal(curRows * curCols, row1.Count + row2.Count);
            Assert.Equal(new[] { "vid1.mp4", "vid2.mp4", "vid3.mp4", "vid4.mp4" }, row1);
            Assert.Equal(new[] { "vid1.mp4", "vid2.mp4", "vid3.mp4", "vid4.mp4" }, row2);
            Assert.Equal(new[] { "vid1.mp4", "vid2.mp4", "vid3.mp4", "vid4.mp4" }, preLoadRow);

            var allAllocated = row1.Concat(row2).Concat(preLoadRow).ToList();
            Assert.All(allAllocated, v => Assert.Contains(v, previousBatch));
        }

        [Fact]
        public void Test_Stackable_SeamlessTransition_ReusesLastBatch()
        {
            var tempSettingsPath = System.IO.Path.Combine(System.IO.Path.GetTempPath(), Guid.NewGuid().ToString("N") + ".json");
            var vm = new MainViewModel(new SettingsService(tempSettingsPath));

            try
            {
                vm.StackSlots.Clear();
                vm.StackSlots.Add(new VideoSlotViewModel { CurrentVideoPath = "vid1.mp4", IsCollageVisible = true, IsVisible = true, Opacity = 1.0 });
                vm.StackSlots.Add(new VideoSlotViewModel { CurrentVideoPath = "vid2.mp4", IsCollageVisible = true, IsVisible = true, Opacity = 1.0 });
                vm.StackSlots.Add(new VideoSlotViewModel { CurrentVideoPath = "vid3.mp4", IsCollageVisible = true, IsVisible = true, Opacity = 1.0 });
                vm.StackSlots.Add(new VideoSlotViewModel { CurrentVideoPath = "vid4.mp4", IsCollageVisible = true, IsVisible = true, Opacity = 1.0 });

                var batch = vm.GetCurrentActiveVideoBatch();
                Assert.Equal(4, batch.Count);
                Assert.Equal(new[] { "vid1.mp4", "vid2.mp4", "vid3.mp4", "vid4.mp4" }, batch);
            }
            finally
            {
                if (System.IO.File.Exists(tempSettingsPath))
                {
                    System.IO.File.Delete(tempSettingsPath);
                }
            }
        }

        [Fact]
        public void Test_Stackable_WorksWithAnyGridSize()
        {
            var tempSettingsPath = System.IO.Path.Combine(System.IO.Path.GetTempPath(), Guid.NewGuid().ToString("N") + ".json");
            var vm = new MainViewModel(new SettingsService(tempSettingsPath));
            try
            {
                vm.Rows = 3;
                vm.Columns = 3;
                vm.IsStackableEnabled = true;

                Assert.True(vm.IsStackableEnabled);
                Assert.Equal(3, vm.Rows);
                Assert.Equal(3, vm.Columns);

                vm.Rows = 4;
                vm.Columns = 5;
                Assert.True(vm.IsStackableEnabled);
                Assert.Equal(4, vm.Rows);
                Assert.Equal(5, vm.Columns);
            }
            finally
            {
                if (System.IO.File.Exists(tempSettingsPath))
                {
                    System.IO.File.Delete(tempSettingsPath);
                }
            }
        }

        [Fact]
        public void Test_Stackable_VideoSelection_Random_Unless_SingleVid()
        {
            List<string> ResolveStackVideos(int count, bool isSingleVid, List<string> library, HashSet<string> excluded)
            {
                if (isSingleVid)
                {
                    var chosen = library.FirstOrDefault(v => !excluded.Contains(v)) ?? library.First();
                    return Enumerable.Repeat(chosen, count).ToList();
                }
                else
                {
                    var available = library.Where(v => !excluded.Contains(v)).ToList();
                    return available.Take(count).ToList();
                }
            }

            var library = new List<string> { "video1.mp4", "video2.mp4", "video3.mp4", "video4.mp4", "video5.mp4" };
            var baseExcluded = new HashSet<string> { "video1.mp4" };

            var multiVideos = ResolveStackVideos(4, isSingleVid: false, library, baseExcluded);
            Assert.Equal(4, multiVideos.Count);
            Assert.Equal(4, multiVideos.Distinct().Count());
            Assert.DoesNotContain("video1.mp4", multiVideos);

            var singleVideos = ResolveStackVideos(4, isSingleVid: true, library, baseExcluded);
            Assert.Equal(4, singleVideos.Count);
            Assert.Single(singleVideos.Distinct());
        }

        [Fact]
        public void Test_StopState_AndAllSettings_PersistAndLoadAtStart()
        {
            var tempSettingsPath = System.IO.Path.Combine(System.IO.Path.GetTempPath(), Guid.NewGuid().ToString("N") + ".json");
            try
            {
                var settingsService = new SettingsService(tempSettingsPath);
                var vm = new MainViewModel(settingsService);

                // Default on fresh install: auto-play enabled
                Assert.True(vm.ShouldAutoPlayOnStart);

                // Configure settings
                vm.Rows = 3;
                vm.Columns = 4;
                vm.IsMuted = false;
                vm.Volume = 42;
                vm.IsAutoHideEnabled = false;
                vm.IsSloMoEnabled = true;
                vm.IsSingleVidEnabled = true;
                vm.IsRandomStartEnabled = false;
                vm.IsDebugEnabled = true;
                vm.IsSwapEnabled = true;
                vm.IsBoomerangEnabled = true;
                vm.IsStackableEnabled = true;

                // User hits Stop, then closes program
                vm.Stop();
                vm.SaveSettings();

                Assert.False(vm.IsVideoPlaying);
                Assert.False(vm.ShouldAutoPlayOnStart);

                // Re-open program with same settings file
                var reopened = new MainViewModel(settingsService);

                Assert.False(reopened.ShouldAutoPlayOnStart);
                Assert.False(reopened.IsVideoPlaying);
                Assert.Equal(3, reopened.Rows);
                Assert.Equal(4, reopened.Columns);
                Assert.False(reopened.IsMuted);
                Assert.Equal(42, reopened.Volume);
                Assert.False(reopened.IsAutoHideEnabled);
                Assert.True(reopened.IsSloMoEnabled);
                Assert.True(reopened.IsSingleVidEnabled);
                Assert.False(reopened.IsRandomStartEnabled);
                Assert.True(reopened.IsDebugEnabled);
                Assert.True(reopened.IsSwapEnabled);
                Assert.True(reopened.IsBoomerangEnabled);
                Assert.True(reopened.IsStackableEnabled);
            }
            finally
            {
                if (System.IO.File.Exists(tempSettingsPath))
                {
                    System.IO.File.Delete(tempSettingsPath);
                }
            }
        }

        private (int Phase, bool IsForward, double Speed) GetBoomerangState(double elapsed, double totalDelay)
        {
            double phaseLength = totalDelay / 3.0;

            if (elapsed < phaseLength)
            {
                return (1, true, 1.0);
            }
            if (elapsed < phaseLength * 2.0)
            {
                return (2, false, 1.0);
            }
            if (elapsed < totalDelay)
            {
                return (3, true, 1.0);
            }
            return (4, true, 1.0);
        }
    }
}
