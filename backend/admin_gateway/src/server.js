'use strict';

const http = require('http');
const path = require('path');
const { URL } = require('url');
const { AdminGateway, FileStateStore, FirebaseRtdbStateStore } = require('./gateway');

function createConfiguredStore() {
  const rtdbUrl = String(process.env.FIREBASE_RTDB_URL || '').trim();
  const dbSecret = String(process.env.FIREBASE_DATABASE_SECRET || '').trim();
  const saRaw = String(process.env.FIREBASE_SERVICE_ACCOUNT_JSON || '').trim();
  if (rtdbUrl && (dbSecret || saRaw)) {
    const serviceAccount = saRaw ? JSON.parse(saRaw) : null;
    return new FirebaseRtdbStateStore({
      rtdbUrl,
      databaseSecret: dbSecret,
      serviceAccount,
    });
  }
  if (process.env.VERCEL) {
    throw new Error(
      'Firebase RTDB backend credential missing (set FIREBASE_SERVICE_ACCOUNT_JSON or FIREBASE_DATABASE_SECRET)',
    );
  }
  const statePath =
    process.env.LUNA_GATEWAY_STATE_FILE ||
    path.join(__dirname, '..', 'data', 'gateway-state.json');
  return new FileStateStore(statePath);
}

function createNodeHttpServer(gateway) {
  return http.createServer((req, res) => {
    const parsedUrl = new URL(req.url || '/', 'http://localhost');
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', async () => {
      let body = null;
      const raw = Buffer.concat(chunks).toString('utf8').trim();
      if (raw.length > 0) {
        try {
          body = JSON.parse(raw);
        } catch {
          res.writeHead(400, { 'content-type': 'application/json' });
          res.end(JSON.stringify({ error: 'Invalid JSON body' }));
          return;
        }
      }
      const clientIp =
        (req.headers['x-forwarded-for'] || '').toString().split(',')[0].trim() ||
        req.socket.remoteAddress ||
        '127.0.0.1';
      try {
        const result = await gateway.handle({
          method: req.method,
          path: parsedUrl.pathname,
          headers: req.headers,
          body,
          clientIp,
        });
        res.writeHead(result.status, result.headers);
        res.end(JSON.stringify(result.body));
      } catch (err) {
        res.writeHead(500, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ error: 'Internal gateway error', detail: String(err) }));
      }
    });
  });
}

if (require.main === module) {
  const gateway = new AdminGateway({
    store: createConfiguredStore(),
    hmacSecret: process.env.LUNA_ADMIN_HMAC_SECRET || 'staging-dev-secret-change-in-prod',
  });
  const port = Number(process.env.PORT || 8787);
  const server = createNodeHttpServer(gateway);
  server.listen(port, '127.0.0.1', () => {
    console.log(`Luna Admin Gateway listening on http://127.0.0.1:${port}`);
  });
}

module.exports = {
  createConfiguredStore,
  createNodeHttpServer,
};
