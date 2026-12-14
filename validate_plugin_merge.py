from pathlib import Path
import json, copy, sqlite3
from jsonschema import Draft202012Validator as V
P=Path(__file__).parent; C=P/'contracts'; checks=[]
load=lambda f:json.loads(f.read_text())
def check(name,x):
    assert x,name;checks.append(name)
D=load(C/'domain.schema.json'); v=V(D); s=load(C/'snapshot.example.json');check('V5 snapshot fixture unchanged',v.is_valid(s));n=copy.deepcopy(s);n.update(schemaVersion=2,pluginPolicy='inherit',effectivePluginAutoEnabled=True,pluginSettingsRevision=0);check('V6 snapshot native valid',v.is_valid(n));h='a'*64
pin={'installationId':'i','pluginId':'p','fingerprint':h,'environmentHash':h,'profileId':'pr','profileHash':h,'format':'VST3','stateArtifactId':'a','stateHash':h,'nativeParams':{'g':.5},'required':False,'locked':False,'nativeParamLocks':[],'capabilityId':'c'}
e={'id':'plugin-effect','targetId':'demo-target','type':'external_plugin','mode':'auto','params':{},'paramLocks':[],'schemaVersion':2,'latencySamples':0,'tailPolicy':'none','pluginPin':pin};n['effects'].append(e);check('V6 external pin accepted',v.is_valid(n));del e['pluginPin'];check('V6 external missing pin rejected',not v.is_valid(n));e['pluginPin']=pin;e['pluginPin']['profileId']=None;e['pluginPin']['profileHash']=None;e['pluginPin']['capabilityId']=None;check('V6 auto external missing profile rejected',not v.is_valid(n))
req=load(C/'ipc_request.schema.json');check('merged plugin scan request',V(req).is_valid({'requestId':'r','method':'plugin.scan','idempotencyKey':'k','payload':{'installationId':'i','expectedRevision':0}}));event=load(C/'ipc_event.schema.json');check('merged typed notification',V(event).is_valid({'event':'plugin.notification','payload':{'code':'PLUGIN_DISCOVERED','variables':{'count':2},'seq':1,'eventId':'e','installationId':None,'jobId':None,'batchId':None,'projectId':None}}))
con=sqlite3.connect(':memory:');con.executescript((C/'database_v1.sql').read_text());con.executescript((C/'database_v2_plugin.sql').read_text());check('migration v2',con.execute('select max(version) from schema_migrations').fetchone()[0]==2);check('migration integrity',con.execute('pragma integrity_check').fetchone()[0]=='ok' and not con.execute('pragma foreign_key_check').fetchall());con.execute('insert into plugin_catalog values(?,?,?,?,?)',('p','k','VST3','n','{}'));con.execute('insert into plugin_installations values(?,?,?,?,?,?,?,?,?,?,?)',('i','p','l',h,'present','unverified','auto','unscanned',0,0,'{}'));con.execute('insert into plugin_profiles values(?,?,?,?,?,?,?)',('pr','i',h,h,h,'now','{}'));con.execute('insert into plugin_evidence values(?,?,?,?,?,?,?,?,?)',('ev','i','b'*64,h,'t','pass',None,'{}')[:8]) if False else None
con.execute('insert into plugin_evidence values(?,?,?,?,?,?,?,?)',('ev','i','b'*64,h,'t','pass',None,'{}'))
try:con.execute('insert into plugin_profile_evidence values(?,?,?)',('pr','ev','i'));blocked=False
except sqlite3.IntegrityError:blocked=True
check('DB evidence fingerprint mismatch blocked',blocked);con.execute('insert into plugin_active_profiles values(?,?)',('i','pr'));con.execute('update plugin_installations set fingerprint=? where installation_id=?',('b'*64,'i'));check('active profile revoked on change',not con.execute('select * from plugin_active_profiles').fetchall());con.close()
for f in (P/'Plugin_Engine/contracts').glob('*.schema.json'):V.check_schema(load(f))
check('all extension and worker schema structures valid',True)
print('\n'.join('PASS — '+x for x in checks));print(len(checks),'merge checks passed')
(P/'PLUGIN_MERGE_VALIDATION.md').write_text('# Kiểm tra hợp nhất V6.0\n\n'+'\n'.join('- PASS — '+x for x in checks)+'\n\n'+str(len(checks))+' kiểm tra đạt. Synthetic fixtures, không phải engine thực tế.\n')
