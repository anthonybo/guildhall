// `guildhall-tray.exe --self-test <folder>`: read bar.json and usage.json from a folder,
// work out the icon's state, draw every icon and fill the panel without showing anything,
// and print what it found. CI runs it on Windows (.github/workflows/check.yml), which is
// the only place this code is compiled and exercised before it reaches a user.
using System;
using System.IO;

namespace GuildhallTray
{
	static class SelfTest
	{
		public static int Run(string folder)
		{
			try
			{
				var room = Room.Load(Path.Combine(folder, "bar.json"), DateTime.Now);
				var usage = Room.LoadUsage(Path.Combine(folder, "usage.json"));
				Console.WriteLine("reachable={0} mood={1} sessions={2} need={3} working={4}", room.Reachable, room.Mood, room.Sessions.Count, room.NeedCount, room.WorkCount);
				Console.WriteLine("summary={0}", room.Summary);
				foreach (var s in room.Sessions) Console.WriteLine("session {0} | {1} | {2} | {3}", s.Label, s.State, Words.State(s.State), Words.Age(s.Stale));
				if (usage != null) foreach (var l in usage.Limits) Console.WriteLine("limit {0} {1}", Words.LimitTitle(l), l.Percent);
				int drawn = 0;
				foreach (Mood m in Enum.GetValues(typeof(Mood)))
					foreach (int size in new[] { 16, 20, 24, 32 })
						foreach (bool light in new[] { false, true })
							foreach (int count in new[] { 0, 1, 12 })
							{
								IntPtr h;
								using (var i = IconArt.Make(m, count, size, light, out h))
									if (i.Width != size) throw new Exception(string.Format("icon {0} came out {1} wide", size, i.Width));
								IconArt.Free(h);
								drawn++;
							}
				using (IconArt.Plate(28)) { }
				Console.WriteLine("icons={0}", drawn);
				using (var panel = new TrayPanel(null))
				{
					panel.Fill(room, usage, ServiceState.Running);
					panel.Fill(new Room(), null, ServiceState.NotInstalled);
				}
				Console.WriteLine("panel=ok");
				return 0;
			}
			catch (Exception e)
			{
				Console.Error.WriteLine("self-test failed: " + e);
				return 1;
			}
		}
	}
}
