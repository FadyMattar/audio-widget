# AudioWidget.ps1 - instant Bluetooth audio connect/disconnect for Windows 10/11
#
# Uses the Bluetooth audio driver's KSPROPERTY_ONESHOT_RECONNECT / _DISCONNECT
# (the same thing the "Connect" button in Sound settings does). Unlike btcom -c/-r,
# it does NOT remove/reinstall the A2DP/HFP services, so Windows doesn't re-enumerate
# drivers and the audio endpoint comes up right away. It then forces that endpoint
# to be the default output for all roles.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File AudioWidget.ps1 -Action gui            (desktop widget)
#   powershell -ExecutionPolicy Bypass -File AudioWidget.ps1 -Action connect        (auto-detects your headphones)
#   powershell -ExecutionPolicy Bypass -File AudioWidget.ps1 -Action connect -Name "JBL"
#   powershell -ExecutionPolicy Bypass -File AudioWidget.ps1 -Action disconnect
#   powershell -ExecutionPolicy Bypass -File AudioWidget.ps1 -Action mic-on | mic-off   (needs btcom)
#   powershell -ExecutionPolicy Bypass -File AudioWidget.ps1 -Action list           (debug)
#
# With no -Name/-Mac, connect picks the Bluetooth device you connected last, else the first
# paired headphones/headset, else the first paired Bluetooth audio device.

param(
    [ValidateSet('connect', 'disconnect', 'list', 'watch', 'default', 'keep', 'gui', 'mic-on', 'mic-off')]
    [string]$Action = 'connect',
    [string]$Name = '',    # part of the audio device name; empty = auto-detect
    [string]$Mac = '',     # Bluetooth address (aa:bb:cc:dd:ee:ff); empty = auto-detect
    [int]$TimeoutSec = 30
)

$ErrorActionPreference = 'Stop'


$src = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace BtAudioForce
{
    [StructLayout(LayoutKind.Sequential)]
    internal struct PROPERTYKEY { public Guid fmtid; public int pid; }

    [StructLayout(LayoutKind.Sequential)]
    internal struct PROPVARIANT { public ushort vt; public ushort r1, r2, r3; public IntPtr p; public IntPtr p2; }

    [StructLayout(LayoutKind.Sequential)]
    internal struct KSPROPERTY { public Guid Set; public int Id; public int Flags; }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceCollection
    {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int Item(int index, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
        [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out int state);
    }

    [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPropertyStore
    {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int GetAt(int index, out PROPERTYKEY key);
        [PreserveSig] int GetValue(ref PROPERTYKEY key, out PROPVARIANT value);
    }

    [ComImport, Guid("2A07407E-6497-4A18-9787-32F79BD0D98F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IDeviceTopology
    {
        [PreserveSig] int GetConnectorCount(out int count);
        [PreserveSig] int GetConnector(int index, out IConnector connector);
    }

    [ComImport, Guid("9c2c4058-23f5-41de-877a-df3af236a09e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IConnector
    {
        [PreserveSig] int GetConnectorType(out int type);
        [PreserveSig] int GetDataFlow(out int flow);
        [PreserveSig] int ConnectTo(IntPtr other);
        [PreserveSig] int Disconnect();
        [PreserveSig] int IsConnected(out int connected);
        [PreserveSig] int GetConnectedTo(out IntPtr other);
        [PreserveSig] int GetConnectorIdConnectedTo([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetDeviceIdConnectedTo([MarshalAs(UnmanagedType.LPWStr)] out string id);
    }

    [ComImport, Guid("28F54685-06FD-11D2-B27A-00A0C9223196"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IKsControl
    {
        [PreserveSig] int KsProperty(ref KSPROPERTY property, int propertyLength, IntPtr data, int dataLength, out int bytesReturned);
        [PreserveSig] int KsMethod(IntPtr method, int methodLength, IntPtr data, int dataLength, out int bytesReturned);
        [PreserveSig] int KsEvent(IntPtr evt, int eventLength, IntPtr data, int dataLength, out int bytesReturned);
    }

    // Undocumented but stable since Vista; used by every "set default audio device" tool.
    [ComImport, Guid("f8679f50-850a-41cf-9c72-430f290290c8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPolicyConfig
    {
        [PreserveSig] int GetMixFormat([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr f);
        [PreserveSig] int GetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string id, int def, IntPtr f);
        [PreserveSig] int ResetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string id);
        [PreserveSig] int SetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr f, IntPtr m);
        [PreserveSig] int GetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string id, int def, IntPtr a, IntPtr b);
        [PreserveSig] int SetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr p);
        [PreserveSig] int GetShareMode([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr m);
        [PreserveSig] int SetShareMode([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr m);
        [PreserveSig] int GetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr k, IntPtr v);
        [PreserveSig] int SetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr k, IntPtr v);
        [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string id, int role);
        [PreserveSig] int SetEndpointVisibility([MarshalAs(UnmanagedType.LPWStr)] string id, int visible);
    }

    public class Endpoint
    {
        public string Name { get; set; }
        public string State { get; set; }
        public bool IsA2dp { get; set; }
        public string EndpointId { get; set; }
        public string BtDriverPath { get; set; }
        internal int RawState;
        internal IKsControl Ks;
    }

    public static class Bt
    {
        const int CLSCTX_ALL = 23;
        const int DEVICE_STATE_ACTIVE = 1;
        const int DEVICE_STATEMASK_ALL = 0xF;
        const int KSPROPERTY_TYPE_GET = 1;
        const int ONESHOT_RECONNECT = 0;
        const int ONESHOT_DISCONNECT = 1;

        static readonly Guid KSPROPSETID_BtAudio = new Guid("7FA06C40-B8F6-4C7E-8556-E8C33A12E54D");
        static readonly Guid IID_IDeviceTopology = new Guid("2A07407E-6497-4A18-9787-32F79BD0D98F");
        static readonly Guid IID_IKsControl = new Guid("28F54685-06FD-11D2-B27A-00A0C9223196");
        static readonly Guid CLSID_MMDeviceEnumerator = new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E");
        static readonly Guid CLSID_PolicyConfig = new Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9");

        [DllImport("ole32.dll")] static extern int PropVariantClear(ref PROPVARIANT pv);

        static IMMDeviceEnumerator Enumerator()
        {
            return (IMMDeviceEnumerator)Activator.CreateInstance(Type.GetTypeFromCLSID(CLSID_MMDeviceEnumerator));
        }

        static string StateName(int s)
        {
            switch (s) { case 1: return "Active"; case 2: return "Disabled"; case 4: return "NotPresent"; case 8: return "Unplugged"; default: return s.ToString(); }
        }

        static string FriendlyName(IMMDevice d)
        {
            IPropertyStore ps;
            if (d.OpenPropertyStore(0, out ps) != 0 || ps == null) return "";
            var key = new PROPERTYKEY { fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), pid = 14 };
            PROPVARIANT v;
            if (ps.GetValue(ref key, out v) != 0) return "";
            string s = v.vt == 31 ? Marshal.PtrToStringUni(v.p) : "";
            PropVariantClear(ref v);
            return s;
        }

        // Every render endpoint that sits on top of a Bluetooth audio KS filter.
        public static List<Endpoint> List()
        {
            var result = new List<Endpoint>();
            var en = Enumerator();
            IMMDeviceCollection col;
            if (en.EnumAudioEndpoints(0 /*eRender*/, DEVICE_STATEMASK_ALL, out col) != 0) return result;
            int n; col.GetCount(out n);
            for (int i = 0; i < n; i++)
            {
                IMMDevice d;
                if (col.Item(i, out d) != 0) continue;
                string id; d.GetId(out id);
                int st; d.GetState(out st);

                object o; Guid iidTopo = IID_IDeviceTopology;
                if (d.Activate(ref iidTopo, CLSCTX_ALL, IntPtr.Zero, out o) != 0 || o == null) continue;
                var topo = (IDeviceTopology)o;
                int cc; if (topo.GetConnectorCount(out cc) != 0) continue;
                for (int j = 0; j < cc; j++)
                {
                    IConnector c;
                    if (topo.GetConnector(j, out c) != 0 || c == null) continue;
                    string ksId;
                    if (c.GetDeviceIdConnectedTo(out ksId) != 0 || ksId == null) continue;
                    // "{2}.\\?\bthenum#..." (A2DP) or "{2}.\\?\bthhfenum#..." (Hands-Free)
                    if (!ksId.StartsWith(@"{2}.\\?\bth", StringComparison.OrdinalIgnoreCase)) continue;

                    IMMDevice kd;
                    if (en.GetDevice(ksId, out kd) != 0 || kd == null) continue;
                    object ko; Guid iidKs = IID_IKsControl;
                    if (kd.Activate(ref iidKs, CLSCTX_ALL, IntPtr.Zero, out ko) != 0 || ko == null) continue;

                    result.Add(new Endpoint
                    {
                        Name = FriendlyName(d),
                        State = StateName(st),
                        RawState = st,
                        IsA2dp = ksId.StartsWith(@"{2}.\\?\bthenum", StringComparison.OrdinalIgnoreCase),
                        EndpointId = id,
                        BtDriverPath = ksId,
                        Ks = (IKsControl)ko
                    });
                }
            }
            return result;
        }

        static List<Endpoint> Find(string name, string mac, bool forDisconnect = false)
        {
            if (string.IsNullOrEmpty(name) && string.IsNullOrEmpty(mac)) return AutoPick(forDisconnect);
            string macKey = (mac ?? "").Replace(":", "").Replace("-", "").ToLowerInvariant();
            var hits = new List<Endpoint>();
            foreach (var e in List())
            {
                bool byName = !string.IsNullOrEmpty(name) && e.Name.IndexOf(name, StringComparison.OrdinalIgnoreCase) >= 0;
                bool byMac = macKey.Length == 12 && e.BtDriverPath.ToLowerInvariant().Contains(macKey);
                if (byName || byMac) hits.Add(e);
            }
            return hits;
        }

        static string LastFile
        {
            get { return Path.Combine(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "AudioWidget"), "last-device.txt"); }
        }

        // Remember the last device connected, so auto-detect picks it next time.
        public static void RememberMac(string mac)
        {
            if (string.IsNullOrEmpty(mac)) return;
            try { Directory.CreateDirectory(Path.GetDirectoryName(LastFile)); File.WriteAllText(LastFile, mac.ToLowerInvariant()); } catch { }
        }

        static bool IsHeadset(string n)
        {
            return n.StartsWith("Headphones", StringComparison.OrdinalIgnoreCase) || n.StartsWith("Headset", StringComparison.OrdinalIgnoreCase);
        }

        // No name/address given: pick one Bluetooth audio device.
        // Order: (for disconnect: connected ones first) last used, then headphones/headsets, then first found.
        static List<Endpoint> AutoPick(bool forDisconnect)
        {
            var byMac = new Dictionary<string, List<Endpoint>>(StringComparer.OrdinalIgnoreCase);
            var macs = new List<string>();
            foreach (var e in List())
            {
                string m = MacOf(e.BtDriverPath);
                if (m == null) continue;
                List<Endpoint> l;
                if (!byMac.TryGetValue(m, out l)) { l = new List<Endpoint>(); byMac[m] = l; macs.Add(m); }
                l.Add(e);
            }
            macs = macs.FindAll(m => byMac[m].Exists(e => e.IsA2dp));
            if (macs.Count == 0) return new List<Endpoint>();
            if (forDisconnect)
            {
                var on = macs.FindAll(m => PickMain(byMac[m]).RawState == DEVICE_STATE_ACTIVE);
                if (on.Count > 0) macs = on;
            }
            string last = null;
            try { if (File.Exists(LastFile)) last = File.ReadAllText(LastFile).Trim(); } catch { }
            string pick = null;
            if (!string.IsNullOrEmpty(last)) pick = macs.Find(m => string.Equals(m, last, StringComparison.OrdinalIgnoreCase));
            if (pick == null) pick = macs.Find(m => IsHeadset(PickMain(byMac[m]).Name));
            if (pick == null) pick = macs[0];
            if (macs.Count > 1)
            {
                var others = new List<string>();
                foreach (var m in macs) if (m != pick) others.Add(PickMain(byMac[m]).Name);
                Console.WriteLine("Auto-picked: " + PickMain(byMac[pick]).Name + "  (others: " + string.Join(", ", others) + "; use -Name to choose)");
            }
            return byMac[pick];
        }

        // Hands-free (mic) profile on/off via btcom (Bluetooth service 111E).
        public static int Mic(string name, string mac, bool on)
        {
            string m = null, devName = null;
            RunMta(() =>
            {
                var eps = Find(name, mac);
                if (eps.Count == 0) return 1;
                var e = PickMain(eps);
                devName = e.Name; m = MacOf(e.BtDriverPath);
                return 0;
            });
            if (devName == null) { Console.WriteLine("No matching Bluetooth audio device found. Run with -Action list."); return 1; }
            if (m == null) { Console.WriteLine("Could not read the Bluetooth address of " + devName); return 1; }
            string output;
            int code = Widget.RunBtcom("-b \"" + m + "\" " + (on ? "-c" : "-r") + " -s111e", out output);
            if (code == -2) { Console.WriteLine("btcom not found. Install Bluetooth Command Line Tools and make sure btcom is on PATH."); return 1; }
            if (code != 0) { Console.WriteLine("btcom failed (code " + code + "): " + output.Trim()); return 1; }
            Console.WriteLine(on
                ? "Mic ON for " + devName + ". Reconnect to use it; connecting takes longer (~18 s) while it's on."
                : "Mic OFF for " + devName + ". Fast connect restored.");
            return 0;
        }

        static Endpoint PickMain(List<Endpoint> eps)
        {
            foreach (var e in eps) if (e.IsA2dp) return e;
            return eps[0];
        }

        static void Send(List<Endpoint> eps, int prop)
        {
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var e in eps)
            {
                if (!seen.Add(e.BtDriverPath)) continue;
                var p = new KSPROPERTY { Set = KSPROPSETID_BtAudio, Id = prop, Flags = KSPROPERTY_TYPE_GET };
                int ret;
                int hr = e.Ks.KsProperty(ref p, Marshal.SizeOf(typeof(KSPROPERTY)), IntPtr.Zero, 0, out ret);
                if (hr != 0) Console.WriteLine("  driver returned 0x" + hr.ToString("X8") + " for " + e.Name);
            }
        }

        static void SetDefault(string endpointId)
        {
            var pc = (IPolicyConfig)Activator.CreateInstance(Type.GetTypeFromCLSID(CLSID_PolicyConfig));
            for (int role = 0; role < 3; role++) pc.SetDefaultEndpoint(endpointId, role); // console, multimedia, communications
        }

        // Run on an MTA thread: in PowerShell's default STA thread the audio state
        // cache doesn't refresh while we wait, so we'd never see the device go Active.
        public static int Connect(string name, string mac, int timeoutMs)
        {
            int rc = 3;
            var t = new Thread(() => { rc = ConnectCore(name, mac, timeoutMs); });
            t.SetApartmentState(ApartmentState.MTA);
            t.Start();
            t.Join();
            return rc;
        }

        static int ConnectCore(string name, string mac, int timeoutMs)
        {
            var sw = Stopwatch.StartNew();
            var eps = Find(name, mac);
            if (eps.Count == 0)
            {
                Console.WriteLine("No matching Bluetooth audio endpoint found. Run with -Action list.");
                return 1;
            }
            var main = PickMain(eps);
            if (main.RawState == DEVICE_STATE_ACTIVE)
            {
                SetDefault(main.EndpointId);
                RememberMac(MacOf(main.BtDriverPath));
                Console.WriteLine("Already connected: " + main.Name + " (set as default output)");
                return 0;
            }

            Send(eps, ONESHOT_RECONNECT);
            Console.WriteLine("Reconnect sent (" + sw.ElapsedMilliseconds + " ms), waiting for audio...");

            int last = main.RawState;
            while (sw.ElapsedMilliseconds < timeoutMs)
            {
                int st = ReadState(main.EndpointId);
                if (st != last) { Console.WriteLine("  " + StateName(last) + " -> " + StateName(st) + " at " + sw.ElapsedMilliseconds + " ms"); last = st; }
                if (st == DEVICE_STATE_ACTIVE)
                {
                    SetDefault(main.EndpointId);
                    RememberMac(MacOf(main.BtDriverPath));
                    Console.WriteLine("Connected: " + main.Name + " in " + sw.ElapsedMilliseconds + " ms (set as default output)");
                    return 0;
                }
                Thread.Sleep(100);
            }
            Console.WriteLine("Timed out after " + timeoutMs + " ms (last state seen: " + StateName(last) + "). Is the headset on and not connected to another device?");
            return 2;
        }

        // Fresh enumerator each time so we never read a stale cached state.
        static int ReadState(string endpointId)
        {
            IMMDeviceEnumerator en = null; IMMDevice d = null;
            try
            {
                en = Enumerator();
                int st;
                if (en.GetDevice(endpointId, out d) != 0 || d == null || d.GetState(out st) != 0) return -1;
                return st;
            }
            finally
            {
                if (d != null) Marshal.ReleaseComObject(d);
                if (en != null) Marshal.ReleaseComObject(en);
            }
        }

        // Diagnostic: print state changes of the matched endpoint without sending anything.
        public static int Watch(string name, string mac, int seconds)
        {
            int rc = 0;
            var t = new Thread(() =>
            {
                var eps = Find(name, mac);
                if (eps.Count == 0) { Console.WriteLine("No matching endpoint."); rc = 1; return; }
                var main = PickMain(eps);
                var sw = Stopwatch.StartNew();
                int last = ReadState(main.EndpointId);
                Console.WriteLine("Watching " + main.Name + " for " + seconds + " s. Now: " + StateName(last) + ". Connect it from Windows now.");
                while (sw.ElapsedMilliseconds < seconds * 1000L)
                {
                    int st = ReadState(main.EndpointId);
                    if (st != last) { Console.WriteLine("  " + StateName(last) + " -> " + StateName(st) + " at " + sw.ElapsedMilliseconds + " ms"); last = st; }
                    Thread.Sleep(100);
                }
                Console.WriteLine("Done. Final: " + StateName(last));
            });
            t.SetApartmentState(ApartmentState.MTA);
            t.Start(); t.Join();
            return rc;
        }

        // ---- Default-output forcing (works for any output, Bluetooth or not) ----

        static string DefaultId()
        {
            IMMDeviceEnumerator en = null; IMMDevice d = null;
            try
            {
                en = Enumerator();
                string id;
                if (en.GetDefaultAudioEndpoint(0 /*eRender*/, 1 /*eMultimedia*/, out d) != 0 || d == null || d.GetId(out id) != 0) return null;
                return id;
            }
            finally
            {
                if (d != null) Marshal.ReleaseComObject(d);
                if (en != null) Marshal.ReleaseComObject(en);
            }
        }

        // First ACTIVE render endpoint whose name contains `name`. Returns false if none.
        static bool FindActiveOutput(string name, out string id, out string friendly)
        {
            id = null; friendly = null;
            IMMDeviceEnumerator en = null; IMMDeviceCollection col = null;
            try
            {
                en = Enumerator();
                if (en.EnumAudioEndpoints(0 /*eRender*/, DEVICE_STATE_ACTIVE, out col) != 0 || col == null) return false;
                int n; col.GetCount(out n);
                for (int i = 0; i < n; i++)
                {
                    IMMDevice d;
                    if (col.Item(i, out d) != 0 || d == null) continue;
                    string fn = FriendlyName(d);
                    if (fn.IndexOf(name, StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        string did; d.GetId(out did);
                        id = did; friendly = fn;
                        Marshal.ReleaseComObject(d);
                        return true;
                    }
                    Marshal.ReleaseComObject(d);
                }
                return false;
            }
            finally
            {
                if (col != null) Marshal.ReleaseComObject(col);
                if (en != null) Marshal.ReleaseComObject(en);
            }
        }

        static int RunMta(Func<int> f)
        {
            int rc = 3;
            var t = new Thread(() => { rc = f(); });
            t.SetApartmentState(ApartmentState.MTA);
            t.Start(); t.Join();
            return rc;
        }

        // Set the default output once.
        public static int SetDefaultByName(string name)
        {
            return RunMta(() =>
            {
                string id, fn;
                if (!FindActiveOutput(name, out id, out fn))
                {
                    Console.WriteLine("No connected output matching '" + name + "'.");
                    return 1;
                }
                SetDefault(id);
                Console.WriteLine("Default output: " + fn);
                return 0;
            });
        }

        // Keep forcing: whenever the target output is connected but not default, switch to it.
        public static int Keep(string name, int intervalMs)
        {
            return RunMta(() =>
            {
                Console.WriteLine("Keeping '" + name + "' as default output. Ctrl+C to stop.");
                while (true)
                {
                    try
                    {
                        string id, fn;
                        if (FindActiveOutput(name, out id, out fn) && !string.Equals(DefaultId(), id, StringComparison.OrdinalIgnoreCase))
                        {
                            SetDefault(id);
                            Console.WriteLine(DateTime.Now.ToString("HH:mm:ss") + "  switched to " + fn);
                        }
                    }
                    catch (Exception ex) { Console.WriteLine("  error: " + ex.Message); }
                    Thread.Sleep(intervalMs);
                }
            });
        }

        public static int Disconnect(string name, string mac)
        {
            return RunMta(() =>
            {
                var eps = Find(name, mac, true);
                if (eps.Count == 0)
                {
                    Console.WriteLine("No matching Bluetooth audio endpoint found. Run with -Action list.");
                    return 1;
                }
                Send(eps, ONESHOT_DISCONNECT);
                Console.WriteLine("Disconnect sent: " + PickMain(eps).Name);
                return 0;
            });
        }

        // ---- Support for the desktop widget ----

        static readonly Dictionary<string, string> ksCache = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        // Bluetooth KS filter path behind an endpoint, or null if it isn't Bluetooth. Cached.
        static string KsPathOf(IMMDevice d, string id)
        {
            lock (ksCache)
            {
                string v;
                if (ksCache.TryGetValue(id, out v)) return v.Length == 0 ? null : v;
            }
            object o; Guid g = IID_IDeviceTopology;
            if (d.Activate(ref g, CLSCTX_ALL, IntPtr.Zero, out o) != 0 || o == null) return null; // don't cache failures
            string found = "";
            try
            {
                var topo = (IDeviceTopology)o;
                int cc;
                if (topo.GetConnectorCount(out cc) == 0)
                {
                    for (int j = 0; j < cc; j++)
                    {
                        IConnector c; string k;
                        if (topo.GetConnector(j, out c) == 0 && c != null && c.GetDeviceIdConnectedTo(out k) == 0 && k != null
                            && k.StartsWith(@"{2}.\\?\bth", StringComparison.OrdinalIgnoreCase)) { found = k; break; }
                    }
                }
            }
            finally { Marshal.ReleaseComObject(o); }
            lock (ksCache) ksCache[id] = found;
            return found.Length == 0 ? null : found;
        }

        // Connected outputs, plus Bluetooth outputs that are paired but disconnected. Call from an MTA thread.
        public static List<OutputInfo> Snapshot()
        {
            var res = new List<OutputInfo>();
            var hf = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            string def = DefaultId();
            IMMDeviceEnumerator en = Enumerator(); IMMDeviceCollection col = null;
            try
            {
                if (en.EnumAudioEndpoints(0 /*eRender*/, 1 | 8 /*ACTIVE|UNPLUGGED*/, out col) != 0 || col == null) return res;
                int n; col.GetCount(out n);
                for (int i = 0; i < n; i++)
                {
                    IMMDevice d;
                    if (col.Item(i, out d) != 0 || d == null) continue;
                    try
                    {
                        string id; d.GetId(out id);
                        int st; d.GetState(out st);
                        string ks = KsPathOf(d, id);
                        bool handsFree = ks != null && ks.StartsWith(@"{2}.\\?\bthhfenum", StringComparison.OrdinalIgnoreCase);
                        string mac = MacOf(ks);
                        if (handsFree) { if (mac != null) hf.Add(mac); continue; }  // shown as the MIC toggle instead of a row
                        if (st != DEVICE_STATE_ACTIVE && ks == null) continue;
                        res.Add(new OutputInfo
                        {
                            Id = id, Name = FriendlyName(d), State = st, KsPath = ks, Mac = mac,
                            IsDefault = string.Equals(id, def, StringComparison.OrdinalIgnoreCase)
                        });
                    }
                    finally { Marshal.ReleaseComObject(d); }
                }
            }
            finally
            {
                if (col != null) Marshal.ReleaseComObject(col);
                Marshal.ReleaseComObject(en);
            }
            var hfNodes = HandsFreeNodes();
            foreach (var o in res)
                o.HandsFree = o.Mac != null && (hf.Contains(o.Mac) || hfNodes.Contains(o.Mac.Replace(":", "")));
            return res;
        }

        [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr SetupDiGetClassDevs(IntPtr classGuid, string enumerator, IntPtr hwnd, int flags);
        [DllImport("setupapi.dll", SetLastError = true)]
        static extern bool SetupDiEnumDeviceInfo(IntPtr set, int index, ref SP_DEVINFO_DATA data);
        [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool SetupDiGetDeviceInstanceId(IntPtr set, ref SP_DEVINFO_DATA data, System.Text.StringBuilder id, int size, out int required);
        [DllImport("setupapi.dll")]
        static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
        [StructLayout(LayoutKind.Sequential)]
        struct SP_DEVINFO_DATA { public int cbSize; public Guid ClassGuid; public int DevInst; public IntPtr Reserved; }

        // Bluetooth addresses (12 lowercase hex chars) whose Hands-Free service (111E) is enabled,
        // read from the present BTHENUM device nodes. This also catches a half-applied switch
        // where Windows never created the Hands-Free audio endpoint.
        public static HashSet<string> HandsFreeNodes()
        {
            var res = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            IntPtr set = SetupDiGetClassDevs(IntPtr.Zero, "BTHENUM", IntPtr.Zero, 0x2 /*PRESENT*/ | 0x4 /*ALLCLASSES*/);
            if (set == IntPtr.Zero || set == new IntPtr(-1)) return res;
            try
            {
                var data = new SP_DEVINFO_DATA { cbSize = Marshal.SizeOf(typeof(SP_DEVINFO_DATA)) };
                var sb = new System.Text.StringBuilder(512);
                for (int i = 0; SetupDiEnumDeviceInfo(set, i, ref data); i++)
                {
                    int req;
                    if (!SetupDiGetDeviceInstanceId(set, ref data, sb, sb.Capacity, out req)) continue;
                    string id = sb.ToString();
                    if (id.IndexOf("{0000111E-", StringComparison.OrdinalIgnoreCase) < 0) continue;
                    var m = System.Text.RegularExpressions.Regex.Match(id, @"[&\\]([0-9A-Fa-f]{12})_C[0-9A-Fa-f]", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
                    if (m.Success) res.Add(m.Groups[1].Value.ToLowerInvariant());
                }
            }
            finally { SetupDiDestroyDeviceInfoList(set); }
            return res;
        }

        // Bluetooth address (aa:bb:cc:dd:ee:ff) from a Bluetooth driver path, or null.
        static string MacOf(string ks)
        {
            if (ks == null) return null;
            var m = System.Text.RegularExpressions.Regex.Match(ks, @"[&#]([0-9a-fA-F]{12})_c[0-9a-fA-F]");
            if (!m.Success) return null;
            string h = m.Groups[1].Value.ToLowerInvariant();
            return string.Join(":", new[] { h.Substring(0, 2), h.Substring(2, 2), h.Substring(4, 2), h.Substring(6, 2), h.Substring(8, 2), h.Substring(10, 2) });
        }

        // 0 = reconnect, 1 = disconnect. Returns the driver's HRESULT.
        public static int SendKsPath(string ksPath, int prop)
        {
            IMMDeviceEnumerator en = Enumerator(); IMMDevice kd;
            if (en.GetDevice(ksPath, out kd) != 0 || kd == null) return -1;
            object ko; Guid g = IID_IKsControl;
            int hr = kd.Activate(ref g, CLSCTX_ALL, IntPtr.Zero, out ko);
            if (hr != 0 || ko == null) return hr;
            var p = new KSPROPERTY { Set = KSPROPSETID_BtAudio, Id = prop, Flags = KSPROPERTY_TYPE_GET };
            int r;
            return ((IKsControl)ko).KsProperty(ref p, Marshal.SizeOf(typeof(KSPROPERTY)), IntPtr.Zero, 0, out r);
        }

        public static void SetDefaultOutput(string id) { SetDefault(id); }
        public static string DefaultOutputId() { return DefaultId(); }
        public static int StateOf(string id) { return ReadState(id); }
    }

    public class OutputInfo
    {
        public string Id, Name, KsPath, Mac;
        public int State;
        public bool IsDefault, HandsFree;
        public bool IsBt { get { return KsPath != null; } }
        public bool IsActive { get { return State == 1; } }
    }

    // Shared drawing helpers for the slanted, gradient "old Rocket League menu" shapes.
    public static class Shape
    {
        public static Color Mix(Color a, Color b, double t)
        {
            return Color.FromArgb((int)Math.Round(a.R + (b.R - a.R) * t), (int)Math.Round(a.G + (b.G - a.G) * t), (int)Math.Round(a.B + (b.B - a.B) * t));
        }

        // Lower (brighter) end of a button's vertical gradient.
        public static Color Lift(Color f)
        {
            int lum = (f.R * 299 + f.G * 587 + f.B * 114) / 1000;
            if (lum > 150) return Mix(f, Color.White, 0.45);
            return Mix(f, Color.FromArgb(0x4c, 0xa2, 0xe6), 0.28);
        }

        // Pixel-aligned parallelogram: coordinates sit on pixel centres so 1px edges stay crisp.
        public static PointF[] Poly(Rectangle r, int c)
        {
            float x0 = r.X + 0.5f, x1 = r.Right - 0.5f, y0 = r.Y + 0.5f, y1 = r.Bottom - 0.5f;
            return new[] { new PointF(x0 + c, y0), new PointF(x1, y0), new PointF(x1 - c, y1), new PointF(x0, y1) };
        }

        public static void Paint(Graphics g, Rectangle r, int cut, Color fill, Color edge)
        {
            if (r.Width < 3 || r.Height < 3) return;
            g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
            var pts = Poly(r, cut);
            var area = new Rectangle(r.X, r.Y - 1, r.Width, r.Height + 2);
            if (fill != Color.Empty)
            {
                using (var b = new System.Drawing.Drawing2D.LinearGradientBrush(area, fill, Lift(fill), 90f))
                {
                    var cb = new System.Drawing.Drawing2D.ColorBlend(3);
                    cb.Colors = new[] { fill, fill, Lift(fill) };
                    cb.Positions = new[] { 0f, 0.55f, 1f };
                    b.InterpolationColors = cb;
                    g.FillPolygon(b, pts);
                }
            }
            if (edge != Color.Empty)
            {
                using (var b = new System.Drawing.Drawing2D.LinearGradientBrush(area, edge, Mix(edge, Color.White, 0.22), 90f))
                using (var p = new Pen(b, 1f))
                    g.DrawPolygon(p, pts);
            }
        }
    }

    // Slanted, flat, self-painted button that never takes focus (old Rocket League menu style).
    public class Slant : Control
    {
        public Color Fill = Color.Empty, Hover = Color.Empty, Edge = Color.Empty;
        public int Cut, Inset, Notch;
        bool hot, marker;

        public Slant()
        {
            SetStyle(ControlStyles.Selectable, false);
            SetStyle(ControlStyles.SupportsTransparentBackColor | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
            BackColor = Color.Transparent;
            Cursor = Cursors.Hand;
            TabStop = false;
        }

        // Active-tab marker: glow plus a small notch under the tab.
        public bool Marker { get { return marker; } set { if (marker != value) { marker = value; Invalidate(); } } }

        public void Style(Color under, Color fill, Color hover, Color edge, Color fg)
        {
            if (Fill == fill && Hover == hover && Edge == edge && ForeColor == fg) return;
            Fill = fill; Hover = hover; Edge = edge; ForeColor = fg;
            Invalidate();
        }

        public void SetText(string t) { if (Text != t) { Text = t; Invalidate(); } }

        protected override void OnMouseEnter(EventArgs e) { hot = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hot = false; Invalidate(); base.OnMouseLeave(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            Color f = (hot && Hover != Color.Empty) ? Hover : Fill;
            var body = new Rectangle(Inset, Inset, Width - 2 * Inset, Height - Inset - Notch - Inset);
            if (marker && Inset > 0)
            {
                g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                var gp = Shape.Poly(body, Cut);
                using (var p = new Pen(Color.FromArgb(34, 195, 240, 255), Inset * 2f)) { p.LineJoin = System.Drawing.Drawing2D.LineJoin.Round; g.DrawPolygon(p, gp); }
                using (var p = new Pen(Color.FromArgb(70, 195, 240, 255), Inset)) { p.LineJoin = System.Drawing.Drawing2D.LineJoin.Round; g.DrawPolygon(p, gp); }
            }
            if (marker && Notch > 0 && f != Color.Empty)
            {
                float cx = body.X + body.Width / 2f - Cut / 2f, y1 = body.Bottom - 0.5f, n = Notch;
                using (var b = new SolidBrush(Shape.Lift(f)))
                    g.FillPolygon(b, new[] { new PointF(cx - n * 1.3f, y1 - 1), new PointF(cx + n * 1.3f, y1 - 1), new PointF(cx, y1 + n) });
                using (var p = new Pen(ForeColor, 1f))
                {
                    float k = Math.Max(2f, n * 0.45f);
                    g.DrawLines(p, new[] { new PointF(cx - k, y1 + 1f), new PointF(cx, y1 + 1f + k), new PointF(cx + k, y1 + 1f) });
                }
            }
            Shape.Paint(g, body, Cut, f, Edge);
            TextRenderer.DrawText(g, Text, Font, body, ForeColor,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.NoPadding);
        }
    }

    // Slanted row background (transparent over the body gradient).
    public class SlantPanel : Panel
    {
        public Color Fill, Edge;
        public int Cut;
        public SlantPanel() { DoubleBuffered = true; ResizeRedraw = true; SetStyle(ControlStyles.SupportsTransparentBackColor, true); BackColor = Color.Transparent; }
        protected override void OnPaintBackground(PaintEventArgs e)
        {
            base.OnPaintBackground(e);
            Shape.Paint(e.Graphics, new Rectangle(0, 0, Width, Height), Cut, Fill, Edge);
        }
    }

    // Body background: vertical gradient like the menu panel.
    public class GradPanel : FlowLayoutPanel
    {
        public Color GradTop, GradBottom;
        public GradPanel() { DoubleBuffered = true; ResizeRedraw = true; }
        protected override void OnPaintBackground(PaintEventArgs e)
        {
            var r = ClientRectangle;
            if (r.Width < 1 || r.Height < 2) { e.Graphics.Clear(GradTop); return; }
            using (var b = new System.Drawing.Drawing2D.LinearGradientBrush(new Rectangle(r.X, r.Y - 1, r.Width, r.Height + 2), GradTop, GradBottom, 90f))
                e.Graphics.FillRectangle(b, r);
        }
    }

    // Small always-available desktop panel: list outputs, Use / Connect / Lock / Mic.
    public class Widget : Form
    {
        [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] static extern bool ReleaseCapture();
        [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int msg, IntPtr w, IntPtr l);
        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int val, int size);

        static Color C(int hex) { return Color.FromArgb((hex >> 16) & 255, (hex >> 8) & 255, hex & 255); }

        // Palette sampled from the old Rocket League settings menu.
        static readonly Color Bg = C(0x1f3358);        // body gradient top
        static readonly Color BgLow = C(0x131f3a);     // body gradient bottom
        static readonly Color Band = C(0x294476);
        static readonly Color BandLine = C(0x445781);  // outer frame
        static readonly Color BandBtn = C(0x2d4e82);
        static readonly Color BandBtnEdge = C(0x4a72ab);
        static readonly Color BandHover = C(0x3a609b);
        static readonly Color TitleFg = C(0xa7e7f0);
        static readonly Color SectionFg = C(0x3fa2f0);
        static readonly Color RowFill = C(0x1b496b);
        static readonly Color RowEdge = C(0x2b5a86);
        static readonly Color Fg = C(0xd5dde4);
        static readonly Color Dim = C(0x7f9bb3);
        static readonly Color BtnFill = C(0x2b6794);
        static readonly Color BtnEdge = C(0x3f78a8);
        static readonly Color BtnHover = C(0x3a80b3);
        static readonly Color BtnFg = C(0xeaeef1);
        static readonly Color IconHover = C(0x2a6590);
        static readonly Color SelFill = C(0xc3f0ff);
        static readonly Color SelEdge = C(0xe3f9ff);
        static readonly Color SelFg = C(0x136b99);
        static readonly Color SelBtnHover = C(0x2a86bd);
        static readonly Color SelBtnFg = C(0xeaf9ff);
        static readonly Color SelIconHover = C(0xa6dcf2);
        static readonly Color SelDim = C(0x5f9cc2);
        static readonly Color Green = C(0x6fe0a0);
        static readonly Color SelGreen = C(0x1f9d5a);
        static readonly Color Gold = C(0xe9c15a);
        static readonly Color IconOff = C(0x4a7ba3);
        static readonly Color OnIcon = C(0xc3f0ff);
        static readonly Color TabOn = C(0xc3f0ff);
        static readonly Color TabOnHover = C(0xd8f6ff);
        static readonly Color TabOnEdge = C(0xe3f9ff);
        static readonly Color TabFg = C(0xd5dde3);

        const int W = 380; // content width at 100% scaling

        class Row { public SlantPanel P; public Label Dot, Title; public Slant Star, Mic, Use, Conn, Lock; public OutputInfo Info; public int Theme = -1; }

        readonly float S;
        readonly string cfgPath;
        volatile string lockedName;
        const string FontName = "Bahnschrift SemiCondensed";
        readonly Font headFont = new Font(FontName, 14f);
        readonly Font uiFont = new Font(FontName, 9.5f);
        readonly Font smallFont = new Font(FontName, 8.5f);
        readonly Font iconFont = new Font("Segoe MDL2 Assets", 9f);
        readonly FlowLayoutPanel list;
        readonly Label status;
        readonly Slant topBtn, pinTab, allTab;
        readonly ToolTip tip = new ToolTip();
        readonly Dictionary<string, Row> rows = new Dictionary<string, Row>();
        List<string> order = new List<string>();
        readonly HashSet<string> busy = new HashSet<string>();
        readonly HashSet<string> seenActive = new HashSet<string>();
        readonly AutoResetEvent wake = new AutoResetEvent(false);
        volatile bool running = true;
        Point? savedLoc;
        NotifyIcon tray;
        readonly HashSet<string> pins = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        bool showAll;
        static string logPath;
        public static Icon AppIcon;   // set by the exe when it has a built-in icon
        static readonly bool HasBtcom = FindOnPath("btcom.exe");

        static bool FindOnPath(string exe)
        {
            try
            {
                foreach (var d in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';'))
                    if (d.Length > 0 && File.Exists(Path.Combine(d.Trim().Trim('"'), exe))) return true;
            }
            catch { }
            return false;
        }
        static readonly object logLock = new object();
        const string TitleText = "A U D I O";
        const string Hint = "USE = default  \u00B7  LOCK = keep default  \u00B7  MIC = hands-free";

        static void Log(string msg)
        {
            try { lock (logLock) File.AppendAllText(logPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + "  " + msg + Environment.NewLine); } catch { }
        }

        public static void Start(string cfgPath)
        {
            logPath = Path.ChangeExtension(cfgPath, ".log");
            Log("---- widget started ----");
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
            Application.ThreadException += (s, e) => Log("UI EXCEPTION: " + e.Exception);
            AppDomain.CurrentDomain.UnhandledException += (s, e) => Log("FATAL: " + e.ExceptionObject);
            try { SetProcessDPIAware(); } catch { }
            Application.EnableVisualStyles();
            try { Application.Run(new Widget(cfgPath)); }
            catch (Exception ex) { Log("RUN EXCEPTION: " + ex); }
            Log("---- widget closed ----");
        }

        int P(float v) { return (int)Math.Round(v * S); }

        Widget(string cfg)
        {
            cfgPath = cfg;
            using (var g = Graphics.FromHwnd(IntPtr.Zero)) S = g.DpiX / 96f;

            bool top;
            LoadCfg(out top);

            Text = "Audio outputs";
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            BackColor = BandLine; ForeColor = Fg; Font = uiFont;   // BandLine shows as a 1px frame (#445781)
            AutoSize = true; AutoSizeMode = AutoSizeMode.GrowAndShrink;
            Padding = new Padding(1);
            TopMost = top;

            var root = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Margin = Padding.Empty, Padding = Padding.Empty, BackColor = Band };

            // Title band
            int bandW = W + 20;
            var band = new Panel { Width = P(bandW), Height = P(34), Margin = Padding.Empty, BackColor = Band };
            band.Paint += (s, e) =>
            {
                var g = e.Graphics;
                using (var p = new Pen(Color.FromArgb(0x3b, 0x5f, 0x96))) g.DrawLine(p, 0, band.Height - 1, band.Width, band.Height - 1);
                DrawTitle(g, band.Width, band.Height - 1);
            };
            topBtn = MkSlant("\uE718", bandW - 64, 6, 26, 22, iconFont, 3);
            topBtn.Click += (s, e) => { TopMost = !TopMost; PaintTopBtn(); SaveCfg(); };
            var closeBtn = MkSlant("\uE8BB", bandW - 34, 6, 26, 22, iconFont, 3);
            closeBtn.Style(Band, BandBtn, BandHover, BandBtnEdge, TabFg);
            closeBtn.Click += (s, e) => Close();
            tip.SetToolTip(closeBtn, "Close");
            band.Controls.Add(topBtn); band.Controls.Add(closeBtn);

            // Body
            var body = new GradPanel { GradTop = Bg, GradBottom = BgLow, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Margin = Padding.Empty, Padding = new Padding(P(10), P(8), P(10), P(8)), BackColor = Bg };

            var tabs = new Panel { Width = P(W), Height = P(32), Margin = new Padding(0, 0, 0, P(2)), BackColor = Color.Transparent };
            pinTab = MkTab("PINNED", W / 2 - 94, 90);
            allTab = MkTab("ALL", W / 2 + 4, 90);
            pinTab.Click += (s, e) =>
            {
                if (pins.Count == 0) { status.Text = "Star an output to pin it first."; return; }
                showAll = false; PaintTabs(); SaveCfg(); order = new List<string>(); wake.Set();
            };
            allTab.Click += (s, e) => { showAll = true; PaintTabs(); SaveCfg(); order = new List<string>(); wake.Set(); };
            tabs.Controls.Add(pinTab); tabs.Controls.Add(allTab);

            list = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Margin = Padding.Empty, BackColor = Color.Transparent };
            status = new Label { AutoSize = false, Width = P(W), Height = P(18), ForeColor = Dim, Font = smallFont, Margin = new Padding(0, P(6), 0, 0), AutoEllipsis = true, TextAlign = ContentAlignment.MiddleCenter, BackColor = Color.Transparent, Text = "Loading..." };

            body.Controls.Add(tabs); body.Controls.Add(list); body.Controls.Add(status);
            root.Controls.Add(band); root.Controls.Add(body);
            Controls.Add(root);

            foreach (Control c in new Control[] { this, root, band, body, tabs, list, status }) Draggable(c);
            PaintTopBtn();
            PaintTabs();
            SetupTray();
        }

        // Title as a vector path: even letter spacing, smooth soft glow, crisp fill.
        void DrawTitle(Graphics g, int w, int h)
        {
            g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
            float em = headFont.SizeInPoints * g.DpiY / 72f;
            float track = em * 0.32f;
            using (var path = new System.Drawing.Drawing2D.GraphicsPath())
            using (var sf = StringFormat.GenericTypographic)
            {
                float x = 0;
                foreach (char ch in "AUDIO")
                {
                    string cs = ch.ToString();
                    path.AddString(cs, headFont.FontFamily, (int)headFont.Style, em, new PointF(x, 0), sf);
                    x += g.MeasureString(cs, headFont, PointF.Empty, sf).Width + track;
                }
                var b = path.GetBounds();
                using (var m = new System.Drawing.Drawing2D.Matrix())
                {
                    m.Translate((float)Math.Round((w - b.Width) / 2f - b.X), (float)Math.Round((h - b.Height) / 2f - b.Y));
                    path.Transform(m);
                }
                for (int i = 6; i >= 1; i--)
                    using (var p = new Pen(Color.FromArgb(14, TitleFg), i * 1.3f * S) { LineJoin = System.Drawing.Drawing2D.LineJoin.Round })
                        g.DrawPath(p, path);
                using (var f = new SolidBrush(TitleFg)) g.FillPath(f, path);
            }
        }

        void SetupTray()
        {
            Icon ico = AppIcon;
            if (ico == null)
            using (var bmp = new Bitmap(32, 32))
            {
                using (var g = Graphics.FromImage(bmp))
                using (var f = new Font("Segoe MDL2 Assets", 18f, GraphicsUnit.Pixel))
                {
                    g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
                    g.Clear(Color.Transparent);
                    g.DrawString("\uE767", f, Brushes.White, 4, 5); // speaker glyph
                }
                ico = Icon.FromHandle(bmp.GetHicon());
            }
            var menu = new ContextMenuStrip();
            menu.Items.Add("Show", null, (s, e) => ShowWidget());
            menu.Items.Add("Exit", null, (s, e) => Close());
            if (AppIcon != null) Icon = AppIcon;
            tray = new NotifyIcon { Icon = ico, Text = "Audio outputs", Visible = true, ContextMenuStrip = menu };
            tray.MouseClick += (s, e) => { if (e.Button == MouseButtons.Left) ShowWidget(); };
        }

        void ShowWidget()
        {
            if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
            Show();
            bool wasTop = TopMost;
            TopMost = true; TopMost = wasTop;  // pop to front
            Activate();
        }

        protected override CreateParams CreateParams
        {
            get
            {
                var cp = base.CreateParams;
                cp.ExStyle |= 0x80;        // WS_EX_TOOLWINDOW: not in Alt+Tab
                cp.ClassStyle |= 0x20000;  // CS_DROPSHADOW
                return cp;
            }
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            try { int round = 2; DwmSetWindowAttribute(Handle, 33 /*DWMWA_WINDOW_CORNER_PREFERENCE*/, ref round, 4); } catch { }  // Windows 11 rounded corners
        }

        protected override void OnLoad(EventArgs e)
        {
            base.OnLoad(e);
            bool onScreen = false;
            if (savedLoc.HasValue)
                foreach (var sc in Screen.AllScreens) if (sc.WorkingArea.Contains(savedLoc.Value)) onScreen = true;
            if (onScreen) Location = savedLoc.Value;
            else { var wa = Screen.PrimaryScreen.WorkingArea; Location = new Point(wa.Right - P(W + 22) - P(16), wa.Top + P(16)); }
        }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            var t = new Thread(WorkerLoop) { IsBackground = true };
            t.SetApartmentState(ApartmentState.MTA);
            t.Start();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            bool micBusy;
            lock (busy) { micBusy = false; foreach (var k in busy) if (k.StartsWith("mic:")) micBusy = true; }
            if (micBusy)
            {
                e.Cancel = true;
                status.Text = "Wait: the mic change is still being applied.";
                return;
            }
            running = false; wake.Set(); SaveCfg();
            if (tray != null) { tray.Visible = false; tray.Dispose(); }
            base.OnFormClosing(e);
        }

        // ---- background polling (MTA, so audio state is always fresh) ----
        void WorkerLoop()
        {
            while (running)
            {
                List<OutputInfo> snap = null;
                try
                {
                    var t0 = Stopwatch.StartNew();
                    snap = Bt.Snapshot();
                    lock (busy)
                        foreach (var o in snap)
                            if (o.IsActive && busy.Contains(o.Id) && !seenActive.Contains(o.Id)) { seenActive.Add(o.Id); Log("  poll sees " + o.Name + " active"); }
                    if (t0.ElapsedMilliseconds > 2000) Log("slow snapshot: " + t0.ElapsedMilliseconds + " ms");
                    string ln = lockedName;
                    if (ln != null)
                    {
                        var t = snap.Find(o => o.IsActive && o.Name == ln);
                        if (t != null && !t.IsDefault)
                        {
                            Bt.SetDefaultOutput(t.Id);
                            foreach (var o in snap) o.IsDefault = (o == t);
                            SetStatus("Locked: switched back to " + t.Name);
                        }
                    }
                }
                catch (Exception ex) { Log("worker: " + ex); SetStatus("Error: " + ex.Message); }
                if (snap != null && running)
                {
                    try { BeginInvoke((Action)(() => Render(snap))); } catch { }
                }
                wake.WaitOne(1000);
            }
        }

        void SetStatus(string text)
        {
            Log("status: " + text);
            if (!running) return;
            try { BeginInvoke((Action)(() => { status.Text = text; tip.SetToolTip(status, text); })); } catch { }
        }

        void Mta(Action a)
        {
            var t = new Thread(() =>
            {
                try { a(); } catch (Exception ex) { Log("action: " + ex); SetStatus("Error: " + ex.Message); }
                wake.Set();
            }) { IsBackground = true };
            t.SetApartmentState(ApartmentState.MTA);
            t.Start();
        }

        // ---- UI ----
        void Render(List<OutputInfo> snap)
        {
            if (!running) return;
            snap.Sort((a, b) =>
            {
                int c = b.IsActive.CompareTo(a.IsActive);
                return c != 0 ? c : string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase);
            });
            if (Filtering)
            {
                snap = snap.FindAll(o => pins.Contains(o.Name));
                if (snap.Count == 0 && status.Text != "No pinned outputs available. Click ALL.") status.Text = "No pinned outputs available. Click ALL.";
            }
            var keys = snap.ConvertAll(o => o.Id + (o.IsActive ? "|1" : "|0"));
            bool same = keys.Count == order.Count;
            for (int i = 0; same && i < keys.Count; i++) same = keys[i] == order[i];
            if (!same)
            {
                list.SuspendLayout();
                var old = new Control[list.Controls.Count]; list.Controls.CopyTo(old, 0);
                foreach (var c in old) c.Dispose();
                rows.Clear();
                list.Controls.Clear();
                bool hadActive = false, hadPaired = false;
                foreach (var o in snap)
                {
                    if (o.IsActive && !hadActive) { list.Controls.Add(Section("CONNECTED")); hadActive = true; }
                    if (!o.IsActive && !hadPaired) { list.Controls.Add(Section("PAIRED")); hadPaired = true; }
                    var r = MakeRow(o); rows[o.Id] = r; list.Controls.Add(r.P);
                }
                list.ResumeLayout();
                order = keys;
            }
            foreach (var o in snap) UpdateRow(rows[o.Id], o);
            if (status.Text == "Loading...") status.Text = Hint;
        }

        Label Section(string text)
        {
            var l = new Label { Text = text, AutoSize = false, Width = P(W), Height = P(18), TextAlign = ContentAlignment.MiddleCenter, ForeColor = SectionFg, BackColor = Color.Transparent, Font = smallFont, Margin = new Padding(0, P(4), 0, P(1)) };
            Draggable(l);
            return l;
        }

        Row MakeRow(OutputInfo o)
        {
            var r = new Row();
            r.P = new SlantPanel { Width = P(W), Height = P(32), Cut = P(6), Margin = new Padding(0, 0, 0, P(3)) };
            r.Star = MkSlant("\uE734", 14, 5, 20, 22, iconFont, 0);
            r.Dot = new Label { Text = "\u25CF", Left = P(34), Top = P(6), Width = P(12), Height = P(20), TextAlign = ContentAlignment.MiddleCenter, Font = smallFont, BackColor = Color.Transparent };
            r.Title = new Label { Left = P(48), Top = P(6), Width = P(148), Height = P(20), AutoEllipsis = true, TextAlign = ContentAlignment.MiddleLeft, Font = uiFont, BackColor = Color.Transparent };
            r.Mic = MkSlant("\uE720", 198, 5, 24, 22, iconFont, 0);
            r.Use = MkSlant("USE", 226, 5, 54, 22, smallFont, 4);
            r.Conn = MkSlant("CONNECT", 284, 5, 64, 22, smallFont, 4);
            r.Lock = MkSlant("\uE785", 350, 5, 20, 22, iconFont, 0);
            string id = o.Id;
            r.Use.Click += (s, e) => OnUse(id);
            r.Conn.Click += (s, e) => OnConn(id);
            r.Lock.Click += (s, e) => OnLock(id);
            r.Star.Click += (s, e) => OnStar(id);
            r.Mic.Click += (s, e) => OnMic(id);
            r.P.Controls.AddRange(new Control[] { r.Star, r.Dot, r.Title, r.Mic, r.Use, r.Conn, r.Lock });
            Draggable(r.P); Draggable(r.Dot); Draggable(r.Title);
            return r;
        }

        void UpdateRow(Row r, OutputInfo o)
        {
            r.Info = o;
            bool sel = o.IsDefault && o.IsActive;
            int theme = sel ? 1 : 0;
            Color fill = sel ? SelFill : RowFill;
            if (r.Theme != theme)
            {
                r.Theme = theme;
                r.P.Fill = fill; r.P.Edge = sel ? SelEdge : RowEdge; r.P.Invalidate(true);
            }
            Color fg = sel ? SelFg : (o.IsActive ? Fg : Dim);
            Color iconHover = sel ? SelIconHover : IconHover;
            Color btnFill = sel ? SelFg : BtnFill, btnHover = sel ? SelBtnHover : BtnHover, btnFg = sel ? SelBtnFg : BtnFg;
            Color off = sel ? SelDim : IconOff, on = sel ? SelFg : OnIcon;

            Set(r.Dot, o.IsActive ? (sel ? SelGreen : Green) : off, null);
            string t = o.Name.ToUpperInvariant();
            if (r.Title.Text != t) { r.Title.Text = t; tip.SetToolTip(r.Title, o.Name); }
            if (r.Title.ForeColor != fg) r.Title.ForeColor = fg;

            r.Use.SetText(sel ? "USING" : "USE");
            r.Use.Style(fill, btnFill, btnHover, sel ? Color.Empty : BtnEdge, o.IsActive ? btnFg : Dim);

            if (r.Conn.Visible != o.IsBt) r.Conn.Visible = o.IsBt;
            bool b; lock (busy) b = busy.Contains(o.Id);
            r.Conn.SetText(b ? "..." : (o.IsActive ? "DISCONNECT" : "CONNECT"));
            r.Conn.Style(fill, btnFill, btnHover, sel ? Color.Empty : BtnEdge, btnFg);

            bool showMic = HasBtcom && o.IsBt && o.Mac != null;
            if (r.Mic.Visible != showMic) r.Mic.Visible = showMic;
            bool mb; lock (busy) mb = busy.Contains("mic:" + o.Id);
            r.Mic.SetText(mb ? "\uE895" : (o.HandsFree ? "\uE720" : "\uEC54"));
            r.Mic.Style(fill, Color.Empty, iconHover, Color.Empty, mb ? fg : (o.HandsFree ? on : off));
            tip.SetToolTip(r.Mic, mb ? "Applying..." : (o.HandsFree
                ? "Mic ON (hands-free). Connect is slower (~18 s). Click to turn off."
                : "Mic OFF: fast connect. Click to turn hands-free on."));

            bool pinned = pins.Contains(o.Name);
            r.Star.SetText(pinned ? "\uE735" : "\uE734");
            r.Star.Style(fill, Color.Empty, iconHover, Color.Empty, pinned ? (sel ? SelFg : Gold) : off);
            tip.SetToolTip(r.Star, pinned ? "Pinned (click to unpin)" : "Pin this output");

            bool locked = lockedName != null && lockedName == o.Name;
            r.Lock.SetText(locked ? "\uE72E" : "\uE785");
            r.Lock.Style(fill, Color.Empty, iconHover, Color.Empty, locked ? on : off);
            tip.SetToolTip(r.Lock, locked ? "Locked as default output (click to unlock)" : "Lock as default output");
        }

        static void Set(Label l, Color fg, string text)
        {
            if (l.ForeColor != fg) l.ForeColor = fg;
            if (text != null && l.Text != text) l.Text = text;
        }

        Slant MkSlant(string text, int x, int y, int w, int h, Font f, int cut)
        {
            return new Slant { Text = text, Left = P(x), Top = P(y), Width = P(w), Height = P(h), Font = f, Cut = cut == 0 ? 0 : (int)Math.Round(P(h) * 0.18), ForeColor = Fg };
        }

        Slant MkTab(string text, int x, int w)
        {
            return new Slant { Text = text, Left = P(x - 2), Top = P(0), Width = P(w + 4), Height = P(2) + P(22) + P(6), Font = smallFont, Inset = P(2), Notch = P(5), Cut = (int)Math.Round(P(22) * 0.18), ForeColor = Fg };
        }

        bool Filtering { get { return !showAll && pins.Count > 0; } }

        void PaintTabs()
        {
            bool p = Filtering;
            pinTab.Marker = p; allTab.Marker = !p;
            pinTab.Style(Bg, p ? TabOn : RowFill, p ? TabOnHover : BtnHover, p ? TabOnEdge : RowEdge, p ? SelFg : TabFg);
            allTab.Style(Bg, !p ? TabOn : RowFill, !p ? TabOnHover : BtnHover, !p ? TabOnEdge : RowEdge, !p ? SelFg : TabFg);
            tip.SetToolTip(pinTab, pins.Count == 0 ? "Star outputs to pin them" : "Show pinned outputs");
            tip.SetToolTip(allTab, "Show all outputs");
        }

        void PaintTopBtn()
        {
            topBtn.SetText(TopMost ? "\uE840" : "\uE718");
            topBtn.Style(Band, BandBtn, BandHover, BandBtnEdge, TopMost ? OnIcon : TabFg);
            tip.SetToolTip(topBtn, TopMost ? "Always on top: ON" : "Always on top: OFF");
        }

        void Draggable(Control c)
        {
            c.MouseDown += (s, e) =>
            {
                if (e.Button != MouseButtons.Left) return;
                ReleaseCapture();
                SendMessage(Handle, 0xA1 /*WM_NCLBUTTONDOWN*/, (IntPtr)2 /*HTCAPTION*/, IntPtr.Zero);
                SaveCfg();
            };
        }

        // ---- actions ----
        void OnUse(string id)
        {
            Row r;
            if (!rows.TryGetValue(id, out r) || r.Info == null) return;
            if (!r.Info.IsActive) { status.Text = "Connect it first."; return; }
            string name = r.Info.Name;
            Mta(() => { Bt.SetDefaultOutput(id); SetStatus("Default output: " + name); });
        }

        void OnConn(string id)
        {
            Row r;
            if (!rows.TryGetValue(id, out r) || r.Info == null || !r.Info.IsBt) return;
            var info = r.Info;
            lock (busy) { if (!busy.Add(id)) return; }
            UpdateRow(r, info);
            Mta(() =>
            {
                try
                {
                    if (info.IsActive)
                    {
                        Log("disconnect -> " + info.KsPath);
                        int dhr = Bt.SendKsPath(info.KsPath, 1);
                        Log("disconnect returned 0x" + dhr.ToString("X8"));
                        SetStatus("Disconnected " + info.Name);
                        return;
                    }
                    var sw = Stopwatch.StartNew();
                    SetStatus("Connecting " + info.Name + "...");
                    Log("reconnect -> " + info.KsPath);
                    int hr = Bt.SendKsPath(info.KsPath, 0);
                    Log("reconnect returned 0x" + hr.ToString("X8") + " after " + sw.ElapsedMilliseconds + " ms");
                    if (hr != 0) { SetStatus("Connect failed (0x" + hr.ToString("X8") + ")"); return; }
                    int last = -2;
                    while (sw.ElapsedMilliseconds < 30000)
                    {
                        int st = Bt.StateOf(id);
                        if (st != last) { Log("  state " + st + " at " + sw.ElapsedMilliseconds + " ms"); last = st; }
                        if (st == 1)
                        {
                            Bt.SetDefaultOutput(id);
                            Log("  set default at " + sw.ElapsedMilliseconds + " ms");
                            wake.Set();  // refresh the list now instead of on the next 1 s tick
                            Bt.RememberMac(info.Mac);
                            SetStatus("Connected " + info.Name + " in " + (sw.ElapsedMilliseconds / 1000.0).ToString("0.0") + " s");
                            // Windows sometimes switches the default again right after a device connects.
                            // Watch for a few seconds and switch back if that happens.
                            var guard = Stopwatch.StartNew();
                            while (guard.ElapsedMilliseconds < 6000)
                            {
                                Thread.Sleep(150);
                                string cur = Bt.DefaultOutputId();
                                if (cur != null && !string.Equals(cur, id, StringComparison.OrdinalIgnoreCase))
                                {
                                    Log("  Windows changed default at " + sw.ElapsedMilliseconds + " ms, switching back");
                                    Bt.SetDefaultOutput(id);
                                    wake.Set();
                                }
                            }
                            return;
                        }
                        Thread.Sleep(100);
                    }
                    SetStatus("Timed out connecting " + info.Name + ". Is it on and free?");
                }
                finally { lock (busy) { busy.Remove(id); seenActive.Remove(id); } }
            });
        }

        // Turns the device's hands-free (mic) profile on/off with btcom (service 111E).
        void OnMic(string id)
        {
            Row r;
            if (!rows.TryGetValue(id, out r) || r.Info == null || !r.Info.IsBt || r.Info.Mac == null) return;
            var info = r.Info;
            string key = "mic:" + id;
            bool turnOn = !info.HandsFree;
            string q = turnOn
                ? "Turn the mic (hands-free) ON for " + info.Name + "?\n\nThe headset mic will work on this PC, but connecting will take about 20 seconds longer."
                : "Turn the mic (hands-free) OFF for " + info.Name + "?\n\nConnecting will be fast again (about 3 seconds), but the headset mic won't work on this PC.";
            if (MessageBox.Show(this, q, "Audio Widget", MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
            lock (busy) { if (!busy.Add(key)) return; }
            UpdateRow(r, info);
            Mta(() =>
            {
                try
                {
                    SetStatus((turnOn ? "Turning mic ON for " : "Turning mic OFF for ") + info.Name + "...");
                    string args = "-b \"" + info.Mac + "\" " + (turnOn ? "-c" : "-r") + " -s111e";
                    Log("btcom " + args);
                    string output; int code = RunBtcom(args, out output);
                    Log("btcom exit " + code + ": " + output.Trim());
                    if (code == -2) { SetStatus("btcom not found. Is it installed and on PATH?"); return; }
                    if (code != 0) { SetStatus("Mic change failed (btcom code " + code + ")"); return; }
                    var sw = Stopwatch.StartNew();
                    while (sw.ElapsedMilliseconds < 20000)
                    {
                        var o = Bt.Snapshot().Find(x => x.Id == id);
                        if (o != null && o.HandsFree == turnOn) break;
                        Thread.Sleep(500);
                    }
                    SetStatus(turnOn
                        ? "Mic ON for " + info.Name + ". Connect will take ~18 s."
                        : "Mic OFF for " + info.Name + ". Fast connect restored.");
                }
                finally { lock (busy) busy.Remove(key); }
            });
        }

        internal static int RunBtcom(string args, out string output)
        {
            output = "";
            try
            {
                var psi = new ProcessStartInfo("btcom", args)
                {
                    UseShellExecute = false, CreateNoWindow = true,
                    RedirectStandardOutput = true, RedirectStandardError = true
                };
                using (var p = Process.Start(psi))
                {
                    var err = p.StandardError.ReadToEndAsync();
                    output = p.StandardOutput.ReadToEnd();
                    if (!p.WaitForExit(60000)) { try { p.Kill(); } catch { } return -1; }
                    output += err.Result;
                    return p.ExitCode;
                }
            }
            catch (System.ComponentModel.Win32Exception) { return -2; }
        }

        void OnStar(string id)
        {
            Row r;
            if (!rows.TryGetValue(id, out r) || r.Info == null) return;
            string name = r.Info.Name;
            if (!pins.Remove(name)) pins.Add(name);
            SaveCfg();
            PaintTabs();
            UpdateRow(r, r.Info);
            order = new List<string>();
            wake.Set();
        }

        void OnLock(string id)
        {
            Row r;
            if (!rows.TryGetValue(id, out r) || r.Info == null) return;
            string name = r.Info.Name;
            lockedName = (lockedName == name) ? null : name;
            SaveCfg();
            status.Text = lockedName != null ? "Locked: " + name + " stays default while connected" : "Unlocked";
            foreach (var row in rows.Values) if (row.Info != null) UpdateRow(row, row.Info);
            wake.Set();
        }

        // ---- settings (position, always-on-top, lock, pins) next to the script ----
        void LoadCfg(out bool top)
        {
            top = false; savedLoc = null;
            try
            {
                if (!File.Exists(cfgPath)) return;
                int x = int.MinValue, y = int.MinValue;
                foreach (var line in File.ReadAllLines(cfgPath))
                {
                    int i = line.IndexOf('=');
                    if (i < 0) continue;
                    string k = line.Substring(0, i), v = line.Substring(i + 1);
                    if (k == "x") int.TryParse(v, out x);
                    else if (k == "y") int.TryParse(v, out y);
                    else if (k == "top") top = v == "1";
                    else if (k == "lock" && v.Length > 0) lockedName = v;
                    else if (k == "all") showAll = v == "1";
                    else if (k == "pins") foreach (var n in v.Split('|')) if (n.Length > 0) pins.Add(n);
                }
                if (x != int.MinValue && y != int.MinValue) savedLoc = new Point(x, y);
            }
            catch { }
        }

        void SaveCfg()
        {
            try
            {
                File.WriteAllLines(cfgPath, new[] { "x=" + Left, "y=" + Top, "top=" + (TopMost ? "1" : "0"), "lock=" + (lockedName ?? ""), "all=" + (showAll ? "1" : "0"), "pins=" + string.Join("|", pins) });
            }
            catch { }
        }
    }
}
'@

# Compile once and cache the DLL next to the script, so later runs start fast.
# (Bump the version in the file name if you edit the C# above.)
$dll = Join-Path $PSScriptRoot 'BtAudioForce.v16.dll'
if (-not ('BtAudioForce.Bt' -as [type])) {
    if (-not (Test-Path $dll)) {
        Add-Type -TypeDefinition $src -OutputAssembly $dll -OutputType Library -ReferencedAssemblies System.Windows.Forms, System.Drawing
    }
    Add-Type -Path $dll
}

switch ($Action) {
    'list' {
        [BtAudioForce.Bt]::List() | Format-List Name, State, IsA2dp, EndpointId, BtDriverPath
        exit 0
    }
    'connect'    { exit [BtAudioForce.Bt]::Connect($Name, $Mac, $TimeoutSec * 1000) }
    'disconnect' { exit [BtAudioForce.Bt]::Disconnect($Name, $Mac) }
    'watch'      { exit [BtAudioForce.Bt]::Watch($Name, $Mac, 30) }
    'default'    { exit [BtAudioForce.Bt]::SetDefaultByName($Name) }
    'keep'       { exit [BtAudioForce.Bt]::Keep($Name, 1000) }
    'mic-on'     { exit [BtAudioForce.Bt]::Mic($Name, $Mac, $true) }
    'mic-off'    { exit [BtAudioForce.Bt]::Mic($Name, $Mac, $false) }
    'gui'        { [BtAudioForce.Widget]::Start((Join-Path $PSScriptRoot 'widget.cfg')); exit 0 }
}
