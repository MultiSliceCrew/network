package network;

import haxe.crypto.Base64;
import haxe.io.Bytes;

typedef TransferOffer =
{
	var id:String;
	var from:Int;
	var name:String;
	var size:Int;
	var checksum:String;
	var info:Dynamic;
}

private typedef Sending =
{
	var id:String;
	var to:Int;
	var bytes:Bytes;
	var next:Int;
	var confirmed:Int;
	var accepted:Bool;
	var heard:Float;
	var onDone:Null<String>->Void;
	var onProgress:Float->Void;
}

private typedef Receiving =
{
	var offer:TransferOffer;
	var bytes:Bytes;
	var parts:Int;
	var total:Int;
	var heard:Float;
	var onDone:Bytes->Null<String>->Void;
	var onProgress:Float->Void;
}

/**
	Sends small files, like a chart or a picture, to a player in the same room. The other player has to accept it.
	Works on any server, because it only uses room messages.
**/
class Transfer
{
	/** Bytes in each message. The server refuses messages over 64 KB. **/
	public var partSize:Int = 12288;
	/** Parts sent before waiting for the other side. **/
	public var window:Int = 6;
	public var maxSize:Int = 8388608;
	public var maxOffers:Int = 8;
	/** Seconds without an answer before giving up. **/
	public var timeout:Float = 20;
	/** Seconds the other player has to accept. **/
	public var offerTimeout:Float = 60;

	/** Someone wants to send a file. Call `accept` or `refuse`. **/
	public var onOffer:TransferOffer->Void;

	var messenger:Messenger;
	var channel:String;
	var sending:Map<String, Sending> = new Map();
	var receiving:Map<String, Receiving> = new Map();
	var offers:Map<String, {offer:TransferOffer, time:Float}> = new Map();
	var nextId:Int = 1;

	public function new(messenger:Messenger, channel:String = "file")
	{
		this.messenger = messenger;
		this.channel = channel;
		messenger.on(channel, receive);
	}

	public function destroy():Void
	{
		messenger.off(channel, receive);
		for (id in [for (id in sending.keys()) id])
			endSending(id, "Closed");
		for (id in [for (id in receiving.keys()) id])
			endReceiving(id, "Closed");
		offers = new Map();
	}

	/**
		Offer a file to a player. `onDone` gets null when it arrived whole, or the reason it didn't.
		Returns the id to use with `cancel`, or null when it can't be sent.
	**/
	public function send(to:Int, name:String, bytes:Bytes, ?info:Dynamic, ?onDone:Null<String>->Void, ?onProgress:Float->Void):Null<String>
	{
		if (bytes == null || bytes.length > maxSize || !messenger.hasPeer(to)) return null;
		var id:String = messenger.id + "-" + (nextId++) + "-" + Std.random(1000000);
		sending.set(id, {
			id: id,
			to: to,
			bytes: bytes,
			next: 0,
			confirmed: 0,
			accepted: false,
			heard: haxe.Timer.stamp(),
			onDone: onDone,
			onProgress: onProgress
		});
		tell(to, {k: "offer", id: id, name: name, size: bytes.length, sum: haxe.crypto.Sha1.make(bytes).toHex(), info: info, part: partSize});
		return id;
	}

	public function accept(id:String, onDone:Bytes->Null<String>->Void, ?onProgress:Float->Void):Bool
	{
		var entry = offers.get(id);
		if (entry == null) return false;
		offers.remove(id);
		receiving.set(id, {
			offer: entry.offer,
			bytes: Bytes.alloc(entry.offer.size),
			parts: 0,
			total: 0,
			heard: haxe.Timer.stamp(),
			onDone: onDone,
			onProgress: onProgress
		});
		tell(entry.offer.from, {k: "accept", id: id});
		return true;
	}

	public function refuse(id:String):Bool
	{
		var entry = offers.get(id);
		if (entry == null) return false;
		offers.remove(id);
		tell(entry.offer.from, {k: "refuse", id: id});
		return true;
	}

	public function cancel(id:String):Void
	{
		if (sending.exists(id))
		{
			tell(sending.get(id).to, {k: "cancel", id: id});
			endSending(id, "Cancelled");
		}
		else if (receiving.exists(id))
		{
			tell(receiving.get(id).offer.from, {k: "stop", id: id});
			endReceiving(id, "Cancelled");
		}
	}

	public function pendingOffers():Array<TransferOffer>
	{
		return [for (entry in offers) entry.offer];
	}

	public function update():Void
	{
		var now:Float = haxe.Timer.stamp();
		for (id in [for (id in sending.keys()) id])
		{
			var file:Sending = sending.get(id);
			if (!messenger.hasPeer(file.to)) endSending(id, "The player left");
			else if (now - file.heard > (file.accepted ? timeout : offerTimeout)) endSending(id, "The player did not answer");
		}
		for (id in [for (id in receiving.keys()) id])
		{
			var file:Receiving = receiving.get(id);
			if (!messenger.hasPeer(file.offer.from)) endReceiving(id, "The player left");
			else if (now - file.heard > timeout) endReceiving(id, "The player stopped sending");
		}
		for (id in [for (id in offers.keys()) id])
			if (now - offers.get(id).time > offerTimeout || !messenger.hasPeer(offers.get(id).offer.from)) offers.remove(id);
	}

	inline function tell(to:Int, message:Dynamic):Void
	{
		messenger.send(channel, message, [to]);
	}

	function endSending(id:String, error:Null<String>):Void
	{
		var file:Null<Sending> = sending.get(id);
		if (file == null) return;
		sending.remove(id);
		if (file.onDone != null) file.onDone(error);
	}

	function endReceiving(id:String, error:Null<String>):Void
	{
		var file:Null<Receiving> = receiving.get(id);
		if (file == null) return;
		receiving.remove(id);
		if (file.onDone != null) file.onDone(error == null ? file.bytes : null, error);
	}

	function pump(file:Sending):Void
	{
		while (file.next < file.bytes.length && file.next - file.confirmed < window * partSize)
		{
			var length:Int = Std.int(Math.min(partSize, file.bytes.length - file.next));
			tell(file.to, {k: "part", id: file.id, at: file.next, data: Base64.encode(file.bytes.sub(file.next, length))});
			file.next += length;
		}
	}

	function receive(from:Int, message:Dynamic):Void
	{
		if (message == null || !Std.isOfType(message.id, String)) return;
		var id:String = message.id;
		switch (Std.string(message.k))
		{
			case "offer":
				if (!Std.isOfType(message.size, Int) || message.size < 0 || message.size > maxSize || offers.exists(id) || receiving.exists(id)) return;
				var count:Int = 0;
				for (entry in offers)
					if (entry.offer.from == from) count++;
				if (count >= maxOffers || onOffer == null)
				{
					tell(from, {k: "refuse", id: id});
					return;
				}
				var offer:TransferOffer = {
					id: id,
					from: from,
					name: safeName(Std.string(message.name)),
					size: message.size,
					checksum: Std.string(message.sum),
					info: message.info
				};
				offers.set(id, {offer: offer, time: haxe.Timer.stamp()});
				onOffer(offer);
			case "accept":
				var file:Null<Sending> = sending.get(id);
				if (file == null || file.to != from || file.accepted) return;
				file.accepted = true;
				file.heard = haxe.Timer.stamp();
				pump(file);
			case "refuse":
				if (sending.exists(id) && sending.get(id).to == from) endSending(id, "The player refused");
			case "stop":
				if (sending.exists(id) && sending.get(id).to == from) endSending(id, "The player cancelled");
			case "cancel":
				if (offers.exists(id) && offers.get(id).offer.from == from) offers.remove(id);
				if (receiving.exists(id) && receiving.get(id).offer.from == from) endReceiving(id, "The player cancelled");
			case "got":
				var file:Null<Sending> = sending.get(id);
				if (file == null || file.to != from || !Std.isOfType(message.at, Int)) return;
				file.heard = haxe.Timer.stamp();
				file.confirmed = Std.int(Math.max(file.confirmed, Math.min(file.next, message.at)));
				if (file.onProgress != null) file.onProgress(file.bytes.length == 0 ? 1 : file.confirmed / file.bytes.length);
				pump(file);
			case "done":
				if (sending.exists(id) && sending.get(id).to == from) endSending(id, message.ok == true ? null : "The file arrived damaged");
			case "part":
				var file:Null<Receiving> = receiving.get(id);
				if (file == null || file.offer.from != from || !Std.isOfType(message.at, Int)) return;
				var part:Null<Bytes> = try Base64.decode(Std.string(message.data)) catch (e:Dynamic) null;
				if (part == null || message.at != file.total || file.total + part.length > file.bytes.length) return;
				file.heard = haxe.Timer.stamp();
				file.bytes.blit(file.total, part, 0, part.length);
				file.total += part.length;
				file.parts++;
				if (file.onProgress != null) file.onProgress(file.total / file.bytes.length);
				if (file.total < file.bytes.length)
				{
					if (file.parts % 2 == 0) tell(from, {k: "got", id: id, at: file.total});
					return;
				}
				var good:Bool = haxe.crypto.Sha1.make(file.bytes).toHex() == file.offer.checksum;
				tell(from, {k: "done", id: id, ok: good});
				endReceiving(id, good ? null : "The file arrived damaged");
			default:
		}
	}

	/**
		A file name without folders, so an offer can never point outside the folder where it is saved.
	**/
	public static function safeName(name:String):String
	{
		var text:String = ~/[\\\/:*?"<>|\x00-\x1F]/g.replace(name, "_");
		while (StringTools.startsWith(text, ".") || StringTools.startsWith(text, " "))
			text = text.substr(1);
		if (text.length > 100) text = text.substr(text.length - 100);
		return text.length == 0 ? "file" : text;
	}
}
