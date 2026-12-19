"""One-field PCM counterexample for the lost legacy source binding."""
import json
from pathlib import Path
import numpy as np
from AudioEngine.graph import render_processing_graph

n = 4800
tracks = [
    {"id":"target","pcm":np.full((2,n),.5,np.float32),"groupBusId":"master","effectIds":["fx"]},
    {"id":"key","pcm":np.full((2,n),.001,np.float32),"groupBusId":"master","effectIds":[]},
]
buses = [{"id":"master","type":"master","parentBusId":None,"effectIds":[]}]

def render(source):
    effect = {"id":"fx","type":"parallel_compression","mode":"manual","latencySamples":0,
              "params":{"parallel_compression.source":source,"parallel_compression.threshold":-24,
                        "parallel_compression.ratio":8,"parallel_compression.dryWet":100,
                        "parallel_compression.lookahead":0,"parallel_compression.attack":1,
                        "parallel_compression.release":40}}
    return render_processing_graph(tracks,48000,buses,[effect],[],[])[0]

a, b = render("key"), render(None)
result = {"scenario":"same valid PCM and manual parallel effect; only source binding key -> null",
          "frames":n,"rate":48000,"maxAbsDifference":float(np.max(abs(a-b))),
          "rmsWithSource":float(np.sqrt(np.mean(a*a))),"rmsAfterNull":float(np.sqrt(np.mean(b*b)))}
assert result["maxAbsDifference"] > .01
Path("/private/tmp/automix-residual-review-20261219/source-audio-impact.json").write_text(json.dumps(result,indent=2))
print(json.dumps(result))
