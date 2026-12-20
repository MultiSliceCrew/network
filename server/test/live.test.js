'use strict';

const test = require('node:test');
const assert = require('node:assert');
const http = require('node:http');
const { createServer } = require('../src/server');
const { Community, boardName } = require('../src/community');

const PEOPLE = {
	tokenAlice: { id: '100', username: 'alice', global_name: 'Alice', avatar: null },
	tokenBobby: { id: '200', username: 'bobby', global_name: null, avatar: 'abc' },
	tokenCarla: { id: '300', username: 'carla', global_name: 'Carla', avatar: null }
};

function fakeDiscord(url, init) {
	const user = PEOPLE[(init.headers.Authorization || '').slice(7)];
	if (!user) return Promise.resolve({ ok: false, status: 401, json: async () => ({}) });
	return Promise.resolve({ ok: true, status: 200, json: async () => ({ application: { id: '123' }, scopes: ['identify'], user }) });
}

function connect(port) {
	return new Promise((resolve, reject) => {
		const socket = new WebSocket(`ws://127.0.0.1:${port}/`);
		const queue = [];
		const waiters = [];
		socket.addEventListener('message', (event) => {
			const message = JSON.parse(event.data);
			const index = waiters.findIndex((waiter) => waiter.match(message));
			if (index >= 0) waiters.splice(index, 1)[0].resolve(message);
			else queue.push(message);
		});
		socket.addEventListener('open', () => resolve({
			send: (message) => socket.send(JSON.stringify(message)),
			wait: (type, test = () => true, ms = 3000) => new Promise((done, fail) => {
				const match = (message) => message.t === type && test(message);
				const index = queue.findIndex(match);
				if (index >= 0) return done(queue.splice(index, 1)[0]);
				const timer = setTimeout(() => fail(new Error('timeout waiting for ' + type)), ms);
				waiters.push({ match, resolve: (message) => { clearTimeout(timer); done(message); } });
			}),
			close: () => socket.close()
		}));
		socket.addEventListener('error', reject);
	});
}

function openStream(port, token) {
	return new Promise((resolve) => {
		const events = [];
		const waiters = [];
		const request = http.get(`http://127.0.0.1:${port}/community/events/stream?token=${token}`, (response) => {
			let buffer = '';
			response.setEncoding('utf8');
			response.on('data', (chunk) => {
				buffer += chunk;
				let end;
				while ((end = buffer.indexOf('\n\n')) >= 0) {
					const block = buffer.slice(0, end);
					buffer = buffer.slice(end + 2);
					const line = block.split('\n').find((part) => part.startsWith('data: '));
					if (!line) continue;
					const event = JSON.parse(line.slice(6));
					const index = waiters.findIndex((waiter) => waiter.type === event.type);
					if (index >= 0) waiters.splice(index, 1)[0].done(event);
					else events.push(event);
				}
			});
			resolve({
				status: response.statusCode,
				next: (type) => new Promise((done, fail) => {
					const index = events.findIndex((event) => event.type === type);
					if (index >= 0) return done(events.splice(index, 1)[0]);
					const timer = setTimeout(() => fail(new Error('timeout waiting for ' + type)), 3000);
					waiters.push({ type, done: (event) => { clearTimeout(timer); done(event); } });
				}),
				close: () => request.destroy()
			});
		});
	});
}

async function start(options = {}) {
	const server = createServer(Object.assign({ port: 0, log: false, graceMs: 0 }, options));
	const community = new Community({ discordClientId: '123', fetch: fakeDiscord, rateBurst: 1000 });
	server.use(community);
	const { port } = await server.listen(0, '127.0.0.1');
	const call = async (method, route, body, session) => {
		const headers = { 'Content-Type': 'application/json' };
		if (session) headers.Authorization = `Bearer ${session}`;
		const response = await fetch(`http://127.0.0.1:${port}/${route}`, { method, headers, body: body ? JSON.stringify(body) : undefined });
		return { status: response.status, body: await response.json() };
	};
	const login = async (token) => (await call('POST', 'community/login', { token })).body;
	return { server, community, port, call, login };
}

async function befriend(call, a, b, username) {
	await call('POST', 'community/friends/request', { username }, a.session);
	await call('POST', 'community/friends/accept', { id: a.me.id }, b.session);
}

test('board names', () => {
	assert.strictEqual(boardName('Bopeebo (Pico Mix)', 'Hard'), 'bopeebo-pico-mix:hard');
	assert.strictEqual(boardName('', ''), null);
});

test('presence, event feed, live stream and profiles', async () => {
	const { server, port, call, login } = await start();
	try {
		const alice = await login('tokenAlice');
		const bobby = await login('tokenBobby');
		const carla = await login('tokenCarla');

		const stream = await openStream(port, bobby.session);
		assert.strictEqual(stream.status, 200);
		assert.strictEqual((await stream.next('hello')).me.id, '200');
		assert.strictEqual((await openStream(port, 'bad')).status, 401);

		await call('POST', 'community/friends/request', { username: 'bobby' }, alice.session);
		const request = await stream.next('friendRequest');
		assert.strictEqual(request.from.id, '100');
		await call('POST', 'community/friends/accept', { id: '100' }, bobby.session);
		const polled = await call('GET', 'community/events?since=0', null, alice.session);
		assert.ok(polled.body.events.some((event) => event.type === 'friendAccepted' && event.friend.id === '200'));
		const after = await call('GET', `community/events?since=${polled.body.seq}`, null, alice.session);
		assert.strictEqual(after.body.events.length, 0);

		const status = await call('POST', 'community/presence', { state: 'playing', detail: 'Week 1', song: 'Bopeebo', room: 'abcd12' }, alice.session);
		assert.strictEqual(status.body.status.room, 'ABCD12');
		const presence = await stream.next('presence');
		assert.strictEqual(presence.friend.status.song, 'Bopeebo');
		assert.strictEqual((await call('POST', 'community/presence', { state: 'flying' }, alice.session)).body.status.state, 'online');

		const friends = await call('GET', 'community/friends', null, bobby.session);
		assert.strictEqual(friends.body.friends[0].status.state, 'online');
		const stranger = await call('GET', 'community/profile/alice', null, carla.session);
		assert.strictEqual(stranger.body.profile.status, undefined);
		assert.strictEqual(stranger.body.relation, 'none');

		await call('POST', 'community/ping', { visitor: 'visitor-alice-1' }, alice.session);
		assert.strictEqual((await call('GET', 'community/friends', null, bobby.session)).body.friends[0].status.state, 'online');

		const hidden = await call('POST', 'community/profile', { appearOffline: true, bio: 'hi\u0007 there', publicProfile: false }, alice.session);
		assert.strictEqual(hidden.body.me.bio, 'hi there');
		assert.strictEqual((await stream.next('friendOffline')).friend.id, '100');
		assert.strictEqual((await call('GET', 'community/friends', null, bobby.session)).body.friends[0].online, false);
		const privateView = await call('GET', `community/profile/${alice.me.code}`, null, carla.session);
		assert.strictEqual(privateView.body.profile.private, true);
		assert.strictEqual(privateView.body.stats, undefined);
		assert.ok((await call('GET', 'community/profile/100', null, bobby.session)).body.stats);
		await call('POST', 'community/profile', { appearOffline: false }, alice.session);
		assert.strictEqual((await stream.next('friendOnline')).friend.id, '100');
		assert.strictEqual((await call('GET', 'community/profile/nobody')).status, 404);
		stream.close();
	} finally {
		await server.close();
	}
});

test('plays update stats, leaderboards and board lists', async () => {
	const { server, call, login } = await start();
	try {
		const alice = await login('tokenAlice');
		const bobby = await login('tokenBobby');
		await befriend(call, alice, bobby, 'bobby');

		assert.strictEqual((await call('POST', 'community/play', { score: 5 }, alice.session)).status, 400);
		const first = await call('POST', 'community/play', { song: 'Bopeebo', difficulty: 'Hard', score: 100000, accuracy: 95.123, seconds: 90, fullCombo: true }, alice.session);
		assert.strictEqual(first.body.board, 'bopeebo:hard');
		assert.strictEqual(first.body.best, true);
		assert.strictEqual(first.body.rank, 1);
		assert.strictEqual(first.body.play.accuracy, 95.12);
		const worse = await call('POST', 'community/play', { song: 'Bopeebo', difficulty: 'Hard', score: 50, seconds: 90 }, alice.session);
		assert.strictEqual(worse.body.best, false);
		await call('POST', 'community/play', { song: 'Fresh', difficulty: 'Hard', score: 7, cleared: false }, alice.session);
		await call('POST', 'community/play', { song: 'Bopeebo', difficulty: 'Hard', score: 200000 }, bobby.session);

		const feed = await call('GET', 'community/events', null, bobby.session);
		assert.ok(feed.body.events.some((event) => event.type === 'friendBest' && event.play.song === 'Bopeebo'));

		const me = await call('GET', 'community/me', null, alice.session);
		assert.strictEqual(me.body.stats.plays, 3);
		assert.strictEqual(me.body.stats.clears, 2);
		assert.strictEqual(me.body.stats.fullCombos, 1);
		assert.strictEqual(me.body.stats.playSeconds, 180);
		assert.strictEqual(me.body.stats.songs, 1);
		assert.strictEqual(me.body.stats.recent[0].song, 'Fresh');

		const boards = await call('GET', 'boards');
		assert.strictEqual(boards.body.boards[0].board, 'bopeebo:hard');
		assert.strictEqual(boards.body.boards[0].entries, 2);
		assert.strictEqual(boards.body.boards[0].top.name, 'bobby');
		assert.strictEqual((await call('GET', 'boards?search=fresh')).body.boards.length, 0);

		const page = await call('GET', 'scores/bopeebo:hard?limit=1&offset=1&player=Alice');
		assert.strictEqual(page.body.total, 2);
		assert.strictEqual(page.body.scores[0].rank, 2);
		assert.strictEqual(page.body.scores[0].data.user, '100');
		assert.strictEqual(page.body.playerRank, 2);
	} finally {
		await server.close();
	}
});

test('game sockets get community events and set presence', async () => {
	const { server, port, call, login } = await start();
	try {
		const alice = await login('tokenAlice');
		const bobby = await login('tokenBobby');
		await befriend(call, alice, bobby, 'bobby');

		const game = await connect(port);
		game.send({ t: 'hello', name: 'Bobby', community: bobby.session });
		await game.wait('welcome');
		const bound = await game.wait('community', (message) => message.events[0].type === 'bound');
		assert.strictEqual(bound.events[0].me.id, '200');

		game.send({ t: 'presence', state: 'playing', song: 'Fresh', r: 3 });
		assert.strictEqual((await game.wait('presence')).status.song, 'Fresh');
		assert.strictEqual((await call('GET', 'community/friends', null, alice.session)).body.friends[0].status.song, 'Fresh');

		await call('POST', 'community/presence', { state: 'menus' }, alice.session);
		const live = await game.wait('community', (message) => message.events.some((event) => event.type === 'presence'));
		assert.strictEqual(live.events[0].friend.id, '100');

		game.send({ t: 'community', since: 0, r: 4 });
		assert.ok((await game.wait('community', (message) => message.r === 4)).events.length >= 1);

		const guest = await connect(port);
		guest.send({ t: 'hello', name: 'Guest', community: 'wrong' });
		await guest.wait('welcome');
		assert.strictEqual((await guest.wait('community')).events[0].type, 'unbound');
		guest.send({ t: 'presence', state: 'playing', r: 5 });
		assert.strictEqual((await guest.wait('error')).code, 'not_logged_in');
		game.close();
		guest.close();
	} finally {
		await server.close();
	}
});

async function player(port, name) {
	const client = await connect(port);
	client.send({ t: 'hello', name });
	await client.wait('welcome');
	return client;
}

test('matchmaking keeps the old exact queue', async () => {
	const server = createServer({ port: 0, log: false, graceMs: 0 });
	const { port } = await server.listen(0, '127.0.0.1');
	try {
		const a = await player(port, 'A');
		const b = await player(port, 'B');
		a.send({ t: 'queue', size: 2, meta: { mode: 'duel' } });
		assert.strictEqual((await a.wait('queued')).position, 1);
		b.send({ t: 'queue', size: 2, meta: { mode: 'duel' } });
		const matched = await a.wait('matched');
		assert.strictEqual(matched.room.players.length, 2);
		await b.wait('matched');
		a.close();
		b.close();
	} finally {
		await server.close();
	}
});

test('matchmaking by rating, fill time and ready check', async () => {
	const server = createServer({ port: 0, log: false, graceMs: 0, ratingRange: 100, ratingGrowth: 0, matchFillMs: 300, matchTickMs: 50, readyCheckMs: 400 });
	const { port } = await server.listen(0, '127.0.0.1');
	try {
		const low = await player(port, 'Low');
		const high = await player(port, 'High');
		const mid = await player(port, 'Mid');
		low.send({ t: 'queue', size: 2, rating: 1000 });
		await low.wait('queued');
		high.send({ t: 'queue', size: 2, rating: 2000 });
		await high.wait('queued');
		await new Promise((done) => setTimeout(done, 150));
		mid.send({ t: 'queue', size: 2, rating: 1950 });
		const matched = await mid.wait('matched');
		assert.deepStrictEqual(matched.room.players.map((p) => p.name).sort(), ['High', 'Mid']);
		low.send({ t: 'unqueue', r: 1 });
		assert.strictEqual((await low.wait('unqueued')).was, true);

		const a = await player(port, 'A');
		const b = await player(port, 'B');
		const c = await player(port, 'C');
		a.send({ t: 'queue', size: 4, minSize: 2 });
		b.send({ t: 'queue', size: 4, minSize: 2 });
		const filled = await a.wait('matched', () => true, 2000);
		assert.strictEqual(filled.room.players.length, 2);
		await b.wait('matched');

		const x = await player(port, 'X');
		const y = await player(port, 'Y');
		x.send({ t: 'queue', size: 2, readyCheck: true });
		y.send({ t: 'queue', size: 2, readyCheck: true });
		const offerX = await x.wait('matchFound');
		const offerY = await y.wait('matchFound');
		assert.strictEqual(offerX.id, offerY.id);
		x.send({ t: 'matchReady', id: offerX.id, ready: true });
		assert.strictEqual((await y.wait('matchReady')).ready, 1);
		y.send({ t: 'matchReady', id: offerY.id, ready: false });
		const cancelX = await x.wait('matchCancelled');
		assert.strictEqual(cancelX.requeued, true);
		assert.strictEqual((await y.wait('matchCancelled')).requeued, false);
		assert.strictEqual((await x.wait('queued')).position, 1);

		c.send({ t: 'queue', size: 2, readyCheck: true });
		const second = await c.wait('matchFound');
		await x.wait('matchFound');
		c.send({ t: 'matchReady', id: second.id });
		x.send({ t: 'matchReady', id: second.id });
		assert.strictEqual((await c.wait('matched')).room.players.length, 2);

		const z = await player(port, 'Z');
		const w = await player(port, 'W');
		z.send({ t: 'queue', size: 2, readyCheck: true, meta: { mode: 'z' } });
		w.send({ t: 'queue', size: 2, readyCheck: true, meta: { mode: 'z' } });
		const timeout = await z.wait('matchFound');
		z.send({ t: 'matchReady', id: timeout.id });
		const expired = await w.wait('matchCancelled', () => true, 2000);
		assert.strictEqual(expired.reason, 'timeout');
		assert.strictEqual(expired.requeued, false);
		assert.strictEqual((await z.wait('matchCancelled')).requeued, true);
		const estimate = await z.wait('queued', (message) => message.estimate !== -1);
		assert.ok(estimate.estimate >= 0);
		for (const client of [low, high, mid, a, b, c, x, y, z, w]) client.close();
	} finally {
		await server.close();
	}
});

test('encoded board names in the address', async () => {
	const { server, call, login } = await start();
	try {
		const alice = await login('tokenAlice');
		await call('POST', 'community/play', { song: 'Bopeebo', difficulty: 'Hard', score: 10 }, alice.session);
		assert.strictEqual((await call('GET', 'scores/bopeebo%3Ahard')).body.total, 1);
		assert.strictEqual((await call('GET', 'scores/bopeebo:hard')).body.total, 1);
		assert.strictEqual((await call('GET', 'community/profile/%40alice')).body.profile.id, '100');
	} finally {
		await server.close();
	}
});
