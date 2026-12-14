"""Package checks only; does not execute the macOS app, DSP, or model inference."""
from pathlib import Path
import json,re,sqlite3,xml.etree.ElementTree as ET,base64
from collections import Counter
from jsonschema import Draft202012Validator
P=Path(__file__).parent; R=P/'registries'; C=P/'contracts'; U=P/'UI_Kit'; tests=[]
def load(p):return json.loads(p.read_text())
def check(name,condition,detail=''):
 tests.append((name,bool(condition),detail));assert condition,name+' '+detail
m=load(U/'manifest.json'); boards=load(R/'ui_actions.json'); actions=boards['actions']; b=boards['artboards']; notices=load(R/'notifications.json')['events']; dsp=load(R/'dsp_parameters.json')['effects']; params=[p for f in dsp for p in f['parameters']]; commands=load(C/'ipc_commands.json')['commands']; ids={x['artboard'] for x in b}; files={x['file'] for x in m}; keys={p['id'] for p in params}
check('SVG manifest',len(m)==150 and len(files)==150 and files=={'svg/'+p.name for p in (U/'svg').glob('*.svg')},str(len(m)))
for x in m:
 tree=ET.parse(U/x['file']); assert tree.getroot().tag.endswith('svg')
check('SVG XML',True,'150 parse successfully')
check('UI mapping',len(b)==150 and {x['file'] for x in b}==files and ids==set(range(1,151)))
check('Unique parameter IDs',len(keys)==len(params),str(len(params)))
for p in params:
 if p['type']=='number':assert p['min']<=p['default']<=p['max'] and p['step']>0,p['id']
 if 'enum' in p:assert p['default'] in p['enum'],p['id']
 if p.get('autoRange'):assert p['min']<=p['autoRange'][0]<=p['autoRange'][1]<=p['max'],p['id']
check('DSP defaults/ranges',True,f'{len(dsp)} groups; {len(params)} parameters')
check('All board references',all(set(x['artboards'])<=ids for x in dsp) and all(set(x['artboards'])<=ids for x in notices))
check('All parameter/action links',all(set(x['parameterIds'])<=keys and set(x['actionIds'])<=set(actions) and x['actionIds'] for x in b))
check('Notification code uniqueness',len({e['code'] for e in notices})==len(notices),str(len(notices)))
for e in notices:
 assert set(e['actionIds'])<=set(actions),e['code']; assert e['text']['vi'] and e['text']['en']; assert e['severity'] in ('error','warning','success','info'); assert set(re.findall(r'\{(\w+)\}',e['text']['vi']+e['text']['en']))<=set(e['variables']),e['code']
check('Notifications/locale/action refs',True,f'{len(notices)} events; VI/EN nonempty; variable declarations')
for k,v in actions.items():
 assert v['command'] in commands,k
 assert set(commands[v['command']]['payload']['required'])<=set(v['payloadBindings']),k
check('Command binding references',True,f'{len(actions)} action records; {len(commands)} command definitions')
for f in ('domain.schema.json','ipc_request.schema.json','ipc_response.schema.json','ipc_event.schema.json'):
 Draft202012Validator.check_schema(load(C/f))
check('JSON schemas',True,'4 Draft 2020-12 schemas structurally valid')
D=load(C/'domain.schema.json'); sample=load(C/'snapshot.example.json'); Draft202012Validator(D).validate(sample)
check('Snapshot fixture',True,'valid against domain schema')
req=load(C/'ipc_request.schema.json'); validator=Draft202012Validator(req); request={'requestId':'req1','method':'processing.start','projectId':'demo-project','revision':12,'idempotencyKey':'idem1','payload':{'intent':sample['intent']}};validator.validate(request)
wrong=json.loads(json.dumps(request));wrong['payload']['intent']['intensity']=.5
check('IPC positive/negative fixtures',not validator.is_valid(wrong),'valid start accepted; fractional intensity rejected')
wrong=json.loads(json.dumps(request));wrong.pop('idempotencyKey');check('IPC idempotency guard',not validator.is_valid(wrong))
con=sqlite3.connect(':memory:');con.executescript((C/'database_v1.sql').read_text());check('SQLite bootstrap',con.execute('PRAGMA integrity_check').fetchone()[0]=='ok' and not con.execute('PRAGMA foreign_key_check').fetchall())
for st in load(R/'state_transitions.json')['axes'].values():
 assert st['initial'] in st['transitions']; assert all(set(v)<=set(st['transitions']) for v in st['transitions'].values())
check('State matrix closure',True,'9 axes')
check('Master style weights',all(abs(sum(x['weights'].values())-1)<1e-9 for x in load(R/'mastering_profiles.json').values()))
check('Unverified releases blocked',all(not x['downloadEnabled'] and x['release'] is None for x in load(R/'model_registry.json')['models']))
# Gallery embeds exact SVG bytes for offline preview, not external resources.
html=(U/'preview.html').read_text(); raw=re.search(r'const data=(\[.*?\]);const q=',html,re.S).group(1);gallery=json.loads(raw)
check('Preview parity',len(gallery)==len(m) and all(base64.b64decode(x['src'].split(',',1)[1])==(U/x['file']).read_bytes() for x in gallery))
# Regression for reported exact UI labels.
def texts(n):
 f=next(x['file'] for x in m if x['id'].startswith(f'{n:02}-')); return [x.text or '' for x in ET.parse(U/f).getroot().findall('.//{*}text')]
check('Task-aware master CTA','Tự động Mastering' in texts(4) and 'Tự động Mix & Master' not in texts(4))
check('Missing model fallback','Dùng DSP' in texts(5) and 'Tải model' in texts(5))
check('Compressor new controls','Stereo link' in texts(11) and 'Dry/Wet' in texts(11))
check('One refine action',texts(18).count('Tinh chỉnh')==1)
check('Separate consent',any('Cho phép chỉnh cao độ?' in x for x in texts(60)) and any('Cho phép chỉnh nhịp biểu diễn?' in x for x in texts(123)))
check('Dynamic EQ positive range','4 dB' in texts(79) and 'Cut' in texts(79))
check('Limiter safety copy',any('Tắt limiter' in x for x in texts(89)))
report=['# Báo cáo kiểm tra bundle V6.0 / UI V5.0','','Kiểm tra tự động trên dữ liệu thiết kế, schema và file; không phải nghiệm thu ứng dụng.','','| Kiểm tra | Kết quả | Chi tiết |','|---|---|---|']+[f'| {n} | {"PASS" if p else "FAIL"} | {d} |' for n,p,d in tests]
report+=['','## Chưa kiểm thử','- Chưa chạy engine DSP, model, SwiftUI/AppKit, VoiceOver, resize tương tác hoặc benchmark Apple M1.','- Action registry kiểm tra tham chiếu và required-field binding; không chứng minh mọi action đã có adapter thực thi. Các response result adapter-specific còn cần type-level implementation/test.','- Model release URL/hash/license chưa được khóa; downloadEnabled=false cho đến khi có release đã xác minh.','- Các ngưỡng thuật toán và bộ profile là đề xuất cần hiệu chỉnh với bộ dữ liệu và nghe A/B.','- Kiểm tra SVG tĩnh không chứng minh đầy đủ không có lỗi căn chỉnh, tooltip, label overflow hay trạng thái chưa vẽ; dynamic controls từ registry.','- Không chấm 10/10 sản phẩm trước release gate.']
(P/'VALIDATION_REPORT.md').write_text('\n'.join(report)+'\n');print(len(tests),'checks passed')
