// guildhall's Windows tray app: the Mac menu bar app (swift/) for the Windows taskbar.
//
// Built on the user's machine by `guildhall --set-tray on` with the C# compiler that ships
// with .NET Framework 4.8 (C# 5: no string interpolation, no ?.), and started at logon
// from the Startup folder. See src/platform/tray-win32.ts.
//
// Arguments:
//   --node <node.exe> --entry <dist\main.mjs> --config <config folder>   run the tray
//   --quit                       ask a running tray to exit, wait for it, exit 0
//   --self-test <folder>         read bar.json/usage.json there, draw every icon, print, exit
using System;
using System.IO;
using System.Threading;
using System.Windows.Forms;

namespace GuildhallTray
{
	static class Program
	{
		// Local\ names are per logon session, so two users on one PC each get their own tray.
		const string MutexName = "Local\\guildhall-tray";
		const string QuitName = "Local\\guildhall-tray-quit";

		[STAThread]
		static int Main(string[] args)
		{
			if (Has(args, "--quit")) return Quit();
			string selfTest = Arg(args, "--self-test");
			if (selfTest != null) return SelfTest.Run(selfTest);

			string config = Arg(args, "--config") ?? Paths.DefaultConfig();
			var tools = new Tools(Arg(args, "--node"), Arg(args, "--entry"), config);

			bool first;
			using (var single = new Mutex(true, MutexName, out first))
			{
				// Another tray is already running: this one is not needed. Exit 0, so the
				// Startup launcher does not take it for a crash and retry.
				if (!first) return 0;
				using (var quit = new EventWaitHandle(false, EventResetMode.AutoReset, QuitName))
				{
					Application.EnableVisualStyles();
					Application.SetCompatibleTextRenderingDefault(false);
					var app = new TrayApp(tools);
					// The installer's --quit sets this event; the app closes on the UI thread.
					var watcher = new Thread(delegate ()
					{
						quit.WaitOne();
						app.ExitFromAnotherThread();
					});
					watcher.IsBackground = true;
					watcher.Start();
					Application.Run(app);
				}
				single.ReleaseMutex();
			}
			return 0;
		}

		/** Tell a running tray to exit, and wait until it has (the installer then rebuilds the .exe). */
		static int Quit()
		{
			EventWaitHandle quit;
			if (!EventWaitHandle.TryOpenExisting(QuitName, out quit)) return 0;
			using (quit) quit.Set();
			for (int i = 0; i < 50; i++)
			{
				Mutex m;
				if (!Mutex.TryOpenExisting(MutexName, out m)) return 0;
				m.Dispose();
				Thread.Sleep(100);
			}
			return 1;
		}

		internal static bool Has(string[] args, string name)
		{
			foreach (var a in args) if (a == name) return true;
			return false;
		}

		internal static string Arg(string[] args, string name)
		{
			for (int i = 0; i + 1 < args.Length; i++) if (args[i] == name) return args[i + 1];
			return null;
		}
	}

	/** Where things are. The config folder is guildhall's own (src/config.ts). */
	static class Paths
	{
		public static string DefaultConfig()
		{
			string env = Environment.GetEnvironmentVariable("GUILDHALL_CONFIG_DIR");
			if (!string.IsNullOrEmpty(env)) return env;
			return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config", "guildhall");
		}

		/** %LOCALAPPDATA%\guildhall\logs, where the login service logs too (src/platform/paths.ts). */
		public static string Logs()
		{
			return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "guildhall", "logs");
		}

		/** The login service's Startup launcher, written by `guildhall --set-serve on`. */
		public static string ServiceLauncher()
		{
			return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Startup), "guildhall-headless.vbs");
		}
	}
}
