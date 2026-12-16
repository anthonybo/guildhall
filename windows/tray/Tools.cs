// Running guildhall's own commands, and editing config.json, from the tray.
//
// Anything with rules of its own goes through guildhall (`--share`, `--set-serve`,
// `--set-control`, `--set-passcode`, `--set-control-password`, `--usage`), so there is one
// implementation of each. Plain switches (codex, qwen, keep awake) are written to
// config.json directly, as the Mac app does; a running guildhall picks them up within a
// poll (adoptDiskSettings in src/main/serving.ts).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

namespace GuildhallTray
{
	class Result
	{
		public bool Ok;
		public string Output;
	}

	class Tools
	{
		public readonly string Node, Entry, Config;

		public Tools(string node, string entry, string config)
		{
			Node = FindNode(node);
			Entry = !string.IsNullOrEmpty(entry) && File.Exists(entry) ? entry : null;
			Config = config;
		}

		public bool Ready { get { return Node != null && Entry != null; } }
		public string BarFile { get { return Path.Combine(Config, "bar.json"); } }
		public string UsageFile { get { return Path.Combine(Config, "usage.json"); } }
		public string ConfigFile { get { return Path.Combine(Config, "config.json"); } }

		/** The node the installer recorded, else node.exe on PATH. */
		static string FindNode(string given)
		{
			if (!string.IsNullOrEmpty(given) && File.Exists(given)) return given;
			var env = Environment.GetEnvironmentVariable("GUILDHALL_NODE");
			if (!string.IsNullOrEmpty(env) && File.Exists(env)) return env;
			var path = Environment.GetEnvironmentVariable("PATH") ?? "";
			foreach (var dir in path.Split(';'))
			{
				try
				{
					var p = Path.Combine(dir.Trim(), "node.exe");
					if (File.Exists(p)) return p;
				}
				catch { }
			}
			return null;
		}

		/**
		 * `node main.mjs <args>`, with `stdin` written and closed (a credential goes this way,
		 * never on the command line, where every process on the machine can read it).
		 * NODE_OPTIONS is removed, as the Mac app does: a --require from someone's shell setup
		 * has no business in a command the tray runs.
		 */
		public Result Run(string stdin, params string[] args)
		{
			if (!Ready) return new Result { Ok = false, Output = "Can't find node or guildhall's dist\\main.mjs. Run `guildhall --set-tray on` again from the guildhall folder." };
			var info = new ProcessStartInfo(Node)
			{
				Arguments = Quote(Entry) + " " + string.Join(" ", Array.ConvertAll(args, Quote)),
				UseShellExecute = false,
				CreateNoWindow = true,
				RedirectStandardInput = true,
				RedirectStandardOutput = true,
				RedirectStandardError = true,
				StandardOutputEncoding = Encoding.UTF8,
				StandardErrorEncoding = Encoding.UTF8,
			};
			info.EnvironmentVariables.Remove("NODE_OPTIONS");
			info.EnvironmentVariables["GUILDHALL_CONFIG_DIR"] = Config;
			try
			{
				using (var p = Process.Start(info))
				{
					var err = new StringBuilder();
					p.ErrorDataReceived += delegate (object s, DataReceivedEventArgs e) { if (e.Data != null) lock (err) err.AppendLine(e.Data); };
					p.BeginErrorReadLine();
					if (stdin != null) p.StandardInput.Write(stdin);
					p.StandardInput.Close();
					string output = p.StandardOutput.ReadToEnd();
					if (!p.WaitForExit(60000))
					{
						try { p.Kill(); } catch { }
						return new Result { Ok = false, Output = "guildhall did not answer within a minute" };
					}
					p.WaitForExit();
					lock (err) output = (output + err).Trim();
					return new Result { Ok = p.ExitCode == 0, Output = output };
				}
			}
			catch (Exception e)
			{
				return new Result { Ok = false, Output = e.Message };
			}
		}

		/** Run off the UI thread and hand the result back on it. */
		public void RunAsync(System.Windows.Forms.Control ui, Action<Result> done, string stdin, params string[] args)
		{
			var t = new Thread(delegate ()
			{
				var r = Run(stdin, args);
				try { ui.BeginInvoke(done, r); } catch { }
			});
			t.IsBackground = true;
			t.Start();
		}

		/** Windows command-line quoting for one argument (the rules CommandLineToArgvW reads). */
		static string Quote(string a)
		{
			if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return a;
			var sb = new StringBuilder("\"");
			int slashes = 0;
			foreach (char c in a)
			{
				if (c == '\\') { slashes++; continue; }
				if (c == '"') sb.Append('\\', slashes * 2 + 1);
				else sb.Append('\\', slashes);
				slashes = 0;
				sb.Append(c);
			}
			sb.Append('\\', slashes * 2);
			return sb.Append('"').ToString();
		}

		// ---- config.json ---------------------------------------------------------------

		static readonly JavaScriptSerializer Json = new JavaScriptSerializer();

		/** The whole file, so keys the tray does not know are written back unchanged. */
		public Dictionary<string, object> LoadConfig()
		{
			try
			{
				var d = Json.DeserializeObject(File.ReadAllText(ConfigFile)) as Dictionary<string, object>;
				if (d != null) return d;
			}
			catch (FileNotFoundException) { }
			catch (DirectoryNotFoundException) { }
			catch
			{
				// A file that is there but unreadable is not replaced with defaults.
				return null;
			}
			return new Dictionary<string, object>();
		}

		public bool Flag(string key, bool fallback)
		{
			var d = LoadConfig();
			object v;
			return d != null && d.TryGetValue(key, out v) && v is bool ? (bool)v : fallback;
		}

		public string Text(string key, string fallback)
		{
			var d = LoadConfig();
			object v;
			return d != null && d.TryGetValue(key, out v) && v is string ? (string)v : fallback;
		}

		public int Port()
		{
			var d = LoadConfig();
			object v;
			int p = d != null && d.TryGetValue("port", out v) && v is int ? (int)v : 4319;
			return p >= 1024 && p <= 65535 ? p : 4319;
		}

		/** Set one key and write the file atomically. Refuses to overwrite an unreadable file. */
		public string Save(string key, object value)
		{
			var d = LoadConfig();
			if (d == null) return "config.json could not be read, so it was left alone";
			d[key] = value;
			try
			{
				Directory.CreateDirectory(Config);
				var tmp = ConfigFile + ".tmp";
				File.WriteAllText(tmp, Json.Serialize(d), new UTF8Encoding(false));
				if (File.Exists(ConfigFile)) File.Replace(tmp, ConfigFile, null);
				else File.Move(tmp, ConfigFile);
				return null;
			}
			catch (Exception e)
			{
				return e.Message;
			}
		}
	}
}
