"""Executable synthetic contract fixtures. No third-party plugin or hardware measurement."""
import copy, json, unittest
from semantic_validator import *
from jsonschema.exceptions import ValidationError
H='a'*64; T='2026-12-09T00:00:00Z'
CTX={'sampleRate':48000,'channels':2,'blockFrames':1024,'sidechain':False,'processingMode':'offline','modeConditions':[],'tempoBPM':None,'transport':'stopped','mainInputChannels':2,'outputChannels':2,'keyChannels':0}
ENV={'osBuild':'fixture','architecture':'arm64','hostBuild':'fixture','juceRevision':'fixture','pluginvalHash':H,'pluginvalVersion':'fixture','testPolicyVersion':'1','ontologyVersion':'1','dependencyHashes':{},'externalStateKnown':True,'processMode':'isolated'}
DESC={'nativeParamId':'g','title':'Gain','unit':'dB','group':'output','defaultNormalized':.5,'currentNormalized':.5,'plainMin':-6,'plainMax':6,'stepCount':None,'readOnly':False,'automatable':True,'hidden':False,'meter':False,'generation':0,'enumLabels':[]}
M={'canonicalId':'gain.db','bandId':None,'nativeParamId':'g','status':'verified','conversion':{'kind':'table','points':[{'plain':-3,'normalized':.25},{'plain':0,'normalized':.5},{'plain':3,'normalized':.75}],'enumMap':{}},'domain':{'min':-3,'max':3,'allowedValues':[]},'requires':[],'evidenceIds':[]}
INST={'installationId':'i','fingerprint':H,'availability':'present','quarantined':False,'policy':'auto'}
def fixture():
    m=copy.deepcopy(M);rows=[];metrics=REC['gain']['metrics']
    def add(metric,repeat,key=None,v=None):
        ex=metrics[metric];e={'evidenceId':f'e{len(rows)}','installationId':'i','fingerprint':H,'environmentHash':digest(ENV),'testId':'fixture','outcome':'pass','context':CTX,'expected':ex,'actual':{'value':ex['min'],'unit':ex['unit']},'reason':None,'logArtifactId':None,'createdAt':T,'baselineHash':H,'metricId':metric,'stimulusHash':H,'recipeVersion':'1','repeatIndex':repeat,'mappingKey':key,'canonicalValue':v};rows.append(e);return e['evidenceId']
    for metric in metrics:
        if metric=='mapping_roundtrip_normalized':
            for v in [-3,0,3]:
                for i in range(2):m['evidenceIds'].append(add(metric,i,'gain.db',v))
        else:
            for i in range(2):add(metric,i)
    cap={'capabilityId':'c','effectType':'gain','state':'verified','scopes':['track'],'contexts':[CTX],'mappings':[m],'isolationVerified':True,'evidenceIds':[e['evidenceId'] for e in rows],'modeConditions':[],'baseline':{'stateArtifactId':'fixture-state','stateHash':H,'nativeParams':{'g':.5},'disabledModules':[],'generation':0},'fixedCanonical':{}}
    p={'profileId':'p','installationId':'i','fingerprint':H,'environmentHash':digest(ENV),'schemaVersion':2,'capabilities':[cap],'evidenceIds':cap['evidenceIds'],'testPolicyVersion':'1','createdAt':T,'environment':ENV,'nativeParameters':[DESC]};p['profileHash']=digest(p);return copy.deepcopy(p),copy.deepcopy(rows)
def rehash(p):p['profileHash']=digest({k:v for k,v in p.items() if k!='profileHash'})
class Test(unittest.TestCase):
    def reject(self,fn,*args):
        with self.assertRaises((ValueError,ValidationError)):fn(*args)
    def test_positive_profile(self):p,e=fixture();self.assertTrue(profile(p,e,INST))
    def test_missing_actual(self):p,e=fixture();e[0]['actual']=None;self.reject(evidence,e[0])
    def test_expected_inverted(self):p,e=fixture();e[0]['expected']['min']=100;self.reject(evidence,e[0])
    def test_false_pass(self):p,e=fixture();e[0]['actual']['value']=999;self.reject(evidence,e[0])
    def test_nonfinite(self):p,e=fixture();e[0]['actual']['value']=float('nan');self.reject(evidence,e[0])
    def test_domain_inverted(self):p,e=fixture();m=p['capabilities'][0]['mappings'][0];m['domain']['min']=5;self.reject(mapping,m,{'g':DESC})
    def test_table_empty(self):p,e=fixture();m=p['capabilities'][0]['mappings'][0];m['conversion']['points']=[];self.reject(mapping,m,{'g':DESC})
    def test_nonmonotone(self):p,e=fixture();m=p['capabilities'][0]['mappings'][0];m['conversion']['points'][-1]['normalized']=.1;self.reject(mapping,m,{'g':DESC})
    def test_hidden(self):p,e=fixture();p['nativeParameters'][0]['hidden']=True;rehash(p);self.reject(profile,p,e,INST)
    def test_pin(self):p,e=fixture();e[0]['fingerprint']='b'*64;self.reject(profile,p,e,INST)
    def test_missing_metric(self):p,e=fixture();del e[0];self.reject(profile,p,e,INST)
    def test_required(self):p,e=fixture();p['capabilities'][0]['mappings']=[];rehash(p);self.reject(profile,p,e,INST)
    def test_disabled_recipe(self):p,e=fixture();p['capabilities'][0]['effectType']='reverb';rehash(p);self.reject(profile,p,e,INST)
    def test_unverified_vector(self):p,e=fixture();self.reject(eligible_configuration,p,e,INST,'c',CTX,{'gain.db':1},[])
    def test_verified_vector(self):
        p,e=fixture();v={'gain.db':1};key=digest({'profileHash':p['profileHash'],'capabilityId':'c','context':CTX,'values':v});r=[]
        for metric,ex in REC['gain']['metrics'].items():
            if metric in ('mapping_roundtrip_normalized','pluginval_exit','host_smoke','state_roundtrip'):continue
            for i in range(2):r.append({'configurationHash':key,'metricId':metric,'repeatIndex':i,'outcome':'pass','expected':ex,'unit':ex['unit'],'value':ex['min'],'stimulusHash':H})
        self.assertTrue(eligible_configuration(p,e,INST,'c',CTX,v,r));self.reject(eligible_configuration,p,e,INST,'c',CTX,{'gain.db':2},r)
    def test_context(self):p,e=fixture();self.reject(eligible_configuration,p,e,INST,'c',{**CTX,'sampleRate':44100},{'gain.db':1},[])
    def test_job_success(self):self.reject(validate,{'jobId':'j','batchId':None,'installationId':'i','fingerprint':H,'state':'succeeded','stage':'done','reason':None,'revision':0,'queueOrder':0,'seq':0,'outcomeSupport':None,'createdAt':T,'updatedAt':T},'job')
    def test_notification(self):
        s=json.loads((P/'contracts/plugin_event.schema.json').read_text());v=Draft202012Validator(s);x={'event':'plugin.notification','payload':{'code':'PLUGIN_DISCOVERED','variables':{'count':2},'seq':1,'eventId':'e','installationId':None,'jobId':None,'batchId':None,'projectId':None}};self.assertTrue(v.is_valid(x));x['payload']['variables']['count']='2';self.assertFalse(v.is_valid(x))
    def test_worker_schema(self):
        s=json.loads((P/'contracts/plugin_worker_request.schema.json').read_text());v=Draft202012Validator(s);x={'requestId':'r','instanceId':'i','generation':0,'op':'process','payload':{'segmentToken':'s','sequence':1,'startFrame':0,'frames':1024,'mainChannels':2,'keyChannels':0,'outChannels':2,'capacityBytes':16384}};self.assertTrue(v.is_valid(x));x['payload']['frames']=4097;self.assertFalse(v.is_valid(x))
if __name__=='__main__':unittest.main(verbosity=2)
