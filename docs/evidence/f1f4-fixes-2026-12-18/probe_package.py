import json,subprocess,os,hashlib
from pathlib import Path
qa=Path('/private/tmp/automix-f1f4-20261218');runtime=qa/'AutoMixStudio QA.app/Contents/Resources/Runtime'
code='''import numpy as np,json
from AudioEngine.graph import apply_persisted_chain
from AudioEngine.pitch_time import backend_stamp
sr=48000;t=np.arange(sr*2)/sr
pcm=(.1*np.sin(2*np.pi*220*2**(35/1200)*t))[None,:].astype(np.float32)
node=dict(id="p",type="pitch",mode="manual",params={"pitch.strength":100,"pitch.maxShift":100,"pitch.key":"A","pitch.scale":"major"},paramLocks=[],latencySamples=0,tailPolicy="none")
lane=dict(effectId="p",targetParam="pitch.strength",mode="manual",bounds=[0,100],smoothingMs=50,interpolation="linear",points=[dict(frame=0,value=100),dict(frame=95999,value=100)])
a,_,_=apply_persisted_chain(pcm,sr,[node],[],permissions={"pitch":True})
b,_,_=apply_persisted_chain(pcm,sr,[node],[lane],permissions={"pitch":True})
assert backend_stamp()["dspRevision"]==3 and np.max(abs(a-b))<=1e-6 and np.max(abs(b-pcm))>1e-3
print(json.dumps({"backend":backend_stamp(),"staticConstantDelta":float(np.max(abs(a-b))),"fixedPitchDelta":float(np.max(abs(b-pcm)))}))
'''
env={**os.environ,'PYTHONPATH':str(runtime),'PATH':'/usr/bin:/bin:/usr/sbin:/sbin','PYTHONDONTWRITEBYTECODE':'1'}
r=subprocess.run([str(runtime/'AudioEngine/.venv/bin/python'),'-c',code],cwd=qa,env=env,capture_output=True,text=True,timeout=60)
assert r.returncode==0,r.stderr
result=json.loads(r.stdout);result.update(path=env['PATH'],python=str(runtime/'AudioEngine/.venv/bin/python'))
print(json.dumps(result,indent=2))
