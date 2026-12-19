"""Postconditions on the single existing smoke; does not rerun the application flow."""
from pathlib import Path
import copy
import hashlib
import json
import sqlite3
import numpy as np
import soundfile as sf
from AudioEngine.canonical_json import canonical_sha256
from AudioEngine.snapshot_renderer import render_snapshot

qa=Path('/private/tmp/automix-r1-bypass-20261218')
db=qa/'smoke-data/studio.sqlite'
connection=sqlite3.connect(db.as_uri()+'?mode=ro',uri=True)
document=json.loads(connection.execute('SELECT document FROM jobs').fetchone()[0])
snapshot=json.loads(connection.execute('SELECT document FROM snapshots').fetchone()[0])
preview=json.loads((qa/'smoke-data/preview.json').read_text())
full,sr=sf.read(document['result']['masterOutputPath'],dtype='float32',always_2d=True)
window,preview_rate=sf.read(preview['result']['previewPath'],dtype='float32',always_2d=True)
assert preview_rate==sr and window.shape==full[48000:96000].shape
preview_delta=float(abs(window-full[48000:96000]).max())
assert preview_delta<=1e-6
assert document['processingBackend']==document['result']['processingBackend']
assert document['processingBackend']['dspRevision']==4
sources=document['sources']
original_digests={path:hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in sources.values()}
# One dry counterfactual for this same smoke fixture, not another end-to-end smoke.
control=copy.deepcopy(snapshot)
for effect in control['effects']:
    if effect['type'] in ('noise_reduction','breath'):effect['mode']='off'
control.pop('snapshotHash');control['snapshotHash']=canonical_sha256(control)
dry=render_snapshot(control,sources,str(qa/'smoke-dry-control'))
dry_master=next(output for output in dry['outputs'] if output['type']=='master')
counterpart,_=sf.read(dry_master['path'],dtype='float32',always_2d=True)
dry_delta=float(abs(counterpart-full).max())
assert counterpart.shape==full.shape and dry_delta<=1e-6
assert original_digests=={path:hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in sources.values()}
effects=json.loads(connection.execute('SELECT document FROM presets').fetchone()[0])['roleParams']['targets']
assert any(effect['params'].get('noise_reduction.strength')==.05 for target in effects for effect in target['effects'])
assert any(effect['params'].get('breath.amount')==.05 for target in effects for effect in target['effects'])
integrity=connection.execute('PRAGMA integrity_check').fetchall();fk=connection.execute('PRAGMA foreign_key_check').fetchall()
assert integrity==[('ok',)] and not fk
qc=json.loads(connection.execute('SELECT document FROM qc_reports').fetchone()[0])
assert qc['overall']=='PASS' and len(qc['gates'])==10
connection.close()
print(json.dumps({'previewFullMaxAbs':preview_delta,'sameGraphEffectsOffMaxAbs':dry_delta,
    'sourceHashes':original_digests,'dspRevision':4,'qc':qc,'integrity':integrity,'foreignKeys':fk,
    'singleSmokePostconditions':'passed'},indent=2))
