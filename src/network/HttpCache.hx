package network;

import haxe.Json;
import haxe.io.Bytes;

typedef CachedAnswer =
{
	var url:String;
	var bytes:Bytes;
	var etag:Null<String>;
	var modified:Null<String>;
	var type:Null<String>;
	var stored:Float;
	var maxAge:Float;
}

/**
	Keeps answers in memory and, with a folder, on disk. The server's `Cache-Control`, `ETag` and `Last-Modified`
	decide when an answer can be used again and when it has to be checked.
**/
class HttpCache
{
	public var folder(default, null):Null<String>;
	public var maxBytes:Float;
	public var maxDiskBytes:Float;
	/**
		Seconds an answer is used without asking when the server says nothing about it.
	**/
	public var defaultAge:Float = 0;

	public var size(default, null):Float = 0;
	public var count(get, never):Int;

	var entries:Map<String, CachedAnswer> = new Map();
	var order:Array<String> = [];

	public function new(?folder:String, maxBytes:Float = 16777216, maxDiskBytes:Float = 67108864)
	{
		this.folder = folder;
		this.maxBytes = maxBytes;
		this.maxDiskBytes = maxDiskBytes;
	}

	inline function get_count():Int
	{
		return order.length;
	}

	static function now():Float
	{
		return Date.now().getTime() / 1000;
	}

	public function get(url:String):Null<CachedAnswer>
	{
		var entry:Null<CachedAnswer> = entries.get(url);
		if (entry != null)
		{
			order.remove(url);
			order.push(url);
			return entry;
		}
		entry = read(url);
		if (entry != null) remember(entry);
		return entry;
	}

	public function isFresh(entry:CachedAnswer):Bool
	{
		var age:Float = now() - entry.stored;
		return age >= 0 && age < entry.maxAge;
	}

	public function put(url:String, bytes:Bytes, headers:Map<String, String>, ?forcedAge:Float):Bool
	{
		var control:String = headers.exists("cache-control") ? headers.get("cache-control").toLowerCase() : "";
		if (forcedAge == null && control.indexOf("no-store") >= 0) return false;
		var etag:Null<String> = headers.get("etag");
		var modified:Null<String> = headers.get("last-modified");
		var age:Float = forcedAge != null ? forcedAge : maxAge(control);
		if (age <= 0 && etag == null && modified == null) return false;
		var entry:CachedAnswer = {
			url: url,
			bytes: bytes,
			etag: etag,
			modified: modified,
			type: headers.get("content-type"),
			stored: now(),
			maxAge: age
		};
		remember(entry);
		write(entry);
		return true;
	}

	/**
		The server said that the answer is still the same.
	**/
	public function renew(url:String, headers:Map<String, String>, ?forcedAge:Float):Void
	{
		var entry:Null<CachedAnswer> = get(url);
		if (entry == null) return;
		entry.stored = now();
		if (forcedAge != null) entry.maxAge = forcedAge;
		else if (headers.exists("cache-control")) entry.maxAge = maxAge(headers.get("cache-control").toLowerCase());
		write(entry);
	}

	function maxAge(control:String):Float
	{
		if (control.indexOf("no-cache") >= 0) return 0;
		var pattern:EReg = ~/(?:^|[\s,])max-age\s*=\s*"?(\d+)/;
		return pattern.match(control) ? Std.parseFloat(pattern.matched(1)) : defaultAge;
	}

	public function remove(url:String):Void
	{
		var entry:Null<CachedAnswer> = entries.get(url);
		if (entry != null) size -= entry.bytes.length;
		entries.remove(url);
		order.remove(url);
		#if sys
		if (folder != null)
		{
			try
			{
				if (sys.FileSystem.exists(file(url))) sys.FileSystem.deleteFile(file(url));
			}
			catch (e:Dynamic) {}
		}
		#end
	}

	public function clear(disk:Bool = true):Void
	{
		entries = new Map();
		order = [];
		size = 0;
		#if sys
		if (!disk || folder == null || !sys.FileSystem.exists(folder)) return;
		for (name in sys.FileSystem.readDirectory(folder))
		{
			if (!StringTools.endsWith(name, ".cache")) continue;
			try
			{
				sys.FileSystem.deleteFile(folder + "/" + name);
			}
			catch (e:Dynamic) {}
		}
		#end
	}

	function remember(entry:CachedAnswer):Void
	{
		var old:Null<CachedAnswer> = entries.get(entry.url);
		if (old != null) size -= old.bytes.length;
		order.remove(entry.url);
		if (entry.bytes.length > maxBytes / 2)
		{
			entries.remove(entry.url);
			return;
		}
		entries.set(entry.url, entry);
		order.push(entry.url);
		size += entry.bytes.length;
		while (size > maxBytes && order.length > 1)
		{
			var url:String = order.shift();
			size -= entries.get(url).bytes.length;
			entries.remove(url);
		}
	}

	function file(url:String):String
	{
		return folder + "/" + haxe.crypto.Sha1.encode(url) + ".cache";
	}

	function read(url:String):Null<CachedAnswer>
	{
		#if sys
		if (folder == null) return null;
		var path:String = file(url);
		try
		{
			if (!sys.FileSystem.exists(path)) return null;
			var content:Bytes = sys.io.File.getBytes(path);
			var split:Int = 0;
			while (split < content.length && content.get(split) != 10)
				split++;
			var head:Dynamic = Json.parse(content.getString(0, split));
			var bytes:Bytes = content.sub(split + 1, content.length - split - 1);
			if (head.url != url || head.length != bytes.length) return null;
			return {
				url: url,
				bytes: bytes,
				etag: head.etag,
				modified: head.modified,
				type: head.type,
				stored: head.stored,
				maxAge: head.maxAge
			};
		}
		catch (e:Dynamic)
		{
			return null;
		}
		#else
		return null;
		#end
	}

	function write(entry:CachedAnswer):Void
	{
		#if sys
		if (folder == null) return;
		try
		{
			if (!sys.FileSystem.exists(folder)) sys.FileSystem.createDirectory(folder);
			var head:Bytes = Bytes.ofString(Json.stringify({
				url: entry.url,
				length: entry.bytes.length,
				etag: entry.etag,
				modified: entry.modified,
				type: entry.type,
				stored: entry.stored,
				maxAge: entry.maxAge
			}) + "\n");
			var path:String = file(entry.url);
			var output:sys.io.FileOutput = sys.io.File.write(path + ".new", true);
			output.writeFullBytes(head, 0, head.length);
			output.writeFullBytes(entry.bytes, 0, entry.bytes.length);
			output.close();
			if (sys.FileSystem.exists(path)) sys.FileSystem.deleteFile(path);
			sys.FileSystem.rename(path + ".new", path);
			written += head.length + entry.bytes.length;
			if (written < 0 || written > maxDiskBytes / 8) trimDisk();
		}
		catch (e:Dynamic) {}
		#end
	}

	#if sys
	var written:Float = -1;

	/**
		Delete the oldest files until the folder fits in `maxDiskBytes`.
	**/
	public function trimDisk():Void
	{
		written = 0;
		if (folder == null || !sys.FileSystem.exists(folder)) return;
		var files:Array<{path:String, size:Float, time:Float}> = [];
		var total:Float = 0;
		for (name in sys.FileSystem.readDirectory(folder))
		{
			if (!StringTools.endsWith(name, ".cache")) continue;
			var path:String = folder + "/" + name;
			try
			{
				var stat:sys.FileStat = sys.FileSystem.stat(path);
				files.push({path: path, size: stat.size, time: stat.mtime.getTime()});
				total += stat.size;
			}
			catch (e:Dynamic) {}
		}
		if (total <= maxDiskBytes) return;
		files.sort((a, b) -> a.time < b.time ? -1 : (a.time > b.time ? 1 : 0));
		for (entry in files)
		{
			if (total <= maxDiskBytes * 0.8) break;
			try
			{
				sys.FileSystem.deleteFile(entry.path);
				total -= entry.size;
			}
			catch (e:Dynamic) {}
		}
	}
	#end
}
