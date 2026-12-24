using System.Collections.Generic;

namespace ReimaginedOS.IsoBuilder
{
    public sealed class Edition
    {
        public string Name { get; private set; }
        public string Art { get; private set; }
        public string Summary { get; private set; }
        public string IsoSize { get; private set; }
        public string Memory { get; private set; }
        public string Processes { get; private set; }
        public string Updates { get; private set; }
        public string Defender { get; private set; }
        public bool Advanced { get; private set; }
        public bool IsCustom { get; private set; }

        public static readonly IReadOnlyList<Edition> All = new[]
        {
            new Edition
            {
                Name = "Balanced", Art = "/Assets/balanced.jpg",
                Summary = "For almost everyone. Debloated and tuned, and it still updates and protects itself.",
                IsoSize = "4.9 GB", Memory = "~1.5 GB", Processes = "~66", Updates = "Yes", Defender = "Yes"
            },
            new Edition
            {
                Name = "Extreme", Art = "/Assets/extreme.jpg", Advanced = true,
                Summary = "My own taskbar, Start menu and apps on a heavily stripped Windows.",
                IsoSize = "2.6 GB", Memory = "~0.9 GB", Processes = "~49", Updates = "No", Defender = "No"
            },
            new Edition
            {
                Name = "Baremetal", Art = "/Assets/baremetal.jpg", Advanced = true,
                Summary = "The lightest. Built for old PCs, with only what has to run.",
                IsoSize = "1.7 GB", Memory = "~0.9 GB", Processes = "~41", Updates = "No", Defender = "No"
            }
        };

        public static readonly Edition Custom = new Edition { Name = "Custom", IsCustom = true };
    }
}
