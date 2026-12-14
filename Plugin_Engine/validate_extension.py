"""Static contract and migration tests. Requires Python 3 + jsonschema.
Usage: python validate_extension.py /path/to/Audio_Studio_Master_Package_V5.0.zip
Does not run any real audio/plugin executable.
"""
import sys, json, re, zipfile, sqlite3
from pathlib import Path
from jsonschema import Draft202012Validator as V
P=Path(__file__).resolve().parent
load=lambda name:json.loads((P/name).read_text())
checks=[]
def ck(name,condition):
 assert condition,name
 checks.append(name)
base=zipfile.ZipFile(sys.argv[1]); root='Audio_Studio_V5/'
basej=lambda name:json.loads(base.read(root+name))
cmd=load('contracts/plugin_commands.json')['commands']; D=load('contracts/plugin_domain.schema.json'); R=load('contracts/plugin_ipc_request.schema.json'); resp=load('contracts/plugin_ipc_response.schema.json'); event=load('contracts/plugin_event.schema.json'); result=load('contracts/plugin_result_types.json'); st=load('registries/plugin_states.json'); actions=load('registries/plugin_ui_actions.json'); notifications=load('registries/plugin_notifications.json')['events'];
for name,sc in [('domain',D),('request',R),('response',resp),('event',event)]:
 V.check_schema(sc); ck(name+' schema valid',True)
ck('command IDs disjoint from V5',not(set(cmd)&set(basej('contracts/ipc_commands.json')['commands'])))
ck('request alternatives match commands',{s['properties']['method']['const'] for s in R['oneOf']}==set(cmd))
ck('result map matches commands',set(result['byMethod'])==set(cmd) and all(c['resultType'] in D['$defs'] for c in cmd.values()))
for name,rf in result['byMethod'].items():
 V.check_schema({'$schema':D['$schema'],'$defs':D['$defs'],**rf})
ck('all command result references resolvable',all(x['$ref'].split('/')[-1] in D['$defs'] for x in result['byMethod'].values()))
A={x['id'] for x in actions['actions']}; ck('unique action IDs',len(A)==len(actions['actions']) and all(x['command'] in cmd for x in actions['actions']))
ck('notification IDs unique and disjoint V5',len({e['code'] for e in notifications})==len(notifications) and not({e['code'] for e in notifications}&{e['code'] for e in basej('registries/notifications.json')['events']}))
ck('notification actions resolve',all(set(e['actionIds'])<=A for e in notifications))
ck('notification localization placeholders match',all(set(re.findall(r'\{(\w+)\}',e['text'][k]))==set(e['variables']) for e in notifications for k in ('vi','en')))
ck('terminal states have no outgoing transitions',all(not st['job']['transitions'][s] for s in st['job']['terminal']))
ck('all transition targets exist',all(t in st['job']['transitions'] for targets in st['job']['transitions'].values() for t in targets))
dsp=basej('registries/dsp_parameters.json')['effects']; ck('canonical effect IDs match V5',set(D['$defs']['capability']['properties']['effectType']['enum'])=={x['id'] for x in dsp}); ck('canonical parameter IDs match V5',set(D['$defs']['mapping']['properties']['canonicalId']['enum'])=={x['id'] for e in dsp for x in e['parameters']})
def val(x,df):return V({'$schema':D['$schema'],'$defs':D['$defs'],'$ref':'#/$defs/'+df}).is_valid(x)
scan={'requestId':'r1','method':'plugin.scan','idempotencyKey':'k1','payload':{'installationId':'i1','expectedRevision':0}}
ck('scan request accepted',V(R).is_valid(scan)); ck('scan request missing idempotency rejected',not V(R).is_valid({k:v for k,v in scan.items() if k!='idempotencyKey'})); ck('negative expectedRevision rejected',not V(R).is_valid({**scan,'payload':{'installationId':'i1','expectedRevision':-1}}))
par={'requestId':'r2','method':'plugin.setParams','projectId':'p1','revision':2,'idempotencyKey':'k2','payload':{'effectId':'e1','values':{'native.1':.5}}}
ck('project parameter request accepted',V(R).is_valid(par)); ck('project parameter out of range rejected',not V(R).is_valid({**par,'payload':{'effectId':'e1','values':{'native.1':1.2}}})); ck('project CAS envelope required',not V(R).is_valid({k:v for k,v in par.items() if k!='revision'}))
ck('response one-of enforced',V(resp).is_valid({'requestId':'r1','ok':True,'result':{}}) and not V(resp).is_valid({'requestId':'r1','ok':True,'result':{},'error':{}})); ck('response result type separate validation',not val({},'jobAck'))
h='a'*64; t='2026-12-09T00:00:00Z'; job={'jobId':'j1','batchId':None,'installationId':'i1','fingerprint':h,'state':'queued','stage':'inventory','reason':None,'revision':0,'queueOrder':0,'seq':0,'outcomeSupport':None,'createdAt':t,'updatedAt':t}; ck('job DTO fixture accepted',val(job,'job')); ck('job invalid state rejected',not val({**job,'state':'success'},'job'))
ck('job event fixture accepted',V(event).is_valid({'event':'plugin.jobChanged','payload':{k:job[k] for k in ('jobId','seq','state','stage','reason','outcomeSupport','revision')}}))
conn=sqlite3.connect(':memory:'); conn.executescript(base.read(root+'contracts/database_v1.sql').decode()); conn.executescript((P/'contracts/database_v2_plugin.sql').read_text()); ck('SQLite V5 -> V6 migration version',conn.execute('SELECT max(version) FROM schema_migrations').fetchone()[0]==2); ck('SQLite integrity check',conn.execute('PRAGMA integrity_check').fetchone()[0]=='ok'); ck('SQLite foreign keys valid',not conn.execute('PRAGMA foreign_key_check').fetchall())
settings=json.loads(conn.execute('SELECT document FROM plugin_settings').fetchone()[0]); ck('default settings DTO valid / consent false',val(settings,'settings') and not settings['discoveryConsent'])
plugin={'pluginId':'p1','format':'VST3','nativeId':'dummy-native-id','vendor':'Fixture vendor','name':'Fixture','identityKey':'fixture-key','productGroupId':None}
inst={'installationId':'i1','pluginId':'p1','locatorToken':'local-token','fingerprint':h,'version':'1.0','architecture':'arm64','availability':'present','support':'unverified','policy':'auto','scanState':'queued','quarantined':False,'reason':None,'activeProfileId':None,'revision':0,'updatedAt':t}
ck('plugin/installation fixtures valid',val(plugin,'plugin') and val(inst,'installation'))
conn.execute('INSERT INTO plugin_catalog VALUES(?,?,?,?,?)',('p1','fixture-key','VST3','dummy-native-id',json.dumps(plugin)))
conn.execute('INSERT INTO plugin_installations VALUES(?,?,?,?,?,?,?,?,?,?,?)',('i1','p1','local-token',h,'present','unverified','auto','queued',0,0,json.dumps(inst)))
conn.execute('INSERT INTO plugin_scan_jobs VALUES(?,?,?,?,?,?,?,?,?)',('j1',None,'i1',h,'queued',0,0,0,json.dumps(job)))
try:
 conn.execute('INSERT INTO plugin_scan_jobs VALUES(?,?,?,?,?,?,?,?,?)',('j2',None,'i1',h,'running',1,0,0,json.dumps({**job,'jobId':'j2','state':'running'})))
 blocked=False
except sqlite3.IntegrityError:blocked=True
ck('SQLite unique active scan guard',blocked)
try:
 conn.execute('INSERT INTO plugin_active_profiles VALUES(?,?)',('i1','missing-profile')); blocked=False
except sqlite3.IntegrityError:blocked=True
ck('SQLite blocks nonexistent active profile',blocked)
conn.close()
md=(P/'PLUGIN_SPEC.md').read_text();ck('all commands and notifications documented',all('`'+x+'`' in md for x in cmd) and all('`'+e['code']+'`' in md for e in notifications)); ck('56 acceptance cases listed',len(set(re.findall(r'^\| P\d+ \|',md,re.M)))==56)
report='# Báo cáo kiểm tra cấu trúc — Plugin Spec V6.0\n\n'+f'**{len(checks)}/{len(checks)} kiểm tra tự động đạt.**\n\n'+'\n'.join(f'- PASS — {c}' for c in checks)+'\n\nChỉ kiểm tra schema, tham chiếu, fixtures và SQLite trên môi trường hiện tại. Chưa chạy 56 ca nghiệm thu sản phẩm, JUCE, pluginval, M1, audio probes hoặc UI. Chưa merge trực tiếp Master Package V5/ UI Kit V4.\n'
(P/'VALIDATION_REPORT.md').write_text(report)
print(f'{len(checks)} checks passed; {len(cmd)} commands, {len(notifications)} notifications, {len(D["$defs"])} DTOs.')
