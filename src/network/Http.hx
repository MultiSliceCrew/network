package network;

import haxe.Json;

class Http
{
	/**
		Seconds to wait for a server before giving up. Sleeping cloud hosts can take a while to wake.
	**/
	public static var timeout:Float = 10;

	/**
		The biggest answer accepted, in bytes.
	**/
	public static var maxSize:Int = 33554432;

	static var completed:Array<Void->Void> = [];
	#if (!js && target.threaded)
	static var lock:sys.thread.Mutex = new sys.thread.Mutex();
	#end

	public static function getJson(url:String, onResult:Dynamic->Void, ?onError:String->Void, ?timeoutSeconds:Float):Void
	{
		request(url, "GET", null, onResult, onError, timeoutSeconds);
	}

	public static function postJson(url:String, body:Dynamic, onResult:Dynamic->Void, ?onError:String->Void):Void
	{
		request(url, "POST", body, onResult, onError);
	}

	public static function request(url:String, method:String, body:Dynamic, onResult:Dynamic->Void, ?onError:String->Void, ?timeoutSeconds:Float,
			?headers:Map<String, String>):Void
	{
		var wait:Float = timeoutSeconds != null && timeoutSeconds > 0 ? timeoutSeconds : timeout;
		#if (!js && target.threaded)
		sys.thread.Thread.create(function() perform(url, method, body, onResult, onError, wait, headers));
		#else
		perform(url, method, body, onResult, onError, wait, headers);
		#end
	}

	public static function update():Void
	{
		#if (!js && target.threaded)
		lock.acquire();
		var pending:Array<Void->Void> = completed;
		completed = [];
		lock.release();
		#else
		var pending:Array<Void->Void> = completed;
		completed = [];
		#end
		for (callback in pending)
			callback();
		if (@:privateAccess HttpClient.sharedClient != null) HttpClient.shared.update();
	}

	static function finish(callback:Void->Void):Void
	{
		#if (!js && target.threaded)
		lock.acquire();
		completed.push(callback);
		lock.release();
		#else
		completed.push(callback);
		#end
	}

	static function perform(url:String, method:String, body:Dynamic, onResult:Dynamic->Void, onError:String->Void, wait:Float,
			headers:Null<Map<String, String>>):Void
	{
		#if js
		if (js.Syntax.typeof(js.Syntax.code("fetch")) == "function")
		{
			var init:Dynamic = {method: method, headers: {Accept: "application/json"}};
			if (js.Syntax.typeof(js.Syntax.code("AbortSignal")) != "undefined" && js.Syntax.code("typeof AbortSignal.timeout") == "function")
				init.signal = js.Syntax.code("AbortSignal.timeout({0})", Std.int(wait * 1000));
			if (body != null)
			{
				init.body = Json.stringify(body);
				init.headers = {Accept: "application/json", "Content-Type": "application/json"};
			}
			if (headers != null)
				for (key in headers.keys())
					Reflect.setField(init.headers, key, headers.get(key));
			var promise:js.lib.Promise<Dynamic> = js.Syntax.code("fetch({0}, {1})", url, init);
			promise.then(function(response:Dynamic)
			{
				var text:js.lib.Promise<String> = response.text();
				return text.then(function(content:String)
				{
					if (!response.ok)
					{
						finish(function() if (onError != null) onError('Http Error #${response.status}: $content'));
						return;
					}
					var parsed:Dynamic = null;
					try
					{
						parsed = content.length > 0 ? Json.parse(content) : null;
					}
					catch (e:Dynamic)
					{
						finish(function() if (onError != null) onError("Invalid JSON: " + Std.string(e)));
						return;
					}
					finish(function() onResult(parsed));
				});
			}).catchError(function(error:Dynamic) finish(function() if (onError != null) onError(Std.string(error))));
			return;
		}
		#end

		#if (!js && target.threaded)
		try
		{
			var sent:Map<String, String> = new Map();
			sent.set("Accept", "application/json");
			var data:Null<haxe.io.Bytes> = null;
			if (body != null || method == "POST")
			{
				sent.set("Content-Type", "application/json");
				data = haxe.io.Bytes.ofString(body != null ? Json.stringify(body) : "{}");
			}
			if (headers != null)
				for (key in headers.keys())
					sent.set(key, headers.get(key));
			var address:Url = Url.parse(url);
			var verb:String = data != null && method == "GET" ? "POST" : method;
			var status:Int = 0;
			var content:haxe.io.BytesBuffer = new haxe.io.BytesBuffer();
			for (step in 0...6)
			{
				var redirect:Null<String> = null;
				content = new haxe.io.BytesBuffer();
				HttpConnection.exchange(address, verb, sent, data, wait, function(head)
				{
					status = head.status;
					if (status >= 301 && status <= 308 && status != 304 && head.headers.exists("location")) redirect = head.headers.get("location");
					return true;
				}, function(bytes, position, length)
				{
					content.addBytes(bytes, position, length);
					if (content.length > maxSize) throw "The answer is too big";
					return true;
				});
				if (redirect == null) break;
				var next:Url = address.follow(redirect);
				if (address.secure && !next.secure) throw "The server sent a secure request to an insecure address";
				if (next.origin != address.origin) sent.remove("Authorization");
				if (status == 303 || (status == 301 || status == 302) && verb == "POST")
				{
					verb = "GET";
					data = null;
				}
				address = next;
			}
			var text:String = content.getBytes().toString();
			if (status < 200 || status >= 400)
			{
				var message:String = 'Http Error #$status';
				finish(function() if (onError != null) onError(text.length > 0 ? message + ": " + text : message));
				return;
			}
			var parsed:Dynamic = null;
			try
			{
				parsed = text.length > 0 ? Json.parse(text) : null;
			}
			catch (e:Dynamic)
			{
				finish(function() if (onError != null) onError("Invalid JSON: " + Std.string(e)));
				return;
			}
			finish(function() onResult(parsed));
		}
		catch (e:Dynamic)
		{
			finish(function() if (onError != null) onError(Std.string(e)));
		}
		#else
		var http:haxe.Http = new haxe.Http(url);
		#if sys
		http.cnxTimeout = wait;
		#end
		http.setHeader("Accept", "application/json");
		if (headers != null)
			for (key in headers.keys())
				http.setHeader(key, headers.get(key));
		var failed:Bool = false;

		http.onData = function(text:String)
		{
			if (failed) return;
			var parsed:Dynamic = null;
			try
			{
				parsed = text != null && text.length > 0 ? Json.parse(text) : null;
			}
			catch (e:Dynamic)
			{
				failed = true;
				finish(function() if (onError != null) onError("Invalid JSON: " + Std.string(e)));
				return;
			}
			finish(function() onResult(parsed));
		};

		http.onError = function(message:String)
		{
			failed = true;
			var text:String = http.responseData;
			finish(function() if (onError != null) onError(text != null && text.length > 0 ? message + ": " + text : message));
		};

		if (body != null)
		{
			http.setHeader("Content-Type", "application/json");
			http.setPostData(Json.stringify(body));
		}

		#if js
		http.async = true;
		#end

		try
		{
			#if sys
			if (method == "POST" && body == null)
				http.setPostData("{}");
			#end
			http.request(method == "POST" || body != null);
		}
		catch (e:Dynamic)
		{
			if (!failed) finish(function() if (onError != null) onError(Std.string(e)));
		}
		#end
	}
}
