// The tray icon and everything it does: polls the room, redraws the icon when its state
// changes, opens the panel on a left click and the menu on a right click, and runs the
// actions. The Mac app's GuildhallBarApp.swift, Settings.swift and Daemon.swift.
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Windows.Forms;

namespace GuildhallTray
{
	enum ServiceState { NotInstalled, Stopped, Running }

	class TrayApp : ApplicationContext
	{
		readonly Tools tools;
		readonly NotifyIcon icon;
		readonly TrayPanel panel;
		readonly ContextMenuStrip menu;
		readonly Timer poll;
		readonly Log log;
		Room room = new Room();
		Usage usage;
		Mood shownMood = (Mood)(-1);
		int shownCount = -1;
		bool shownLight;
		IntPtr shownHandle = IntPtr.Zero;
		int misses;
		bool fetchingUsage;
		DateTime usageTried = DateTime.MinValue;

		public TrayApp(Tools tools)
		{
			this.tools = tools;
			log = new Log(Path.Combine(Paths.Logs(), "guildhall-tray.log"));
			panel = new TrayPanel(this);
			// The panel's window handle is what background work marshals back onto.
			var unused = panel.Handle;
			menu = new ContextMenuStrip();
			menu.Opening += delegate { BuildMenu(); };
			icon = new NotifyIcon { ContextMenuStrip = menu, Visible = true, Text = "guildhall" };
			icon.MouseUp += OnIconClick;
			poll = new Timer { Interval = 5000 };
			poll.Tick += delegate { Refresh(false); };
			poll.Start();
			panel.VisibleChanged += delegate { poll.Interval = panel.Visible ? 2000 : 5000; };
			if (!tools.Ready) log.Say("can't find node or dist\\main.mjs; actions are off until --set-tray on is run again");
			Refresh(false);
		}

		void OnIconClick(object sender, MouseEventArgs e)
		{
			if (e.Button != MouseButtons.Left) return;
			if (panel.Visible || panel.JustHid) { panel.Hide(); return; }
			// Filled BEFORE it shows. Refresh(false) only fills a visible panel, so it opened
			// empty (all dark) until the next poll tick.
			var t = Stopwatch.StartNew();
			Refresh(true);
			panel.ShowNear(Cursor.Position);
			panel.Update();
			if (t.ElapsedMilliseconds > 500) log.Say(string.Format("slow open: {0} ms to fill and paint the panel", t.ElapsedMilliseconds));
		}

		/** Read the room, redraw the icon if it changed, refill the panel if it is open. */
		public void Refresh(bool now)
		{
			var next = Room.Load(tools.BarFile, DateTime.Now);
			// Three misses in a row before saying "not running", as the Mac does: a server
			// restarting must not flash the icon.
			if (!next.Reachable && room.Reachable && ++misses < 3) next = room;
			else if (next.Reachable) misses = 0;
			if (room.Reachable != next.Reachable) log.Say(next.Reachable ? "guildhall answering" : "guildhall not answering");
			room = next;
			usage = Room.LoadUsage(tools.UsageFile);
			RefreshUsageIfOld();
			Draw();
			if (panel.Visible || now) panel.Fill(room, usage, State);
		}

		public ServiceState State
		{
			get
			{
				if (!File.Exists(Paths.ServiceLauncher())) return room.Reachable ? ServiceState.Running : ServiceState.NotInstalled;
				return room.Reachable ? ServiceState.Running : ServiceState.Stopped;
			}
		}

		void Draw()
		{
			var mood = room.Mood;
			int count = mood == Mood.NeedsYou ? room.NeedCount : mood == Mood.Active ? room.WorkCount : 0;
			bool light = IconArt.LightTaskbar();
			string tip = "guildhall: " + room.Summary;
			icon.Text = tip.Length > 63 ? tip.Substring(0, 63) : tip;
			if (mood == shownMood && count == shownCount && light == shownLight) return;
			var old = icon.Icon;
			IntPtr oldHandle = shownHandle;
			icon.Icon = IconArt.Make(mood, count, SystemInformation.SmallIconSize.Width, light, out shownHandle);
			// Freed only once the new icon is showing: the tray reads through the handle.
			if (old != null) old.Dispose();
			IconArt.Free(oldHandle);
			shownMood = mood;
			shownCount = count;
			shownLight = light;
		}

		/** The quota cache is refreshed by guildhall itself when it is over 5 minutes old. */
		void RefreshUsageIfOld()
		{
			if (fetchingUsage || !tools.Ready || (DateTime.UtcNow - usageTried).TotalMinutes < 5) return;
			long ageMs = usage == null ? long.MaxValue : (long)(DateTime.UtcNow - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalMilliseconds - usage.At;
			if (ageMs < 5 * 60 * 1000) return;
			fetchingUsage = true;
			usageTried = DateTime.UtcNow;
			tools.RunAsync(panel, delegate (Result r) { fetchingUsage = false; if (!r.Ok) log.Say("usage: " + First(r.Output)); }, null, "--usage");
		}

		// ---- actions ---------------------------------------------------------------------

		public void OpenBrowserView(Session s)
		{
			panel.Hide();
			Process.Start(string.Format("http://127.0.0.1:{0}/", tools.Port()));
		}

		/**
		 * A row click: that session's terminal, as the Mac panel jumps to its cmux tab. The
		 * window is raised here and now, while this process still holds the user's click
		 * (Windows lets only that process take the foreground); guildhall --focus then picks
		 * the workspace and tab inside herdr. A session with no pane, or no herdr window to
		 * raise, opens the browser view instead, so a click always lands somewhere.
		 */
		public void OpenSession(Session s)
		{
			if (string.IsNullOrEmpty(s.Workspace) || string.IsNullOrEmpty(s.Host) || !tools.Ready) { OpenBrowserView(s); return; }
			panel.Hide();
			if (!HostWindow.Raise(log)) { OpenBrowserView(s); return; }
			var args = string.IsNullOrEmpty(s.Surface) ? new[] { "--focus", s.Host, s.Workspace } : new[] { "--focus", s.Host, s.Workspace, s.Surface };
			tools.RunAsync(panel, delegate (Result r) { if (!r.Ok) log.Say("focus: " + First(r.Output)); }, null, args);
		}

		public void ToggleService()
		{
			var state = State;
			bool on = state != ServiceState.Running || !File.Exists(Paths.ServiceLauncher());
			RunGuildhall(on ? "Starting the server…" : "Stopping the server…", null, "--set-serve", on ? "on" : "off");
		}

		/** Run a guildhall command, say what it said, and refresh after. */
		void RunGuildhall(string doing, string stdin, params string[] args)
		{
			if (!string.IsNullOrEmpty(doing)) icon.ShowBalloonTip(2000, "guildhall", doing, ToolTipIcon.None);
			tools.RunAsync(panel, delegate (Result r)
			{
				log.Say(string.Format("{0}: {1}", string.Join(" ", args), First(r.Output)));
				icon.ShowBalloonTip(5000, r.Ok ? "guildhall" : "guildhall: that did not work", string.IsNullOrEmpty(r.Output) ? (r.Ok ? "Done." : "No output.") : Trim(r.Output), r.Ok ? ToolTipIcon.Info : ToolTipIcon.Warning);
				Refresh(true);
			}, stdin, args);
		}

		void SaveSetting(string key, object value)
		{
			var why = tools.Save(key, value);
			if (why != null) icon.ShowBalloonTip(5000, "guildhall: not saved", why, ToolTipIcon.Warning);
			else log.Say(string.Format("set {0} = {1}", key, value));
		}

		// ---- the menu --------------------------------------------------------------------

		public void ShowMenu(Control under)
		{
			menu.Show(under, new Point(0, under.Height));
		}

		void BuildMenu()
		{
			menu.Items.Clear();
			var state = State;
			Item("Open the browser view", room.Reachable, delegate { OpenBrowserView(null); });
			if (state == ServiceState.Running && File.Exists(Paths.ServiceLauncher()))
			{
				Item("Restart the server", tools.Ready, delegate { RunGuildhall("Restarting the server…", null, "--set-serve", "on"); });
				Item("Stop the server", tools.Ready, delegate { RunGuildhall("Stopping the server…", null, "--set-serve", "off"); });
			}
			else Item(state == ServiceState.NotInstalled ? "Serve at login" : "Start the server", tools.Ready, delegate { RunGuildhall("Starting the server…", null, "--set-serve", "on"); });
			menu.Items.Add(new ToolStripSeparator());

			string host = tools.Text("host", "tailscale");
			var reach = new ToolStripMenuItem("Who can reach it");
			Choice(reach, "Your Tailscale devices", host == "tailscale", "tailscale");
			Choice(reach, "Your network", host == "0.0.0.0", "network");
			Choice(reach, "Only this computer", host == "127.0.0.1", "local");
			menu.Items.Add(reach);
			bool control = tools.Flag("control", false);
			Check("Let the browser type into sessions", control, delegate { RunGuildhall(null, null, "--set-control", control ? "off" : "on"); });
			Item("Set the control password…", tools.Ready, delegate { AskSecret("Control password", "At least 8 characters. Every device must enter it again.", true, "--set-control-password"); });
			Item("Set the view passcode…", tools.Ready, delegate { AskSecret("View passcode", "4 digits. Devices that saved the old one sign in again.", false, "--set-passcode"); });
			menu.Items.Add(new ToolStripSeparator());

			bool codex = tools.Flag("codex", false), qwen = tools.Flag("qwen", false);
			Check("Show Codex sessions", codex, delegate { SaveSetting("codex", !codex); });
			Check("Show Qwen Code sessions", qwen, delegate { SaveSetting("qwen", !qwen); });
			string awake = tools.Text("awakeMode", "working");
			var keep = new ToolStripMenuItem("Keep the computer awake");
			Setting(keep, "Never", awake == "off", "awakeMode", "off");
			Setting(keep, "While sessions work", awake == "working", "awakeMode", "working");
			Setting(keep, "Always", awake == "always", "awakeMode", "always");
			menu.Items.Add(keep);
			menu.Items.Add(new ToolStripSeparator());
			Item("Open the log folder", true, delegate { Directory.CreateDirectory(Paths.Logs()); Process.Start(Paths.Logs()); });
			Item("Quit the tray icon", true, delegate { Quit(); });
		}

		void Item(string text, bool enabled, EventHandler click)
		{
			var i = new ToolStripMenuItem(text) { Enabled = enabled };
			i.Click += click;
			menu.Items.Add(i);
		}

		void Check(string text, bool on, EventHandler click)
		{
			var i = new ToolStripMenuItem(text) { Checked = on, Enabled = tools.Ready || text.StartsWith("Show") };
			i.Click += click;
			menu.Items.Add(i);
		}

		void Choice(ToolStripMenuItem parent, string text, bool on, string share)
		{
			var i = new ToolStripMenuItem(text) { Checked = on, Enabled = tools.Ready };
			i.Click += delegate { if (!on) RunGuildhall(null, null, "--share", share); };
			parent.DropDownItems.Add(i);
		}

		void Setting(ToolStripMenuItem parent, string text, bool on, string key, string value)
		{
			var i = new ToolStripMenuItem(text) { Checked = on };
			i.Click += delegate { if (!on) SaveSetting(key, value); };
			parent.DropDownItems.Add(i);
		}

		/** A credential goes to guildhall on stdin only (Tools.Run), never on a command line. */
		void AskSecret(string title, string hint, bool hidden, string flag)
		{
			panel.Hide();
			string typed = Prompt.Ask(title, hint, hidden);
			if (typed == null) return;
			RunGuildhall(null, typed + "\n", flag);
		}

		// ---- leaving -----------------------------------------------------------------------

		void Quit()
		{
			log.Say("quit from the menu");
			icon.Visible = false;
			ExitThread();
		}

		/** The installer's --quit (Program.cs), from the event-watching thread. */
		public void ExitFromAnotherThread()
		{
			try { panel.BeginInvoke(new MethodInvoker(delegate { log.Say("asked to quit (rebuild or --set-tray off)"); icon.Visible = false; ExitThread(); })); }
			catch { }
		}

		protected override void Dispose(bool disposing)
		{
			if (disposing)
			{
				poll.Dispose();
				icon.Dispose();
				IconArt.Free(shownHandle);
				panel.Dispose();
				menu.Dispose();
			}
			base.Dispose(disposing);
		}

		static string First(string s)
		{
			if (string.IsNullOrEmpty(s)) return "";
			int n = s.IndexOf('\n');
			return n < 0 ? s : s.Substring(0, n).Trim();
		}

		/** Balloon text is capped by Windows at 255 characters. */
		static string Trim(string s)
		{
			return s.Length <= 250 ? s : s.Substring(0, 250) + "…";
		}
	}

	/** One line per event, repeats collapsed, in %LOCALAPPDATA%\guildhall\logs. */
	class Log
	{
		readonly string file;
		string last;

		public Log(string file) { this.file = file; }

		public void Say(string line)
		{
			if (line == last) return;
			last = line;
			try
			{
				Directory.CreateDirectory(Path.GetDirectoryName(file));
				File.AppendAllText(file, string.Format("{0:yyyy-MM-dd HH:mm:ss}  {1}\r\n", DateTime.Now, line));
			}
			catch { }
		}
	}

	/** A small dialog asking for one value, hidden as it is typed when it is a password. */
	static class Prompt
	{
		public static string Ask(string title, string hint, bool hidden)
		{
			using (var f = new Form { Text = "guildhall: " + title, FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false, StartPosition = FormStartPosition.CenterScreen, Width = 380, Height = 170, TopMost = true, ShowInTaskbar = true })
			{
				var label = new Label { Text = hint, Left = 12, Top = 12, Width = 340, Height = 34 };
				var box = new TextBox { Left = 12, Top = 50, Width = 340, UseSystemPasswordChar = hidden };
				var ok = new Button { Text = "Save", Left = 196, Top = 86, Width = 75, DialogResult = DialogResult.OK };
				var cancel = new Button { Text = "Cancel", Left = 277, Top = 86, Width = 75, DialogResult = DialogResult.Cancel };
				f.Controls.AddRange(new Control[] { label, box, ok, cancel });
				f.AcceptButton = ok;
				f.CancelButton = cancel;
				return f.ShowDialog() == DialogResult.OK && box.Text.Length > 0 ? box.Text : null;
			}
		}
	}
}
