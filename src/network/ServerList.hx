package network;

import haxe.Json;
import network.Probe.ProbeResult;

typedef ServerListEntry =
{
	var name:String;
	var url:String;
	var region:String;
	var description:String;
	var official:Bool;
	var checking:Bool;
	var online:Bool;
	var ping:Float;
	var players:Int;
	var rooms:Int;
	var motd:String;
	var version:String;
	var error:Null<String>;
	var compatible:Bool;
	var checkedAt:Float;
}

/**
	A list of public servers, read from JSON files or URLs and checked for ping and player count.

	The JSON can be an array or `{"servers": [...]}`, each entry with `url` and optional `name`, `region`, `description` and `official`.
	Entries can also use `host` and `port` instead of `url`.
**/
class ServerList
{
	public var game:Null<String>;
	public var protocol:Null<String>;

	/**
		Seconds a check waits, long enough for sleeping free hosts to wake up.
	**/
	public var checkTimeout:Float = 60;

	/**
		Port used for entries with a host and no port.
	**/
	public var defaultPort:Int = 7777;

	public var entries(default, null):Array<ServerListEntry> = [];
	public var fetching(default, null):Bool = false;
	public var lastError(default, null):Null<String>;

	public var onChange:Void->Void;

	public var checking(get, never):Bool;

	var pendingFetches:Int = 0;

	public function new(?game:String, ?protocol:String)
	{
		this.game = game;
		this.protocol = protocol;
	}

	/**
		Adds the servers from a JSON text. Returns how many were added.
	**/
	public function load(text:String, official:Bool = false):Int
	{
		var data:Dynamic = null;
		try
		{
			data = Json.parse(text);
		}
		catch (e:Dynamic)
		{
			lastError = "Invalid server list: " + Std.string(e);
			return 0;
		}
		return loadData(data, official);
	}

	public function loadData(data:Dynamic, official:Bool = false):Int
	{
		var list:Array<Dynamic> = null;
		if (Std.isOfType(data, Array)) list = cast data;
		else if (data != null && Reflect.hasField(data, "servers") && Std.isOfType(data.servers, Array)) list = cast data.servers;
		if (list == null) return 0;
		var added:Int = 0;
		for (item in list)
		{
			if (item == null) continue;
			var url:String = urlOf(item);
			if (url == null) continue;
			var isOfficial:Bool = item.official == true || official;
			if (add(url, item.name != null ? Std.string(item.name) : null, item.region != null ? Std.string(item.region) : "",
				item.description != null ? Std.string(item.description) : "", isOfficial) != null) added++;
		}
		changed();
		return added;
	}

	/**
		Downloads a list from a URL and adds its servers, then checks them.
	**/
	public function fetch(url:String, official:Bool = false, ?onDone:Int->Void):Void
	{
		fetching = true;
		pendingFetches++;
		Http.getJson(url, function(data:Dynamic)
		{
			var added:Int = loadData(data, official);
			finishFetch();
			refresh();
			if (onDone != null) onDone(added);
		}, function(error:String)
		{
			lastError = error;
			finishFetch();
			if (onDone != null) onDone(0);
		});
	}

	/**
		Adds one server, or updates the name of one already listed. Returns null for a bad address.
	**/
	public function add(url:String, ?name:String, region:String = "", description:String = "", official:Bool = false):Null<ServerListEntry>
	{
		var normalized:String = normalize(url);
		if (normalized == null) return null;
		var existing:Null<ServerListEntry> = find(normalized);
		if (existing != null)
		{
			if (name != null && name.length > 0) existing.name = name;
			if (region.length > 0) existing.region = region;
			if (description.length > 0) existing.description = description;
			if (official) existing.official = true;
			return existing;
		}
		var entry:ServerListEntry = {
			name: name != null && name.length > 0 ? name : hostOf(normalized),
			url: normalized,
			region: region,
			description: description,
			official: official,
			checking: false,
			online: false,
			ping: -1,
			players: 0,
			rooms: 0,
			motd: "",
			version: "",
			error: null,
			compatible: true,
			checkedAt: 0
		};
		entries.push(entry);
		return entry;
	}

	public function remove(url:String):Bool
	{
		var entry:Null<ServerListEntry> = find(normalize(url));
		if (entry == null) return false;
		entries.remove(entry);
		changed();
		return true;
	}

	public function clear():Void
	{
		entries.resize(0);
		changed();
	}

	public function find(url:String):Null<ServerListEntry>
	{
		if (url == null) return null;
		for (entry in entries)
			if (entry.url == url) return entry;
		return null;
	}

	/**
		Checks every server again. Servers checked less than `minAge` seconds ago are skipped.
	**/
	public function refresh(minAge:Float = 0):Void
	{
		var now:Float = haxe.Timer.stamp();
		for (entry in entries)
		{
			if (entry.checking || (minAge > 0 && entry.checkedAt > 0 && now - entry.checkedAt < minAge)) continue;
			check(entry);
		}
		changed();
	}

	public function check(entry:ServerListEntry):Void
	{
		entry.checking = true;
		Probe.server(entry.url, function(result:ProbeResult)
		{
			apply(entry, result);
			if (result.online && result.ping > 1500)
			{
				Probe.server(entry.url, function(second:ProbeResult)
				{
					if (second.online) apply(entry, second);
					changed();
				}, 10);
			}
			changed();
		}, checkTimeout);
	}

	/**
		The online, compatible server with the lowest ping, official ones first.
	**/
	public function best():Null<ServerListEntry>
	{
		var sorted:Array<ServerListEntry> = this.sorted();
		for (entry in sorted)
			if (entry.online && entry.compatible) return entry;
		return null;
	}

	/**
		Online servers first, then official, then by ping.
	**/
	public function sorted():Array<ServerListEntry>
	{
		var list:Array<ServerListEntry> = entries.copy();
		list.sort(function(a, b)
		{
			var aUp:Bool = a.online && a.compatible;
			var bUp:Bool = b.online && b.compatible;
			if (aUp != bUp) return aUp ? -1 : 1;
			if (a.official != b.official) return a.official ? -1 : 1;
			if (a.ping != b.ping)
			{
				if (a.ping < 0) return 1;
				if (b.ping < 0) return -1;
				return a.ping < b.ping ? -1 : 1;
			}
			return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0);
		});
		return list;
	}

	/**
		Call every frame so finished checks run their callbacks.
	**/
	public function update():Void
	{
		Http.update();
	}

	function apply(entry:ServerListEntry, result:ProbeResult):Void
	{
		entry.checking = false;
		entry.checkedAt = haxe.Timer.stamp();
		entry.online = result.online;
		entry.ping = result.ping;
		entry.error = result.error;
		entry.compatible = true;
		if (result.info != null)
		{
			entry.players = result.info.clients;
			entry.rooms = result.info.rooms;
			entry.motd = result.info.motd;
			entry.version = result.info.version;
			if (entry.name == hostOf(entry.url) && result.info.name.length > 0) entry.name = result.info.name;
		}
		if (game != null && result.game != null && result.game != game) entry.compatible = false;
		if (protocol != null && result.protocol != null && result.protocol != protocol) entry.compatible = false;
		if (!entry.compatible) entry.error = "Made for another game or version";
	}

	function finishFetch():Void
	{
		pendingFetches--;
		if (pendingFetches <= 0)
		{
			pendingFetches = 0;
			fetching = false;
		}
		changed();
	}

	function changed():Void
	{
		if (onChange != null) onChange();
	}

	function get_checking():Bool
	{
		for (entry in entries)
			if (entry.checking) return true;
		return false;
	}

	function urlOf(item:Dynamic):Null<String>
	{
		if (item.url != null) return Std.string(item.url);
		if (item.host != null)
		{
			var port:Int = item.port != null ? Std.int(item.port) : defaultPort;
			return Std.string(item.host) + ":" + port;
		}
		return null;
	}

	/**
		Turns an address into a WebSocket URL, or null when it is empty.
	**/
	public function normalize(address:String):Null<String>
	{
		if (address == null) return null;
		var trimmed:String = StringTools.trim(address);
		if (trimmed.length == 0) return null;
		if (StringTools.startsWith(trimmed, "https://")) trimmed = "wss://" + trimmed.substr(8);
		else if (StringTools.startsWith(trimmed, "http://")) trimmed = "ws://" + trimmed.substr(7);
		if (!StringTools.startsWith(trimmed, "ws://") && !StringTools.startsWith(trimmed, "wss://"))
		{
			var hasPort:Bool = trimmed.indexOf(":") > 0 && trimmed.indexOf("]") < 0 && trimmed.split(":").length == 2;
			trimmed = "ws://" + (hasPort ? trimmed : trimmed + ":" + defaultPort);
		}
		var schemeEnd:Int = trimmed.indexOf("://") + 3;
		if (trimmed.indexOf("/", schemeEnd) < 0) trimmed += "/";
		return trimmed;
	}

	static function hostOf(url:String):String
	{
		var start:Int = url.indexOf("://");
		var rest:String = start >= 0 ? url.substr(start + 3) : url;
		var slash:Int = rest.indexOf("/");
		return slash >= 0 ? rest.substr(0, slash) : rest;
	}
}
