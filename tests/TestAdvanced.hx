package;

import network.Client;
import network.Discovery;

class TestAdvanced
{
	static var failed:Bool = false;
	static var done:Bool = false;
	static var count:Int = 0;

	static function check(condition:Bool, label:String):Void
	{
		if (!condition)
		{
			failed = true;
			log('FAIL $label');
		}
		else count++;
	}

	static function log(text:String):Void
	{
		#if sys
		Sys.println(text);
		#else
		js.Syntax.code("console.log({0})", text);
		#end
	}

	static function main():Void
	{
		var port:String = #if sys Sys.getEnv("NETWORK_PORT") #else js.Syntax.code("process.env.NETWORK_PORT") #end;
		var url:String = 'ws://127.0.0.1:$port/';
		var a:Client = new Client();
		var b:Client = new Client();
		var c:Client = new Client();
		var discovery:Discovery = new Discovery(Std.parseInt(port) + 1, "NETWORK_DISCOVER", "network");
		var phase:Int = 0;
		var firstSession:String = "";
		var firstId:Int = -1;

		a.pingInterval = 0.05;
		b.pingInterval = 0.05;
		b.autoReconnect = true;
		b.reconnectDelay = 0.1;

		a.onConnect = function() b.connect(url, "Bob");
		b.onConnect = function()
		{
			if (b.resumed)
			{
				check(b.id == firstId && b.session == firstSession, "session resumed");
				return;
			}
			firstSession = b.session;
			firstId = b.id;
			check(b.session.length > 10, "session given");
			a.findMatch({song: "test"}, 2, function(position, error) check(position == 1 && a.queued, "queued"));
			b.findMatch({song: "test"}, 2);
		};

		b.onMatched = function(room)
		{
			if (phase != 0) return;
			phase = 1;
			check(room.playerCount == 2 && room.meta.song == "test" && !b.queued, "matched");
			c.connect(url, "Cam");
		};

		c.onConnect = function()
		{
			c.spectateRoom(b.room.id, null, function(room, error)
			{
				check(error == null && c.isSpectator && room.spectatorCount == 1 && room.playerCount == 2, "spectating");
				a.chat("gg");
			});
		};

		c.onChat = function(player, text)
		{
			check(text == "gg" && c.room.history.length >= 1, "chat history kept");
			phase = 2;
			b.socket.close(4002, "drop");
		};

		a.onPeerAway = function(player) check(player.id == firstId && player.away, "peer away");
		a.onPeerBack = function(player)
		{
			check(player.id == firstId && !player.away, "peer back");
			check(b.inRoom && b.room.id == a.room.id, "room restored");
			phase = 3;
		};

		discovery.onDone = function(servers)
		{
			#if (sys && !eval)
			check(servers.length >= 1 && servers[0].port == Std.parseInt(port), "lan discovery");
			#end
			phase = 4;
		};

		a.onError = function(error) log("a error " + error.code + " " + error.message);
		b.onError = function(error) log("b error " + error.code + " " + error.message);

		a.connect(url, "Alice");
		var started:Float = haxe.Timer.stamp();
		var discoveryStarted:Bool = false;

		var step = function():Bool
		{
			a.update();
			b.update();
			c.update();
			discovery.update();
			if (phase == 3 && !discoveryStarted)
			{
				discoveryStarted = true;
				check(a.latency >= 0 && a.room.getPlayer(a.id) != null, "pings measured");
				discovery.duration = 0.4;
				discovery.start();
			}
			if (phase == 4)
			{
				a.disconnect();
				b.disconnect();
				c.disconnect();
				done = true;
			}
			return done || haxe.Timer.stamp() - started > 10;
		};

		#if sys
		while (!step())
			Sys.sleep(0.005);
		finish();
		#else
		var timer:haxe.Timer = new haxe.Timer(5);
		timer.run = function()
		{
			if (step())
			{
				timer.stop();
				finish();
			}
		};
		#end
	}

	static function finish():Void
	{
		if (!done) failed = true;
		log('$count advanced checks passed' + (failed ? ", FAILED" : ""));
		#if sys
		Sys.exit(failed ? 1 : 0);
		#else
		js.Syntax.code("process.exit({0})", failed ? 1 : 0);
		#end
	}
}
