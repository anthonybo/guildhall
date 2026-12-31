// guildhall's desktop capture helper (B-07): pictures of this PC's screens for the
// browser's desktop view. View-only: it reads pixels and never sends input.
//
// One long-lived process per watching server, driven over stdin/stdout so a frame
// costs a capture, not a process start. It exits when stdin closes, which is also
// what happens when the node server that started it dies for any reason, so a
// closed guildhall can never leave it behind.
//
// Commands, one per line:
//   screens                     -> J  [{"i":0,"x":0,"y":0,"w":1920,"h":1080,"primary":true}, ...]
//   grab <screen> <width> <q>   -> I  a JPEG; S  nothing changed since the last grab
//                                  of this screen and width; E  why it could not
//                                  (screen -1 is every screen side by side)
//   grab <screen> <width> <q> h <x> <y> <w> <h>
//                               -> the same for a part of the screen, given in
//                                  ten-thousandths of it; S only for the latest part
//   stats                       -> J  {"cpuMs":..,"grabs":..,"wallMs":{stage:ms}}
//   procs                       -> J  this session's processes (Procs.cs)
//   kill <pid> <name>           -> J  {"ok":true}; E  why not

// Every reply is a type byte, a little-endian int32 length, then that many bytes.
//
// GDI (StretchBlt from the screen DC) rather than Desktop Duplication or
// Windows.Graphics.Capture: it is the only one reachable from the C# compiler Windows
// ships without packages, it scales in the same call (a 4K screen is never copied at
// full size for a 640px view), and at a few frames a second the cost is the JPEG,
// not the copy.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

static class Capture {
	[DllImport("user32.dll")] static extern bool SetProcessDPIAware();
	[DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
	[DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr hwnd);
	[DllImport("user32.dll")] static extern int ReleaseDC(IntPtr hwnd, IntPtr dc);
	[DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
	[DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int w, int h);
	[DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
	[DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr obj);
	[DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
	[DllImport("gdi32.dll")] static extern int SetStretchBltMode(IntPtr dc, int mode);
	[DllImport("gdi32.dll")] static extern bool SetBrushOrgEx(IntPtr dc, int x, int y, IntPtr old);
	[DllImport("gdi32.dll")] static extern bool StretchBlt(IntPtr dst, int dx, int dy, int dw, int dh, IntPtr src, int sx, int sy, int sw, int sh, int rop);
	[DllImport("user32.dll")] static extern IntPtr OpenInputDesktop(int flags, bool inherit, int access);
	[DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr desk);
	[DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetUserObjectInformation(IntPtr obj, int index, StringBuilder info, int len, out int needed);
	[StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
	[StructLayout(LayoutKind.Sequential)] struct CURSORINFO { public int cbSize, flags; public IntPtr hCursor; public POINT pt; }
	[StructLayout(LayoutKind.Sequential)] struct ICONINFO { public bool fIcon; public int xHotspot, yHotspot; public IntPtr hbmMask, hbmColor; }
	[DllImport("user32.dll")] static extern bool GetCursorInfo(ref CURSORINFO ci);
	[DllImport("user32.dll")] static extern bool GetIconInfo(IntPtr icon, out ICONINFO info);
	[DllImport("user32.dll")] static extern bool DrawIconEx(IntPtr dc, int x, int y, IntPtr icon, int w, int h, int step, IntPtr brush, int flags);

	const int HALFTONE = 4, COLORONCOLOR = 3, SRCCOPY = 0x00CC0020, DI_NORMAL = 3, CURSOR_SHOWING = 1;

	static readonly Stream Out = Console.OpenStandardOutput();
	static readonly Dictionary<string, ulong> Last = new Dictionary<string, ulong>();
	static ImageCodecInfo jpeg;

	static int Main() {
		// Physical pixels on every monitor. Without it a scaled display reports its
		// logical size and the capture comes back cropped to the top-left of it.
		try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { try { SetProcessDPIAware(); } catch { } }
		// Watching must never slow the machine being watched: under anything a person runs.
		try { Process.GetCurrentProcess().PriorityClass = ProcessPriorityClass.BelowNormal; } catch { }
		foreach (var c in ImageCodecInfo.GetImageEncoders()) if (c.MimeType == "image/jpeg") jpeg = c;
		var input = new StreamReader(Console.OpenStandardInput(), Encoding.UTF8);
		string line;
		while ((line = input.ReadLine()) != null) {
			var a = line.Trim().Split(' ');
			try {
				if (a[0] == "screens") Reply('J', Encoding.UTF8.GetBytes(Screens()));
				else if (a[0] == "grab" && a.Length >= 4) Grab(int.Parse(a[1]), int.Parse(a[2]), int.Parse(a[3]), a.Length > 4 ? a[4] : "h", a.Length >= 9 ? new Rectangle(int.Parse(a[5]), int.Parse(a[6]), int.Parse(a[7]), int.Parse(a[8])) : Rectangle.Empty);
				else if (a[0] == "stats") Reply('J', Encoding.UTF8.GetBytes(Stats()));
				else if (a[0] == "procs") Reply('J', Encoding.UTF8.GetBytes(Procs.List()));
				else if (a[0] == "kill" && a.Length >= 3) {
					// The name is the rest of the line: a process name can contain spaces.
					string why = Procs.Kill(int.Parse(a[1]), line.Trim().Substring(line.Trim().IndexOf(' ', 5) + 1));
					if (why == null) Reply('J', Encoding.UTF8.GetBytes("{\"ok\":true}"));
					else Reply('E', Encoding.UTF8.GetBytes(why));
				}
				else Reply('E', Encoding.UTF8.GetBytes("unknown command"));
			} catch (Exception e) {
				Reply('E', Encoding.UTF8.GetBytes(e.Message));
			}
		}
		return 0;
	}

	static void Reply(char type, byte[] body) {
		var head = new byte[5];
		head[0] = (byte)type;
		BitConverter.GetBytes(body.Length).CopyTo(head, 1);
		Out.Write(head, 0, 5);
		Out.Write(body, 0, body.Length);
		Out.Flush();
	}

	static string Screens() {
		var sb = new StringBuilder("[");
		var all = Screen.AllScreens;
		for (int i = 0; i < all.Length; i++) {
			var b = all[i].Bounds;
			if (i > 0) sb.Append(',');
			sb.AppendFormat("{{\"i\":{0},\"x\":{1},\"y\":{2},\"w\":{3},\"h\":{4},\"primary\":{5}}}", i, b.X, b.Y, b.Width, b.Height, all[i].Primary ? "true" : "false");
		}
		return sb.Append(']').ToString();
	}

	/** The lock screen and UAC prompts are the secure desktop, which only SYSTEM can
	 *  read. Asked first, so a locked PC says so instead of sending a black frame. */
	static bool Locked() {
		var desk = OpenInputDesktop(0, false, 0x0001 /* DESKTOP_READOBJECTS */);
		if (desk == IntPtr.Zero) return true;
		try {
			var name = new StringBuilder(64);
			int needed;
			return !GetUserObjectInformation(desk, 2 /* UOI_NAME */, name, name.Capacity * 2, out needed) || !string.Equals(name.ToString(), "Default", StringComparison.OrdinalIgnoreCase);
		} finally { CloseDesktop(desk); }
	}

	/** Wall time per stage, summed over every grab, so a cost can be put on a line
	 *  rather than guessed at: lock check, monitor list, scale-copy, pointer, bitmap
	 *  conversion, hash, JPEG. Read with `stats`. */
	static readonly string[] StageNames = { "locked", "screens", "stretch", "cursor", "convert", "hash", "jpeg" };
	static readonly long[] StageTicks = new long[7];
	static long grabs;
	static readonly Stopwatch Clock = Stopwatch.StartNew();
	static long mark;
	static void Stage(int i) { long t = Clock.ElapsedTicks; StageTicks[i] += t - mark; mark = t; }

	static string Stats() {
		var sb = new StringBuilder("{\"cpuMs\":" + (long)Process.GetCurrentProcess().TotalProcessorTime.TotalMilliseconds + ",\"grabs\":" + grabs + ",\"wallMs\":{");
		for (int i = 0; i < StageNames.Length; i++) sb.AppendFormat("{0}\"{1}\":{2:0.0}", i > 0 ? "," : "", StageNames[i], StageTicks[i] * 1000.0 / Stopwatch.Frequency);
		return sb.Append("}}").ToString();
	}

	/** mode: "h" HALFTONE (averages pixels, sharp text when shrunk) or "c" COLORONCOLOR
	 *  (drops pixels: cheaper, rougher). Chosen by measurement, not taste — see B-07. */
	static void Grab(int screen, int maxWidth, int quality, string mode, Rectangle part) {
		grabs++;
		mark = Clock.ElapsedTicks;
		if (Locked()) { Reply('E', Encoding.UTF8.GetBytes("locked")); return; }
		Stage(0);
		var all = Screen.AllScreens;
		Rectangle src = screen < 0 ? SystemInformation.VirtualScreen : (screen < all.Length ? all[screen].Bounds : Rectangle.Empty);
		if (src.Width <= 0) { Reply('E', Encoding.UTF8.GetBytes("no such screen")); return; }
		bool cropped = part.Width > 0 && part.Height > 0;
		if (cropped) {
			int left = (int)((long)src.Width * part.X / 10000), top = (int)((long)src.Height * part.Y / 10000);
			int right = (int)((long)src.Width * part.Right / 10000), bottom = (int)((long)src.Height * part.Bottom / 10000);
			src = new Rectangle(src.X + left, src.Y + top, Math.Max(1, right - left), Math.Max(1, bottom - top));
		}
		int w = Math.Max(16, Math.Min(maxWidth, src.Width));
		int h = Math.Max(16, (int)Math.Round(src.Height * (double)w / src.Width));
		IntPtr screenDc = GetDC(IntPtr.Zero), mem = CreateCompatibleDC(screenDc), bmp = CreateCompatibleBitmap(screenDc, w, h);
		IntPtr old = SelectObject(mem, bmp);
		Stage(1);
		try {
			// At its real size there is nothing to average, and HALFTONE still costs half as
			// much again: 29 cpu-ms a picture against 19 at 1920, measured (B-50).
			SetStretchBltMode(mem, mode == "c" || w == src.Width ? COLORONCOLOR : HALFTONE);
			SetBrushOrgEx(mem, 0, 0, IntPtr.Zero);
			if (!StretchBlt(mem, 0, 0, w, h, screenDc, src.X, src.Y, src.Width, src.Height, SRCCOPY)) {
				Reply('E', Encoding.UTF8.GetBytes("locked"));
				return;
			}
			Stage(2);
			DrawCursor(mem, src, (double)w / src.Width);
			SelectObject(mem, old);
			Stage(3);
			using (var image = Image.FromHbitmap(bmp)) {
				Stage(4);
				// Every pan is a new part, so all parts share one entry and the part is mixed
				// into the hash: "same" then means the same part, unchanged.
				string key = cropped ? "part" : screen + ":" + w;
				ulong hash = Hash(image);
				if (cropped) foreach (int v in new[] { screen, w, part.X, part.Y, part.Width, part.Height }) { hash ^= (uint)v; hash *= 1099511628211UL; }
				ulong prev;
				Stage(5);
				if (Last.TryGetValue(key, out prev) && prev == hash) { Reply('S', new byte[0]); return; }
				Last[key] = hash;
				var ps = new EncoderParameters(1);
				ps.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, (long)Math.Max(30, Math.Min(90, quality)));
				using (var ms = new MemoryStream()) {
					image.Save(ms, jpeg, ps);
					Stage(6);
					Reply('I', ms.ToArray());
				}
			}
		} finally {
			SelectObject(mem, old);
			DeleteObject(bmp);
			DeleteDC(mem);
			ReleaseDC(IntPtr.Zero, screenDc);
		}
	}

	/** The pointer, scaled with the picture: GDI copies leave it out, and where it is
	 *  is half of "what is going on". */
	static void DrawCursor(IntPtr dc, Rectangle src, double scale) {
		var ci = new CURSORINFO { cbSize = Marshal.SizeOf(typeof(CURSORINFO)) };
		if (!GetCursorInfo(ref ci) || (ci.flags & CURSOR_SHOWING) == 0 || !src.Contains(ci.pt.X, ci.pt.Y)) return;
		ICONINFO info;
		int hx = 0, hy = 0;
		if (GetIconInfo(ci.hCursor, out info)) {
			hx = info.xHotspot; hy = info.yHotspot;
			if (info.hbmMask != IntPtr.Zero) DeleteObject(info.hbmMask);
			if (info.hbmColor != IntPtr.Zero) DeleteObject(info.hbmColor);
		}
		// Never below 12px, or a 640px view of a 4K screen shrinks it to a speck.
		int size = Math.Max(12, (int)Math.Round(32 * scale));
		int x = (int)Math.Round((ci.pt.X - src.X - hx) * scale), y = (int)Math.Round((ci.pt.Y - src.Y - hy) * scale);
		DrawIconEx(dc, x, y, ci.hCursor, size, size, 0, IntPtr.Zero, DI_NORMAL);
	}

	/** FNV-1a over the scaled pixels: an unchanged screen is answered with S and never
	 *  JPEG-encoded or sent, so watching a still desktop costs a copy and a hash. */
	static ulong Hash(Bitmap image) {
		var r = new Rectangle(0, 0, image.Width, image.Height);
		var data = image.LockBits(r, ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
		try {
			// Row by row: a bitmap from FromHbitmap is bottom-up, so its Stride is
			// NEGATIVE and Scan0 is the top row with the rest below it in memory. The
			// one-block copy sized from Stride threw "Array dimensions exceeded" on
			// every frame (found on the PC, the first time it ran).
			var row = new int[image.Width];
			ulong h = 14695981039346656037UL;
			for (int y = 0; y < image.Height; y++) {
				Marshal.Copy(new IntPtr(data.Scan0.ToInt64() + (long)y * data.Stride), row, 0, row.Length);
				for (int i = 0; i < row.Length; i++) { h ^= (uint)row[i]; h *= 1099511628211UL; }
			}
			return h;
		} finally { image.UnlockBits(data); }
	}
}
