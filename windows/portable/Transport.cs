// The supervised app invokes the same fixed launcher as a restricted helper.
// It only prepares an inactive, signed slot. The current program keeps running.
using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Threading;

internal static class Transport {
    static volatile bool cancelled;
    static volatile HttpWebRequest request;

    static void Report(string status) {
        Console.Out.WriteLine(status);
        Console.Out.Flush();
    }

    static void CheckCancel() {
        if (cancelled) throw new OperationCanceledException();
    }

    // Production always fetches assets from the official release, including
    // after preview is replaced. Both files must match the user's pinned offer.
    static Uri Source(Package.Offer offer, string name) {
#if PORTABLE_TEST
        int port;
        if (Int32.TryParse(Environment.GetEnvironmentVariable("FQ_TEST_PORT"), out port)
            && port > 1024 && port <= 65535)
            return new Uri("http://127.0.0.1:" + port + "/" + name);
        throw new InvalidOperationException("missing test server");
#else
        return new Uri("https://github.com/ch6vip/novel-sound/releases/download/" +
                       offer.Target.Tag + "/" + name);
#endif
    }

    static void Fetch(Package.Offer offer, string name, string dst, long size, long offset = 0) {
        long limit = size == 0 ? 65536 : size;
        Uri url = Source(offer, name);
        ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
        for (int hop = 0; hop <= 2; hop++) {
            CheckCancel();
            var get = (HttpWebRequest)WebRequest.Create(url);
            request = get;
            get.Method = "GET";
            get.UserAgent = "fqapp-windows-portable";
            get.AllowAutoRedirect = false;
            get.UseDefaultCredentials = false;
            get.Timeout = 15000;
            get.ReadWriteTimeout = 20000;
            if (offset > 0) get.AddRange(offset);
            if (url.IsLoopback) get.Proxy = null;
            using (var response = (HttpWebResponse)get.GetResponse()) {
                int status = (int)response.StatusCode;
                if (status == 301 || status == 302 || status == 307 || status == 308) {
                    Uri next;
                    if (url.IsLoopback ||
                        !Uri.TryCreate(response.Headers["Location"], UriKind.Absolute, out next) ||
                        next.Scheme != "https" || !next.IsDefaultPort || next.UserInfo != "" ||
                        next.Host != "release-assets.githubusercontent.com")
                        throw new InvalidDataException("redirect outside release storage");
                    url = next;
                    continue;
                }
                if (status == 206) {
                    string expected = String.Format(CultureInfo.InvariantCulture,
                        "bytes {0}-{1}/{2}", offset, size - 1, size);
                    if (offset == 0 || response.Headers["Content-Range"] != expected)
                        throw new InvalidDataException("invalid range");
                } else if (status == 200) {
                    // A server may ignore Range. Never append a full response.
                    if (response.Headers["Content-Range"] != null)
                        throw new InvalidDataException("unexpected range");
                    offset = 0;
                } else throw new WebException("unexpected HTTP status");
                if (response.ContentLength > limit - offset ||
                    (size > 0 && response.ContentLength >= 0 && response.ContentLength != size - offset))
                    throw new InvalidDataException("unexpected file length");
                using (Stream input = response.GetResponseStream())
                    Copy(input, dst, size, limit, offset);
                return;
            }
        }
        throw new InvalidDataException("redirect limit");
    }

    // GetFileAttributes alone cannot distinguish a hard link from a new
    // download. Check the exact handle before appending to a previous file.
    [StructLayout(LayoutKind.Explicit, Size = 52)]
    struct FileInfoByHandle {
        [FieldOffset(0)] internal FileAttributes Attributes;
        [FieldOffset(40)] internal uint Links;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandle(
        Microsoft.Win32.SafeHandles.SafeFileHandle file, out FileInfoByHandle info);

    static void Copy(Stream input, string dst, long size, long limit, long offset = 0) {
        byte[] buffer = new byte[131072];
        var elapsed = Stopwatch.StartNew();
        long count = offset, last = offset;
        Package.CheckPath(dst);
        if (offset == 0 && size > 0 && File.Exists(dst)) File.Delete(dst);
        var mode = offset == 0 ? FileMode.CreateNew : FileMode.Open;
        using (var output = new FileStream(dst, mode, FileAccess.Write, FileShare.None)) {
            if (offset > 0) {
                FileInfoByHandle info;
                if (!GetFileInformationByHandle(output.SafeFileHandle, out info) ||
                    info.Links != 1 || (info.Attributes & FileAttributes.ReparsePoint) != 0 ||
                    output.Length != offset)
                    throw new InvalidDataException("unsafe download checkpoint");
                output.Position = offset;
                Report("RESUMED " + offset + " " + size);
            }
            for (;;) {
                CheckCancel();
                if (elapsed.Elapsed.TotalMinutes > 12) throw new WebException("deadline");
                int n = input.Read(buffer, 0, buffer.Length);
                if (n == 0) break;
                count += n;
                if (count > limit) throw new InvalidDataException("response too large");
                output.Write(buffer, 0, n);
                if (size > 0 && (count == size || count - last >= 524288)) {
                    output.Flush(true);
                    Report("PROGRESS " + count + " " + size);
                    last = count;
                }
            }
            if (count == 0 || (size > 0 && count != size))
                throw new WebException("incomplete transfer");
            output.Flush(true);
        }
    }

    static void FetchArchive(Package.Offer offer, string state, string zip, long bytes) {
        // VerifyFeed already authenticated the precise ZIP hash, byte count,
        // target inventory and allowable source inventories. Only use that
        // envelope's checkpoint. The staging lease serializes all writers.
        var part = Path.Combine(state, offer.FeedHash + ".part");
        Package.CheckPath(part);
        try {
            long offset = File.Exists(part) ? new FileInfo(part).Length : 0;
            if (offset > bytes) throw new InvalidDataException("oversized download checkpoint");
            if (offset < bytes) Fetch(offer, offer.Target.Archive, part, bytes, offset);
            else Report("PROGRESS " + bytes + " " + bytes);
            Package.CheckPath(part);
            // Moving to the helper's private directory also makes digest
            // failures non-resumable. Extract hashes the complete ZIP again.
            File.Move(part, zip);
        } catch (Exception e) {
            // Preserve a short file after a connection drop or process kill.
            if (e is InvalidDataException || cancelled) {
                Package.CheckPath(part);
                File.Delete(part);
            }
            throw;
        }
    }

    static void RemoveWork(string path) {
        Package.CheckPath(path);
        foreach (string entry in Directory.EnumerateFileSystemEntries(path)) {
            Package.CheckPath(entry);
            if (Directory.Exists(entry)) RemoveWork(entry);
            else File.Delete(entry);
        }
        Directory.Delete(path);
    }

    static void Active(string state, string slot, string source) {
        var active = Path.Combine(state, "active");
        var committed = Path.Combine(state, "committed");
        Package.CheckPath(active);
        Package.CheckPath(committed);
        string id = Environment.GetEnvironmentVariable("FQ_PORTABLE_ID");
        if ((slot != "A" && slot != "B") || File.ReadAllText(active).Trim() != slot ||
            File.ReadAllText(committed).Trim() != slot + " " + id ||
            File.Exists(Path.Combine(state, "request")) || Package.VerifySlot(source) != id)
            throw new InvalidOperationException("session no longer active");
    }

    static int Prepare(string root, string state, string tmp, bool stage, Package.Offer offer) {
        string slot = Environment.GetEnvironmentVariable("FQ_PORTABLE_SLOT");
        if ((slot != "A" && slot != "B") || root != Environment.GetEnvironmentVariable("FQ_PORTABLE_ROOT"))
            throw new InvalidOperationException("not a supervised session");
        string next = slot == "A" ? "B" : "A";
        string source = Path.Combine(root, "versions", slot);
        string target = Path.Combine(root, "versions", next);
        string approval = Path.Combine(state, next + ".signed");
        string manifest = Path.Combine(tmp, "feed.signed");
        string zip = Path.Combine(tmp, "program.zip");
        string fresh = Path.Combine(tmp, "verified");
        Active(state, slot, source);
        Package.CheckPath(target);
        Package.CheckPath(approval);
        Fetch(offer, offer.Target.Archive + ".signed", manifest, 0);
        long bytes = Package.VerifyFeed(manifest, source, offer);
        CheckCancel();
        Report("AVAILABLE " + bytes);
        if (!stage) return 0;
        string previousFailure = Path.Combine(state, "rollback.txt");
        Package.CheckPath(previousFailure);
        FetchArchive(offer, state, zip, bytes);
        CheckCancel();
        Report("VERIFY");
        Directory.CreateDirectory(fresh);
        Package.Extract(manifest, source, zip, fresh, offer);
        CheckCancel();
        Active(state, slot, source);
        // Never overwrite an unfamiliar folder. An intact signed slot can
        // be retired. If Windows has removed a DLL, preserve the damaged
        // directory intact and permit another download.
        if (Directory.Exists(target)) {
            var installed = Path.Combine(target, Package.Index);
            Package.VerifyInventory(installed);
            bool intact = false;
            try { Package.VerifySlot(target); intact = true; }
            catch (InvalidDataException) { }
            catch (FileNotFoundException) { }
            catch (DirectoryNotFoundException) { }
            Directory.Move(target, intact ? Path.Combine(tmp, "retired") :
                Path.Combine(state, "rejected-" + Guid.NewGuid().ToString("N")));
        }
        // Authorization must survive a restart. No request is issued by
        // Dart until both files and the replacement directory are in place.
        if (File.Exists(approval)) File.Replace(manifest, approval, null);
        else File.Move(manifest, approval);
        Directory.Move(fresh, target);
        if (File.Exists(previousFailure)) File.Delete(previousFailure);
        Report("STAGED");
        return 0;
    }

    public static int Run(string root, string[] args) {
        if (args.Length != 9 || (args[0] != "--check" && args[0] != "--stage")) return 2;
        try {
            var offer = new Package.Offer(args);
            string state = Path.Combine(root, "state");
            Package.CheckPath(state);
            string lease = Path.Combine(state, "staging.lock");
            Package.CheckPath(lease);
            using (File.Open(lease, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None)) {
                string tmp = Path.Combine(state, "transfer-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(tmp);
                try {
                    ThreadPool.QueueUserWorkItem(delegate {
                        try {
                            if (Console.ReadLine() == "cancel") {
                                cancelled = true;
                                var current = request;
                                if (current != null) current.Abort();
                            }
                        } catch (Exception) { }
                    });
                    return Prepare(root, state, tmp, args[0] == "--stage", offer);
                } finally {
                    try { RemoveWork(tmp); } catch (Exception) { }
                }
            }
        } catch (Exception e) {
            if (cancelled || e is OperationCanceledException) return 20;
            string reason =
                e is WebException ? "NETWORK" :
                e is UnauthorizedAccessException ? "ACCESS" :
                e is InvalidOperationException ? "BUSY" :
                e is IOException && !(e is InvalidDataException) ? "IO" : "VERIFY";
            Report("ERROR " + reason);
            return 21;
        }
    }
}
