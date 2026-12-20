'use strict';

const { createServer } = require('../server/src/server');
const { Community } = require('../server/src/community');

const PEOPLE = {
	tokenAlice: { id: '100', username: 'alice', global_name: 'Alice', avatar: null },
	tokenBobby: { id: '200', username: 'bobby', global_name: 'Bobby', avatar: null }
};

function fakeDiscord(url, init) {
	const user = PEOPLE[(init.headers.Authorization || '').slice(7)];
	if (!user) return Promise.resolve({ ok: false, status: 401, json: async () => ({}) });
	return Promise.resolve({ ok: true, status: 200, json: async () => ({ application: { id: '1' }, scopes: ['identify'], user }) });
}

const port = Number(process.argv[2] || 17790);
const server = createServer({ port, host: '127.0.0.1', log: false, graceMs: 0, readyCheckMs: 3000, matchTickMs: 100 });
server.use(new Community({ discordClientId: '1', fetch: fakeDiscord, rateBurst: 1000 }));
server.listen(port, '127.0.0.1');
process.on('SIGTERM', () => server.close().then(() => process.exit(0)));
