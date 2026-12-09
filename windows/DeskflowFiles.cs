// deskflow-files — Windows receiver
//
// Watches Ctrl+V in Windows Explorer. When the Mac copied files more recently
// than anything was copied on this PC, it downloads those files from the Mac
// agent, puts them on the Windows clipboard and lets the paste go through.
// Every other Ctrl+V passes through untouched.
//
// Security: mutual TLS. The receiver authenticates with its own certificate
// (created by install.ps1 in the current user's Windows certificate store, key
// not exportable) and accepts the Mac only if its certificate matches the pinned
// SHA-256 fingerprint.
//
// Written for C# 5 so it builds with the csc.exe that ships with Windows
// (.NET Framework 4.x), no SDK needed. See install.ps1.

using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

namespace DeskflowFiles
{
    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            bool createdNew;
            bool test = Environment.GetCommandLineArgs().Length > 1 && Environment.GetCommandLineArgs()[1] == "--test";
            using (var mutex = new Mutex(true, test ? "deskflow-files-receiver-test" : "deskflow-files-receiver", out createdNew))
            {
                if (!createdNew) return;
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Config cfg;
                try
                {
                    cfg = Config.Load();
                }
                catch (Exception ex)
                {
                    MessageBox.Show(ex.Message, "deskflow-files", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return;
                }
                if (Environment.GetCommandLineArgs().Length > 1 && Environment.GetCommandLineArgs()[1] == "--test")
                {
                    Environment.Exit(Receiver.SelfTest(cfg));
                }
                Application.Run(new Receiver(cfg));
            }
        }
    }

    internal sealed class Config
    {
        public string Server;          // host:port of the Mac agent
        public string ServerFingerprint;   // SHA-256 of the Mac agent certificate, hex
        public string ClientThumbprint;    // our certificate in CurrentUser\My
        public long MaxTotalBytes = 4L * 1024 * 1024 * 1024;
        public bool AllApps;           // false = only Explorer windows and the desktop

        public static string Dir
        {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "deskflow-files"); }
        }

        public static Config Load()
        {
            string path = Path.Combine(Dir, "config.ini");
            if (!File.Exists(path)) throw new Exception("Config not found: " + path + "\nRun install.ps1 first.");
            var cfg = new Config();
            foreach (string raw in File.ReadAllLines(path))
            {
                string line = raw.Trim();
                if (line.Length == 0 || line.StartsWith("#") || line.StartsWith(";")) continue;
                int eq = line.IndexOf('=');
                if (eq <= 0) continue;
                string key = line.Substring(0, eq).Trim().ToLowerInvariant();
                string value = line.Substring(eq + 1).Trim();
                if (key == "server") cfg.Server = value;
                else if (key == "serverfingerprint") cfg.ServerFingerprint = value.Replace(":", "").ToLowerInvariant();
                else if (key == "clientthumbprint") cfg.ClientThumbprint = value;
                else if (key == "maxtotalmb") cfg.MaxTotalBytes = long.Parse(value) * 1024 * 1024;
                else if (key == "allapps") cfg.AllApps = value == "1" || value.ToLowerInvariant() == "true";
            }
            if (string.IsNullOrEmpty(cfg.Server)) throw new Exception("'server' missing in " + path);
            if (string.IsNullOrEmpty(cfg.ServerFingerprint) || cfg.ServerFingerprint.Length != 64) throw new Exception("'serverFingerprint' missing or invalid in " + path);
            if (string.IsNullOrEmpty(cfg.ClientThumbprint)) throw new Exception("'clientThumbprint' missing in " + path + "\nRun install.ps1 again.");
            if (cfg.Server.IndexOf(':') < 0) cfg.Server += ":24801";
            return cfg;
        }
    }

    internal static class Log
    {
        private static readonly object Gate = new object();

        public static void Write(string message)
        {
            try
            {
                lock (Gate)
                {
                    string path = Path.Combine(Config.Dir, "receiver.log");
                    var info = new FileInfo(path);
                    if (info.Exists && info.Length > 1024 * 1024) File.Delete(path);
                    File.AppendAllText(path, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + " " + message + Environment.NewLine);
                }
            }
            catch
            {
                // logging must never break the paste
            }
        }
    }

    /// <summary>Minimal JSON reader, enough for the agent's responses.</summary>
    internal static class Json
    {
        public static object Parse(string text)
        {
            int i = 0;
            object value = ReadValue(text, ref i);
            return value;
        }

        private static void SkipWs(string s, ref int i)
        {
            while (i < s.Length && char.IsWhiteSpace(s[i])) i++;
        }

        private static object ReadValue(string s, ref int i)
        {
            SkipWs(s, ref i);
            if (i >= s.Length) throw new FormatException("unexpected end of JSON");
            char c = s[i];
            if (c == '{')
            {
                var obj = new Dictionary<string, object>();
                i++;
                SkipWs(s, ref i);
                if (s[i] == '}') { i++; return obj; }
                while (true)
                {
                    SkipWs(s, ref i);
                    string key = ReadString(s, ref i);
                    SkipWs(s, ref i);
                    if (s[i] != ':') throw new FormatException("expected ':'");
                    i++;
                    obj[key] = ReadValue(s, ref i);
                    SkipWs(s, ref i);
                    if (s[i] == ',') { i++; continue; }
                    if (s[i] == '}') { i++; return obj; }
                    throw new FormatException("expected ',' or '}'");
                }
            }
            if (c == '[')
            {
                var list = new List<object>();
                i++;
                SkipWs(s, ref i);
                if (s[i] == ']') { i++; return list; }
                while (true)
                {
                    list.Add(ReadValue(s, ref i));
                    SkipWs(s, ref i);
                    if (s[i] == ',') { i++; continue; }
                    if (s[i] == ']') { i++; return list; }
                    throw new FormatException("expected ',' or ']'");
                }
            }
            if (c == '"') return ReadString(s, ref i);
            if (s.Substring(i).StartsWith("true")) { i += 4; return true; }
            if (s.Substring(i).StartsWith("false")) { i += 5; return false; }
            if (s.Substring(i).StartsWith("null")) { i += 4; return null; }
            int start = i;
            while (i < s.Length && "+-0123456789.eE".IndexOf(s[i]) >= 0) i++;
            return double.Parse(s.Substring(start, i - start), System.Globalization.CultureInfo.InvariantCulture);
        }

        private static string ReadString(string s, ref int i)
        {
            if (s[i] != '"') throw new FormatException("expected string");
            i++;
            var sb = new StringBuilder();
            while (s[i] != '"')
            {
                char c = s[i++];
                if (c != '\\') { sb.Append(c); continue; }
                char e = s[i++];
                switch (e)
                {
                    case 'n': sb.Append('\n'); break;
                    case 't': sb.Append('\t'); break;
                    case 'r': sb.Append('\r'); break;
                    case 'b': sb.Append('\b'); break;
                    case 'f': sb.Append('\f'); break;
                    case 'u':
                        sb.Append((char)Convert.ToInt32(s.Substring(i, 4), 16));
                        i += 4;
                        break;
                    default: sb.Append(e); break;
                }
            }
            i++;
            return sb.ToString();
        }
    }

    internal static class Native
    {
        public const int WH_KEYBOARD_LL = 13;
        public const int WM_KEYDOWN = 0x0100;
        public const int WM_KEYUP = 0x0101;
        public const int WM_SYSKEYDOWN = 0x0104;
        public const int WM_SYSKEYUP = 0x0105;
        public const int WM_CLIPBOARDUPDATE = 0x031D;
        public const int VK_V = 0x56;
        public const int VK_CONTROL = 0x11;
        public const int VK_MENU = 0x12;
        public const int VK_LWIN = 0x5B;
        public const int VK_RWIN = 0x5C;
        public const int VK_SHIFT = 0x10;
        public const uint INPUT_KEYBOARD = 1;
        public const uint KEYEVENTF_KEYUP = 0x0002;

        public delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);

        [StructLayout(LayoutKind.Sequential)]
        public struct KBDLLHOOKSTRUCT
        {
            public uint vkCode;
            public uint scanCode;
            public uint flags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct KEYBDINPUT
        {
            public ushort wVk;
            public ushort wScan;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MOUSEINPUT
        {
            public int dx;
            public int dy;
            public uint mouseData;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Explicit)]
        public struct InputUnion
        {
            [FieldOffset(0)] public MOUSEINPUT mi;
            [FieldOffset(0)] public KEYBDINPUT ki;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct INPUT
        {
            public uint type;
            public InputUnion u;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT
        {
            public int Left, Top, Right, Bottom;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct GUITHREADINFO
        {
            public int cbSize;
            public int flags;
            public IntPtr hwndActive;
            public IntPtr hwndFocus;
            public IntPtr hwndCapture;
            public IntPtr hwndMenuOwner;
            public IntPtr hwndMoveSize;
            public IntPtr hwndCaret;
            public RECT rcCaret;
        }

        [DllImport("user32.dll", SetLastError = true)]
        public static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc lpfn, IntPtr hMod, uint dwThreadId);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool UnhookWindowsHookEx(IntPtr hhk);

        [DllImport("user32.dll")]
        public static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr GetModuleHandle(string lpModuleName);

        [DllImport("user32.dll")]
        public static extern short GetAsyncKeyState(int vKey);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        public static extern bool GetGUIThreadInfo(uint idThread, ref GUITHREADINFO lpgui);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool AddClipboardFormatListener(IntPtr hwnd);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool RemoveClipboardFormatListener(IntPtr hwnd);

        [DllImport("user32.dll")]
        public static extern IntPtr GetClipboardOwner();

        public static string ClassOf(IntPtr hwnd)
        {
            if (hwnd == IntPtr.Zero) return "";
            var sb = new StringBuilder(256);
            GetClassName(hwnd, sb, sb.Capacity);
            return sb.ToString();
        }

        public static bool IsDown(int vk)
        {
            return (GetAsyncKeyState(vk) & 0x8000) != 0;
        }
    }

    /// <summary>Hidden window that receives WM_CLIPBOARDUPDATE.</summary>
    internal sealed class ClipboardWindow : NativeWindow, IDisposable
    {
        public event Action Changed;

        public ClipboardWindow()
        {
            CreateHandle(new CreateParams());
            Native.AddClipboardFormatListener(Handle);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == Native.WM_CLIPBOARDUPDATE)
            {
                var handler = Changed;
                if (handler != null) handler();
            }
            base.WndProc(ref m);
        }

        public void Dispose()
        {
            Native.RemoveClipboardFormatListener(Handle);
            DestroyHandle();
        }
    }

    internal sealed class Receiver : ApplicationContext
    {
        private static readonly IntPtr Marker = new IntPtr(0x0DF11E5);   // tags our own injected keys

        private readonly Config cfg;
        private readonly NotifyIcon tray;
        private readonly ClipboardWindow clipWindow;
        private readonly Control ui;                 // marshals work back to the STA UI thread
        private readonly Native.LowLevelKeyboardProc hookProc;   // kept alive: the hook holds a raw pointer
        private readonly IntPtr hook;
        private readonly Stopwatch clock = Stopwatch.StartNew();
        private readonly int ownPid = Process.GetCurrentProcess().Id;

        private double lastLocalChange = -1e9;       // seconds on `clock` when something was copied on this PC
        private int consumedId = -1;                 // Mac snapshot already on the Windows clipboard
        private bool clipboardIsOurs;                // nothing local copied since we set it
        private volatile bool busy;
        private bool swallowVUp;

        private readonly Tls tls;

        public Receiver(Config cfg)
        {
            this.cfg = cfg;
            tls = new Tls(cfg);
            ui = new Control();
            ui.CreateControl();
            var unused = ui.Handle;

            tray = new NotifyIcon();
            tray.Icon = SystemIcons.Application;
            tray.Text = "deskflow-files: " + cfg.Server;
            var menu = new ContextMenuStrip();
            menu.Items.Add("Abrir log", null, delegate { OpenLog(); });
            menu.Items.Add("Sair", null, delegate { ExitThread(); });
            tray.ContextMenuStrip = menu;
            tray.Visible = true;

            clipWindow = new ClipboardWindow();
            clipWindow.Changed += OnClipboardChanged;

            hookProc = HookCallback;
            using (var module = Process.GetCurrentProcess().MainModule)
            {
                hook = Native.SetWindowsHookEx(Native.WH_KEYBOARD_LL, hookProc, Native.GetModuleHandle(module.ModuleName), 0);
            }
            if (hook == IntPtr.Zero) Log.Write("SetWindowsHookEx failed: " + Marshal.GetLastWin32Error());

            CleanupOldDownloads();
            Log.Write("started, server=" + cfg.Server + ", allApps=" + cfg.AllApps);
        }

        protected override void ExitThreadCore()
        {
            if (hook != IntPtr.Zero) Native.UnhookWindowsHookEx(hook);
            clipWindow.Dispose();
            tray.Visible = false;
            tray.Dispose();
            base.ExitThreadCore();
        }

        private static string DownloadRoot
        {
            get { return Path.Combine(Path.GetTempPath(), "deskflow-files"); }
        }

        // ---- clipboard tracking -------------------------------------------------

        private void OnClipboardChanged()
        {
            string owner = ClipboardOwnerProcess();
            // Deskflow mirrors the Mac's text clipboard (the file names) as soon as the
            // cursor enters this screen; that is not a local copy, so it is ignored.
            if (owner == "self" || owner.StartsWith("deskflow", StringComparison.OrdinalIgnoreCase)) return;
            lastLocalChange = clock.Elapsed.TotalSeconds;
            clipboardIsOurs = false;
        }

        private string ClipboardOwnerProcess()
        {
            try
            {
                IntPtr owner = Native.GetClipboardOwner();
                if (owner == IntPtr.Zero) return "";
                uint pid;
                Native.GetWindowThreadProcessId(owner, out pid);
                if (pid == ownPid) return "self";
                using (var p = Process.GetProcessById((int)pid)) return p.ProcessName;
            }
            catch
            {
                return "";
            }
        }

        // ---- keyboard hook ------------------------------------------------------

        private IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
        {
            if (nCode >= 0)
            {
                var info = (Native.KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(Native.KBDLLHOOKSTRUCT));
                int msg = wParam.ToInt32();
                bool isOurs = info.dwExtraInfo == Marker;

                if (!isOurs && info.vkCode == Native.VK_V)
                {
                    if (msg == Native.WM_KEYUP || msg == Native.WM_SYSKEYUP)
                    {
                        if (swallowVUp) { swallowVUp = false; return new IntPtr(1); }
                    }
                    else if (msg == Native.WM_KEYDOWN || msg == Native.WM_SYSKEYDOWN)
                    {
                        if (busy) return new IntPtr(1);   // key repeat while we work
                        if (IsPlainCtrlV() && IsTargetWindow())
                        {
                            busy = true;
                            swallowVUp = true;
                            ThreadPool.QueueUserWorkItem(delegate { HandlePaste(); });
                            return new IntPtr(1);
                        }
                    }
                }
            }
            return Native.CallNextHookEx(hook, nCode, wParam, lParam);
        }

        private static bool IsPlainCtrlV()
        {
            return Native.IsDown(Native.VK_CONTROL)
                && !Native.IsDown(Native.VK_MENU)
                && !Native.IsDown(Native.VK_SHIFT)
                && !Native.IsDown(Native.VK_LWIN)
                && !Native.IsDown(Native.VK_RWIN);
        }

        private bool IsTargetWindow()
        {
            IntPtr fg = Native.GetForegroundWindow();
            uint pid;
            uint thread = Native.GetWindowThreadProcessId(fg, out pid);

            // Typing in a text box (renaming a file, the address bar): leave it alone.
            var gui = new Native.GUITHREADINFO();
            gui.cbSize = Marshal.SizeOf(typeof(Native.GUITHREADINFO));
            if (Native.GetGUIThreadInfo(thread, ref gui))
            {
                string focusClass = Native.ClassOf(gui.hwndFocus);
                if (focusClass == "Edit" || focusClass.StartsWith("RichEdit")) return false;
            }

            if (cfg.AllApps) return true;
            string cls = Native.ClassOf(fg);
            return cls == "CabinetWClass" || cls == "ExploreWClass" || cls == "Progman" || cls == "WorkerW";
        }

        // ---- paste --------------------------------------------------------------

        private void HandlePaste()
        {
            try
            {
                var status = (Dictionary<string, object>)Get("/status", 1500);
                int changeCount = Convert.ToInt32(status["changeCount"]);
                double macAgo = Convert.ToDouble(status["secondsSinceChange"]);
                bool hasFiles = (bool)status["hasFiles"];
                double localAgo = clock.Elapsed.TotalSeconds - lastLocalChange;

                if (!hasFiles || macAgo >= localAgo) return;            // local clipboard is newer: normal paste
                if (consumedId == changeCount && clipboardIsOurs) return; // already on the clipboard

                var files = Download();
                if (files == null) return;
                ui.Invoke((MethodInvoker)delegate { SetClipboardFiles(files); });
                consumedId = changeCount;
            }
            catch (Exception ex)
            {
                Log.Write("paste failed: " + ex.Message);
                Notify("Não consegui buscar os arquivos do Mac: " + ex.Message, ToolTipIcon.Warning);
            }
            finally
            {
                InjectCtrlV();
                busy = false;
            }
        }

        private StringCollection Download()
        {
            var manifest = (Dictionary<string, object>)Get("/manifest", 5000);
            int id = Convert.ToInt32(manifest["id"]);
            long total = Convert.ToInt64(manifest["totalBytes"]);
            if (total > cfg.MaxTotalBytes)
            {
                Notify("Arquivos grandes demais (" + (total / 1048576) + " MB).", ToolTipIcon.Warning);
                return null;
            }
            if (total > 50L * 1024 * 1024) Notify("Copiando " + (total / 1048576) + " MB do Mac...", ToolTipIcon.Info);

            string target = Path.Combine(DownloadRoot, DateTime.Now.ToString("yyyyMMdd-HHmmss") + "-" + id);
            Directory.CreateDirectory(target);

            var entries = (List<object>)manifest["entries"];
            for (int i = 0; i < entries.Count; i++)
            {
                var e = (Dictionary<string, object>)entries[i];
                string local = Path.Combine(target, SafeRelativePath((string)e["path"]));
                if ((bool)e["dir"])
                {
                    Directory.CreateDirectory(local);
                    continue;
                }
                Directory.CreateDirectory(Path.GetDirectoryName(local));
                DownloadFile("/file?id=" + id + "&i=" + i, local);
            }

            var result = new StringCollection();
            foreach (object root in (List<object>)manifest["roots"])
            {
                result.Add(Path.Combine(target, SafeRelativePath((string)root)));
            }
            Log.Write("downloaded snapshot " + id + ": " + entries.Count + " entries, " + total + " bytes -> " + target);
            return result;
        }

        /// <summary>Turns the Mac's "/"-separated path into a safe Windows relative path.</summary>
        private static string SafeRelativePath(string macPath)
        {
            var parts = new List<string>();
            foreach (string part in macPath.Split('/'))
            {
                if (part.Length == 0 || part == "." || part == "..") continue;
                string clean = Regex.Replace(part, "[<>:\"\\\\|?*\\x00-\\x1F]", "_").TrimEnd(' ', '.');
                if (clean.Length == 0) clean = "_";
                if (Regex.IsMatch(clean, "^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\\..*)?$", RegexOptions.IgnoreCase)) clean = "_" + clean;
                parts.Add(clean);
            }
            if (parts.Count == 0) parts.Add("_");
            return string.Join("\\", parts.ToArray());
        }

        private void SetClipboardFiles(StringCollection files)
        {
            var data = new DataObject();
            data.SetFileDropList(files);
            data.SetData("Preferred DropEffect", new MemoryStream(BitConverter.GetBytes(1)));   // copy, not move
            Clipboard.SetDataObject(data, true, 5, 100);
            clipboardIsOurs = true;
        }

        private static void InjectCtrlV()
        {
            bool ctrlHeld = Native.IsDown(Native.VK_CONTROL);
            var inputs = new List<Native.INPUT>();
            if (!ctrlHeld) inputs.Add(Key(Native.VK_CONTROL, false));
            inputs.Add(Key(Native.VK_V, false));
            inputs.Add(Key(Native.VK_V, true));
            if (!ctrlHeld) inputs.Add(Key(Native.VK_CONTROL, true));
            Native.SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf(typeof(Native.INPUT)));
        }

        private static Native.INPUT Key(int vk, bool up)
        {
            var input = new Native.INPUT();
            input.type = Native.INPUT_KEYBOARD;
            input.u.ki.wVk = (ushort)vk;
            input.u.ki.dwFlags = up ? Native.KEYEVENTF_KEYUP : 0;
            input.u.ki.dwExtraInfo = Marker;
            return input;
        }

        // ---- HTTP ---------------------------------------------------------------

        private object Get(string path, int timeoutMs)
        {
            return tls.Get(path, timeoutMs);
        }

        private void DownloadFile(string path, string localPath)
        {
            tls.DownloadFile(path, localPath);
        }

        /// <summary>install.ps1 runs "deskflow-files.exe --test": 0 ok, 2 Mac not trusted, 3 we are not paired, 1 other.</summary>
        public static int SelfTest(Config cfg)
        {
            try
            {
                new Tls(cfg).Get("/status", 5000);
                Log.Write("self-test ok");
                return 0;
            }
            catch (Exception ex)
            {
                Log.Write("self-test failed: " + ex.Message);
                if (ex.Message.StartsWith("PIN:")) return 2;
                var web = ex as WebException;
                if (web != null && (web.Status == WebExceptionStatus.SecureChannelFailure ||
                                    web.Status == WebExceptionStatus.ReceiveFailure ||
                                    web.Status == WebExceptionStatus.ConnectionClosed)) return 3;
                return 1;
            }
        }

        // ---- misc ---------------------------------------------------------------

        private void Notify(string text, ToolTipIcon icon)
        {
            try
            {
                ui.BeginInvoke((MethodInvoker)delegate { tray.ShowBalloonTip(4000, "deskflow-files", text, icon); });
            }
            catch
            {
            }
        }

        private static void OpenLog()
        {
            string path = Path.Combine(Config.Dir, "receiver.log");
            if (File.Exists(path)) Process.Start("notepad.exe", "\"" + path + "\"");
        }

        private static void CleanupOldDownloads()
        {
            try
            {
                if (!Directory.Exists(DownloadRoot)) return;
                foreach (string dir in Directory.GetDirectories(DownloadRoot))
                {
                    if (Directory.GetCreationTime(dir) < DateTime.Now.AddDays(-1)) Directory.Delete(dir, true);
                }
            }
            catch (Exception ex)
            {
                Log.Write("cleanup failed: " + ex.Message);
            }
        }
    }

    /// <summary>HTTPS to the Mac agent with our client certificate and a pinned server certificate.</summary>
    internal sealed class Tls
    {
        private readonly Config cfg;
        private readonly X509Certificate2 clientCert;

        public Tls(Config cfg)
        {
            this.cfg = cfg;
            ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072;   // TLS 1.2
            var store = new X509Store(StoreName.My, StoreLocation.CurrentUser);
            store.Open(OpenFlags.ReadOnly);
            try
            {
                var found = store.Certificates.Find(X509FindType.FindByThumbprint, cfg.ClientThumbprint, false);
                if (found.Count == 0) throw new Exception("client certificate " + cfg.ClientThumbprint + " not found in CurrentUser\\My; run install.ps1 again");
                clientCert = found[0];
            }
            finally
            {
                store.Close();
            }
        }

        public static string Sha256Hex(byte[] data)
        {
            using (var sha = SHA256.Create())
            {
                return BitConverter.ToString(sha.ComputeHash(data)).Replace("-", "").ToLowerInvariant();
            }
        }

        private HttpWebRequest NewRequest(string path, int timeoutMs)
        {
            var req = (HttpWebRequest)WebRequest.Create("https://" + cfg.Server + path);
            req.Method = "GET";
            req.Timeout = timeoutMs;
            req.ReadWriteTimeout = 30000;
            req.Proxy = null;
            req.KeepAlive = false;
            req.ClientCertificates.Add(clientCert);
            string pinned = cfg.ServerFingerprint;
            req.ServerCertificateValidationCallback = delegate(object sender, X509Certificate cert, X509Chain chain, SslPolicyErrors errors)
            {
                // Self-signed by design: trust comes from the pinned fingerprint, not from a CA.
                bool ok = cert != null && Sha256Hex(cert.GetRawCertData()) == pinned;
                if (!ok) Log.Write("Mac certificate does not match the pinned fingerprint");
                return ok;
            };
            return req;
        }

        public object Get(string path, int timeoutMs)
        {
            try
            {
                using (var resp = (HttpWebResponse)NewRequest(path, timeoutMs).GetResponse())
                using (var reader = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    return Json.Parse(reader.ReadToEnd());
                }
            }
            catch (WebException ex)
            {
                if (ex.Status == WebExceptionStatus.TrustFailure)
                    throw new Exception("PIN: o certificado do Mac não confere com o serverFingerprint do config.ini", ex);
                throw;
            }
        }

        public void DownloadFile(string path, string localPath)
        {
            using (var resp = (HttpWebResponse)NewRequest(path, 10000).GetResponse())
            using (var input = resp.GetResponseStream())
            using (var output = File.Create(localPath))
            {
                input.CopyTo(output, 1024 * 1024);
            }
        }
    }
}
