using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Win32;

namespace ReimaginedOS.IsoBuilder
{
    public partial class CustomPage : Page
    {
        private bool _ready;

        public CustomPage()
        {
            InitializeComponent();
            CanNext = false;
        }

        public override bool Applies => Session.Edition?.IsCustom == true;

        public override void Enter()
        {
            if (!_ready)
            {
                _ready = true;
                AddBase(0, "Balanced", "Start from Balanced", "The normal Windows desktop. Every option is open.");
                AddBase(2, "Extreme", "Start from Extreme", "My own taskbar, Start menu and apps. No Windows Update or Defender, not for beginners.");
                UserName.Text = Session.Custom.UserName;
                ShowGroups();
                ShowWallpaper();
            }
            Update();
        }

        private void AddBase(int column, string name, string title, string note)
        {
            var text = new StackPanel();
            text.Children.Add(new TextBlock { Text = title, Style = Look("TitleMedium") });
            text.Children.Add(new TextBlock { Text = note, Style = Look("BodyText") });
            var card = new RadioButton { Style = Look("ListRadio"), GroupName = "Base", Content = text, IsChecked = Session.Custom.Base == name };
            AutomationProperties.SetName(card, title);
            card.Checked += (s, e) => { Session.Custom.Base = name; ShowGroups(); };
            Grid.SetColumn(card, column);
            Bases.Children.Add(card);
        }

        private void ShowGroups()
        {
            Groups.Children.Clear();
            foreach (var group in CustomOption.All.Where(Session.Custom.Available).GroupBy(o => o.Group))
            {
                Groups.Children.Add(new TextBlock { Text = group.Key, Style = Look("TitleMedium"), Margin = new Thickness(4, 20, 0, 8) });
                var grid = new Grid();
                grid.ColumnDefinitions.Add(new ColumnDefinition());
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
                grid.ColumnDefinitions.Add(new ColumnDefinition());
                var index = 0;
                foreach (var option in group)
                {
                    if (index % 2 == 0) grid.RowDefinitions.Add(new RowDefinition());
                    var row = Row(option);
                    Grid.SetColumn(row, index % 2 * 2);
                    Grid.SetRow(row, index / 2);
                    grid.Children.Add(row);
                    index++;
                }
                Groups.Children.Add(grid);
            }
        }

        private CheckBox Row(CustomOption option)
        {
            var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            text.Children.Add(new TextBlock { Text = option.Title, Style = Look("BodyText"), Foreground = Paint("OnSurface") });
            if (option.Note != null) text.Children.Add(new TextBlock { Text = option.Note, Style = Look("BodySmall") });
            var toggle = new CheckBox { Style = Look("SwitchRow"), Content = text, IsChecked = Session.Custom.IsOn(option) };
            AutomationProperties.SetName(toggle, option.Title);
            toggle.Checked += (s, e) => Session.Custom.Set(option, true);
            toggle.Unchecked += (s, e) => Session.Custom.Set(option, false);
            return toggle;
        }

        private void UserName_Changed(object sender, TextChangedEventArgs e)
        {
            var problem = CustomChoice.CheckUserName(UserName.Text);
            UserNote.Text = problem ?? "The user account Windows starts with. No password.";
            UserNote.Foreground = Paint(problem == null ? "OnSurfaceVariant" : "Primary");
            if (problem == null) Session.Custom.UserName = UserName.Text;
            Update();
        }

        private async void Wallpaper_Click(object sender, RoutedEventArgs e)
        {
            var dialog = new OpenFileDialog { Title = "Choose a wallpaper", Filter = "Pictures|*.jpg;*.jpeg;*.png;*.bmp" };
            if (dialog.ShowDialog(Shell) != true) return;
            try { Load(dialog.FileName); }
            catch (Exception ex) when (ex is NotSupportedException || ex is IOException || ex is FileFormatException || ex is ArgumentException)
            {
                await Shell.AskAsync("This picture won't work", "Windows can't open it. Choose a JPG, PNG or BMP picture.", "OK", null);
                return;
            }
            Session.Custom.Wallpaper = dialog.FileName;
            ShowWallpaper();
        }

        private void ResetWallpaper_Click(object sender, RoutedEventArgs e)
        {
            Session.Custom.Wallpaper = null;
            ShowWallpaper();
        }

        private static BitmapImage Load(string file)
        {
            var image = new BitmapImage();
            image.BeginInit();
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.CreateOptions = BitmapCreateOptions.IgnoreImageCache;
            image.DecodePixelWidth = 284;
            image.UriSource = new Uri(file);
            image.EndInit();
            return image;
        }

        private void ShowWallpaper()
        {
            var own = Session.Custom.Wallpaper;
            ImageSource picture = null;
            if (own != null)
                try { picture = Load(own); }
                catch (Exception ex) when (ex is NotSupportedException || ex is IOException || ex is FileFormatException || ex is ArgumentException) { own = Session.Custom.Wallpaper = null; }
            Preview.Background = new ImageBrush(picture ?? new BitmapImage(new Uri("pack://application:,,,/Assets/hero.jpg"))) { Stretch = Stretch.UniformToFill };
            WallpaperNote.Text = own == null ? "The ReimaginedOS wallpaper." : Path.GetFileName(own);
            ResetWallpaper.Visibility = When(own != null);
        }

        private void Accept_Changed(object sender, RoutedEventArgs e) => Update();

        private void Update()
        {
            CanNext = Accept.IsChecked == true && CustomChoice.CheckUserName(UserName.Text) == null;
            Refresh();
        }

        public override void Next()
        {
            Session.SaveCustom();
            base.Next();
        }
    }
}
