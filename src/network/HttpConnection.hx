package network;

#if (!js && target.threaded)
import haxe.io.Bytes;
import haxe.io.Eof;
import sys.net.Socket;
import sys.thread.Mutex;

typedef HttpHead =
{
	var status:Int;
	var headers:Map<String, String>;
	var length:Float;
}

/**
	One HTTP/1.1 connection. Connections stay open for a while and are used again for the next request
	to the same server, which skips the connection and TLS handshakes.
**/
@:noCompletion
class HttpConnection
{
	public static var idleSeconds:Float = 20;
	public static var maxIdlePerHost:Int = 6;
	public static var opened(default, null):Int = 0;
	public static var reused(default, null):Int = 0;

	static inline var BUFFER:Int = 16384;

	static var pool:Map<String, Array<HttpConnection>> = new Map();
	static var lock:Mutex = new Mutex();

	var key:String;
	var socket:Socket;
	var idleSince:Float = 0;
	var buffer:Bytes = Bytes.alloc(BUFFER);
	var position:Int = 0;
	var available:Int = 0;
	var answered:Bool = false;
	var used:Bool = false;

	function new(key:String)
	{
		this.key = key;
	}

	public static function closeIdle(all:Bool = false):Void
	{
		var now:Float = haxe.Timer.stamp();
		var old:Array<HttpConnection> = [];
		lock.acquire();
		for (name in [for (name in pool.keys()) name])
		{
			var list:Array<HttpConnection> = pool.get(name);
			var kept:Array<HttpConnection> = [];
			for (connection in list)
				if (all || now - connection.idleSince > idleSeconds) old.push(connection);
				else kept.push(connection);
			if (kept.length == 0) pool.remove(name);
			else pool.set(name, kept);
		}
		lock.release();
		for (connection in old)
			connection.close();
	}

	static function take(url:Url, timeout:Float, fresh:Bool):HttpConnection
	{
		var key:String = url.origin;
		if (!fresh)
		{
			closeIdle();
			lock.acquire();
			var list:Null<Array<HttpConnection>> = pool.get(key);
			var found:Null<HttpConnection> = list != null && list.length > 0 ? list.pop() : null;
			if (found != null) reused++;
			lock.release();
			if (found != null) return found;
		}
		var connection:HttpConnection = new HttpConnection(key);
		connection.open(url, timeout);
		return connection;
	}

	function open(url:Url, timeout:Float):Void
	{
		#if (cpp || hl || neko || eval || java || python || php)
		if (url.secure)
		{
			var secure:sys.ssl.Socket = new sys.ssl.Socket();
			secure.verifyCert = WebSocket.verifyCertificates;
			secure.setHostname(url.host);
			socket = secure;
		}
		else socket = new Socket();
		#else
		if (url.secure) throw "https is not supported on this target";
		socket = new Socket();
		#end
		socket.setTimeout(timeout);
		try
		{
			@:privateAccess socket.connect(WebSocket.resolve(url.host), url.port);
		}
		catch (e:Dynamic)
		{
			@:privateAccess WebSocket.forget(url.host);
			close();
			throw e;
		}
		try
		{
			socket.setFastSend(true);
		}
		catch (e:Dynamic) {}
		lock.acquire();
		opened++;
		lock.release();
	}

	function close():Void
	{
		var current:Socket = socket;
		socket = null;
		if (current == null) return;
		try
		{
			current.close();
		}
		catch (e:Dynamic) {}
	}

	function keep():Void
	{
		used = true;
		idleSince = haxe.Timer.stamp();
		lock.acquire();
		var list:Null<Array<HttpConnection>> = pool.get(key);
		if (list == null)
		{
			list = [];
			pool.set(key, list);
		}
		var full:Bool = list.length >= maxIdlePerHost;
		if (!full) list.push(this);
		lock.release();
		if (full) close();
	}

	/**
		Send a request and read the answer. `onHead` runs when the headers arrive and `onChunk` for each part of
		the body; when one of them returns false the request stops there. Blocks the thread that calls it.
	**/
	public static function exchange(url:Url, method:String, headers:Map<String, String>, body:Null<Bytes>, timeout:Float,
			onHead:HttpHead->Bool, onChunk:(bytes:Bytes, position:Int, length:Int) -> Bool):Void
	{
		var safe:Bool = method == "GET" || method == "HEAD";
		var connection:HttpConnection = take(url, timeout, !safe);
		try
		{
			connection.run(url, method, headers, body, timeout, onHead, onChunk);
		}
		catch (e:Dynamic)
		{
			var stale:Bool = connection.used && !connection.answered;
			connection.close();
			if (!stale) throw explain(e, url);
			connection = take(url, timeout, true);
			try
			{
				connection.run(url, method, headers, body, timeout, onHead, onChunk);
			}
			catch (e:Dynamic)
			{
				connection.close();
				throw explain(e, url);
			}
		}
	}

	static function explain(error:Dynamic, url:Url):Dynamic
	{
		if (Std.isOfType(error, Eof)) return "The server closed the connection";
		var text:String = Std.string(error);
		if (text.indexOf("Blocked") >= 0) return "Timed out";
		return Std.isOfType(error, String) ? error : text;
	}

	function run(url:Url, method:String, headers:Map<String, String>, body:Null<Bytes>, timeout:Float, onHead:HttpHead->Bool,
			onChunk:(bytes:Bytes, position:Int, length:Int) -> Bool):Void
	{
		answered = false;
		socket.setTimeout(timeout);
		var name:String = url.host.indexOf(":") >= 0 ? '[${url.host}]' : url.host;
		var text:StringBuf = new StringBuf();
		text.add('$method ${url.resource} HTTP/1.1\r\nHost: $name${url.defaultPort ? "" : ":" + url.port}\r\n');
		var sent:Map<String, Bool> = new Map();
		for (key in headers.keys())
		{
			var value:String = headers.get(key);
			if (value == null || key.indexOf("\n") >= 0 || value.indexOf("\n") >= 0 || value.indexOf("\r") >= 0) continue;
			sent.set(key.toLowerCase(), true);
			text.add('$key: $value\r\n');
		}
		if (!sent.exists("accept")) text.add("Accept: */*\r\n");
		if (!sent.exists("user-agent")) text.add("User-Agent: haxe-network\r\n");
		if (!sent.exists("connection")) text.add("Connection: keep-alive\r\n");
		if (body != null) text.add('Content-Length: ${body.length}\r\n');
		else if (method != "GET" && method != "HEAD") text.add("Content-Length: 0\r\n");
		text.add("\r\n");
		var head:Bytes = Bytes.ofString(text.toString());
		if (body != null && body.length > 0 && body.length < 65536)
		{
			var whole:Bytes = Bytes.alloc(head.length + body.length);
			whole.blit(0, head, 0, head.length);
			whole.blit(head.length, body, 0, body.length);
			socket.output.writeFullBytes(whole, 0, whole.length);
		}
		else
		{
			socket.output.writeFullBytes(head, 0, head.length);
			if (body != null && body.length > 0) socket.output.writeFullBytes(body, 0, body.length);
		}
		socket.output.flush();

		var answer:HttpHead = readHead();
		while (answer.status >= 100 && answer.status < 200)
			answer = readHead();

		var chunked:Bool = answer.headers.exists("transfer-encoding") && answer.headers.get("transfer-encoding").toLowerCase().indexOf("chunked") >= 0;
		var empty:Bool = method == "HEAD" || answer.status == 204 || answer.status == 304;
		if (chunked) answer.length = -1;
		var alive:Bool = !(answer.headers.exists("connection") && answer.headers.get("connection").toLowerCase().indexOf("close") >= 0);
		var complete:Bool = onHead(answer);
		if (complete && !empty)
		{
			if (chunked) complete = readChunks(onChunk);
			else if (answer.length >= 0) complete = readBody(answer.length, onChunk);
			else
			{
				alive = false;
				complete = readToEnd(onChunk);
			}
		}
		if (alive && (complete || empty) && available == position) keep();
		else close();
	}

	function readHead():HttpHead
	{
		var line:String = readLine();
		answered = true;
		var pattern:EReg = ~/^HTTP\/\d\.(\d) (\d{3})/;
		if (!pattern.match(line)) throw "The answer is not HTTP";
		var result:HttpHead = {status: Std.parseInt(pattern.matched(2)), headers: new Map(), length: -1};
		var count:Int = 0;
		while (true)
		{
			var header:String = readLine();
			if (header.length == 0) break;
			if (++count > 200) throw "Too many headers";
			var split:Int = header.indexOf(":");
			if (split <= 0) continue;
			var name:String = StringTools.trim(header.substr(0, split)).toLowerCase();
			var value:String = StringTools.trim(header.substr(split + 1));
			result.headers.set(name, result.headers.exists(name) ? result.headers.get(name) + ", " + value : value);
		}
		if (pattern.matched(1) == "0" && !result.headers.exists("connection")) result.headers.set("connection", "close");
		var length:Null<String> = result.headers.get("content-length");
		if (length != null)
		{
			var size:Float = Std.parseFloat(length);
			if (!Math.isNaN(size) && size >= 0) result.length = size;
		}
		return result;
	}

	function fill():Void
	{
		var current:Socket = socket;
		if (current == null) throw new Eof();
		var count:Int = current.input.readBytes(buffer, 0, buffer.length);
		if (count <= 0) throw new Eof();
		position = 0;
		available = count;
	}

	function readLine():String
	{
		var line:haxe.io.BytesBuffer = new haxe.io.BytesBuffer();
		while (true)
		{
			if (position >= available) fill();
			var value:Int = buffer.get(position++);
			if (value == 10) break;
			if (line.length > 32768) throw "Header line too long";
			line.addByte(value);
		}
		var text:String = line.getBytes().toString();
		return StringTools.endsWith(text, "\r") ? text.substr(0, text.length - 1) : text;
	}

	function readBody(length:Float, onChunk:(bytes:Bytes, position:Int, length:Int) -> Bool):Bool
	{
		while (length > 0)
		{
			if (position >= available) fill();
			var count:Int = available - position;
			if (count > length) count = Std.int(length);
			var start:Int = position;
			position += count;
			length -= count;
			if (!onChunk(buffer, start, count)) return false;
		}
		return true;
	}

	function readChunks(onChunk:(bytes:Bytes, position:Int, length:Int) -> Bool):Bool
	{
		while (true)
		{
			var line:String = readLine();
			var end:Int = line.indexOf(";");
			var size:Null<Int> = Std.parseInt("0x" + StringTools.trim(end >= 0 ? line.substr(0, end) : line));
			if (size == null || size < 0) throw "The answer is broken";
			if (size == 0)
			{
				while (readLine().length > 0) {}
				return true;
			}
			if (!readBody(size, onChunk)) return false;
			readLine();
		}
	}

	function readToEnd(onChunk:(bytes:Bytes, position:Int, length:Int) -> Bool):Bool
	{
		while (true)
		{
			if (position >= available)
			{
				try
				{
					fill();
				}
				catch (e:Eof)
				{
					return true;
				}
			}
			var start:Int = position;
			position = available;
			if (!onChunk(buffer, start, available - start)) return false;
		}
	}
}
#end
