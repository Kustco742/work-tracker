// Work Tracker for Windows: core (no Windows-only calls here, so it also compiles and runs on Linux/macOS PowerShell for tests).
// Written in C# 5 on purpose: Windows PowerShell 5.1 compiles it with the compiler that ships with Windows.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace WorkTracker
{
    public class IconInfo
    {
        public string Path;
        public string Color;
    }

    public class PickedApp
    {
        public string Label;
        public string Match;
        public IconInfo Icon;
    }

    // what the foreground window is: Name goes to the log, Exe is used to find the app's icon later
    public class Fg
    {
        public string Name;
        public string Exe;
        public long Hwnd;
        public string Title;
    }

    // everything that needs Windows (active window, input idle time, file dialog, icons, browser address bar)
    public interface IShell
    {
        Fg Foreground();
        int IdleSeconds();
        string UrlOf(Fg fg);
        PickedApp PickApp(string dir);
        IconInfo IconFromExe(string exePath, string dir, string key);
        IconInfo IconFromImage(byte[] data, string dir, string key);
    }

    public static class Core
    {
        public const int Thr = 180;   // seconds without input inside a tracked app = idle
        public const int Gap = 600;   // pause in other apps that still counts as part of the work
        static readonly object BuildLock = new object();
        static readonly Regex RParen = new Regex(@"\([^)]*\)");
        static readonly Regex RBeta = new Regex(@"beta|prerelease|pre-release");
        static readonly Regex RNum = new Regex(@"[0-9]+([._-][0-9]+)*");
        static readonly Regex RWs = new Regex(@"[ \t]+");
        static readonly Regex RSkip = new Regex(@"^[ \t]*(#|$)");

        public class AppDef
        {
            public string Id;
            public string Label;
            public string Match;
            public string Color;
            public string Icon;
            public List<string> Alts = new List<string>();
        }

        // must stay in sync with norm() in build.sh and index.html
        public static string Norm(string s)
        {
            string t = (s ?? "").ToLowerInvariant();
            t = RParen.Replace(t, " ");
            t = RBeta.Replace(t, " ");
            t = RNum.Replace(t, " ");
            t = RWs.Replace(t, " ");
            return t.Trim(' ');
        }

        // websites ("@domain") are only lowercased, everything else is normalised
        public static string Id(string s)
        {
            if (s != null && s.Length > 0 && s[0] == '@') return s.ToLowerInvariant();
            return Norm(s);
        }

        public static string Esc(string s)
        {
            StringBuilder sb = new StringBuilder();
            foreach (char c in (s ?? ""))
            {
                if (c == '"' || c == '\\') { sb.Append('\\'); sb.Append(c); }
                else if (c < ' ') sb.Append(' ');
                else sb.Append(c);
            }
            return sb.ToString();
        }

        static string Jesc(string s)
        {
            return (s ?? "").Replace("\\", "").Replace("\"", "");
        }

        public static long Unix()
        {
            return (long)(DateTime.UtcNow - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
        }

        public static string DefaultConf = "Premiere|Premiere~Adobe Premiere Pro|p0\nAfter Effects|After Effects~AfterFX|p1\n";

        public static List<AppDef> ReadConf(string conf)
        {
            List<AppDef> list = new List<AppDef>();
            if (!File.Exists(conf)) return list;
            foreach (string raw in File.ReadAllLines(conf))
            {
                string line = raw.TrimEnd('\r');
                if (RSkip.IsMatch(line)) continue;
                string[] p = line.Split('|');
                string label = p[0];
                if (label == "") continue;
                string m = (p.Length >= 2 && p[1] != "") ? p[1] : label;
                AppDef a = new AppDef();
                a.Label = label;
                a.Match = m;
                a.Color = p.Length >= 3 ? p[2] : "";
                a.Icon = p.Length >= 4 ? p[3] : "";
                foreach (string q in m.Split('~'))
                {
                    string n = Id(q);
                    if (n != "" && n != "@") a.Alts.Add(n);
                }
                if (a.Alts.Count == 0) continue;
                a.Id = a.Alts[0];
                list.Add(a);
            }
            return list;
        }

        // domains of the tracked websites, e.g. "youtube.com"
        public static List<string> SiteDomains(string conf)
        {
            List<string> r = new List<string>();
            foreach (AppDef a in ReadConf(conf))
                foreach (string x in a.Alts)
                    if (x.Length > 1 && x[0] == '@') r.Add(x.Substring(1));
            return r;
        }

        // One day of log -> sessions. A session = work in a tracked app (in front + input within Thr seconds).
        // Time in other apps between such moments counts if the pause is at most Gap seconds.
        // Idle time inside the tracked app and sleep never count.
        public static List<string> DaySessions(string day, IEnumerable<string> lines, List<AppDef> apps)
        {
            List<string> outp = new List<string>();
            long prev = 0, st = 0, en = 0, csec = 0, pend = 0;
            int cur = 0;
            Dictionary<string, string> nc = new Dictionary<string, string>();
            foreach (string raw in lines)
            {
                string line = raw.TrimEnd('\r');
                int i1 = line.IndexOf(' ');
                if (i1 <= 0) continue;
                int i2 = line.IndexOf(' ', i1 + 1);
                if (i2 < 0) continue;
                long ts, idle;
                if (!long.TryParse(line.Substring(0, i1), NumberStyles.Integer, CultureInfo.InvariantCulture, out ts)) continue;
                if (!long.TryParse(line.Substring(i1 + 1, i2 - i1 - 1), NumberStyles.Integer, CultureInfo.InvariantCulture, out idle)) continue;
                string app = line.Substring(i2 + 1);
                string site = "";
                int tab = app.IndexOf('\t');
                if (tab >= 0) { site = app.Substring(tab + 1).ToLowerInvariant(); app = app.Substring(0, tab); }
                long w = ts - prev;
                if (w <= 0 || w > 10) w = 5;
                long pt = prev;
                prev = ts;
                if (app == "loginwindow" || app == "ScreenSaverEngine") continue;
                string an;
                if (!nc.TryGetValue(app, out an)) { an = Norm(app); nc[app] = an; }
                int hit = 0;
                for (int i = 0; i < apps.Count && hit == 0; i++)
                {
                    foreach (string x in apps[i].Alts)
                    {
                        if (x.Length > 0 && x[0] == '@') { if (x == site) { hit = i + 1; break; } }
                        else if (an.IndexOf(x, StringComparison.Ordinal) >= 0) { hit = i + 1; break; }
                    }
                }
                if (cur > 0 && ts - en > Gap) Flush(day, apps, ref cur, st, en, ref csec, ref pend, outp);
                if (hit > 0)
                {
                    if (idle > Thr) { pend = 0; continue; }
                    if (cur > 0 && cur != hit)
                    {
                        csec += pend;
                        if (pt > en) en = pt;
                        Flush(day, apps, ref cur, st, en, ref csec, ref pend, outp);
                    }
                    if (cur == 0) { cur = hit; st = ts; csec = 0; pend = 0; }
                    csec += pend + w;
                    pend = 0;
                    en = ts;
                }
                else if (cur > 0)
                {
                    pend += w;
                }
            }
            Flush(day, apps, ref cur, st, en, ref csec, ref pend, outp);
            return outp;
        }

        static void Flush(string day, List<AppDef> apps, ref int cur, long st, long en, ref long csec, ref long pend, List<string> outp)
        {
            if (cur > 0 && csec >= 60)
                outp.Add(day + "\t" + apps[cur - 1].Id + "\t" + st + "\t" + en + "\t" + csec);
            cur = 0; csec = 0; pend = 0;
        }

        static IEnumerable<string> ReadLines(string path)
        {
            List<string> r = new List<string>();
            Stream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            try
            {
                Stream s = fs;
                if (path.EndsWith(".gz", StringComparison.OrdinalIgnoreCase)) s = new GZipStream(fs, CompressionMode.Decompress);
                using (StreamReader sr = new StreamReader(s, new UTF8Encoding(false)))
                {
                    string l;
                    while ((l = sr.ReadLine()) != null) r.Add(l);
                }
            }
            finally { fs.Dispose(); }
            return r;
        }

        // logs + apps.conf -> sessions -> data.js (the page reads it)
        public static void Build(string dir)
        {
            lock (BuildLock) { BuildLocked(dir); }
        }

        static void BuildLocked(string dir)
        {
            string logDir = System.IO.Path.Combine(dir, "log");
            string cacheDir = System.IO.Path.Combine(dir, "cache");
            string conf = System.IO.Path.Combine(dir, "apps.conf");
            Directory.CreateDirectory(logDir);
            Directory.CreateDirectory(cacheDir);
            if (!File.Exists(conf)) File.WriteAllText(conf, DefaultConf, new UTF8Encoding(false));
            List<AppDef> apps = ReadConf(conf);
            DateTime confTime = File.GetLastWriteTimeUtc(conf);
            string today = DateTime.Now.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

            Dictionary<string, string> days = new Dictionary<string, string>();   // day -> log file (plain beats .gz)
            foreach (string f in Directory.GetFiles(logDir))
            {
                string b = System.IO.Path.GetFileName(f);
                int k = b.IndexOf(".log", StringComparison.Ordinal);
                if (k <= 0) continue;
                string d = b.Substring(0, k);
                string rest = b.Substring(k);
                if (rest != ".log" && rest != ".log.gz") continue;
                string have;
                if (!days.TryGetValue(d, out have) || rest == ".log") days[d] = f;
            }
            foreach (KeyValuePair<string, string> kv in days)
            {
                string cache = System.IO.Path.Combine(cacheDir, kv.Key + ".tsv");
                bool need = kv.Key == today || !File.Exists(cache)
                    || File.GetLastWriteTimeUtc(cache) < confTime
                    || File.GetLastWriteTimeUtc(cache) < File.GetLastWriteTimeUtc(kv.Value);
                if (!need) continue;
                List<string> res = DaySessions(kv.Key, ReadLines(kv.Value), apps);
                string tmp = cache + ".tmp";
                File.WriteAllText(tmp, res.Count == 0 ? "" : string.Join("\n", res.ToArray()) + "\n", new UTF8Encoding(false));
                Replace(tmp, cache);
            }

            // compress old raw logs, the session cache stays
            foreach (string f in Directory.GetFiles(logDir, "*.log"))
            {
                try
                {
                    if ((DateTime.Now - File.GetLastWriteTime(f)).TotalDays <= 7) continue;
                    using (FileStream src = File.OpenRead(f))
                    using (FileStream dst = File.Create(f + ".gz"))
                    using (GZipStream gz = new GZipStream(dst, CompressionMode.Compress))
                    {
                        byte[] buf = new byte[65536];
                        int n;
                        while ((n = src.Read(buf, 0, buf.Length)) > 0) gz.Write(buf, 0, n);
                    }
                    File.Delete(f);
                }
                catch (Exception) { }
            }

            StringBuilder sb = new StringBuilder();
            sb.Append("window.WT={generated:" + Unix() + ",perm:\"\",apps:[");
            for (int i = 0; i < apps.Count; i++)
            {
                AppDef a = apps[i];
                if (i > 0) sb.Append(",");
                sb.Append("{\"id\":\"" + Jesc(a.Id) + "\",\"label\":\"" + Jesc(a.Label) + "\",\"match\":\"" + Jesc(a.Match)
                    + "\",\"color\":\"" + Jesc(a.Color) + "\",\"icon\":\"" + Jesc(a.Icon) + "\"}");
            }
            sb.Append("],sessions:[");
            bool first = true;
            List<string> tsvs = new List<string>(Directory.GetFiles(cacheDir, "*.tsv"));
            tsvs.Sort(StringComparer.Ordinal);
            foreach (string f in tsvs)
            {
                foreach (string l in File.ReadAllLines(f))
                {
                    string[] c = l.Split('\t');
                    if (c.Length < 5) continue;
                    if (!first) sb.Append(",");
                    first = false;
                    sb.Append("[\"" + c[0] + "\",\"" + Jesc(c[1]) + "\"," + c[2] + "," + c[3] + "," + c[4] + "]");
                }
            }
            sb.Append("]};\n");
            string target = System.IO.Path.Combine(dir, "data.js");
            string tmpJs = target + ".tmp";
            File.WriteAllText(tmpJs, sb.ToString(), new UTF8Encoding(false));
            Replace(tmpJs, target);
        }

        static void Replace(string tmp, string target)
        {
            if (File.Exists(target)) File.Copy(tmp, target, true);
            else File.Move(tmp, target);
            if (File.Exists(tmp)) File.Delete(tmp);
        }

        // "https://www.YouTube.com:443/watch?v=1" or "youtube.com/watch" -> "youtube.com"
        public static string HostOf(string url)
        {
            if (string.IsNullOrEmpty(url)) return "";
            string h = url.Trim();
            int k = h.IndexOf("://", StringComparison.Ordinal);
            if (k >= 0) h = h.Substring(k + 3);
            int at = h.IndexOfAny(new char[] { '/', '?', '#' });
            if (at >= 0) h = h.Substring(0, at);
            int ua = h.LastIndexOf('@');
            if (ua >= 0) h = h.Substring(ua + 1);
            int colon = h.IndexOf(':');
            if (colon >= 0) h = h.Substring(0, colon);
            h = h.ToLowerInvariant();
            if (h.StartsWith("www.", StringComparison.Ordinal)) h = h.Substring(4);
            return h;
        }

        public static string MatchSite(string host, List<string> domains)
        {
            if (string.IsNullOrEmpty(host)) return null;
            foreach (string d in domains)
                if (host == d || host.EndsWith("." + d, StringComparison.Ordinal)) return d;
            return null;
        }
    }

    public class Agent
    {
        public string Dir;
        public IShell Shell;
        public int Port = 47831;
        public int IntervalMs = 5000;
        public int BuildEvery = 6;     // builds data.js every 6th tick (30 s)
        public string Token;
        public int ActivePort;

        Dictionary<string, string> exeMap = new Dictionary<string, string>();   // normalised app name -> exe path
        readonly object mapLock = new object();
        List<string> sites = new List<string>();
        TcpListener listener;

        public void Start()
        {
            Directory.CreateDirectory(System.IO.Path.Combine(Dir, "log"));
            Directory.CreateDirectory(System.IO.Path.Combine(Dir, "cache"));
            Directory.CreateDirectory(System.IO.Path.Combine(Dir, "icons"));
            byte[] b = new byte[16];
            RandomNumberGenerator rng = RandomNumberGenerator.Create();
            rng.GetBytes(b);
            StringBuilder t = new StringBuilder();
            foreach (byte x in b) t.Append(x.ToString("x2"));
            Token = t.ToString();
            LoadMap();
            StartServer();
            Thread lt = new Thread(LogLoop);
            lt.IsBackground = true;
            lt.Start();
        }

        // ---- logger ----

        void LogLoop()
        {
            int n = 0;
            while (true)
            {
                try { Tick(n); } catch (Exception) { }
                n++;
                Thread.Sleep(IntervalMs);
            }
        }

        public void Tick(int n)
        {
            long now = Core.Unix();
            string day = DateTime.Now.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            Fg fg = null;
            try { fg = Shell.Foreground(); } catch (Exception) { }
            string app = (fg != null && !string.IsNullOrEmpty(fg.Name)) ? fg.Name : "?";
            app = Regex.Replace(app, "[\t\r\n]+", " ");
            int idle = 0;
            try { idle = Shell.IdleSeconds(); } catch (Exception) { }
            Remember(fg, app);

            if (n % 6 == 0)
            {
                try { sites = Core.SiteDomains(System.IO.Path.Combine(Dir, "apps.conf")); } catch (Exception) { }
            }
            string site = null;
            if (sites.Count > 0 && fg != null && IsBrowser(fg))
            {
                string url = null;
                try { url = UrlWithTimeout(fg); } catch (Exception) { }
                site = Core.MatchSite(Core.HostOf(url), sites);
            }

            string line = now + " " + idle + " " + app + (site != null ? "\t@" + site : "") + "\n";
            File.AppendAllText(System.IO.Path.Combine(System.IO.Path.Combine(Dir, "log"), day + ".log"), line, new UTF8Encoding(false));

            if (n % BuildEvery == 0)
            {
                ThreadPool.QueueUserWorkItem(delegate(object o)
                {
                    try { Core.Build(Dir); } catch (Exception) { }
                });
            }
        }

        static readonly string[] Browsers = new string[] { "chrome", "msedge", "brave", "vivaldi", "opera", "firefox", "chromium", "arc", "iexplore" };

        static bool IsBrowser(Fg fg)
        {
            if (string.IsNullOrEmpty(fg.Exe)) return false;
            string b = System.IO.Path.GetFileNameWithoutExtension(fg.Exe).ToLowerInvariant();
            foreach (string x in Browsers) if (b == x) return true;
            return false;
        }

        string UrlWithTimeout(Fg fg)
        {
            // private windows are never read
            string title = (fg.Title ?? "").ToLowerInvariant();
            if (title.Contains("incognito") || title.Contains("inprivate") || title.Contains("private browsing")) return null;
            string result = null;
            Thread th = new Thread(delegate() { try { result = Shell.UrlOf(fg); } catch (Exception) { } });
            th.IsBackground = true;
            th.Start();
            if (!th.Join(2500)) return null;   // a hung browser must not stop the logger
            return result;
        }

        void Remember(Fg fg, string app)
        {
            if (fg == null || string.IsNullOrEmpty(fg.Exe)) return;
            string key = Core.Norm(app);
            if (key.Length < 3) return;
            lock (mapLock)
            {
                string have;
                if (exeMap.TryGetValue(key, out have) && have == fg.Exe) return;
                exeMap[key] = fg.Exe;
                try
                {
                    List<string> l = new List<string>();
                    foreach (KeyValuePair<string, string> kv in exeMap) l.Add(kv.Key + "\t" + kv.Value);
                    File.WriteAllText(System.IO.Path.Combine(Dir, "exe-map.tsv"), string.Join("\n", l.ToArray()) + "\n", new UTF8Encoding(false));
                }
                catch (Exception) { }
            }
        }

        void LoadMap()
        {
            string f = System.IO.Path.Combine(Dir, "exe-map.tsv");
            if (!File.Exists(f)) return;
            foreach (string l in File.ReadAllLines(f))
            {
                string[] c = l.Split('\t');
                if (c.Length == 2 && c[0].Length > 0) exeMap[c[0]] = c[1];
            }
        }

        // ---- local web server (127.0.0.1 only): serves the page and takes the "+" / rename / colour requests ----

        void StartServer()
        {
            for (int p = Port; p < Port + 10; p++)
            {
                try
                {
                    TcpListener l = new TcpListener(IPAddress.Loopback, p);
                    l.Start();
                    listener = l;
                    ActivePort = p;
                    break;
                }
                catch (SocketException) { }
            }
            if (listener == null) return;
            File.WriteAllText(System.IO.Path.Combine(Dir, "port"), ActivePort.ToString(CultureInfo.InvariantCulture), new UTF8Encoding(false));
            Thread st = new Thread(ServeLoop);
            st.IsBackground = true;
            st.Start();
        }

        void ServeLoop()
        {
            while (true)
            {
                try
                {
                    TcpClient c = listener.AcceptTcpClient();
                    ThreadPool.QueueUserWorkItem(delegate(object o) { Handle((TcpClient)o); }, c);
                }
                catch (Exception) { Thread.Sleep(200); }
            }
        }

        static int HeaderEnd(byte[] b, int len)
        {
            for (int i = 0; i + 3 < len; i++)
                if (b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10) return i;
            return -1;
        }

        void Handle(TcpClient c)
        {
            try
            {
                using (c)
                {
                    c.ReceiveTimeout = 5000;
                    c.SendTimeout = 5000;
                    NetworkStream s = c.GetStream();
                    byte[] buf = new byte[65536];
                    int len = 0, hend = -1;
                    while (hend < 0)
                    {
                        if (len >= buf.Length) { Reply(s, 431, "text/plain", Encoding.UTF8.GetBytes("headers too large")); return; }
                        int r = s.Read(buf, len, buf.Length - len);
                        if (r <= 0) return;
                        len += r;
                        hend = HeaderEnd(buf, len);
                    }
                    string[] lines = Encoding.ASCII.GetString(buf, 0, hend).Split(new string[] { "\r\n" }, StringSplitOptions.None);
                    string[] rl = lines[0].Split(' ');
                    if (rl.Length < 2) return;
                    string method = rl[0];
                    string target = rl[1];
                    Dictionary<string, string> h = new Dictionary<string, string>();
                    for (int i = 1; i < lines.Length; i++)
                    {
                        int k = lines[i].IndexOf(':');
                        if (k > 0) h[lines[i].Substring(0, k).Trim().ToLowerInvariant()] = lines[i].Substring(k + 1).Trim();
                    }
                    // DNS-rebinding guard: only our own address is accepted as Host
                    string host;
                    h.TryGetValue("host", out host);
                    string p1 = "127.0.0.1:" + ActivePort, p2 = "localhost:" + ActivePort;
                    if (host != p1 && host != p2) { Reply(s, 403, "text/plain", Encoding.UTF8.GetBytes("forbidden")); return; }

                    int clen = 0;
                    string cl;
                    if (h.TryGetValue("content-length", out cl)) int.TryParse(cl, out clen);
                    if (clen < 0 || clen > 262144) { Reply(s, 413, "text/plain", Encoding.UTF8.GetBytes("too large")); return; }
                    byte[] body = new byte[clen];
                    int have = Math.Min(clen, len - (hend + 4));
                    if (have > 0) Array.Copy(buf, hend + 4, body, 0, have);
                    while (have < clen)
                    {
                        int r = s.Read(body, have, clen - have);
                        if (r <= 0) return;
                        have += r;
                    }

                    string path = target, query = "";
                    int q = target.IndexOf('?');
                    if (q >= 0) { path = target.Substring(0, q); query = target.Substring(q + 1); }

                    if (method == "GET") Get(s, path);
                    else if (method == "POST" && path == "/api")
                    {
                        string tok;
                        if (!h.TryGetValue("x-wt-token", out tok) || tok != Token) { Reply(s, 403, "text/plain", Encoding.UTF8.GetBytes("forbidden")); return; }
                        string json = Api(query, Encoding.UTF8.GetString(body));
                        Reply(s, 200, "application/json; charset=utf-8", Encoding.UTF8.GetBytes(json));
                    }
                    else Reply(s, 404, "text/plain", Encoding.UTF8.GetBytes("not found"));
                }
            }
            catch (Exception) { }
        }

        void Get(NetworkStream s, string path)
        {
            if (path == "/ping") { Reply(s, 200, "text/plain", Encoding.UTF8.GetBytes("ok")); return; }
            if (path == "/" || path == "/index.html")
            {
                string f = System.IO.Path.Combine(Dir, "index.html");
                if (!File.Exists(f)) { Reply(s, 404, "text/plain", Encoding.UTF8.GetBytes("index.html missing")); return; }
                string html = File.ReadAllText(f, Encoding.UTF8);
                int k = html.IndexOf("</head>", StringComparison.Ordinal);
                string inject = "<script>window.__WT_TOKEN=\"" + Token + "\";</script>";
                html = k >= 0 ? html.Substring(0, k) + inject + html.Substring(k) : inject + html;
                Reply(s, 200, "text/html; charset=utf-8", Encoding.UTF8.GetBytes(html));
                return;
            }
            if (path == "/data.js")
            {
                string f = System.IO.Path.Combine(Dir, "data.js");
                if (!File.Exists(f)) { Core.Build(Dir); }
                Reply(s, 200, "application/javascript; charset=utf-8", File.ReadAllBytes(f));
                return;
            }
            if (path == "/favicon.png")
            {
                string f = System.IO.Path.Combine(Dir, "icon.png");
                if (File.Exists(f)) { Reply(s, 200, "image/png", File.ReadAllBytes(f)); return; }
            }
            Match m = Regex.Match(path, @"^/icons/([A-Za-z0-9_.-]+\.png)$");
            if (m.Success)
            {
                string f = System.IO.Path.Combine(System.IO.Path.Combine(Dir, "icons"), m.Groups[1].Value);
                if (File.Exists(f)) { Reply(s, 200, "image/png", File.ReadAllBytes(f)); return; }
            }
            Reply(s, 404, "text/plain", Encoding.UTF8.GetBytes("not found"));
        }

        static void Reply(NetworkStream s, int code, string type, byte[] body)
        {
            string status = code == 200 ? "OK" : code == 403 ? "Forbidden" : code == 404 ? "Not Found" : "Error";
            string head = "HTTP/1.1 " + code + " " + status + "\r\nContent-Type: " + type + "\r\nContent-Length: " + body.Length
                + "\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
                + "Content-Security-Policy: default-src 'self' 'unsafe-inline' data:; connect-src 'self'\r\nConnection: close\r\n\r\n";
            byte[] hb = Encoding.ASCII.GetBytes(head);
            s.Write(hb, 0, hb.Length);
            s.Write(body, 0, body.Length);
            s.Flush();
        }

        // ---- API: the page's "bridge" calls land here ----

        static string QueryValue(string query, string key)
        {
            foreach (string part in query.Split('&'))
            {
                int k = part.IndexOf('=');
                if (k > 0 && part.Substring(0, k) == key) return part.Substring(k + 1);
            }
            return "";
        }

        public string Api(string query, string body)
        {
            string type = QueryValue(query, "type");
            if (type == "saveConf")
            {
                string text = body.Replace("\r", "");
                File.WriteAllText(System.IO.Path.Combine(Dir, "apps.conf"), text, new UTF8Encoding(false));
                Core.Build(Dir);
                return "{\"call\":\"wtReload\"}";
            }
            if (type == "pickApp") return PickApp();
            if (type == "findIcons") return FindIcons(body);
            if (type == "siteIcons") return SiteIcons(body);
            return "{}";
        }

        string PickApp()
        {
            if (Shell == null) return "{}";
            PickedApp pa = null;
            Thread t = new Thread(delegate() { try { pa = Shell.PickApp(Dir); } catch (Exception) { } });
            try { t.SetApartmentState(ApartmentState.STA); } catch (Exception) { }   // file dialogs need it (Windows)
            t.Start();
            t.Join(600000);
            if (pa == null) return "{}";
            string arg = "{\"label\":\"" + Core.Esc(pa.Label) + "\",\"match\":\"" + Core.Esc(pa.Match) + "\"";
            if (pa.Icon != null) arg += ",\"icon\":\"" + Core.Esc(pa.Icon.Path) + "\",\"color\":\"" + Core.Esc(pa.Icon.Color) + "\"";
            return "{\"call\":\"wtPicked\",\"arg\":" + arg + "}}";
        }

        // body: one app per line, "id<TAB>name~name~name"; we look the app up among the programs seen in the foreground
        string FindIcons(string body)
        {
            if (Shell == null) return "{}";
            StringBuilder sb = new StringBuilder();
            foreach (string line in body.Split('\n'))
            {
                string[] c = line.TrimEnd('\r').Split('\t');
                if (c.Length < 2 || c[0] == "") continue;
                List<string> wanted = new List<string>();
                foreach (string n in c[1].Split('~')) { string w = Core.Norm(n); if (w.Length >= 3) wanted.Add(w); }
                string bestKey = null, bestExe = null;
                lock (mapLock)
                {
                    foreach (KeyValuePair<string, string> kv in exeMap)
                    {
                        bool hit = false;
                        foreach (string w in wanted) if (kv.Key.Contains(w) || w.Contains(kv.Key)) hit = true;
                        if (hit && (bestKey == null || kv.Key.Length < bestKey.Length)) { bestKey = kv.Key; bestExe = kv.Value; }
                    }
                }
                if (bestExe == null) continue;
                IconInfo ic = null;
                try { ic = Shell.IconFromExe(bestExe, Dir, bestKey); } catch (Exception) { }
                if (ic == null) continue;
                if (sb.Length > 0) sb.Append(",");
                sb.Append("\"" + Core.Esc(c[0]) + "\":{\"icon\":\"" + Core.Esc(ic.Path) + "\",\"color\":\"" + Core.Esc(ic.Color) + "\"}");
            }
            if (sb.Length == 0) return "{}";
            return "{\"call\":\"wtIcons\",\"arg\":{" + sb.ToString() + "}}";
        }

        // body: one site per line, "id<TAB>domain"; downloads the site's own icon
        string SiteIcons(string body)
        {
            if (Shell == null) return "{}";
            try { ServicePointManager.SecurityProtocol = ServicePointManager.SecurityProtocol | (SecurityProtocolType)3072; } catch (Exception) { }
            StringBuilder sb = new StringBuilder();
            foreach (string line in body.Split('\n'))
            {
                string[] c = line.TrimEnd('\r').Split('\t');
                if (c.Length < 2 || c[0] == "" || !Regex.IsMatch(c[1], @"^[a-z0-9.-]+$")) continue;
                IconInfo ic = null;
                try { ic = FaviconFor(c[1]); } catch (Exception) { }
                if (ic == null) continue;
                if (sb.Length > 0) sb.Append(",");
                sb.Append("\"" + Core.Esc(c[0]) + "\":{\"icon\":\"" + Core.Esc(ic.Path) + "\",\"color\":\"" + Core.Esc(ic.Color) + "\"}");
            }
            if (sb.Length == 0) return "{}";
            return "{\"call\":\"wtIcons\",\"arg\":{" + sb.ToString() + "}}";
        }

        public Func<string, byte[]> Fetch = FetchHttps;

        static byte[] FetchHttps(string url)
        {
            Uri u;
            if (!Uri.TryCreate(url, UriKind.Absolute, out u) || u.Scheme != "https") return null;
            HttpWebRequest rq = (HttpWebRequest)WebRequest.Create(u);
            rq.Timeout = 6000;
            rq.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) WorkTracker";
            using (HttpWebResponse rs = (HttpWebResponse)rq.GetResponse())
            using (Stream st = rs.GetResponseStream())
            using (MemoryStream ms = new MemoryStream())
            {
                byte[] b = new byte[16384];
                int n;
                while ((n = st.Read(b, 0, b.Length)) > 0 && ms.Length < 2000000) ms.Write(b, 0, n);
                return ms.ToArray();
            }
        }

        static string Attr(string name, string tag)
        {
            Match m = Regex.Match(tag, name + "\\s*=\\s*[\"']([^\"']+)[\"']", RegexOptions.IgnoreCase);
            return m.Success ? m.Groups[1].Value : null;
        }

        // icons a page declares in <link rel="...icon...">, touch icons first (they are bigger)
        public static List<string> DeclaredIcons(string html, Uri baseUri)
        {
            List<string> touch = new List<string>(), plain = new List<string>();
            foreach (Match m in Regex.Matches(html, "<link\\b[^>]*>", RegexOptions.IgnoreCase))
            {
                string rel = Attr("rel", m.Value);
                string href = Attr("href", m.Value);
                if (rel == null || href == null) continue;
                Uri u;
                if (!Uri.TryCreate(baseUri, href, out u)) continue;
                rel = rel.ToLowerInvariant();
                if (rel.Contains("apple-touch-icon")) touch.Add(u.AbsoluteUri);
                else if (rel.Contains("icon")) plain.Add(u.AbsoluteUri);
            }
            touch.AddRange(plain);
            return touch;
        }

        IconInfo FaviconFor(string domain)
        {
            Uri home = new Uri("https://" + domain + "/");
            List<string> cand = new List<string>();
            try
            {
                byte[] page = Fetch(home.AbsoluteUri);
                if (page != null)
                {
                    int n = Math.Min(page.Length, 200000);
                    cand.AddRange(DeclaredIcons(Encoding.UTF8.GetString(page, 0, n), home));
                }
            }
            catch (Exception) { }
            cand.Add("https://" + domain + "/favicon.ico");
            int tried = 0;
            foreach (string u in cand)
            {
                if (tried++ >= 5) break;
                try
                {
                    byte[] d = Fetch(u);
                    if (d == null || d.Length < 16) continue;
                    IconInfo ic = Shell.IconFromImage(d, Dir, "site:" + domain);
                    if (ic != null) return ic;
                }
                catch (Exception) { }
            }
            return null;
        }
    }
}
