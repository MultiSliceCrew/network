package network;

#if (sys && target.threaded)
import haxe.Json;
import haxe.io.Bytes;
import sys.FileSystem;
import sys.io.File;
import sys.io.FileOutput;

enum DownloadState
{
	IDLE;
	RUNNING;
	PAUSED;
	CHECKING;
	DONE;
	FAILED;
	CANCELLED;
}

typedef DownloadOptions =
{
	/** MD5, SHA-1 or SHA-256 of the file in hexadecimal. The size of the text says which one it is. **/
	var ?checksum:String;
	/** The exact size of the file in bytes. **/
	var ?size:Float;
	var ?headers:Map<String, String>;
	/** New tries for each address before the next one. **/
	var ?retries:Int;
	/** Seconds without receiving anything before trying again. **/
	var ?timeout:Float;
	/** Bytes per second, or 0 for no limit. **/
	var ?speedLimit:Float;
}

private typedef PartInfo =
{
	var url:String;
	var etag:Null<String>;
	var modified:Null<String>;
	var total:Float;
}

/**
	Downloads one file to disk. It continues from where it stopped, even in another run of the game, tries other
	addresses when one fails, and only gives the file its final name after checking it.
	Call `update()` every frame; callbacks run inside it.
**/
class Download
{
	public var urls(default, null):Array<String>;
	public var path(default, null):String;
	public var options(default, null):DownloadOptions;
	public var state(default, null):DownloadState = IDLE;

	public var received(default, null):Float = 0;
	public var total(default, null):Float = -1;
	/** Bytes per second, from the last seconds. **/
	public var speed(default, null):Float = 0;
	/** Bytes that were already on disk when it started. **/
	public var resumedFrom(default, null):Float = 0;
	public var error(default, null):Null<String> = null;

	public var progress(get, never):Float;
	/** Seconds left, or -1 while it isn't known. **/
	public var secondsLeft(get, never):Float;

	public var onProgress:Download->Void;
	public var onDone:Download->Void;
	public var onError:Download->Void;

	var lock:sys.thread.Mutex = new sys.thread.Mutex();
	var run:Int = 0;
	var outcome:Null<{run:Int, error:Null<String>}> = null;
	var checking:Bool = false;
	var samples:Array<{time:Float, bytes:Float}> = [];
	var reported:Float = -1;
	var partPath:String;
	var infoPath:String;

	public function new(url:Dynamic, path:String, ?options:DownloadOptions)
	{
		this.urls = Std.isOfType(url, Array) ? (cast url : Array<String>).copy() : [Std.string(url)];
		this.path = path;
		this.options = options != null ? options : {};
		partPath = path + ".part";
		infoPath = path + ".part.json";
	}

	function get_progress():Float
	{
		if (state == DONE) return 1;
		return total > 0 ? Math.min(1, received / total) : 0;
	}

	function get_secondsLeft():Float
	{
		if (state == DONE) return 0;
		return total > 0 && speed > 1 && state == RUNNING ? (total - received) / speed : -1;
	}

	public function start():Download
	{
		if (state == RUNNING || state == CHECKING || state == DONE) return this;
		state = RUNNING;
		error = null;
		speed = 0;
		samples = [];
		checking = false;
		lock.acquire();
		outcome = null;
		var current:Int = ++run;
		lock.release();
		sys.thread.Thread.create(function() work(current));
		return this;
	}

	/**
		Stop and keep what was downloaded. `start()` continues from there.
	**/
	public function pause():Void
	{
		if (state != RUNNING) return;
		leave();
		state = PAUSED;
		speed = 0;
	}

	/**
		Stop and delete what was downloaded.
	**/
	public function cancel():Void
	{
		if (state == DONE || state == CANCELLED) return;
		var working:Bool = state == RUNNING || state == CHECKING;
		leave();
		state = CANCELLED;
		speed = 0;
		if (!working) discard();
	}

	function leave():Void
	{
		lock.acquire();
		run++;
		outcome = null;
		lock.release();
	}

	public function update():Void
	{
		if (state != RUNNING && state != CHECKING) return;
		lock.acquire();
		var result = outcome;
		if (result != null && result.run == run) outcome = null;
		else result = null;
		lock.release();

		if (checking && state == RUNNING) state = CHECKING;
		var now:Float = haxe.Timer.stamp();
		if (state == RUNNING && (samples.length == 0 || now - samples[samples.length - 1].time >= 0.25))
		{
			samples.push({time: now, bytes: received});
			while (samples.length > 13)
				samples.shift();
			var first = samples[0];
			if (now - first.time > 0.2) speed = Math.max(0, (received - first.bytes) / (now - first.time));
		}
		if (received != reported)
		{
			reported = received;
			if (onProgress != null) onProgress(this);
		}
		if (result == null) return;
		speed = 0;
		error = result.error;
		if (error == null)
		{
			state = DONE;
			if (onDone != null) onDone(this);
		}
		else
		{
			state = FAILED;
			if (onError != null) onError(this);
		}
	}

	inline function stopped(current:Int):Bool
	{
		return run != current;
	}

	function finish(current:Int, error:Null<String>):Void
	{
		lock.acquire();
		if (run == current) outcome = {run: current, error: error};
		lock.release();
	}

	function discard():Void
	{
		for (file in [partPath, infoPath])
		{
			try
			{
				if (FileSystem.exists(file)) FileSystem.deleteFile(file);
			}
			catch (e:Dynamic) {}
		}
	}

	function readInfo():Null<PartInfo>
	{
		try
		{
			if (!FileSystem.exists(partPath) || !FileSystem.exists(infoPath)) return null;
			var info:PartInfo = Json.parse(File.getContent(infoPath));
			return info.etag == null && info.modified == null && options.checksum == null ? null : info;
		}
		catch (e:Dynamic)
		{
			return null;
		}
	}

	function work(current:Int):Void
	{
		var message:String = "There is no address to download from";
		try
		{
			var folder:String = haxe.io.Path.directory(path);
			if (folder.length > 0 && !FileSystem.exists(folder)) FileSystem.createDirectory(folder);
		}
		catch (e:Dynamic)
		{
			finish(current, "Could not create the folder: " + Std.string(e));
			return;
		}
		var tries:Int = options.retries != null ? options.retries : 3;
		for (url in urls)
		{
			var backoff:Backoff = new Backoff(0.5, 15);
			var left:Int = tries;
			while (true)
			{
				if (stopped(current)) return close(current);
				var before:Float = received;
				var failure = attempt(current, url);
				if (stopped(current)) return close(current);
				if (failure == null)
				{
					message = verify(current);
					if (stopped(current)) return close(current);
					if (message == null)
					{
						finish(current, null);
						return;
					}
					discard();
					received = 0;
					break;
				}
				message = failure.message;
				if (!failure.temporary) break;
				if (received > before) left = tries;
				if (left-- <= 0) break;
				var until:Float = haxe.Timer.stamp() + backoff.next();
				while (haxe.Timer.stamp() < until && !stopped(current))
					Sys.sleep(0.05);
			}
		}
		finish(current, message);
	}

	function close(current:Int):Void
	{
		if (state == CANCELLED && run == current + 1) discard();
	}

	function attempt(current:Int, address:String):Null<{message:String, temporary:Bool}>
	{
		var output:Null<FileOutput> = null;
		var failure:Null<{message:String, temporary:Bool}> = null;
		try
		{
			var info:Null<PartInfo> = readInfo();
			var offset:Float = info != null ? FileSystem.stat(partPath).size : 0;
			if (info != null && info.total > 0 && offset >= info.total)
			{
				if (offset == info.total)
				{
					received = total = offset;
					return null;
				}
				discard();
				offset = 0;
				info = null;
			}
			resumedFrom = offset;
			received = offset;
			var headers:Map<String, String> = new Map();
			if (options.headers != null)
				for (key in options.headers.keys())
					headers.set(key, options.headers.get(key));
			headers.set("Accept-Encoding", "identity");
			if (offset > 0)
			{
				headers.set("Range", 'bytes=${wholeNumber(offset)}-');
				var tag:Null<String> = info.etag != null && !StringTools.startsWith(info.etag, "W/") ? info.etag : info.modified;
				if (tag != null && info.url == address) headers.set("If-Range", tag);
			}

			var url:Url = Url.parse(address);
			var limitStart:Float = haxe.Timer.stamp();
			var limitBytes:Float = 0;
			var expected:Float = -1;
			for (step in 0...8)
			{
				var redirect:Null<String> = null;
				HttpConnection.exchange(url, "GET", headers, null, options.timeout != null ? options.timeout : 20, function(head)
				{
					var status:Int = head.status;
					if (status >= 301 && status <= 308 && status != 304 && head.headers.exists("location"))
					{
						redirect = head.headers.get("location");
						return true;
					}
					if (status == 416)
					{
						discard();
						received = 0;
						failure = {message: "The file changed on the server", temporary: true};
						return false;
					}
					if (status != 200 && status != 206)
					{
						failure = {message: 'The server answered $status', temporary: status == 408 || status == 429 || status >= 500};
						return false;
					}
					var append:Bool = status == 206 && offset > 0;
					if (append)
					{
						var range:EReg = ~/bytes\s+(\d+)-\d+\/(\d+|\*)/i;
						if (!range.match(head.headers.exists("content-range") ? head.headers.get("content-range") : "")
							|| Std.parseFloat(range.matched(1)) != offset)
						{
							discard();
							failure = {message: "The server sent another part of the file", temporary: true};
							return false;
						}
						total = range.matched(2) == "*" ? (head.length >= 0 ? offset + head.length : -1) : Std.parseFloat(range.matched(2));
					}
					else
					{
						received = 0;
						resumedFrom = 0;
						total = head.length;
					}
					expected = total;
					if (options.size != null && total >= 0 && total != options.size)
					{
						failure = {message: "The file on the server has another size", temporary: false};
						return false;
					}
					File.saveContent(infoPath, Json.stringify({
						url: address,
						etag: head.headers.get("etag"),
						modified: head.headers.get("last-modified"),
						total: total
					}));
					output = append ? File.append(partPath, true) : File.write(partPath, true);
					return !stopped(current);
				}, function(bytes:Bytes, position:Int, length:Int)
				{
					if (output == null) return true;
					output.writeFullBytes(bytes, position, length);
					received += length;
					var limit:Float = options.speedLimit != null ? options.speedLimit : 0;
					if (limit > 0)
					{
						limitBytes += length;
						var early:Float = limitBytes / limit - (haxe.Timer.stamp() - limitStart);
						if (early > 0.01) Sys.sleep(Math.min(early, 0.5));
					}
					return !stopped(current);
				});
				if (redirect == null) break;
				if (step == 7) throw "Too many redirects";
				var next:Url = url.follow(redirect);
				if (url.secure && !next.secure) throw "The server sent a secure download to an insecure address";
				if (next.origin != url.origin)
					for (name in ["Authorization", "Cookie"])
						headers.remove(name);
				url = next;
			}
			if (failure == null && expected >= 0 && received < expected && !stopped(current)) failure = {message: "The download stopped early", temporary: true};
		}
		catch (e:Dynamic)
		{
			failure = {message: Std.string(e), temporary: true};
		}
		if (output != null)
		{
			try
			{
				output.close();
			}
			catch (e:Dynamic)
			{
				if (failure == null) failure = {message: Std.string(e), temporary: false};
			}
		}
		return failure;
	}

	static function wholeNumber(value:Float):String
	{
		if (value < 1000000000) return Std.string(Std.int(value));
		var high:Int = Std.int(Math.ffloor(value / 1000000000));
		var low:Int = Std.int(value - high * 1000000000.0);
		return high + StringTools.lpad(Std.string(low), "0", 9);
	}

	function verify(current:Int):Null<String>
	{
		checking = true;
		try
		{
			var size:Float = FileSystem.stat(partPath).size;
			if (options.size != null && size != options.size) return "The downloaded file has the wrong size";
			if (options.checksum != null && options.checksum.length > 0)
			{
				var algorithm:Null<String> = Checksum.guess(options.checksum);
				if (algorithm != null)
				{
					var found:Null<String> = checksumOf(partPath, algorithm, () -> stopped(current));
					if (found == null) return "Stopped";
					if (found != StringTools.trim(options.checksum).toLowerCase()) return "The downloaded file is damaged";
				}
			}
			if (FileSystem.exists(path)) FileSystem.deleteFile(path);
			FileSystem.rename(partPath, path);
			if (FileSystem.exists(infoPath)) FileSystem.deleteFile(infoPath);
			received = total = size;
		}
		catch (e:Dynamic)
		{
			return "Could not save the file: " + Std.string(e);
		}
		return null;
	}

	public static function checksumOf(path:String, algorithm:String, ?stop:Void->Bool):Null<String>
	{
		var sum:Checksum = new Checksum(algorithm);
		var input:sys.io.FileInput = File.read(path, true);
		var part:Bytes = Bytes.alloc(65536);
		try
		{
			while (true)
			{
				if (stop != null && stop())
				{
					input.close();
					return null;
				}
				var count:Int = input.readBytes(part, 0, part.length);
				if (count <= 0) break;
				sum.add(part, 0, count);
			}
		}
		catch (e:haxe.io.Eof) {}
		input.close();
		return sum.finish();
	}
}
#end
