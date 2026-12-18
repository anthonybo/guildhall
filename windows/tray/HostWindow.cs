// Finding the window herdr is drawn in, and bringing it to the front: the Windows half of
// the Mac panel's jump to a cmux tab. guildhall --focus picks the workspace and tab inside
// herdr; only this process can raise the window, because only it received the click.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;

namespace GuildhallTray
{
	static class HostWindow
	{
		// Terminals herdr can run in. Only consulted when the parent chain is broken; a
		// chain that reaches a window is trusted whatever the program is.
		static readonly HashSet<string> Terminals = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
		{
			"mintty", "WindowsTerminal", "wezterm-gui", "alacritty", "conhost", "OpenConsole", "ConEmu64", "ConEmu", "Tabby", "Hyper", "kitty",
		};

		/** Raise the window of the newest herdr client. False when none could be found. */
		public static bool Raise(Log log)
		{
			try
			{
				IntPtr hwnd = Find();
				if (hwnd == IntPtr.Zero) { log.Say("focus: no window found for a herdr client"); return false; }
				if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
				if (!SetForegroundWindow(hwnd)) log.Say("focus: Windows refused to bring the herdr window forward");
				return true;
			}
			catch (Exception e)
			{
				log.Say("focus: " + e.Message);
				return false;
			}
		}

		static IntPtr Find()
		{
			var all = Snapshot();
			Proc client = null;
			foreach (var p in all.Values)
			{
				// herdr's server runs detached and its parent has exited; a client was
				// started from a shell that is still there (measured on the PC).
				if (!string.Equals(p.Exe, "herdr.exe", StringComparison.OrdinalIgnoreCase) || !all.ContainsKey(p.Parent)) continue;
				if (client == null || Started(p.Pid) > Started(client.Pid)) client = p;
			}
			if (client == null) return IntPtr.Zero;

			// Up the parent chain while it lasts. Windows Terminal and a plain console leave
			// it whole, and the first window on it is the one herdr is drawn in.
			Proc top = client;
			var seen = new HashSet<int>();
			for (Proc p = client; p != null && seen.Add(p.Pid); p = all.ContainsKey(p.Parent) ? all[p.Parent] : null)
			{
				IntPtr w = WindowOf(p.Pid);
				if (w != IntPtr.Zero && p != client) return w;
				top = p;
			}

			// Broken chain: Git Bash's mintty forks the shell, and the link from it back to
			// mintty is gone (herdr -> bash -> bash, whose parent no longer exists). The
			// terminal was started the moment before the oldest shell still on the chain,
			// so take the terminal window started closest before it, within 30 s.
			DateTime shell = Started(top.Pid);
			IntPtr best = IntPtr.Zero;
			double bestGap = 30;
			foreach (var p in all.Values)
			{
				if (!Terminals.Contains(Path.GetFileNameWithoutExtension(p.Exe))) continue;
				double gap = (shell - Started(p.Pid)).TotalSeconds;
				if (gap < 0 || gap > bestGap) continue;
				IntPtr w = WindowOf(p.Pid);
				if (w == IntPtr.Zero) continue;
				best = w;
				bestGap = gap;
			}
			return best;
		}

		static IntPtr WindowOf(int pid)
		{
			try { using (var p = Process.GetProcessById(pid)) return p.MainWindowHandle; }
			catch { return IntPtr.Zero; }
		}

		static DateTime Started(int pid)
		{
			try { using (var p = Process.GetProcessById(pid)) return p.StartTime; }
			catch { return DateTime.MinValue; }
		}

		class Proc { public int Pid, Parent; public string Exe; }

		/** Every process with its parent, in one system call (Process has no parent id). */
		static Dictionary<int, Proc> Snapshot()
		{
			var all = new Dictionary<int, Proc>();
			IntPtr snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
			if (snap == INVALID_HANDLE_VALUE) return all;
			try
			{
				var e = new PROCESSENTRY32 { dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32)) };
				for (bool ok = Process32First(snap, ref e); ok; ok = Process32Next(snap, ref e))
					all[(int)e.th32ProcessID] = new Proc { Pid = (int)e.th32ProcessID, Parent = (int)e.th32ParentProcessID, Exe = e.szExeFile };
			}
			finally { CloseHandle(snap); }
			return all;
		}

		const uint TH32CS_SNAPPROCESS = 0x2;
		const int SW_RESTORE = 9;
		static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);

		[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
		struct PROCESSENTRY32
		{
			public uint dwSize, cntUsage, th32ProcessID;
			public IntPtr th32DefaultHeapID;
			public uint th32ModuleID, cntThreads, th32ParentProcessID;
			public int pcPriClassBase;
			public uint dwFlags;
			[MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
		}

		[DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
		[DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32FirstW")] static extern bool Process32First(IntPtr snap, ref PROCESSENTRY32 e);
		[DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32NextW")] static extern bool Process32Next(IntPtr snap, ref PROCESSENTRY32 e);
		[DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
		[DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
		[DllImport("user32.dll")] static extern bool ShowWindow(IntPtr hwnd, int cmd);
		[DllImport("user32.dll")] static extern bool IsIconic(IntPtr hwnd);
	}
}
