package;

import network.Client;
import network.Probe;

class TestExtras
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
		var reactions:Int = 0;
		var countdownSeen:Bool = false;
		var cancelled:Bool = false;
		var started:Bool = false;
		var probed:Bool = false;
		var slowed:Bool = false;

		Probe.servers([url, 'ws://127.0.0.1:1/'], function(results)
		{
			check(results.length == 2, "probe count");
			check(results[0].online && results[0].ping >= 0 && results[0].info != null, "probe online first");
			check(!results[1].online, "probe offline");
			probed = true;
		});

		a.onConnect = function()
		{
			a.createRoom({name: "Extras", maxPlayers: 4}, function(room, error)
			{
				check(error == null, "room created");
				b.connect(url, "Bee");
			});
		};
		b.onConnect = function() b.joinRoom(a.room.id);
		b.onJoin = function(room)
		{
			b.react("gg");
			a.countdown(5, {song: "x"}, function(at, error)
			{
				check(error == null && at > 0, "countdown accepted");
				check(a.countdownRemaining() > 3, "countdown remaining");
				a.cancelCountdown();
			});
		};
		b.onReaction = function(player, emote)
		{
			if (reactions == 0) check(emote == "gg" && player.name == "Bee", "reaction");
			reactions++;
		};
		b.onError = function(error)
		{
			if (error.code == "slow_down") slowed = true;
		};
		b.onCountdown = function(at, seconds, data)
		{
			if (!countdownSeen) check(seconds == 5 && data.song == "x", "countdown payload");
			countdownSeen = true;
		};
		b.onCountdownCancel = function()
		{
			cancelled = true;
			check(b.room.countdownAt == 0, "countdown cleared");
			for (i in 0...6) b.react("spam");
			a.countdown(0.1, "go");
		};
		b.onStart = function(data, at)
		{
			check(data == "go", "start after countdown");
			started = true;
		};

		a.connect(url, "Ace");
		var began:Float = haxe.Timer.stamp();
		var step = function():Bool
		{
			a.update();
			b.update();
			Probe.update();
			if (probed && started && countdownSeen && cancelled && slowed && !done)
			{
				check(reactions >= 1 && reactions <= 4, "reactions limited");
				a.disconnect();
				b.disconnect();
				done = true;
			}
			return done || haxe.Timer.stamp() - began > 10;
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
		log('$count extra checks passed' + (failed ? ", FAILED" : ""));
		#if sys
		Sys.exit(failed ? 1 : 0);
		#else
		js.Syntax.code("process.exit({0})", failed ? 1 : 0);
		#end
	}
}
