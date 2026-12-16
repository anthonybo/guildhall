// The tray icon, drawn rather than shipped: guildhall's columned hall in the colour of its
// state, with the count in a badge, since Windows cannot put text beside a tray icon as
// the Mac menu bar does.
//
// States, as on the Mac (BarIcon.swift): needs you = orange with the number waiting,
// working = green with the number working, quiet = plain, unreachable = plain and dimmed
// with a dash. Plain is white on a dark taskbar and near-black on a light one.
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace GuildhallTray
{
	static class IconArt
	{
		static readonly Color Orange = Color.FromArgb(255, 159, 10);
		static readonly Color Green = Color.FromArgb(48, 209, 88);

		[DllImport("user32.dll")]
		static extern bool DestroyIcon(IntPtr handle);

		/** Whether the taskbar is light (Settings > Personalization > Colors > Windows mode). */
		public static bool LightTaskbar()
		{
			try
			{
				using (var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
				{
					var v = k == null ? null : k.GetValue("SystemUsesLightTheme");
					return v is int && (int)v == 1;
				}
			}
			catch { return false; }
		}

		/**
		 * The icon for a state and count at `size` pixels (the tray asks for 16 at 100%
		 * scaling, 32 at 200%). An Icon made from a handle does not own it, and copying it
		 * may still read through it, so the handle is handed to the caller to free with
		 * Free() once the icon is no longer shown, rather than freed here under it or
		 * leaked on every refresh.
		 */
		public static Icon Make(Mood mood, int count, int size, bool light, out IntPtr handle)
		{
			using (var bmp = Draw(mood, count, size, light))
			{
				handle = bmp.GetHicon();
				return Icon.FromHandle(handle);
			}
		}

		public static void Free(IntPtr handle)
		{
			if (handle != IntPtr.Zero) DestroyIcon(handle);
		}

		public static Bitmap Draw(Mood mood, int count, int size, bool light)
		{
			var bmp = new Bitmap(size, size);
			using (var g = Graphics.FromImage(bmp))
			{
				g.SmoothingMode = SmoothingMode.AntiAlias;
				g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
				g.Clear(Color.Transparent);
				Color plain = light ? Color.FromArgb(28, 28, 30) : Color.White;
				Color ink = mood == Mood.NeedsYou ? Orange : mood == Mood.Active ? Green : plain;
				if (mood == Mood.Unknown) ink = Color.FromArgb(140, plain);
				Hall(g, ink, size, mood == Mood.Quiet || mood == Mood.Unknown);
				if (mood == Mood.NeedsYou || mood == Mood.Active) Badge(g, count, mood == Mood.NeedsYou ? Orange : Green, size);
				else if (mood == Mood.Unknown) Dash(g, plain, size);
			}
			return bmp;
		}

		/** Roof, three columns, a step: building.columns, at any size. Outline when quiet. */
		static void Hall(Graphics g, Color ink, int size, bool outline)
		{
			float s = size / 16f;
			using (var brush = new SolidBrush(ink))
			using (var pen = new Pen(ink, Math.Max(1f, 1.1f * s)))
			{
				var roof = new[] { new PointF(1.5f * s, 5.5f * s), new PointF(8f * s, 1.5f * s), new PointF(14.5f * s, 5.5f * s) };
				if (outline) g.DrawPolygon(pen, roof); else g.FillPolygon(brush, roof);
				float top = 6.5f * s, height = 6f * s, w = 2f * s;
				foreach (float x in new[] { 3f, 7f, 11f })
				{
					var col = new RectangleF(x * s, top, w, height);
					if (outline) g.DrawRectangle(pen, col.X, col.Y, col.Width, col.Height); else g.FillRectangle(brush, col);
				}
				g.FillRectangle(brush, 1.5f * s, 13.2f * s, 13f * s, 1.5f * s);
			}
		}

		/** The count in a filled circle at the bottom right; 9+ past nine, which still fits. */
		static void Badge(Graphics g, int count, Color fill, int size)
		{
			if (count <= 0) return;
			float d = size * 0.62f;
			var r = new RectangleF(size - d, size - d, d, d);
			using (var b = new SolidBrush(fill)) g.FillEllipse(b, r);
			using (var edge = new Pen(Color.FromArgb(30, 30, 30), Math.Max(1f, size / 16f))) g.DrawEllipse(edge, r);
			string text = count > 9 ? "9+" : count.ToString();
			using (var f = new Font("Segoe UI", d * (text.Length > 1 ? 0.42f : 0.6f), FontStyle.Bold, GraphicsUnit.Pixel))
			using (var ink = new SolidBrush(Color.Black))
			using (var fmt = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
			{
				g.DrawString(text, f, ink, r, fmt);
			}
		}

		/** The Mac shows "—" beside the icon when guildhall cannot be reached. */
		static void Dash(Graphics g, Color ink, int size)
		{
			float s = size / 16f;
			using (var b = new SolidBrush(ink)) g.FillRectangle(b, 9f * s, 11.5f * s, 6.5f * s, 2.2f * s);
		}

		/** The hall on a slate plate, for the panel header and the app's own icon. */
		public static Bitmap Plate(int size)
		{
			var bmp = new Bitmap(size, size);
			using (var g = Graphics.FromImage(bmp))
			{
				g.SmoothingMode = SmoothingMode.AntiAlias;
				g.Clear(Color.Transparent);
				using (var path = Rounded(new RectangleF(0, 0, size - 1, size - 1), size * 0.22f))
				using (var grad = new LinearGradientBrush(new PointF(0, 0), new PointF(0, size), Color.FromArgb(41, 51, 69), Color.FromArgb(18, 23, 33)))
				{
					g.FillPath(grad, path);
				}
				var inner = new Bitmap(size, size);
				using (var gi = Graphics.FromImage(inner))
				{
					gi.SmoothingMode = SmoothingMode.AntiAlias;
					Hall(gi, Color.White, (int)(size * 0.7f), false);
				}
				g.DrawImage(inner, size * 0.15f, size * 0.15f);
				inner.Dispose();
			}
			return bmp;
		}

		static GraphicsPath Rounded(RectangleF r, float radius)
		{
			var p = new GraphicsPath();
			float d = radius * 2;
			p.AddArc(r.X, r.Y, d, d, 180, 90);
			p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
			p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
			p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
			p.CloseFigure();
			return p;
		}
	}
}
