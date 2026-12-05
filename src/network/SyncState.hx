package network;

private typedef Snapshot =
{
	var time:Float;
	var values:Map<String, Dynamic>;
}

private class PeerState
{
	public var values:Map<String, Dynamic> = new Map();
	public var snapshots:Array<Snapshot> = [];
	public var sequence:Int = -1;
	public var updated:Float = 0;

	public function new() {}
}

class SyncState
{
	public var channel(default, null):String;
	public var rate:Float;
	public var keyframeInterval:Float = 2;
	public var interpolationDelay:Float = 0.1;
	public var maxSnapshots:Int = 32;
	public var precision:Float = 0.0001;
	public var enabled:Bool = true;

	public var onChange:Int->Map<String, Dynamic>->Void;
	public var onRemove:Int->Void;

	var messenger:Messenger;
	var local:Map<String, Dynamic> = new Map();
	var sent:Map<String, Dynamic> = new Map();
	var peers:Map<Int, PeerState> = new Map();
	var sendTimer:Float = 0;
	var keyframeTimer:Float = 0;
	var sequence:Int = 0;
	var forceKeyframe:Bool = true;
	var listener:Int->Dynamic->Void;
	var requestListener:Int->Dynamic->Void;

	public function new(messenger:Messenger, channel:String = "state", rate:Float = 10)
	{
		this.messenger = messenger;
		this.channel = channel;
		this.rate = rate;
		listener = receive;
		requestListener = (from:Int, _:Dynamic) -> forceKeyframe = true;
		messenger.on(eventName(), listener);
		messenger.on(eventName() + ":want", requestListener);
		messenger.send(eventName() + ":want");
	}

	public function set(key:String, value:Dynamic):Void
	{
		local.set(key, value);
	}

	public function setMany(values:Dynamic):Void
	{
		if (values == null) return;
		for (field in Reflect.fields(values))
			local.set(field, Reflect.field(values, field));
	}

	public function get(key:String, ?fallback:Dynamic):Dynamic
	{
		return local.exists(key) ? local.get(key) : fallback;
	}

	public function clear(key:String):Void
	{
		local.remove(key);
		forceKeyframe = true;
	}

	public function peerIds():Array<Int>
	{
		return [for (id in peers.keys()) id];
	}

	public function has(peer:Int):Bool
	{
		return peers.exists(peer);
	}

	public function remote(peer:Int, key:String, ?fallback:Dynamic):Dynamic
	{
		var state:Null<PeerState> = peers.get(peer);
		return state != null && state.values.exists(key) ? state.values.get(key) : fallback;
	}

	public function snapshot(peer:Int):Dynamic
	{
		var result:Dynamic = {};
		var state:Null<PeerState> = peers.get(peer);
		if (state != null)
			for (key => value in state.values)
				Reflect.setField(result, key, value);
		return result;
	}

	public function lastUpdate(peer:Int):Float
	{
		var state:Null<PeerState> = peers.get(peer);
		return state == null ? 0 : state.updated;
	}

	public function sample(peer:Int, key:String, fallback:Float = 0):Float
	{
		var state:Null<PeerState> = peers.get(peer);
		if (state == null || state.snapshots.length == 0) return toFloat(remote(peer, key), fallback);

		var target:Float = messenger.serverTime() - interpolationDelay * 1000;
		var snapshots:Array<Snapshot> = state.snapshots;
		var before:Null<Snapshot> = null;
		var after:Null<Snapshot> = null;

		for (snap in snapshots)
		{
			if (!snap.values.exists(key)) continue;
			if (snap.time <= target) before = snap;
			else
			{
				after = snap;
				break;
			}
		}

		if (before == null && after == null) return toFloat(remote(peer, key), fallback);
		if (before == null) return toFloat(after.values.get(key), fallback);
		if (after == null) return toFloat(before.values.get(key), fallback);

		var span:Float = after.time - before.time;
		var ratio:Float = span <= 0 ? 1 : (target - before.time) / span;
		var from:Float = toFloat(before.values.get(key), fallback);
		var to:Float = toFloat(after.values.get(key), fallback);
		return from + (to - from) * Math.max(0, Math.min(1, ratio));
	}

	public function update(elapsed:Float):Void
	{
		prune();
		if (!enabled || rate <= 0) return;

		sendTimer += elapsed;
		keyframeTimer += elapsed;
		if (sendTimer < 1 / rate) return;
		sendTimer = 0;

		var keyframe:Bool = forceKeyframe || (keyframeInterval > 0 && keyframeTimer >= keyframeInterval);
		var changes:Dynamic = {};
		var removed:Array<String> = [];
		var count:Int = 0;

		for (key => value in local)
		{
			if (!keyframe && sent.exists(key) && same(sent.get(key), value)) continue;
			Reflect.setField(changes, key, value);
			count++;
		}

		for (key in sent.keys())
			if (!local.exists(key))
				removed.push(key);

		if (count == 0 && removed.length == 0 && !keyframe) return;

		var packet:Dynamic = {s: sequence++, d: changes, at: messenger.serverTime()};
		if (keyframe) packet.k = true;
		if (removed.length > 0) packet.r = removed;

		if (messenger.send(eventName(), packet))
		{
			sent = local.copy();
			if (keyframe)
			{
				keyframeTimer = 0;
				forceKeyframe = false;
			}
		}
	}

	public function flush():Void
	{
		sendTimer = rate > 0 ? 1 / rate : 0;
		update(0);
	}

	public function remove(peer:Int):Void
	{
		if (!peers.remove(peer)) return;
		if (onRemove != null) onRemove(peer);
	}

	public function destroy():Void
	{
		messenger.off(eventName(), listener);
		messenger.off(eventName() + ":want", requestListener);
		peers.clear();
		local.clear();
		sent.clear();
	}

	function receive(from:Int, data:Dynamic):Void
	{
		if (data == null || from == messenger.id) return;

		var state:Null<PeerState> = peers.get(from);
		if (state == null) peers.set(from, state = new PeerState());

		var seq:Int = data.s == null ? state.sequence + 1 : Std.int(data.s);
		var keyframe:Bool = data.k == true;
		if (!keyframe && seq <= state.sequence && state.sequence - seq < 1000) return;
		state.sequence = seq;

		if (keyframe) state.values.clear();

		var changed:Map<String, Dynamic> = new Map();
		var delta:Dynamic = data.d;
		if (delta != null)
			for (key in Reflect.fields(delta))
			{
				var value:Dynamic = Reflect.field(delta, key);
				state.values.set(key, value);
				changed.set(key, value);
			}

		var removed:Array<Dynamic> = data.r;
		if (removed != null)
			for (key in removed)
				state.values.remove(Std.string(key));

		var time:Float = data.at == null ? messenger.serverTime() : (data.at : Float);
		state.updated = time;
		state.snapshots.push({time: time, values: state.values.copy()});
		while (state.snapshots.length > maxSnapshots)
			state.snapshots.shift();

		if (onChange != null) onChange(from, changed);
	}

	function prune():Void
	{
		for (id in peerIds())
			if (!messenger.hasPeer(id))
				remove(id);
	}

	function same(a:Dynamic, b:Dynamic):Bool
	{
		if (a == b) return true;
		if (Std.isOfType(a, Float) && Std.isOfType(b, Float)) return Math.abs((a : Float) - (b : Float)) <= precision;
		if (a == null || b == null) return false;
		if (Reflect.isObject(a) && Reflect.isObject(b) && !Std.isOfType(a, String))
			return haxe.Json.stringify(a) == haxe.Json.stringify(b);
		return false;
	}

	inline function eventName():String
	{
		return "sync:" + channel;
	}

	static function toFloat(value:Dynamic, fallback:Float):Float
	{
		if (value == null) return fallback;
		if (Std.isOfType(value, Float) || Std.isOfType(value, Int)) return value;
		var parsed:Float = Std.parseFloat(Std.string(value));
		return Math.isNaN(parsed) ? fallback : parsed;
	}
}
