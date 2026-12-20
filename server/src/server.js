'use strict';

const http = require('node:http');
const crypto = require('node:crypto');
const dgram = require('node:dgram');
const { handleUpgrade } = require('./websocket');
const { Leaderboards } = require('./leaderboards');

const VERSION = '1.8.0';
const CODE_CHARS = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

const DEFAULTS = {
	port: 7777,
	host: '0.0.0.0',
	path: '/',
	maxPayload: 64 * 1024,
	maxClients: 1000,
	maxRooms: 500,
	maxPlayersPerRoom: 16,
	maxNameLength: 24,
	heartbeatInterval: 15000,
	heartbeatTimeout: 45000,
	rateLimit: 120,
	rateBurst: 240,
	motd: '',
	dataFile: null,
	allowedOrigins: null,
	name: 'Network Server',
	game: null,
	protocol: null,
	uniqueNames: false,
	graceMs: 30000,
	pingBroadcastInterval: 3000,
	maxSpectators: 8,
	chatHistory: 30,
	discoveryPort: 0,
	reactionLimit: 4,
	whisperLimit: 5,
	inviteMs: 60000,
	reactionWindowMs: 2000,
	maxCountdown: 30,
	discoveryRequest: 'NETWORK_DISCOVER',
	discoveryTag: 'network',
	ratingRange: 100,
	ratingGrowth: 25,
	matchFillMs: 30000,
	readyCheckMs: 15000,
	matchTickMs: 1000,
	log: true
};

function randomCode(length = 6) {
	const bytes = crypto.randomBytes(length);
	let code = '';
	for (let i = 0; i < length; i++) code += CODE_CHARS[bytes[i] % CODE_CHARS.length];
	return code;
}

function cleanText(value, max) {
	if (typeof value !== 'string') return '';
	return value.replace(/[\u0000-\u001f\u007f]/g, '').trim().slice(0, max);
}

function hashPassword(password) {
	if (!password) return null;
	return crypto.createHash('sha256').update(String(password)).digest('hex');
}

function isPlainObject(value) {
	return value !== null && typeof value === 'object' && !Array.isArray(value);
}

class Client {
	constructor(server, socket) {
		this.server = server;
		this.socket = socket;
		this.id = server.nextId();
		this.name = 'Player' + this.id;
		this.room = null;
		this.data = {};
		this.ext = {};
		this.helloed = false;
		this.session = null;
		this.away = false;
		this.awayTimer = null;
		this.spectator = false;
		this.ping = 0;
		this.queue = null;
		this.reactions = [];
		this.tokens = server.options.rateBurst;
		this.lastRefill = Date.now();
		this.connectedAt = Date.now();
		this.blocked = new Set();
		this.invites = new Map();
		this.whispers = [];
	}

	send(message) {
		if (this.socket) this.socket.send(JSON.stringify(message));
	}

	error(code, message, request) {
		const payload = { t: 'error', code, message };
		if (request !== undefined) payload.r = request;
		this.send(payload);
	}

	allow() {
		const now = Date.now();
		const rate = this.server.options.rateLimit;
		this.tokens = Math.min(this.server.options.rateBurst, this.tokens + ((now - this.lastRefill) / 1000) * rate);
		this.lastRefill = now;
		if (this.tokens < 1) return false;
		this.tokens -= 1;
		return true;
	}

	info() {
		return { id: this.id, name: this.name, data: this.data, ping: this.ping, away: this.away, spectator: this.spectator };
	}
}

class Room {
	constructor(server, owner, options) {
		this.server = server;
		this.id = server.uniqueCode();
		this.name = cleanText(options.name, 48) || owner.name + "'s room";
		this.maxPlayers = Math.max(1, Math.min(server.options.maxPlayersPerRoom, Number(options.maxPlayers) || 2));
		this.password = hashPassword(options.password);
		this.private = options.private === true;
		this.meta = isPlainObject(options.meta) ? options.meta : {};
		this.lockOnStart = options.lockOnStart === true;
		this.state = {};
		this.ext = {};
		this.history = [];
		this.players = new Map();
		this.host = owner.id;
		this.started = false;
		this.countdownAt = 0;
		this.countdownTimer = null;
		this.vote = null;
		this.createdAt = Date.now();
	}

	get playerCount() {
		let count = 0;
		for (const client of this.players.values()) if (!client.spectator) count++;
		return count;
	}

	get spectatorCount() {
		return this.players.size - this.playerCount;
	}

	get hostClient() {
		return this.players.get(this.host) || null;
	}

	summary() {
		return {
			id: this.id,
			name: this.name,
			players: this.playerCount,
			spectators: this.spectatorCount,
			host: this.hostClient ? this.hostClient.name : '',
			maxPlayers: this.maxPlayers,
			locked: this.password !== null,
			started: this.started,
			meta: this.meta
		};
	}

	full() {
		return Object.assign(this.summary(), {
			host: this.host,
			private: this.private,
			countdown: this.countdownAt,
			state: this.state,
			history: this.history,
			vote: this.vote ? { id: this.vote.id, question: this.vote.question, options: this.vote.options, endsAt: this.vote.endsAt, counts: this.server.voteCounts(this.vote) } : null,
			players: Array.from(this.players.values(), (client) => client.info())
		});
	}

	sendTo(id, message) {
		const client = this.players.get(Number(id));
		if (client) client.send(message);
	}

	system(text, data) {
		const message = { t: 'chat', from: 0, name: this.server.options.name, text: String(text), system: true, time: Date.now() };
		if (data !== undefined) message.data = data;
		this.remember(message);
		this.broadcast(message);
	}

	remember(message) {
		const limit = this.server.options.chatHistory;
		if (limit <= 0) return;
		this.history.push(message);
		if (this.history.length > limit) this.history.splice(0, this.history.length - limit);
	}

	sync() {
		this.broadcast({ t: 'room', room: this.full() });
	}

	broadcast(message, except) {
		const text = JSON.stringify(message);
		for (const client of this.players.values()) {
			if (client !== except && client.socket) client.socket.send(text);
		}
	}
}

class NetworkServer {
	constructor(options = {}) {
		this.options = Object.assign({}, DEFAULTS, options);
		this.clients = new Map();
		this.rooms = new Map();
		this.idCounter = 0;
		this.handlers = new Map();
		this.plugins = [];
		this.sessions = new Map();
		this.queues = new Map();
		this.pendingMatches = new Map();
		this.queueWaits = new Map();
		this.matchTimer = null;
		this.discovery = null;
		this.pingTimer = null;
		this.leaderboards = new Leaderboards(this.options.dataFile);
		this.http = http.createServer((request, response) => this.onRequest(request, response));
		this.http.on('upgrade', (request, socket, head) => this.onUpgrade(request, socket, head));
		this.heartbeat = null;
		this.registerDefaults();
	}

	log(...args) {
		if (this.options.log) console.log('[network]', ...args);
	}

	nextId() {
		return ++this.idCounter;
	}

	uniqueCode() {
		let code;
		do code = randomCode();
		while (this.rooms.has(code));
		return code;
	}

	on(type, handler) {
		this.handlers.set(type, handler);
		return this;
	}

	use(plugin) {
		this.plugins.push(plugin);
		if (typeof plugin.attach === 'function') plugin.attach(this);
		return this;
	}

	hook(name, ...args) {
		for (const plugin of this.plugins) {
			if (typeof plugin[name] !== 'function') continue;
			const result = plugin[name].apply(plugin, args);
			if (result !== undefined) return result;
		}
		return undefined;
	}

	createRoom(owner, options = {}) {
		const room = new Room(this, owner, options);
		this.rooms.set(room.id, room);
		this.hook('roomCreate', room, owner, options);
		return room;
	}

	findClient(id) {
		return this.clients.get(Number(id)) || null;
	}

	listen(port = this.options.port, host = this.options.host) {
		return new Promise((resolve) => {
			this.http.listen(port, host, () => {
				this.heartbeat = setInterval(() => this.checkHeartbeats(), this.options.heartbeatInterval);
				this.heartbeat.unref();
				if (this.options.pingBroadcastInterval > 0) {
					this.pingTimer = setInterval(() => this.broadcastPings(), this.options.pingBroadcastInterval);
					this.pingTimer.unref();
				}
				const address = this.http.address();
				if (this.options.discoveryPort > 0) this.startDiscovery(address.port);
				this.log(`listening on ${address.address}:${address.port}`);
				resolve(address);
			});
		});
	}

	startDiscovery(port) {
		const socket = dgram.createSocket({ type: 'udp4', reuseAddr: true });
		socket.on('error', (error) => {
			this.log('discovery disabled:', error.message);
			try {
				socket.close();
			} catch (e) {}
			this.discovery = null;
		});
		socket.on('message', (message, remote) => {
			if (message.toString('utf8').trim() !== this.options.discoveryRequest) return;
			const reply = Object.assign({ type: this.options.discoveryTag, port, path: this.options.path }, this.stats());
			socket.send(Buffer.from(JSON.stringify(reply)), remote.port, remote.address);
		});
		socket.bind(this.options.discoveryPort, this.options.host);
		socket.unref();
		this.discovery = socket;
	}

	broadcastPings() {
		for (const room of this.rooms.values()) {
			if (room.players.size < 2) continue;
			const pings = {};
			for (const client of room.players.values()) pings[client.id] = client.ping;
			room.broadcast({ t: 'pings', pings });
		}
	}

	close() {
		clearInterval(this.heartbeat);
		clearInterval(this.pingTimer);
		clearInterval(this.matchTimer);
		this.matchTimer = null;
		for (const offer of this.pendingMatches.values()) clearTimeout(offer.timer);
		this.pendingMatches.clear();
		if (this.discovery) {
			try {
				this.discovery.close();
			} catch (e) {}
			this.discovery = null;
		}
		for (const client of this.sessions.values()) clearTimeout(client.awayTimer);
		for (const client of this.clients.values()) if (client.socket) client.socket.close(1001, 'Server shutting down');
		this.leaderboards.save();
		return new Promise((resolve) => this.http.close(() => resolve()));
	}

	verifyOrigin(request) {
		const allowed = this.options.allowedOrigins;
		if (!allowed || allowed.length === 0) return true;
		const origin = request.headers.origin;
		return !origin || allowed.includes(origin);
	}

	onUpgrade(request, socket, head) {
		const url = new URL(request.url, 'http://localhost');
		if (url.pathname !== this.options.path) {
			socket.end('HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\n');
			return;
		}
		if (this.clients.size >= this.options.maxClients) {
			socket.end('HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\n\r\n');
			return;
		}
		handleUpgrade(request, socket, head, { maxPayload: this.options.maxPayload, verify: (req) => this.verifyOrigin(req) }, (connection) => this.onConnection(connection));
	}

	onConnection(socket) {
		const client = new Client(this, socket);
		socket.owner = client;
		this.clients.set(client.id, client);
		socket.on('message', (data, binary) => this.onMessage(socket.owner, data, binary));
		socket.on('close', () => this.onDisconnect(socket.owner, socket));
		this.hook('connect', client);
	}

	onMessage(client, data, binary) {
		if (!client.allow()) {
			client.error('rate_limited', 'Too many messages');
			return;
		}
		if (binary) {
			if (client.room) this.relayBinary(client, data);
			return;
		}
		let message;
		try {
			message = JSON.parse(data);
		} catch (e) {
			client.error('bad_json', 'Message is not valid JSON');
			return;
		}
		if (!isPlainObject(message) || typeof message.t !== 'string') {
			client.error('bad_message', 'Message needs a "t" field');
			return;
		}
		if (!client.helloed && message.t !== 'hello' && message.t !== 'ping' && message.t !== 'info') {
			client.error('no_hello', 'Send "hello" first', message.r);
			return;
		}
		const handler = this.handlers.get(message.t);
		if (!handler) {
			client.error('unknown_type', 'Unknown message type ' + message.t, message.r);
			return;
		}
		try {
			handler.call(this, client, message);
		} catch (e) {
			this.log('handler error', message.t, e);
			client.error('server_error', 'The server failed to handle ' + message.t, message.r);
		}
	}

	relayBinary(client, data) {
		const room = client.room;
		const header = Buffer.alloc(4);
		header.writeUInt32BE(client.id, 0);
		const packet = Buffer.concat([header, data]);
		for (const other of room.players.values()) {
			if (other !== client && other.socket) other.socket.send(packet);
		}
	}

	onDisconnect(client, socket) {
		if (!client || client.socket !== socket) return;
		if (!this.clients.has(client.id)) return;
		client.socket = null;
		this.leaveQueue(client);
		if (client.helloed && client.session && this.options.graceMs > 0) {
			client.away = true;
			client.awayTimer = setTimeout(() => this.forget(client, 'timeout'), this.options.graceMs);
			client.awayTimer.unref();
			if (client.room) {
				client.room.broadcast({ t: 'peer_away', id: client.id });
				this.hook('away', client, client.room);
			}
			return;
		}
		this.forget(client, 'disconnected');
	}

	forget(client, reason) {
		clearTimeout(client.awayTimer);
		client.awayTimer = null;
		this.leaveQueue(client);
		this.leaveRoom(client, reason);
		this.clients.delete(client.id);
		if (client.session) this.sessions.delete(client.session);
		if (client.socket) client.socket.close(1000, reason);
		this.hook('disconnect', client, reason);
	}

	resume(fresh, session) {
		const client = this.sessions.get(session);
		if (!client || client === fresh) return null;
		clearTimeout(client.awayTimer);
		client.awayTimer = null;
		if (client.socket && client.socket !== fresh.socket) {
			client.socket.owner = null;
			client.socket.close(4001, 'Session resumed elsewhere');
		}
		client.socket = fresh.socket;
		client.socket.owner = client;
		client.tokens = fresh.tokens;
		client.lastRefill = fresh.lastRefill;
		this.clients.delete(fresh.id);
		const wasAway = client.away;
		client.away = false;
		if (client.room && wasAway) {
			client.room.broadcast({ t: 'peer_back', id: client.id }, client);
			this.hook('back', client, client.room);
		}
		return client;
	}

	uniqueName(name, owner) {
		const allowed = (candidate) => this.hook('nameAllowed', candidate, owner) !== false;
		const taken = new Set();
		if (this.options.uniqueNames) for (const client of this.clients.values()) if (client !== owner && client.helloed) taken.add(client.name.toLowerCase());
		const free = (candidate) => !taken.has(candidate.toLowerCase()) && allowed(candidate);
		if (free(name)) return name;
		const base = name.slice(0, Math.max(1, this.options.maxNameLength - 4));
		for (let i = 2; i < 10000; i++) {
			const candidate = base + i;
			if (free(candidate)) return candidate;
		}
		return base + owner.id;
	}

	setName(client, name, force = false) {
		const cleaned = cleanText(name, this.options.maxNameLength);
		if (!cleaned) return null;
		if (force && this.options.uniqueNames) {
			for (const other of this.clients.values()) {
				if (other === client || !other.helloed || other.name.toLowerCase() !== cleaned.toLowerCase()) continue;
				this.setName(other, other.name, false);
			}
			client.name = cleaned;
		} else {
			client.name = this.uniqueName(cleaned, client);
		}
		client.send({ t: 'renamed', name: client.name });
		if (client.room) client.room.broadcast({ t: 'player', id: client.id, name: client.name, data: client.data, spectator: client.spectator });
		return client.name;
	}

	onlinePlayers(viewer, limit = 200) {
		const list = [];
		for (const client of this.clients.values()) {
			if (!client.helloed) continue;
			const room = client.room;
			const visible = room && !room.private;
			const entry = {
				id: client.id,
				name: client.name,
				ping: client.ping,
				away: client.away,
				spectator: client.spectator,
				room: visible ? room.id : null,
				roomName: visible ? room.name : null,
				inRoom: room !== null,
				since: client.connectedAt
			};
			const extra = this.hook('playerInfo', client, viewer);
			if (isPlainObject(extra)) Object.assign(entry, extra);
			list.push(entry);
			if (list.length >= limit) break;
		}
		return list;
	}

	queueKey(meta, size, minSize, readyCheck) {
		const keys = Object.keys(meta).sort();
		return size + '|' + minSize + '|' + (readyCheck ? 1 : 0) + '|' + JSON.stringify(keys.map((key) => [key, meta[key]]));
	}

	joinQueue(client, meta, size, request, options = {}) {
		this.leaveQueue(client);
		this.leaveRoom(client, 'queued');
		const minSize = Math.max(2, Math.min(size, Math.floor(Number(options.minSize) || size)));
		const readyCheck = options.readyCheck === true;
		const key = this.queueKey(meta, size, minSize, readyCheck);
		let queue = this.queues.get(key);
		if (!queue) {
			let waits = this.queueWaits.get(key);
			if (!waits) {
				if (this.queueWaits.size > 500) this.queueWaits.clear();
				this.queueWaits.set(key, waits = []);
			}
			this.queues.set(key, queue = { key, meta, size, minSize, readyCheck, clients: [], waits });
		}
		const rating = Number.isFinite(Number(options.rating)) && options.rating !== null && options.rating !== undefined ? Number(options.rating) : null;
		client.queueInfo = { rating, since: options.since || Date.now() };
		if (options.front) queue.clients.unshift(client);
		else queue.clients.push(client);
		client.queue = key;
		client.send({ t: 'queued', r: request, position: queue.clients.indexOf(client) + 1, size, minSize, waiting: queue.clients.length, estimate: this.queueEstimate(queue) });
		this.matchQueue(queue);
		if (this.queues.has(key)) this.announceQueue(queue, client);
		this.startMatchTimer();
	}

	queueEstimate(queue) {
		if (queue.waits.length === 0) return -1;
		return Math.round(queue.waits.reduce((total, value) => total + value, 0) / queue.waits.length);
	}

	announceQueue(queue, except) {
		const estimate = this.queueEstimate(queue);
		queue.clients.forEach((other, index) => {
			if (other !== except) other.send({ t: 'queued', position: index + 1, size: queue.size, minSize: queue.minSize, waiting: queue.clients.length, estimate });
		});
	}

	tolerance(client, time) {
		const info = client.queueInfo;
		if (!info || info.rating === null) return Infinity;
		return this.options.ratingRange + this.options.ratingGrowth * Math.max(0, time - info.since) / 1000;
	}

	compatible(a, b, time) {
		const ra = a.queueInfo ? a.queueInfo.rating : null;
		const rb = b.queueInfo ? b.queueInfo.rating : null;
		if (ra === null || rb === null) return true;
		return Math.abs(ra - rb) <= Math.max(this.tolerance(a, time), this.tolerance(b, time));
	}

	matchQueue(queue) {
		const time = Date.now();
		let made = true;
		while (made && queue.clients.length >= queue.minSize) {
			made = false;
			for (const first of queue.clients.slice()) {
				const group = [first];
				const others = queue.clients.filter((other) => other !== first && this.compatible(first, other, time));
				const center = first.queueInfo ? first.queueInfo.rating : null;
				if (center !== null) others.sort((a, b) => Math.abs((a.queueInfo.rating ?? center) - center) - Math.abs((b.queueInfo.rating ?? center) - center));
				for (const other of others) {
					if (group.length >= queue.size) break;
					if (group.every((member) => this.compatible(member, other, time))) group.push(other);
				}
				const waited = time - first.queueInfo.since;
				if (group.length >= queue.size || (group.length >= queue.minSize && waited >= this.options.matchFillMs)) {
					this.makeMatch(queue, group, time);
					made = true;
					break;
				}
			}
		}
		if (queue.clients.length === 0) this.queues.delete(queue.key);
	}

	makeMatch(queue, group, time) {
		for (const member of group) {
			const index = queue.clients.indexOf(member);
			if (index >= 0) queue.clients.splice(index, 1);
			member.queue = null;
			queue.waits.push(time - member.queueInfo.since);
		}
		if (queue.waits.length > 20) queue.waits.splice(0, queue.waits.length - 20);
		if (queue.readyCheck) return this.offerMatch(queue, group);
		this.finishMatch(queue, group);
	}

	offerMatch(queue, group) {
		const id = randomCode(8);
		const offer = { id, queue, group, ready: new Set(), timer: null };
		this.pendingMatches.set(id, offer);
		for (const member of group) {
			member.pendingMatch = id;
			member.send({ t: 'matchFound', id, players: group.length, timeout: this.options.readyCheckMs });
		}
		offer.timer = setTimeout(() => this.cancelOffer(offer, group.filter((member) => !offer.ready.has(member)), 'timeout'), this.options.readyCheckMs);
		offer.timer.unref();
	}

	answerOffer(client, id, ready) {
		const offer = this.pendingMatches.get(id);
		if (!offer || !offer.group.includes(client)) return false;
		if (!ready) {
			this.cancelOffer(offer, [client], 'declined');
			return true;
		}
		offer.ready.add(client);
		for (const member of offer.group) member.send({ t: 'matchReady', id, ready: offer.ready.size, players: offer.group.length });
		if (offer.ready.size === offer.group.length) {
			clearTimeout(offer.timer);
			this.pendingMatches.delete(id);
			for (const member of offer.group) member.pendingMatch = null;
			this.finishMatch(offer.queue, offer.group);
		}
		return true;
	}

	cancelOffer(offer, dropped, reason) {
		if (!this.pendingMatches.has(offer.id)) return;
		clearTimeout(offer.timer);
		this.pendingMatches.delete(offer.id);
		for (const member of offer.group) {
			member.pendingMatch = null;
			const out = dropped.includes(member);
			member.send({ t: 'matchCancelled', id: offer.id, reason, requeued: !out });
			if (!out && this.clients.has(member.id) && member.socket) {
				const queue = offer.queue;
				this.joinQueue(member, queue.meta, queue.size, undefined, { minSize: queue.minSize, readyCheck: queue.readyCheck, rating: member.queueInfo.rating, since: member.queueInfo.since, front: true });
			}
		}
	}

	finishMatch(queue, group) {
		const room = this.createRoom(group[0], { maxPlayers: queue.size, meta: Object.assign({}, queue.meta), lockOnStart: true });
		for (const member of group) this.joinRoom(member, room);
		for (const member of group) member.send({ t: 'matched', room: room.full(), you: member.id });
		this.log(`match ${room.id} made for ${group.length} players`);
	}

	startMatchTimer() {
		if (this.matchTimer || this.options.matchTickMs <= 0) return;
		this.matchTimer = setInterval(() => {
			if (this.queues.size === 0) {
				clearInterval(this.matchTimer);
				this.matchTimer = null;
				return;
			}
			for (const queue of Array.from(this.queues.values())) this.matchQueue(queue);
		}, this.options.matchTickMs);
		this.matchTimer.unref();
	}

	leaveQueue(client) {
		if (client.pendingMatch) {
			const offer = this.pendingMatches.get(client.pendingMatch);
			if (offer) this.cancelOffer(offer, [client], 'left');
			client.pendingMatch = null;
		}
		const key = client.queue;
		if (!key) return false;
		client.queue = null;
		const queue = this.queues.get(key);
		if (!queue) return false;
		const index = queue.clients.indexOf(client);
		if (index >= 0) queue.clients.splice(index, 1);
		if (queue.clients.length === 0) this.queues.delete(key);
		else this.announceQueue(queue);
		return true;
	}

	canJoin(client, room, message = {}) {
		if (room.players.has(client.id)) return null;
		const spectate = message.spectate === true;
		if (spectate) {
			if (room.spectatorCount >= this.options.maxSpectators) return { code: 'room_full', message: 'No room for more spectators' };
		} else if (room.playerCount >= room.maxPlayers) return { code: 'room_full', message: 'Room is full' };
		const invited = this.validInvite(client, room);
		if (!invited && room.password !== null && room.password !== hashPassword(message.password)) return { code: 'bad_password', message: 'Wrong password' };
		if (!spectate && room.started && (room.lockOnStart || room.meta.lockOnStart === true)) return { code: 'room_started', message: 'Game already started' };
		const custom = this.hook('canJoin', client, room, message);
		if (custom) return typeof custom === 'string' ? { code: 'refused', message: custom } : custom;
		return null;
	}

	findByName(name) {
		const wanted = String(name || '').toLowerCase();
		if (!wanted) return null;
		for (const client of this.clients.values()) if (client.helloed && client.name.toLowerCase() === wanted) return client;
		return null;
	}

	findTarget(message) {
		if (message.to !== undefined && message.to !== null && message.to !== '') {
			const byId = Number.isFinite(Number(message.to)) ? this.findClient(message.to) : null;
			if (byId && byId.helloed) return byId;
			return this.findByName(message.to);
		}
		return null;
	}

	validInvite(client, room) {
		const invite = client.invites.get(room.id);
		if (!invite) return false;
		if (Date.now() > invite.expires) {
			client.invites.delete(room.id);
			return false;
		}
		return true;
	}

	clearVote(room) {
		if (room.vote && room.vote.timer) clearTimeout(room.vote.timer);
		room.vote = null;
	}

	voteCounts(vote) {
		const counts = vote.options.map(() => 0);
		for (const choice of vote.ballots.values()) if (choice >= 0 && choice < counts.length) counts[choice]++;
		return counts;
	}

	countVote(room) {
		const vote = room.vote;
		if (!vote) return;
		for (const id of Array.from(vote.ballots.keys())) if (!room.players.has(id)) vote.ballots.delete(id);
		let voters = 0;
		for (const player of room.players.values()) if (!player.spectator) voters++;
		if (voters > 0 && vote.ballots.size >= voters) this.endVote(room, 'everyone');
	}

	endVote(room, reason) {
		const vote = room.vote;
		if (!vote) return;
		const counts = this.voteCounts(vote);
		let best = -1;
		let winner = -1;
		let tie = false;
		counts.forEach((count, index) => {
			if (count > best) {
				best = count;
				winner = index;
				tie = false;
			} else if (count === best) tie = true;
		});
		if (best <= 0) winner = -1;
		else if (tie && vote.tieBreak === 'random') {
			const tied = counts.map((count, index) => (count === best ? index : -1)).filter((index) => index >= 0);
			winner = tied[Math.floor(Math.random() * tied.length)];
			tie = false;
		} else if (tie && vote.tieBreak === 'none') winner = -1;
		this.clearVote(room);
		room.broadcast({ t: 'vote_end', id: vote.id, counts, winner, tie, reason, option: winner >= 0 ? vote.options[winner] : null });
		this.hook('voteEnd', room, vote, winner, counts);
	}

	checkHeartbeats() {
		const now = Date.now();
		for (const client of this.clients.values()) {
			if (!client.socket) continue;
			if (now - client.socket.lastPong > this.options.heartbeatTimeout) client.socket.close(1001, 'Timed out');
			else client.socket.ping();
		}
	}

	joinRoom(client, room, spectate = false) {
		if (client.room === room) return;
		this.leaveQueue(client);
		this.leaveRoom(client, 'switched');
		client.spectator = spectate === true;
		room.players.set(client.id, client);
		client.room = room;
		room.broadcast({ t: 'peer_join', player: client.info() }, client);
		this.hook('join', client, room);
	}

	setHost(room, id) {
		if (room.host === id) return;
		const previous = room.host;
		room.host = id;
		room.broadcast({ t: 'host', id });
		this.hook('host', room, previous, id);
	}

	clearCountdown(room, announce = false) {
		if (room.countdownTimer) clearTimeout(room.countdownTimer);
		const active = room.countdownAt > 0;
		room.countdownTimer = null;
		room.countdownAt = 0;
		if (announce && active) room.broadcast({ t: 'countdown', at: 0, cancelled: true });
		return active;
	}

	startCountdown(room, seconds, data) {
		this.clearCountdown(room);
		const ms = Math.round(Math.max(0, Math.min(this.options.maxCountdown, seconds)) * 1000);
		room.countdownAt = Date.now() + ms;
		const payload = data === undefined ? null : data;
		room.broadcast({ t: 'countdown', at: room.countdownAt, seconds: ms / 1000, data: payload });
		room.countdownTimer = setTimeout(() => {
			room.countdownTimer = null;
			room.countdownAt = 0;
			if (!this.rooms.has(room.id)) return;
			if (this.hook('countdownEnd', room, payload) === false) return;
			room.started = true;
			room.broadcast({ t: 'start', data: payload, at: Date.now() });
		}, ms);
	}

	pickHost(room) {
		let fallback = null;
		for (const client of room.players.values()) {
			if (!client.spectator && !client.away) return client.id;
			if (fallback === null && !client.spectator) fallback = client.id;
		}
		return fallback !== null ? fallback : room.players.keys().next().value;
	}

	leaveRoom(client, reason = 'left') {
		const room = client.room;
		if (!room) return;
		room.players.delete(client.id);
		client.room = null;
		client.spectator = false;
		if (room.vote) this.countVote(room);
		if (room.players.size === 0) {
			this.clearVote(room);
			this.clearCountdown(room);
			this.rooms.delete(room.id);
			this.hook('leave', client, room, reason);
			this.hook('roomClose', room);
			return;
		}
		room.broadcast({ t: 'peer_leave', id: client.id, reason });
		if (room.host === client.id) this.setHost(room, this.pickHost(room));
		this.hook('leave', client, room, reason);
	}

	stats() {
		let online = 0;
		for (const client of this.clients.values()) if (client.helloed && !client.away) online++;
		return { name: this.options.name, version: VERSION, game: this.options.game, protocol: this.options.protocol, motd: this.options.motd, clients: online, rooms: this.rooms.size, uptime: Math.round(process.uptime()) };
	}

	publicRooms() {
		return Array.from(this.rooms.values()).filter((room) => !room.private).map((room) => room.summary());
	}

	sendJson(response, status, body) {
		const text = JSON.stringify(body);
		response.writeHead(status, {
			'Content-Type': 'application/json; charset=utf-8',
			'Content-Length': Buffer.byteLength(text),
			'Access-Control-Allow-Origin': '*',
			'Access-Control-Allow-Headers': 'Content-Type, Authorization',
			'Access-Control-Allow-Methods': 'GET, POST, OPTIONS'
		});
		response.end(text);
	}

	readBody(request, limit) {
		return new Promise((resolve, reject) => {
			let size = 0;
			const chunks = [];
			request.on('data', (chunk) => {
				size += chunk.length;
				if (size > limit) {
					reject(new Error('Body too large'));
					request.destroy();
					return;
				}
				chunks.push(chunk);
			});
			request.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
			request.on('error', reject);
		});
	}

	async onRequest(request, response) {
		const url = new URL(request.url, 'http://localhost');
		const parts = url.pathname.split('/').filter((part) => part.length > 0).map((part) => {
			try {
				return decodeURIComponent(part);
			} catch (e) {
				return part;
			}
		});

		if (request.method === 'OPTIONS') {
			this.sendJson(response, 204, {});
			return;
		}

		try {
			if (request.method === 'GET' && (parts.length === 0 || parts[0] === 'health')) {
				this.sendJson(response, 200, Object.assign({ ok: true }, this.stats()));
			} else if (this.hook('http', request, response, parts, url) === true) {
				return;
			} else if (request.method === 'GET' && parts[0] === 'rooms' && parts.length === 1) {
				this.sendJson(response, 200, { rooms: this.publicRooms() });
			} else if (request.method === 'GET' && parts[0] === 'boards' && parts.length === 1) {
				const limit = Math.max(1, Math.min(500, Number(url.searchParams.get('limit')) || 200));
				this.sendJson(response, 200, { boards: this.leaderboards.list(limit, url.searchParams.get('search') || '') });
			} else if (request.method === 'GET' && parts[0] === 'scores' && parts.length === 2) {
				const limit = Math.max(1, Math.min(100, Number(url.searchParams.get('limit')) || 10));
				const offset = Math.max(0, Number(url.searchParams.get('offset')) || 0);
				const page = this.leaderboards.page(parts[1], offset, limit);
				const player = url.searchParams.get('player');
				const body = { board: parts[1], total: page.total, offset, scores: page.scores };
				if (player) body.playerRank = this.leaderboards.rank(parts[1], player);
				this.sendJson(response, 200, body);
			} else if (request.method === 'POST' && parts[0] === 'scores' && parts.length === 2) {
				const body = JSON.parse(await this.readBody(request, 4096));
				const entry = this.leaderboards.submit(parts[1], body.name, body.score, body.data);
				if (!entry) this.sendJson(response, 400, { error: 'invalid score' });
				else this.sendJson(response, 200, { entry, rank: this.leaderboards.rank(parts[1], entry.name) });
			} else {
				this.sendJson(response, 404, { error: 'not found' });
			}
		} catch (e) {
			this.sendJson(response, 400, { error: e.message });
		}
	}

	registerDefaults() {
		this.on('hello', function (client, message) {
			if (client.helloed) return client.error('already_hello', 'Already said hello', message.r);
			const options = this.options;
			if (options.game !== null && message.game !== undefined && message.game !== options.game) {
				client.error('wrong_game', 'This server is for ' + options.game, message.r);
				return client.socket.close(4000, 'Wrong game');
			}
			if (options.protocol !== null && message.protocol !== options.protocol) {
				client.error('protocol', `The game uses protocol ${message.protocol}, this server uses ${options.protocol}. Update the game or the server.`, message.r);
				return client.socket.close(4000, 'Protocol mismatch');
			}
			const refused = this.hook('hello', client, message);
			if (refused) {
				client.error('refused', typeof refused === 'string' ? refused : 'Refused', message.r);
				return client.socket.close(4003, 'Refused');
			}
			let target = client;
			let resumed = false;
			if (typeof message.session === 'string' && message.session.length > 0) {
				const old = this.resume(client, message.session);
				if (old) {
					target = old;
					resumed = true;
				}
			}
			if (!resumed) {
				const name = cleanText(message.name, options.maxNameLength);
				client.name = this.uniqueName(name || client.name, client);
				if (isPlainObject(message.data)) client.data = message.data;
				client.session = crypto.randomBytes(18).toString('base64url');
				this.sessions.set(client.session, client);
			}
			target.helloed = true;
			if (Array.isArray(message.features) && message.features.includes('batch') && target.socket) target.socket.batching = true;
			target.send({
				t: 'welcome', r: message.r, id: target.id, name: target.name, session: target.session, resumed,
				server: options.name, version: VERSION, motd: options.motd, time: Date.now(), features: ['batch'],
				limits: { maxPlayers: options.maxPlayersPerRoom, maxSpectators: options.maxSpectators, grace: options.graceMs, maxName: options.maxNameLength, chat: options.chatHistory }
			});
			if (resumed && target.room) target.send({ t: 'joined', room: target.room.full(), you: target.id, resumed: true });
			this.hook(resumed ? 'resume' : 'welcome', target);
		});

		this.on('bye', function (client) {
			this.forget(client, 'left');
		});

		this.on('info', function (client, message) {
			client.send(Object.assign({ t: 'info', r: message.r }, this.stats()));
		});

		this.on('ping', function (client, message) {
			const rtt = Number(message.rtt);
			if (Number.isFinite(rtt) && rtt >= 0) client.ping = Math.min(99999, Math.round(rtt));
			client.send({ t: 'pong', r: message.r, time: message.time, server: Date.now() });
		});

		this.on('rename', function (client, message) {
			const name = cleanText(message.name, this.options.maxNameLength);
			if (!name) return client.error('bad_name', 'Invalid name', message.r);
			client.name = this.uniqueName(name, client);
			client.send({ t: 'renamed', r: message.r, name: client.name });
			if (client.room) client.room.broadcast({ t: 'player', id: client.id, name: client.name, data: client.data });
		});

		this.on('players', function (client, message) {
			const players = this.onlinePlayers(client, Math.min(500, Math.max(1, Number(message.limit) || 200)));
			client.send({ t: 'players', r: message.r, players, total: this.stats().clients });
		});

		this.on('list', function (client, message) {
			client.send({ t: 'rooms', r: message.r, rooms: this.publicRooms() });
		});

		this.on('create', function (client, message) {
			if (this.rooms.size >= this.options.maxRooms) return client.error('server_full', 'Too many rooms', message.r);
			this.leaveQueue(client);
			this.leaveRoom(client, 'switched');
			const room = this.createRoom(client, message);
			this.joinRoom(client, room);
			client.send({ t: 'joined', r: message.r, room: room.full(), you: client.id });
			this.log(`room ${room.id} created by ${client.name}`);
		});

		this.on('join', function (client, message) {
			const id = typeof message.id === 'string' ? message.id.toUpperCase() : '';
			const room = this.rooms.get(id);
			if (!room) return client.error('no_room', 'Room not found', message.r);
			const problem = this.canJoin(client, room, message);
			if (problem) return client.error(problem.code, problem.message, message.r);
			this.joinRoom(client, room, message.spectate === true);
			client.send({ t: 'joined', r: message.r, room: room.full(), you: client.id });
		});

		this.on('quick', function (client, message) {
			const filter = isPlainObject(message.meta) ? message.meta : {};
			const candidates = Array.from(this.rooms.values()).filter((room) => !room.private && !room.started && room.password === null && room !== client.room
				&& Object.keys(filter).every((key) => room.meta[key] === filter[key]) && this.canJoin(client, room, {}) === null);
			candidates.sort((a, b) => b.playerCount - a.playerCount);
			if (candidates.length > 0) {
				this.joinRoom(client, candidates[0]);
				client.send({ t: 'joined', r: message.r, room: candidates[0].full(), you: client.id });
				return;
			}
			if (this.rooms.size >= this.options.maxRooms) return client.error('server_full', 'Too many rooms', message.r);
			this.leaveRoom(client, 'switched');
			const room = this.createRoom(client, { name: message.name, maxPlayers: message.maxPlayers, meta: filter });
			this.joinRoom(client, room);
			client.send({ t: 'joined', r: message.r, room: room.full(), you: client.id });
		});

		this.on('queue', function (client, message) {
			const meta = isPlainObject(message.meta) ? message.meta : {};
			const size = Math.max(2, Math.min(this.options.maxPlayersPerRoom, Number(message.size) || 2));
			this.joinQueue(client, meta, size, message.r, { minSize: message.minSize, rating: message.rating, readyCheck: message.readyCheck === true });
		});

		this.on('matchReady', function (client, message) {
			if (!this.answerOffer(client, String(message.id || ''), message.ready !== false)) client.error('no_match', 'That match is gone', message.r);
		});

		this.on('unqueue', function (client, message) {
			client.send({ t: 'unqueued', r: message.r, was: this.leaveQueue(client) });
		});

		this.on('spectate', function (client, message) {
			const room = client.room;
			if (!room) return client.error('no_room', 'Join a room first', message.r);
			const want = message.value === true;
			if (want === client.spectator) return;
			if (want && room.spectatorCount >= this.options.maxSpectators) return client.error('room_full', 'No room for more spectators', message.r);
			if (!want && room.playerCount >= room.maxPlayers) return client.error('room_full', 'Room is full', message.r);
			client.spectator = want;
			room.broadcast({ t: 'player', id: client.id, name: client.name, data: client.data, spectator: client.spectator });
			if (want && room.host === client.id) this.setHost(room, this.pickHost(room));
		});

		this.on('leave', function (client, message) {
			this.leaveRoom(client, 'left');
			client.send({ t: 'left', r: message.r });
		});

		this.on('msg', function (client, message) {
			const room = client.room;
			if (!room) return client.error('no_room', 'Join a room first', message.r);
			const event = cleanText(message.event, 64);
			if (!event) return client.error('bad_event', 'Missing event name', message.r);
			const packet = { t: 'msg', from: client.id, event, data: message.data === undefined ? null : message.data };
			if (message.to !== undefined && message.to !== null) {
				const targets = Array.isArray(message.to) ? message.to : [message.to];
				const text = JSON.stringify(packet);
				for (const id of targets) {
					const target = room.players.get(Number(id));
					if (target) target.socket.send(text);
				}
			} else {
				room.broadcast(packet, message.echo === true ? undefined : client);
			}
		});

		this.on('chat', function (client, message) {
			const room = client.room;
			if (!room) return client.error('no_room', 'Join a room first', message.r);
			const text = cleanText(message.text, 300);
			if (!text) return;
			if (this.hook('chat', client, room, text) === true) return;
			const packet = { t: 'chat', from: client.id, name: client.name, text, time: Date.now() };
			room.remember(packet);
			room.broadcast(packet);
		});

		this.on('player', function (client, message) {
			if (!isPlainObject(message.data)) return client.error('bad_data', 'Player data must be an object', message.r);
			Object.assign(client.data, message.data);
			for (const key of Object.keys(message.data)) if (message.data[key] === null) delete client.data[key];
			if (client.room) client.room.broadcast({ t: 'player', id: client.id, name: client.name, data: client.data, spectator: client.spectator });
			this.hook('playerData', client, message.data);
		});

		this.on('state', function (client, message) {
			const room = client.room;
			if (!room) return client.error('no_room', 'Join a room first', message.r);
			if (room.host !== client.id) return client.error('not_host', 'Only the host can change the room state', message.r);
			const key = cleanText(message.key, 64);
			if (!key) return client.error('bad_key', 'Missing key', message.r);
			if (message.value === null || message.value === undefined) delete room.state[key];
			else room.state[key] = message.value;
			room.broadcast({ t: 'state', key, value: message.value === undefined ? null : message.value });
		});

		this.on('meta', function (client, message) {
			const room = client.room;
			if (!room || room.host !== client.id) return client.error('not_host', 'Only the host can change the room', message.r);
			if (isPlainObject(message.meta)) room.meta = message.meta;
			if (typeof message.name === 'string') room.name = cleanText(message.name, 48) || room.name;
			if (typeof message.private === 'boolean') room.private = message.private;
			if (typeof message.lockOnStart === 'boolean') room.lockOnStart = message.lockOnStart;
			if (message.maxPlayers !== undefined) room.maxPlayers = Math.max(room.playerCount, Math.min(this.options.maxPlayersPerRoom, Number(message.maxPlayers) || room.maxPlayers));
			if (message.password !== undefined) room.password = hashPassword(message.password);
			room.broadcast({ t: 'room', room: room.full() });
		});

		this.on('start', function (client, message) {
			const room = client.room;
			if (!room || room.host !== client.id) return client.error('not_host', 'Only the host can start', message.r);
			room.started = true;
			room.broadcast({ t: 'start', data: message.data === undefined ? null : message.data, at: Date.now() + (Number(message.delay) || 0) });
		});

		this.on('countdown', function (client, message) {
			const room = client.room;
			if (!room || room.host !== client.id) return client.error('not_host', 'Only the host can start a countdown', message.r);
			if (message.cancel === true) {
				this.clearCountdown(room, true);
				return client.send({ t: 'countdown_ok', r: message.r, at: 0 });
			}
			const seconds = Number(message.seconds);
			if (!Number.isFinite(seconds) || seconds < 0) return client.error('bad_countdown', 'Invalid countdown', message.r);
			if (this.hook('countdown', room, client, seconds) === true) return client.error('refused', 'Countdown refused', message.r);
			this.startCountdown(room, seconds, message.data);
			client.send({ t: 'countdown_ok', r: message.r, at: room.countdownAt });
		});

		this.on('react', function (client, message) {
			const room = client.room;
			if (!room) return client.error('no_room', 'Join a room first', message.r);
			const emote = cleanText(message.emote, 32);
			if (!emote) return client.error('bad_emote', 'Missing emote', message.r);
			const now = Date.now();
			client.reactions = client.reactions.filter((time) => now - time < this.options.reactionWindowMs);
			if (client.reactions.length >= this.options.reactionLimit) return client.error('slow_down', 'Too many reactions', message.r);
			if (this.hook('react', client, room, emote) === true) return;
			client.reactions.push(now);
			room.broadcast({ t: 'react', from: client.id, name: client.name, emote, time: now });
		});

		this.on('stop', function (client, message) {
			const room = client.room;
			if (!room || room.host !== client.id) return client.error('not_host', 'Only the host can stop', message.r);
			room.started = false;
			this.clearCountdown(room, true);
			room.broadcast({ t: 'stop', data: message.data === undefined ? null : message.data });
		});

		this.on('whisper', function (client, message) {
			const target = this.findTarget(message);
			if (!target || target === client) return client.error('no_player', 'Player not found', message.r);
			const text = cleanText(message.text, 300);
			if (!text) return client.error('bad_text', 'Empty message', message.r);
			const now = Date.now();
			client.whispers = client.whispers.filter((time) => now - time < 10000);
			if (client.whispers.length >= this.options.whisperLimit) return client.error('slow_down', 'Too many private messages', message.r);
			if (this.hook('whisper', client, target, text) === true) return client.error('refused', 'Message refused', message.r);
			client.whispers.push(now);
			if (!target.blocked.has(client.id)) target.send({ t: 'whisper', from: client.id, name: client.name, text, time: now });
			client.send({ t: 'whisper_ok', r: message.r, to: target.id, name: target.name, time: now });
		});

		this.on('invite', function (client, message) {
			const room = client.room;
			if (!room) return client.error('no_room', 'Join a room first', message.r);
			const target = this.findTarget(message);
			if (!target || target === client) return client.error('no_player', 'Player not found', message.r);
			if (target.room === room) return client.error('already_here', 'That player is already in the room', message.r);
			if (this.hook('invite', client, target, room) === true) return client.error('refused', 'Invite refused', message.r);
			const expires = Date.now() + this.options.inviteMs;
			target.invites.set(room.id, { from: client.id, expires });
			if (!target.blocked.has(client.id)) target.send({ t: 'invite', from: client.id, name: client.name, room: room.summary(), expires });
			client.send({ t: 'invite_ok', r: message.r, to: target.id, name: target.name, expires });
		});

		this.on('accept', function (client, message) {
			const id = typeof message.room === 'string' ? message.room.toUpperCase() : '';
			const room = this.rooms.get(id);
			if (!room || !this.validInvite(client, room)) return client.error('no_invite', 'The invite expired', message.r);
			const problem = this.canJoin(client, room, message);
			if (problem) return client.error(problem.code, problem.message, message.r);
			const invite = client.invites.get(room.id);
			client.invites.delete(room.id);
			this.leaveQueue(client);
			this.joinRoom(client, room, message.spectate === true);
			client.send({ t: 'joined', r: message.r, room: room.full(), you: client.id });
			const inviter = this.findClient(invite.from);
			if (inviter) inviter.send({ t: 'invite_answer', id: client.id, name: client.name, room: room.id, accepted: true });
		});

		this.on('decline', function (client, message) {
			const id = typeof message.room === 'string' ? message.room.toUpperCase() : '';
			const invite = client.invites.get(id);
			client.invites.delete(id);
			if (invite) {
				const inviter = this.findClient(invite.from);
				if (inviter) inviter.send({ t: 'invite_answer', id: client.id, name: client.name, room: id, accepted: false });
			}
			client.send({ t: 'decline_ok', r: message.r });
		});

		this.on('block', function (client, message) {
			const target = this.findTarget(message);
			if (!target) return client.error('no_player', 'Player not found', message.r);
			if (message.unblock === true) client.blocked.delete(target.id);
			else client.blocked.add(target.id);
			client.send({ t: 'block_ok', r: message.r, id: target.id, blocked: client.blocked.has(target.id) });
		});

		this.on('vote', function (client, message) {
			const room = client.room;
			if (!room || room.host !== client.id) return client.error('not_host', 'Only the host can start a vote', message.r);
			if (message.cancel === true) {
				if (room.vote) {
					const id = room.vote.id;
					this.clearVote(room);
					room.broadcast({ t: 'vote_end', id, counts: [], winner: -1, tie: false, reason: 'cancelled', option: null });
				}
				return client.send({ t: 'vote_ok', r: message.r, id: null });
			}
			const options = Array.isArray(message.options) ? message.options.slice(0, 16).map((option) => (typeof option === 'string' ? cleanText(option, 64) : option)) : [];
			if (options.length < 2) return client.error('bad_vote', 'A vote needs two options or more', message.r);
			const seconds = Math.max(3, Math.min(300, Number(message.seconds) || 20));
			this.clearVote(room);
			const vote = {
				id: randomCode(8),
				question: cleanText(message.question, 120),
				options,
				ballots: new Map(),
				endsAt: Date.now() + seconds * 1000,
				anonymous: message.anonymous !== false,
				tieBreak: ['random', 'none', 'first'].includes(message.tieBreak) ? message.tieBreak : 'random',
				timer: null
			};
			vote.timer = setTimeout(() => this.endVote(room, 'time'), seconds * 1000);
			room.vote = vote;
			room.broadcast({ t: 'vote_start', id: vote.id, question: vote.question, options: vote.options, endsAt: vote.endsAt, from: client.id });
			client.send({ t: 'vote_ok', r: message.r, id: vote.id });
		});

		this.on('ballot', function (client, message) {
			const room = client.room;
			const vote = room ? room.vote : null;
			if (!vote || (message.id !== undefined && message.id !== vote.id)) return client.error('no_vote', 'There is no vote right now', message.r);
			if (client.spectator) return client.error('spectator', 'Spectators cannot vote', message.r);
			const choice = Number(message.option);
			if (!Number.isInteger(choice) || choice < -1 || choice >= vote.options.length) return client.error('bad_option', 'Invalid option', message.r);
			if (choice === -1) vote.ballots.delete(client.id);
			else vote.ballots.set(client.id, choice);
			const update = { t: 'vote_update', id: vote.id, counts: this.voteCounts(vote) };
			if (!vote.anonymous) update.ballots = Object.fromEntries(vote.ballots);
			room.broadcast(update);
			client.send({ t: 'ballot_ok', r: message.r, option: choice });
			this.countVote(room);
		});

		this.on('kick', function (client, message) {
			const room = client.room;
			if (!room || room.host !== client.id) return client.error('not_host', 'Only the host can kick', message.r);
			const target = room.players.get(Number(message.id));
			if (!target || target === client) return client.error('no_player', 'Player not found', message.r);
			const reason = cleanText(message.reason, 120);
			this.hook('kick', room, client, target, reason);
			this.leaveRoom(target, 'kicked');
			target.send({ t: 'kicked', reason, room: room.id });
		});

		this.on('host', function (client, message) {
			const room = client.room;
			if (!room || room.host !== client.id) return client.error('not_host', 'Only the host can pass the host', message.r);
			const target = room.players.get(Number(message.id));
			if (!target) return client.error('no_player', 'Player not found', message.r);
			this.setHost(room, target.id);
		});

		this.on('score', function (client, message) {
			const entry = this.leaderboards.submit(message.board, client.name, message.score, message.data);
			if (!entry) return client.error('bad_score', 'Invalid score', message.r);
			client.send({ t: 'score', r: message.r, board: message.board, entry, rank: this.leaderboards.rank(message.board, client.name) });
		});

		this.on('scores', function (client, message) {
			const limit = Math.max(1, Math.min(100, Number(message.limit) || 10));
			client.send({ t: 'scores', r: message.r, board: message.board, scores: this.leaderboards.top(message.board, limit) });
		});
	}
}

function createServer(options) {
	return new NetworkServer(options);
}

module.exports = { createServer, NetworkServer, Room, Client, VERSION, randomCode, cleanText, hashPassword, isPlainObject };
