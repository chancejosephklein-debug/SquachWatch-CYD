// SquachWatch-PC radio helper.
//
// Reads the PC's real radios through the Windows Runtime APIs and prints one
// JSON object per line on stdout. The Python app turns these into commands
// for squachwatch-pc.exe, whose unmodified firmware detection engine does the
// signature matching and alerting.
//
//   {"t":"ble","addr":"AABBCCDDEEFF","at":1,"rssi":-62,"adv":0,"data":"020106..."}
//   {"t":"wifi","net":[{"bssid":"...","ssid":"...","rssi":-55,"ch":6,"enc":true}]}
//   {"t":"status","wifi":"ok|error|off|starting","ble":"ok|error|off","error":"..."}
//
// Active scanning on an ESP32 merges a scannable advertisement with its scan
// response before the firmware sees the result. Windows delivers those as two
// separate Received events, so this helper pairs them by address: a primary
// advert is held for 180 ms, merged with any scan response that arrives, then
// emitted once with the primary's advertisement type.
//
// Input commands on stdin (one per line):
//   wifi        trigger a WLAN scan now
//   wifi on|off enable / pause periodic WLAN scans
//   ble on|off  enable / pause the BLE watcher
//   quit        exit
using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.WiFi;
using Windows.Storage.Streams;

namespace RadioHelper
{
    internal static class Program
    {
        private static readonly object OutLock = new object();
        private static readonly object BleLock = new object();
        private static readonly CancellationTokenSource Cts = new CancellationTokenSource();
        private static readonly AutoResetEvent WifiNow = new AutoResetEvent(false);
        private static volatile bool _wifiEnabled = true;
        private static volatile bool _bleEnabled = true;

        private sealed class PendingAdv
        {
            public ulong Address;
            public int AddrType;
            public int Rssi;
            public int AdvType;
            public byte[] Data;
        }

        private const int BlePairMs = 180;
        private static readonly Dictionary<ulong, PendingAdv> BlePending = new Dictionary<ulong, PendingAdv>();

        private static void Emit(object payload)
        {
            string line = JsonSerializer.Serialize(payload);
            lock (OutLock)
            {
                Console.Out.WriteLine(line);
                Console.Out.Flush();
            }
        }

        private static string ErrorText(Exception ex)
        {
            Exception e = ex;
            while (e is AggregateException agg && agg.InnerException != null) e = agg.InnerException;
            if (e is UnauthorizedAccessException)
                return "Windows Location is off. Turn on Location for this PC and allow desktop apps to access your location to scan Wi-Fi.";
            if (e is FileNotFoundException || e is TypeLoadException)
                return "Windows Runtime radio APIs are not available on this PC.";
            if (e.HResult == unchecked((int)0x80070422) || e.Message.Contains("service cannot be started"))
                return "The Windows Bluetooth service is off. Enable Bluetooth in Windows Settings to scan BLE.";
            if (e.HResult == unchecked((int)0x80070005))
                return "Access denied by Windows. Check Location permission and Bluetooth access.";
            return e.Message;
        }

        private static int FreqToChannel(int kHz)
        {
            int mhz = kHz / 1000;
            if (mhz == 2484) return 14;
            if (mhz >= 2412 && mhz <= 2472) return (mhz - 2407) / 5;
            if (mhz >= 5000 && mhz <= 5900) return (mhz - 5000) / 5;
            if (mhz >= 5955 && mhz <= 7125) return (mhz - 5950) / 5;
            return 0;
        }

        // ----------------------------------------------------------- BLE

        // Map the WinRT advertisement type to the legacy HCI value the
        // firmware's NimBLE stub switches on (ADV_IND=0, DIRECT=1, SCAN_IND=2,
        // NONCONN_IND=3). ScanResponse is handled by the pairing code.
        private static int MapAdvType(BluetoothLEAdvertisementType t)
        {
            switch (t)
            {
                case BluetoothLEAdvertisementType.ConnectableUndirected: return 0x00;
                case BluetoothLEAdvertisementType.ConnectableDirected: return 0x01;
                case BluetoothLEAdvertisementType.ScannableUndirected: return 0x02;
                case BluetoothLEAdvertisementType.NonConnectableUndirected: return 0x03;
                default: return 0x03;
            }
        }

        // WinRT strips the AD length/type header from every DataSection; put
        // standard AD structures back so the firmware's raw-advert parser sees
        // what the radio received. Legacy BLE advert data is at most 62 bytes.
        private static byte[] ReadSections(BluetoothLEAdvertisement adv)
        {
            var bytes = new List<byte>(64);
            if (adv == null || adv.DataSections == null) return bytes.ToArray();
            foreach (var sec in adv.DataSections)
            {
                if (sec == null || sec.Data == null || sec.Data.Length == 0) continue;
                uint len = sec.Data.Length;
                if (len > 61) continue;
                if (bytes.Count + (int)len + 2 > 62) break;
                var buf = new byte[len];
                using (var reader = DataReader.FromBuffer(sec.Data))
                    reader.ReadBytes(buf);
                bytes.Add((byte)(len + 1));
                bytes.Add(sec.DataType);
                bytes.AddRange(buf);
            }
            return bytes.ToArray();
        }

        // Append complete AD structures from b while the merged payload fits
        // in 62 bytes. The primary advert stays first, so an advert's first
        // manufacturer block precedes a scan response's second one.
        private static byte[] MergePayload(byte[] primary, byte[] response)
        {
            var merged = new List<byte>(62);
            merged.AddRange(primary);
            int i = 0;
            while (i + 1 < response.Length)
            {
                int len = response[i];
                if (len == 0) { i++; continue; }
                int block = 1 + len;
                if (i + block > response.Length) break;
                if (merged.Count + block > 62) break;
                for (int k = 0; k < block; k++) merged.Add(response[i + k]);
                i += block;
            }
            return merged.ToArray();
        }

        private static void EmitBle(ulong address, int addrType, int rssi, int advType, byte[] data)
        {
            Emit(new
            {
                t = "ble",
                addr = address.ToString("X12"),
                at = addrType,
                rssi,
                adv = advType,
                data = Convert.ToHexString(data).ToLowerInvariant()
            });
        }

        private static void OnBlePacket(ulong address, int addrType, int rssi, int advType,
                                        byte[] data, bool isScanResponse)
        {
            if (!_bleEnabled || data == null || data.Length == 0) return;
            lock (BleLock)
            {
                if (!_bleEnabled) return;
                PendingAdv pending;
                if (BlePending.TryGetValue(address, out pending))
                {
                    if (!isScanResponse)
                    {
                        // Another primary advert in the same pairing window:
                        // keep the latest primary data, do not extend the
                        // 180 ms deadline.
                        pending.AddrType = addrType;
                        pending.Rssi = rssi;
                        pending.AdvType = advType;
                        pending.Data = data;
                        return;
                    }
                    byte[] merged = MergePayload(pending.Data, data);
                    BlePending.Remove(address);
                    EmitBle(address, pending.AddrType, rssi, pending.AdvType, merged);
                    return;
                }
                if (isScanResponse)
                {
                    // An unpaired scan response still carries useful AD data;
                    // emit it rather than dropping it.
                    EmitBle(address, addrType, rssi, 0x00, data);
                    return;
                }
                BlePending[address] = new PendingAdv
                {
                    Address = address, AddrType = addrType, Rssi = rssi,
                    AdvType = advType, Data = data
                };
                _ = FlushBleLater(address);
            }
        }

        private static async Task FlushBleLater(ulong address)
        {
            await Task.Delay(BlePairMs);
            PendingAdv pending = null;
            lock (BleLock)
            {
                if (BlePending.TryGetValue(address, out pending))
                    BlePending.Remove(address);
            }
            if (pending != null && _bleEnabled)
                EmitBle(pending.Address, pending.AddrType, pending.Rssi, pending.AdvType, pending.Data);
        }

        private static BluetoothLEAdvertisementWatcher _watcher;

        private static void StartBle()
        {
            try
            {
                _watcher = new BluetoothLEAdvertisementWatcher
                {
                    ScanningMode = BluetoothLEScanningMode.Active
                };
                _watcher.Received += (sender, e) =>
                {
                    if (!_bleEnabled) return;
                    try
                    {
                        bool isScanResponse = e.IsScanResponse ||
                            e.AdvertisementType == BluetoothLEAdvertisementType.ScanResponse;
                        byte[] data = ReadSections(e.Advertisement);
                        if (data.Length == 0) return;
                        int addrType = ((int)e.BluetoothAddressType == 1) ? 1 : 0;   // Random
                        OnBlePacket(e.BluetoothAddress, addrType, e.RawSignalStrengthInDBm,
                                    MapAdvType(e.AdvertisementType), data, isScanResponse);
                    }
                    catch (Exception ex)
                    {
                        Console.Error.WriteLine("[radio_helper] BLE event: " + ex.Message);
                    }
                };
                _watcher.Stopped += (sender, args) =>
                {
                    if (_bleEnabled && args.Error != BluetoothError.Success)
                        Emit(new { t = "status", ble = "error", error = "The Bluetooth LE watcher stopped: " + args.Error });
                };
                _watcher.Start();
                Emit(new { t = "status", ble = "ok", error = "" });
            }
            catch (Exception ex)
            {
                Emit(new { t = "status", ble = "error", error = ErrorText(ex) });
                Console.Error.WriteLine("[radio_helper] BLE unavailable: " + ex.Message);
            }
        }

        // Self-test for the adverts+scan-response pairing:
        //   radio_helper --ble-selftest
        // Feeds a primary advert and a scan response with different AD
        // structures and prints the merged BLE JSON line.
        private static void BleSelftest()
        {
            byte[] adv = { 0x03, 0x03, 0x0D, 0x18 };                  // 16-bit service UUID
            byte[] rsp = { 0x05, 0x09, 0x54, 0x65, 0x73, 0x74 };      // complete name "Test"
            OnBlePacket(0xAABBCCDDEEFF, 1, -55, 0x00, adv, false);
            OnBlePacket(0xAABBCCDDEEFF, 1, -52, 0x00, rsp, true);
            // No scan response: flushed after the pairing window.
            OnBlePacket(0x112233445566, 0, -70, 0x03, new byte[] { 0x02, 0x01, 0x06 }, false);
        }

        // ---------------------------------------------------------- Wi-Fi

        private static async Task WifiLoop()
        {
            WiFiAdapter adapter = null;
            while (!Cts.IsCancellationRequested)
            {
                try
                {
                    var adapters = await WiFiAdapter.FindAllAdaptersAsync().AsTask(Cts.Token);
                    if (adapters != null && adapters.Count > 0)
                    {
                        adapter = adapters[0];
                        Emit(new
                        {
                            t = "status",
                            wifi = "ok",
                            adapter = adapter.NetworkAdapter != null
                                ? adapter.NetworkAdapter.NetworkAdapterId.ToString()
                                : "Wi-Fi",
                            error = ""
                        });
                        break;
                    }
                    Emit(new { t = "status", wifi = "error", error = "No Wi-Fi adapter found." });
                }
                catch (OperationCanceledException) { return; }
                catch (Exception ex)
                {
                    Emit(new { t = "status", wifi = "error", error = ErrorText(ex) });
                    Console.Error.WriteLine("[radio_helper] Wi-Fi unavailable: " + ex.Message);
                }
                try { await Task.Delay(8000, Cts.Token); }
                catch (OperationCanceledException) { return; }
            }
            if (adapter == null) return;

            bool wifiOk = true;
            string lastError = "";
            while (!Cts.IsCancellationRequested)
            {
                try
                {
                    if (!_wifiEnabled)
                    {
                        await Task.Delay(400, Cts.Token);
                        continue;
                    }
                    try
                    {
                        var scan = adapter.ScanAsync().AsTask(Cts.Token);
                        var done = await Task.WhenAny(scan, Task.Delay(8000, Cts.Token));
                        if (done == scan) await scan;
                    }
                    catch (OperationCanceledException) { throw; }
                    catch (Exception ex)
                    {
                        string err = ErrorText(ex);
                        if (wifiOk || err != lastError)
                        {
                            Emit(new { t = "status", wifi = "error", error = err });
                            Console.Error.WriteLine("[radio_helper] Wi-Fi scan: " + ex.Message);
                        }
                        wifiOk = false;
                        lastError = err;
                        await Task.Delay(5000, Cts.Token);
                        continue;
                    }

                    // A later successful sweep clears an earlier error state.
                    if (!wifiOk)
                    {
                        Emit(new { t = "status", wifi = "ok", error = "" });
                        wifiOk = true;
                        lastError = "";
                    }

                    var report = adapter.NetworkReport;
                    var nets = new List<object>();
                    if (report != null && report.AvailableNetworks != null)
                    {
                        foreach (var n in report.AvailableNetworks)
                        {
                            if (n == null) continue;
                            int ch = FreqToChannel(n.ChannelCenterFrequencyInKilohertz);
                            string encName = "";
                            try
                            {
                                if (n.SecuritySettings != null)
                                    encName = n.SecuritySettings.NetworkEncryptionType.ToString();
                            }
                            catch { }
                            bool enc = !(encName == "None" || encName == "Unknown" || encName.Length == 0);
                            nets.Add(new
                            {
                                bssid = (n.Bssid ?? "").ToLowerInvariant(),
                                ssid = n.Ssid ?? "",
                                rssi = (int)Math.Round(n.NetworkRssiInDecibelMilliwatts),
                                ch,
                                enc
                            });
                        }
                    }
                    Emit(new { t = "wifi", net = nets });
                }
                catch (OperationCanceledException) { return; }
                catch (Exception ex)
                {
                    Emit(new { t = "status", wifi = "error", error = ErrorText(ex) });
                    Console.Error.WriteLine("[radio_helper] Wi-Fi loop: " + ex.Message);
                }

                // Sleep until the next periodic sweep, or an early "wifi" request.
                try { await Task.Run(() => WifiNow.WaitOne(2800), Cts.Token); }
                catch (OperationCanceledException) { return; }
            }
        }

        // ------------------------------------------------------- commands

        private static async Task ReadCommands()
        {
            try
            {
                string line;
                while ((line = await Console.In.ReadLineAsync()) != null)
                {
                    string cmd = line.Trim().ToLowerInvariant();
                    if (cmd == "quit" || cmd == "q") break;
                    if (cmd == "wifi") { WifiNow.Set(); continue; }
                    if (cmd == "wifi off")
                    {
                        _wifiEnabled = false;
                        Emit(new { t = "status", wifi = "off", error = "" });
                        continue;
                    }
                    if (cmd == "wifi on")
                    {
                        _wifiEnabled = true;
                        Emit(new { t = "status", wifi = "starting", error = "" });
                        WifiNow.Set();
                        continue;
                    }
                    if (cmd == "ble off")
                    {
                        _bleEnabled = false;
                        lock (BleLock) BlePending.Clear();
                        try { if (_watcher != null && _watcher.Status == BluetoothLEAdvertisementWatcherStatus.Started) _watcher.Stop(); } catch { }
                        Emit(new { t = "status", ble = "off", error = "" });
                        continue;
                    }
                    if (cmd == "ble on")
                    {
                        _bleEnabled = true;
                        try
                        {
                            if (_watcher == null) StartBle();
                            else if (_watcher.Status != BluetoothLEAdvertisementWatcherStatus.Started) _watcher.Start();
                            else Emit(new { t = "status", ble = "ok", error = "" });
                        }
                        catch (Exception ex) { Emit(new { t = "status", ble = "error", error = ErrorText(ex) }); }
                        continue;
                    }
                }
            }
            catch (Exception) { }
            Cts.Cancel();
        }

        private static async Task<int> Main(string[] args)
        {
            bool noBle = false, noWifi = false, selftest = false;
            foreach (string a in args)
            {
                if (a == "--no-ble") noBle = true;
                if (a == "--no-wifi") noWifi = true;
                if (a == "--ble-selftest") selftest = true;
            }
            Console.OutputEncoding = System.Text.Encoding.UTF8;
            if (selftest)
            {
                BleSelftest();
                await Task.Delay(BlePairMs + 80);
                return 0;
            }
            if (!noBle) StartBle();
            Task wifiTask = noWifi ? Task.CompletedTask : Task.Run(WifiLoop);
            Task cmdTask = Task.Run(ReadCommands);
            try { await Task.WhenAny(cmdTask, wifiTask, Task.Delay(Timeout.Infinite, Cts.Token)); }
            catch (OperationCanceledException) { }
            Cts.Cancel();
            try { if (_watcher != null) _watcher.Stop(); } catch { }
            return 0;
        }
    }
}
