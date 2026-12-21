// The process list and ending a stuck program (B-34), for guildhall's desktop view.
// Part of the same helper as Capture.cs: it is already running while the view is
// open, so a list costs no process start, and it shares the helper's leash (stdin).
//
// Only processes in this helper's own Windows session: the user's programs, not
// services. A stuck game is in the user's session; a service is not something to end
// from a phone, and Windows would refuse most of them anyway.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

static class Procs {
	delegate bool EnumProc(IntPtr hwnd, IntPtr lParam);
	[DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
	[DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
	[DllImport("user32.dll")] static extern int GetWindowThreadProcessId(IntPtr hwnd, out int pid);
	[DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int max);

	/** CPU time per pid at the last list, so the next one can say how busy each was
	 *  in between (Task Manager's number: share of the whole machine). */
	static Dictionary<int, long> lastCpu = new Dictionary<int, long>();
	static long lastAt;
	static readonly int Me = Process.GetCurrentProcess().SessionId;

	/** One pass over the top-level windows, rather than MainWindowTitle per process,
	 *  which walks every window again for each of a few hundred processes. */
	static Dictionary<int, string> Titles() {
		var titles = new Dictionary<int, string>();
		var sb = new StringBuilder(256);
		EnumWindows((h, _) => {
			if (!IsWindowVisible(h)) return true;
			sb.Length = 0;
			if (GetWindowText(h, sb, sb.Capacity) <= 0) return true;
			int pid;
			GetWindowThreadProcessId(h, out pid);
			string had;
			// The longest title, as the main window usually has the fullest name.
			if (!titles.TryGetValue(pid, out had) || had.Length < sb.Length) titles[pid] = sb.ToString();
			return true;
		}, IntPtr.Zero);
		return titles;
	}

	public static string List() {
		var titles = Titles();
		long now = Stopwatch.GetTimestamp();
		double span = lastAt == 0 ? 0 : (double)(now - lastAt) / Stopwatch.Frequency * TimeSpan.TicksPerSecond * Environment.ProcessorCount;
		var cpu = new Dictionary<int, long>();
		var sb = new StringBuilder("[");
		bool first = true;
		foreach (var p in Process.GetProcesses()) {
			using (p) {
				try {
					if (p.SessionId != Me || p.Id == 0) continue;
					long ticks = -1;
					try { ticks = p.TotalProcessorTime.Ticks; } catch { }
					string pct = "null";
					long prev;
					if (ticks >= 0) {
						cpu[p.Id] = ticks;
						if (span > 0 && lastCpu.TryGetValue(p.Id, out prev)) pct = Math.Max(0, (ticks - prev) * 100.0 / span).ToString("0.0", System.Globalization.CultureInfo.InvariantCulture);
					}
					string title;
					titles.TryGetValue(p.Id, out title);
					if (!first) sb.Append(',');
					first = false;
					sb.Append("{\"pid\":").Append(p.Id)
						.Append(",\"name\":").Append(Json(p.ProcessName))
						.Append(",\"title\":").Append(title == null ? "null" : Json(title))
						.Append(",\"mb\":").Append(p.WorkingSet64 / (1024 * 1024))
						.Append(",\"cpu\":").Append(pct).Append('}');
				} catch { } // gone between the list and the read: skip it
			}
		}
		lastCpu = cpu;
		lastAt = now;
		return sb.Append(']').ToString();
	}

	/** Ends one process, only if it is still the program the person saw: a pid can be
	 *  reused by something else between the list and the press. */
	public static string Kill(int pid, string name) {
		Process p;
		try { p = Process.GetProcessById(pid); } catch { return "it has already exited"; }
		using (p) {
			if (!string.Equals(p.ProcessName, name, StringComparison.OrdinalIgnoreCase)) return "that pid is now a different program; refresh the list";
			if (p.SessionId != Me) return "not one of this session's programs";
			try {
				p.Kill();
			} catch (System.ComponentModel.Win32Exception) {
				return "Windows refused (it is probably running as administrator)";
			} catch (InvalidOperationException) {
				return null; // exited on its own meanwhile: what was wanted
			}
			return p.WaitForExit(5000) ? null : "asked to end, but it has not exited after 5 s";
		}
	}

	static string Json(string s) {
		var sb = new StringBuilder("\"");
		foreach (char c in s) {
			if (c == '"' || c == '\\') sb.Append('\\').Append(c);
			else if (c < ' ') sb.AppendFormat("\\u{0:x4}", (int)c);
			else sb.Append(c);
		}
		return sb.Append('"').ToString();
	}
}
