"""Reference validation for persisted evidence, not an audio test or a runtime host.
Reject unknown, incomplete or contradictory proof. Coordinator MUST use before commit and auto eligibility.
"""
from pathlib import Path
import json, math, hashlib
from jsonschema import Draft202012Validator, FormatChecker
P=Path(__file__).parent
D=json.loads((P/'contracts/plugin_domain.schema.json').read_text()); REC=json.loads((P/'registries/capability_recipes.json').read_text())['recipes']; AL={x['canonicalId']:x for x in json.loads((P/'registries/parameter_aliases.json').read_text())['entries']}
def require(ok,msg):
    if not ok: raise ValueError(msg)
def number(x):
    if isinstance(x,bool) or not isinstance(x,(int,float)):return False
    try:return math.isfinite(x)
    except (OverflowError,TypeError):return False
def same_value(a,b):
    return (type(a) is bool)==(type(b) is bool) and a==b
def fixed_value(a,v):
    ar=a['autoRange']
    if a['type']=='number':return number(v) and (ar[0]<=v<=ar[1] if ar is not None else same_value(v,a['default']))
    if a['type']=='boolean':return type(v) is bool and same_value(v,a['default'])
    return a['enum'] is not None and any(same_value(v,x) for x in a['enum'])
def finite(x):
    if isinstance(x,float): require(math.isfinite(x),'nonfinite')
    elif isinstance(x,dict):
        for v in x.values(): finite(v)
    elif isinstance(x,list):
        for v in x: finite(v)
def canonical(x):
    # Local canonicalization profile: sorted keys UTF-8 no spaces, finite only; cross-language fixture verification required before release.
    finite(x);return json.dumps(x,ensure_ascii=False,sort_keys=True,separators=(',',':'),allow_nan=False).encode()
def digest(x):return hashlib.sha256(canonical(x)).hexdigest()
def validate(x,kind):
    finite(x);Draft202012Validator({'$schema':D['$schema'],'$defs':D['$defs'],'$ref':'#/$defs/'+kind},format_checker=FormatChecker()).validate(x)
def condition(c,descriptors):
    require(c['nativeParamId'] in descriptors,'unknown condition param'); v=c['values'];require((c['op']=='eq' and len(v)==1) or (c['op']=='in' and len(set(v))==len(v)) or (c['op']=='between' and len(v)==2 and v[0]<=v[1]),'bad condition')
def evidence(e):
    validate(e,'evidence'); ex=e['expected'];a=e['actual'];lo,hi=ex['min'],ex['max'];require(lo is not None or hi is not None,'unbounded evidence');require(lo is None or hi is None or lo<=hi,'inverted evidence range')
    if a is not None:
        require(a['unit']==ex['unit'],'unit mismatch'); passed=(lo is None or a['value']>=lo) and (hi is None or a['value']<=hi)
        if e['outcome'] in ('pass','fail'):require(passed==(e['outcome']=='pass'),'outcome conflicts with measurement')
def mapping(m,descriptors):
    validate(m,'mapping');d=m['domain'];lo,hi=d['min'],d['max'];allowed=d['allowedValues'];c=m['conversion'];p=AL[m['canonicalId']];require((lo is None)==(hi is None),'half range');require(lo is None or lo<=hi,'inverted mapping range');require(not (lo is not None and allowed),'mixed range and enum')
    if c['kind']=='table':
        pts=c['points']; require(all(a['plain']<b['plain'] for a,b in zip(pts,pts[1:])),'plain points not strictly increasing'); ns=[x['normalized'] for x in pts];require(all(a<b for a,b in zip(ns,ns[1:])) or all(a>b for a,b in zip(ns,ns[1:])),'nonmonotone conversion');require(lo is not None and pts[0]['plain']<=lo<=hi<=pts[-1]['plain'],'table lacks coverage')
    if c['kind']=='enum':require(bool(allowed) and set(c['enumMap'])=={str(v).lower() if isinstance(v,bool) else str(v) for v in allowed} and len(set(c['enumMap'].values()))==len(allowed),'enum conversion mismatch')
    if c['kind']=='identity':require(lo is not None and 0<=lo<=hi<=1,'identity not normalized')
    if m['status']=='verified':
        require(m['nativeParamId'] in descriptors,'missing native descriptor');n=descriptors[m['nativeParamId']];require(not any(n[k] for k in ('hidden','meter','readOnly')),'not writable');require(lo is not None or bool(allowed),'empty safe domain'); ar=p['autoRange'];
        if p['type']=='number':require(ar is not None and lo is not None and ar[0]<=lo<=hi<=ar[1],'outside canonical auto range')
        if p['enum'] is not None:require(bool(allowed) and all(any(same_value(x,y) for y in p['enum']) for x in allowed),'outside canonical enum')
        if p['type']=='boolean':require(bool(allowed) and all(type(x) is bool for x in allowed),'not boolean domain')
    for dep in m['requires']:condition(dep,descriptors)
def samples(m):
    d=m['domain'];return d['allowedValues'] or list(dict.fromkeys([d['min'],(d['min']+d['max'])/2,d['max']]))
def profile(p,records,installation=None):
    validate(p,'profile'); require(p['environmentHash']==digest(p['environment']),'environment hash mismatch');require(p['profileHash']==digest({k:v for k,v in p.items() if k!='profileHash'}),'profile hash mismatch')
    if installation:require(p['installationId']==installation['installationId'] and p['fingerprint']==installation['fingerprint'] and installation['availability']=='present' and not installation['quarantined'],'installation no longer eligible')
    des={n['nativeParamId']:n for n in p['nativeParameters']};require(len(des)==len(p['nativeParameters']),'duplicate native IDs'); es={e['evidenceId']:e for e in records};require(len(es)==len(records),'duplicate evidence')
    for eid in p['evidenceIds']:
        require(eid in es,'missing evidence'); e=es[eid];evidence(e);require(all(e[k]==p[k] for k in ('installationId','fingerprint','environmentHash')),'evidence pin mismatch')
    require(len({c['capabilityId'] for c in p['capabilities']})==len(p['capabilities']),'duplicate capabilities')
    for cap in p['capabilities']:
        for m in cap['mappings']:mapping(m,des);require(m['canonicalId'].split('.')[0]==cap['effectType'],'wrong capability mapping')
        for c in cap['modeConditions']:condition(c,des)
        if cap['state']!='verified':continue
        require(p['environment']['externalStateKnown'] and p['environment']['pluginvalHash'] is not None,'environment incomplete');rec=REC[cap['effectType']];require(rec['autoEnabled'],'no numerical auto recipe');base=cap['baseline'];require(all(k in des for k in base['nativeParams']),'unknown baseline param')
        maps=[m for m in cap['mappings'] if m['status']=='verified'];keys=[m['canonicalId'] for m in maps];require(len(keys)==len(set(keys)),'release one band/slot per capability');require(len({m['nativeParamId'] for m in maps})==len(maps),'ambiguous native write');fixed=cap['fixedCanonical'];require(set(fixed)<=set(rec['fixedAllowed']) and not(set(fixed)&set(keys)),'invalid fixed setting');require(set(rec['required'])<=set(keys)|set(fixed),'required mapping absent')
        for key,value in fixed.items():
            require(fixed_value(AL[key],value),'fixed value outside range')
        for ctx in cap['contexts']:
            require(ctx['channels']==ctx['mainInputChannels']==ctx['outputChannels'],'unverified channel conversion');
            for c in ctx['modeConditions']:condition(c,des)
            subset=[]
            for eid in cap['evidenceIds']:
                require(eid in p['evidenceIds'],'capability evidence not in profile');e=es[eid]
                if e['context']==ctx and e['baselineHash']==base['stateHash'] and e['recipeVersion']==rec['version']:subset.append(e)
            for metric,threshold in rec['metrics'].items():
                if metric=='mapping_roundtrip_normalized':continue
                rows=[e for e in subset if e['metricId']==metric and e['mappingKey'] is None]; require({0,1}<={e['repeatIndex'] for e in rows if e['outcome']=='pass' and e['expected']==threshold} and all(e['outcome']=='pass' and e['expected']==threshold for e in rows),'missing or failed metric '+metric)
            for m in maps:
                require(set(m['evidenceIds'])<=set(cap['evidenceIds']),'mapping evidence not in capability');mk=m['canonicalId']
                for sample in samples(m):
                    rows=[e for e in subset if e['evidenceId'] in m['evidenceIds'] and e['metricId']=='mapping_roundtrip_normalized' and e['mappingKey']==mk and same_value(e['canonicalValue'],sample)];threshold=rec['metrics']['mapping_roundtrip_normalized'];require({0,1}<={e['repeatIndex'] for e in rows if e['outcome']=='pass' and e['expected']==threshold} and all(e['outcome']=='pass' and e['expected']==threshold for e in rows),'missing mapping measurement '+mk)
    return True

def eligible_configuration(p,records,installation,capability_id,context,values,configuration_evidence):
    # configuration_evidence is a set of persisted measurement records dedicated to this exact canonical vector.
    # no mixing and matching individual verified ranges, no evidence supplied by UI.
    profile(p,records,installation)
    require(installation['policy'] in ('auto','prefer'),'policy blocks auto')
    cap=next((c for c in p['capabilities'] if c['capabilityId']==capability_id and c['state']=='verified'),None)
    require(cap is not None and context in cap['contexts'],'context not verified')
    maps={m['canonicalId']:m for m in cap['mappings'] if m['status']=='verified'}
    require(set(values)==set(maps)|set(cap['fixedCanonical']),'incomplete candidate vector')
    require(all(same_value(values[k],v) for k,v in cap['fixedCanonical'].items()),'fixed setting altered')
    for k,m in maps.items():
        d=m['domain'];v=values[k];require(any(same_value(v,x) for x in d['allowedValues']) if d['allowedValues'] else number(v) and d['min']<=v<=d['max'],'candidate outside domain')
    key=digest({'profileHash':p['profileHash'],'capabilityId':capability_id,'context':context,'values':values})
    rec=REC[cap['effectType']]; required=set(rec['metrics'])-{'mapping_roundtrip_normalized','pluginval_exit','host_smoke','state_roundtrip'}
    for metric in required:
        rows=[x for x in configuration_evidence if x['configurationHash']==key and x['metricId']==metric]
        require({0,1}<={x['repeatIndex'] for x in rows if x['outcome']=='pass'} and all(x['outcome']=='pass' for x in rows),'exact vector not verified: '+metric)
        for x in rows:
            validate(x,'configurationEvidence');require(x['expected']==rec['metrics'][metric] and x['unit']==x['expected']['unit'] and x['expected']['min']<=x['value']<=x['expected']['max'],'invalid configuration measurement')
    return True
