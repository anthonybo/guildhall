// The panel a left click on the tray icon opens, above the taskbar: the Mac popover's
// contents (Panel.swift). Header with the summary, sessions grouped by project with the
// most urgent first, the plan quota, and the actions. It hides when it loses focus, as a
// flyout does.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;

namespace GuildhallTray
{
	class TrayPanel : Form
	{
		static readonly Color Back = Color.FromArgb(32, 33, 36);
		static readonly Color Card = Color.FromArgb(44, 45, 49);
		static readonly Color Hover = Color.FromArgb(58, 60, 66);
		static readonly Color Text1 = Color.FromArgb(236, 236, 238);
		static readonly Color Text2 = Color.FromArgb(160, 162, 168);
		internal static readonly Color Orange = Color.FromArgb(255, 159, 10);
		internal static readonly Color Green = Color.FromArgb(48, 209, 88);
		static readonly Color Teal = Color.FromArgb(100, 210, 255);
		static readonly Color Blue = Color.FromArgb(10, 132, 255);
		static readonly Color Red = Color.FromArgb(255, 69, 58);

		readonly TrayApp app;
		readonly Label summary;
		readonly FlowLayoutPanel list;
		readonly FlowLayoutPanel plan;
		readonly Button openView, service;
		readonly HashSet<string> folded = new HashSet<string>();
		DateTime hiddenAt = DateTime.MinValue;
		string lastShape, lastPlan;

		public TrayPanel(TrayApp app)
		{
			this.app = app;
			FormBorderStyle = FormBorderStyle.None;
			ShowInTaskbar = false;
			TopMost = true;
			StartPosition = FormStartPosition.Manual;
			BackColor = Back;
			ForeColor = Text1;
			Font = new Font("Segoe UI", 9f);
			AutoScaleMode = AutoScaleMode.Dpi;
			Padding = new Padding(1);
			Width = 400;
			Height = 560;

			var header = new TableLayoutPanel { Dock = DockStyle.Top, Height = 52, ColumnCount = 4, Padding = new Padding(10, 8, 8, 4) };
			header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 34));
			header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
			header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 34));
			header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 34));
			// One row that fills the header. Without it the row is AutoSize and takes the
			// tallest preferred height in it, which for a PictureBox is its default 100x50,
			// not its image: the row grew past the header and the logo sat low, cut off.
			header.RowCount = 1;
			header.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
			var logo = new PictureBox { Image = IconArt.Plate(28), Size = new Size(28, 28), SizeMode = PictureBoxSizeMode.CenterImage, Anchor = AnchorStyles.None, Margin = Padding.Empty };
			var titles = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, Dock = DockStyle.Fill, WrapContents = false, Margin = new Padding(4, 0, 0, 0) };
			titles.Controls.Add(new Label { Text = "guildhall", Font = new Font("Segoe UI Semibold", 11f), AutoSize = true, ForeColor = Text1, Margin = Padding.Empty });
			summary = new Label { AutoSize = true, ForeColor = Text2, Margin = Padding.Empty };
			titles.Controls.Add(summary);
			header.Controls.Add(logo, 0, 0);
			header.Controls.Add(titles, 1, 0);
			header.Controls.Add(IconButton("⟳", "Refresh now", delegate { app.Refresh(true); }), 2, 0);
			header.Controls.Add(IconButton("⚙", "Settings", delegate (object s, EventArgs e) { app.ShowMenu((Control)s); }), 3, 0);

			var footer = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 46, Padding = new Padding(8, 6, 8, 6), FlowDirection = FlowDirection.LeftToRight };
			openView = Action("Open the browser view", delegate { app.OpenBrowserView(null); });
			service = Action("Start the server", delegate { app.ToggleService(); });
			footer.Controls.Add(openView);
			footer.Controls.Add(service);

			plan = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, FlowDirection = FlowDirection.TopDown, WrapContents = false, Padding = new Padding(12, 4, 12, 4) };
			list = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoScroll = true, FlowDirection = FlowDirection.TopDown, WrapContents = false, Padding = new Padding(8, 2, 8, 2) };
			list.Resize += delegate { foreach (Control c in list.Controls) c.Width = RowWidth; };

			Controls.Add(list);
			Controls.Add(plan);
			Controls.Add(footer);
			Controls.Add(header);
			Deactivate += delegate { hiddenAt = DateTime.UtcNow; Hide(); };
		}

		int RowWidth { get { return list.ClientSize.Width - list.Padding.Horizontal - SystemInformation.VerticalScrollBarWidth; } }

		/** A click on the icon right after the panel hid on that same click must not reopen it. */
		public bool JustHid { get { return (DateTime.UtcNow - hiddenAt).TotalMilliseconds < 300; } }

		static Button IconButton(string glyph, string tip, EventHandler click)
		{
			var b = new Button { Text = glyph, Width = 30, Height = 30, FlatStyle = FlatStyle.Flat, ForeColor = Text2, Font = new Font("Segoe UI Symbol", 11f), Margin = new Padding(2) };
			b.FlatAppearance.BorderSize = 0;
			b.FlatAppearance.MouseOverBackColor = Hover;
			b.Click += click;
			new ToolTip().SetToolTip(b, tip);
			return b;
		}

		static Button Action(string text, EventHandler click)
		{
			var b = new Button { Text = text, AutoSize = true, FlatStyle = FlatStyle.Flat, ForeColor = Text1, BackColor = Card, Padding = new Padding(6, 2, 6, 2), Margin = new Padding(0, 0, 8, 0) };
			b.FlatAppearance.BorderColor = Hover;
			b.FlatAppearance.MouseOverBackColor = Hover;
			b.Click += click;
			return b;
		}

		/** Open above the taskbar, at the screen corner nearest the icon. */
		public void ShowNear(Point cursor)
		{
			var area = Screen.FromPoint(cursor).WorkingArea;
			int x = Math.Min(Math.Max(area.Left + 8, cursor.X - Width / 2), area.Right - Width - 8);
			int y = cursor.Y > area.Top + area.Height / 2 ? area.Bottom - Height - 8 : area.Top + 8;
			Location = new Point(x, y);
			Show();
			Activate();
		}

		/** Redraw everything from the room. Cheap: a handful of rows, at the poll rate. */
		public void Fill(Room room, Usage usage, ServiceState state)
		{
			// Set only on a change: a label repaints when assigned, even the same text.
			Put(summary, room.Summary + (room.GrantsWaiting > 0 ? string.Format(" · {0} asking for control", room.GrantsWaiting) : ""));
			if (openView.Enabled != room.Reachable) openView.Enabled = room.Reachable;
			Put(service, state == ServiceState.NotInstalled ? "Serve at login" : state == ServiceState.Running ? "Stop the server" : "Start the server");

			// Same rows as last time: repaint them in place. Rebuilding every control at the
			// 2 s poll made the whole panel flash; only a changed list is rebuilt.
			string shape = Shape(room, state);
			if (shape == lastShape)
			{
				int i = 0;
				var order = room.Reachable ? Groups(room.Sessions).Where(g => !folded.Contains(g.Key)).SelectMany(g => Order(g)).ToList() : new List<Session>();
				foreach (Control c in list.Controls)
				{
					var row = c as Row;
					if (row != null && i < order.Count) row.Set(order[i++]);
				}
				FillPlan(usage);
				return;
			}
			lastShape = shape;

			list.SuspendLayout();
			Clear(list);
			if (!room.Reachable) list.Controls.Add(Note("Can't reach guildhall", Hint(state)));
			else if (room.Sessions.Count == 0) list.Controls.Add(Note("No sessions", "Start Claude Code in a herdr pane and it shows up here."));
			else
			{
				foreach (var group in Groups(room.Sessions))
				{
					string label = group.Key;
					bool shut = folded.Contains(label);
					list.Controls.Add(GroupHeader(label, group.Count(), shut));
					if (shut) continue;
					foreach (var s in Order(group)) list.Controls.Add(new Row(s, this));
				}
			}
			foreach (Control c in list.Controls) c.Width = RowWidth;
			list.ResumeLayout();
			FillPlan(usage);
		}

		static void Put(Control c, string text) { if (c.Text != text) c.Text = text; }

		/** What decides which controls the list holds: not ages or text, which a repaint shows. */
		string Shape(Room room, ServiceState state)
		{
			if (!room.Reachable) return "unreachable " + state;
			if (room.Sessions.Count == 0) return "empty";
			var b = new System.Text.StringBuilder();
			foreach (var g in Groups(room.Sessions))
			{
				bool shut = folded.Contains(g.Key);
				b.Append(g.Key).Append('|').Append(g.Count()).Append(shut ? "-" : "+").Append('\n');
				if (!shut) foreach (var s in Order(g)) b.Append(s.Id).Append('\n');
			}
			return b.ToString();
		}

		static string Hint(ServiceState state)
		{
			if (state == ServiceState.NotInstalled) return "The server is not set to start at login. Serve at login, below, does that (guildhall --set-serve on).";
			if (state == ServiceState.Stopped) return "The server is set up but not running. Start it below.";
			return "The server is starting, or stopped answering. Its log is in %LOCALAPPDATA%\\guildhall\\logs.";
		}

		/** Groups with someone waiting first, then working, then most recently active (Panel.swift). */
		static IEnumerable<IGrouping<string, Session>> Groups(List<Session> all)
		{
			return all.GroupBy(s => s.Label)
				.OrderBy(g => g.Any(s => s.Needs) ? 0 : 1)
				.ThenBy(g => g.Any(s => s.Working) ? 0 : 1)
				.ThenBy(g => g.Min(s => s.Stale));
		}

		static IEnumerable<Session> Order(IEnumerable<Session> group)
		{
			return group.OrderBy(s => s.Needs ? 0 : 1).ThenBy(s => s.Working ? 0 : 1).ThenBy(s => s.Stale);
		}

		Control GroupHeader(string label, int count, bool shut)
		{
			var l = new Label
			{
				Text = string.Format("{0}  {1}  ({2})", shut ? "▸" : "▾", label, count),
				Font = new Font("Segoe UI Semibold", 9f),
				ForeColor = Text2,
				Height = 24,
				TextAlign = ContentAlignment.MiddleLeft,
				Cursor = Cursors.Hand,
				Margin = new Padding(0, 6, 0, 0),
			};
			l.Click += delegate
			{
				if (!folded.Remove(label)) folded.Add(label);
				app.Refresh(false);
			};
			return l;
		}

		static Control Note(string title, string hint)
		{
			var p = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, Padding = new Padding(4, 12, 4, 12) };
			p.Controls.Add(new Label { Text = title, Font = new Font("Segoe UI Semibold", 10f), ForeColor = Text1, AutoSize = true });
			p.Controls.Add(new Label { Text = hint, ForeColor = Text2, AutoSize = true, MaximumSize = new Size(340, 0) });
			return p;
		}

		/** Rebuilt only when a line's words change, for the same reason as the list. */
		void FillPlan(Usage usage)
		{
			string head = null, error = null;
			var lines = new List<KeyValuePair<string, double>>();
			if (usage != null && (usage.Limits.Any(l => l.Percent >= 0) || usage.Cost >= 0))
			{
				head = "Plan" + (usage.Cost >= 0 ? string.Format("   today ${0:0.00}", usage.Cost) : "");
				foreach (var l in usage.Limits)
				{
					if (l.Percent < 0) continue;
					lines.Add(new KeyValuePair<string, double>(string.Format("{0}   {1:0}% used   {2}", Words.LimitTitle(l), l.Percent, Words.ResetsIn(l.ResetsAt, DateTime.Now)), l.Percent));
				}
				if (!string.IsNullOrEmpty(usage.Error)) error = "quota may be stale: " + usage.Error;
			}
			string key = head + "\n" + string.Join("\n", lines.Select(p => p.Key)) + "\n" + error;
			if (key == lastPlan) return;
			lastPlan = key;

			plan.SuspendLayout();
			Clear(plan);
			if (head != null)
			{
				plan.Controls.Add(new Label { Text = head, Font = new Font("Segoe UI Semibold", 9f), ForeColor = Text2, AutoSize = true });
				foreach (var p in lines) plan.Controls.Add(new Label { Text = p.Key, ForeColor = Level(p.Value), AutoSize = true });
				if (error != null) plan.Controls.Add(new Label { Text = error, ForeColor = Orange, AutoSize = true, MaximumSize = new Size(360, 0) });
			}
			plan.ResumeLayout();
		}

		/**
		 * Empty a container and free what was in it. Copied out first: disposing a control
		 * removes it from its parent's collection, so disposing while walking that
		 * collection skips every other one and leaks them.
		 */
		static void Clear(Control parent)
		{
			var old = new Control[parent.Controls.Count];
			parent.Controls.CopyTo(old, 0);
			parent.Controls.Clear();
			foreach (var c in old) c.Dispose();
		}

		internal static Color Level(double percent)
		{
			return percent > 85 ? Red : percent > 60 ? Orange : Green;
		}

		internal static Color StateColor(string state)
		{
			switch (state)
			{
				case "needs": return Orange;
				case "working": return Green;
				case "shell": return Teal;
				case "review": return Blue;
				case "error": return Red;
				default: return Text2;
			}
		}

		internal void Open(Session s) { app.OpenBrowserView(s); }

		/** An unknown AI gets a neutral dot rather than being drawn as Claude, as the room does. */
		internal static string Mark(string agent)
		{
			if (string.IsNullOrEmpty(agent) || agent == "claude") return "✳";
			if (agent == "codex") return "◆";
			if (agent == "qwen") return "✡";
			return "·";
		}

		internal static Color MarkColor(string agent)
		{
			if (agent == "codex") return Color.FromArgb(110, 186, 196);
			if (agent == "qwen") return Color.FromArgb(140, 132, 250);
			return Color.FromArgb(226, 118, 96);
		}

		/** One session: emoji, name and badges; what it is doing; its state and context. */
		class Row : Control
		{
			Session s;
			readonly TrayPanel owner;
			bool hot;

			/** Newer data for the same session: one double-buffered repaint, no flash. */
			public void Set(Session next) { s = next; Invalidate(); }

			public Row(Session s, TrayPanel owner)
			{
				this.s = s;
				this.owner = owner;
				Height = 62;
				Margin = new Padding(0, 2, 0, 2);
				Cursor = Cursors.Hand;
				DoubleBuffered = true;
				new ToolTip().SetToolTip(this, "Open this session in the browser view");
			}

			protected override void OnMouseEnter(EventArgs e) { hot = true; Invalidate(); base.OnMouseEnter(e); }
			protected override void OnMouseLeave(EventArgs e) { hot = false; Invalidate(); base.OnMouseLeave(e); }
			protected override void OnClick(EventArgs e) { owner.Open(s); base.OnClick(e); }

			protected override void OnPaint(PaintEventArgs e)
			{
				var g = e.Graphics;
				g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
				using (var bg = new SolidBrush(hot ? Hover : Card)) g.FillRectangle(bg, ClientRectangle);
				int w = Width;
				using (var bold = new Font("Segoe UI Semibold", 9.5f))
				using (var small = new Font("Segoe UI", 8.5f))
				using (var emoji = new Font("Segoe UI Emoji", 10f))
				{
					TextRenderer.DrawText(g, Words.Emoji(s.State), emoji, new Point(6, 6), Text1);
					// Every row says which AI it is, Claude included: the Mac panel learned that a
					// mark on Codex rows only left Claude identified by absence. Same glyphs and
					// colors as the room and the browser (src/screens.ts HARNESS / harnessMark).
					string name = s.Name + (s.Unread ? "  ●" : "");
					var fit = TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding;
					int room = w - 90 - 40;
					int nameW = Math.Min(room, TextRenderer.MeasureText(g, name, bold, new Size(room, 20), fit).Width);
					TextRenderer.DrawText(g, name, bold, new Rectangle(30, 5, nameW, 20), Text1, fit);
					int x = 30 + nameW + 6;
					using (var sym = new Font("Segoe UI Symbol", 9f, FontStyle.Bold))
						TextRenderer.DrawText(g, Mark(s.Agent), sym, new Point(x, 6), MarkColor(s.Agent), TextFormatFlags.NoPadding);
					if (s.Level > 0) TextRenderer.DrawText(g, string.Format("lv{0}", s.Level), small, new Point(x + 16, 7), Color.FromArgb(191, 90, 242), TextFormatFlags.NoPadding);
					TextRenderer.DrawText(g, Words.Age(s.Stale), small, new Rectangle(w - 60, 6, 54, 18), Text2, TextFormatFlags.Right);
					string doing = !string.IsNullOrEmpty(s.Doing) ? s.Doing : !string.IsNullOrEmpty(s.Title) ? s.Title : Words.State(s.State);
					TextRenderer.DrawText(g, Words.Cut(doing, 90), small, new Rectangle(30, 24, w - 36, 18), Text2, TextFormatFlags.EndEllipsis);
					string third = Words.State(s.State) + (string.IsNullOrEmpty(s.Agents) ? "" : " · " + s.Agents) + (s.Tab > 0 ? string.Format(" · tab {0}", s.Tab) : "");
					TextRenderer.DrawText(g, third, small, new Rectangle(30, 41, w - 110, 18), StateColor(s.State), TextFormatFlags.EndEllipsis);
					if (s.CtxLimit > 0)
					{
						double pct = Math.Min(100, 100 * s.CtxUsed / s.CtxLimit);
						var bar = new Rectangle(w - 80, 47, 40, 5);
						using (var track = new SolidBrush(Color.FromArgb(70, 72, 78))) g.FillRectangle(track, bar);
						using (var fill = new SolidBrush(Level(pct))) g.FillRectangle(fill, bar.X, bar.Y, (int)(bar.Width * pct / 100), bar.Height);
						TextRenderer.DrawText(g, string.Format("{0:0}%", pct), small, new Rectangle(w - 38, 41, 36, 18), Text2, TextFormatFlags.Right);
					}
				}
			}
		}
	}
}
