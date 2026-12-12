namespace GridVids.Models
{
    public class AppSettings
    {
        public int Rows { get; set; } = 2;
        public int Columns { get; set; } = 2;
        public string VideoPath { get; set; } = string.Empty;
        public bool IsSwapEnabled { get; set; } = false;
        public bool IsSingleVidEnabled { get; set; } = false;
        public bool IsRandomStartEnabled { get; set; } = true;
        public string SelectedGrid1 { get; set; } = "2x2";
        public string SelectedGrid2 { get; set; } = "3x3";
        public double SelectedDelay { get; set; } = 10.0;
        public double SwapDelay { get; set; } = 2.0;
        public double BoomerangDelay { get; set; } = 10.0;
        public double StackDelay { get; set; } = 2.0;
        public string SelectedRandomize { get; set; } = "None";
        public bool IsRandomSwapEnabled { get; set; } = false;
        public bool IsMuted { get; set; } = true;
        public int Volume { get; set; } = 10;
        public bool IsSloMoEnabled { get; set; } = false;
        public bool IsStackableEnabled { get; set; } = false;
        public bool IsScrollEnabled { get; set; } = false;
        public bool IsBoomerangEnabled { get; set; } = false;
        public double ScrollSpeed { get; set; } = 80.0;
        public string SelectedScrollDirection { get; set; } = "Up";
        public bool IsAutoHideEnabled { get; set; } = true;
        public bool IsLongPressZoomEnabled { get; set; } = true;
        public bool IsDebugEnabled { get; set; } = false;
        public bool IsPlaying { get; set; } = true;
    }
}
