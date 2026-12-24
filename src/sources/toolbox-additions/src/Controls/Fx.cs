using System;
using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace ReimaginedOS.ToolBox.Controls;

public static class Fx
{
    private static readonly Color Red = Color.FromArgb(0xFF, 0xE5, 0x48, 0x4D);
    private static readonly ConditionalWeakTable<FrameworkElement, Brush?[]> Saved = new();

    public static readonly DependencyProperty HoverProperty =
        DependencyProperty.RegisterAttached("Hover", typeof(bool), typeof(Fx), new PropertyMetadata(false, OnHoverChanged));
    public static bool GetHover(DependencyObject o) => (bool)o.GetValue(HoverProperty);
    public static void SetHover(DependencyObject o, bool v) => o.SetValue(HoverProperty, v);

    public static readonly DependencyProperty EntranceProperty =
        DependencyProperty.RegisterAttached("Entrance", typeof(bool), typeof(Fx), new PropertyMetadata(false));
    public static bool GetEntrance(DependencyObject o) => (bool)o.GetValue(EntranceProperty);
    public static void SetEntrance(DependencyObject o, bool v) => o.SetValue(EntranceProperty, v);

    private static void OnHoverChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not FrameworkElement fe || e.NewValue is not true) return;
        var quick = new BrushTransition { Duration = TimeSpan.FromMilliseconds(83) };
        if (fe is Panel p) p.BackgroundTransition = quick;
        else if (fe is ContentPresenter cp) cp.BackgroundTransition = quick;
        fe.PointerEntered += (_, _) => Hover(fe, true);
        fe.PointerExited += (_, _) => Hover(fe, false);
        fe.PointerCanceled += (_, _) => Hover(fe, false);
        fe.PointerCaptureLost += (_, _) => Hover(fe, false);
    }

    private static void Hover(FrameworkElement fe, bool on)
    {
        try
        {
            if (!Saved.TryGetValue(fe, out var orig)) { orig = new[] { GetBg(fe) }; Saved.Add(fe, orig); }
            var hover = Application.Current.Resources.TryGetValue("ControlFillColorSecondaryBrush", out var b) ? b as Brush : null;
            SetBg(fe, on && hover != null ? hover : orig[0]);
        }
        catch {  }
    }

    private static Brush? GetBg(FrameworkElement fe) => fe switch { Panel p => p.Background, Border b => b.Background, Control c => c.Background, _ => null };
    private static void SetBg(FrameworkElement fe, Brush? b) { switch (fe) { case Panel p: p.Background = b; break; case Border x: x.Background = b; break; case Control c: c.Background = b; break; } }

    public static void Enter(UIElement el, int extraDelayMs = 0) { }
    public static void Breathe(UIElement el, float from = 0.75f, float to = 1f, double seconds = 6) { }

    public static Color Accent => Red;
}
