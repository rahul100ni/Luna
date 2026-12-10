'use strict';

const { URL } = require('url');
const { AdminGateway } = require('../src/gateway');
const { createConfiguredStore } = require('../src/server');

const gateway = new AdminGateway({
  store: createConfiguredStore(),
  hmacSecret: process.env.LUNA_ADMIN_HMAC_SECRET,
});

async function readJsonBody(req) {
  if (req.body && typeof req.body === 'object' && !Buffer.isBuffer(req.body)) {
    return req.body;
  }
  if (typeof req.body === 'string' && req.body.trim().length > 0) {
    try {
      return JSON.parse(req.body);
    } catch {
      return null;
    }
  }
  const chunks = [];
  for await (const chunk of req) {
    chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
  }
  const raw = Buffer.concat(chunks).toString('utf8').trim();
  if (!raw) return null;
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

module.exports = async (req, res) => {
  const parsedUrl = new URL(req.url || '/', 'https://localhost');
  const body = await readJsonBody(req);
  const clientIp =
    (req.headers['x-forwarded-for'] || '').toString().split(',')[0].trim() || 'unknown';
  const result = await gateway.handle({
    method: req.method,
    path: parsedUrl.pathname.replace(/^\/api/, '') || '/',
    headers: req.headers,
    body,
    clientIp,
  });
  for (const [k, v] of Object.entries(result.headers)) {
    res.setHeader(k, v);
  }
  res.statusCode = result.status;
  res.end(JSON.stringify(result.body));
};
