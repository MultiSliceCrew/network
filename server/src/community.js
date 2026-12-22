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
	inboxSize: 100,
	sweepMs: 10000,
	keepAliveMs: 25000,
	maxStreams: 2000,
	recentPlays: 10,
	saveDir: null,
	discordClientSecret: '',
	publicUrl: '',
	authMs: 10 * 60 * 1000,
	maxPendingAuth: 10000,
	maxSaveBytes: 4 * 1024 * 1024,
	fetch: null
};

const STATES = new Set(['online', 'menus', 'playing', 'editing', 'site', 'away']);

function cleanLine(value, max) {
	return typeof value === 'string' ? value.replace(/[\u0000-\u001f\u007f]/g, '').trim().slice(0, max) : '';
}

function cleanRoom(value) {
	return typeof value === 'string' && /^[A-Za-z0-9]{4,8}$/.test(value) ? value.toUpperCase() : null;
}

function boardName(song, difficulty) {
	const part = (value) => String(value || '').toLowerCase().trim().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
	const name = [part(song), part(difficulty)].filter((value) => value.length > 0).join(':');
	return name.length > 0 ? name.slice(0, 64) : null;
}

function now() {
	return Date.now();
}

function emptyStats() {
	return { plays: 0, clears: 0, fullCombos: 0, playSeconds: 0, totalScore: 0, best: {}, recent: [] };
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
		this.inboxes = new Map();
		this.streams = new Map();
		this.sockets = new Map();
		this.shownOnline = new Set();
		this.cloudSaves = new Map();
		this.pendingAuth = new Map();
		this.sweeper = setInterval(() => this.sweep(), this.options.sweepMs);
		this.sweeper.unref();
		this.load();
	}

	attach(server) {
		this.server = server;
		const originalClose = server.close.bind(server);
		server.close = () => {
			clearInterval(this.sweeper);
			for (const set of this.streams.values()) for (const stream of set) this.endStream(stream);
			this.streams.clear();
			this.save(true);
			return originalClose();
		};
		server.on('presence', (client, message) => {
			const user = client.communityUser ? this.users.get(client.communityUser) : null;
			if (!user) return client.error('not_logged_in', 'Log in with Discord first', message.r);
			client.send({ t: 'presence', r: message.r, status: this.setPresence(user, message) });
		});
		server.on('community', (client, message) => {
			const user = client.communityUser ? this.users.get(client.communityUser) : null;
			if (!user) return client.error('not_logged_in', 'Log in with Discord first', message.r);
			client.send({ t: 'community', r: message.r, events: this.eventsSince(user.id, Number(message.since) || 0), seq: this.inbox(user.id).seq });
		});
	}

	hello(client, message) {
		if (typeof message.community === 'string' && message.community.length > 0) client.communityToken = message.community.slice(0, 200);
		return undefined;
	}

	welcome(client) {
		this.bindSocket(client);
		return undefined;
	}

	resume(client) {
		this.bindSocket(client);
		return undefined;
	}

	disconnect(client) {
		const id = client.communityUser;
		if (!id) return undefined;
		const set = this.sockets.get(id);
		if (set) {
			set.delete(client);
			if (set.size === 0) this.sockets.delete(id);
		}
		return undefined;
	}

	bindSocket(client) {
		const token = client.communityToken;
		if (!token || client.communityUser) return;
		const session = this.sessions.get(token);
		const user = session && session.expires > now() ? this.users.get(session.user) : null;
		if (!user) {
			client.send({ t: 'community', events: [{ seq: 0, type: 'unbound', at: now(), reason: 'not_logged_in' }] });
			return;
		}
		client.communityUser = user.id;
		let set = this.sockets.get(user.id);
		if (!set) this.sockets.set(user.id, set = new Set());
		set.add(client);
		if (!user.status || user.status.state === 'site') this.setPresence(user, { state: 'online' }, false);
		this.touch(user);
		client.send({ t: 'community', events: [{ seq: this.inbox(user.id).seq, type: 'bound', at: now(), me: this.profile(user, user) }] });
	}

	load() {
		const file = this.options.file;
		if (!file || !fs.existsSync(file)) return;
		try {
			const data = JSON.parse(fs.readFileSync(file, 'utf8'));
			for (const user of data.users || []) {
				user.settings = Object.assign({ appearOffline: false, publicProfile: true }, user.settings || {});
				user.stats = Object.assign(emptyStats(), user.stats || {});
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
			this.send(response, status, Object.assign({ error: error instanceof HttpError ? error.code : 'server_error', message: status === 500 ? 'Something went wrong' : error.message }, error.info ? { info: error.info } : {}));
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

	async body(request, limit = 4096) {
		if (!this.server) return {};
		let text;
		try {
			text = await this.server.readBody(request, limit);
		} catch (e) {
			throw new HttpError(413, 'too_large', 'The body is too large');
		}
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
		if (request.method === 'GET' && parts[0] === 'profile' && parts.length === 2) {
			this.limit(request);
			const viewer = this.sessionOf(request, false);
			return this.send(response, 200, this.publicProfile(parts[1], viewer ? viewer.user : null));
		}
		if (request.method === 'GET' && parts[0] === 'events' && parts[1] === 'stream' && parts.length === 2) return this.openStream(request, response);
		if (request.method === 'GET' && parts[0] === 'auth' && parts.length === 2) {
			this.limit(request);
			return this.browserAuth(request, response, parts[1]);
		}
		const route = `${request.method} ${parts.join('/')}`;
		if (route !== 'GET stats') this.limit(request);

		switch (route) {
			case 'GET events': {
				const { user } = this.sessionOf(request);
				this.touch(user);
				const url = new URL(request.url, 'http://localhost');
				return this.send(response, 200, { seq: this.inbox(user.id).seq, events: this.eventsSince(user.id, Number(url.searchParams.get('since')) || 0) });
			}
			case 'POST presence': {
				const { user } = this.sessionOf(request);
				return this.send(response, 200, { status: this.setPresence(user, await this.body(request)) });
			}
			case 'POST profile': {
				const { user } = this.sessionOf(request);
				return this.send(response, 200, { me: this.updateProfile(user, await this.body(request)) });
			}
			case 'POST play': {
				const { user } = this.sessionOf(request);
				return this.send(response, 200, this.recordPlay(user, await this.body(request)));
			}
			case 'GET info':
				return this.send(response, 200, { discordLogin: true, browserLogin: this.browserLoginReady(), persistent: true, maxSaveBytes: this.options.maxSaveBytes });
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
				return this.send(response, 200, { me: this.profile(user, user), stats: this.statsOf(user) });
			}
			case 'GET save/info': {
				const { user } = this.sessionOf(request);
				return this.send(response, 200, this.saveInfo(user));
			}
			case 'GET save': {
				const { user } = this.sessionOf(request);
				return this.send(response, 200, this.readSave(user));
			}
			case 'POST save': {
				const { user } = this.sessionOf(request);
				return this.send(response, 200, this.writeSave(user, await this.body(request, this.options.maxSaveBytes + 4096)));
			}
			case 'POST save/delete': {
				const { user } = this.sessionOf(request);
				return this.send(response, 200, this.deleteSave(user));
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

	redirectUri() {
		const base = String(this.options.publicUrl || '').replace(/\/+$/, '');
		return `${base}/community/auth/callback`;
	}

	browserLoginReady() {
		return Boolean(this.options.discordClientId && this.options.discordClientSecret && this.options.publicUrl);
	}

	cleanAuth() {
		const time = now();
		for (const [state, entry] of this.pendingAuth) if (entry.expires < time) this.pendingAuth.delete(state);
	}

	async browserAuth(request, response, step) {
		const url = new URL(request.url, 'http://localhost');
		const state = url.searchParams.get('state') || '';
		if (!/^[A-Za-z0-9_-]{16,64}$/.test(state)) throw new HttpError(400, 'bad_state', 'Missing login state');
		this.cleanAuth();
		switch (step) {
			case 'start': {
				if (!this.browserLoginReady()) throw new HttpError(503, 'no_browser_login', 'This server cannot log in with the browser');
				if (!this.pendingAuth.has(state)) {
					if (this.pendingAuth.size >= this.options.maxPendingAuth) throw new HttpError(503, 'busy', 'Too many logins, try again later');
					this.pendingAuth.set(state, { expires: now() + this.options.authMs, result: null, error: null });
				}
				const target = new URL('https://discord.com/oauth2/authorize');
				target.searchParams.set('client_id', this.options.discordClientId);
				target.searchParams.set('response_type', 'code');
				target.searchParams.set('scope', 'identify');
				target.searchParams.set('redirect_uri', this.redirectUri());
				target.searchParams.set('state', state);
				response.writeHead(302, { Location: target.toString(), 'Cache-Control': 'no-store' });
				return response.end();
			}
			case 'callback': {
				const entry = this.pendingAuth.get(state);
				if (!entry) return this.page(response, 400, 'This login expired. Go back to the game and try again.');
				const code = url.searchParams.get('code');
				if (!code) {
					entry.error = 'Discord login was cancelled';
					return this.page(response, 200, 'The login was cancelled. You can go back to the game.');
				}
				try {
					const token = await this.exchangeCode(code);
					entry.result = await this.login({ token });
					return this.page(response, 200, 'You are logged in. You can go back to the game.');
				} catch (e) {
					entry.error = e instanceof HttpError ? e.message : 'Discord login failed';
					return this.page(response, 200, 'The login failed. Go back to the game and try again.');
				}
			}
			case 'poll': {
				const entry = this.pendingAuth.get(state);
				if (!entry) throw new HttpError(404, 'no_login', 'This login expired');
				if (entry.error) {
					this.pendingAuth.delete(state);
					throw new HttpError(401, 'login_failed', entry.error);
				}
				if (!entry.result) return this.send(response, 200, { done: false });
				this.pendingAuth.delete(state);
				return this.send(response, 200, Object.assign({ done: true }, entry.result));
			}
			default:
				throw new HttpError(404, 'not_found', 'Unknown community route');
		}
	}

	async exchangeCode(code) {
		if (typeof this.fetch !== 'function') throw new HttpError(500, 'no_fetch', 'The server cannot reach Discord');
		const form = new URLSearchParams({
			client_id: this.options.discordClientId,
			client_secret: this.options.discordClientSecret,
			grant_type: 'authorization_code',
			code: String(code).slice(0, 200),
			redirect_uri: this.redirectUri()
		});
		const result = await this.fetch(`${this.options.discordApi}/oauth2/token`, {
			method: 'POST',
			headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
			body: form.toString()
		});
		if (!result.ok) throw new HttpError(401, 'bad_code', 'Discord did not accept the login');
		const data = await result.json();
		if (!data || typeof data.access_token !== 'string') throw new HttpError(502, 'discord_error', 'Discord sent no token');
		return data.access_token;
	}

	page(response, status, message) {
		const text = `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>MultiSlice</title><body style="font-family:sans-serif;background:#1b1b2f;color:#fff;display:flex;align-items:center;justify-content:center;height:100vh;margin:0"><p style="font-size:1.3em;text-align:center;padding:1em">${message}</p>`;
		response.writeHead(status, { 'Content-Type': 'text/html; charset=utf-8', 'Content-Length': Buffer.byteLength(text), 'Cache-Control': 'no-store' });
		response.end(text);
	}

	saveDirectory() {
		if (this.options.saveDir) return this.options.saveDir;
		if (this.options.file) return this.options.file.replace(/\.json$/i, '') + '.saves';
		return null;
	}

	saveFile(user) {
		const dir = this.saveDirectory();
		return dir ? path.join(dir, `${user.id.replace(/[^0-9A-Za-z_-]/g, '')}.save`) : null;
	}

	saveInfo(user) {
		const info = user.cloudSave;
		if (!info) return { exists: false, revision: 0, updatedAt: 0, size: 0, hash: '' };
		return { exists: true, revision: info.revision, updatedAt: info.updatedAt, size: info.size, hash: info.hash, device: info.device || '' };
	}

	readSave(user) {
		const info = this.saveInfo(user);
		if (!info.exists) throw new HttpError(404, 'no_save', 'There is no cloud save yet');
		let data = this.cloudSaves.get(user.id);
		if (data === undefined) {
			const file = this.saveFile(user);
			if (!file || !fs.existsSync(file)) throw new HttpError(404, 'no_save', 'There is no cloud save yet');
			data = fs.readFileSync(file, 'utf8');
		}
		return Object.assign(info, { data });
	}

	writeSave(user, body) {
		if (typeof body.data !== 'string' || body.data.length === 0) throw new HttpError(400, 'bad_save', 'The save is missing');
		const size = Buffer.byteLength(body.data);
		if (size > this.options.maxSaveBytes) throw new HttpError(413, 'too_large', 'The save is too large');
		const current = this.saveInfo(user);
		const base = Number(body.revision);
		if (body.force !== true && current.exists && base !== current.revision) {
			throw Object.assign(new HttpError(409, 'conflict', 'The cloud save changed on another device'), { info: current });
		}
		const hash = crypto.createHash('sha256').update(body.data).digest('hex');
		if (current.exists && hash === current.hash) return current;
		const file = this.saveFile(user);
		if (file) {
			fs.mkdirSync(path.dirname(file), { recursive: true });
			fs.writeFileSync(file + '.tmp', body.data);
			fs.renameSync(file + '.tmp', file);
			this.cloudSaves.delete(user.id);
		} else {
			this.cloudSaves.set(user.id, body.data);
		}
		user.cloudSave = { revision: current.revision + 1, updatedAt: now(), size, hash, device: cleanLine(body.device, 40) };
		this.scheduleSave();
		return this.saveInfo(user);
	}

	deleteSave(user) {
		const file = this.saveFile(user);
		if (file && fs.existsSync(file)) fs.unlinkSync(file);
		this.cloudSaves.delete(user.id);
		const revision = user.cloudSave ? user.cloudSave.revision : 0;
		user.cloudSave = null;
		this.scheduleSave();
		return { exists: false, revision, updatedAt: 0, size: 0, hash: '' };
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
			user = { id, code, joined: now(), lastSeen: 0, bio: '', status: null, settings: { appearOffline: false, publicProfile: true }, stats: emptyStats(), friends: new Set(), incoming: new Set(), outgoing: new Set() };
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
		this.checkOnline(user);
		return { session: token, expires: now() + this.options.sessionMs, me: this.profile(user, user) };
	}

	touch(user) {
		user.lastSeen = now();
		this.checkOnline(user);
	}

	visibleOnline(user) {
		return this.isOnline(user) && !user.settings.appearOffline;
	}

	checkOnline(user) {
		const visible = this.visibleOnline(user);
		const shown = this.shownOnline.has(user.id);
		if (visible === shown) return;
		if (visible) this.shownOnline.add(user.id);
		else this.shownOnline.delete(user.id);
		if (!visible) user.status = null;
		this.notifyFriends(user, visible ? 'friendOnline' : 'friendOffline');
	}

	sweep() {
		for (const id of this.streams.keys()) {
			const user = this.users.get(id);
			if (user) user.lastSeen = now();
		}
		for (const id of this.sockets.keys()) {
			const user = this.users.get(id);
			if (user) user.lastSeen = now();
		}
		for (const id of Array.from(this.shownOnline)) {
			const user = this.users.get(id);
			if (!user) this.shownOnline.delete(id);
			else this.checkOnline(user);
		}
		this.prune();
	}

	inbox(id) {
		let box = this.inboxes.get(id);
		if (!box) this.inboxes.set(id, box = { seq: 0, events: [] });
		return box;
	}

	eventsSince(id, since) {
		return this.inbox(id).events.filter((event) => event.seq > since);
	}

	notify(id, type, data = {}) {
		const box = this.inbox(id);
		const event = Object.assign({ seq: ++box.seq, type, at: now() }, data);
		box.events.push(event);
		if (box.events.length > this.options.inboxSize) box.events.splice(0, box.events.length - this.options.inboxSize);
		const streams = this.streams.get(id);
		if (streams) for (const stream of streams) this.writeStream(stream, event);
		const sockets = this.sockets.get(id);
		if (sockets) for (const client of sockets) client.send({ t: 'community', events: [event] });
		return event;
	}

	notifyFriends(user, type, data = {}) {
		for (const id of user.friends) {
			const friend = this.users.get(id);
			if (friend) this.notify(id, type, Object.assign({ friend: this.profile(user, friend) }, data));
		}
	}

	openStream(request, response) {
		const url = new URL(request.url, 'http://localhost');
		const token = url.searchParams.get('token') || '';
		const session = this.sessions.get(token);
		const user = session && session.expires > now() ? this.users.get(session.user) : null;
		if (!user) return this.send(response, 401, { error: 'not_logged_in', message: 'Log in with Discord first' });
		let total = 0;
		for (const set of this.streams.values()) total += set.size;
		if (total >= this.options.maxStreams) return this.send(response, 503, { error: 'busy', message: 'Too many live connections, try again later' });
		response.writeHead(200, {
			'Content-Type': 'text/event-stream; charset=utf-8',
			'Cache-Control': 'no-store',
			Connection: 'keep-alive',
			'X-Accel-Buffering': 'no',
			'Access-Control-Allow-Origin': '*'
		});
		const stream = { response, user: user.id, timer: null };
		let set = this.streams.get(user.id);
		if (!set) this.streams.set(user.id, set = new Set());
		set.add(stream);
		response.write('retry: 5000\n\n');
		const since = Number(request.headers['last-event-id'] || url.searchParams.get('since')) || 0;
		this.writeStream(stream, { seq: 0, type: 'hello', at: now(), me: this.profile(user, user), stats: this.stats() });
		for (const event of this.eventsSince(user.id, since)) this.writeStream(stream, event);
		stream.timer = setInterval(() => {
			response.write(': keep-alive\n\n');
			this.writeStream(stream, { seq: 0, type: 'stats', at: now(), stats: this.stats() });
		}, this.options.keepAliveMs);
		stream.timer.unref();
		const close = () => {
			clearInterval(stream.timer);
			const current = this.streams.get(user.id);
			if (current) {
				current.delete(stream);
				if (current.size === 0) this.streams.delete(user.id);
			}
		};
		request.on('close', close);
		response.on('error', close);
		this.touch(user);
		return true;
	}

	writeStream(stream, event) {
		try {
			const id = event.seq > 0 ? `id: ${event.seq}\n` : '';
			stream.response.write(`${id}event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`);
		} catch (e) {}
	}

	endStream(stream) {
		clearInterval(stream.timer);
		try {
			stream.response.end();
		} catch (e) {}
	}

	setPresence(user, body, announce = true) {
		const state = STATES.has(body.state) ? body.state : 'online';
		const status = { state, detail: cleanLine(body.detail, 80), song: cleanLine(body.song, 60), room: cleanRoom(body.room), at: now() };
		const old = user.status;
		user.status = status;
		user.lastSeen = now();
		const changed = !old || old.state !== status.state || old.detail !== status.detail || old.song !== status.song || old.room !== status.room;
		this.checkOnline(user);
		if (announce && changed && this.visibleOnline(user)) this.notifyFriends(user, 'presence');
		return status;
	}

	updateProfile(user, body) {
		if (typeof body.bio === 'string') user.bio = cleanLine(body.bio, 160);
		if (typeof body.appearOffline === 'boolean') user.settings.appearOffline = body.appearOffline;
		if (typeof body.publicProfile === 'boolean') user.settings.publicProfile = body.publicProfile;
		this.scheduleSave();
		this.checkOnline(user);
		return this.profile(user, user);
	}

	recordPlay(user, body) {
		const song = cleanLine(body.song, 60);
		if (!song) throw new HttpError(400, 'bad_play', 'The play needs a song');
		const difficulty = cleanLine(body.difficulty, 24) || 'normal';
		const score = Math.max(0, Math.min(1e10, Math.floor(Number(body.score) || 0)));
		const accuracy = Math.max(0, Math.min(100, Number(body.accuracy) || 0));
		const seconds = Math.max(0, Math.min(3600, Number(body.seconds) || 0));
		const cleared = body.cleared !== false;
		const fullCombo = body.fullCombo === true;
		const stats = user.stats;
		stats.plays++;
		if (cleared) stats.clears++;
		if (fullCombo) stats.fullCombos++;
		stats.playSeconds += seconds;
		stats.totalScore += score;
		const board = boardName(song, difficulty);
		const play = { song, difficulty, board, score, accuracy: Math.round(accuracy * 100) / 100, cleared, fullCombo, at: now() };
		stats.recent.unshift(play);
		if (stats.recent.length > this.options.recentPlays) stats.recent.length = this.options.recentPlays;
		let best = false;
		if (board && cleared) {
			const old = stats.best[board];
			if (!old || score > old.score) {
				stats.best[board] = { song, difficulty, score, accuracy: play.accuracy, fullCombo, at: play.at };
				best = true;
			}
		}
		let rank = -1;
		if (board && cleared && this.server && this.server.leaderboards) {
			const name = displayName(user);
			this.server.leaderboards.submit(board, name, score, { accuracy: play.accuracy, fullCombo, user: user.id });
			rank = this.server.leaderboards.rank(board, name);
		}
		this.scheduleSave();
		if (best && this.visibleOnline(user)) this.notifyFriends(user, 'friendBest', { play });
		return { play, best, board, rank, stats: this.statsOf(user) };
	}

	statsOf(user) {
		const stats = user.stats;
		const best = Object.entries(stats.best).map(([board, entry]) => Object.assign({ board }, entry)).sort((a, b) => b.score - a.score).slice(0, 20);
		return {
			plays: stats.plays,
			clears: stats.clears,
			fullCombos: stats.fullCombos,
			playSeconds: Math.round(stats.playSeconds),
			totalScore: stats.totalScore,
			songs: Object.keys(stats.best).length,
			best,
			recent: stats.recent.slice()
		};
	}

	findUser(key) {
		const value = String(key || '').trim();
		if (!value) return null;
		if (this.users.has(value)) return this.users.get(value);
		const code = normalizeCode(value);
		if (code && this.codes.has(code)) return this.users.get(this.codes.get(code));
		const name = value.replace(/^@/, '').toLowerCase();
		for (const user of this.users.values()) if ((user.username || '').toLowerCase() === name) return user;
		return null;
	}

	relation(user, viewer) {
		if (!viewer) return 'none';
		if (viewer.id === user.id) return 'self';
		if (viewer.friends.has(user.id)) return 'friend';
		if (viewer.incoming.has(user.id)) return 'incoming';
		if (viewer.outgoing.has(user.id)) return 'outgoing';
		return 'none';
	}

	publicProfile(key, viewer) {
		const user = this.findUser(key);
		if (!user) throw new HttpError(404, 'not_found', 'Nobody with that name or code has logged in yet');
		const relation = this.relation(user, viewer);
		const profile = this.profile(user, viewer);
		if (!user.settings.publicProfile && relation !== 'self' && relation !== 'friend')
			return { profile: { id: user.id, username: profile.username, globalName: profile.globalName, avatar: profile.avatar, private: true }, relation };
		return { profile, relation, stats: this.statsOf(user) };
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
		if (auth) {
			const status = auth.user.status;
			const stale = !status || status.state === 'site' || now() - status.at > this.options.activeMs;
			if (body.site !== false && stale && !this.sockets.has(auth.user.id)) this.setPresence(auth.user, { state: 'site' }, !status || status.state !== 'site');
			result.friendsOnline = Array.from(auth.user.friends).filter((id) => this.visibleOnline(this.users.get(id))).length;
			result.seq = this.inbox(auth.user.id).seq;
		}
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

	profile(user, viewer = null) {
		const mine = viewer === true || (viewer && viewer.id === user.id);
		const friend = viewer && viewer !== true && viewer.friends && viewer.friends.has(user.id);
		const online = mine ? this.isOnline(user) : this.visibleOnline(user);
		const result = {
			id: user.id,
			username: user.username || '',
			globalName: user.globalName || '',
			avatar: user.avatar || '',
			bio: user.bio || '',
			joined: user.joined || 0,
			online,
			lastSeen: online || mine || friend ? user.lastSeen || 0 : 0
		};
		if ((mine || friend) && online && user.status) result.status = Object.assign({}, user.status);
		if (mine) {
			result.code = user.code;
			result.settings = Object.assign({}, user.settings);
		}
		return result;
	}

	friendsOf(user) {
		const list = (ids) => Array.from(ids, (id) => this.users.get(id)).filter(Boolean).map((other) => this.profile(other, user));
		const friends = list(user.friends).sort((a, b) => Number(b.online) - Number(a.online) || (a.globalName || a.username).localeCompare(b.globalName || b.username));
		return { me: this.profile(user, user), friends, incoming: list(user.incoming), outgoing: list(user.outgoing) };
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
		this.notify(target.id, 'friendRequest', { from: this.profile(user, target) });
		return Object.assign({ sent: this.profile(target, user) }, this.friendsOf(user));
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
				this.notify(id, 'friendAccepted', { friend: this.profile(user, other) });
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
				this.notify(id, 'friendRemoved', { id: user.id });
				break;
			default:
				throw new HttpError(404, 'not_found', 'Unknown action');
		}
		this.scheduleSave();
		return this.friendsOf(user);
	}
}

function displayName(user) {
	return (user.globalName || user.username || 'Player').slice(0, 24);
}

module.exports = { Community, friendCode, normalizeCode, boardName };
