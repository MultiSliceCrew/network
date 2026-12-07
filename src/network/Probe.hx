package network;

import network.Types.ServerInfo;

typedef ProbeResult =
{
	var url:String;
	var online:Bool;
	var ping:Float;
	var info:Null<ServerInfo>;
	var game:Null<String>;
	var protocol:Null<String>;
	var error:Null<String>;
}

class Probe
{
	public static function healthUrl(url:String):String
	{
		var result:String = StringTools.trim(url);
		if (StringTools.startsWith(result, "wss://")) result = "https://" + result.substr(6);
		else if (StringTools.startsWith(result, "ws://")) result = "http://" + result.substr(5);
		else if (!StringTools.startsWith(result, "http://") && !StringTools.startsWith(result, "https://")) result = "http://" + result;
		var schemeEnd:Int = result.indexOf("://") + 3;
		var slash:Int = result.indexOf("/", schemeEnd);
		if (slash >= 0) result = result.substr(0, slash);
		return result + "/health";
	}

	public static function server(url:String, callback:ProbeResult->Void, ?timeoutSeconds:Float):Void
	{
		var started:Float = haxe.Timer.stamp();
		Http.getJson(healthUrl(url), function(data:Dynamic)
		{
			var ping:Float = Math.round((haxe.Timer.stamp() - started) * 1000);
			if (data == null)
			{
				callback({url: url, online: false, ping: -1, info: null, game: null, protocol: null, error: "Empty answer"});
				return;
			}
			callback({
				url: url,
				online: true,
				ping: ping,
				info: {
					name: data.name != null ? Std.string(data.name) : "",
					version: data.version != null ? Std.string(data.version) : "",
					motd: data.motd != null ? Std.string(data.motd) : "",
					clients: data.clients != null ? Std.int(data.clients) : 0,
					rooms: data.rooms != null ? Std.int(data.rooms) : 0,
					uptime: data.uptime != null ? data.uptime : 0
				},
				game: data.game != null ? Std.string(data.game) : null,
				protocol: data.protocol != null ? Std.string(data.protocol) : null,
				error: null
			});
		}, function(error:String)
		{
			callback({url: url, online: false, ping: -1, info: null, game: null, protocol: null, error: error});
		}, timeoutSeconds);
	}

	public static function servers(urls:Array<String>, callback:Array<ProbeResult>->Void):Void
	{
		var results:Array<Null<ProbeResult>> = [for (_ in urls) null];
		var remaining:Int = urls.length;
		if (remaining == 0)
		{
			callback([]);
			return;
		}
		for (index in 0...urls.length)
		{
			server(urls[index], function(result)
			{
				results[index] = result;
				remaining--;
				if (remaining == 0)
				{
					var finished:Array<ProbeResult> = [for (entry in results) entry];
					finished.sort(function(a, b)
					{
						if (a.online != b.online) return a.online ? -1 : 1;
						return a.ping < b.ping ? -1 : (a.ping > b.ping ? 1 : 0);
					});
					callback(finished);
				}
			});
		}
	}

	public static function update():Void
	{
		Http.update();
	}
}
