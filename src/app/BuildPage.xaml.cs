using System;
using System.Text;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;

namespace ReimaginedOS.IsoBuilder
{
    public partial class BuildPage : Page
    {
        private readonly StringBuilder _pending = new StringBuilder();
        private Builder _builder;

        public BuildPage()
        {
            InitializeComponent();
            NextText = null;
            foreach (var phase in Phase.All)
            {
                var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 10) };
                row.Children.Add(new Border { Width = 32, Height = 32, CornerRadius = new CornerRadius(16), Child = new TextBlock { Style = Look("Icon"), FontSize = 14 } });
                row.Children.Add(new TextBlock { Text = phase.Title, Style = Look("Label"), Margin = new Thickness(14, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center });
                PhaseList.Children.Add(row);
            }
        }

        public override bool Busy => _builder != null && !_builder.Finished;

        public override void Enter()
        {
            _builder = Builder.Current;
            _builder.Updated += Update;
            _builder.Output += line => _pending.AppendLine(line);
            LogBox.Clear();
            _pending.Clear();
            ShowLog(false);
            Heading.Text = $"Building {Session.Title}";
            BackText = "Cancel build";
            Update();
        }

        private void ShowLog(bool on)
        {
            LogBox.Visibility = When(on);
            PhaseList.Visibility = When(!on);
            ExtraText = on ? "Hide log" : "Show log";
            if (on) LogBox.ScrollToEnd();
        }

        public override void Extra() { ShowLog(LogBox.Visibility != Visibility.Visible); Refresh(); }

        private void Update()
        {
            if (_builder.Finished)
            {
                _builder.Updated -= Update;
                Shell.Go(1);
                return;
            }
            var phase = Phase.All[_builder.PhaseIndex];
            PhaseText.Text = _builder.Cancelling ? "Cancelling" : phase.Title;
            Note.Text = _builder.Cancelling ? "Closing the Windows image safely and deleting the temporary files. This can take a few minutes." : phase.Note;
            PercentText.Text = $"{Math.Floor(_builder.Progress * 100):0}%";
            Bar.Value = _builder.Progress;
            ElapsedText.Text = $"{(int)_builder.Elapsed.TotalMinutes}:{_builder.Elapsed.Seconds:00} so far";
            LeftText.Text = _builder.Cancelling || _builder.Remaining == null ? "" : About(_builder.Remaining.Value);
            for (var i = 0; i < Phase.All.Length; i++)
            {
                var row = (StackPanel)PhaseList.Children[i];
                var circle = (Border)row.Children[0];
                var icon = (TextBlock)circle.Child;
                bool done = i < _builder.PhaseIndex, now = i == _builder.PhaseIndex;
                circle.Background = Paint(now ? "Primary" : "SurfaceHighest");
                icon.Text = done ? "\uE73E" : (i + 1).ToString();
                icon.FontFamily = (System.Windows.Media.FontFamily)FindResource(done ? "Icons" : "Body");
                icon.FontWeight = FontWeights.SemiBold;
                icon.Foreground = Paint(now ? "OnPrimary" : done ? "Ok" : "Outline");
                ((TextBlock)row.Children[1]).Foreground = Paint(now ? "OnSurface" : done ? "OnSurfaceVariant" : "Outline");
            }
            if (_pending.Length == 0) return;
            var follow = LogBox.VerticalOffset + LogBox.ViewportHeight >= LogBox.ExtentHeight - 20;
            LogBox.AppendText(_pending.ToString());
            _pending.Clear();
            if (follow) LogBox.ScrollToEnd();
        }

        public static string About(TimeSpan time) =>
            time.TotalSeconds < 60 ? "less than a minute left" : time.TotalMinutes < 90 ? $"about {Math.Ceiling(time.TotalMinutes):0} min left" : $"about {time.TotalHours:0.0} hours left";

        public override async void Back() => await ConfirmCloseAsync();

        public override async Task<bool> ConfirmCloseAsync()
        {
            if (_builder.Cancelling) return false;
            if (!await Shell.AskAsync("Stop the build?", "The unfinished files are deleted. The Windows file you downloaded stays.", "Stop", "Keep building") || _builder.Finished) return false;
            _builder.Cancel();
            BackText = null;
            Refresh();
            return false;
        }
    }
}
