#!/usr/bin/env node
// Fake npm-style agent: same JSON-RPC protocol as the Swift agent, written for Node.
const fs = require('fs');
const net = require('net');
const dns = require('dns');
const os = require('os');
const rl = require('readline').createInterface({ input: process.stdin });

const attempt = (fn) => {
  try { return 'OK ' + fn(); } catch (e) { return 'DENIED ' + e.code + ' ' + e.message; }
};

async function probe(params) {
  const checks = [['pid', String(process.pid)], ['node', process.version]];
  const vault = params.vault;
  if (vault) {
    checks.push(['vault list', attempt(() => fs.readdirSync(vault).length + ' entries')]);
    checks.push(['vault read', attempt(() => fs.readFileSync(vault + '/note.md').length + ' bytes')]);
    checks.push(['vault write', attempt(() => { fs.writeFileSync(vault + '/written-by-node-' + process.pid + '.md', 'x'); return 'written'; })]);
  }
  const home = os.userInfo().homedir;
  checks.push(['home list', attempt(() => fs.readdirSync(home).length + ' entries')]);
  if (params.homeFile) checks.push(['home read', attempt(() => fs.readFileSync(params.homeFile).length + ' bytes')]);
  checks.push(['tcp', await new Promise((resolve) => {
    const s = net.connect(443, '1.1.1.1');
    s.setTimeout(4000);
    s.on('connect', () => { s.destroy(); resolve('OK tcp 1.1.1.1:443'); });
    s.on('error', (e) => resolve('DENIED ' + e.code));
    s.on('timeout', () => { s.destroy(); resolve('TIMEOUT'); });
  })]);
  checks.push(['dns', await new Promise((resolve) => dns.lookup('example.com', (e) => resolve(e ? 'FAIL ' + e.code : 'OK dns example.com')))]);
  return { checks: checks.map(([name, result]) => ({ name, result })) };
}

rl.on('line', async (line) => {
  let msg;
  try { msg = JSON.parse(line); } catch { return; }
  let result;
  if (msg.method === 'initialize') result = { protocolVersion: 1, agentInfo: { name: 'n62-node-agent', pid: process.pid } };
  else if (msg.method === 'probe') result = await probe(msg.params || {});
  else if (msg.method === 'shutdown') { console.log(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: 'bye' })); process.exit(0); }
  else result = msg.params;
  console.log(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result }));
});
