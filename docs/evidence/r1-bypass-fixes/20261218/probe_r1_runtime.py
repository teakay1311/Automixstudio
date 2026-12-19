"""QA-only checks using the packaged Python; no changes to source or historical evidence."""
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import tempfile
import numpy as np
from AudioEngine import dsp, graph, pitch_time

runtime = Path(dsp.__file__).resolve().parent.parent
qa = Path('/private/tmp/automix-r1-bypass-20261218')
assert str(runtime).startswith(str(qa))
assert pitch_time.backend_stamp()['dspRevision'] == 4
sr = 48000
signals = {'noise_reduction': np.random.default_rng(23).normal(0, .2, (1,sr)).astype('float32'),
    'breath': (.05*np.sin(2*np.pi*7000*np.arange(sr)/sr))[None].astype('float32')}
spec = importlib.util.spec_from_file_location('AudioEngine._r1_before',qa/'before/AudioEngine/dsp.py')
old = importlib.util.module_from_spec(spec); spec.loader.exec_module(old); old.REPO_ROOT = runtime
cases = []
for kind,param in [('noise_reduction','noise_reduction.strength'),('breath','breath.amount')]:
    x = signals[kind]
    for value in [.05,.1,50]:
        params = {param:value,kind+('.reduction' if kind=='noise_reduction' else '.range'):12}
        before,_ = old.apply_effect(kind,x,sr,params)
        after,_ = dsp.apply_effect(kind,x,sr,params)
        delta = float(abs(after-before).max())
        if value<.1: assert np.array_equal(after,x)
        else: assert delta<=1e-6 and float(abs(after-x).max())>1e-8
        cases.append({'effect':kind,'value':value,'beforeAfterMaxAbs':delta,'identityAfter':bool(np.array_equal(after,x))})
    effect=dict(id='r1',type=kind,mode='manual',params={param:0},paramLocks=[],latencySamples=0,tailPolicy='none')
    curve=dict(effectId='r1',targetParam=param,mode='manual',interpolation='linear',smoothingMs=50,bounds=[0,100],
        points=[dict(frame=0,value=0),dict(frame=sr-1,value=100)])
    dynamic = graph.apply_persisted_chain(x,sr,[effect],[curve])[0]
    assert float(abs(dynamic-x).max())>1e-5
params={'noise_reduction.profile':'selection','noise_reduction.region':None,'noise_reduction.strength':.05}
assert np.array_equal(dsp.apply_effect('noise_reduction',signals['noise_reduction'],sr,params)[0],signals['noise_reduction'])
negative = []
original_root = pitch_time.ROOT
with tempfile.TemporaryDirectory(prefix='negative-',dir=qa) as folder:
    isolated=Path(folder); target=isolated/'PitchTime/bin'; target.mkdir(parents=True)
    native=pitch_time.backend_path(); metadata=json.loads((native/'backend.json').read_text())
    for filename in ['rubberband','libsndfile.1.dylib']: shutil.copy2(native/filename,target/filename)
    try:
        pitch_time.ROOT=isolated
        for case in ['revision3','hash','missing']:
            altered=dict(metadata)
            if case=='revision3': altered['dspRevision']=3
            if case=='hash': altered['binarySHA256']='0'*64
            (target/'backend.json').write_text(json.dumps(altered))
            if case=='missing': (target/'backend.json').unlink()
            try: pitch_time.backend_stamp()
            except ValueError as error:
                expected='processing.pitchBackendUnavailable' if case=='missing' else 'processing.pitchBackendMismatch'
                assert str(error)==expected
                negative.append({'case':case,'error':str(error)})
            else: raise AssertionError('Invalid backend accepted')
    finally: pitch_time.ROOT=original_root
result={'backend':pitch_time.backend_stamp(),'runtime':str(runtime),'dspModule':str(Path(dsp.__file__).resolve()),
    'pitchModule':str(Path(pitch_time.__file__).resolve()),'staticCases':cases,'dynamicZeroScalarRuns':True,
    'selectionNullLowStrengthIdentity':True,'negativeMetadata':negative}
print(json.dumps(result,indent=2))
