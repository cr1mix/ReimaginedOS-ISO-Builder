using System.Threading.Tasks;
using System.Windows;

namespace ReimaginedOS.IsoBuilder
{
    public partial class PcPage : Page
    {
        private bool _ready;

        public PcPage() => InitializeComponent();

        public override void Enter()
        {
            _ready = false;
            RegionSwitch.IsChecked = Session.Pc.OwnRegion;
            DriversSwitch.IsChecked = Session.Pc.OwnDrivers;
            RegionNote.Text = $"{Session.Pc.KeyboardText}. {Session.Pc.RegionText}. Windows itself stays in English.";
            ShowFolder();
            _ready = true;
        }

        private void Changed(object sender, RoutedEventArgs e)
        {
            if (!_ready) return;
            Session.Pc.OwnRegion = RegionSwitch.IsChecked == true;
            Session.Pc.OwnDrivers = DriversSwitch.IsChecked == true;
        }

        private async void Folder_Click(object sender, RoutedEventArgs e)
        {
            var picked = FolderPicker.Show(Shell, "Choose a folder with drivers");
            if (picked == null) return;
            FolderNote.Text = "Looking for drivers...";
            var problem = await Task.Run(() => Session.Pc.DriverFolderProblem(picked));
            if (problem == null) Session.Pc.DriverFolder = picked;
            ShowFolder();
            if (problem != null) await Shell.AskAsync("This folder won't work", problem, "OK", null);
        }

        private void Clear_Click(object sender, RoutedEventArgs e)
        {
            Session.Pc.DriverFolder = null;
            ShowFolder();
        }

        private void ShowFolder()
        {
            FolderNote.Text = Session.Pc.DriverFolder ?? "Unpacked drivers with .inf files: from your mainboard's website, or the ReimaginedOS-Drivers folder that Post Install saved.";
            ClearFolder.Visibility = When(Session.Pc.DriverFolder != null);
        }
    }
}
