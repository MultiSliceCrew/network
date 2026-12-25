package network;

import haxe.io.Bytes;

/**
	MD5, SHA-1 and SHA-256 of data that arrives in parts, so big files never need to be in memory at once.
**/
class Checksum
{
	public var algorithm(default, null):String;
	public var length(default, null):Float = 0;

	static var K256:Array<Int> = null;
	static var KMD5:Array<Int> = null;
	static var SMD5:Array<Int> = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21];

	var state:haxe.ds.Vector<Int>;
	var words:haxe.ds.Vector<Int> = new haxe.ds.Vector(80);
	var block:Bytes = Bytes.alloc(64);
	var filled:Int = 0;
	var result:Null<String> = null;

	public function new(algorithm:String)
	{
		this.algorithm = StringTools.replace(algorithm.toLowerCase(), "-", "");
		var start:Array<Int> = switch (this.algorithm)
		{
			case "md5": [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476];
			case "sha1": [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0];
			case "sha256": [
					0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A, 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19
				];
			default: throw "Unknown checksum " + algorithm;
		}
		state = haxe.ds.Vector.fromArrayCopy(start);
		if (this.algorithm == "sha256" && K256 == null) K256 = primes();
		if (this.algorithm == "md5" && KMD5 == null) KMD5 = [for (i in 0...64) toInt(Math.abs(Math.sin(i + 1)) * 4294967296.0)];
	}

	/**
		The algorithm a hexadecimal checksum was made with, by its size.
	**/
	public static function guess(value:String):Null<String>
	{
		return switch (StringTools.trim(value).length)
		{
			case 32: "md5";
			case 40: "sha1";
			case 64: "sha256";
			default: null;
		}
	}

	static function toInt(value:Float):Int
	{
		value = Math.ffloor(value);
		var high:Int = Std.int(Math.ffloor(value / 65536));
		var low:Int = Std.int(value - high * 65536.0);
		return (high << 16) | low;
	}

	static function primes():Array<Int>
	{
		var list:Array<Int> = [];
		var number:Int = 2;
		while (list.length < 64)
		{
			var prime:Bool = true;
			var divisor:Int = 2;
			while (divisor * divisor <= number)
			{
				if (number % divisor == 0)
				{
					prime = false;
					break;
				}
				divisor++;
			}
			if (prime)
			{
				var root:Float = Math.pow(number, 1 / 3);
				for (_ in 0...3)
					root -= (root * root * root - number) / (3 * root * root);
				list.push(toInt((root - Math.ffloor(root)) * 4294967296.0));
			}
			number++;
		}
		return list;
	}

	public function add(bytes:Bytes, position:Int = 0, ?count:Int):Checksum
	{
		if (result != null) throw "The checksum is already finished";
		var left:Int = count != null ? count : bytes.length - position;
		length += left;
		while (left > 0)
		{
			if (filled == 0 && left >= 64)
			{
				process(bytes, position);
				position += 64;
				left -= 64;
				continue;
			}
			var part:Int = 64 - filled < left ? 64 - filled : left;
			block.blit(filled, bytes, position, part);
			filled += part;
			position += part;
			left -= part;
			if (filled == 64)
			{
				process(block, 0);
				filled = 0;
			}
		}
		return this;
	}

	public function finish():String
	{
		if (result != null) return result;
		var bits:Float = length * 8;
		block.set(filled++, 0x80);
		if (filled > 56)
		{
			block.fill(filled, 64 - filled, 0);
			process(block, 0);
			filled = 0;
		}
		block.fill(filled, 56 - filled, 0);
		var high:Int = toInt(bits / 4294967296.0);
		var low:Int = toInt(bits - Math.ffloor(bits / 4294967296.0) * 4294967296.0);
		if (algorithm == "md5")
		{
			block.setInt32(56, low);
			block.setInt32(60, high);
		}
		else
		{
			putBig(56, high);
			putBig(60, low);
		}
		process(block, 0);
		var text:StringBuf = new StringBuf();
		for (value in state)
		{
			for (index in 0...4)
			{
				var shift:Int = algorithm == "md5" ? index * 8 : 24 - index * 8;
				text.add(StringTools.hex((value >>> shift) & 0xFF, 2));
			}
		}
		result = text.toString().toLowerCase();
		return result;
	}

	inline function putBig(at:Int, value:Int):Void
	{
		block.set(at, (value >>> 24) & 0xFF);
		block.set(at + 1, (value >>> 16) & 0xFF);
		block.set(at + 2, (value >>> 8) & 0xFF);
		block.set(at + 3, value & 0xFF);
	}

	static inline function left(value:Int, count:Int):Int
	{
		return (value << count) | (value >>> (32 - count));
	}

	static inline function clip(value:Int):Int
	{
		#if js
		return value | 0;
		#else
		return value;
		#end
	}

	function process(bytes:Bytes, at:Int):Void
	{
		switch (algorithm)
		{
			case "md5": md5(bytes, at);
			case "sha1": sha1(bytes, at);
			default: sha256(bytes, at);
		}
	}

	inline function readBig(bytes:Bytes, at:Int):Void
	{
		for (i in 0...16)
		{
			var p:Int = at + i * 4;
			words[i] = (bytes.get(p) << 24) | (bytes.get(p + 1) << 16) | (bytes.get(p + 2) << 8) | bytes.get(p + 3);
		}
	}

	function md5(bytes:Bytes, at:Int):Void
	{
		for (i in 0...16)
			words[i] = bytes.getInt32(at + i * 4);
		var a:Int = state[0], b:Int = state[1], c:Int = state[2], d:Int = state[3];
		for (i in 0...64)
		{
			var f:Int;
			var g:Int;
			if (i < 16)
			{
				f = (b & c) | (~b & d);
				g = i;
			}
			else if (i < 32)
			{
				f = (d & b) | (~d & c);
				g = (5 * i + 1) & 15;
			}
			else if (i < 48)
			{
				f = b ^ c ^ d;
				g = (3 * i + 5) & 15;
			}
			else
			{
				f = c ^ (b | ~d);
				g = (7 * i) & 15;
			}
			f = clip(clip(f + a) + clip(KMD5[i] + words[g]));
			a = d;
			d = c;
			c = b;
			b = clip(b + left(f, SMD5[(i >> 4) * 4 + (i & 3)]));
		}
		state[0] = clip(state[0] + a);
		state[1] = clip(state[1] + b);
		state[2] = clip(state[2] + c);
		state[3] = clip(state[3] + d);
	}

	function sha1(bytes:Bytes, at:Int):Void
	{
		readBig(bytes, at);
		for (i in 16...80)
			words[i] = left(words[i - 3] ^ words[i - 8] ^ words[i - 14] ^ words[i - 16], 1);
		var a:Int = state[0], b:Int = state[1], c:Int = state[2], d:Int = state[3], e:Int = state[4];
		for (i in 0...80)
		{
			var f:Int;
			var k:Int;
			if (i < 20)
			{
				f = (b & c) | (~b & d);
				k = 0x5A827999;
			}
			else if (i < 40)
			{
				f = b ^ c ^ d;
				k = 0x6ED9EBA1;
			}
			else if (i < 60)
			{
				f = (b & c) | (b & d) | (c & d);
				k = 0x8F1BBCDC;
			}
			else
			{
				f = b ^ c ^ d;
				k = 0xCA62C1D6;
			}
			var next:Int = clip(clip(left(a, 5) + f) + clip(clip(e + k) + words[i]));
			e = d;
			d = c;
			c = left(b, 30);
			b = a;
			a = next;
		}
		state[0] = clip(state[0] + a);
		state[1] = clip(state[1] + b);
		state[2] = clip(state[2] + c);
		state[3] = clip(state[3] + d);
		state[4] = clip(state[4] + e);
	}

	function sha256(bytes:Bytes, at:Int):Void
	{
		readBig(bytes, at);
		for (i in 16...64)
		{
			var x:Int = words[i - 15];
			var y:Int = words[i - 2];
			var s0:Int = left(x, 25) ^ left(x, 14) ^ (x >>> 3);
			var s1:Int = left(y, 15) ^ left(y, 13) ^ (y >>> 10);
			words[i] = clip(clip(words[i - 16] + s0) + clip(words[i - 7] + s1));
		}
		var a:Int = state[0], b:Int = state[1], c:Int = state[2], d:Int = state[3];
		var e:Int = state[4], f:Int = state[5], g:Int = state[6], h:Int = state[7];
		for (i in 0...64)
		{
			var s1:Int = left(e, 26) ^ left(e, 21) ^ left(e, 7);
			var t1:Int = clip(clip(clip(h + s1) + ((e & f) ^ (~e & g))) + clip(K256[i] + words[i]));
			var s0:Int = left(a, 30) ^ left(a, 19) ^ left(a, 10);
			var t2:Int = clip(s0 + ((a & b) ^ (a & c) ^ (b & c)));
			h = g;
			g = f;
			f = e;
			e = clip(d + t1);
			d = c;
			c = b;
			b = a;
			a = clip(t1 + t2);
		}
		state[0] = clip(state[0] + a);
		state[1] = clip(state[1] + b);
		state[2] = clip(state[2] + c);
		state[3] = clip(state[3] + d);
		state[4] = clip(state[4] + e);
		state[5] = clip(state[5] + f);
		state[6] = clip(state[6] + g);
		state[7] = clip(state[7] + h);
	}
}
