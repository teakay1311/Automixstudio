import importlib.util,sys,json,types
from pathlib import Path
import numpy as np
from AudioEngine.dsp import apply_effect
import AudioEngine.pitch_time as current_pitch
root=Path.cwd();before=Path('/private/tmp/automix-f1f4-20261218/before')
def load(name,path,filename,replace=False):
 m=types.ModuleType(name);m.__package__='AudioEngine';m.__file__=str(filename)
 code=path.read_text()
 if replace:code=code.replace("info.get('dspRevision')!=2","info.get('dspRevision')!=3")
 exec(compile(code,str(path),'exec'),m.__dict__);return m
old_pitch=load('AudioEngine.pitch_time',before/'AudioEngine/pitch_time.py',root/'AudioEngine/pitch_time.py',True)
old_dsp=load('AudioEngine.old_dsp',before/'AudioEngine/dsp.py',root/'AudioEngine/dsp.py')
sr=48000;n=sr*2;t=np.arange(n)/sr;rng=np.random.default_rng(1)
results={}
for kind in ['pitch','noise_reduction','breath']:
 x=(.1*np.sin(2*np.pi*224.5*t) if kind=='pitch' else rng.normal(0,.02,n))[None,:].astype(np.float32)
 p={'pitch.strength':100,'pitch.maxShift':100,'pitch.key':'A','pitch.scale':'major'} if kind=='pitch' else {kind+'.region':{'startFrame':24000,'endFrame':72000}}
 if kind=='noise_reduction':p.update({'noise_reduction.profile':'selection','noise_reduction.strength':80})
 sys.modules['AudioEngine.pitch_time']=old_pitch
 a,_=old_dsp.apply_effect(kind,x,sr,p,permissions={'pitch':True})
 sys.modules['AudioEngine.pitch_time']=current_pitch
 b,_=apply_effect(kind,x,sr,p,permissions={'pitch':True})
 results[kind]=float(np.max(abs(a-b)))
 assert results[kind]<=1e-6,(kind,results[kind])
print(json.dumps({'staticBeforeAfterMaxAbs':results,'nativeBackend':'Same verified binary/library; old checker accepts revision3 solely for this algorithm comparison.'},indent=2))
