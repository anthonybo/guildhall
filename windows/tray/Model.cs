// What the tray shows: the room, from bar.json, and the plan quota, from usage.json.
//
// bar.json is written by whichever guildhall answers locally (src/serve/barfile.ts): the
// same snapshot the Mac's menu bar reads from its socket, kept in the private config
// folder because Windows' pipe cannot be made private. It is rewritten on every change
// and at least every 10 s, so one older than StaleAfter means nothing is running.
using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Web.Script.Serialization;

namespace GuildhallTray
{
	enum Mood { Unknown, NeedsYou, Active, Quiet }

	class Session
	{
		public string Id, Name, Proj, State, Title, Doing, Workspace, Surface, Host, Agent, ToolKind, Agents;
		public double Stale, CtxUsed, CtxLimit;
		public int Level, Tab;
		public bool Unread;

		/** What the row and its group are called: the project, else the name (Client.swift). */
		public string Label { get { return string.IsNullOrEmpty(Proj) ? Name : Proj; } }
		public bool Needs { get { return State == "needs"; } }
		public bool Working { get { return State == "working" || State == "shell"; } }
	}

	class Limit
	{
		public string Kind, Model;
		public double Percent = -1;
		public DateTime? ResetsAt;
	}

	class Usage
	{
		public List<Limit> Limits = new List<Limit>();
		public double Cost = -1;
		public long At;
		public string Error;
	}

	class Room
	{
		/** Three missed heartbeats (barfile.ts HEARTBEAT is 10 s), with a little slack. */
		public static readonly TimeSpan StaleAfter = TimeSpan.FromSeconds(35);

		public List<Session> Sessions = new List<Session>();
		public bool Reachable;
		public int GrantsWaiting;

		public int NeedCount { get { int n = 0; foreach (var s in Sessions) if (s.Needs) n++; return n; } }
		public int WorkCount { get { int n = 0; foreach (var s in Sessions) if (s.Working) n++; return n; } }

		/** The icon's state, in the Mac's order: unreachable, needs you, working, quiet. */
		public Mood Mood
		{
			get
			{
				if (!Reachable) return Mood.Unknown;
				if (NeedCount > 0) return Mood.NeedsYou;
				if (WorkCount > 0) return Mood.Active;
				return Mood.Quiet;
			}
		}

		public string Summary
		{
			get
			{
				if (!Reachable) return "not running";
				int need = NeedCount, work = WorkCount;
				if (need > 0) return string.Format("{0} need you · {1} active", need, work);
				if (work > 0) return string.Format("{0} active", work);
				return Sessions.Count == 0 ? "no sessions" : "all idle";
			}
		}

		static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = 64 << 20 };

		/** Read bar.json. A missing, unreadable or stale file is an unreachable room. */
		public static Room Load(string file, DateTime now)
		{
			var room = new Room();
			string text;
			try { text = File.ReadAllText(file); }
			catch { return room; }
			Dictionary<string, object> root;
			try { root = Json.DeserializeObject(text) as Dictionary<string, object>; }
			catch { return room; }
			if (root == null) return room;
			double at = Num(root, "at", 0);
			var written = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddMilliseconds(at);
			room.Reachable = at > 0 && now.ToUniversalTime() - written < StaleAfter;
			room.GrantsWaiting = (int)Num(root, "grantsWaiting", 0);
			var list = Get(root, "sessions") as IEnumerable;
			if (list == null) return room;
			foreach (var o in list)
			{
				var d = o as Dictionary<string, object>;
				if (d == null) continue;
				var s = new Session
				{
					Id = Str(d, "id"), Name = Str(d, "name") ?? "", Proj = Str(d, "proj"), State = Str(d, "state") ?? "",
					Title = Str(d, "title"), Doing = Str(d, "doing"), Workspace = Str(d, "workspace"), Surface = Str(d, "surface"), Host = Str(d, "host"), Agent = Str(d, "agent"),
					ToolKind = Str(d, "toolKind"), Agents = Str(d, "agents"),
					Stale = Num(d, "stale", 0), CtxUsed = Num(d, "ctxUsed", 0), CtxLimit = Num(d, "ctxLimit", 0),
					Level = (int)Num(d, "level", 0), Tab = (int)Num(d, "tab", 0), Unread = Get(d, "unread") is bool && (bool)Get(d, "unread"),
				};
				if (s.Id != null) room.Sessions.Add(s);
			}
			return room;
		}

		internal static object Get(Dictionary<string, object> d, string key)
		{
			object v;
			return d.TryGetValue(key, out v) ? v : null;
		}

		internal static string Str(Dictionary<string, object> d, string key)
		{
			return Get(d, key) as string;
		}

		internal static double Num(Dictionary<string, object> d, string key, double fallback)
		{
			var v = Get(d, key);
			if (v is int) return (int)v;
			if (v is long) return (long)v;
			if (v is decimal) return (double)(decimal)v;
			if (v is double) return (double)v;
			return fallback;
		}

		/** usage.json, the plan quota cache that `guildhall --usage` refreshes (Client.swift). */
		public static Usage LoadUsage(string file)
		{
			var u = new Usage();
			Dictionary<string, object> root;
			try { root = Json.DeserializeObject(File.ReadAllText(file)) as Dictionary<string, object>; }
			catch { return null; }
			if (root == null) return null;
			u.Cost = Num(root, "cost", -1);
			u.At = (long)Num(root, "at", 0);
			u.Error = Str(root, "error");
			var limits = Get(root, "limits") as IEnumerable;
			if (limits != null)
			{
				foreach (var o in limits)
				{
					var d = o as Dictionary<string, object>;
					if (d == null) continue;
					var l = new Limit { Kind = Str(d, "kind") ?? "", Model = Str(d, "model"), Percent = Num(d, "percent", -1) };
					DateTime r;
					var raw = Str(d, "resetsAt");
					if (raw != null && DateTime.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out r)) l.ResetsAt = r;
					u.Limits.Add(l);
				}
			}
			return u;
		}
	}

	/** Words and numbers the panel shows, as the Mac panel words them (Panel.swift). */
	static class Words
	{
		public static string Emoji(string state)
		{
			switch (state)
			{
				case "needs": return "🙋";
				case "working": return "⚡";
				case "shell": return "⚙️";
				case "review": return "📩";
				case "error": return "⚠️";
				case "done": return "✅";
				default: return "😴";
			}
		}

		public static string State(string state)
		{
			switch (state)
			{
				case "needs": return "needs you";
				case "shell": return "running a command";
				case "review": return "finished, unread";
				case "done": return "your turn";
				case "parked": return "idle";
				default: return state;
			}
		}

		public static string Age(double staleMs)
		{
			double m = staleMs / 60000;
			if (m < 1) return "now";
			if (m < 60) return string.Format("{0}m", (int)m);
			double h = m / 60;
			if (h < 48) return string.Format("{0}h", (int)h);
			return string.Format("{0}d", (int)(h / 24));
		}

		public static string LimitTitle(Limit l)
		{
			switch (l.Kind)
			{
				case "session": return "Session (5h)";
				case "weekly_all": return "Weekly";
				case "weekly_scoped": return "Weekly · " + (l.Model ?? "");
				default: return l.Kind.Replace('_', ' ');
			}
		}

		public static string ResetsIn(DateTime? at, DateTime now)
		{
			if (at == null) return "";
			var left = at.Value - now.ToUniversalTime();
			if (left.TotalSeconds <= 0) return "now";
			if (left.TotalDays >= 1) return string.Format("in {0}d", (int)left.TotalDays);
			if (left.TotalHours >= 1) return string.Format("in {0}h {1}m", (int)left.TotalHours, left.Minutes);
			return string.Format("in {0}m", Math.Max(1, (int)left.TotalMinutes));
		}

		public static string Cut(string s, int max)
		{
			if (s == null) return "";
			s = s.Replace('\n', ' ').Trim();
			return s.Length <= max ? s : s.Substring(0, max) + "…";
		}
	}
}
