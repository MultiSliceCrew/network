package network;

class Url
{
	public var scheme:String = "http";
	public var host:String = "";
	public var port:Int = 80;
	public var defaultPort:Bool = true;
	public var path:String = "/";
	public var query:String = "";

	public var secure(get, never):Bool;
	public var resource(get, never):String;
	public var origin(get, never):String;

	public function new() {}

	inline function get_secure():Bool
	{
		return scheme == "https" || scheme == "wss";
	}

	function get_resource():String
	{
		return query.length > 0 ? path + "?" + query : path;
	}

	function get_origin():String
	{
		var name:String = host.indexOf(":") >= 0 ? '[$host]' : host;
		return defaultPort ? '$scheme://$name' : '$scheme://$name:$port';
	}

	public function toString():String
	{
		return origin + resource;
	}

	public static function parse(url:String):Url
	{
		var pattern:EReg = ~/^(https?|wss?):\/\/(\[[^\]]+\]|[^:\/?#]+)(?::(\d+))?([^#]*)/i;
		if (!pattern.match(StringTools.trim(url))) throw "Invalid address: " + url;
		var result:Url = new Url();
		result.scheme = pattern.matched(1).toLowerCase();
		result.host = pattern.matched(2);
		if (StringTools.startsWith(result.host, "[")) result.host = result.host.substr(1, result.host.length - 2);
		var usual:Int = result.secure ? 443 : 80;
		var port:Null<Int> = pattern.matched(3) != null ? Std.parseInt(pattern.matched(3)) : null;
		result.port = port != null ? port : usual;
		result.defaultPort = result.port == usual;
		result.setResource(pattern.matched(4));
		return result;
	}

	function setResource(text:Null<String>):Void
	{
		if (text == null) text = "";
		var hash:Int = text.indexOf("#");
		if (hash >= 0) text = text.substr(0, hash);
		var split:Int = text.indexOf("?");
		query = split >= 0 ? text.substr(split + 1) : "";
		path = split >= 0 ? text.substr(0, split) : text;
		if (path.length == 0) path = "/";
		path = StringTools.replace(path, " ", "%20");
		query = StringTools.replace(query, " ", "%20");
	}

	/**
		The address a link points to when it is found at this address, as in a redirect.
	**/
	public function follow(link:String):Url
	{
		if (~/^(https?|wss?):\/\//i.match(link)) return parse(link);
		if (StringTools.startsWith(link, "//")) return parse(scheme + ":" + link);
		var result:Url = new Url();
		result.scheme = scheme;
		result.host = host;
		result.port = port;
		result.defaultPort = defaultPort;
		if (StringTools.startsWith(link, "/")) result.setResource(link);
		else if (StringTools.startsWith(link, "?")) result.setResource(path + link);
		else result.setResource(path.substr(0, path.lastIndexOf("/") + 1) + link);
		result.path = clean(result.path);
		return result;
	}

	static function clean(path:String):String
	{
		if (path.indexOf("./") < 0 && !StringTools.endsWith(path, "/.") && !StringTools.endsWith(path, "/..")) return path;
		var parts:Array<String> = [];
		var source:Array<String> = path.split("/");
		for (index in 0...source.length)
		{
			var part:String = source[index];
			var last:Bool = index == source.length - 1;
			switch (part)
			{
				case ".":
					if (last) parts.push("");
				case "..":
					if (parts.length > 1) parts.pop();
					if (last) parts.push("");
				default:
					parts.push(part);
			}
		}
		return parts.join("/");
	}

	/**
		Turn `{page: 2, tags: ["a", "b"]}` into `page=2&tags=a&tags=b`. Null values are left out.
	**/
	public static function encode(values:Dynamic):String
	{
		var parts:Array<String> = [];
		if (values == null) return "";
		var names:Array<String> = Reflect.fields(values);
		names.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));
		for (name in names)
		{
			var value:Dynamic = Reflect.field(values, name);
			if (value == null) continue;
			var list:Array<Dynamic> = Std.isOfType(value, Array) ? value : [value];
			for (entry in list)
				if (entry != null) parts.push(StringTools.urlEncode(name) + "=" + StringTools.urlEncode(Std.string(entry)));
		}
		return parts.join("&");
	}

	public static function decode(query:String):Map<String, String>
	{
		var values:Map<String, String> = new Map();
		if (query == null) return values;
		if (StringTools.startsWith(query, "?")) query = query.substr(1);
		for (part in query.split("&"))
		{
			if (part.length == 0) continue;
			var split:Int = part.indexOf("=");
			var name:String = split >= 0 ? part.substr(0, split) : part;
			var value:String = split >= 0 ? part.substr(split + 1) : "";
			values.set(StringTools.urlDecode(StringTools.replace(name, "+", " ")), StringTools.urlDecode(StringTools.replace(value, "+", " ")));
		}
		return values;
	}

	public static function withQuery(url:String, values:Dynamic):String
	{
		var text:String = encode(values);
		if (text.length == 0) return url;
		var hash:Int = url.indexOf("#");
		var end:String = hash >= 0 ? url.substr(hash) : "";
		if (hash >= 0) url = url.substr(0, hash);
		var separator:String = url.indexOf("?") < 0 ? "?" : (StringTools.endsWith(url, "?") || StringTools.endsWith(url, "&") ? "" : "&");
		return url + separator + text + end;
	}

	public static function join(base:String, path:String):String
	{
		if (base == null || base.length == 0 || ~/^[a-z]+:\/\//i.match(path)) return path;
		if (path.length == 0) return base;
		while (StringTools.endsWith(base, "/"))
			base = base.substr(0, base.length - 1);
		return StringTools.startsWith(path, "/") || StringTools.startsWith(path, "?") ? base + path : base + "/" + path;
	}
}
