using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace PhotoMyneLauncher
{
    internal sealed class JobObject : IDisposable
    {
        private const int JobObjectExtendedLimitInformation = 9;
        private const uint JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x2000;

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr CreateJobObject(IntPtr lpJobAttributes, string lpName);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetInformationJobObject(
            IntPtr hJob,
            int jobObjectInfoClass,
            IntPtr lpJobObjectInfo,
            uint cbJobObjectInfoLength
        );

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool CloseHandle(IntPtr hObject);

        [StructLayout(LayoutKind.Sequential)]
        private struct JOBOBJECT_BASIC_LIMIT_INFORMATION
        {
            public long PerProcessUserTimeLimit;
            public long PerJobUserTimeLimit;
            public uint LimitFlags;
            public UIntPtr MinimumWorkingSetSize;
            public UIntPtr MaximumWorkingSetSize;
            public uint ActiveProcessLimit;
            public UIntPtr Affinity;
            public uint PriorityClass;
            public uint SchedulingClass;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct IO_COUNTERS
        {
            public ulong ReadOperationCount;
            public ulong WriteOperationCount;
            public ulong OtherOperationCount;
            public ulong ReadTransferCount;
            public ulong WriteTransferCount;
            public ulong OtherTransferCount;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        {
            public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
            public IO_COUNTERS IoInfo;
            public UIntPtr ProcessMemoryLimit;
            public UIntPtr JobMemoryLimit;
            public UIntPtr PeakProcessMemoryUsed;
            public UIntPtr PeakJobMemoryUsed;
        }

        private IntPtr _handle;

        public JobObject()
        {
            _handle = CreateJobObject(IntPtr.Zero, null);
            if (_handle == IntPtr.Zero)
            {
                return;
            }

            var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
            info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;

            int length = Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));
            IntPtr ptr = Marshal.AllocHGlobal(length);
            try
            {
                Marshal.StructureToPtr(info, ptr, false);
                SetInformationJobObject(_handle, JobObjectExtendedLimitInformation, ptr, (uint)length);
            }
            finally
            {
                Marshal.FreeHGlobal(ptr);
            }
        }

        public void AddProcess(Process process)
        {
            if (_handle != IntPtr.Zero && process != null && !process.HasExited)
            {
                AssignProcessToJobObject(_handle, process.Handle);
            }
        }

        public void Dispose()
        {
            if (_handle != IntPtr.Zero)
            {
                CloseHandle(_handle);
                _handle = IntPtr.Zero;
            }
        }
    }

    internal static class Program
    {
        private const int DefaultPort = 8742;

        [STAThread]
        private static int Main(string[] args)
        {
            bool checkBackendOnly = false;
            if (args != null)
            {
                for (int i = 0; i < args.Length; i++)
                {
                    if (string.Equals(args[i], "--check-backend", StringComparison.OrdinalIgnoreCase))
                    {
                        checkBackendOnly = true;
                        break;
                    }
                }
            }

            string rootDir = AppDomain.CurrentDomain.BaseDirectory;
            string backendDir = Path.Combine(rootDir, "backend");
            if (!Directory.Exists(backendDir) || !File.Exists(Path.Combine(backendDir, "app", "main.py")))
            {
                ShowError(
                    "Backend klasörü bulunamadı:\n" + backendDir +
                    "\n\nPhotoMyne.exe uygulamasını proje kök klasöründen çalıştırın.",
                    checkBackendOnly
                );
                return 1;
            }

            int port = ResolvePort();
            string healthUrl = "http://127.0.0.1:" + port + "/api/v1/health";
            string logPath = Path.Combine(backendDir, "server.log");

            Process backendProc = null;
            JobObject job = null;
            StreamWriter logWriter = null;
            object logLock = new object();

            try
            {
                job = new JobObject();

                if (!IsBackendHealthy(healthUrl))
                {
                    string pythonExe = ResolvePythonExe(backendDir);
                    logWriter = new StreamWriter(logPath, false, Encoding.UTF8);
                    logWriter.AutoFlush = true;

                    var startInfo = new ProcessStartInfo
                    {
                        FileName = pythonExe,
                        Arguments = "-m uvicorn app.main:app --host 127.0.0.1 --port " + port,
                        WorkingDirectory = backendDir,
                        UseShellExecute = false,
                        CreateNoWindow = true,
                        RedirectStandardOutput = true,
                        RedirectStandardError = true
                    };

                    backendProc = new Process();
                    backendProc.StartInfo = startInfo;
                    backendProc.OutputDataReceived += delegate(object sender, DataReceivedEventArgs e)
                    {
                        if (!string.IsNullOrEmpty(e.Data))
                        {
                            lock (logLock)
                            {
                                try { logWriter.WriteLine(e.Data); } catch { }
                            }
                        }
                    };
                    backendProc.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e)
                    {
                        if (!string.IsNullOrEmpty(e.Data))
                        {
                            lock (logLock)
                            {
                                try { logWriter.WriteLine(e.Data); } catch { }
                            }
                        }
                    };

                    backendProc.Start();
                    job.AddProcess(backendProc);
                    backendProc.BeginOutputReadLine();
                    backendProc.BeginErrorReadLine();

                    DateTime deadline = DateTime.UtcNow.AddSeconds(20);
                    bool ready = false;
                    while (DateTime.UtcNow < deadline)
                    {
                        if (backendProc.HasExited)
                        {
                            ShowError(
                                "FastAPI sunucusu başlatılamadı (çıkış kodu: " + backendProc.ExitCode + ").\n\nDetaylar için:\n" + logPath,
                                checkBackendOnly
                            );
                            return 1;
                        }

                        if (IsBackendHealthy(healthUrl))
                        {
                            ready = true;
                            break;
                        }
                        Thread.Sleep(350);
                    }

                    if (!ready)
                    {
                        ShowError(
                            "FastAPI sunucusu 20 saniye içinde yanıt vermedi.\n\nDetaylar için:\n" + logPath,
                            checkBackendOnly
                        );
                        return 1;
                    }
                }

                if (checkBackendOnly)
                {
                    File.WriteAllText(Path.Combine(backendDir, "launcher_check.txt"), "OK", Encoding.UTF8);
                    return 0;
                }

                string frontendExe = ResolveFrontendExe(rootDir);
                if (frontendExe == null)
                {
                    ShowError(
                        "Windows masaüstü uygulaması (photomyne_app.exe) bulunamadı.\n\nLütfen frontend klasöründe şu komutu çalıştırın:\nflutter build windows --release",
                        false
                    );
                    return 1;
                }

                var frontendInfo = new ProcessStartInfo
                {
                    FileName = frontendExe,
                    WorkingDirectory = Path.GetDirectoryName(frontendExe),
                    UseShellExecute = false
                };

                using (Process frontendProc = Process.Start(frontendInfo))
                {
                    if (frontendProc != null)
                    {
                        frontendProc.WaitForExit();
                    }
                }

                return 0;
            }
            catch (Exception ex)
            {
                ShowError("Başlatma hatası:\n" + ex.Message, checkBackendOnly);
                return 1;
            }
            finally
            {
                if (backendProc != null)
                {
                    try
                    {
                        if (!backendProc.HasExited)
                        {
                            backendProc.Kill();
                            backendProc.WaitForExit(3000);
                        }
                    }
                    catch { }
                    try { backendProc.Dispose(); } catch { }
                }

                if (job != null)
                {
                    try { job.Dispose(); } catch { }
                }

                if (logWriter != null)
                {
                    lock (logLock)
                    {
                        try { logWriter.Dispose(); } catch { }
                    }
                }
            }
        }

        private static int ResolvePort()
        {
            string raw = Environment.GetEnvironmentVariable("PHOTOMYNE_PORT");
            int parsed;
            if (!string.IsNullOrEmpty(raw) && int.TryParse(raw.Trim(), out parsed) && parsed > 0 && parsed <= 65535)
            {
                return parsed;
            }
            return DefaultPort;
        }

        private static string ResolvePythonExe(string backendDir)
        {
            string venvPython = Path.Combine(backendDir, ".venv", "Scripts", "python.exe");
            if (File.Exists(venvPython))
            {
                return venvPython;
            }
            return "python.exe";
        }

        private static string ResolveFrontendExe(string rootDir)
        {
            string releaseExe = Path.Combine(rootDir, "frontend", "build", "windows", "x64", "runner", "Release", "photomyne_app.exe");
            if (File.Exists(releaseExe))
            {
                return releaseExe;
            }
            string debugExe = Path.Combine(rootDir, "frontend", "build", "windows", "x64", "runner", "Debug", "photomyne_app.exe");
            if (File.Exists(debugExe))
            {
                return debugExe;
            }
            return null;
        }

        private static bool IsBackendHealthy(string healthUrl)
        {
            try
            {
                var req = (HttpWebRequest)WebRequest.Create(healthUrl);
                req.Method = "GET";
                req.Timeout = 1500;
                req.ReadWriteTimeout = 1500;
                using (var resp = (HttpWebResponse)req.GetResponse())
                {
                    return resp.StatusCode == HttpStatusCode.OK;
                }
            }
            catch
            {
                return false;
            }
        }

        private static void ShowError(string message, bool silent)
        {
            if (!silent)
            {
                MessageBox.Show(message, "PhotoMyne AI", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }
    }
}
