package network;

private typedef PendingCall =
{
	var callback:Dynamic->String->Void;
	var sent:Float;
	var target:Int;
}

class Rpc
{
	public var timeout:Float = 10;
	public var channel(default, null):String;

	var messenger:Messenger;
	var handlers:Map<String, (from:Int, args:Array<Dynamic>, reply:Dynamic->Void) -> Void> = new Map();
	var pending:Map<Int, PendingCall> = new Map();
	var nextId:Int = 1;
	var callListener:Int->Dynamic->Void;
	var replyListener:Int->Dynamic->Void;

	public function new(messenger:Messenger, channel:String = "rpc")
	{
		this.messenger = messenger;
		this.channel = channel;
		callListener = receiveCall;
		replyListener = receiveReply;
		messenger.on(channel + ":call", callListener);
		messenger.on(channel + ":reply", replyListener);
	}

	public function register(method:String, handler:(from:Int, args:Array<Dynamic>) -> Dynamic):Void
	{
		handlers.set(method, (from, args, reply) -> reply(handler(from, args)));
	}

	public function registerAsync(method:String, handler:(from:Int, args:Array<Dynamic>, reply:Dynamic->Void) -> Void):Void
	{
		handlers.set(method, handler);
	}

	public function unregister(method:String):Void
	{
		handlers.remove(method);
	}

	public function call(target:Int, method:String, ?args:Array<Dynamic>, ?callback:Dynamic->String->Void):Bool
	{
		var id:Int = callback == null ? 0 : nextId++;
		var packet:Dynamic = {m: method, a: args == null ? [] : args};
		if (id > 0) packet.i = id;
		if (callback != null) pending.set(id, {callback: callback, sent: haxe.Timer.stamp(), target: target});
		if (!messenger.send(channel + ":call", packet, [target]))
		{
			if (callback != null && pending.remove(id)) callback(null, "Not connected");
			return false;
		}
		return true;
	}

	public function broadcast(method:String, ?args:Array<Dynamic>, echo:Bool = false):Bool
	{
		return messenger.send(channel + ":call", {m: method, a: args == null ? [] : args}, null, echo);
	}

	public function update():Void
	{
		var now:Float = haxe.Timer.stamp();
		for (id in [for (key in pending.keys()) key])
		{
			var call:PendingCall = pending.get(id);
			var expired:Bool = timeout > 0 && now - call.sent >= timeout;
			var gone:Bool = !messenger.hasPeer(call.target);
			if (!expired && !gone) continue;
			pending.remove(id);
			call.callback(null, expired ? "Timed out" : "Player left");
		}
	}

	public function pendingCount():Int
	{
		return Lambda.count(pending);
	}

	public function destroy():Void
	{
		messenger.off(channel + ":call", callListener);
		messenger.off(channel + ":reply", replyListener);
		for (call in pending)
			call.callback(null, "Closed");
		pending.clear();
		handlers.clear();
	}

	function receiveCall(from:Int, data:Dynamic):Void
	{
		if (data == null) return;
		var method:String = Std.string(data.m);
		var id:Int = data.i == null ? 0 : Std.int(data.i);
		var handler = handlers.get(method);

		if (handler == null)
		{
			if (id > 0) messenger.send(channel + ":reply", {i: id, e: 'Unknown method "$method"'}, [from]);
			return;
		}

		var args:Array<Dynamic> = Std.isOfType(data.a, Array) ? data.a : [];
		var replied:Bool = false;
		try
		{
			handler(from, args, (result:Dynamic) ->
			{
				if (replied || id <= 0) return;
				replied = true;
				messenger.send(channel + ":reply", {i: id, r: result}, [from]);
			});
		}
		catch (e:Dynamic)
		{
			if (!replied && id > 0)
			{
				replied = true;
				messenger.send(channel + ":reply", {i: id, e: Std.string(e)}, [from]);
			}
		}
	}

	function receiveReply(from:Int, data:Dynamic):Void
	{
		if (data == null || data.i == null) return;
		var id:Int = Std.int(data.i);
		var call:Null<PendingCall> = pending.get(id);
		if (call == null || call.target != from) return;
		pending.remove(id);
		call.callback(data.r, data.e == null ? "" : Std.string(data.e));
	}
}
