"""Read-only source review probes; generated audio stays in a temporary directory."""
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import numpy as np
import soundfile as sf
from AudioEngine.dsp import apply_effect
from AudioEngine.graph import automation_envelope, apply_persisted_chain
from AudioEngine.io_engine import decode_float32_pcm
from AudioEngine.pitch_time import backend_stamp

root = Path.cwd()
destination = root / "docs/evidence/f1f4-review-2026-12-18/independent-results.json"
result = {"backend": backend_stamp()}
baseline = Path("/private/tmp/automix-f1f4-20261218/before/AudioEngine/dsp.py")
spec = importlib.util.spec_from_file_location("AudioEngine._review_baseline_dsp", baseline)
old = importlib.util.module_from_spec(spec)
spec.loader.exec_module(old)
old.REPO_ROOT = root
result["baselineDSP_SHA256"] = hashlib.sha256(baseline.read_bytes()).hexdigest()
sr = 48000
t = np.arange(sr) / sr
noise = np.random.default_rng(23).normal(0, .2, (1, sr)).astype("float32")
breath = (.05*np.sin(2*np.pi*7000*t))[None].astype("float32")
compatibility = []
for kind, parameter, x, extra in [
    ("noise_reduction", "noise_reduction.strength", noise, {"noise_reduction.reduction": 18}),
    ("breath", "breath.amount", breath, {"breath.range": 12}),
]:
    for value in [0, .0005, .05, .1, 50]:
        params = {parameter: value, **extra}
        before, _ = old.apply_effect(kind, x, sr, params)
        after, _ = apply_effect(kind, x, sr, params)
        delta = float(abs(after-before).max())
        compatibility.append({"effect": kind, "params": params,
            "beforeIdentity": bool(np.array_equal(before, x)),
            "maxAbsDelta": delta, "planTolerance": 1e-6,
            "withinTolerance": delta <= 1e-6})
result["staticCompatibility"] = compatibility
params = {"noise_reduction.profile":"selection", "noise_reduction.region":None,
    "noise_reduction.strength":.05, "noise_reduction.reduction":18}
before, _ = old.apply_effect("noise_reduction", noise, sr, params)
try:
    apply_effect("noise_reduction", noise, sr, params)
except ValueError as error:
    result["nearZeroSelection"] = {"params":params, "beforeIdentity":bool(np.array_equal(before,noise)),
        "afterError":str(error)}
else:
    raise AssertionError("Expected observed region-validation regression")
from jsonschema import validate
registry = json.loads((root/"registries/dsp_parameters.json").read_text())
accepted = []
for group in registry["effects"]:
    for definition in group["parameters"]:
        if definition["id"] in ("noise_reduction.strength","breath.amount"):
            schema = {key:definition[key] for key in ["type","enum","properties","required","additionalProperties"] if key in definition}
            schema.update(minimum=definition["min"],maximum=definition["max"])
            validate(.05,schema)
            accepted.append({"parameter":definition["id"],"value":.05,"accepted":True,
                "schema":schema,"policy":"NativeParameterSchema.swift:157-161"})
result["persistedParameterValidation"] = accepted
pitch_input = (.1*np.sin(2*np.pi*220*2**(35/1200)*np.arange(sr*2)/sr))[None].astype("float32")
node = {"id":"pitch-probe", "type":"pitch", "mode":"manual", "params":{
    "pitch.strength":100,"pitch.maxShift":100,"pitch.key":"A","pitch.scale":"major"},
    "paramLocks":[],"latencySamples":0,"tailPolicy":"none"}
lane = {"effectId":node["id"],"targetParam":"pitch.strength","mode":"manual",
    "bounds":[0,100],"points":[{"frame":0,"value":100},{"frame":sr*2-1,"value":100}],
    "interpolation":"linear","smoothingMs":50}
static,_,_ = apply_persisted_chain(pitch_input,sr,[node],[],permissions={"pitch":True})
automated,_,_ = apply_persisted_chain(pitch_input,sr,[node],[lane],permissions={"pitch":True})
def independent_fft_hz(pcm):
    segment = pcm[0,sr//2:sr*3//2].astype("float64")
    magnitude = abs(np.fft.rfft(segment*np.hanning(len(segment)),n=262144))
    k = 1+np.argmax(magnitude[1:])
    a,b,c = np.log(np.maximum(magnitude[k-1:k+2],1e-20))
    return float((k+.5*(a-c)/(a-2*b+c))*sr/262144)
result["pitchIndependentFFT"] = {"inputHz":independent_fft_hz(pitch_input),
    "staticHz":independent_fft_hz(static),"automatedHz":independent_fft_hz(automated),
    "staticConstantMaxAbsDelta":float(abs(static-automated).max()),
    "algorithm":"Hann-windowed FFT with logarithmic peak interpolation; no YIN oracle"}
assert result["pitchIndependentFFT"]["staticConstantMaxAbsDelta"] <= 1e-6
assert abs(1200*np.log2(result["pitchIndependentFFT"]["automatedHz"]/220)) <= 5

sparse = []
for rate in [44100, 48000, 96000]:
    frames = rate * 2
    grid = np.r_[0, 0, 17, 65535, 65536, frames-1, frames+100]
    for method in ["linear", "hold", "smooth"]:
        for target, bounds, values in [("gain.db", [-24,24], [-6,3,-2]),
                ("pitch.strength", [0,100], [0,100,50])]:
            for origin in [0, rate//2]:
                lane = {"mode":"manual", "targetParam":target, "points":[
                    {"frame": frame, "value": value} for frame,value in zip([0,rate//2,rate], values)],
                    "bounds":bounds, "smoothingMs":50, "interpolation":method,
                    "_previewOrigin":origin}
                full = automation_envelope(lane, frames, rate)
                sampled = automation_envelope(lane, frames, rate, grid)
                delta = float(abs(full[np.clip(grid,0,frames-1)]-sampled).max())
                assert delta == 0, (rate,method,target,origin,delta)
                sparse.append({"rate":rate,"method":method,"target":target,"origin":origin,"maxAbsDelta":delta})
result["sparseEnvelopeCases"] = sparse

downmix = []
with tempfile.TemporaryDirectory(prefix="automix-review-downmix-") as folder:
    folder = Path(folder)
    for channels in [1,2,3,6]:
        for active in range(channels):
            pcm = np.zeros((sr//4, channels), dtype=np.float32)
            pcm[:,active] = np.sin(2*np.pi*997*np.arange(len(pcm))/sr)*.3
            wav, mka = folder/"source.wav", folder/"source.mka"
            sf.write(wav, pcm, sr, subtype="FLOAT")
            source_hash = hashlib.sha256(wav.read_bytes()).hexdigest()
            subprocess.run(["ffmpeg","-nostdin","-v","error","-y","-i",str(wav),
                "-c:a","pcm_f32le",str(mka)], check=True)
            a,_,_ = decode_float32_pcm(wav, allow_multichannel_downmix=True)
            b,_,_ = decode_float32_pcm(mka, allow_multichannel_downmix=True)
            delta = float(abs(a-b).max())
            assert a.shape == b.shape and delta <= 1e-6, (channels,active,delta)
            if channels>2:
                assert np.array_equal(b[0],b[1])
                for source in [wav,mka]:
                    try: decode_float32_pcm(source)
                    except ValueError as error:
                        assert "requires explicit downmix confirmation" in str(error)
                    else: raise AssertionError("Missing multichannel consent guard")
            assert hashlib.sha256(wav.read_bytes()).hexdigest() == source_hash
            downmix.append({"channels":channels,"activeChannel":active,"maxAbsDelta":delta,
                "sourceUnchanged":True})
result["decoderCases"] = downmix
result["status"] = "residual-static-compatibility-failure"
destination.write_text(json.dumps(result, indent=2)+"\n")
print(json.dumps({"sparseEnvelopeCases":len(sparse),"decoderCases":len(downmix),
    "compatibilityFailures":[case for case in compatibility if not case["withinTolerance"]]},indent=2))
