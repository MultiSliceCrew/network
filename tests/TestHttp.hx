package;

import haxe.io.Bytes;
import network.*;
import network.HttpTask.HttpOptions;

class TestHttp
{
	static var ok:Bool = true;
	static var base:String;
	static var client:HttpClient;
	static var steps:Array<{name:String, start:Void->Void, done:Void->Bool, limit:Float}> = [];
	static var began:Float = -1;
	static var extra:Array<Void->Void> = [];

	static function log(text:String):Void
	{
		#if sys Sys.println(text); #else js.Syntax.code("console.log({0})", text); #end
	}

	static function check(value:Bool, name:String):Void
	{
		if (!value) ok = false;
		log((value ? "ok   " : "FAIL ") + name);
	}

	static function step(name:String, start:Void->Void, done:Void->Bool, limit:Float = 12):Void
	{
		steps.push({name: name, start: start, done: done, limit: limit});
	}

	static function ask(name:String, url:String, options:HttpOptions, verify:HttpTask->Bool):Void
	{
		var answer:HttpTask = null;
		step(name, function() client.get(url, options, task -> answer = task), function()
		{
			if (answer == null) return false;
			check(verify(answer), name + (answer.error != null ? " (" + answer.error + ")" : ""));
			return true;
		});
	}

	static function plain():Void
	{
		var url:Url = Url.parse("https://Example.com:8443/a/b?x=1#top");
		check(url.host == "Example.com" && url.port == 8443 && url.resource == "/a/b?x=1" && url.secure && url.toString() == "https://Example.com:8443/a/b?x=1", "address parts");
		check(url.follow("../c").toString() == "https://Example.com:8443/c" && url.follow("d?y=2").resource == "/a/d?y=2" && url.follow("//cdn.net/z").toString() == "https://cdn.net/z"
			&& url.follow("/q").resource == "/q" && url.follow("?p=1").resource == "/a/b?p=1", "links in redirects");
		check(Url.parse("http://[::1]:80/").origin == "http://[::1]", "IPv6 address");
		check(Url.encode({b: "a b&", a: [1, 2], c: null}) == "a=1&a=2&b=a%20b%26", "query " + Url.encode({b: "a b&", a: [1, 2], c: null}));
		check(Url.withQuery("http://a/b?c=1#d", {e: 2}) == "http://a/b?c=1&e=2#d" && Url.decode("a=1&b=x+y%26").get("b") == "x y&", "add and read a query");
		check(Url.join("http://a/", "b") == "http://a/b" && Url.join("http://a", "https://c/d") == "https://c/d", "join");
		for (size in [0, 1, 55, 56, 63, 64, 65, 119, 1000, 4097])
		{
			var bytes:Bytes = Bytes.alloc(size);
			for (i in 0...size)
				bytes.set(i, (i * 7 + size) & 255);
			var parts = [for (name in ["md5", "sha1", "sha-256"]) new Checksum(name)];
			var at:Int = 0;
			while (at < size)
			{
				var count:Int = Std.int(Math.min(size - at, 1 + (at * 13) % 97));
				for (sum in parts)
					sum.add(bytes, at, count);
				at += count;
			}
			var expected = [
				haxe.crypto.Md5.make(bytes).toHex(),
				haxe.crypto.Sha1.make(bytes).toHex(),
				haxe.crypto.Sha256.make(bytes).toHex()
			];
			for (i in 0...3)
				if (parts[i].finish() != expected[i]) check(false, parts[i].algorithm + " of " + size + " bytes: " + parts[i].finish() + " " + expected[i]);
		}
		check(true, "checksums in parts");
		var backoff:Backoff = new Backoff(1, 5, 2, 0);
		check([for (_ in 0...4) backoff.next()].join(",") == "1,2,4,5", "backoff");
		check(Transfer.safeName("../../etc/pass:wd") == "_.._etc_pass_wd" && Transfer.safeName("..") == "file", "safe names " + Transfer.safeName("../../etc/pass:wd"));
	}

	static function transfers():Void
	{
		var hub:TestSync.Hub = new TestSync.Hub();
		var a = new TestSync.Fake(hub, 1), b = new TestSync.Fake(hub, 2), c = new TestSync.Fake(hub, 3);
		var ta = new Transfer(a), tb = new Transfer(b);
		var data:Bytes = Bytes.alloc(200000);
		for (i in 0...data.length)
			data.set(i, (i * 17) & 255);
		var arrived:Bytes = null, sent:String = "waiting", last:Float = 0;
		tb.onOffer = offer ->
		{
			check(offer.name == "bopeebo.json" && offer.size == 200000 && offer.info.kind == "chart", "offer");
			tb.accept(offer.id, (bytes, error) -> arrived = bytes, value -> last = value);
		};
		ta.send(2, "bopeebo.json", data, {kind: "chart"}, error -> sent = error);
		check(arrived != null && arrived.compare(data) == 0 && sent == null && last == 1, "a file arrives whole");
		tb.onOffer = offer -> tb.refuse(offer.id);
		ta.send(2, "x", data, null, error -> sent = error);
		check(sent == "The player refused", "a file can be refused");
		tb.onOffer = null;
		sent = null;
		ta.send(2, "x", data, null, error -> sent = error);
		check(sent == "The player refused", "without a listener it is refused");
		check(ta.send(9, "x", data) == null, "nobody to send to");
		tb.onOffer = offer -> {};
		sent = "waiting";
		var id = ta.send(2, "x", data, null, error -> sent = error);
		check(tb.pendingOffers().length == 1, "the offer waits");
		ta.cancel(id);
		check(tb.pendingOffers().length == 0 && sent == "Cancelled", "a cancelled offer goes away");
		tb.onOffer = offer ->
		{
			c.send("file", {k: "part", id: offer.id, at: 0, data: "AAAA"}, [2]);
			tb.accept(offer.id, (bytes, error) -> arrived = bytes);
			c.send("file", {k: "cancel", id: offer.id}, [2]);
		};
		arrived = null;
		ta.send(2, "x", data, null, error -> sent = error);
		check(arrived != null && arrived.compare(data) == 0 && sent == null, "other players can't touch a file");
		ta.send(2, "x", Bytes.alloc(0), null, error -> sent = error);
		hub.peers.remove(2);
		tb.onOffer = offer -> {};
	}

	static function requests():Void
	{
		ask("query and headers", "/echo", {query: {page: 2}, headers: ["X-Test" => "olá"].copy()}, function(task)
		{
			return task.ok && task.status == 200 && task.json.query == "?page=2" && task.json.method == "GET" && task.json.headers.accept != null && task.progress == 1;
		});
		var posted:HttpTask = null;
		step("post", () -> client.post("/echo", {name: "Breno", emoji: "é"}, task -> posted = task), function()
		{
			if (posted == null) return false;
			check(posted.ok && haxe.Json.parse(posted.json.body).emoji == "é" && posted.json.method == "POST" && posted.json.headers.contentType == null, "post JSON");
			return true;
		});
		ask("chunked answer", "/chunked", null, task -> task.ok && StringTools.startsWith(task.text, "part0;part1;") && StringTools.endsWith(task.text, "part49;"));
		ask("compressed answer", "/gzip", null, task -> task.ok && task.json.text.length == 160000);
		ask("answer that ends with the connection", "/until-close", null, task -> task.ok && task.text == "all of it");
		ask("redirect", "/redirect", null, task -> task.ok && task.json.query == "?from=redirect");
		ask("endless redirect", "/loop", {retries: 0}, task -> !task.ok && task.error != null);
		ask("not found is not tried again", "/missing", null, task -> !task.ok && task.status == 404 && task.tries == 1 && task.json.error == "nothing here");
		ask("a busy server is tried again", "/flaky", null, task -> task.ok && task.tries == 3);
		ask("a slow server times out", "/hang", {timeout: 0.6, retries: 0}, task -> !task.ok && task.error == "Timed out" && task.seconds < 4);
		ask("a closed connection is an error", "/drop", {retries: 1}, task -> !task.ok && task.tries == 2);
		ask("too big", "/chunked", {maxSize: 20, retries: 0}, task -> #if js true #else !task.ok && task.error == "The answer is too big" #end);

		client.cache = new HttpCache(#if sys "bin/http-cache" #end);
		client.cache.clear();
		ask("first with ETag", "/etag", null, task -> task.ok && !task.cached && task.json.version == 1);
		ask("the same answer is not sent again", "/etag", null, task -> task.ok && task.cached && task.json.version == 1);
		ask("change it", "/bump", null, task -> task.ok);
		ask("a new answer replaces the old one", "/etag", null, task -> task.ok && !task.cached && task.json.version == 2);
		ask("first with an age", "/age", null, task -> task.ok && !task.cached && task.json.count == 1);
		ask("used without asking", "/age", null, task -> task.ok && task.cached && task.json.count == 1);
		ask("cache off", "/age", {cache: false}, task -> task.ok && !task.cached && task.json.count == 2);
		#if sys
		step("disk", function() client.cache = new HttpCache("bin/http-cache"), () -> true);
		ask("kept on disk", "/age", null, task -> task.ok && task.cached && task.json.count == 1);
		#end
		ask("own age", "/changed", {maxAge: 60}, task -> task.ok && task.json.id == 1);
		ask("own age is used", "/changed", {maxAge: 60}, task -> task.ok && task.cached && task.json.id == 1);

		var order:Array<String> = [];
		step("priority", function()
		{
			client.maxParallel = 1;
			for (name in ["low", "high", "middle"])
				client.get("/echo", {query: {n: name}, priority: name == "high" ? 5 : (name == "middle" ? 2 : 0), cache: false}, task -> order.push(name));
		}, function()
		{
			if (order.length < 3) return false;
			client.maxParallel = 6;
			check(order.join(",") == "high,middle,low", "priority " + order);
			return true;
		});
		var called:Bool = false;
		var wait:Float = 0;
		step("cancel", function()
		{
			client.get("/file", {query: {slow: 1}, cache: false}, task -> called = true);
			client.update();
			client.cancel();
			wait = haxe.Timer.stamp() + 0.5;
		}, function()
		{
			if (haxe.Timer.stamp() < wait) return false;
			check(!called && client.running == 0, "a cancelled request is silent");
			return true;
		});
		var many:Int = 0;
		var before:Int = 0;
		var counts:HttpTask = null;
		step("many", function()
		{
			client.get("/counts", {cache: false}, task -> before = task.json.connections);
			for (i in 0...60)
				client.get("/echo", {query: {i: i}, cache: false}, task -> if (task.ok) many++);
		}, function()
		{
			if (many == 60 && counts == null) client.get("/counts", {cache: false}, task -> counts = task);
			if (counts == null || !counts.finished) return false;
			check(counts.json.connections - before < 12, "connections are used again: " + (counts.json.connections - before) + " new for 60 requests");
			return true;
		});
		var plainResult:Dynamic = null, plainError:String = null;
		step("Http", function()
		{
			Http.getJson(base + "/redirect", data -> plainResult = data);
			Http.getJson(base + "/missing", data -> {}, error -> plainError = error);
		}, function()
		{
			if (plainResult == null || plainError == null) return false;
			check(plainResult.query == "?from=redirect" && Community.statusOf(plainError) == 404 && plainError.indexOf("nothing here") > 0, "Http " + plainError);
			return true;
		});
		var late:String = null;
		step("shared", () -> HttpClient.shared.get(base + "/echo", null, task -> late = task.text), function()
		{
			if (late == null) return false;
			check(late.length > 0, "Http.update runs the shared client");
			return true;
		});
	}

	#if sys
	static function downloads():Void
	{
		var info:Dynamic = null;
		step("info", () -> client.get("/health", {cache: false}, task -> info = task.json), () -> info != null);
		var active:Download = null;
		var tick = () -> if (active != null) active.update();
		extra.push(tick);
		function remove(path:String)
		{
			for (name in [path, path + ".part", path + ".part.json"])
				if (sys.FileSystem.exists(name)) sys.FileSystem.deleteFile(name);
		}
		function start(urls:Dynamic, ?options:Download.DownloadOptions)
		{
			remove("bin/file.bin");
			active = new Download(urls, "bin/file.bin", options);
			active.start();
		}
		function whole():Bool
		{
			return active.state == DONE && sys.FileSystem.exists("bin/file.bin") && !sys.FileSystem.exists("bin/file.bin.part")
				&& !sys.FileSystem.exists("bin/file.bin.part.json") && Download.checksumOf("bin/file.bin", "sha256") == info.checksum;
		}
		step("download", () -> start(base + "/file", {checksum: info.checksum, size: info.size}), function()
		{
			if (active.state == RUNNING || active.state == CHECKING) return false;
			check(whole() && active.progress == 1, "download " + active.error);
			return true;
		}, 60);
		step("breaks", () -> start(base + "/breaks", {checksum: info.checksum}), function()
		{
			if (active.state == RUNNING || active.state == CHECKING) return false;
			check(whole() && active.resumedFrom > 1000000, "continues after the connection breaks, from " + active.resumedFrom);
			return true;
		}, 60);
		step("mirror", () -> start([base + "/missing", base + "/file"], {checksum: info.checksum}), function()
		{
			if (active.state == RUNNING || active.state == CHECKING) return false;
			check(whole(), "uses the next address when one fails");
			return true;
		}, 60);
		var wrong:String = StringTools.rpad("", "0", 64);
		step("damaged", () -> start(base + "/file", {checksum: wrong}), function()
		{
			if (active.state == RUNNING || active.state == CHECKING) return false;
			check(active.state == FAILED && active.error == "The downloaded file is damaged" && !sys.FileSystem.exists("bin/file.bin")
				&& !sys.FileSystem.exists("bin/file.bin.part"), "a damaged file is refused");
			return true;
		}, 60);
		step("wrong size", () -> start(base + "/file", {size: 5.0}), function()
		{
			if (active.state == RUNNING || active.state == CHECKING) return false;
			check(active.state == FAILED && active.error == "The file on the server has another size", "wrong size " + active.error);
			return true;
		}, 60);
		var paused:Float = 0;
		var phase:Int = 0;
		for (path in ["/file", "/norange"])
			step("pause " + path, function()
			{
				phase = 0;
				start(base + path + "?slow=1", {checksum: info.checksum});
			}, function()
			{
				if (phase == 0 && active.received > 300000)
				{
					active.pause();
					paused = active.received;
					phase = 1;
					began = haxe.Timer.stamp();
				}
				else if (phase == 1 && haxe.Timer.stamp() - began > 0.4)
				{
					check(active.state == PAUSED && sys.FileSystem.stat("bin/file.bin.part").size < 1500000, "paused");
					active = new Download(base + path + "?slow=1", "bin/file.bin", {checksum: info.checksum});
					active.start();
					phase = 2;
				}
				else if (phase == 2 && active.state != RUNNING && active.state != CHECKING)
				{
					check(whole() && (path == "/file" ? active.resumedFrom >= paused : active.resumedFrom == 0), 'continues another time $path from ${active.resumedFrom}');
					return true;
				}
				return false;
			}, 60);
		step("cancel download", function()
		{
			phase = 0;
			start(base + "/file?slow=1");
		}, function()
		{
			if (phase == 0 && active.received > 200000)
			{
				check(active.speed >= 0 && active.total == info.size, "size is known");
				active.cancel();
				phase = 1;
				began = haxe.Timer.stamp();
			}
			if (phase == 1 && haxe.Timer.stamp() - began > 0.5)
			{
				check(!sys.FileSystem.exists("bin/file.bin.part") && !sys.FileSystem.exists("bin/file.bin"), "a cancelled download leaves nothing");
				return true;
			}
			return false;
		}, 60);
	}
	#end

	static function advance():Bool
	{
		client.update();
		Http.update();
		for (call in extra)
			call();
		if (steps.length == 0) return false;
		var current = steps[0];
		if (began < 0)
		{
			began = haxe.Timer.stamp();
			current.start();
		}
		if (current.done())
		{
			steps.shift();
			began = -1;
		}
		else if (haxe.Timer.stamp() - began > current.limit)
		{
			check(false, current.name + " took too long");
			steps.shift();
			began = -1;
		}
		return steps.length > 0;
	}

	static function end():Void
	{
		log(ok ? "ALL OK" : "FAILED");
		#if sys Sys.exit(ok ? 0 : 1); #else js.Syntax.code("process.exit({0})", ok ? 0 : 1); #end
	}

	static function main():Void
	{
		var port:String = #if sys Sys.getEnv("HTTP_PORT") #else js.Syntax.code("process.env.HTTP_PORT") #end;
		base = "http://127.0.0.1:" + (port != null ? port : "17800");
		client = new HttpClient(base);
		plain();
		transfers();
		requests();
		#if sys
		downloads();
		while (advance())
			Sys.sleep(0.004);
		end();
		#else
		var timer:haxe.Timer = new haxe.Timer(4);
		timer.run = function()
		{
			if (advance()) return;
			timer.stop();
			end();
		};
		#end
	}
}
