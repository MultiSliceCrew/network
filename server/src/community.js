'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const CODE_CHARS = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const DEFAULTS = {
	file: null,
	discordClientId: '',
	discordApi: 'https://discord.com/api/v10',
	activeMs: 75000,
	sessionMs: 30 * 24 * 60 * 60 * 1000,
	maxFriends: 200,
	maxPending: 50,
	maxVisitors: 20000,
	rateLimit: 2,
	rateBurst: 30,
	fetch: null
};

function now() {
	return Date.now();
}

function randomToken(bytes = 24) {
	return crypto.randomBytes(bytes).toString('base64url');
}

function friendCode() {
	const bytes = crypto.randomBytes(8);
	let code = '';
	for (let i = 0; i < 8; i++) code += CODE_CHARS[bytes[i] % CODE_CHARS.length];
	return `MS-${code.slice(0, 4)}-${code.slice(4)}`;
}

function cleanVisitor(value) {
	return typeof value === 'string' && /^[A-Za-z0-9_-]{8,64}$/.test(value) ? value : null;
}

function normalizeCode(value) {
	const raw = String(value || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
	const body = raw.startsWith('MS') ? raw.slice(2) : raw;
	return body.length === 8 ? `MS-${body.slice(0, 4)}-${body.slice(4)}` : null;
}

class HttpError extends Error {
	constructor(status, code, message) {
		super(message);
		this.status = status;
		this.code = code;
	}
}

class Community {
	constructor(options = {}) {
		this.options = Object.assign({}, DEFAULTS, options);
		this.fetch = this.options.fetch || globalThis.fetch;
		this.users = new Map();
		this.sessions = new Map();
		this.codes = new Map();
		this.visitors = new Map();
		this.buckets = new Map();
		this.dirty = false;
		this.timer = null;
		this.load();
	}

	attach(server) {
		this.server = server;
		const originalClose = server.close.bind(server);
		server.close = () => {
			this.save(true);
			return originalClose();
		};
	}

	load() {
		const file = this.options.file;
		if (!file || !fs.existsSync(file)) return;
		try {
			const data = JSON.parse(fs.readFileSync(file, 'utf8'));
			for (const user of data.users || []) {
				user.friends = new Set(user.friends || []);
				user.incoming = new Set(user.incoming || []);
				user.outgoing = new Set(user.outgoing || []);
				this.users.set(user.id, user);
				this.codes.set(user.code, user.id);
			}
			for (const session of data.sessions || []) if (session.expires > now() && this.users.has(session.user)) this.sessions.set(session.token, session);
		} catch (e) {
			console.error('[network] could not read the community data', e.message);
		}
	}

	save(force = false) {
		const file = this.options.file;
		if (!file || (!this.dirty && !force)) return;
		this.dirty = false;
		const data = {
			users: Array.from(this.users.values(), (user) => Object.assign({}, user, {
				friends: Array.from(user.friends),
				incoming: Array.from(user.incoming),
				outgoing: Array.from(user.outgoing)
			})),
			sessions: Array.from(this.sessions.values()).filter((session) => session.expires > now())
		};
		fs.mkdirSync(path.dirname(path.resolve(file)), { recursive: true });
		const temp = file + '.tmp';
		fs.writeFileSync(temp, JSON.stringify(data));
		fs.renameSync(temp, file);
	}

	scheduleSave() {
		this.dirty = true;
		if (!this.options.file || this.timer) return;
		this.timer = setTimeout(() => {
			this.timer = null;
			this.save();
		}, 2000);
		this.timer.unref();
	}

	http(request, response, parts) {
		if (parts[0] !== 'community') return undefined;
		this.handle(request, response, parts.slice(1)).catch((error) => {
			const status = error instanceof HttpError ? error.status : 500;
			if (status === 500) console.error('[network] community error', error);
			this.send(response, status, { error: error instanceof HttpError ? error.code : 'server_error', message: status === 500 ? 'Something went wrong' : error.message });
		});
		return true;
	}

	send(response, status, body) {
		if (response.headersSent) return;
		const text = JSON.stringify(body);
		response.writeHead(status, {
			'Content-Type': 'application/json; charset=utf-8',
			'Content-Length': Buffer.byteLength(text),
			'Cache-Control': 'no-store',
			'Access-Control-Allow-Origin': '*',
			'Access-Control-Allow-Headers': 'Content-Type, Authorization',
			'Access-Control-Allow-Methods': 'GET, POST, OPTIONS'
		});
		response.end(text);
	}

	async body(request) {
		if (!this.server) return {};
		const text = await this.server.readBody(request, 4096);
		if (!text) return {};
		try {
			const data = JSON.parse(text);
			return data !== null && typeof data === 'object' ? data : {};
		} catch (e) {
			throw new HttpError(400, 'bad_json', 'The body is not JSON');
		}
	}

	limit(request) {
		const key = (request.headers['x-forwarded-for'] || request.socket.remoteAddress || '').split(',')[0].trim();
		const time = now();
		let bucket = this.buckets.get(key);
		if (!bucket) {
			bucket = { tokens: this.options.rateBurst, last: time };
			this.buckets.set(key, bucket);
			if (this.buckets.size > 50000) this.buckets.clear();
		}
		bucket.tokens = Math.min(this.options.rateBurst, bucket.tokens + ((time - bucket.last) / 1000) * this.options.rateLimit);
		bucket.last = time;
		if (bucket.tokens < 1) throw new HttpError(429, 'rate_limited', 'Too many requests, slow down');
		bucket.tokens -= 1;
	}

	sessionOf(request, required = true) {
		const header = request.headers.authorization || '';
		const token = header.startsWith('Bearer ') ? header.slice(7).trim() : '';
		const session = token ? this.sessions.get(token) : null;
		if (session && session.expires > now()) {
			const user = this.users.get(session.user);
			if (user) return { session, user };
		}
		if (session) this.sessions.delete(token);
		if (required) throw new HttpError(401, 'not_logged_in', 'Log in with Discord first');
		return null;
	}

	async handle(request, response, parts) {
		if (request.method === 'OPTIONS') return this.send(response, 204, {});
		const route = `${request.method} ${parts.join('/')}`;
		if (route !== 'GET stats') this.limit(request);

		switch (route) {
			case 'GET stats':
				return this.send(response, 200, this.stats());
			case 'POST ping':
				return this.send(response, 200, this.ping(request, await this.body(request)));
			case 'POST login':
				return this.send(response, 200, await this.login(await this.body(request)));
			case 'POST logout': {
				const auth = this.sessionOf(request, false);
				if (auth) {
					this.sessions.delete(auth.session.token);
					this.scheduleSave();
				}
				return this.send(response, 200, { ok: true });
			}
			case 'GET me': {
				const { user } = this.sessionOf(request);
				this.touch(user);
				return this.send(response, 200, { me: this.profile(user, true) });
			}
			case 'GET friends': {
				const { user } = this.sessionOf(request);
				this.touch(user);
				return this.send(response, 200, this.friendsOf(user));
			}
			case 'POST friends/request': {
				const { user } = this.sessionOf(request);
				return this.send(response, 200, this.request(user, await this.body(request)));
			}
			case 'POST friends/accept':
			case 'POST friends/decline':
			case 'POST friends/cancel':
			case 'POST friends/remove': {
				const { user } = this.sessionOf(request);
				const body = await this.body(request);
				return this.send(response, 200, this.change(user, parts[1], String(body.id || '')));
			}
			default:
				throw new HttpError(404, 'not_found', 'Unknown community route');
		}
	}

	async verifyDiscord(token) {
		if (typeof token !== 'string' || token.length < 10 || token.length > 200) throw new HttpError(400, 'bad_token', 'Missing Discord token');
		if (typeof this.fetch !== 'function') throw new HttpError(500, 'no_fetch', 'The server cannot reach Discord');
		const result = await this.fetch(`${this.options.discordApi}/oauth2/@me`, { headers: { Authorization: `Bearer ${token}` } });
		if (result.status === 401) throw new HttpError(401, 'bad_token', 'Discord did not accept the login');
		if (!result.ok) throw new HttpError(502, 'discord_error', `Discord answered ${result.status}`);
		const data = await result.json();
		const application = data && data.application ? String(data.application.id) : '';
		if (this.options.discordClientId && application !== this.options.discordClientId) throw new HttpError(403, 'wrong_app', 'The login came from another app');
		const scopes = Array.isArray(data.scopes) ? data.scopes : [];
		if (!scopes.includes('identify') || !data.user || !data.user.id) throw new HttpError(403, 'no_identify', 'The login has no identify scope');
		return data.user;
	}

	async login(body) {
		const discord = await this.verifyDiscord(body.token);
		const id = String(discord.id);
		let user = this.users.get(id);
		if (!user) {
			let code = friendCode();
			while (this.codes.has(code)) code = friendCode();
			user = { id, code, joined: now(), lastSeen: 0, friends: new Set(), incoming: new Set(), outgoing: new Set() };
			this.users.set(id, user);
			this.codes.set(code, id);
		}
		user.username = String(discord.username || '').slice(0, 40);
		user.globalName = discord.global_name ? String(discord.global_name).slice(0, 40) : '';
		user.avatar = discord.avatar ? String(discord.avatar).slice(0, 80) : '';
		user.lastSeen = now();
		const token = randomToken();
		this.sessions.set(token, { token, user: id, expires: now() + this.options.sessionMs });
		this.scheduleSave();
		return { session: token, expires: now() + this.options.sessionMs, me: this.profile(user, true) };
	}

	touch(user) {
		user.lastSeen = now();
	}

	ping(request, body) {
		const auth = this.sessionOf(request, false);
		const visitor = cleanVisitor(body.visitor);
		const time = now();
		if (visitor) {
			if (!this.visitors.has(visitor) && this.visitors.size >= this.options.maxVisitors) this.prune(true);
			this.visitors.set(visitor, { seen: time, user: auth ? auth.user.id : null });
		}
		if (auth) this.touch(auth.user);
		const result = this.stats();
		if (auth) result.friendsOnline = Array.from(auth.user.friends).filter((id) => this.isOnline(this.users.get(id))).length;
		return result;
	}

	prune(force = false) {
		const limit = now() - this.options.activeMs;
		for (const [id, visitor] of this.visitors) if (visitor.seen < limit) this.visitors.delete(id);
		if (force && this.visitors.size >= this.options.maxVisitors) {
			const oldest = Array.from(this.visitors.entries()).sort((a, b) => a[1].seen - b[1].seen).slice(0, Math.ceil(this.options.maxVisitors / 10));
			for (const [id] of oldest) this.visitors.delete(id);
		}
		for (const [token, session] of this.sessions) if (session.expires <= now()) this.sessions.delete(token);
	}

	isOnline(user) {
		return Boolean(user) && now() - user.lastSeen < this.options.activeMs;
	}

	stats() {
		this.prune();
		const loggedIn = new Set();
		for (const visitor of this.visitors.values()) if (visitor.user) loggedIn.add(visitor.user);
		for (const user of this.users.values()) if (this.isOnline(user)) loggedIn.add(user.id);
		const online = Math.max(this.visitors.size, loggedIn.size);
		return { online, loggedIn: loggedIn.size, members: this.users.size, time: now() };
	}

	profile(user, mine = false) {
		const result = {
			id: user.id,
			username: user.username || '',
			globalName: user.globalName || '',
			avatar: user.avatar || '',
			online: this.isOnline(user),
			lastSeen: user.lastSeen || 0
		};
		if (mine) result.code = user.code;
		return result;
	}

	friendsOf(user) {
		const list = (ids) => Array.from(ids, (id) => this.users.get(id)).filter(Boolean).map((other) => this.profile(other));
		const friends = list(user.friends).sort((a, b) => Number(b.online) - Number(a.online) || (a.globalName || a.username).localeCompare(b.globalName || b.username));
		return { me: this.profile(user, true), friends, incoming: list(user.incoming), outgoing: list(user.outgoing) };
	}

	findTarget(body) {
		const code = normalizeCode(body.code);
		if (code) return this.users.get(this.codes.get(code)) || null;
		const name = String(body.username || '').trim().replace(/^@/, '').toLowerCase();
		if (!name) return null;
		for (const user of this.users.values()) if ((user.username || '').toLowerCase() === name) return user;
		return null;
	}

	request(user, body) {
		const target = this.findTarget(body);
		if (!target) throw new HttpError(404, 'not_found', 'Nobody with that name or code has logged in on the site yet');
		if (target.id === user.id) throw new HttpError(400, 'self', 'That is you');
		if (user.friends.has(target.id)) throw new HttpError(409, 'already_friends', 'You are already friends');
		if (user.incoming.has(target.id)) return this.change(user, 'accept', target.id);
		if (user.outgoing.has(target.id)) throw new HttpError(409, 'already_sent', 'You already sent a request');
		if (user.friends.size >= this.options.maxFriends || target.friends.size >= this.options.maxFriends) throw new HttpError(409, 'too_many', 'Friend list is full');
		if (user.outgoing.size >= this.options.maxPending || target.incoming.size >= this.options.maxPending) throw new HttpError(409, 'too_many', 'Too many pending requests');
		user.outgoing.add(target.id);
		target.incoming.add(user.id);
		this.scheduleSave();
		return Object.assign({ sent: this.profile(target) }, this.friendsOf(user));
	}

	change(user, action, id) {
		const other = this.users.get(id);
		if (!other) throw new HttpError(404, 'not_found', 'Unknown user');
		switch (action) {
			case 'accept':
				if (!user.incoming.has(id)) throw new HttpError(404, 'no_request', 'There is no request from them');
				if (user.friends.size >= this.options.maxFriends || other.friends.size >= this.options.maxFriends) throw new HttpError(409, 'too_many', 'Friend list is full');
				user.incoming.delete(id);
				other.outgoing.delete(user.id);
				user.friends.add(id);
				other.friends.add(user.id);
				break;
			case 'decline':
				user.incoming.delete(id);
				other.outgoing.delete(user.id);
				break;
			case 'cancel':
				user.outgoing.delete(id);
				other.incoming.delete(user.id);
				break;
			case 'remove':
				user.friends.delete(id);
				other.friends.delete(user.id);
				break;
			default:
				throw new HttpError(404, 'not_found', 'Unknown action');
		}
		this.scheduleSave();
		return this.friendsOf(user);
	}
}

module.exports = { Community, friendCode, normalizeCode };
