const fs = require('node:fs'), vm = require('node:vm'), assert = require('node:assert/strict');
const path = require('node:path');
const root = path.resolve(__dirname, '../..');
const html = fs.readFileSync(path.join(root, 'status.html'),'utf8');
const code = [...html.matchAll(/<script[^>]*>([\s\S]*?)<\/script>/g)].map(x => x[1]).find(x => x.includes('dashboard-data.json'));
const base = JSON.parse(fs.readFileSync(path.join(root, 'assets/cluster/dashboard-data.json'),'utf8'));
class Element {
  constructor(){this.children=[]; this.style={}}
  append(...children){ this.children.push(...children) }
}
async function run(data) {
  const byId = {};
  const getElementById = id => byId[id] ??= new Element();
  const document = {createElement:()=>new Element(), getElementById};
  vm.runInNewContext(code, {document,fetch:async()=>({json:async()=>data})});
  await new Promise(r=>setImmediate(r));
  return byId;
}
(async()=>{
  const scenario = JSON.parse(JSON.stringify(base)); scenario.last_updated = new Date().toISOString().slice(0,19);
  scenario.nodes.forEach((n,i)=>{n.status=i?'Offline':'Online';delete n.resolution});
  scenario.nodes_online = 1;
  let old = await run(scenario);
  assert.ok(old['overall-status'].textContent.includes('earlier check'));
  assert.equal(old['cd-nodes-list'].children.length,4);
  assert.ok(old['overall-note'].textContent.includes('three remote DNS records'));
  const pacific = await run({...scenario,last_updated:'2026-12-21T06:42:49'});
  assert.match(pacific['page-updated'].textContent, /Dec 20, 2026.*10:42.*PM.*PST/);
  const summer = await run({...scenario,last_updated:'2026-07-10T07:12:00Z'});
  assert.match(summer['page-updated'].textContent,/Jul 10, 2026.*12:12.*AM.*PDT/);
  assert.ok(JSON.stringify(old['cd-nodes-list']).includes('Unconfirmed'));
  scenario.nodes.forEach((n,i)=>{n.status=['Online','Probe unavailable','No reply','Unresolved'][i]; n.resolution=['Local','Verified alias','Configured DNS','Unverified'][i]});
  let current = await run(scenario);
  const nodes = JSON.stringify(current['cd-nodes-list']);
  for(const expected of ['Local','DNS verified · Ping unavailable','Name unverified','DNS verified · No ping reply']) assert.ok(nodes.includes(expected),expected);
  assert.equal(current['cd-status'].textContent,'Unknown');
  scenario.nodes.forEach(n=>n.status='Online'); scenario.nodes_online=4; scenario.cluster_status='Healthy';
  assert.equal((await run(scenario))['cd-status'].textContent,'All');
  scenario.last_updated='2020-01-01T00:00:00'; assert.equal((await run(scenario))['overall-status'].textContent,'Archived Snapshot');
  console.log('Legacy, mixed DNS/probe, all reachable and archived status cases passed.');
})().catch(e=>{console.error(e);process.exitCode=1});
