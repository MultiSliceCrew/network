'use strict';

const http = require('http');
const zlib = require('zlib');
const crypto = require('crypto');

const port = Number(process.argv[2]) || 17800;
const file = Buffer.alloc(3000000);
for (let i = 0; i < file.length; i++) file[i] = (i * 31 + (i >> 8)) & 255;
const checksum = crypto.createHash('sha256').update(file).digest('hex');
const counts = {};
const sockets = new Set();
let version = 1;

const server = http.createServer((request, response) => {
	const url = new URL(request.url, 'http://localhost');
	const key = url.pathname;
	counts[key] = (counts[key] || 0) + 1;
	const json = (value, headers = {}, status = 200) => {
		response.writeHead(status, { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': '*', 'Access-Control-Expose-Headers': '*', ...headers });
		response.end(JSON.stringify(value));
	};
	switch (key) {
		case '/health':
			return json({ ok: true, checksum, size: file.length });
		case '/counts':
			return json({ ...counts, connections: server.total });
		case '/echo': {
			const parts = [];
			request.on('data', (part) => parts.push(part));
			return request.on('end', () => json({ method: request.method, body: Buffer.concat(parts).toString(), query: url.search, headers: request.headers }));
		}
		case '/etag':
			if (request.headers['if-none-match'] === '"v' + version + '"') {
				response.writeHead(304, { ETag: '"v' + version + '"' });
				return response.end();
			}
			return json({ version }, { ETag: '"v' + version + '"' });
		case '/bump':
			version++;
			return json({ version });
		case '/age':
			return json({ count: counts[key] }, { 'Cache-Control': 'public, max-age=60' });
		case '/gzip':
			response.writeHead(200, { 'Content-Encoding': 'gzip', 'Content-Type': 'application/json' });
			return response.end(zlib.gzipSync(JSON.stringify({ text: 'olá '.repeat(40000) })));
		case '/chunked':
			response.writeHead(200);
			for (let i = 0; i < 50; i++) response.write('part' + i + ';');
			return response.end();
		case '/until-close':
			response.shouldKeepAlive = false;
			response.useChunkedEncodingByDefault = false;
			response.writeHead(200);
			response.write('all ');
			return setTimeout(() => response.end('of it'), 50);
		case '/redirect':
			response.writeHead(302, { Location: 'echo?from=redirect' });
			return response.end();
		case '/loop':
			response.writeHead(302, { Location: '/loop' });
			return response.end();
		case '/flaky':
			return counts[key] % 3 === 0 ? json({ tries: counts[key] }) : json({ error: 'busy' }, {}, 503);
		case '/missing':
			return json({ error: 'nothing here' }, {}, 404);
		case '/hang':
			return undefined;
		case '/drop':
			return request.socket.destroy();
		case '/changed':
			return json({ id: counts[key] }, { ETag: '"c' + counts[key] + '"' });
		case '/file':
		case '/breaks':
		case '/norange': {
			const range = /bytes=(\d+)-/.exec(request.headers.range || '');
			const tag = '"file"';
			const start = range && key !== '/norange' && (!request.headers['if-range'] || request.headers['if-range'] === tag) ? Number(range[1]) : 0;
			const headers = { ETag: tag, 'Content-Length': file.length - start, 'Accept-Ranges': 'bytes' };
			if (start > 0) headers['Content-Range'] = 'bytes ' + start + '-' + (file.length - 1) + '/' + file.length;
			response.writeHead(start > 0 ? 206 : 200, headers);
			if (key === '/breaks' && start < 2000000) {
				response.write(file.subarray(start, start + 900000));
				return setTimeout(() => request.socket.destroy(), 80);
			}
			if (url.searchParams.has('slow')) {
				let at = start;
				const step = () => {
					if (at >= file.length || response.destroyed) return response.end();
					response.write(file.subarray(at, at + 60000));
					at += 60000;
					setTimeout(step, 20);
				};
				return step();
			}
			return response.end(file.subarray(start));
		}
		default:
			return json({ error: 'unknown' }, {}, 404);
	}
});
server.total = 0;
server.keepAliveTimeout = 60000;
server.on('connection', (socket) => {
	server.total++;
	sockets.add(socket);
	socket.on('close', () => sockets.delete(socket));
});
server.listen(port, '127.0.0.1');
process.on('SIGTERM', () => {
	for (const socket of sockets) socket.destroy();
	process.exit(0);
});
