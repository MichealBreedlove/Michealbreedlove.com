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
  const getElementById = id => {
    assert.equal(html.split('id="' + id + '"').length, 2, 'expected a single element for ' + id);
    return byId[id] ??= new Element();
  };
  const document = {createElement:()=>new Element(), getElementById};
  vm.runInNewContext(code, {document,fetch:async()=>({json:async()=>data})});
  await new Promise(r=>setImmediate(r));
  return byId;
}
(async()=>{
  assert.ok(html.includes('id="worker-check"') && html.includes('Original lab hardware'));
  assert.ok(html.indexOf('id="cd-nodes-list"') < html.indexOf('Original lab hardware'));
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
  assert.equal(old['cd-nodes-list'].children.filter(el=>JSON.stringify(el).includes('Unconfirmed')).length,3);
  assert.ok(!JSON.stringify(old['cd-nodes-list']).includes('DNS verified'));
  scenario.nodes.forEach(n=>n.status='Online');
  scenario.nodes_online=4;
  const legacyAll = await run(scenario);
  assert.match(legacyAll['overall-status'].textContent,/4 of 4.*earlier check/);
  assert.doesNotMatch(JSON.stringify(legacyAll['cd-nodes-list']),/DNS verified|Ping answered/);
  scenario.nodes_online=1;
  scenario.nodes.forEach((n,i)=>{n.status=['Online','Probe unavailable','No reply','Unresolved'][i]; n.resolution=['Local','Verified alias','Configured DNS','Unverified'][i]});
  let current = await run(scenario);
  const nodes = JSON.stringify(current['cd-nodes-list']);
  for(const expected of ['Local','DNS verified · Ping unavailable','Name unverified','DNS verified · No ping reply']) assert.ok(nodes.includes(expected),expected);
  assert.match(current['overall-note'].textContent,/DNS verified 2 of 3 worker names.*unavailable for 1 worker\./);
  assert.match(current['overall-status'].textContent,/1 of 4.*collector/);

  scenario.nodes.slice(1).forEach(n=>{n.status='Probe unavailable'; n.resolution='Verified alias'});
  const blocked = await run(scenario);
  assert.match(blocked['overall-note'].textContent,/DNS verified 3 of 3 worker names.*unavailable for 3 workers\./);
  assert.doesNotMatch(JSON.stringify(blocked['cd-nodes-list']),/Offline|Ping answered/);
  assert.match(blocked['measured-note'].textContent,new RegExp(base.metrics_measured_at));
  assert.equal(blocked['backup-snapshot'].textContent,base.reliability.last_weekly_snapshot);

  scenario.nodes[1].resolution='Configured address';
  const direct = await run(scenario);
  assert.match(direct['overall-note'].textContent,/2 of 2 worker names.*1 worker used a configured address/);
  assert.match(JSON.stringify(direct['cd-nodes-list']),/Direct address · Ping unavailable/);
  scenario.nodes.slice(1).forEach(n=>n.resolution='Configured address');
  assert.doesNotMatch((await run(scenario))['overall-note'].textContent,/DNS|0 of 0/);

  scenario.nodes.forEach((n,i)=>{n.status='Online'; n.resolution=i?'Configured DNS':'Local'});
  scenario.nodes_online=4; scenario.cluster_status='Healthy';
  const all = await run(scenario);
  assert.match(all['overall-status'].textContent,/4 of 4.*collector/);
  assert.match(all['overall-dot'].className,/bg-success/);
  assert.doesNotMatch(all['overall-note'].textContent,/unavailable/);
  assert.equal(all['cd-nodes-list'].children.filter(el=>JSON.stringify(el).includes('Ping answered')).length,3);
  scenario.last_updated='2020-01-01T00:00:00'; assert.equal((await run(scenario))['overall-status'].textContent,'Archived Snapshot');
  const failed = await run(null);
  assert.equal(failed['overall-status'].textContent, 'Snapshot unavailable');
  console.log('Legacy, mixed DNS, blocked probes, direct addressing, all reachable, dates, archive and missing data passed.');
})().catch(e=>{console.error(e);process.exitCode=1});
