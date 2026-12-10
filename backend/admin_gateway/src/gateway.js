'use strict';

const crypto = require('crypto');
const fs = require('fs');
const https = require('https');
const path = require('path');

function base64UrlEncode(buf) {
  return Buffer.from(buf).toString('base64url');
}

function base64UrlDecode(str) {
  return Buffer.from(str, 'base64url');
}

function hashPasswordScrypt(password, saltHex = null) {
  const salt = saltHex ? Buffer.from(saltHex, 'hex') : crypto.randomBytes(16);
  const derived = crypto.scryptSync(password, salt, 64, { N: 16384, r: 8, p: 1 });
  return {
    saltHex: salt.toString('hex'),
    hashHex: derived.toString('hex'),
  };
}

function verifyPasswordScrypt(password, saltHex, expectedHashHex) {
  if (!password || !saltHex || !expectedHashHex) return false;
  try {
    const salt = Buffer.from(saltHex, 'hex');
    const actual = crypto.scryptSync(password, salt, 64, { N: 16384, r: 8, p: 1 });
    const expected = Buffer.from(expectedHashHex, 'hex');
    if (actual.length !== expected.length) return false;
    return crypto.timingSafeEqual(actual, expected);
  } catch {
    return false;
  }
}

class InMemoryStateStore {
  constructor(initial = {}) {
    this.state = {
      admin: initial.admin || null,
      versions: initial.versions || {},
      telemetryEvents: initial.telemetryEvents || {},
      apiKey: initial.apiKey || '',
      rateLimits: initial.rateLimits || {},
    };
    this._setupChain = Promise.resolve();
  }

  async getAdminState() {
    return this.state.admin ? { ...this.state.admin } : null;
  }

  async createAdminStateAtomic(nextAdmin) {
    let result = { ok: false, conflict: true };
    const run = this._setupChain.then(async () => {
      if (this.state.admin) {
        result = { ok: false, conflict: true };
        return;
      }
      this.state.admin = { ...nextAdmin };
      result = { ok: true };
    });
    this._setupChain = run.catch(() => {});
    await run;
    return result;
  }

  async saveAdminState(nextAdmin) {
    this.state.admin = { ...nextAdmin };
  }

  async listVersions() {
    return Object.entries(this.state.versions)
      .filter(([, v]) => v && typeof v === 'object')
      .map(([id, v]) => ({ ...v, id }));
  }

  async putVersion(id, entry) {
    this.state.versions[id] = { ...entry };
    return { ...this.state.versions[id], id };
  }

  async deleteVersion(id) {
    if (!(id in this.state.versions)) return false;
    delete this.state.versions[id];
    return true;
  }

  async listTelemetry() {
    return { ...this.state.telemetryEvents };
  }

  async getApiKeyPresence() {
    return Boolean(String(this.state.apiKey || '').trim());
  }

  async saveApiKey(nextKey) {
    this.state.apiKey = String(nextKey || '').trim();
  }

  async getRateBucket(key) {
    return this.state.rateLimits[key] ? { ...this.state.rateLimits[key] } : null;
  }

  async saveRateBucket(key, bucket) {
    this.state.rateLimits[key] = { ...bucket };
  }
}

class FileStateStore extends InMemoryStateStore {
  constructor(filePath) {
    super();
    this.filePath = filePath;
    if (fs.existsSync(filePath)) {
      try {
        const parsed = JSON.parse(fs.readFileSync(filePath, 'utf8'));
        this.state = {
          admin: parsed.admin || null,
          versions: parsed.versions || {},
          telemetryEvents: parsed.telemetryEvents || {},
          apiKey: parsed.apiKey || '',
          rateLimits: parsed.rateLimits || {},
        };
      } catch {
        // fallback cleanly
      }
    }
  }

  _persist() {
    fs.mkdirSync(path.dirname(this.filePath), { recursive: true });
    fs.writeFileSync(this.filePath, JSON.stringify(this.state, null, 2), 'utf8');
  }

  async createAdminStateAtomic(nextAdmin) {
    const res = await super.createAdminStateAtomic(nextAdmin);
    if (res.ok) this._persist();
    return res;
  }

  async saveAdminState(nextAdmin) {
    await super.saveAdminState(nextAdmin);
    this._persist();
  }

  async putVersion(id, entry) {
    const res = await super.putVersion(id, entry);
    this._persist();
    return res;
  }

  async deleteVersion(id) {
    const ok = await super.deleteVersion(id);
    if (ok) this._persist();
    return ok;
  }

  async saveApiKey(nextKey) {
    await super.saveApiKey(nextKey);
    this._persist();
  }

  async saveRateBucket(key, bucket) {
    await super.saveRateBucket(key, bucket);
    this._persist();
  }
}

/**
 * Persists gateway state directly inside the existing Firebase Realtime Database
 * using a database secret or Google service-account OAuth token (Spark compatible).
 */
class FirebaseRtdbStateStore {
  constructor({ rtdbUrl, databaseSecret = '', serviceAccount = null } = {}) {
    this.rtdbUrl = String(rtdbUrl || '').replace(/\/+$/, '');
    this.databaseSecret = String(databaseSecret || '').trim();
    this.serviceAccount = serviceAccount || null;
    this._cachedAccessToken = null;
    this._tokenExpiresAtMs = 0;
    this._rateLimits = {};
  }

  async _authQueryOrParam() {
    if (this.databaseSecret) {
      return { paramName: 'auth', token: this.databaseSecret };
    }
    if (!this.serviceAccount) {
      throw new Error('Missing FIREBASE_DATABASE_SECRET or FIREBASE_SERVICE_ACCOUNT_JSON');
    }
    const now = Date.now();
    if (this._cachedAccessToken && now < this._tokenExpiresAtMs - 60000) {
      return { paramName: 'access_token', token: this._cachedAccessToken };
    }
    const nowSec = Math.floor(now / 1000);
    const header = base64UrlEncode(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
    const claim = base64UrlEncode(JSON.stringify({
      iss: this.serviceAccount.client_email,
      scope: 'https://www.googleapis.com/auth/firebase.database https://www.googleapis.com/auth/userinfo.email',
      aud: 'https://oauth2.googleapis.com/token',
      iat: nowSec,
      exp: nowSec + 3600,
    }));
    const signer = crypto.createSign('RSA-SHA256');
    signer.update(`${header}.${claim}`);
    const sig = base64UrlEncode(signer.sign(this.serviceAccount.private_key));
    const form = `grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer&assertion=${header}.${claim}.${sig}`;

    const tokRes = await new Promise((resolve, reject) => {
      const req = https.request(
        'https://oauth2.googleapis.com/token',
        {
          method: 'POST',
          headers: {
            'Content-Type': 'application/x-www-form-urlencoded',
            'Content-Length': Buffer.byteLength(form),
          },
        },
        (res) => {
          let raw = '';
          res.on('data', (c) => { raw += c; });
          res.on('end', () => resolve({ status: res.statusCode || 500, raw }));
        },
      );
      req.on('error', reject);
      req.write(form);
      req.end();
    });
    const parsed = JSON.parse(tokRes.raw || '{}');
    if (!parsed.access_token) {
      throw new Error(`Firebase OAuth error (${tokRes.status}): ${tokRes.raw}`);
    }
    this._cachedAccessToken = parsed.access_token;
    this._tokenExpiresAtMs = now + (Number(parsed.expires_in || 3600) * 1000);
    return { paramName: 'access_token', token: this._cachedAccessToken };
  }

  async _rtdbRequest(method, dbPath, body = undefined, headers = {}) {
    const auth = await this._authQueryOrParam();
    const cleanPath = dbPath.replace(/^\/+/, '');
    const sep = cleanPath.includes('?') ? '&' : '?';
    const fullUrl = `${this.rtdbUrl}/${cleanPath}${sep}${auth.paramName}=${encodeURIComponent(auth.token)}`;
    const payload = body === undefined ? null : JSON.stringify(body);
    return new Promise((resolve, reject) => {
      const req = https.request(
        fullUrl,
        {
          method,
          headers: {
            ...(payload !== null ? { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(payload) } : {}),
            ...headers,
          },
        },
        (res) => {
          let raw = '';
          res.on('data', (c) => { raw += c; });
          res.on('end', () => {
            let parsed = null;
            if (raw && raw !== 'null') {
              try {
                parsed = JSON.parse(raw);
              } catch {
                parsed = raw;
              }
            }
            resolve({ status: res.statusCode || 500, headers: res.headers, data: parsed });
          });
        },
      );
      req.on('error', reject);
      if (payload !== null) req.write(payload);
      req.end();
    });
  }

  async getAdminState() {
    const res = await this._rtdbRequest('GET', 'luna/admin_internal/credentials.json');
    if (res.status !== 200 || !res.data || typeof res.data !== 'object') return null;
    return res.data;
  }

  async createAdminStateAtomic(nextAdmin) {
    // Atomic CAS via Firebase RTDB If-Match: null_etag prevents two simultaneous first setups
    const res = await this._rtdbRequest(
      'PUT',
      'luna/admin_internal/credentials.json',
      nextAdmin,
      { 'If-Match': 'null_etag' },
    );
    if (res.status === 412) {
      return { ok: false, conflict: true };
    }
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`Failed to persist initial admin credentials (${res.status})`);
    }
    return { ok: true };
  }

  async saveAdminState(nextAdmin) {
    const res = await this._rtdbRequest('PUT', 'luna/admin_internal/credentials.json', nextAdmin);
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`Failed to update admin credentials (${res.status})`);
    }
  }

  async listVersions() {
    const res = await this._rtdbRequest('GET', 'luna/versions.json');
    if (res.status !== 200 || !res.data || typeof res.data !== 'object') return [];
    const out = [];
    for (const [id, val] of Object.entries(res.data)) {
      if (val && typeof val === 'object') {
        out.push({ ...val, id });
      }
    }
    return out;
  }

  async putVersion(id, entry) {
    const safeId = encodeURIComponent(id);
    const res = await this._rtdbRequest('PUT', `luna/versions/${safeId}.json`, entry);
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`Failed to write release (${res.status})`);
    }
    return { ...entry, id };
  }

  async deleteVersion(id) {
    const safeId = encodeURIComponent(id);
    const res = await this._rtdbRequest('DELETE', `luna/versions/${safeId}.json`);
    return res.status >= 200 && res.status < 300;
  }

  async listTelemetry() {
    const res = await this._rtdbRequest('GET', 'luna/telemetry/events.json');
    if (res.status !== 200 || !res.data || typeof res.data !== 'object') return {};
    return res.data;
  }

  async getApiKeyPresence() {
    const res = await this._rtdbRequest('GET', 'luna/config/apiKey.json');
    return res.status === 200 && typeof res.data === 'string' && res.data.trim().length > 0;
  }

  async saveApiKey(nextKey) {
    const res = await this._rtdbRequest('PUT', 'luna/config/apiKey.json', String(nextKey || '').trim());
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`Failed to save API key (${res.status})`);
    }
  }

  async getRateBucket(key) {
    return this._rateLimits[key] ? { ...this._rateLimits[key] } : null;
  }

  async saveRateBucket(key, bucket) {
    this._rateLimits[key] = { ...bucket };
  }
}

class AdminGateway {
  constructor(options = {}) {
    this.store = options.store || new InMemoryStateStore();
    this.hmacSecret = options.hmacSecret || process.env.LUNA_ADMIN_HMAC_SECRET || crypto.randomBytes(32).toString('hex');
    this.tokenTtlSeconds = options.tokenTtlSeconds || 3600;
    this.maxFailedAttempts = options.maxFailedAttempts || 5;
    this.lockoutSeconds = options.lockoutSeconds || 300;
    this.nowFn = options.nowFn || (() => Date.now());
  }

  _signAdminToken({ passwordVersion, scope = ['versions', 'telemetry', 'ai_config'] }) {
    const iat = Math.floor(this.nowFn() / 1000);
    const exp = iat + this.tokenTtlSeconds;
    const payload = {
      aud: 'luna-admin',
      pwdVer: passwordVersion,
      scope,
      iat,
      exp,
      jti: crypto.randomUUID(),
    };
    const encoded = base64UrlEncode(JSON.stringify(payload));
    const sig = base64UrlEncode(
      crypto.createHmac('sha256', this.hmacSecret).update(encoded).digest(),
    );
    return { token: `${encoded}.${sig}`, expiresAt: new Date(exp * 1000).toISOString() };
  }

  _verifyAdminToken(token, currentAdmin) {
    if (!token || !currentAdmin) return { ok: false, reason: 'missing_token_or_unconfigured' };
    const parts = token.split('.');
    if (parts.length !== 2) return { ok: false, reason: 'malformed_token' };
    const [encoded, sig] = parts;
    const expectedSig = base64UrlEncode(
      crypto.createHmac('sha256', this.hmacSecret).update(encoded).digest(),
    );
    const a = Buffer.from(sig);
    const b = Buffer.from(expectedSig);
    if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) {
      return { ok: false, reason: 'invalid_signature' };
    }
    let payload;
    try {
      payload = JSON.parse(base64UrlDecode(encoded).toString('utf8'));
    } catch {
      return { ok: false, reason: 'invalid_payload' };
    }
    const nowSec = Math.floor(this.nowFn() / 1000);
    if (payload.aud !== 'luna-admin') return { ok: false, reason: 'invalid_audience' };
    if (typeof payload.exp !== 'number' || payload.exp <= nowSec) {
      return { ok: false, reason: 'token_expired' };
    }
    if (payload.pwdVer !== currentAdmin.passwordVersion) {
      return { ok: false, reason: 'password_changed' };
    }
    return { ok: true, payload };
  }

  async _requireAdminSession(req) {
    const admin = await this.store.getAdminState();
    if (!admin) {
      return { ok: false, status: 403, error: 'Shared admin password has not been set up yet' };
    }
    const rawHeader = req.headers['x-luna-admin-token'] || req.headers['X-Luna-Admin-Token'] || '';
    const token = String(rawHeader).trim();
    const check = this._verifyAdminToken(token, admin);
    if (!check.ok) {
      return { ok: false, status: 401, error: `Admin session rejected: ${check.reason}` };
    }
    return { ok: true, admin, session: check.payload };
  }

  async handle({ method, path: reqPath, headers = {}, body = null, clientIp = '127.0.0.1' }) {
    const json = (status, data, extraHeaders = {}) => ({
      status,
      headers: { 'content-type': 'application/json', ...extraHeaders },
      body: data,
    });

    const normMethod = String(method || 'GET').toUpperCase();

    if (normMethod === 'GET' && reqPath === '/health') {
      return json(200, { ok: true, service: 'luna-admin-gateway' });
    }

    if (normMethod === 'GET' && reqPath === '/versions') {
      const list = await this.store.listVersions();
      return json(200, { versions: list });
    }

    if (normMethod === 'GET' && reqPath === '/admin/status') {
      const admin = await this.store.getAdminState();
      return json(200, {
        configured: Boolean(admin),
        passwordVersion: admin ? admin.passwordVersion : 0,
      });
    }

    // One-time atomic shared password setup from any phone before rollout
    if (normMethod === 'POST' && reqPath === '/admin/setup') {
      const password = String(body?.password || '');
      if (password.length < 8) {
        return json(400, { error: 'Admin password must be at least 8 characters' });
      }
      const { saltHex, hashHex } = hashPasswordScrypt(password);
      const created = await this.store.createAdminStateAtomic({
        passwordHash: hashHex,
        passwordSalt: saltHex,
        passwordVersion: 1,
        updatedAt: new Date(this.nowFn()).toISOString(),
      });
      if (!created.ok) {
        return json(409, { error: 'Shared admin password is already configured; sign in instead' });
      }
      const issued = this._signAdminToken({ passwordVersion: 1 });
      return json(201, {
        configured: true,
        passwordVersion: 1,
        adminToken: issued.token,
        expiresAt: issued.expiresAt,
      });
    }

    // Shared password verification for every phone (including the device that set it)
    if (normMethod === 'POST' && reqPath === '/admin/login') {
      const bucketKey = `login:${clientIp}:${String(body?.deviceId || 'default')}`;
      const nowMs = this.nowFn();
      const bucket = (await this.store.getRateBucket(bucketKey)) || { failed: 0, lockUntilMs: 0 };
      if (bucket.lockUntilMs > nowMs) {
        const retryAfter = Math.ceil((bucket.lockUntilMs - nowMs) / 1000);
        return json(
          429,
          { error: 'Too many failed admin password attempts', retryAfterSeconds: retryAfter },
          { 'retry-after': String(retryAfter) },
        );
      }

      const admin = await this.store.getAdminState();
      if (!admin) {
        return json(403, { error: 'Shared admin password has not been set up yet' });
      }
      const password = String(body?.password || '');
      const valid = verifyPasswordScrypt(password, admin.passwordSalt, admin.passwordHash);
      if (!valid) {
        const failed = bucket.failed + 1;
        const lockUntilMs = failed >= this.maxFailedAttempts ? nowMs + this.lockoutSeconds * 1000 : 0;
        await this.store.saveRateBucket(bucketKey, { failed, lockUntilMs });
        if (lockUntilMs > nowMs) {
          return json(
            429,
            { error: 'Too many failed admin password attempts', retryAfterSeconds: this.lockoutSeconds },
            { 'retry-after': String(this.lockoutSeconds) },
          );
        }
        return json(401, { error: 'Invalid admin password' });
      }

      await this.store.saveRateBucket(bucketKey, { failed: 0, lockUntilMs: 0 });
      const issued = this._signAdminToken({ passwordVersion: admin.passwordVersion });
      return json(200, {
        adminToken: issued.token,
        expiresAt: issued.expiresAt,
        passwordVersion: admin.passwordVersion,
      });
    }

    // Change shared password from any unlocked phone: requires active session + current password
    if (normMethod === 'POST' && reqPath === '/admin/change-password') {
      const auth = await this._requireAdminSession({ headers });
      if (!auth.ok) return json(auth.status, { error: auth.error });

      const currentPassword = String(body?.currentPassword || '');
      const newPassword = String(body?.newPassword || '');
      if (!verifyPasswordScrypt(currentPassword, auth.admin.passwordSalt, auth.admin.passwordHash)) {
        return json(401, { error: 'Current admin password is incorrect' });
      }
      if (newPassword.length < 8) {
        return json(400, { error: 'New admin password must be at least 8 characters' });
      }
      if (currentPassword === newPassword) {
        return json(400, { error: 'New password must differ from current password' });
      }
      const nextVersion = auth.admin.passwordVersion + 1;
      const { saltHex, hashHex } = hashPasswordScrypt(newPassword);
      await this.store.saveAdminState({
        passwordHash: hashHex,
        passwordSalt: saltHex,
        passwordVersion: nextVersion,
        updatedAt: new Date(this.nowFn()).toISOString(),
      });
      const issued = this._signAdminToken({ passwordVersion: nextVersion });
      return json(200, {
        passwordVersion: nextVersion,
        adminToken: issued.token,
        expiresAt: issued.expiresAt,
      });
    }

    // ── Privileged Admin Endpoints (require valid active adminToken matching pwdVer) ──
    if (normMethod === 'POST' && reqPath === '/admin/versions') {
      const auth = await this._requireAdminSession({ headers });
      if (!auth.ok) return json(auth.status, { error: auth.error });

      const version = String(body?.version || '').trim();
      const notes = String(body?.notes || body?.description || '').trim();
      const url = String(body?.url || body?.downloadUrl || '').trim();
      if (!version || !url) {
        return json(400, { error: 'version and url are required' });
      }
      const id = String(body?.id || `v_${crypto.randomUUID().slice(0, 8)}`);
      const nowIso = new Date(this.nowFn()).toISOString();
      const saved = await this.store.putVersion(id, {
        version,
        description: notes,
        notes,
        url,
        date: nowIso,
        createdAt: nowIso,
      });
      return json(201, saved);
    }

    if (normMethod === 'PUT' && reqPath.startsWith('/admin/versions/')) {
      const auth = await this._requireAdminSession({ headers });
      if (!auth.ok) return json(auth.status, { error: auth.error });

      const id = decodeURIComponent(reqPath.slice('/admin/versions/'.length)).trim();
      if (!id) return json(400, { error: 'Missing release id' });
      const version = String(body?.version || '').trim();
      const notes = String(body?.notes || body?.description || '').trim();
      const url = String(body?.url || body?.downloadUrl || '').trim();
      if (!version || !url) return json(400, { error: 'version and url are required' });
      const nowIso = new Date(this.nowFn()).toISOString();
      const saved = await this.store.putVersion(id, {
        version,
        description: notes,
        notes,
        url,
        date: nowIso,
        updatedAt: nowIso,
      });
      return json(200, saved);
    }

    if (normMethod === 'DELETE' && reqPath.startsWith('/admin/versions/')) {
      const auth = await this._requireAdminSession({ headers });
      if (!auth.ok) return json(auth.status, { error: auth.error });

      const id = decodeURIComponent(reqPath.slice('/admin/versions/'.length)).trim();
      const deleted = await this.store.deleteVersion(id);
      if (!deleted) return json(404, { error: 'Version entry not found' });
      return json(200, { deleted: true, id });
    }

    if (normMethod === 'GET' && reqPath === '/admin/telemetry') {
      const auth = await this._requireAdminSession({ headers });
      if (!auth.ok) return json(auth.status, { error: auth.error });
      const events = await this.store.listTelemetry();
      return json(200, { events });
    }

    if (normMethod === 'GET' && reqPath === '/admin/config/ai') {
      const auth = await this._requireAdminSession({ headers });
      if (!auth.ok) return json(auth.status, { error: auth.error });
      const hasApiKey = await this.store.getApiKeyPresence();
      return json(200, { hasApiKey });
    }

    if (normMethod === 'PUT' && reqPath === '/admin/config/ai') {
      const auth = await this._requireAdminSession({ headers });
      if (!auth.ok) return json(auth.status, { error: auth.error });
      const nextKey = String(body?.deepseekApiKey || '').trim();
      if (nextKey.length < 10) {
        return json(400, { error: 'Invalid API key' });
      }
      await this.store.saveApiKey(nextKey);
      return json(200, { updated: true, hasApiKey: true });
    }

    return json(404, { error: 'Not found' });
  }
}

module.exports = {
  AdminGateway,
  InMemoryStateStore,
  FileStateStore,
  FirebaseRtdbStateStore,
  hashPasswordScrypt,
  verifyPasswordScrypt,
};
