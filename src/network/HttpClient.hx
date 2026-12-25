package network;

import haxe.Json;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import network.HttpCache.CachedAnswer;
import network.HttpTask.HttpOptions;
import network.HttpTask.HttpTaskState;

/**
	HTTP requests with a queue, priorities, new tries, a cache and connections that are used again.
	Call `update()` every frame; callbacks run inside it, on the main thread.
**/
class HttpClient
{
	/**
		A client that `Http.update()` keeps running.
	**/
	public static var shared(get, never):HttpClient;

	static var sharedClient:Null<HttpClient> = null;

	/** Added before addresses that don't have a server. **/
	public var base:String;
	/** Sent with every request. **/
	public var headers:Map<String, String> = new Map();
	public var cache:Null<HttpCache> = null;
	public var timeout:Float = 15;
	public var retries:Int = 2;
	public var maxParallel:Int = 6;
	public var maxPerHost:Int = 4;
	public var maxSize:Float = 134217728;

	public var running(default, null):Int = 0;
	public var waiting(get, never):Int;
	public var idle(get, never):Bool;
	/** Requests answered, answered from the cache and failed, and bytes received. **/
	public var stats(default, null):{done:Int, cached:Int, failed:Int, bytes:Float} = {done: 0, cached: 0, failed: 0, bytes: 0};

	var queue:Array<HttpTask> = [];
	var active:Array<HttpTask> = [];
	var answers:Array<{task:HttpTask, attempt:Int, error:Null<String>, status:Int, headers:Map<String, String>, bytes:Null<Bytes>}> = [];
	var perHost:Map<String, Int> = new Map();
	#if (!js && target.threaded)
	var lock:sys.thread.Mutex = new sys.thread.Mutex();
	#end

	public function new(base:String = "", ?cache:HttpCache)
	{
		this.base = base;
		this.cache = cache;
	}

	static function get_shared():HttpClient
	{
		if (sharedClient == null) sharedClient = new HttpClient();
		return sharedClient;
	}

	inline function get_waiting():Int
	{
		return queue.length;
	}

	inline function get_idle():Bool
	{
		return queue.length == 0 && active.length == 0 && answers.length == 0;
	}

	public function get(url:String, ?options:HttpOptions, ?onDone:HttpTask->Void):HttpTask
	{
		return send("GET", url, null, options, onDone);
	}

	/**
		`body` can be a text, `Bytes`, or any value to send as JSON.
	**/
	public function post(url:String, ?body:Dynamic, ?options:HttpOptions, ?onDone:HttpTask->Void):HttpTask
	{
		return send("POST", url, body, options, onDone);
	}

	/**
		Get JSON. `onError` also runs when the answer isn't JSON.
	**/
	public function getJson(url:String, onResult:Dynamic->Void, ?onError:HttpTask->Void, ?options:HttpOptions):HttpTask
	{
		return get(url, options, function(task:HttpTask)
		{
			if (task.ok && task.json == null && task.text != "null") task.error = "The answer is not JSON";
			if (task.ok && task.error == null) onResult(task.json);
			else if (onError != null) onError(task);
		});
	}

	public function send(method:String, url:String, ?body:Dynamic, ?options:HttpOptions, ?onDone:HttpTask->Void):HttpTask
	{
		if (options == null) options = {};
		var address:String = Url.withQuery(Url.join(base, url), options.query);
		var all:Map<String, String> = new Map();
		for (key in headers.keys())
			all.set(key, headers.get(key));
		var data:Null<Bytes> = null;
		if (body != null)
		{
			if (Std.isOfType(body, Bytes)) data = body;
			else if (Std.isOfType(body, String)) data = Bytes.ofString(body);
			else
			{
				data = Bytes.ofString(Json.stringify(body));
				all.set("Content-Type", "application/json");
			}
		}
		if (options.headers != null)
			for (key in options.headers.keys())
				all.set(key, options.headers.get(key));
		var task:HttpTask = new HttpTask(method.toUpperCase(), address, data, {
			headers: all,
			timeout: options.timeout != null ? options.timeout : timeout,
			retries: options.retries != null ? options.retries : retries,
			priority: options.priority != null ? options.priority : 0,
			cache: options.cache != false,
			maxAge: options.maxAge,
			maxSize: options.maxSize != null ? options.maxSize : maxSize,
			onProgress: options.onProgress
		}, onDone);
		task.started = haxe.Timer.stamp();

		var entry:Null<CachedAnswer> = cacheFor(task);
		if (entry != null && (cache.isFresh(entry) || task.options.maxAge != null && Date.now().getTime() / 1000 - entry.stored < task.options.maxAge))
		{
			active.push(task);
			task.state = RUNNING;
			task.cached = true;
			running++;
			hold(task, 1);
			answer(task, 0, null, 200, cachedHeaders(entry), entry.bytes);
			return task;
		}
		enqueue(task);
		return task;
	}

	function cacheFor(task:HttpTask):Null<CachedAnswer>
	{
		return cache != null && task.options.cache && task.method == "GET" ? cache.get(task.url) : null;
	}

	static function cachedHeaders(entry:CachedAnswer):Map<String, String>
	{
		var result:Map<String, String> = new Map();
		if (entry.type != null) result.set("content-type", entry.type);
		if (entry.etag != null) result.set("etag", entry.etag);
		if (entry.modified != null) result.set("last-modified", entry.modified);
		return result;
	}

	function enqueue(task:HttpTask):Void
	{
		var index:Int = queue.length;
		while (index > 0 && queue[index - 1].options.priority < task.options.priority)
			index--;
		queue.insert(index, task);
	}

	/**
		Cancel the requests that `filter` accepts, or all of them.
	**/
	public function cancel(?filter:HttpTask->Bool):Int
	{
		var count:Int = 0;
		for (task in queue.concat(active))
		{
			if (task.finished || filter != null && !filter(task)) continue;
			task.cancel();
			count++;
		}
		return count;
	}

	public function update():Void
	{
		take();
		var now:Float = haxe.Timer.stamp();
		queue = [for (task in queue) if (task.state == HttpTaskState.WAITING) task];
		var index:Int = 0;
		while (index < queue.length && running < maxParallel)
		{
			var task:HttpTask = queue[index];
			var host:String = hostOf(task.url);
			if (task.notBefore > now || perHost.exists(host) && perHost.get(host) >= maxPerHost)
			{
				index++;
				continue;
			}
			queue.splice(index, 1);
			start(task);
		}
		for (task in active.copy())
		{
			if (task.received != task.heardBytes)
			{
				task.heardBytes = task.received;
				task.heardAt = now;
			}
			else if (now - task.heardAt > task.options.timeout + 1 && !task.cached)
			{
				abandon(task);
				continue;
			}
			if (task.state != HttpTaskState.RUNNING || task.options.onProgress == null) continue;
			var progress:Float = task.progress;
			if (task.received > 0 && progress != task.lastProgress)
			{
				task.lastProgress = progress;
				task.options.onProgress(progress);
			}
		}
	}

	/**
		Some systems ignore the time limit of a socket or take minutes to find a server, so a request
		that stays silent is given up here and its thread ends on its own.
	**/
	function abandon(task:HttpTask):Void
	{
		active.remove(task);
		running--;
		hold(task, -1);
		if (task.state == HttpTaskState.CANCELLED) return;
		task.run++;
		settle(task, "Timed out", 0, new Map(), null);
	}

	static function hostOf(url:String):String
	{
		var start:Int = url.indexOf("://");
		var end:Int = url.indexOf("/", start + 3);
		return end >= 0 ? url.substr(0, end) : url;
	}

	function hold(task:HttpTask, by:Int):Void
	{
		var host:String = hostOf(task.url);
		var count:Int = (perHost.exists(host) ? perHost.get(host) : 0) + by;
		if (count > 0) perHost.set(host, count);
		else perHost.remove(host);
	}

	function start(task:HttpTask):Void
	{
		task.state = RUNNING;
		task.tries++;
		task.run++;
		task.received = 0;
		task.total = -1;
		task.heardAt = haxe.Timer.stamp();
		task.heardBytes = -1;
		active.push(task);
		running++;
		hold(task, 1);

		var sent:Map<String, String> = new Map();
		for (key in task.options.headers.keys())
			sent.set(key, task.options.headers.get(key));
		var entry:Null<CachedAnswer> = cacheFor(task);
		if (entry != null)
		{
			if (entry.etag != null) sent.set("If-None-Match", entry.etag);
			if (entry.modified != null) sent.set("If-Modified-Since", entry.modified);
		}

		#if js
		fetch(task, task.run, sent);
		#elseif target.threaded
		var attempt:Int = task.run;
		sys.thread.Thread.create(function() work(task, attempt, sent));
		#else
		answer(task, task.run, "Requests need threads or JavaScript on this target", 0, new Map(), null);
		#end
	}

	function answer(task:HttpTask, attempt:Int, error:Null<String>, status:Int, headers:Map<String, String>, bytes:Null<Bytes>):Void
	{
		#if (!js && target.threaded)
		lock.acquire();
		#end
		answers.push({task: task, attempt: attempt, error: error, status: status, headers: headers, bytes: bytes});
		#if (!js && target.threaded)
		lock.release();
		#end
	}

	function take():Void
	{
		#if (!js && target.threaded)
		lock.acquire();
		#end
		var pending = answers;
		answers = [];
		#if (!js && target.threaded)
		lock.release();
		#end
		for (entry in pending)
		{
			if (entry.attempt != entry.task.run || !active.remove(entry.task)) continue;
			running--;
			hold(entry.task, -1);
			if (entry.task.state == HttpTaskState.CANCELLED) continue;
			settle(entry.task, entry.error, entry.status, entry.headers, entry.bytes);
		}
	}

	function settle(task:HttpTask, error:Null<String>, status:Int, headers:Map<String, String>, bytes:Null<Bytes>):Void
	{
		task.status = status;
		task.headers = headers;
		if (error == null && status == 304)
		{
			var entry:Null<CachedAnswer> = cacheFor(task);
			if (entry != null)
			{
				cache.renew(task.url, headers, task.options.maxAge);
				task.status = 200;
				task.cached = true;
				finish(task, DONE, null, entry.bytes);
				return;
			}
		}
		var good:Bool = error == null && status >= 200 && status < 300;
		if (good)
		{
			if (!task.cached)
			{
				stats.bytes += bytes != null ? bytes.length : 0;
				if (cache != null && task.options.cache && task.method == "GET" && bytes != null && status == 200)
					cache.put(task.url, bytes, headers, task.options.maxAge);
			}
			finish(task, DONE, null, bytes);
			return;
		}

		var temporary:Bool = error != null || status == 408 || status == 429 || status >= 500 && status != 501;
		if (temporary && task.tries <= task.options.retries && (task.method == "GET" || task.method == "HEAD"))
		{
			var delay:Float = task.backoff.next();
			var asked:Float = headers.exists("retry-after") ? Std.parseFloat(headers.get("retry-after")) : Math.NaN;
			if (!Math.isNaN(asked) && asked > delay) delay = Math.min(asked, 60);
			task.notBefore = haxe.Timer.stamp() + delay;
			task.state = WAITING;
			enqueue(task);
			return;
		}

		var old:Null<CachedAnswer> = temporary ? cacheFor(task) : null;
		if (old != null)
		{
			task.cached = true;
			task.stale = true;
			finish(task, DONE, null, old.bytes);
			return;
		}
		finish(task, FAILED, error != null ? error : 'The server answered $status', bytes);
	}

	function finish(task:HttpTask, state:HttpTaskState, error:Null<String>, bytes:Null<Bytes>):Void
	{
		task.state = state;
		task.error = error;
		task.bytes = bytes;
		task.seconds = haxe.Timer.stamp() - task.started;
		if (state == FAILED) stats.failed++;
		else if (task.cached) stats.cached++;
		else stats.done++;
		var callback:HttpTask->Void = task.onDone;
		task.onDone = null;
		if (callback != null) callback(task);
	}

	#if (!js && target.threaded)
	function work(task:HttpTask, attempt:Int, headers:Map<String, String>):Void
	{
		var status:Int = 0;
		var received:Map<String, String> = new Map();
		try
		{
			var url:Url = Url.parse(task.url);
			var method:String = task.method;
			var body:Null<Bytes> = task.body;
			#if (cpp || neko || hl || eval)
			var packed:Bool = !headers.exists("Accept-Encoding") && !headers.exists("Range");
			if (packed) headers.set("Accept-Encoding", "gzip");
			#end
			var content:BytesBuffer = new BytesBuffer();
			for (step in 0...8)
			{
				var redirect:Null<String> = null;
				content = new BytesBuffer();
				HttpConnection.exchange(url, method, headers, body, task.options.timeout, function(head)
				{
					status = head.status;
					received = head.headers;
					if (task.run != attempt) return false;
					task.total = head.length;
					task.received = 0;
					if (status >= 301 && status <= 308 && status != 304 && received.exists("location")) redirect = received.get("location");
					if (head.length > task.options.maxSize) throw "The answer is too big";
					return task.run == attempt && task.state != HttpTaskState.CANCELLED;
				}, function(bytes, position, length)
				{
					content.addBytes(bytes, position, length);
					if (task.run == attempt) task.received += length;
					if (content.length > task.options.maxSize) throw "The answer is too big";
					return task.run == attempt && task.state != HttpTaskState.CANCELLED;
				});
				if (redirect == null) break;
				if (step == 7) throw "Too many redirects";
				var next:Url = url.follow(redirect);
				if (url.secure && !next.secure) throw "The server sent a secure request to an insecure address";
				if (next.origin != url.origin)
					for (name in ["Authorization", "Cookie"])
						headers.remove(name);
				if (status == 303 || (status == 301 || status == 302) && method == "POST")
				{
					method = "GET";
					body = null;
					headers.remove("Content-Type");
				}
				url = next;
			}
			var bytes:Bytes = content.getBytes();
			#if (cpp || neko || hl || eval)
			if (received.exists("content-encoding") && received.get("content-encoding").toLowerCase().indexOf("gzip") >= 0 && bytes.length > 0)
				bytes = unpack(bytes, task.options.maxSize);
			#end
			answer(task, attempt, null, status, received, bytes);
		}
		catch (e:Dynamic)
		{
			answer(task, attempt, Std.string(e), 0, received, null);
		}
	}

	#if (cpp || neko || hl || eval)
	static function unpack(source:Bytes, limit:Float):Bytes
	{
		var stream:haxe.zip.Uncompress = new haxe.zip.Uncompress(31);
		var part:Bytes = Bytes.alloc(32768);
		var output:BytesBuffer = new BytesBuffer();
		var position:Int = 0;
		stream.setFlushMode(haxe.zip.FlushMode.SYNC);
		try
		{
			while (true)
			{
				var result = stream.execute(source, position, part, 0);
				output.addBytes(part, 0, result.write);
				position += result.read;
				if (output.length > limit) throw "The answer is too big";
				if (result.done) break;
				if (result.read == 0 && result.write == 0) throw "The compressed answer is broken";
			}
		}
		catch (e:Dynamic)
		{
			stream.close();
			throw e;
		}
		stream.close();
		return output.getBytes();
	}
	#end
	#end

	#if js
	function fetch(task:HttpTask, attempt:Int, headers:Map<String, String>):Void
	{
		var init:Dynamic = {method: task.method, headers: {}};
		for (key in headers.keys())
			Reflect.setField(init.headers, key, headers.get(key));
		if (task.body != null) init.body = task.body.getData();
		var controller:Dynamic = js.Syntax.code("typeof AbortController != 'undefined' ? new AbortController() : null");
		var timer:Dynamic = null;
		if (controller != null)
		{
			task.controller = controller;
			init.signal = controller.signal;
			timer = js.Syntax.code("setTimeout({0}, {1})", function() controller.abort(), Std.int(task.options.timeout * 1000));
		}
		var status:Int = 0;
		var received:Map<String, String> = new Map();
		var promise:js.lib.Promise<Dynamic> = js.Syntax.code("fetch({0}, {1})", task.url, init);
		promise.then(function(response:Dynamic)
		{
			status = response.status;
			response.headers.forEach(function(value:String, name:String) received.set(name.toLowerCase(), value));
			var length:Float = received.exists("content-length") ? Std.parseFloat(received.get("content-length")) : -1;
			task.total = Math.isNaN(length) ? -1 : length;
			if (task.total > task.options.maxSize) throw "The answer is too big";
			var data:js.lib.Promise<js.lib.ArrayBuffer> = response.arrayBuffer();
			return data;
		}).then(function(data:Dynamic)
		{
			js.Syntax.code("clearTimeout({0})", timer);
			task.received = data.byteLength;
			answer(task, attempt, null, status, received, Bytes.ofData(data));
		}).catchError(function(error:Dynamic)
		{
			js.Syntax.code("clearTimeout({0})", timer);
			var name:String = error != null && error.name != null ? error.name : "";
			answer(task, attempt, name == "AbortError" ? "Timed out" : (error != null && error.message != null ? error.message : Std.string(error)), 0, received, null);
		});
	}
	#end
}
