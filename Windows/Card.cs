using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;

/// The Overview of the iPhone app on a card for the desktop. The drawing is rendered by the app's own Metal stage.
sealed class Card : Canvas
{
    public const double W = 320, H = 700;
    const double K = W / 440, Top = 68 / 1.5;                   // from the 440 by 956 drawing board of the app to this card
    static Point At(double x, double y) => new(x * K, (y - Top) * K);

    // Ink is neutral. Colour only ever means energy or a warning. App/Model/Ink.swift
    static Brush Tone(string hex, double a = 1) { var b = new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex)) { Opacity = a }; b.Freeze(); return b; }
    static readonly Brush Ink = Tone("#EDF2FB"), Ink2 = Tone("#EDF2FB", .72), Ink3 = Tone("#EDF2FB", .56), Hair = Tone("#EDF2FB", .15), Mint = Tone("#5CEFC5"), Cell = Tone("#76C0FF"), Amber = Tone("#FFB35F"), Coral = Tone("#FF6A54"), Night = Tone("#0C0E12");
    static readonly FontFamily Display = new("Segoe UI Variable Display, Segoe UI"), Body = new("Segoe UI Variable Text, Segoe UI");

    readonly Image back = Art(), front = Art();
    readonly TextBlock name, mode, numeral, percent, headline, line1, line2, fan, temp, rail, pack, span, range, live, age;
    readonly TextBlock[] row;
    readonly Border pill;
    readonly Canvas chart = new() { Width = W - 40, Height = 34 }, callouts = new();
    readonly Ellipse dot = new() { Width = 7, Height = 7 };
    string? shown;

    public Card()
    {
        Width = W; Height = H; Background = Night;
        Clip = new RectangleGeometry(new Rect(0, 0, W, H), 26, 26);
        Children.Add(back); Children.Add(front);

        name = Put(Text(14, Ink2, FontWeights.SemiBold), 20, 18);
        mode = Text(11.5, Ink2, FontWeights.SemiBold);
        pill = new Border { Child = mode, CornerRadius = new(11), Padding = new(10, 3, 10, 4), Background = Tone("#EDF2FB", .07), BorderBrush = Hair, BorderThickness = new(1) };
        SetTop(pill, 16); SetRight(pill, 20); Children.Add(pill);
        numeral = Text(66, Ink, FontWeights.Light, Display); percent = Text(26, Ink3, FontWeights.Light, Display); percent.Margin = new(3, 0, 0, 10); percent.VerticalAlignment = VerticalAlignment.Bottom;
        var big = new StackPanel { Orientation = Orientation.Horizontal, Children = { numeral, percent } };
        SetLeft(big, 17); SetTop(big, 32); Children.Add(big);
        headline = Put(Text(15.5, Ink2, FontWeights.SemiBold), 20, 113);
        line1 = Put(Text(12, Ink2), 20, 136); line2 = Put(Text(12, Ink2), 20, 153);

        Children.Add(callouts);
        fan = Callout("Fan", 300, 290, true, (244, 318), (270, 304), (294, 304));
        temp = Callout("Processor", 94, 366, false, (166, 442), (128, 381), (99, 381));
        rail = Callout("5 V input", 74, 503, false, (88, 540), (88, 518), (79, 518));
        pack = Callout("Pack voltage", 334, 767, true, (300, 712), (318, 781), (329, 781));

        span = Put(Text(11, Ink3), 20, 567); range = Put(Text(11, Ink3), 20, 567, W - 40); range.TextAlignment = TextAlignment.Right;
        SetLeft(chart, 20); SetTop(chart, 586); Children.Add(chart);
        Children.Add(new Rectangle { Width = W - 40, Height = 1, Fill = Hair }); SetLeft(Children[^1], 20); SetTop(Children[^1], 628);
        string[] said = ["Chips", "Load", "Clock", "Memory"];
        row = said.Select((s, i) => { double x = 20 + i * 72; Put(Text(11, Ink3), x, 652).Text = s; return Put(Text(14, Ink, FontWeights.SemiBold), x, 634); }).ToArray();
        SetLeft(dot, 21); SetTop(dot, 681); Children.Add(dot);
        live = Put(Text(11.5, Ink, FontWeights.SemiBold), 35, 676); age = Put(Text(11.5, Ink3), 20, 676, W - 40); age.TextAlignment = TextAlignment.Right;
    }

    /// `read` is how many seconds old the reading is by the Pi's own clock, `now` is the time there.
    public void Show(Reading? r, bool isLive, double read, double now, IReadOnlyList<(double T, double Soc, bool? External)> history, bool move = true)
    {
        var tint = r?.External switch { true => Mint, false => r.Soc < 12 ? Amber : Cell, _ => Ink3 };
        Draw(r is null || !isLive || r.External is null ? "dust" : (r.External == true ? "adapter" : "cells") + ((int)Math.Round(Math.Clamp(r.Soc ?? 0, 0, 100) / 5) * 5).ToString("000"), move);
        name.Text = r?.Name ?? "Pi 5";
        mode.Text = r?.Drive switch { "usb" => "Desktop, USB", "sd" => "Efficiency, microSD", _ => "" };
        pill.Visibility = mode.Text == "" ? Visibility.Hidden : Visibility.Visible;
        numeral.Text = r is null ? "?" : Say.Charge(r.Soc);
        percent.Text = r?.Soc is null ? "" : "%";
        numeral.Foreground = isLive ? Ink : Ink3;
        var alarm = isLive ? r?.Warning : null;
        headline.Text = r is null ? "Looking for the Pi" : alarm ?? r.Headline(isLive);
        headline.Foreground = alarm is not null ? Amber : isLive ? tint : Ink2;
        if (r is null) { line1.Text = "No reading yet"; line2.Text = "It asks again by itself"; }
        else if (!isLive) { line1.Text = $"Last reading at {Say.Clock(r.At)}"; line2.Text = "What happened since is not known"; }
        else
        {
            line1.Text = r.Since is { } t ? r.External == true ? $"For {Say.Span(now - t)}, since {Say.Clock(t)}" : $"{Say.Span(now - t)} without the adapter" : "";
            line2.Text = r.Outlook(now);
            if (line1.Text == "") (line1.Text, line2.Text) = (line2.Text, "");         // right after a start the Pi does not know since when
        }
        callouts.Opacity = isLive ? 1 : r is null ? 0 : .6;
        fan.Text = Say.Num(r?.Fan, 0, " rpm"); temp.Text = Say.Num(r?.Temp, 1, " °C"); rail.Text = Say.Num(r?.Rail, 2, " V"); pack.Text = Say.Num(r?.Pack, 2, " V");
        temp.Foreground = r?.Temp >= 80 ? Coral : Ink;
        row[0].Text = Say.Num(r?.Watts, 1, " W"); row[1].Text = Say.Num(r?.Load * 100, 0, "%"); row[2].Text = Say.Num(r?.MHz / 1000, 2, " GHz"); row[3].Text = Say.Num(r?.MemUsed / 1073741824, 2, " GB");
        foreach (var t in row) t.Foreground = isLive ? Ink : Ink3;
        dot.Fill = isLive ? tint : Amber;
        live.Text = isLive ? "Live" : r is null ? "Connecting" : "Connection lost";
        age.Text = r is null ? "" : $"Read {Say.Span(read)} ago";
        Chart(history, now);
        System.Windows.Automation.AutomationProperties.SetName(this, $"{name.Text}, {numeral.Text}{percent.Text}, {headline.Text}. {line1.Text}. {line2.Text}. Processor {temp.Text}, fan {fan.Text}. {live.Text}");
    }

    void Draw(string art, bool move)
    {
        if (art == shown) return;
        shown = art;
        back.Source = front.Source;
        front.Source = new BitmapImage(new Uri($"pack://application:,,,/art/{art}.jpg"));
        if (move && back.Source is not null && SystemParameters.ClientAreaAnimation) front.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromSeconds(.6)));
    }

    /// One line per stretch with the same source. A gap in the readings stays a gap.
    void Chart(IReadOnlyList<(double T, double Soc, bool? External)> h, double now)
    {
        chart.Children.Clear();
        h = h.Where(p => p.T > now - 86400).ToList();
        span.Text = h.Count > 1 ? $"Last {Math.Max(1, Math.Round((now - h[0].T) / 3600))} h" : ""; range.Text = "";
        if (h.Count < 2) return;
        double lo = h.Min(p => p.Soc), hi = h.Max(p => p.Soc), from = h[0].T;
        range.Text = $"{lo:F0} to {hi:F0}%";
        if (hi - lo < 10) { double m = Math.Min((hi + lo) / 2, 95); lo = Math.Max(0, m - 5); hi = lo + 10; }
        Point P((double T, double Soc, bool? External) p) => new((p.T - from) / Math.Max(1, now - from) * chart.Width, (hi - p.Soc) / (hi - lo) * (chart.Height - 4) + 2);
        Polyline? line = null;
        for (int i = 0; i < h.Count; i++)
        {
            bool gap = i > 0 && h[i].T - h[i - 1].T > 1200;
            if (i == 0 || gap || h[i].External != h[i - 1].External)
            {
                line = new Polyline { StrokeThickness = 1.75, StrokeLineJoin = PenLineJoin.Round, Stroke = h[i].External switch { true => Mint, false => Cell, _ => Ink3 } };
                if (i > 0 && !gap) line.Points.Add(P(h[i - 1]));
                chart.Children.Add(line);
            }
            line!.Points.Add(P(h[i]));
        }
    }

    static Image Art() { var i = new Image { Width = W, Stretch = Stretch.Uniform, OpacityMask = new LinearGradientBrush([new(Colors.White, .9), new(Colors.Transparent, 1)], 90) }; RenderOptions.SetBitmapScalingMode(i, BitmapScalingMode.HighQuality); return i; }
    static TextBlock Text(double size, Brush ink, FontWeight? weight = null, FontFamily? font = null) { var t = new TextBlock { FontSize = size, Foreground = ink, FontWeight = weight ?? FontWeights.Normal, FontFamily = font ?? Body }; Typography.SetNumeralAlignment(t, FontNumeralAlignment.Tabular); return t; }
    TextBlock Put(TextBlock t, double x, double y, double width = double.NaN) { t.Width = width; SetLeft(t, x); SetTop(t, y); Children.Add(t); return t; }

    TextBlock Callout(string what, double x, double y, bool right, params (double X, double Y)[] path)
    {
        var a = At(x, y); double w = 90, left = right ? a.X : a.X - w;
        TextBlock v = Text(14, Ink, FontWeights.SemiBold), c = Text(11, Ink2);
        c.Text = what;
        foreach (var (t, dy) in new[] { (v, 0.0), (c, 18.0) }) { t.Width = w; t.TextAlignment = right ? TextAlignment.Left : TextAlignment.Right; SetLeft(t, left); SetTop(t, a.Y + dy); callouts.Children.Add(t); }
        callouts.Children.Add(new Polyline { Points = new(path.Select(p => At(p.X, p.Y))), Stroke = Ink2, StrokeThickness = .8 });
        var end = At(path[0].X, path[0].Y); var ring = new Ellipse { Width = 6, Height = 6, Stroke = Ink2, StrokeThickness = 1 };
        SetLeft(ring, end.X - 3); SetTop(ring, end.Y - 3); callouts.Children.Add(ring);
        return v;
    }
}
