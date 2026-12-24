using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace ReimaginedOS.IsoBuilder
{
    public partial class EditionPage : Page
    {
        public EditionPage()
        {
            InitializeComponent();
            BackText = null;
            CanNext = false;
            foreach (var edition in Edition.All)
            {
                var card = new RadioButton
                {
                    Style = Look("EditionCard"), Content = edition, ContentTemplate = (DataTemplate)FindResource("EditionTemplate"),
                    Margin = new Thickness(6, 0, 6, 0), Tag = edition
                };
                AutomationProperties.SetName(card, edition.Name);
                card.Checked += Card_Checked;
                Cards.Children.Add(card);
            }
            CustomCard.Tag = Edition.Custom;
        }

        private void Card_Checked(object sender, RoutedEventArgs e)
        {
            Session.Edition = (Edition)((RadioButton)sender).Tag;
            Accept.IsChecked = false;
            Shell.UpdateSteps();
            Warning.Visibility = Session.Edition.Advanced ? Visibility.Visible : Visibility.Collapsed;
            WarningText.Text = $"{Session.Edition.Name} is not for beginners. There is no Windows Update and no Defender. I know Windows well and can fix problems myself.";
            Update();
        }

        private void Accept_Changed(object sender, RoutedEventArgs e) => Update();

        private void Update()
        {
            CanNext = Session.Edition != null && (!Session.Edition.Advanced || Accept.IsChecked == true);
            Refresh();
        }
    }
}
