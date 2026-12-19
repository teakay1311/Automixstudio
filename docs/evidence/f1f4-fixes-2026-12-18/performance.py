import sys,json,subprocess,resource,time
from pathlib import Path
import numpy as np
from AudioEngine.graph import apply_persisted_chain
from AudioEngine.tests.test_f1f4_regressions import source,node,lane
if len(sys.argv)==1:
 rows=[]
 for kind in ['pitch','noise_reduction','breath']:
  pair=[]
  for mode in ['static','automated']:
   r=subprocess.run([sys.executable,__file__,kind,mode],capture_output=True,text=True,check=True)
   pair.append(json.loads(r.stdout))
  budget=2*4*60*96000+64*1024**2
  assert pair[1]['peakRSS']-pair[0]['peakRSS']<=budget,(kind,pair,budget)
  rows.append({'effect':kind,'runs':pair,'additionalRSSBudgetBytes':budget})
 print(json.dumps(rows,indent=2))
else:
 kind,mode=sys.argv[1:];sr=96000;pcm=source(kind,sr,60,2)
 param={'pitch':'pitch.strength','noise_reduction':'noise_reduction.strength','breath':'breath.amount'}[kind]
 params={param:100}
 if kind=='pitch':params.update({'pitch.maxShift':100,'pitch.key':'A','pitch.scale':'major'})
 else:params[kind+'.region']={'startFrame':sr,'endFrame':3*sr}
 if kind=='noise_reduction':params['noise_reduction.profile']='selection'
 curves=[lane(kind,param,[100,90,100],pcm.shape[1],sr)] if mode=='automated' else []
 start=time.monotonic();out,_,_=apply_persisted_chain(pcm,sr,[node(kind,params)],curves,permissions={'pitch':True})
 assert out.shape==pcm.shape and np.isfinite(out).all()
 print(json.dumps({'mode':mode,'seconds':time.monotonic()-start,'peakRSS':resource.getrusage(resource.RUSAGE_SELF).ru_maxrss}))
