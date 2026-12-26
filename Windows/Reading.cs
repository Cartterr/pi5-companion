using System.Diagnostics;
using System.IO;
using System.Text.Json;

/// One reading of the Pi. What it could not read stays null, it never becomes a zero.
record Reading(string Name, string? Drive, bool? External, double? Since, double? Soc, double? Pack, double? Rail, double? Watts, string? Protection,
               double? PerHour, double TrendS, double? Temp, double? MHz, double? Load, double? Fan, double? MemUsed, int Flags, double At)
{
    public static Reading From(JsonElement s)
    {
        JsonElement power = s.GetProperty("power"), cpu = s.GetProperty("cpu"), node = s.GetProperty("node"), trend = power.GetProperty("trend");
        var cores = cpu.TryGetProperty("load", out var l) && l.ValueKind == JsonValueKind.Array ? l.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.Number).Select(x => x.GetDouble()).ToArray() : [];
        return new(Text(node, "name") ?? "Pi 5", Text(node, "drive"), Text(power, "input") switch { "external" => true, "battery" => false, _ => null }, Num(power, "inputSince"),
            Num(power, "socPct"), Num(power, "packV"), Num(power, "piInputV"), Num(power, "watts"), Text(power, "protection"), Num(trend, "pctPerHour"), Num(trend, "spanS") ?? 0,
            Num(cpu, "temperatureC"), Num(cpu, "frequencyMHz"), cores.Length > 0 ? cores.Average() : null, Num(cpu, "fanRPM"), Num(s.GetProperty("memory"), "used"), (int)(Num(cpu, "firmwareFlags") ?? 0), s.GetProperty("capturedAt").GetDouble());
    }
    static double? Num(JsonElement e, string k) => e.ValueKind == JsonValueKind.Object && e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;
    static string? Text(JsonElement e, string k) => e.ValueKind == JsonValueKind.Object && e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    // The words are the ones of the iPhone app, App/Model/Say.swift.
    public string? Warning =>
        (Flags & 1) != 0 ? "Input voltage too low" : (Flags & 8) != 0 ? "Slowed down by heat" : (Flags & 4) != 0 ? "Slowed down" : (Flags & 2) != 0 ? "Clock held back" :
        External == false && Soc < 10 ? "The cells are nearly empty" : Protection == "off" ? "Low battery protection is off" : null;

    public string Headline(bool live) => External switch
    {
        true => Soc >= 100 ? live ? "Full, on the adapter" : "Was full, on the adapter" : PerHour > 0.3 ? live ? "Charging" : "Was charging" : live ? "On the adapter" : "Was on the adapter",
        false => live ? "Running on the cells" : "Was running on the cells",
        null => "Power source unknown",
    };

    /// Four cells hold 50.4 Wh and the chips never took less than about 1.9 W, so no promise goes beyond that.
    const double Longest = 0.504 / 1.9 * 3600;
    public string Outlook(double now)
    {
        if (Soc is not { } soc) return "The gauge is not answering";
        if (External is not { } external) return "It is not known if the adapter is connected";
        if (external && soc >= 100) return "The gauge reads full";
        if (PerHour is not { } rate || TrendS < 1200) return "Not enough readings yet to say how long";
        if (external)
            return soc > 90 && rate is > -6 and < 1 ? "It stopped rising, the gauge has not read 100%" : rate < -1 ? "Falling although the adapter is connected" : rate < 1 ? "It is hardly moving" :
                   soc > 85 ? "The last part slows down" : soc < 30 ? "The first third says little about the rest" : $"Not full before {Say.Clock(now + (100 - soc) / rate * 3600)} at this pace";
        double most = soc * Longest, s = rate < 0 ? soc / -rate * 3600 : double.PositiveInfinity;
        return s <= most ? $"About {Say.Span(s)} until the gauge reads 0%" : $"Less than {Math.Ceiling(most / 3600)} h left in the cells";
    }
}

static class Say
{
    public static string Num(double? v, int digits, string unit = "") => v is { } x ? x.ToString("F" + digits) + unit : "?";
    /// 99.96% is not 100%. Only the gauge itself may say 100.
    public static string Charge(double? v) => v is { } x ? x >= 100 ? "100" : (Math.Floor(x * 10) / 10).ToString("F1") : "?";
    public static string Clock(double t) { var d = DateTimeOffset.FromUnixTimeMilliseconds((long)(t * 1000)).LocalDateTime; return d.Date == DateTime.Today ? d.ToString("HH:mm") : d.ToString("ddd d HH:mm"); }
    public static string Span(double seconds)
    {
        int s = (int)Math.Max(0, seconds), d = s / 86400, h = s % 86400 / 3600, m = s % 3600 / 60;
        return s < 60 ? $"{s} s" : d > 0 ? h > 0 ? $"{d} d {h} h" : $"{d} d" : h > 0 ? m > 0 ? $"{h} h {m} min" : $"{h} h" : $"{m} min";
    }
}

/// Keeps one SSH connection open and hands over every line. Tries again for as long as the widget lives.
sealed class Link(string target, Action<JsonElement> heard) : IDisposable
{
    Process? ssh;
    volatile bool over;
    long heardAt;
    readonly AutoResetEvent now = new(false);

    public void Start() => new Thread(Run) { IsBackground = true, Name = "ssh" }.Start();
    public void Again() => now.Set();
    public void Dispose() { over = true; Drop(); }
    /// An open connection can go silent, after this PC slept for example. The Pi speaks every 10 seconds.
    public void Watch() { if (Environment.TickCount64 - Interlocked.Read(ref heardAt) > 45_000) Drop(); }
    void Drop() { try { ssh?.Kill(); } catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { } }

    void Run()
    {
        using var file = new StreamReader(typeof(Link).Assembly.GetManifestResourceStream("reader.py")!);
        string script = file.ReadToEnd().Replace("\r", "");
        for (int wait = 5; !over;)
        {
            try
            {
                var p = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"OpenSSH\ssh.exe")) { CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
                foreach (var o in new[] { "BatchMode=yes", "HostKeyAlias=pi5", "StrictHostKeyChecking=yes", "ConnectTimeout=8", "ServerAliveInterval=15", "ServerAliveCountMax=2" }) { p.ArgumentList.Add("-o"); p.ArgumentList.Add(o); }
                p.ArgumentList.Add("-T"); p.ArgumentList.Add(target); p.ArgumentList.Add("sudo -n -u pi5c-read /usr/bin/python3 -I -");
                Interlocked.Exchange(ref heardAt, Environment.TickCount64);
                using (ssh = Process.Start(p)!)
                {
                    ssh.ErrorDataReceived += (_, _) => { };
                    ssh.BeginErrorReadLine();
                    ssh.StandardInput.Write(script);
                    ssh.StandardInput.Close();
                    while (ssh.StandardOutput.ReadLine() is { } line) { Interlocked.Exchange(ref heardAt, Environment.TickCount64); using var d = JsonDocument.Parse(line); heard(d.RootElement.Clone()); wait = 5; }
                    if (!ssh.WaitForExit(3000)) ssh.Kill();
                }
            }
            catch (Exception e) when (e is IOException or JsonException or InvalidOperationException or System.ComponentModel.Win32Exception or KeyNotFoundException) { Drop(); }
            now.WaitOne(TimeSpan.FromSeconds(wait));
            wait = Math.Min(wait * 2, 60);
        }
    }
}
