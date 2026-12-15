// One HTTPS request, directly or through an HTTP proxy with CONNECT, for the thread fetchers (GitHub and Gerrit). Node 18+, no packages.
// Node's built-in fetch ignores proxy settings, so this tunnels through $HTTPS_PROXY itself (honouring $NO_PROXY).
import https from 'node:https';
import http from 'node:http';
import tls from 'node:tls';

export function viaProxy(host) {
  const p = process.env.HTTPS_PROXY || process.env.https_proxy;
  if (!p) return null;
  const no = (process.env.NO_PROXY || process.env.no_proxy || '').split(',').map((s) => s.trim().replace(/^\./, '')).filter(Boolean);
  if (no.some((n) => n === '*' || host === n || host.endsWith('.' + n))) return null;
  return new URL(p.includes('://') ? p : 'http://' + p);
}

// One HTTPS request, directly or through an HTTP proxy with CONNECT. Resolves { status, body }.
export function request(method, host, urlPath, headers, payload) {
  return new Promise((resolve, reject) => {
    const send = (extra) => {
      const req = https.request({ host, port: 443, method, path: urlPath, headers: { 'User-Agent': 'review-loop', ...headers }, ...extra }, (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => resolve({ status: res.statusCode, body: Buffer.concat(chunks).toString('utf8') }));
      });
      req.on('error', reject);
      req.setTimeout(30000, () => req.destroy(new Error(`no answer from ${host} within 30 s ` + (proxy
        ? `(through the proxy ${proxy.hostname}:${proxy.port}: is it the right one?)`
        : '(connecting directly: if this server needs a proxy here, set HTTPS_PROXY)'))));
      if (payload) req.write(payload);
      req.end();
    };
    const proxy = viaProxy(host);
    if (!proxy) { send({}); return; }
    const connectHeaders = { Host: `${host}:443` };
    if (proxy.username) connectHeaders['Proxy-Authorization'] = 'Basic ' + Buffer.from(`${decodeURIComponent(proxy.username)}:${decodeURIComponent(proxy.password)}`).toString('base64');
    const connect = http.request({ host: proxy.hostname, port: proxy.port || 80, method: 'CONNECT', path: `${host}:443`, headers: connectHeaders });
    connect.on('connect', (res, socket) => {
      if (res.statusCode !== 200) { socket.destroy(); reject(new Error(`the proxy answered CONNECT with ${res.statusCode}`)); return; }
      // The connection comes from the agent's createConnection: the request-level option of that name is ignored when an agent is in use.
      const agent = new https.Agent({ keepAlive: false });
      agent.createConnection = () => tls.connect({ socket, servername: host });
      send({ agent });
    });
    connect.on('error', reject);
    connect.end();
  });
}
