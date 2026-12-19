"""Independent R1 review oracle: static PCM against the pre-F1/F4 implementation."""
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import numpy as np
from AudioEngine.dsp import apply_effect
from AudioEngine.graph import apply_persisted_chain, AutomationError

root=Path.cwd()
before=Path('/private/tmp/automix-f1f4-20261218/before/AudioEngine/dsp.py')
digest=hashlib.sha256(before.read_bytes()).hexdigest()
original=json.loads((root/'docs/evidence/f1f4-fixes-2026-12-18/baseline.json').read_text())
assert digest==original['sha256']['AudioEngine/dsp.py']
spec=importlib.util.spec_from_file_location('AudioEngine._independent_original',before)
reference=importlib.util.module_from_spec(spec);spec.loader.exec_module(reference);reference.REPO_ROOT=root
near=[float(.1)]
for direction in [0.,1.]:
    value=.1
    for _ in range(4):
        value=float(np.nextafter(value,direction));near.append(value)
values=[0.,.0005,.001,.05,.099,*near,.101,1.,50.,100.]
rows=[]
for rate in [44100,48000,96000]:
    frames=8192;t=np.arange(frames)/rate
    for channels in [1,2]:
        for kind,param in [('noise_reduction','noise_reduction.strength'),('breath','breath.amount')]:
            mono=(np.random.default_rng(194).normal(0,.04,frames) if kind=='noise_reduction'
                else .04*np.sin(2*np.pi*7000*t)).astype('float32')
            pcm=np.repeat(mono[None,:],channels,axis=0)
            for value in values:
                params={param:value,kind+('.reduction' if kind=='noise_reduction' else '.range'):12}
                oracle,_=reference.apply_effect(kind,pcm,rate,params,mode='manual')
                scalar,latency=apply_effect(kind,pcm,rate,params,mode='manual')
                assert latency==0 and scalar.shape==pcm.shape
                delta=float(abs(scalar-oracle).max())
                assert delta<=1e-6,(kind,rate,channels,value,delta)
                for mode,method in [('manual','hold'),('manual','linear'),('auto','smooth')]:
                    effect=dict(id='r1',type=kind,mode=mode,params=params,paramLocks=[],latencySamples=0,tailPolicy='none')
                    lane=dict(id='curve',effectId='r1',targetParam=param,mode='manual',bounds=[0,100],interpolation=method,
                        smoothingMs=20,points=[dict(frame=99,value=value,locked=True),dict(frame=frames-1,value=value,locked=False)])
                    recipe=copy.deepcopy((effect,lane))
                    output,latency,_=apply_persisted_chain(pcm,rate,[effect],[lane])
                    assert (effect,lane)==recipe
                    constant_delta=float(abs(output-scalar).max())
                    assert constant_delta<=1e-6,(kind,rate,channels,value,constant_delta)
                    if np.array_equal(oracle,pcm):assert np.array_equal(output,pcm)
                    rows.append(dict(effect=kind,rate=rate,channels=channels,value=value,mode=mode,method=method,
                        oldCurrentMaxAbs=delta,scalarConstantMaxAbs=constant_delta))
    # Invalid constant values must not bypass validation when the scalar would no-op.
for invalid in ['duplicate','bounds','smoothing','interpolation']:
    effect=dict(id='r1',type='breath',mode='manual',params={'breath.amount':.05},paramLocks=[],latencySamples=0)
    lane=dict(effectId='r1',targetParam='breath.amount',mode='manual',bounds=[0,100],interpolation='linear',smoothingMs=50,
        points=[dict(frame=0,value=.05),dict(frame=8000,value=.05)])
    if invalid=='duplicate':lane['points'][1]['frame']=0
    if invalid=='bounds':lane['bounds']=[1,100]
    if invalid=='smoothing':lane['smoothingMs']=1
    if invalid=='interpolation':lane['interpolation']='unsupported'
    try:apply_persisted_chain(np.zeros((1,8192),np.float32),48000,[effect],[lane])
    except AutomationError:pass
    else:raise AssertionError(('Lost validation',invalid))
print(json.dumps({'caseCount':len(rows),'referenceSHA256':digest,'reference':'Pre-F1/F4 DSP with original percentage guards',
    'maxStaticReferenceDelta':max(r['oldCurrentMaxAbs'] for r in rows),
    'maxScalarConstantDelta':max(r['scalarConstantMaxAbs'] for r in rows),
    'validationRejections':4,'recipeInputUnchanged':True,'cases':rows},indent=2))
