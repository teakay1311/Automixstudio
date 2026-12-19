from pathlib import Path
import importlib.util,sys,json,subprocess,hashlib
import numpy as np,soundfile as sf
from AudioEngine.io_engine import decode_float32_pcm
root=Path('/private/tmp/automix-612-review');sr=48000
pcm=np.zeros((sr,6),np.float32);pcm[:,0]=.1*np.sin(2*np.pi*440*np.arange(sr)/sr)
wav=root/'six.wav';mkv=root/'six.mka'
sf.write(wav,pcm,sr,subtype='FLOAT')
subprocess.run(['ffmpeg','-nostdin','-y','-v','error','-i',str(wav),'-c:a','pcm_f32le',str(mkv)],check=True)
spec=importlib.util.spec_from_file_location('review_io_before',root/'io_before.py');old=importlib.util.module_from_spec(spec);sys.modules[spec.name]=old;spec.loader.exec_module(old)
results={}
for name,decode in [('before',old.decode_float32_pcm),('after',decode_float32_pcm)]:
 outs=[]
 for file in [wav,mkv]:
  p,_,_=decode(file,allow_multichannel_downmix=True);outs.append(p)
  results[name+'_'+file.suffix]={'rms':np.sqrt(np.mean(p*p,axis=1)).tolist(),'stereoMaxDelta':float(np.max(abs(p[0]-p[1]))),'frames':p.shape[1]}
 results[name+'_containerMaxDelta']=float(np.max(abs(outs[0]-outs[1])))
results['sources']={str(f):hashlib.sha256(f.read_bytes()).hexdigest() for f in [wav,mkv]}
print(json.dumps(results,indent=2))
