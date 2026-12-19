import numpy as np,json
from AudioEngine.graph import apply_persisted_chain
from AudioEngine.dsp import apply_effect
sr=48000;t=np.arange(sr*2)/sr;x=(.1*np.sin(2*np.pi*220*2**(35/1200)*t))[None,:].astype(np.float32)
base={'id':'p','type':'pitch','mode':'manual','params':{'pitch.strength':100,'pitch.maxShift':100,'pitch.key':'A','pitch.scale':'major'},'paramLocks':[],'latencySamples':0,'tailPolicy':'none'}
def lane(param,value):return {'effectId':'p','targetParam':param,'interpolation':'linear','smoothingMs':50,'bounds':[0,100],'points':[{'frame':0,'value':value},{'frame':len(t)-1,'value':value}],'mode':'manual'}
a,_,_=apply_persisted_chain(x,sr,[base],[],permissions={'pitch':True})
b,_,_=apply_persisted_chain(x,sr,[base],[lane('pitch.strength',100)],permissions={'pitch':True})
from AudioEngine.pitch_time import yin_track
def hz(pcm):
 _,f,c=yin_track(pcm,sr);return float(np.nanmedian(f[c>=.85]))
r={'inputHz':hz(x),'staticHz':hz(a),'automatedHz':hz(b),'pitchStaticDelta':float(np.max(abs(a-x))),'pitchAutomatedDelta':float(np.max(abs(b-x)))}
noise=np.random.default_rng(0).normal(0,.02,(1,sr*2)).astype(np.float32)
node={**base,'type':'noise_reduction','params':{'noise_reduction.profile':'selection','noise_reduction.region':{'startFrame':24000,'endFrame':48000},'noise_reduction.strength':80}}
for name,lanes in [('static',[]),('automated',[lane('noise_reduction.strength',80)])]:
 try:y,_,_=apply_persisted_chain(noise,sr,[node],lanes);r['noise_'+name]='ok'
 except Exception as e:r['noise_'+name]=str(e)
print(json.dumps(r,indent=2))
from scipy.signal import butter,sosfilt
breath=sosfilt(butter(4,5000,fs=sr,btype='highpass',output='sos'),np.random.default_rng(1).normal(0,.035,(1,sr*2))).astype(np.float32)
node={**base,'type':'breath','params':{'breath.region':{'startFrame':24000,'endFrame':48000},'breath.amount':100,'breath.range':12}}
c,_,_=apply_persisted_chain(breath,sr,[node],[])
d,_,_=apply_persisted_chain(breath,sr,[node],[lane('breath.amount',100)])
r.update({'breathStaticDelta':float(np.max(abs(c-breath))),'breathAutomatedDelta':float(np.max(abs(d-breath))),'breathStaticOutsideRegionDelta':float(np.max(abs(c[:,:24000]-breath[:,:24000])))})
print('COMPLETE_JSON='+json.dumps(r))
