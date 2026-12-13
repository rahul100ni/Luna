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

function isValidSixDigitPin(pin) {
  return typeof pin === 'string' && /^\d{6}$/.test(pin);
}

function maskSecret(raw) {
  const trimmed = String(raw || '').trim();
  if (!trimmed) return '';
  if (trimmed.length <= 8) return '••••';
  return `${trimmed.slice(0, 3)}••••${trimmed.slice(-4)}`;
}

function sha256Hex(value) {
  return crypto.createHash('sha256').update(String(value || '')).digest('hex');
}

function hashSecretScrypt(secret, saltHex = null) {
  const salt = saltHex ? Buffer.from(saltHex, 'hex') : crypto.randomBytes(16);
  const derived = crypto.scryptSync(secret, salt, 64, { N: 16384, r: 8, p: 1 });
  return {
    saltHex: salt.toString('hex'),
    hashHex: derived.toString('hex'),
  };
}

function verifySecretScrypt(secret, saltHex, expectedHashHex) {
  if (!secret || !saltHex || !expectedHashHex) return false;
  try {
    const salt = Buffer.from(saltHex, 'hex');
    const actual = crypto.scryptSync(secret, salt, 64, { N: 16384, r: 8, p: 1 });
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
      adminRev: initial.admin ? 1 : 0,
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

  async getAdminStateWithEtag() {
    return {
      admin: this.state.admin ? { ...this.state.admin } : null,
      etag: this.state.admin ? String(this.state.adminRev) : 'null_etag',
    };
  }

  async createAdminStateAtomic(nextAdmin) {
    let result = { ok: false, conflict: true };
    const run = this._setupChain.then(async () => {
      if (this.state.admin) {
        result = { ok: false, conflict: true };
        return;
      }
      this.state.adminRev += 1;
      this.state.admin = { ...nextAdmin };
      result = { ok: true };
    });
    this._setupChain = run.catch(() => {});
    await run;
    return result;
  }

  async compareAndSwapAdminState(nextAdmin, expectedEtag) {
    let result = { ok: false, conflict: true };
    const run = this._setupChain.then(async () => {
      const currentEtag = this.state.admin ? String(this.state.adminRev) : 'null_etag';
      if (currentEtag !== expectedEtag) {
        result = { ok: false, conflict: true };
        return;
      }
      this.state.adminRev += 1;
      this.state.admin = { ...nextAdmin };
      result = { ok: true };
    });
    this._setupChain = run.catch(() => {});
    await run;
    return result;
  }

  async saveAdminState(nextAdmin) {
    this.state.adminRev += 1;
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

  async getApiKeyMetadata() {
    const trimmed = String(this.state.apiKey || '').trim();
    return {
      hasApiKey: Boolean(trimmed),
      maskedKey: maskSecret(trimmed),
    };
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
          adminRev: parsed.adminRev || (parsed.admin ? 1 : 0),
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

  async compareAndSwapAdminState(nextAdmin, expectedEtag) {
    const res = await super.compareAndSwapAdminState(nextAdmin, expectedEtag);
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

  async getAdminStateWithEtag() {
    const res = await this._rtdbRequest(
      'GET',
      'luna/admin_internal/credentials.json',
      undefined,
      { 'X-Firebase-ETag': 'true' },
    );
    const etag = res.headers?.etag || res.headers?.ETag || 'null_etag';
    if (res.status !== 200 || !res.data || typeof res.data !== 'object') {
      return { admin: null, etag };
    }
    return { admin: res.data, etag };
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

  async compareAndSwapAdminState(nextAdmin, expectedEtag) {
    const res = await this._rtdbRequest(
      'PUT',
      'luna/admin_internal/credentials.json',
      nextAdmin,
      { 'If-Match': expectedEtag || 'null_etag' },
    );
    if (res.status === 412) {
      return { ok: false, conflict: true };
    }
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`Failed to update admin credentials (${res.status})`);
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
    if (res.status !== 200) {
      throw new Error(`Failed to fetch telemetry (${res.status})`);
    }
    if (!res.data || typeof res.data !== 'object') return {};
    return res.data;
  }

  async getApiKeyPresence() {
    const meta = await this.getApiKeyMetadata();
    return meta.hasApiKey;
  }

  async getApiKeyMetadata() {
    const res = await this._rtdbRequest('GET', 'luna/config/apiKey.json');
    if (res.status !== 200) {
      throw new Error(`Failed to check AI key status (${res.status})`);
    }
    const raw = typeof res.data === 'string' ? res.data.trim() : '';
    return {
      hasApiKey: raw.length > 0,
      maskedKey: maskSecret(raw),
    };
  }

  async saveApiKey(nextKey) {
    const res = await this._rtdbRequest('PUT', 'luna/config/apiKey.json', String(nextKey || '').trim());
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`Failed to save API key (${res.status})`);
    }
  }

  async getRateBucket(key) {
    const safeKey = sha256Hex(key);
    const res = await this._rtdbRequest('GET', `luna/admin_internal/rate_limits/${safeKey}.json`);
    if (res.status !== 200 || !res.data || typeof res.data !== 'object') {
      return this._rateLimits[safeKey] ? { ...this._rateLimits[safeKey] } : null;
    }
    this._rateLimits[safeKey] = { ...res.data };
    return { ...res.data };
  }

  async saveRateBucket(key, bucket) {
    const safeKey = sha256Hex(key);
    this._rateLimits[safeKey] = { ...bucket };
    const res = await this._rtdbRequest('PUT', `luna/admin_internal/rate_limits/${safeKey}.json`, bucket);
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`Failed to persist admin rate limit (${res.status})`);
    }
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
      const authMode = !admin
        ? 'unconfigured'
        : (admin.authMode === 'pin' || (admin.pinHash && admin.pinSalt) ? 'pin' : 'password');
      return json(200, {
        configured: Boolean(admin),
        authMode,
        requiresPinMigration: authMode === 'password',
        passwordVersion: admin ? admin.passwordVersion : 0,
      });
    }

    const resolveAuthMode = (admin) => {
      if (!admin) return 'unconfigured';
      return admin.authMode === 'pin' || (admin.pinHash && admin.pinSalt) ? 'pin' : 'password';
    };

    const rateBucketsFor = (ip) => [
      { key: `ip:${ip}`, max: this.maxFailedAttempts },
      { key: 'global:admin_auth', max: Math.max(this.maxFailedAttempts * 3, 10) },
    ];

    const checkRateLocked = async () => {
      const nowMs = this.nowFn();
      for (const spec of rateBucketsFor(clientIp)) {
        const bucket = await this.store.getRateBucket(spec.key);
        if (bucket && bucket.lockUntilMs > nowMs) {
          return Math.ceil((bucket.lockUntilMs - nowMs) / 1000);
        }
      }
      return 0;
    };

    const recordAuthFailure = async () => {
      const nowMs = this.nowFn();
      let lockSeconds = 0;
      let minRemaining = this.maxFailedAttempts;
      for (const spec of rateBucketsFor(clientIp)) {
        const prev = (await this.store.getRateBucket(spec.key)) || { failed: 0, lockUntilMs: 0 };
        const baseFailed = prev.lockUntilMs > 0 && prev.lockUntilMs <= nowMs ? 0 : (prev.failed || 0);
        const failed = baseFailed + 1;
        const lockUntilMs = failed >= spec.max ? nowMs + this.lockoutSeconds * 1000 : 0;
        await this.store.saveRateBucket(spec.key, { failed, lockUntilMs });
        if (lockUntilMs > nowMs) {
          lockSeconds = Math.max(lockSeconds, this.lockoutSeconds);
        }
        minRemaining = Math.min(minRemaining, Math.max(0, spec.max - failed));
      }
      return { lockSeconds, remainingAttempts: minRemaining };
    };

    const clearAuthFailures = async () => {
      for (const spec of rateBucketsFor(clientIp)) {
        await this.store.saveRateBucket(spec.key, { failed: 0, lockUntilMs: 0 });
      }
    };

    // One-time atomic shared 6-digit PIN setup before rollout
    if (normMethod === 'POST' && (reqPath === '/admin/setup-pin' || reqPath === '/admin/setup')) {
      const pin = body?.pin;
      if (!isValidSixDigitPin(pin)) {
        return json(400, { error: 'Shared admin PIN must be exactly 6 digits.' });
      }
      const { saltHex, hashHex } = hashSecretScrypt(pin);
      const created = await this.store.createAdminStateAtomic({
        authMode: 'pin',
        pinHash: hashHex,
        pinSalt: saltHex,
        passwordVersion: 1,
        updatedAt: new Date(this.nowFn()).toISOString(),
      });
      if (!created.ok) {
        return json(409, { error: 'Shared admin credential is already configured; sign in instead.' });
      }
      const issued = this._signAdminToken({ passwordVersion: 1 });
      return json(201, {
        configured: true,
        authMode: 'pin',
        requiresPinMigration: false,
        passwordVersion: 1,
        adminToken: issued.token,
        expiresAt: issued.expiresAt,
      });
    }

    // One-time atomic migration from existing v1.2.24 beta shared password -> 6-digit PIN
    if (normMethod === 'POST' && reqPath === '/admin/migrate-to-pin') {
      const lockedFor = await checkRateLocked();
      if (lockedFor > 0) {
        return json(
          429,
          { error: 'Too many incorrect attempts. Try again shortly.', retryAfterSeconds: lockedFor },
          { 'retry-after': String(lockedFor) },
        );
      }

      const { admin, etag } = await this.store.getAdminStateWithEtag();
      if (!admin) {
        return json(403, { error: 'Shared admin credential has not been set up yet.' });
      }
      if (resolveAuthMode(admin) === 'pin') {
        return json(409, { error: 'Admin has already migrated to the 6-digit PIN.' });
      }

      const currentPassword = String(body?.currentPassword || '');
      const newPin = body?.newPin;
      if (!verifySecretScrypt(currentPassword, admin.passwordSalt, admin.passwordHash)) {
        const fail = await recordAuthFailure();
        if (fail.lockSeconds > 0) {
          return json(
            429,
            { error: 'Too many incorrect attempts.', retryAfterSeconds: fail.lockSeconds },
            { 'retry-after': String(fail.lockSeconds) },
          );
        }
        return json(401, {
          error: 'Current shared password is incorrect.',
          remainingAttempts: fail.remainingAttempts,
        });
      }
      if (!isValidSixDigitPin(newPin)) {
        return json(400, { error: 'New admin PIN must be exactly 6 digits.' });
      }

      const nextVersion = Number(admin.passwordVersion || 1) + 1;
      const nowIso = new Date(this.nowFn()).toISOString();
      const { saltHex, hashHex } = hashSecretScrypt(newPin);
      const swapped = await this.store.compareAndSwapAdminState(
        {
          authMode: 'pin',
          pinHash: hashHex,
          pinSalt: saltHex,
          passwordVersion: nextVersion,
          migratedFromPasswordAt: nowIso,
          updatedAt: nowIso,
        },
        etag,
      );
      if (!swapped.ok) {
        return json(409, { error: 'Admin migration already completed on another device.' });
      }

      await clearAuthFailures();
      const issued = this._signAdminToken({ passwordVersion: nextVersion });
      return json(200, {
        configured: true,
        authMode: 'pin',
        requiresPinMigration: false,
        passwordVersion: nextVersion,
        adminToken: issued.token,
        expiresAt: issued.expiresAt,
      });
    }

    // Shared PIN (or pre-migration beta password) verification across all devices
    if (normMethod === 'POST' && reqPath === '/admin/login') {
      const lockedFor = await checkRateLocked();
      if (lockedFor > 0) {
        return json(
          429,
          { error: 'Too many incorrect PIN attempts.', retryAfterSeconds: lockedFor },
          { 'retry-after': String(lockedFor) },
        );
      }

      const admin = await this.store.getAdminState();
      if (!admin) {
        return json(403, { error: 'Shared admin PIN has not been set up yet.' });
      }
      const authMode = resolveAuthMode(admin);

      if (authMode === 'password') {
        if (body?.pin !== undefined && body?.password === undefined) {
          return json(409, {
            error: 'Enter your current shared password once to switch to the 6-digit PIN.',
            requiresPinMigration: true,
          });
        }
        const password = String(body?.password || '');
        const validPwd = verifySecretScrypt(password, admin.passwordSalt, admin.passwordHash);
        if (!validPwd) {
          const fail = await recordAuthFailure();
          if (fail.lockSeconds > 0) {
            return json(
              429,
              { error: 'Too many failed admin attempts.', retryAfterSeconds: fail.lockSeconds },
              { 'retry-after': String(fail.lockSeconds) },
            );
          }
          return json(401, {
            error: 'Incorrect shared password.',
            remainingAttempts: fail.remainingAttempts,
          });
        }
        await clearAuthFailures();
        const issued = this._signAdminToken({ passwordVersion: admin.passwordVersion });
        return json(200, {
          adminToken: issued.token,
          expiresAt: issued.expiresAt,
          passwordVersion: admin.passwordVersion,
          authMode: 'password',
          requiresPinMigration: true,
        });
      }

      const pin = body?.pin;
      if (!isValidSixDigitPin(pin)) {
        return json(400, { error: 'Enter the 6-digit admin PIN.' });
      }
      const validPin = verifySecretScrypt(pin, admin.pinSalt, admin.pinHash);
      if (!validPin) {
        const fail = await recordAuthFailure();
        if (fail.lockSeconds > 0) {
          return json(
            429,
            { error: 'Too many incorrect PIN attempts.', retryAfterSeconds: fail.lockSeconds },
            { 'retry-after': String(fail.lockSeconds) },
          );
        }
        return json(401, {
          error: 'Incorrect PIN.',
          remainingAttempts: fail.remainingAttempts,
        });
      }

      await clearAuthFailures();
      const issued = this._signAdminToken({ passwordVersion: admin.passwordVersion });
      return json(200, {
        adminToken: issued.token,
        expiresAt: issued.expiresAt,
        passwordVersion: admin.passwordVersion,
        authMode: 'pin',
        requiresPinMigration: false,
      });
    }

    // Rotate shared 6-digit PIN from any unlocked phone: requires session + currentPin + CAS bump
    if (normMethod === 'POST' && reqPath === '/admin/change-pin') {
      const auth = await this._requireAdminSession({ headers });
      if (!auth.ok) return json(auth.status, { error: auth.error });

      const lockedFor = await checkRateLocked();
      if (lockedFor > 0) {
        return json(
          429,
          { error: 'Too many incorrect PIN attempts.', retryAfterSeconds: lockedFor },
          { 'retry-after': String(lockedFor) },
        );
      }

      if (resolveAuthMode(auth.admin) !== 'pin') {
        return json(409, { error: 'Upgrade password to 6-digit PIN first.' });
      }

      const currentPin = body?.currentPin;
      const newPin = body?.newPin;
      if (!isValidSixDigitPin(currentPin) || !isValidSixDigitPin(newPin)) {
        return json(400, { error: 'Both current and new PINs must be 6 digits.' });
      }
      const { admin: latestAdmin, etag } = await this.store.getAdminStateWithEtag();
      if (!latestAdmin || !verifySecretScrypt(currentPin, latestAdmin.pinSalt, latestAdmin.pinHash)) {
        const fail = await recordAuthFailure();
        if (fail.lockSeconds > 0) {
          return json(
            429,
            { error: 'Too many incorrect PIN attempts.', retryAfterSeconds: fail.lockSeconds },
            { 'retry-after': String(fail.lockSeconds) },
          );
        }
        return json(401, {
          error: 'Current admin PIN is incorrect.',
          remainingAttempts: fail.remainingAttempts,
        });
      }
      if (currentPin === newPin) {
        return json(400, { error: 'New PIN must differ from current PIN.' });
      }

      const nextVersion = Number(latestAdmin.passwordVersion || 1) + 1;
      const { saltHex, hashHex } = hashSecretScrypt(newPin);
      const swapped = await this.store.compareAndSwapAdminState(
        {
          authMode: 'pin',
          pinHash: hashHex,
          pinSalt: saltHex,
          passwordVersion: nextVersion,
          updatedAt: new Date(this.nowFn()).toISOString(),
        },
        etag,
      );
      if (!swapped.ok) {
        return json(409, { error: 'Admin PIN changed concurrently; unlock with new PIN.' });
      }
      await clearAuthFailures();
      const issued = this._signAdminToken({ passwordVersion: nextVersion });
      return json(200, {
        authMode: 'pin',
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
      try {
        const events = await this.store.listTelemetry();
        return json(200, { events });
      } catch {
        return json(502, { error: 'Unable to load telemetry right now' });
      }
    }

    if (normMethod === 'GET' && reqPath === '/admin/config/ai') {
      const auth = await this._requireAdminSession({ headers });
      if (!auth.ok) return json(auth.status, { error: auth.error });
      try {
        const meta = typeof this.store.getApiKeyMetadata === 'function'
          ? await this.store.getApiKeyMetadata()
          : { hasApiKey: await this.store.getApiKeyPresence(), maskedKey: '' };
        return json(200, {
          hasApiKey: Boolean(meta.hasApiKey),
          maskedKey: meta.maskedKey || '',
        });
      } catch {
        return json(502, { error: 'Unable to check AI key configuration' });
      }
    }

    if (normMethod === 'PUT' && reqPath === '/admin/config/ai') {
      const auth = await this._requireAdminSession({ headers });
      if (!auth.ok) return json(auth.status, { error: auth.error });
      const nextKey = String(body?.deepseekApiKey || '').trim();
      if (nextKey.length < 10 || /\s/.test(nextKey)) {
        return json(400, { error: 'Invalid API key' });
      }
      await this.store.saveApiKey(nextKey);
      return json(200, {
        updated: true,
        hasApiKey: true,
        maskedKey: maskSecret(nextKey),
      });
    }

    return json(404, { error: 'Not found' });
  }
}

module.exports = {
  AdminGateway,
  InMemoryStateStore,
  FileStateStore,
  FirebaseRtdbStateStore,
  hashSecretScrypt,
  verifySecretScrypt,
  isValidSixDigitPin,
};
