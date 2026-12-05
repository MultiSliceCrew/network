package;

import network.Messenger;
import network.Rpc;
import network.SyncState;

class Hub { public var peers:Map<Int, Fake> = new Map(); public var time:Float = 0; public function new() {} }
class Fake implements Messenger {
  public var id(default, null):Int; var hub:Hub; var handlers:Map<String, Array<Int->Dynamic->Void>> = new Map();
  public function new(hub:Hub, id:Int) { this.hub = hub; this.id = id; hub.peers.set(id, this); }
  public function send(event:String, ?payload:Dynamic, ?to:Array<Int>, echo:Bool = false):Bool {
    var copy = haxe.Json.parse(haxe.Json.stringify(payload == null ? null : payload));
    for (pid => p in hub.peers) if ((pid != id || echo) && (to == null || to.contains(pid))) p.deliver(id, event, copy);
    return true;
  }
  public function deliver(from:Int, event:String, data:Dynamic) { var l = handlers.get(event); if (l != null) for (h in l.copy()) h(from, data); }
  public function on(event:String, handler:Int->Dynamic->Void) { if (!handlers.exists(event)) handlers.set(event, []); handlers.get(event).push(handler); }
  public function off(event:String, ?handler:Int->Dynamic->Void) { if (handler == null) handlers.remove(event); else if (handlers.exists(event)) handlers.get(event).remove(handler); }
  public function hasPeer(pid:Int):Bool return hub.peers.exists(pid);
  public function serverTime():Float return hub.time;
}
class TestSync {
  static var ok = true;
  static function log(text:String) { #if sys Sys.println(text); #else js.Syntax.code("console.log({0})", text); #end }
  static function check(c:Bool, l:String) { if (!c) { ok = false; log("FAIL " + l); } }
  static function main() {
    var hub = new Hub(); var a = new Fake(hub, 1); var b = new Fake(hub, 2);
    var sa = new SyncState(a, "match", 10); var sb = new SyncState(b, "match", 10);
    var changes = 0; sb.onChange = (id, c) -> changes++;
    sa.set("health", 1.0); sa.set("score", 0);
    hub.time = 0; sa.update(0.1);
    check(sb.remote(1, "health") == 1.0, "first");
    sa.set("health", 2.0); sa.set("score", 100); hub.time = 100; sa.update(0.1);
    hub.time = 150;
    var mid = sb.sample(1, "health");
    check(mid > 1.0 && mid < 2.0, "interp " + mid);
    var before = changes; hub.time = 300; sa.update(0.1);
    check(changes == before, "no change no send");
    sa.clear("score"); sa.update(0.1);
    check(sb.remote(1, "score") == null, "removed");
    var sc = new SyncState(new Fake(hub, 3), "match", 10);
    sa.update(0.1);
    check(sc.remote(1, "health") == 2.0, "late joiner keyframe");
    var gone = 0; sb.onRemove = id -> gone++;
    hub.peers.remove(1); sb.update(0.01);
    check(!sb.has(1) && gone == 1, "prune");
    hub.peers.set(1, a);
    var ra = new Rpc(a); var rb = new Rpc(b);
    rb.register("add", (from, args) -> args[0] + args[1]);
    rb.registerAsync("later", (from, args, reply) -> reply("x" + from));
    var r1:Dynamic = null; ra.call(2, "add", [2, 3], (r, e) -> r1 = r);
    var r2:Dynamic = null; ra.call(2, "later", [], (r, e) -> r2 = r);
    var err = ""; ra.call(2, "nope", [], (r, e) -> err = e);
    rb.register("boom", (f, a) -> throw "bad");
    var err2 = ""; ra.call(2, "boom", [], (r, e) -> err2 = e);
    check(r1 == 5 && r2 == "x1" && err.indexOf("Unknown") == 0 && err2 == "bad", "rpc " + [r1, r2, err, err2]);
    var t = ""; ra.call(9, "add", [1, 1], (r, e) -> t = e); ra.update();
    check(t == "Player left" && ra.pendingCount() == 0, "left " + t);
    log(ok ? "ALL OK" : "FAILED");
    #if sys if (!ok) Sys.exit(1); #else if (!ok) js.Syntax.code("process.exit(1)"); #end
  }
}
