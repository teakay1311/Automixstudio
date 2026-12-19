"""Pinned subprocess pitch/time DSP. Original files never enter the subprocess."""
from __future__ import annotations
import hashlib
import json
import math
from pathlib import Path
import subprocess
import tempfile
import numpy as np
import soundfile as sf
from scipy.signal import resample_poly, butter, sosfiltfilt

ROOT=Path(__file__).resolve().parent.parent
VERSION='4.0.0+automix.1'


def backend_path():
    for path in [ROOT/'NativeWorkers/build_pitch_time/bin',ROOT/'PitchTime/bin',ROOT.parent/'PitchTime/bin',ROOT/'Runtime/PitchTime/bin']:
        if (path/'backend.json').is_file():return path
    raise ValueError('processing.pitchBackendUnavailable')


def backend_stamp():
    path=backend_path()
    try:
        info=json.loads((path/'backend.json').read_text())
        if not isinstance(info,dict) or not isinstance(info.get('id'),str) or not info['id']:
            raise ValueError('processing.pitchBackendMismatch')
        if info.get('version')!=VERSION or info.get('dspRevision')!=4:
            raise ValueError('processing.pitchBackendMismatch')
        for filename,key in [('rubberband','binarySHA256'),('libsndfile.1.dylib','librarySHA256')]:
            if hashlib.sha256((path/filename).read_bytes()).hexdigest()!=info.get(key):
                raise ValueError('processing.pitchBackendMismatch')
    except (OSError,UnicodeError,json.JSONDecodeError) as error:
        raise ValueError('processing.pitchBackendMismatch') from error
    return {key:info[key] for key in ['id','version','dspRevision','binarySHA256','librarySHA256']}


def stretch(pcm,sr,ratio=1.0,*,pitch_map=None,preserve_formant=True):
    backend_stamp()
    if not math.isfinite(ratio) or ratio<=0 or not np.isfinite(pcm).all():raise ValueError('processing.invalidPitchTimeInput')
    expected=max(1,round(pcm.shape[1]*ratio))
    with tempfile.TemporaryDirectory(prefix='automix-pitch-time-') as directory:
        root=Path(directory);source=root/'input.wav';target=root/'output.wav'
        sf.write(source,pcm.T,sr,subtype='FLOAT')
        command=[str(backend_path()/'rubberband'),'--fine','--no-threads','--centre-focus','--quiet','--time',str(ratio)]
        if preserve_formant:command+=['--formant']
        if pitch_map is not None:
            frames,shifts=pitch_map
            if len(frames)!=len(shifts) or not np.isfinite(shifts).all():raise ValueError('processing.invalidPitchMap')
            mapping=root/'pitch.txt'
            mapping.write_text(''.join(f'{int(frame)} {float(shift):.10f}\n' for frame,shift in zip(frames,shifts)))
            command+=['--pitchmap',str(mapping)]
        command += [str(source),str(target)]
        # Inherit the worker group so coordinator cancellation also stops this child.
        # A private log file bounds RAM use even for a faulty executable.
        with (root/'stderr.log').open('wb') as log:
            process=subprocess.Popen(command,stdout=subprocess.DEVNULL,stderr=log)
            try:code=process.wait(timeout=max(30,10*pcm.shape[1]/sr))
            except BaseException:
                process.kill();process.wait();raise
        if code:raise ValueError('processing.pitchBackendFailed')
        info=sf.info(target)
        if info.samplerate!=sr or info.channels!=pcm.shape[0] or abs(info.frames-expected)>1:
            raise ValueError('processing.invalidPitchTimeOutput')
        result=sf.read(target,dtype='float32',always_2d=True)[0].T
        if not np.isfinite(result).all():raise ValueError('processing.invalidPitchTimeOutput')
        if result.shape[1]<expected:result=np.pad(result,((0,0),(0,expected-result.shape[1])))
        return result[:,:expected].copy()


def yin_track(pcm,sr):
    """CMND YIN in bounded frames; no model download or full-song FFT allocation."""
    mono=np.mean(pcm,axis=0,dtype=np.float64)
    divisor=math.gcd(sr,12000)
    proxy=resample_poly(mono,12000//divisor,sr//divisor)
    win,hop,rate=720,120,12000
    centers=np.arange(0,len(proxy),hop)
    pitches=np.full(len(centers),np.nan)
    confidence=np.zeros(len(centers))
    padded=np.pad(proxy,(win//2,win//2))
    low,high=12,150  # 80..1000 Hz
    for i,center in enumerate(centers):
        if center<win//2 or center+win//2>len(proxy):continue
        frame=padded[center:center+win];frame=frame-frame.mean()
        if np.sqrt(np.mean(frame*frame))<1e-5:continue
        spectrum=np.fft.rfft(frame,n=2048)
        corr=np.fft.irfft(spectrum*np.conj(spectrum),n=2048)[:high+1]
        square=np.concatenate(([0.0],np.cumsum(frame*frame)))
        lags=np.arange(high+1)
        difference=np.maximum(0,square[win-lags]+square[win]-square[lags]-2*corr)
        cmnd=np.ones(high+1)
        cmnd[1:]=difference[1:]*np.arange(1,high+1)/np.maximum(np.cumsum(difference[1:]),1e-15)
        candidates=np.flatnonzero(cmnd[low:high]<.15)+low
        if not len(candidates):continue
        lag=int(candidates[0])
        while lag<high and cmnd[lag+1]<cmnd[lag]:lag+=1
        delta=0.0
        if 0<lag<high:
            denominator=cmnd[lag-1]-2*cmnd[lag]+cmnd[lag+1]
            if abs(denominator)>1e-12:delta=float(np.clip(.5*(cmnd[lag-1]-cmnd[lag+1])/denominator,-.5,.5))
        pitches[i]=rate/(lag+delta);confidence[i]=1-cmnd[lag]
    return np.rint(centers*sr/rate).astype(np.int64),pitches,confidence


def correction_map(pcm,sr,params,*,controls=None):
    frames,f0,confidence=yin_track(pcm,sr)
    result=np.zeros(len(frames))
    voiced=np.isfinite(f0)&(confidence>=.85)
    def value(key,default):
        return np.broadcast_to((controls or {})[key](frames) if key in (controls or {}) else params.get(key,default), (len(frames),))
    a4=float(params.get('pitch.a4',440));strength=value('pitch.strength',25)/100
    max_shift=value('pitch.maxShift',50);retune=np.maximum(.02,value('pitch.retune',80)*.001)
    keys={'c':0,'c#':1,'db':1,'d':2,'d#':3,'eb':3,'e':4,'f':5,'f#':6,'gb':6,'g':7,'g#':8,'ab':8,'a':9,'a#':10,'bb':10,'b':11}
    scales={'major':(0,2,4,5,7,9,11),'minor':(0,2,3,5,7,8,10),'natural_minor':(0,2,3,5,7,8,10),'harmonic_minor':(0,2,3,5,7,8,11),'pentatonic_major':(0,2,4,7,9),'pentatonic_minor':(0,3,5,7,10),'dorian':(0,2,3,5,7,9,10),'mixolydian':(0,2,4,5,7,9,10)}
    scale=str(params.get('pitch.scale','auto')).lower();root=keys.get(str(params.get('pitch.key','auto')).lower(),0)
    allowed={(root+i)%12 for i in scales.get(scale,range(12))}
    changes=np.diff(np.r_[False,voiced,False].astype(int));begins=np.flatnonzero(changes==1);ends=np.flatnonzero(changes==-1)
    for begin,end in zip(begins,ends):
        if end-begin<8:continue
        midi=69+12*np.log2(f0[begin:end]/a4)
        center=midi.copy()
        if len(center)>15:center=sosfiltfilt(butter(2,2,fs=100,output='sos'),center,padlen=min(12,len(center)-1))
        notes=np.arange(math.floor(float(center.min()))-12,math.ceil(float(center.max()))+13)
        notes=np.array([n for n in notes if n%12 in allowed])
        target=notes[np.argmin(abs(center[:,None]-notes[None,:]),axis=1)]
        raw=100*(target-(center if params.get('pitch.preserveVibrato',True) else midi))
        raw[np.abs(raw)<1.0]=0.0  # Analysis uncertainty is not an instruction to detune an in-tune note.
        raw=np.clip(raw,-max_shift[begin:end],max_shift[begin:end])*strength[begin:end]
        alpha=np.exp(-.01/retune[begin:end])
        smooth=np.empty_like(raw);previous=raw[0]
        for i in range(len(raw)):
            previous=alpha[i]*previous+(1-alpha[i])*raw[i]
            smooth[i]=previous
        # Leave fast note transitions alone rather than inventing a stable note.
        stable=np.abs(np.gradient(center))<.7
        smooth[~stable]=0
        fade=min(3,len(smooth)//2)
        if fade:
            smooth[:fade]*=np.linspace(0,1,fade);smooth[-fade:]*=np.linspace(1,0,fade)
        result[begin:end]=smooth/100
    return frames,result
