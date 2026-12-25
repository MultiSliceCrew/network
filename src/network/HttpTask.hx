package network;

import haxe.Json;
import haxe.io.Bytes;

enum HttpTaskState
{
	WAITING;
	RUNNING;
	DONE;
	FAILED;
	CANCELLED;
}

typedef HttpOptions =
{
	/** Extra headers for this request. **/
	var ?headers:Map<String, String>;
	/** Values added to the address, like `{page: 2}`. **/
	var ?query:Dynamic;
	/** Seconds without receiving anything before giving up. **/
	var ?timeout:Float;
	/** New tries after a connection problem or a busy server. Only for GET and HEAD. **/
	var ?retries:Int;
	/** Higher runs first. **/
	var ?priority:Int;
	/** `false` skips the cache of the client. **/
	var ?cache:Bool;
	/** Seconds the answer is used without asking the server again, whatever the server says. **/
	var ?maxAge:Float;
	/** Stop when the answer is bigger than this. **/
	var ?maxSize:Float;
	/** From 0 to 1, or -1 while the size is unknown. **/
	var ?onProgress:Float->Void;
}

/**
	One request of a `HttpClient`.
**/
@:allow(network.HttpClient)
class HttpTask
{
	public var method(default, null):String;
	public var url(default, null):String;
	public var options(default, null):HttpOptions;
	public var state(default, null):HttpTaskState = WAITING;

	/** The HTTP status, or 0 when the server didn't answer. **/
	public var status(default, null):Int = 0;
	/** The headers of the answer, with lower case names. **/
	public var headers(default, null):Map<String, String> = new Map();
	public var bytes(default, null):Null<Bytes> = null;
	public var error(default, null):Null<String> = null;
	public var tries(default, null):Int = 0;
	public var received(default, null):Float = 0;
	public var total(default, null):Float = -1;
	/** The answer came from the cache. **/
	public var cached(default, null):Bool = false;
	/** The server could not be reached and this is an old answer from the cache. **/
	public var stale(default, null):Bool = false;
	/** Seconds from the request to the answer. **/
	public var seconds(default, null):Float = 0;

	public var ok(get, never):Bool;
	public var finished(get, never):Bool;
	public var progress(get, never):Float;
	public var text(get, never):String;
	public var json(get, never):Dynamic;

	var body:Null<Bytes>;
	var onDone:HttpTask->Void;
	var notBefore:Float = 0;
	var started:Float = 0;
	var lastProgress:Float = -2;
	var run:Int = 0;
	var heardAt:Float = 0;
	var heardBytes:Float = -1;
	var backoff:Backoff = new Backoff(0.4, 20);
	var parsed:Dynamic = null;
	#if js
	var controller:Dynamic = null;
	#end

	function new(method:String, url:String, body:Null<Bytes>, options:HttpOptions, onDone:HttpTask->Void)
	{
		this.method = method;
		this.url = url;
		this.body = body;
		this.options = options;
		this.onDone = onDone;
	}

	inline function get_ok():Bool
	{
		return state == DONE;
	}

	inline function get_finished():Bool
	{
		return state != WAITING && state != RUNNING;
	}

	function get_progress():Float
	{
		if (state == DONE) return 1;
		return total > 0 ? Math.min(1, received / total) : -1;
	}

	function get_text():String
	{
		return bytes != null ? bytes.toString() : "";
	}

	/**
		The answer as JSON, or null when it isn't JSON.
	**/
	function get_json():Dynamic
	{
		if (parsed == null && bytes != null && bytes.length > 0)
		{
			try
			{
				parsed = Json.parse(text);
			}
			catch (e:Dynamic) {}
		}
		return parsed;
	}

	/**
		Stop the request. Its callback is not called.
	**/
	public function cancel():Void
	{
		if (finished) return;
		state = CANCELLED;
		onDone = null;
		#if js
		if (controller != null) controller.abort();
		#end
	}
}
