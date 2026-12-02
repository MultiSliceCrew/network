package network;

import network.Types;

class Discovery
{
	public static var defaultPort:Int = 7778;
	public static var defaultRequest:String = "NETWORK_DISCOVER";

	public var port:Int;
	public var request:String;
	public var tag:Null<String>;
	public var duration:Float = 1.5;
	public var targets:Array<String> = ["255.255.255.255", "127.0.0.1"];
	public var secure:Bool = false;

	public var servers(default, null):Array<DiscoveredServer> = [];
	public var running(default, null):Bool = false;

	public var onFound:DiscoveredServer->Void;
	public var onDone:Array<DiscoveredServer>->Void;

	#if (sys && target.threaded && !eval)
	var queue:sys.thread.Deque<Dynamic>;
	#end

	public function new(?port:Int, ?request:String, ?tag:String)
	{
		this.port = port != null ? port : defaultPort;
		this.request = request != null ? request : defaultRequest;
		this.tag = tag;
	}

	public static var supported(get, never):Bool;

	static function get_supported():Bool
	{
		#if (sys && target.threaded && !eval)
		return true;
		#else
		return false;
		#end
	}

	public function start():Bool
	{
		#if (sys && target.threaded && !eval)
		if (running) return true;
		running = true;
		servers = [];
		var current:sys.thread.Deque<Dynamic> = new sys.thread.Deque<Dynamic>();
		queue = current;
		var port:Int = this.port;
		var request:String = this.request;
		var duration:Float = this.duration;
		var targets:Array<String> = targets.copy();
		sys.thread.Thread.create(function() search(current, port, request, duration, targets));
		return true;
		#else
		if (onDone != null) onDone([]);
		return false;
		#end
	}

	public function stop():Void
	{
		#if (sys && target.threaded && !eval)
		queue = null;
		#end
		running = false;
	}

	public function update():Void
	{
		#if (sys && target.threaded && !eval)
		if (queue == null) return;
		var current:sys.thread.Deque<Dynamic> = queue;
		var item:Dynamic = current.pop(false);
		while (item != null)
		{
			if (item.done == true)
			{
				queue = null;
				running = false;
				if (onDone != null) onDone(servers);
				return;
			}
			accept(item.data, item.host);
			if (queue != current) return;
			item = current.pop(false);
		}
		#end
	}

	function accept(data:Dynamic, host:String):Void
	{
		if (data == null || data.port == null) return;
		if (tag != null && data.type != tag) return;
		var serverPort:Int = Std.int(data.port);
		for (server in servers)
			if (server.host == host && server.port == serverPort) return;
		var path:String = data.path != null ? data.path : "/";
		var entry:DiscoveredServer = {
			name: data.name != null ? data.name : host,
			host: host,
			port: serverPort,
			path: path,
			motd: data.motd != null ? data.motd : "",
			clients: data.clients != null ? Std.int(data.clients) : 0,
			rooms: data.rooms != null ? Std.int(data.rooms) : 0,
			url: (secure ? "wss://" : "ws://") + host + ":" + serverPort + path,
			data: data
		};
		servers.push(entry);
		if (onFound != null) onFound(entry);
	}

	#if (sys && target.threaded && !eval)
	static function search(queue:sys.thread.Deque<Dynamic>, port:Int, request:String, duration:Float, targets:Array<String>):Void
	{
		try
		{
			var udp:sys.net.UdpSocket = new sys.net.UdpSocket();
			udp.setBroadcast(true);
			udp.setBlocking(false);
			var bytes:haxe.io.Bytes = haxe.io.Bytes.ofString(request);
			for (target in targets)
			{
				try
				{
					var address:sys.net.Address = new sys.net.Address();
					address.host = new sys.net.Host(target).ip;
					address.port = port;
					udp.sendTo(bytes, 0, bytes.length, address);
				}
				catch (e:Dynamic) {}
			}
			var buffer:haxe.io.Bytes = haxe.io.Bytes.alloc(4096);
			var sender:sys.net.Address = new sys.net.Address();
			var until:Float = haxe.Timer.stamp() + duration;
			while (haxe.Timer.stamp() < until)
			{
				var read:Int = 0;
				try
				{
					read = udp.readFrom(buffer, 0, buffer.length, sender);
				}
				catch (e:Dynamic)
				{
					Sys.sleep(0.03);
					continue;
				}
				if (read <= 0) continue;
				try
				{
					queue.add({data: haxe.Json.parse(buffer.getString(0, read)), host: sender.getHost().toString()});
				}
				catch (e:Dynamic) {}
			}
			udp.close();
		}
		catch (e:Dynamic) {}
		queue.add({done: true});
	}
	#end
}
