// Work Tracker for Windows: the parts that only exist on Windows (active window, input idle time,
// file dialog, icons, browser address bar). Written in C# 5 so Windows PowerShell 5.1 can compile it.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;
using System.Windows.Forms;

namespace WorkTracker
{
    public class WinShell : IShell
    {
        [StructLayout(LayoutKind.Sequential)]
        struct LASTINPUTINFO
        {
            public uint cbSize;
            public uint dwTime;
        }

        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
        [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
        [DllImport("kernel32.dll")] static extern uint GetTickCount();
        [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr h, uint flags, StringBuilder sb, ref uint size);

        Dictionary<string, string> names = new Dictionary<string, string>();   // exe path -> name for the log

        // ---- active window and idle time ----

        public int IdleSeconds()
        {
            LASTINPUTINFO i = new LASTINPUTINFO();
            i.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
            if (!GetLastInputInfo(ref i)) return 0;
            uint d = unchecked(GetTickCount() - i.dwTime);
            return (int)(d / 1000);
        }

        static string ExePathOf(uint pid)
        {
            IntPtr h = OpenProcess(0x1000, false, pid);   // PROCESS_QUERY_LIMITED_INFORMATION: works for most processes
            if (h == IntPtr.Zero) return null;
            try
            {
                StringBuilder sb = new StringBuilder(1024);
                uint size = (uint)sb.Capacity;
                if (!QueryFullProcessImageName(h, 0, sb, ref size)) return null;
                return sb.ToString();
            }
            finally { CloseHandle(h); }
        }

        // "Adobe After Effects 2026 [AfterFX]": the product name from the exe's version info plus the exe name,
        // so an app can be recognised by either
        string NameOf(string exe)
        {
            string n;
            if (names.TryGetValue(exe, out n)) return n;
            string baseName = Path.GetFileNameWithoutExtension(exe);
            string product = "";
            try
            {
                FileVersionInfo vi = FileVersionInfo.GetVersionInfo(exe);
                product = (vi.ProductName ?? "").Trim();
                if (product.Length == 0) product = (vi.FileDescription ?? "").Trim();
            }
            catch (Exception) { }
            string lower = baseName.ToLowerInvariant();
            if (lower == "lockapp" || lower == "logonui") n = "loginwindow";
            else if (product.Length == 0 || product.ToLowerInvariant() == lower) n = baseName;
            else n = product + " [" + baseName + "]";
            names[exe] = n;
            return n;
        }

        public Fg Foreground()
        {
            IntPtr h = GetForegroundWindow();
            if (h == IntPtr.Zero) return null;
            uint pid;
            GetWindowThreadProcessId(h, out pid);
            if (pid == 0) return null;
            string exe = ExePathOf(pid);
            if (exe == null)
            {
                try { exe = Process.GetProcessById((int)pid).MainModule.FileName; } catch (Exception) { }
            }
            Fg fg = new Fg();
            fg.Hwnd = h.ToInt64();
            fg.Exe = exe;
            if (exe == null)
            {
                try { fg.Name = Process.GetProcessById((int)pid).ProcessName; } catch (Exception) { fg.Name = "?"; }
            }
            else fg.Name = NameOf(exe);
            StringBuilder t = new StringBuilder(256);
            GetWindowText(h, t, 256);
            fg.Title = t.ToString();
            return fg;
        }

        // ---- browser address bar (UI Automation) ----

        Dictionary<long, AutomationElement> boxes = new Dictionary<long, AutomationElement>();

        static string ReadValue(AutomationElement e)
        {
            try
            {
                object p;
                if (e.TryGetCurrentPattern(ValuePattern.Pattern, out p)) return ((ValuePattern)p).Current.Value;
            }
            catch (Exception) { }
            return null;
        }

        static bool LooksLikeUrl(string v)
        {
            if (string.IsNullOrEmpty(v) || v.IndexOf(' ') >= 0) return false;
            return v.StartsWith("http", StringComparison.OrdinalIgnoreCase) || v.IndexOf('.') > 0 || v.StartsWith("localhost", StringComparison.OrdinalIgnoreCase);
        }

        public string UrlOf(Fg fg)
        {
            AutomationElement box;
            if (boxes.TryGetValue(fg.Hwnd, out box))
            {
                string v = ReadValue(box);
                if (v != null) return v;
                boxes.Remove(fg.Hwnd);
            }
            AutomationElement win = AutomationElement.FromHandle(new IntPtr(fg.Hwnd));
            AutomationElementCollection edits = win.FindAll(TreeScope.Descendants,
                new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit));
            foreach (AutomationElement e in edits)
            {
                string v = ReadValue(e);
                if (v != null && LooksLikeUrl(v))
                {
                    if (boxes.Count > 20) boxes.Clear();
                    boxes[fg.Hwnd] = e;
                    return v;
                }
            }
            return null;
        }

        // ---- "+": choose an app ----

        public PickedApp PickApp(string dir)
        {
            using (Form owner = new Form())
            using (OpenFileDialog d = new OpenFileDialog())
            {
                // an invisible always-on-top owner keeps the dialog from opening behind the browser window
                owner.TopMost = true;
                owner.ShowInTaskbar = false;
                owner.FormBorderStyle = FormBorderStyle.None;
                owner.StartPosition = FormStartPosition.Manual;
                owner.Location = new Point(-4000, -4000);
                owner.Size = new Size(1, 1);
                owner.Show();
                d.Title = "Choose an app";
                d.Filter = "Apps (*.exe)|*.exe";
                d.CheckFileExists = true;
                string pf = Environment.GetEnvironmentVariable("ProgramFiles");
                if (pf != null && Directory.Exists(pf)) d.InitialDirectory = pf;
                if (d.ShowDialog(owner) != DialogResult.OK) return null;
                string path = d.FileName;
                string baseName = Path.GetFileNameWithoutExtension(path);
                List<string> n = new List<string>();
                try
                {
                    FileVersionInfo vi = FileVersionInfo.GetVersionInfo(path);
                    Add(n, vi.ProductName);
                    Add(n, vi.FileDescription);
                }
                catch (Exception) { }
                Add(n, baseName);
                PickedApp pa = new PickedApp();
                pa.Label = n.Count > 0 ? n[0] : baseName;
                pa.Match = string.Join("~", n.ToArray());
                pa.Icon = IconFromExe(path, dir, baseName);
                return pa;
            }
        }

        static void Add(List<string> l, string s)
        {
            if (s == null) return;
            s = s.Replace("~", " ").Replace("|", " ").Trim();
            if (s.Length > 0 && !l.Contains(s)) l.Add(s);
        }

        // ---- icons ----

        static uint StableHash(string s)
        {
            uint h = 5381;
            foreach (char c in s) h = unchecked(h * 33 + c);
            return h;
        }

        public IconInfo IconFromExe(string exePath, string dir, string key)
        {
            using (Icon ic = Icon.ExtractAssociatedIcon(exePath))
            {
                if (ic == null) return null;
                using (Bitmap src = ic.ToBitmap()) return Save(src, dir, key);
            }
        }

        public IconInfo IconFromImage(byte[] data, string dir, string key)
        {
            using (MemoryStream ms = new MemoryStream(data))
            {
                Bitmap src = null;
                try { src = new Bitmap(ms); }
                catch (Exception)
                {
                    try
                    {
                        ms.Position = 0;
                        using (Icon ic = new Icon(ms)) src = ic.ToBitmap();
                    }
                    catch (Exception) { return null; }
                }
                using (src) return Save(src, dir, key);
            }
        }

        // draws the icon into a 64x64 PNG at <dir>\icons\ic-<hash>.png and finds its most vivid colour
        static IconInfo Save(Bitmap src, string dir, string key)
        {
            const int px = 64;
            using (Bitmap bmp = new Bitmap(px, px, PixelFormat.Format32bppArgb))
            {
                using (Graphics g = Graphics.FromImage(bmp))
                {
                    g.Clear(Color.Transparent);
                    g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                    g.SmoothingMode = SmoothingMode.HighQuality;
                    g.DrawImage(src, new Rectangle(0, 0, px, px));
                }
                string folder = Path.Combine(dir, "icons");
                Directory.CreateDirectory(folder);
                string name = "ic-" + StableHash(key).ToString("x8") + ".png";
                bmp.Save(Path.Combine(folder, name), ImageFormat.Png);
                IconInfo info = new IconInfo();
                info.Path = "icons/" + name;
                info.Color = Dominant(bmp);
                return info;
            }
        }

        static string Dominant(Bitmap bmp)
        {
            double sr = 0, sg = 0, sb = 0, sw = 0;
            for (int y = 0; y < bmp.Height; y++)
            {
                for (int x = 0; x < bmp.Width; x++)
                {
                    Color c = bmp.GetPixel(x, y);
                    double a = c.A / 255.0;
                    if (a < 0.5) continue;
                    double r = c.R / 255.0, g = c.G / 255.0, b = c.B / 255.0;
                    double mx = Math.Max(r, Math.Max(g, b)), mn = Math.Min(r, Math.Min(g, b));
                    double sat = mx == 0 ? 0 : (mx - mn) / mx;
                    double w = sat * sat * mx;
                    sr += r * w; sg += g * w; sb += b * w; sw += w;
                }
            }
            if (sw < 1.0) return "";
            return "#" + Hex(sr / sw) + Hex(sg / sw) + Hex(sb / sw);
        }

        static string Hex(double v)
        {
            int i = (int)Math.Max(0, Math.Min(255, v * 255));
            return i.ToString("x2");
        }
    }
}
