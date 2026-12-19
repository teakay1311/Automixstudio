"""Behavioral regression checks for the 6.1.2 Antigravity follow-up."""
import hashlib
import json
import subprocess

import numpy as np
import pytest
import soundfile as sf

from AudioEngine import io_engine as io
from AudioEngine.dsp import apply_effect, load_dsp_schema
from AudioEngine.exporter import write_processed_wav
from AudioEngine.graph import render_processing_graph
from AudioEngine.mixer import _preview_fader_mix
from AudioEngine.ai_adapters import verify_local_model_sha256


@pytest.mark.parametrize('kind', list(load_dsp_schema()))
def test_empty_effect_never_mutates_or_crashes(kind):
    source = np.zeros((2, 0), dtype=np.float32)
    result, latency = apply_effect(kind, source, 48000, sidechain_pcm=source)
    assert result.shape == source.shape and result.dtype == source.dtype
    assert result is not source and latency == 0


@pytest.mark.parametrize('target', [0, -1, 48001, True, 48000.0, float('nan')])
def test_bad_target_is_rejected_before_reading_file(target):
    with pytest.raises(ValueError, match='unsupportedTargetRate'):
        io.decode_float32_pcm('/does/not/exist', target_sr=target)


def test_ffprobe_na_uses_container_duration(tmp_path, monkeypatch):
    p = tmp_path / 'sample.mp3'; p.write_bytes(b'not soundfile')
    monkeypatch.setattr(io.subprocess, 'run', lambda *a, **kw: subprocess.CompletedProcess(a,0,json.dumps({'streams':[{'sample_rate':'48000','channels':2,'duration':'N/A','nb_frames':'N/A'}], 'format':{'duration':'1.5'}})))
    result = io.probe_audio(p)
    assert result['duration_sec'] == 1.5 and result['frames'] == 72000


def test_unknown_metadata_cannot_hide_overlong_pcm(tmp_path, monkeypatch):
    p = tmp_path / 'audio.wav'; sf.write(p, np.zeros((1000,2)),48000,subtype='FLOAT')
    monkeypatch.setattr(io,'MAX_TRACK_SECONDS',.01)
    original = io.probe_audio
    monkeypatch.setattr(io,'probe_audio',lambda p:{**original(p),'duration_sec':0})
    with pytest.raises(ValueError,match='trackTooLong'):io.decode_float32_pcm(p)


@pytest.mark.parametrize('fn', [lambda:render_processing_graph([],48000,[],[],[],[]),lambda:_preview_fader_mix([],48000,[],[],[],[],0,100)])
def test_empty_graph_has_domain_error(fn):
    with pytest.raises(ValueError,match='mix.noAudioInRegion'):fn()


def test_root_model_symlink_cannot_pass_hash(tmp_path):
    source = tmp_path/'source';source.write_bytes(b'weights')
    link = tmp_path/'link';link.symlink_to(source)
    assert not verify_local_model_sha256(str(link),hashlib.sha256(b'weights').hexdigest())['ok']


def test_master_writer_failure_preserves_existing_bytes(tmp_path,monkeypatch):
    target=tmp_path/'master.wav';target.write_bytes(b'old master')
    original=sf.info
    def fail(*args,**kwargs): raise OSError('injected readback failure')
    monkeypatch.setattr(sf,'info',fail)
    with pytest.raises(OSError):write_processed_wav(np.ones((2,100),np.float32),48000,str(target),[])
    assert target.read_bytes()==b'old master'
    assert not list(tmp_path.glob('.automix-export-*'))
    monkeypatch.setattr(sf,'info',original)


def test_writer_preserves_float_peaks_and_protects_sources(tmp_path):
    target=tmp_path/'master.wav';pcm=np.full((2,256),1.25,np.float32)
    write_processed_wav(pcm,48000,str(target),[])
    np.testing.assert_array_equal(sf.read(target,dtype='float32',always_2d=True)[0].T,pcm)
    before=target.read_bytes()
    with pytest.raises(ValueError,match='overwrite source'):write_processed_wav(pcm,48000,str(target),[str(target)])
    assert target.read_bytes()==before


def test_pitch_backend_preserves_float_headroom_and_length():
    from AudioEngine.pitch_time import stretch,backend_stamp
    rng=np.random.default_rng(9)
    source=rng.normal(0,.4,(2,12000)).astype(np.float32)
    small=stretch(source*.1,48000,1.1)
    large=stretch(source,48000,1.1)
    assert backend_stamp()['version']=='4.0.0+automix.1'
    assert large.shape==(2,13200)
    assert np.max(abs(large))>1.1  # A clipping/gain-adjusting CLI fails this.
    ratio=float(np.sum((small*10)*large)/np.sum(large*large))
    assert abs(ratio-1)<1e-5
    # R3's transient classification has small Float32 level-dependent roundoff.
    assert np.linalg.norm(small*10-large)/np.linalg.norm(large)<1e-4


def test_noise_selection_and_breath_regions_are_real():
    sr=48000;rng=np.random.default_rng(20);source=rng.normal(0,.02,(2,sr)).astype(np.float32)
    source[:,sr//2:]*=.1
    params={'noise_reduction.profile':'selection','noise_reduction.region':{'startFrame':0,'endFrame':sr//3},'noise_reduction.strength':100}
    first,_=apply_effect('noise_reduction',source,sr,params)
    second,_=apply_effect('noise_reduction',source,sr,{**params,'noise_reduction.region':{'startFrame':sr*2//3,'endFrame':sr}})
    assert np.max(abs(first-second))>1e-4
    region={'startFrame':12000,'endFrame':36000}
    result,_=apply_effect('breath',source*.3,sr,{'breath.amount':100,'breath.region':region})
    np.testing.assert_array_equal(result[:,:12000],source[:,:12000]*.3)
    np.testing.assert_array_equal(result[:,36000:],source[:,36000:]*.3)
    assert np.max(abs(result[:,15000:33000]-source[:,15000:33000]*.3))>1e-5


def test_auto_align_uses_only_related_reference():
    rng=np.random.default_rng(10);reference=rng.normal(0,.1,(2,48000)).astype(np.float32)
    delayed=np.pad(reference,((0,0),(120,0)))[:,:48000]
    result,_=apply_effect('offset_phase',delayed,48000,{'offset_phase.autoAlign':True,'offset_phase.source':'reference'},sidechain_pcm=reference)
    np.testing.assert_allclose(result[:,:-120],reference[:,:-120],atol=1e-6)
    with pytest.raises(ValueError,match='alignmentUncertain'):
        apply_effect('offset_phase',delayed,48000,{'offset_phase.autoAlign':True},sidechain_pcm=rng.normal(0,.1,reference.shape).astype(np.float32))


def test_parallel_detector_source_changes_gain_without_mixing_key():
    sr=48000;t=np.arange(sr)/sr;source=np.repeat((.05*np.sin(2*np.pi*440*t))[None,:],2,axis=0).astype(np.float32)
    params={'parallel_compression.source':'detector','parallel_compression.threshold':-18,'parallel_compression.ratio':10,'parallel_compression.attack':1,'parallel_compression.dryWet':100}
    quiet,_=apply_effect('parallel_compression',source,sr,params,sidechain_pcm=np.zeros_like(source))
    loud,_=apply_effect('parallel_compression',source,sr,params,sidechain_pcm=np.full_like(source,.8))
    assert np.sqrt(np.mean(loud*loud))<.5*np.sqrt(np.mean(quiet*quiet))


def test_breath_gain_is_smoothed_and_does_not_jump_at_region_edges():
    sr=48000
    source=np.random.default_rng(812).normal(0,.012,(2,sr)).astype(np.float32)
    output,_=apply_effect('breath',source,sr,{'breath.amount':100,'breath.region':{'startFrame':8000,'endFrame':40000}})
    # Recover the gain from nonzero PCM; the random source's own discontinuities
    # are not mistaken for changes introduced by the gain envelope.
    gain=np.divide(output[0],source[0],out=np.ones(sr,dtype=np.float32),where=source[0]!=0)
    maximum_step=float(np.max(abs(np.diff(gain))))
    assert np.min(gain)<.8
    assert maximum_step<.005
    np.testing.assert_array_equal(output[:,:8000],source[:,:8000])
    np.testing.assert_array_equal(output[:,40000:],source[:,40000:])
    print({'breathMaximumGainStep':maximum_step})


def test_real_ffmpeg_selects_first_audio_stream_and_enforces_actual_duration(tmp_path,monkeypatch):
    import shutil
    if not shutil.which('ffmpeg') or not shutil.which('ffprobe'):
        pytest.skip('FFmpeg is required for the compressed-import acceptance check')
    source=tmp_path/'two-streams.mkv'
    subprocess.run(['ffmpeg','-v','error','-f','lavfi','-i','sine=frequency=440:sample_rate=48000:duration=0.2',
                    '-f','lavfi','-i','sine=frequency=880:sample_rate=48000:duration=0.2',
                    '-map','0:a','-map','1:a','-c:a','pcm_s16le',str(source)],check=True,timeout=15)
    before=hashlib.sha256(source.read_bytes()).hexdigest()
    pcm,rate,_=io.decode_float32_pcm(source)
    frequency=np.fft.rfftfreq(pcm.shape[1],1/rate)[np.argmax(abs(np.fft.rfft(pcm[0])))]
    assert abs(frequency-440)<10
    monkeypatch.setattr(io,'MAX_TRACK_SECONDS',.05)
    actual_probe=io.probe_audio
    monkeypatch.setattr(io,'probe_audio',lambda p:{**actual_probe(p),'duration_sec':0})
    with pytest.raises(ValueError,match='trackTooLong'):io.decode_float32_pcm(source)
    assert hashlib.sha256(source.read_bytes()).hexdigest()==before


@pytest.mark.parametrize('operation',['fsync','replace'])
def test_atomic_writer_sync_or_publish_failure_keeps_previous_output(tmp_path,monkeypatch,operation):
    from AudioEngine import exporter
    output=tmp_path/'master.wav';output.write_bytes(b'previous master')
    def fail(*args,**kwargs):raise OSError('injected '+operation+' failure')
    monkeypatch.setattr(exporter.os,operation,fail)
    with pytest.raises(OSError,match='injected'):write_processed_wav(np.ones((2,256),np.float32),48000,str(output),[])
    assert output.read_bytes()==b'previous master'
    assert not list(tmp_path.glob('.automix-export-*'))
