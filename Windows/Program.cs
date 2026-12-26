using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        if (args is ["--shots", var folder]) { new Application(); return Shots.Run(folder); }
        using var one = new Mutex(true, "Pi5DesktopWidget", out bool first);
        if (!first) return 0;
        var file = Path.Combine(AppContext.BaseDirectory, "pi-ssh");        // user@address of the Pi, one line
        if (!File.Exists(file)) { MessageBox.Show($"Write user@address of the Pi in\n{file}", "Pi 5 widget"); return 1; }
        new Application().Run(new Widget(File.ReadAllText(file).Trim()));
        return 0;
    }
}

/// Lies on the desktop below every other window. Drag it anywhere, right click for the few choices.
sealed class Widget : Window
{
    record Place(double X, double Y, double Scale, bool Top);
    static readonly string Kept = Path.Combine(AppContext.BaseDirectory, "place.json");

    readonly Card card = new();
    readonly Link link;
    readonly List<(double, double, bool?)> history = [];
    Reading? last;
    double lag, skew;                       // how old the reading was when it came, and the Pi's clock against this one
    long came;
    double scale = 1;
    bool pinned;

    public Widget(string target)
    {
        Title = "Pi 5"; WindowStyle = WindowStyle.None; AllowsTransparency = true; Background = Brushes.Transparent; ShowInTaskbar = false; ShowActivated = false; ResizeMode = ResizeMode.NoResize; SizeToContent = SizeToContent.WidthAndHeight;
        Content = card;
        var work = SystemParameters.WorkArea;
        Place at = new(work.Right - Card.W - 28, work.Top + 28, 1, false);
        try { if (File.Exists(Kept)) at = JsonSerializer.Deserialize<Place>(File.ReadAllText(Kept)) ?? at; } catch (JsonException) { }
        scale = Math.Clamp(at.Scale, .5, 2); pinned = at.Top;
        double vx = SystemParameters.VirtualScreenLeft, vy = SystemParameters.VirtualScreenTop;     // a screen may be gone since the last time
        Left = Math.Clamp(at.X, vx, vx + SystemParameters.VirtualScreenWidth - 80); Top = Math.Clamp(at.Y, vy, vy + SystemParameters.VirtualScreenHeight - 80);
        Size();
        ContextMenu = Menu();
        MouseLeftButtonDown += (_, _) => { DragMove(); Keep(); };
        SourceInitialized += (_, _) => Settle();
        Closed += (_, _) => link!.Dispose();
        link = new(target, d => Dispatcher.BeginInvoke(() => Hear(d)));
        link.Start();
        Show(false);
        var clock = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
        clock.Tick += (_, _) => { link.Watch(); Show(); };
        clock.Start();
    }

    static double Here => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;

    void Hear(JsonElement d)
    {
        if (d.TryGetProperty("history", out var rows))
        {
            history.Clear();
            foreach (var r in rows.EnumerateArray()) history.Add((r[0].GetDouble(), r[1].GetDouble(), r[2].ValueKind == JsonValueKind.Number ? r[2].GetDouble() > .5 : null));
            return;
        }
        double now = d.GetProperty("now").GetDouble();
        skew = now - Here;
        if (d.GetProperty("live") is { ValueKind: JsonValueKind.Object } s)
        {
            try { last = Reading.From(s); } catch (Exception e) when (e is KeyNotFoundException or InvalidOperationException) { return; }
            lag = Math.Max(0, now - last.At); came = Environment.TickCount64;
            if (last.Soc is { } soc && (history.Count == 0 || last.At - history[^1].Item1 >= 60)) history.Add((last.At, soc, last.External));
            history.RemoveAll(p => p.Item1 < now - 86400);
        }
        Show();
    }

    void Show(bool move = true)
    {
        double age = lag + (Environment.TickCount64 - came) / 1000.0;
        card.Show(last, last is not null && age < 40, age, Here + skew, history, move);
    }

    // MARK: On the desktop

    void Settle()
    {
        var h = new WindowInteropHelper(this).Handle;
        SetWindowLongPtr(h, -20, GetWindowLongPtr(h, -20) | 0x80 | 0x08000000);         // no taskbar, no Alt Tab, never takes the keyboard
        SetWindowLongPtr(h, -8, FindWindow("Progman", null));                           // belongs to the desktop, so Show Desktop leaves it there
        HwndSource.FromHwnd(h).AddHook(Hook);
        Pin(pinned);
    }
    void Pin(bool on) { pinned = on; Topmost = on; if (!on) SetWindowPos(new WindowInteropHelper(this).Handle, 1, 0, 0, 0, 0, 0x13); }
    nint Hook(nint h, int message, nint w, nint l, ref bool handled)
    {
        if (message == 0x46 && !pinned) Marshal.WriteIntPtr(l, nint.Size, 1);           // WM_WINDOWPOSCHANGING, stay at the bottom
        return 0;
    }

    void Size() => card.LayoutTransform = new ScaleTransform(scale, scale);
    void Keep() { try { File.WriteAllText(Kept, JsonSerializer.Serialize(new Place(Left, Top, scale, pinned))); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }

    ContextMenu Menu()
    {
        MenuItem Item(string text, Action act, bool? on = null) { var i = new MenuItem { Header = text, IsCheckable = on is not null, IsChecked = on ?? false }; i.Click += (_, _) => act(); return i; }
        var menu = new ContextMenu();
        menu.Items.Add(Item("Keep on top", () => { Pin(!pinned); Keep(); }, pinned));
        var size = new MenuItem { Header = "Size" };
        foreach (var (n, s) in new[] { ("Small", .75), ("Normal", 1), ("Large", 1.25) })
            size.Items.Add(Item(n, () => { scale = s; Size(); foreach (MenuItem o in size.Items) o.IsChecked = (string)o.Header == n; Keep(); }, scale == s));
        menu.Items.Add(size);
        menu.Items.Add(Item("Connect again now", () => link.Again()));
        menu.Items.Add(new Separator());
        menu.Items.Add(Item("Close", Close));
        return menu;
    }

    [DllImport("user32", EntryPoint = "GetWindowLongPtrW")] static extern nint GetWindowLongPtr(nint h, int i);
    [DllImport("user32", EntryPoint = "SetWindowLongPtrW")] static extern nint SetWindowLongPtr(nint h, int i, nint v);
    [DllImport("user32", EntryPoint = "FindWindowW", CharSet = CharSet.Unicode)] static extern nint FindWindow(string c, string? n);
    [DllImport("user32")] static extern bool SetWindowPos(nint h, nint after, int x, int y, int w, int hh, uint f);
}

/// Every state as a picture, with a check of the words. `PiWidget --shots FOLDER`
static class Shots
{
    public static int Run(string folder)
    {
        Directory.CreateDirectory(folder);
        double now = 1798317000;
        var cells = new Reading("Pi 5", "usb", false, now - 2900, 91.38, 4.08, 5.13, 2.18, "armed", -7.5, 1800, 56.2, 1500, .006, 2033, 1.17e9, 0, now - 3);
        var h = Enumerable.Range(0, 280).Where(i => i is < 60 or > 75).Select(i => (now - 86400 + i * 308, i < 130 ? 70 + Math.Min(27, i * .4) : i < 270 ? 97 - i * .01 : 94 - (i - 270) * .3, (bool?)(i < 270))).ToList();
        var all = new (string, Reading?, bool, double)[] {
            ("cells", cells, true, 3), ("charging", cells with { External = true, Soc = 52, PerHour = 21, Since = now - 7000, Drive = "sd" }, true, 4), ("full", cells with { External = true, Soc = 94.2, PerHour = -.2 }, true, 4),
            ("low", cells with { Soc = 7.04, PerHour = -9 }, true, 2), ("hot", cells with { Temp = 82.6, Flags = 8, MHz = 2400, Load = 1 }, true, 2), ("started", cells with { Since = null, TrendS = 60 }, true, 5), ("lost", cells, false, 760), ("never", null, false, 0) };
        foreach (var (name, r, live, age) in all)
        {
            var card = new Card(); card.Show(r, live, age, now, r is null ? [] : h, false);
            card.Measure(new(Card.W, Card.H)); card.Arrange(new(0, 0, Card.W, Card.H)); card.UpdateLayout();
            var b = new RenderTargetBitmap((int)Card.W * 2, (int)Card.H * 2, 192, 192, PixelFormats.Pbgra32); b.Render(card);
            var e = new PngBitmapEncoder(); e.Frames.Add(BitmapFrame.Create(b)); using var f = File.Create(Path.Combine(folder, name + ".png")); e.Save(f);
        }
        var wrong = new[] {
            Say.Charge(99.96) == "99.9", Say.Charge(null) == "?", Say.Span(3660) == "1 h 1 min", Say.Span(59) == "59 s", cells.Warning is null,
            (cells with { Soc = 9 }).Warning == "The cells are nearly empty", (cells with { Flags = 9 }).Warning == "Input voltage too low", (cells with { Flags = 0x50000 }).Warning is null,
            cells.Outlook(now) == "About 12 h 11 min until the gauge reads 0%", (cells with { PerHour = -1 }).Outlook(now) == "Less than 25 h left in the cells", (cells with { TrendS = 600 }).Outlook(now).StartsWith("Not enough"),
            (cells with { External = null }).Headline(true) == "Power source unknown" }.Select((ok, i) => (ok, i)).Where(x => !x.ok).Select(x => x.i).ToArray();
        File.WriteAllText(Path.Combine(folder, "check.txt"), wrong.Length == 0 ? "all right" : "WRONG " + string.Join(" ", wrong));
        return wrong.Length == 0 ? 0 : 1;
    }
}
