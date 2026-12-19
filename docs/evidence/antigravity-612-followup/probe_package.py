"""Disposable package probe. Uses the bundled Python with Homebrew absent from PATH."""
import hashlib,json,os,struct,subprocess,uuid
from pathlib import Path

ROOT=Path(__file__).resolve().parents[3]
APP=Path('/private/tmp/automix-612-followup-qa/package/AutoMixStudio QA.app')
RUNTIME=APP/'Contents/Resources/Runtime'
QA=Path('/private/tmp/automix-612-followup-qa/package-probe');QA.mkdir(exist_ok=True)
PYTHON=RUNTIME/'AudioEngine/.venv/bin/python'
matched=[]
for name in ['AudioEngine','Plugin_Engine','UI_Kit','contracts','registries']:
    for source in (ROOT/name).rglob('*'):
        relative=source.relative_to(ROOT/name)
        if not source.is_file() or any(x in ['tests','__pycache__','.venv','.pytest_cache'] for x in relative.parts) or source.suffix=='.pyc':continue
        assert source.read_bytes()==(RUNTIME/name/relative).read_bytes(),str(source)
        matched.append(str(source.relative_to(ROOT)))
env={**os.environ,'PATH':'/usr/bin:/bin:/usr/sbin:/sbin','PYTHONPATH':str(RUNTIME),'AUTOMIX_QA_ROOT':str(QA),'PYTHONDONTWRITEBYTECODE':'1'}
code='''import json,numpy as np,soundfile as sf,sys
from pathlib import Path
from AudioEngine.io_engine import decode_float32_pcm,sha256_file
from AudioEngine.pitch_time import stretch,backend_stamp
from AudioEngine.dsp import apply_effect
from AudioEngine.exporter import write_processed_wav
root=Path(sys.argv[1]);sr=48000;t=np.arange(sr)/sr
paths=[]
for name,amp in [('A',.001),('B',.1)]:
 p=root/(name+'.wav');sf.write(p,np.repeat((amp*np.sin(2*np.pi*440*t))[:,None],2,axis=1),sr,subtype='FLOAT');paths.append(p)
before=[sha256_file(p) for p in paths]
pcm,rate,info=decode_float32_pcm(paths[1]);changed=stretch(pcm,rate,1.1,preserve_formant=True)
write_processed_wav(changed,rate,str(root/'timed.wav'),[str(p) for p in paths])
assert changed.shape==(2,52800) and np.isfinite(changed).all()
assert before==[sha256_file(p) for p in paths]
print(json.dumps(dict(backend=backend_stamp(),sourceHashes=before,sourceFiles=[str(p) for p in paths],timingFrames=changed.shape[1],python=sys.executable,sourceUnchanged=True)))
'''
run=subprocess.run([str(PYTHON),'-c',code,str(QA)],cwd=QA,env=env,capture_output=True,text=True,timeout=60)
assert run.returncode==0,run.stderr
meta=json.loads(run.stdout);records=[]
def exchange(argv,payload):
 token=uuid.uuid4().hex;raw=json.dumps({**payload,'seq':1,'launchToken':token}).encode()
 result=subprocess.run(argv,input=struct.pack('<I',len(raw))+raw,cwd=QA,env={**env,'AUDIOSTUDIO_LAUNCH_TOKEN':token},capture_output=True,timeout=60)
 assert result.returncode==0,result.stderr[:1000]
 size=struct.unpack('<I',result.stdout[:4])[0];reply=json.loads(result.stdout[4:4+size]);assert reply['ok'],reply
 reply.pop('launchToken',None);records.append({'operation':payload['op'],'result':reply});return reply
worker=[str(PYTHON),'-m','AudioEngine.worker_main']
exchange(worker,{'op':'hello'})
exchange([str(APP/'Contents/Resources/PluginWorker')],{'op':'hello'})
sources=[dict(path=p,sha256=h,frames=48000,rate=48000,channels=2) for p,h in zip(meta['sourceFiles'],meta['sourceHashes'])]
measured=exchange(worker,{'op':'playback.measurePair','sources':sources});assert measured['reason']=='range'
verified=exchange(worker,{'op':'playback.verifyPair','sources':sources,'timeoutSeconds':10});assert verified['status']=='verified'
exchange(worker,{'op':'processing.mix','tracks':[{'path':sources[1]['path'],'gainDb':0,'pan':0,'offsetFrames':0}],'outputPath':str(QA/'mix.wav'),'sampleRate':48000})
assert all(hashlib.sha256(Path(p).read_bytes()).hexdigest()==h for p,h in zip(meta['sourceFiles'],meta['sourceHashes']))
manifest={'package':str(APP),'cwd':str(QA),'path':env['PATH'],'runtime':meta,'sourceFilesMatched':len(matched),'workerExchanges':records}
(ROOT/'docs/evidence/antigravity-612-followup/package-probe.json').write_text(json.dumps(manifest,indent=2))
print('PASS: bundled Python/native worker, new DSP, A/B range reason and source hashes; no Homebrew PATH')
