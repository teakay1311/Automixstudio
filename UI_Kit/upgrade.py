import generate as g
from pathlib import Path
import math,json,re,textwrap
from PIL import ImageFont
R=g.ROOT; C=g.C
# Reuse the approved shell and components; replace artboards by stable ID.
old={m['id']:m for m in g.manifest}; g.manifest=[]
rect,line,txt,icon,button,toggle,wave,section,desc,field,notice,circle=g.rect,g.line,g.txt,g.icon,g.button,g.toggle,g.wave,g.section,g.desc,g.field,g.notice,g.circle
X=268; RGT=1412; WW=1144
font='/usr/share/fonts/opentype/inter/Inter-Regular.otf'
if not Path(font).exists(): font='/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'
def width(s,size=13): return ImageFont.truetype(font,size).getlength(s)
def wrap(s,w,size=13):
 out=[]; cur=''
 for word in s.split():
  nxt=(cur+' '+word).strip()
  if width(nxt,size)>w and cur: out.append(cur);cur=word
  else: cur=nxt
 return out+[cur] if cur else out
def para(x,y,s,w,size=13,col='muted',leading=19):
 for i,t in enumerate(wrap(s,w,size)):txt(x,y+i*leading,t,size,col)
def save(id,title=None,group=None,description=None):
 m=old.get(id,{})
 g.save(id,title or m.get('title',id),group or m.get('group','Chuyên sâu'),description or m.get('description','Thiết kế tĩnh · dữ liệu minh họa.'))
def shell(tab='Tổng quan',sub='Beat + Vocal · 2 track · 48 kHz · Đã lưu'):return g.shell(sub=sub,tab=tab)
def footer(primary='Tự động Mix & Master',second=None,playing=False,ab=False,progress=None):
 rect(241,826,1199,74,'bg');line(240,826,1440,826);circle(290,863,20,'soft');icon(280,853,'pause' if playing else 'play',20,'ink');txt(321,868,'01:24 / 04:12',13,'muted');
 if ab: button(440,846,42,'A','secondary',h=34);button(486,846,42,'B','primary',h=34);txt(540,868,'Cùng loudness',11,'muted'); sx=659
 else:sx=440
 if progress:txt(sx,851,progress,12,'muted');rect(sx,865,965-sx,5,'line',3);rect(sx,865,(965-sx)*.62,5,'ink',3)
 else:line(sx,863,970,863,'line',4);line(sx,863,sx+(970-sx)*.33,863,'ink',4);circle(sx+(970-sx)*.33,863,5,'ink')
 if second:button(985,844,174,second)
 button(1172,844,240,primary,'quiet' if primary.startswith('Chờ lựa chọn') else 'primary',h=38)
def control(x,y,w,label,value,typ='select',disabled=False):
 col='faint' if disabled else 'ink';txt(x,y+19,label,13,col,500)
 if typ=='read':txt(x+w,y+19,value,12,'muted',400,'end')
 elif typ=='toggle':toggle(x+w-36,y+5,value=='Bật' and not disabled)
 elif typ=='slider':
  txt(x+w,y+19,value,13,col,500,'end');line(x,y+34,x+w,y+34,'line',4);line(x,y+34,x+w*.44,y+34,'#B0B0B0' if disabled else 'ink',4);circle(x+w*.44,y+34,6,'bg','line' if disabled else 'ink')
 else:
  rect(x+w-154,y,154,32,'soft' if disabled else 'bg',6,'line');txt(x+w-142,y+21,value,12,col); 
  if typ=='select':icon(x+w-24,y+8,'down',15,col)
def check(x,y,label,on=True,disabled=False):
 rect(x,y,17,17,'ink' if on and not disabled else 'bg',4,'line');
 if on:icon(x+1,y+1,'check',15,'bg' if not disabled else 'muted')
 txt(x+26,y+13,label,13,'faint' if disabled else 'ink')
def pilltabs(x,y,labels,active):
 for l in labels:
  w=max(70,width(l,13)+26);button(x,y,w,l,'quiet' if l==active else 'secondary',h=32);x+=w+8

def graph(x,y,w,h,kind='eq'):
 # chart content with labelled axes and plot area
 rect(x,y,w,h,'bg',8,'line'); px=x+54;py=y+35; pw=w-78;ph=h-78
 if kind in ('eq','mask','spectrum','dynamic'):
  for j,v in enumerate([12,6,0,-6,-12]): yy=py+ph*j/4;line(px,yy,px+pw,yy,'line');txt(px-9,yy+4,str(v),11,'muted',400,'end')
  for j,v in enumerate(['20','60','200','1k','4k','10k','20k']):xx=px+pw*j/6;line(xx,py,xx,py+ph,'line');txt(xx,py+ph+20,v,11,'muted',400,'middle')
  if kind in ('mask','spectrum'):
   for k in range(2):
    pts=' '.join(f'{px+pw*i/100},{py+ph*(.45+.17*math.sin(i*.08+k*1.6)+.08*math.cos(i*.27+k))}' for i in range(101));g.a(f'<polyline points="{pts}" fill="none" stroke="{["#365E83","#888888"][k]}" stroke-width="2"/>')
  else:
   pts=[]
   for i in range(101):
    z=i/100; v=.5+.43*math.exp(-z*25)+.12*math.exp(-((z-.34)/.09)**2)-.10*math.exp(-((z-.68)/.12)**2);pts.append(f'{px+pw*z},{py+ph*v}')
   g.a(f'<polyline points="{" ".join(pts)}" fill="none" stroke="#242424" stroke-width="2.5"/>')
   for z,v in [(.12,.52),(.34,.62),(.68,.4),(.9,.5)]:circle(px+pw*z,py+ph*v,5,'bg','ink')
  txt(x+13,y+19,'dB',11,'muted');txt(x+w-12,y+h-9,'Hz',11,'muted',400,'end')
 elif kind in ('compress','gate','limit','saturation'):
  for j in range(5):
   xx=px+pw*j/4; yy=py+ph*j/4;line(xx,py,xx,py+ph);line(px,yy,px+pw,yy);txt(xx,py+ph+18,str(-60+j*15),10,'muted',400,'middle');txt(px-8,yy+4,str(-j*15),10,'muted',400,'end')
  line(px,py+ph,px+pw,py,'faint',1,'5 4');
  if kind=='saturation':p=f'M {px} {py+ph} C {px+pw*.4} {py+ph*.8} {px+pw*.6} {py+ph*.12} {px+pw} {py+ph*.08}'
  elif kind=='gate':p=f'M {px} {py+ph} L {px+pw*.4} {py+ph} L {px+pw*.55} {py+ph*.45} L {px+pw} {py}'
  else:p=f'M {px} {py+ph} L {px+pw*.7} {py+ph*.3} L {px+pw} {py+ph*(.2 if kind=="compress" else .28)}'
  g.a(f'<path d="{p}" fill="none" stroke="#222" stroke-width="2.5"/>');txt(x+12,y+20,'Đầu ra (dB)',11,'muted');txt(x+w/2,y+h-10,'Đầu vào (dB)',11,'muted',400,'middle')
 elif kind in ('pitch','automation','timing','transient','restoration','reverb','delay','multiband'):
  for j in range(5):line(px,py+ph*j/4,px+pw,py+ph*j/4)
  for j in range(5):xx=px+pw*j/4;line(xx,py,xx,py+ph);txt(xx,py+ph+18,f'{j*2} s',11,'muted',400,'middle')
  if kind in ('pitch','automation'):
   pts=' '.join(f'{px+pw*i/100},{py+ph*(.65-.12*(i//25)+.025*math.sin(i*.9))}' for i in range(101));g.a(f'<polyline points="{pts}" fill="none" stroke="#222" stroke-width="2.5"/>');
   for i in range(5):circle(px+pw*i/4,py+ph*(.65-.12*min(i,4)),4,'bg','ink')
  elif kind=='multiband':
   for i in range(4):rect(px+pw*i/4+2,py+15,pw/4-4,ph-30,['#E9ECEF','#F0F0F0','#E5E9E7','#F1F1F1'][i],4);txt(px+pw*(i+.5)/4,py+ph/2,['Low','Low-mid','High-mid','High'][i],12,'ink',500,'middle');
  else:
   wave(px,py+10,pw,ph*.35,8,'#888');wave(px,py+ph*.55,pw,ph*.32,8,'#333');txt(px+5,py+12,'Trước',10,'muted');txt(px+5,py+ph*.55,'Sau',10,'muted')
 elif kind=='stereo':
  cx=px+pw/2;cy=py+ph/2;r=min(pw,ph)*.45
  for z in [.33,.66,1]:circle(cx,cy,r*z,'bg','line')
  line(cx-r,cy,cx+r,cy);line(cx,cy-r,cx,cy+r);txt(cx-r-14,cy+4,'L',12,'muted');txt(cx+r+8,cy+4,'R',12,'muted');
  for i in range(90):
   t=i*.43;circle(cx+math.sin(t)*r*.55*math.sin(t*.73),cy+math.cos(t)*r*.85,1.5,'#888888')
  txt(x+w/2,y+h-12,'Tương quan: +0,82 · minh họa',12,'muted',400,'middle')
 else:wave(px,py,pw,ph,5)

def overview(id,items,kind,processing=False,missing=False):
 shell(sub=f'{kind} · {len(items)} track · 48 kHz · '+('Đang xử lý' if processing else 'Đã lưu'))
 if processing:rect(1264,80,150,34,'bg');button(1266,82,146,'Đã khóa','quiet','lock',30)
 # compact configuration band; one action in footer
 rect(X,139,WW,58,'soft',8)
 for i,(k,v) in enumerate([('Công việc','Mix & Master' if kind!='Bài nhạc hoàn chỉnh' else 'Mastering'),('Chế độ','Thông minh'),('Phong cách','Tự động'),('Âm lượng','Tự động')]):
  xx=X+16+i*237;txt(xx,157,k,11,'muted');txt(xx,179,v,14,'faint' if processing else 'ink',500);icon(xx+182,161,'lock' if processing else 'down',15)
 button(1274,150,124,'Tùy chỉnh','quiet' if processing else 'secondary','lock' if processing else 'sliders',34)
 section(X,226,'Nguồn âm thanh');button(1272,207,140,'Mở timeline','secondary',h=30)
 if kind=='Bài nhạc hoàn chỉnh':
  rect(X,243,WW,222,'bg',8,'line');txt(X+16,268,items[0][0],14,'ink',600);txt(RGT-16,268,'Stereo · 48 kHz · 04:12',12,'muted',400,'end');wave(X+16,287,WW-32,136,12,'#626262');
  for i in range(5):txt(X+16+i*(WW-32)/4,447,f'{i}:00',11,'muted',400,'middle' if i not in (0,4) else ('start' if i==0 else 'end'))
  if missing:
   notice(X,483,WW,'Cần model tách giọng hát','Tải model hoặc tiếp tục mastering stereo không tách stem.','warn');button(1110,500,142,'Dùng DSP');button(1262,500,136,'Tải model','primary')
   graph(X,572,660,220,'spectrum');section(960,595,'Kế hoạch thay thế');para(960,620,'Chỉ xử lý bản stereo. Không thể chỉnh riêng vocal nếu chưa có stem.',440)
  else:
   graph(X,489,660,303,'spectrum');section(960,516,'Phân tích thông minh');para(960,545,'Cân bằng phổ và độ động; ưu tiên bảo toàn bản gốc. Tách nhạc chỉ khi cần chỉnh riêng thành phần.',430);button(960,618,160,'Xem báo cáo');button(960,666,160,'Phân tích lại','secondary','refresh')
 else:
  rh=47 if len(items)>4 else 92;g.tracks(X,258,WW,items,rh); yy=258+len(items)*rh+31
  section(X,yy,'Phân tích thông minh');button(1266,yy-22,146,'Phân tích lại','quiet' if processing else 'secondary','lock' if processing else 'refresh',30)
  if processing:notice(X,yy+17,WW,'Đang xử lý · 62%','Đã khóa thay đổi nguồn và thông số của tác vụ hiện tại.','info');
  else:
   for j,(t,b) in enumerate([('Vocal đang bị nhạc nền lấn át','Giảm masking theo hoạt động của vocal.'),('Độ động chưa ổn định','Gain riding và compression có kiểm soát.')]):
    if yy+55+j*45<802:circle(X+5,yy+31+j*45,4,'amber');txt(X+19,yy+35+j*45,t,14,'ink',500);txt(X+19,yy+53+j*45,b,12,'muted')
   if len(items)==2:graph(X+610,yy+15,534,240,'mask');txt(X,yy+151,'Giữ nguyên cao độ, timing và cấu trúc.',12,'muted');button(X,yy+173,142,'Xem báo cáo')
 footer('Hủy xử lý' if processing else ('Chờ lựa chọn model / DSP' if missing else 'Tự động Mastering' if kind=='Bài nhạc hoàn chỉnh' else 'Tự động Mix & Master'),None if processing else 'Nghe thử nhanh',progress='Đang cân bằng track · 62%' if processing else None);save(id)
for args in [('02-beat-vocal',g.A,'Beat + Vocal'),('03-multitrack',g.B,'Đa track'),('04-full-song',g.F,'Bài nhạc hoàn chỉnh'),('05-missing-model',g.F,'Bài nhạc hoàn chỉnh',False,True),('06-processing',g.A,'Beat + Vocal',True)]:overview(*args)
# Dedicated effect editors: same frame, charts specific to effect, compact controls.
FX=[
('10-eq','EQ tham số','eq',[('Loại bộ lọc','Bell'),('Tần số','320 Hz','slider'),('Gain','−2.0 dB','slider'),('Q','1.2','slider'),('Dải đang chọn','2 / 4'),('Bật dải','Bật','toggle'),('Slope HP/LP','Không áp dụng','read')],'EQ tĩnh'),
('11-dynamics','Compressor','compress',[('Threshold','−18 dB','slider'),('Ratio','3:1','slider'),('Attack','20 ms','slider'),('Release','100 ms','slider'),('Knee','6 dB','slider'),('Makeup gain','+2 dB','slider'),('Detector','RMS'),('Lookahead','0 ms','slider'),('Stereo link','100%','slider'),('Dry/Wet','100%','slider')],'Dynamics'),
('12-restoration','Phục hồi âm thanh','restoration',[('Giảm nhiễu','4 dB','slider'),('De-hum','50 Hz'),('De-click','Tự động'),('De-clip','Tắt'),('DC offset','Bật','toggle'),('De-plosive','Tự động'),('Hơi thở','Nhẹ'),('De-reverb','Tắt')],'Phục hồi'),
('13-pitch-timing','Chỉnh cao độ','pitch',[('Cho phép chỉnh pitch','Tắt','toggle'),('Key / scale','C major'),('Cường độ','25%','slider'),('Retune','80 ms','slider'),('Giữ formant','Bật','toggle'),('Giữ vibrato','Bật','toggle'),('Độ tin cậy','0,85','read')],'Pitch & timing'),
('14-space-stereo','Reverb','reverb',[('Loại không gian','Plate'),('Pre-delay','25 ms','slider'),('Decay','1,2 s','slider'),('Damping','45%','slider'),('High-pass','180 Hz','slider'),('Low-pass','7 kHz','slider'),('Send','−18 dB','slider'),('Ducking','Tự động')],'Không gian'),
('15-routing-masking','Spectral Masking & Sidechain','mask',[('Nguồn detector','Lead Vocal'),('Track đích','Instrumental'),('Dải ưu tiên','1–4 kHz'),('Mức giảm tối đa','3 dB','slider'),('Attack','20 ms','slider'),('Release','150 ms','slider'),('Bus đầu ra','Music Bus'),('Bù độ trễ','Tự động')],'Routing'),
('16-automation','Automation','automation',[('Tham số','Vocal Gain'),('Chế độ','Tự động'),('Điểm đang chọn','Verse · +0,8 dB'),('Độ mượt','250 ms','slider'),('Giới hạn','±2 dB','slider'),('Khóa điểm','Bật','toggle')],'Automation'),
('79-dynamic-eq','Dynamic EQ','dynamic',[('Tần số','3,2 kHz','slider'),('Q','2,0','slider'),('Threshold','−20 dB','slider'),('Range','4 dB','slider'),('Hướng','Cut'),('Ratio','2:1','slider'),('Attack','15 ms','slider'),('Release','120 ms','slider'),('Detector','Band / Peak')],'EQ động'),
('80-multiband','Multiband Compressor','multiband',[('Dải đang chọn','Low-mid'),('Crossover 1','120 Hz','slider'),('Crossover 2','1 kHz','slider'),('Crossover 3','5 kHz','slider'),('Threshold','−18 dB','slider'),('Ratio','2:1','slider'),('Attack','20 ms','slider'),('Release','120 ms','slider'),('Makeup gain','0 dB','slider'),('Solo dải','Tắt','toggle'),('Dry/Wet','100%','slider')],'Dynamics'),
('81-deesser','De-esser','dynamic',[('Dải detector','4–10 kHz'),('Tần số trung tâm','5,8 kHz','slider'),('Threshold','−24 dB','slider'),('Mức giảm tối đa','4 dB','slider'),('Attack','3 ms','slider'),('Release','80 ms','slider'),('Nghe detector','Tắt','toggle'),('Kiểu xử lý','Split-band')],'Dynamics'),
('82-gate-expander','Gate & Expander','gate',[('Kiểu','Expander'),('Threshold','−42 dB','slider'),('Ratio','2:1','slider'),('Range','12 dB','slider'),('Hold','40 ms','slider'),('Attack','5 ms','slider'),('Release','150 ms','slider')],'Dynamics'),
('83-transient','Transient Shaper','transient',[('Attack','+15%','slider'),('Sustain','−10%','slider'),('Sensitivity','50%','slider'),('Dry/Wet','80%','slider'),('Output gain','0 dB','slider')],'Dynamics'),
('84-saturation','Saturation','saturation',[('Kiểu','Soft clip'),('Drive','2 dB','slider'),('Dry/Wet','15%','slider'),('Output gain','−1 dB','slider'),('Oversampling','2×'),('Bù gain','Bật','toggle')],'Tone'),
('85-delay','Delay','delay',[('Tempo sync','Bật','toggle'),('Nhịp','1/8 dotted'),('Time','375 ms','slider'),('Feedback','20%','slider'),('High-pass','180 Hz','slider'),('Low-pass','6 kHz','slider'),('Dry/Wet','12%','slider'),('Ducking','Tự động')],'Không gian'),
('86-stereo','Stereo & Mid/Side','stereo',[('Width','100%','slider'),('Balance','Center','slider'),('Mid gain','0 dB','slider'),('Side gain','0 dB','slider'),('Mono bass','Tự động'),('Mono preview','Tắt','toggle'),('Correlation','+0,82','read')],'Không gian'),
('87-phase','Phase & Polarity','timing',[('Nguồn liên quan','Mic 2'),('Offset','0 samples','slider'),('Polarity','Giữ nguyên'),('Tự căn phase','Tắt','toggle'),('Bù latency','Bật','toggle'),('Kiểm tra mono','Bật','toggle')],'Routing'),
('88-timing','Timing & Offset','timing',[('Track','Lead Vocal'),('Offset','0 ms','slider'),('Chỉnh biểu diễn','Tắt','toggle'),('Vùng chọn','01:12–01:18'),('Time stretch','100%','slider'),('Giữ formant','Bật','toggle')],'Pitch & timing'),
('89-limiter','True Peak Limiter','limit',[('Ceiling','−1 dBTP','slider'),('Input gain','+1 dB','slider'),('Lookahead','5 ms','slider'),('Release','Auto'),('Oversampling','4×'),('Loudness mục tiêu','−14 LUFS'),('Giới hạn giảm gain','3 dB','slider')],'Mastering'),
('90-parallel','Parallel Compression','compress',[('Nguồn','Drum Bus'),('Threshold','−24 dB','slider'),('Ratio','6:1','slider'),('Attack','15 ms','slider'),('Release','120 ms','slider'),('Wet','25%','slider'),('Bù latency','Bật','toggle')],'Dynamics'),
('91-sidechain','Sidechain Compression','compress',[('Nguồn detector','Kick'),('Track đích','Bass'),('Threshold','−20 dB','slider'),('Ratio','3:1','slider'),('Attack','10 ms','slider'),('Release','100 ms','slider'),('Detector filter','60–150 Hz'),('Mức giảm tối đa','3 dB','slider')],'Routing'),
]
def fx(id,title,kind,controls,category):
 shell('Mastering' if id=='89-limiter' else 'Mixer');section(X,153,title);txt(X,176,('Lead Vocal · De-reverb chưa khả dụng · DC offset độc lập' if id=='145-dereverb' else 'Lead Vocal · Hiệu ứng không phá hủy · thông số minh họa') if id!='89-limiter' else 'Master Bus · thông số minh họa',12,'muted');pilltabs(1090,140,['Tự động','Thủ công','Tắt'],'Tắt' if id=='13-pitch-timing' else 'Thủ công')
 graph(X,196,704,390,kind);xx=996;line(984,192,984,803);section(xx,216,'Thông số');
 for i,p in enumerate(controls):
  label,val,*typ=p; t=typ[0] if typ else 'select';control(xx,239+i*min(62, 450/max(1,len(controls)-1)),416,label,val,t,disabled=(id=='13-pitch-timing' and i>0) or (id=='88-timing' and i in (3,4,5)) or (id=='145-dereverb' and i in (1,2)))
 if id=='89-limiter':
  para(X,615,'Tắt limiter không tắt kiểm tra True Peak đầu ra. Nếu vượt ceiling, giảm gain hoặc chặn xuất.',680);check(X,688,'Kiểm tra an toàn đầu ra luôn bật')
 elif id=='10-eq':
  button(X,600,120,'Thêm dải','secondary','plus');button(X+130,600,116,'Xóa dải','secondary','trash');pilltabs(X,649,['Dải 1','Dải 2','Dải 3','Dải 4'],'Dải 2');txt(X,717,'Dải 2 · Bell · 320 Hz · −2 dB',13,'muted')
 elif kind in ('compress','limit','gate'):
  txt(X,615,'Gain reduction',13,'muted');rect(X,628,704,12,'soft',5);rect(X,628,212,12,'#646464',5);txt(X,662,'−3,2 dB · minh họa',13,'ink',500);check(X,688,'Bù loudness khi nghe A/B')
 elif kind=='automation':
  button(X,600,138,'Thêm điểm','secondary','plus');button(X+148,600,128,'Xóa điểm','secondary','trash');button(X+286,600,158,'Đặt lại đoạn');txt(X,666,'Intro · Verse · Chorus · Outro',13,'muted')
 else:
  check(X,612,'So sánh A/B tại cùng loudness');txt(X,653,'Đồ thị và số liệu minh họa, không phải kết quả đo.',12,'muted')
 button(X,757,164,'Khôi phục mặc định');button(X+174,757,152,'Khóa thông số','secondary','lock');button(1230,757,182,'Lưu thông số','secondary');footer('Tự động Mix & Master','Nghe thử nhanh',ab=False);save(id,title,'Chuyên sâu',category+' · đồ thị và điều khiển chuyên biệt.')
for p in FX:fx(*p)
# Main timeline, track list, mixer, results and refinement.
shell(sub='Đa track · 7 track · 48 kHz');pilltabs(X,138,['Timeline','Danh sách','Automation'],'Timeline');button(902,138,113,'Vùng chọn');button(1025,138,113,'Offset');button(1148,138,118,'Chiều cao');button(1276,138,136,'−  Zoom  +');txt(X,200,'Track · vị trí bắt đầu',12,'muted');tx=510;tw=890
for i in range(9):xx=tx+i*tw/8;txt(xx,200,f'{i//2}:{i%2*30:02d}',11,'muted',400,'middle');line(xx,215,xx,727)
for i,(n,r) in enumerate(g.B):
 yy=215+i*72;rect(X,yy,220,66,'soft',6);txt(X+12,yy+23,n,14,'ink',500);txt(X+12,yy+44,r+' · M  S · 0 ms',11,'muted');rect(tx,yy+5,tw,56,'#F1F1F1',4);wave(tx+5,yy+9,tw-10,48,i+3,sparse=i<2)
rect(800,215,135,504,'#D9E3EA33');line(800,213,800,725,'ink',1);line(935,213,935,725,'ink',1);txt(X,765,'Vùng chọn: 01:18 – 01:36 · 18 giây',13,'muted');button(1066,743,166,'Đặt điểm bắt đầu');button(1242,743,170,'Xóa vùng chọn');footer(second='Nghe vùng chọn');save('07-timeline')
shell('Mixer',sub='Đa track · 7 track · 48 kHz');section(X,160,'Mixer');pilltabs(1100,144,['Theo track','Theo bus'],'Theo track');desc(X,186,'7 track riêng biệt · FX và Master Bus. Chọn FX để mở điều khiển chuyên sâu.');
for i,n in enumerate(['Lead Vocal','Backing Vocal','Kick','Snare','Bass','Guitar','Piano','FX Bus','Master']):
 xx=X+i*127;w=119;rect(xx,210,w,538,'soft',7,'line');txt(xx+w/2,235,n,12,'ink',600,'middle');button(xx+10,252,99,'FX','secondary',h=30);circle(xx+w/2,315,17,'bg','line');line(xx+w/2,315,xx+w/2,301,'ink',2);txt(xx+w/2,346,'Pan: C',11,'muted',400,'middle');button(xx+10,365,44,'M',h=28);button(xx+65,365,44,'S',h=28);line(xx+43,420,xx+43,646,'line',5);rect(xx+29,477+i%4*20,28,16,'bg',3,'#AAAAAA');rect(xx+84,420,8,226,'line',3);rect(xx+84,486+i%3*20,8,160-i%3*20,'#6C9C7B',3);txt(xx+w/2,680,f'{-i*0.9:.1f} dB',13,'ink',500,'middle');icon(xx+51,704,'lock',17)
footer(second='Nghe thử nhanh');save('08-mixer')
shell('Mixer');section(X,160,'Lead Vocal · Thông số track');desc(X,183,'Chọn nhóm hiệu ứng để mở bảng điều khiển riêng.');wave(X,215,WW,92,2,sparse=True);line(X,328,RGT,328)
for i,(name,sub,mode) in enumerate([('Phục hồi','Noise, hum, click, clip','Tự động'),('Pitch & timing','Cao độ, offset, formant','Tắt'),('EQ & Dynamic EQ','Tần số và cộng hưởng','4 dải'),('Dynamics','Compressor, de-esser, gate','Tự động'),('Tone','Saturation, transient','Tắt'),('Không gian','Reverb, delay, stereo','Tự động'),('Routing','Bus, masking, sidechain','Tự động'),('Automation','Gain và hiệu ứng theo đoạn','Tự động')]):
 xx=X+(i%2)*582;yy=348+(i//2)*104;rect(xx,yy,562,90,'bg',8,'line');txt(xx+14,yy+26,name,15,'ink',600);txt(xx+14,yy+47,sub,12,'muted');txt(xx+442,yy+47,mode,12,'muted',400,'end');button(xx+455,yy+22,93,'Mở',h=34)
footer(second='Nghe thử nhanh');save('09-track-inspector')
shell('Mastering');section(X,158,'Hoàn thiện bản master');g.config(X,178,WW);graph(X,268,680,300,'eq');section(980,290,'Chuỗi xử lý');
for i,(n,v) in enumerate([('EQ tổng thể','Tự động'),('Dynamics / Multiband','Tự động'),('Saturation','Tắt'),('Stereo / Mid-Side','Tự động'),('True Peak Limiter','−1 dBTP'),('Loudness mục tiêu','−14 LUFS')]):control(980,310+i*56,432,n,v)
section(X,598,'Chỉ số master · minh họa');
for i,(n,v) in enumerate([('Loudness','−14 LUFS'),('True Peak','−1 dBTP'),('LRA','7 LU')]):txt(X+i*224,624,n,12,'muted');txt(X+i*224,653,v,20,'ink',600)
notice(X,704,WW,'Nhạc tham chiếu (tùy chọn)','Có thể mastering độc lập, không cần bài mẫu.','info','Chọn file');footer('Mastering tự động','Nghe thử nhanh');save('17-mastering')
def results(id='18-results',stale=False):
 shell('Kết quả',sub='Beat + Vocal · Bản master 01 · '+('Cần xử lý lại' if stale else 'Đã lưu'));section(X,158,'Kết quả cần cập nhật' if stale else 'Đã hoàn thiện bài nhạc');desc(X,183,'Thông số đã thay đổi sau lần render.' if stale else 'Kiểm tra kỹ thuật đạt trong ví dụ. Nghe A/B trước khi xuất.');button(1245,141,167,'Phiên bản 01','secondary','down')
 for i,(n,c) in enumerate([('A — Bản mix ban đầu','#AAAAAA'),('B — Bản master','#333333')]):
  yy=210+i*112;txt(X,yy,n,13,'ink',500);rect(X,yy+12,WW,87,'soft',7);wave(X+12,yy+21,WW-24,65,12+i,c)
 pilltabs(X,444,['A · Ban đầu','B · Đã xử lý'],'B · Đã xử lý');check(598,452,'Cân bằng loudness');check(878,452,'Đồng bộ thời gian');
 for i,(n,v) in enumerate([('Loudness','−14.0 LUFS'),('True Peak','−1.0 dBTP'),('Clipping mới','0 sample'),('Mono','Đạt')]):
  xx=X+i*286;txt(xx,519,n,12,'muted');txt(xx,550,v,22,'ink',600)
 line(X,575,RGT,575);section(X,608,'Thay đổi đã thực hiện');desc(X,632,'Gain vocal · EQ · Giảm masking · Compression · Mastering');button(1250,593,162,'Báo cáo chi tiết');
 if stale:notice(X,684,WW,'Bản xuất hiện tại là phiên bản cũ','Chạy lại xử lý hoặc chọn xuất bản đã lưu một cách rõ ràng.','warn','Xem phiên bản')
 else:notice(X,684,WW,'Nghe xác nhận trước khi xuất','Chỉ số kỹ thuật không thay thế đánh giá chất lượng bằng tai.','info')
 footer('Xử lý lại' if stale else 'Xuất bài nhạc','Tinh chỉnh',ab=True);save(id,'Kết quả đã lỗi thời' if stale else None,'Trạng thái' if stale else None)
results();results('94-stale-result',True)
shell('Kết quả');section(X,157,'Tinh chỉnh bản nhạc');desc(X,183,'Thay đổi theo cảm nhận hoặc mô tả yêu cầu. Nghe thử trước khi lưu phiên bản.');
for i,(n,v) in enumerate([('Độ rõ giọng hát','Rõ hơn · 65%'),('Âm trầm','Cân bằng · 50%'),('Không gian','Cân bằng · 50%'),('Lực & độ động','Mềm hơn · 45%')]):control(X,220+i*70,695,n,v,'slider')
rect(X,515,695,108,'bg',9,'line');txt(X+14,540,'Bạn muốn điều chỉnh bài nhạc như thế nào?',13,'muted');txt(X+14,572,'Vocal rõ hơn nhưng vẫn tự nhiên.',15,'ink');button(X+506,580,175,'Phân tích yêu cầu','secondary',h=30);pilltabs(X,638,['Bớt chói','Bass mạnh hơn','Giữ tự nhiên'],'Giữ tự nhiên');
line(984,201,984,790);section(1004,227,'Kế hoạch tinh chỉnh');
for i,s in enumerate(['Gain vocal: tăng nhẹ','Masking: giảm có kiểm soát','EQ: ưu tiên độ rõ','Pitch / timing: giữ nguyên']):icon(1004,252+i*42,'check',17,'green');txt(1030,266+i*42,s,13)
para(1004,461,'Cả thanh chỉnh cảm nhận và yêu cầu tiếng Việt đều cập nhật cùng một kế hoạch. Không cộng dồn hiệu ứng trùng lặp.',400);button(X,755,170,'Đặt lại tinh chỉnh');footer('Áp dụng & xử lý lại','Nghe thử nhanh',ab=True);save('29-refine')
# Full workspace settings with denser rows and new controls.
extra={
 'Chung':[('Ngôn ngữ','Tiếng Việt'),('Giao diện','Sáng'),('Chế độ mặc định','Thông minh'),('Giữ đặc trưng âm thanh','Bật'),('Tự lưu dự án','Bật'),('Khi xử lý xong','Mở kết quả'),('Hướng dẫn ngắn','Bật'),('Tạo dự án khi kéo thả','Bật'),('Phím tắt','Xem phím tắt'),('Thiết lập mặc định','Khôi phục')],
 'Hiệu năng':[('Chế độ hiệu năng','Cân bằng'),('Ngân sách RAM mục tiêu','6 GB'),('GPU Apple Silicon','Tự động'),('Giải phóng model sau khi dùng','Bật'),('Tác vụ nặng đồng thời','1 · cố định'),('Bảo vệ nhiệt & bộ nhớ','Luôn bật')],
 'Âm thanh & xuất file':[('Thiết bị phát','Mặc định hệ thống'),('Sample rate dự án','Theo nguồn'),('Buffer phát lại','Tự động'),('Định dạng mặc định','WAV 24-bit'),('Kênh xuất','Stereo'),('Chất lượng MP3','320 kbps'),('Chất lượng AAC','256 kbps'),('Loudness / True Peak','Auto / −1 dBTP'),('Dither PCM','Tự động'),('Kiểm tra sau mã hóa','Bật'),('Xuất nhanh','Dùng thiết lập gần nhất')],
 'Lưu trữ':[('Thư mục dự án','Thay đổi'),('Thư mục model','Thay đổi'),('Thư mục xuất file','Thay đổi'),('Giới hạn cache','20 GB'),('Dọn cache cũ','30 ngày'),('Sao lưu dự án','Bật')],
 'Chẩn đoán':[('Môi trường ARM64','Kiểm tra'),('Python / FFmpeg / DSP','Kiểm tra'),('MLX / Core ML','Kiểm tra'),('Giấy phép code & weights','Xem chi tiết'),('Kiểm thử inference','Chạy kiểm tra'),('Nhật ký xử lý','Mở log'),('Báo cáo tài nguyên','Xuất báo cáo'),('Phiên bản ứng dụng','Kiểm tra cập nhật')]}
for id,name,_ in g.SETTINGS:
 if name=='Model AI':
  g.settings_page(name);rect(X,775,WW,120,'bg');line(X,775,RGT,775);txt(X,804,'Đã cài: 164 MiB · minh họa',13,'ink',500);txt(X+300,804,'Tương thích / RAM: kiểm tra theo từng model',12,'muted');button(1190,784,222,'Kiểm tra môi trường','secondary','refresh');txt(X,852,'Tự giải phóng model sau xử lý',13,'ink',500);toggle(1376,838,True);save(id);continue
 g.settings_page(name);rect(X,203,WW,691,'bg');rows=extra[name];y=211
 if name=='Hiệu năng':
  for i,(l,v) in enumerate([('RAM ứng dụng','2,1 GB'),('CPU','18%'),('GPU','12%'),('Áp lực bộ nhớ','Bình thường')]):xx=X+i*286;txt(xx,224,l,12,'muted');txt(xx,252,v,21,'ink',600)
  txt(X,277,'Apple M1 · 16 GB · Các chỉ số chỉ minh họa',12,'muted');line(X,292,RGT,292);y=310
 if name=='Lưu trữ':
  for i,(l,v) in enumerate([('Dự án','12 GB'),('Model','164 MiB'),('Cache','2,4 GB'),('Bản xuất','8 GB')]):xx=X+i*286;txt(xx,224,l,12,'muted');txt(xx,252,v,21,'ink',600)
  txt(X,277,'Dung lượng minh họa · Dữ liệu gốc không bị xóa khi dọn cache.',12,'muted');line(X,292,RGT,292);y=310
 for i,(n,v) in enumerate(rows):
  yy=y+i*50;txt(X,yy+20,n,14,'ink',500)
  if v=='Bật':toggle(1376,yy+8)
  elif v in ['Thay đổi','Kiểm tra','Xem chi tiết','Chạy kiểm tra','Mở log','Xuất báo cáo','Kiểm tra cập nhật','Xem phím tắt','Khôi phục']:button(1220,yy+2,192,v,'secondary',h=34)
  elif v in ['Luôn bật','1 · cố định']:txt(RGT,yy+21,v,13,'muted',400,'end')
  else:control(1080,yy+1,332,'',v,'select')
  line(X,yy+45,RGT,yy+45)
 if name=='Lưu trữ':button(X,635,158,'Dọn cache','secondary','trash');txt(X+173,657,'Chỉ xóa dữ liệu có thể tái tạo.',12,'muted')
 if name=='Hiệu năng':notice(X,648,WW,'Bảo vệ tài nguyên luôn hoạt động','Tự giảm tải theo áp lực bộ nhớ và nhiệt độ; không tự giảm chất lượng đầu ra.','info')
 line(X,825,RGT,825);icon(X,844,'check',17,'green');txt(X+26,858,'Thiết lập được lưu tự động',12,'muted');save(id)
# Replace important dialogs with purpose-built content and correct backdrop.
def backdrop(kind='overview'):
 if kind=='processing':overview('temp',g.A,'Beat + Vocal',True);g.manifest.pop();(R/'svg/temp.svg').unlink();g.S.pop()
 elif kind=='multi':overview('temp',g.B,'Đa track');g.manifest.pop();(R/'svg/temp.svg').unlink();g.S.pop()
 elif kind=='result':results('temp');g.manifest.pop();(R/'svg/temp.svg').unlink();g.S.pop()
 elif kind=='models':g.settings_page('Model AI')
 elif kind=='general':g.settings_page('Chung')
 elif kind=='diagnostics':g.settings_page('Chẩn đoán')
 else:g.overview(g.A)
 g.a('<rect width="1440" height="900" fill="#111111" opacity="0.25"/>')
def dialog(title,body,w=760,h=560,kind='overview'):
 backdrop(kind);x=(1440-w)/2;y=(900-h)/2;rect(x,y,w,h,'bg',13,'#D8D8D8');txt(x+24,y+38,title,21,'ink',600);icon(x+w-43,y+20,'close',20);para(x+24,y+65,body,w-48,13);line(x+24,y+h-67,x+w-24,y+h-67);return x+24,y+104,w-48,y+h-51
def actions(x,w,y,items):
 xx=x+w
 for label,style,ww in reversed(items):xx-=ww;button(xx,y,ww,label,style);xx-=10
x,y,w,b=dialog('Nhập âm thanh','Thêm hoặc bỏ file, kiểm tra định dạng và nhận diện vai trò.',820,505)
field(x,y,w,'Dạng đầu vào','Tự nhận diện');
for i,(n,d,st) in enumerate([('Lead Vocal.wav','Mono · 48 kHz','Hợp lệ'),('Instrumental.wav','Stereo · 48 kHz','Hợp lệ'),('Take_04.wav','Không giải mã được','Bỏ qua')]):
 yy=y+69+i*60;line(x,yy,x+w,yy);txt(x+4,yy+22,n,14,'ink',500);txt(x+4,yy+40,d,12,'muted');txt(x+w-50,yy+31,st,12,'green' if i<2 else 'red',400,'end');icon(x+w-25,yy+16,'trash',18)
button(x,y+260,140,'Thêm file','secondary','plus');actions(x,w,b,[('Hủy','secondary',100),('Nhập 2 file hợp lệ','primary',180)]);save('30-import')
x,y,w,b=dialog('Xác nhận vai trò track','Chỉ cần xác nhận những track có kết quả phân loại chưa chắc chắn.',820,450,'multi')
for i,(n,v) in enumerate([('Take_03.wav','Giọng bè'),('Take_04.wav','Nhạc cụ khác'),('Room.wav','Ambience')]):control(x,y+i*65,w,n,v)
actions(x,w,b,[('Dùng trung tính','secondary',148),('Xác nhận','primary',125)]);save('31-track-classify')
x,y,w,b=dialog('Cài đặt xử lý nâng cao','Mỗi nhóm xử lý có chính sách riêng. Thông số khóa luôn được bảo toàn.',900,720)
for i,n in enumerate(['Phục hồi','Tách stem','EQ','Dynamics','Spectral Masking','Automation','Stereo','Pitch correction','Timing nghệ thuật','Reference Mastering','Saturation']):
 xx=x+(i%2)*(w/2+10);yy=y+(i//2)*64;control(xx,yy,w/2-10,n,'Tắt' if n in ('Pitch correction','Timing nghệ thuật','Reference Mastering','Saturation') else 'Tự động')
control(x,y+385,w,'Cường độ xử lý','50%','slider');check(x,y+440,'Giữ thông số thủ công đã khóa');actions(x,w,b,[('Đóng','secondary',105),('Lưu thiết lập','primary',146)]);save('33-advanced-processing')
x,y,w,b=dialog('Nhạc tham chiếu','So sánh ở cùng loudness; không sao chép giai điệu hay thay đổi cấu trúc.',800,550,'result');button(x,y,w,'Chọn file tham chiếu','secondary','folder');txt(x,y+63,'Reference.wav · 03:45',13,'ink',500);wave(x,y+77,w,80,9);button(x,y+169,115,'Nghe thử','secondary','play');control(x,y+221,w,'Cường độ matching','50%','slider');check(x,y+280,'Giữ độ động và đặc trưng nguồn');actions(x,w,b,[('Hủy','secondary',105),('Dùng tham chiếu','primary',165)]);save('34-reference')
for id in ['35-export','73-export-stems']:
 x,y,w,b=dialog('Xuất bài nhạc' if id=='35-export' else 'Xuất stem và bản trung gian','Chỉ chọn nội dung có dữ liệu thực tế. File nguồn luôn được giữ nguyên.',820,680,'result');field(x,y,w,'Tên file','Summer Night - Final Master',False);control(x,y+68,w,'Định dạng','WAV · 24-bit');control(x,y+112,w,'Sample rate','Theo dự án');control(x,y+156,w,'Kênh','Stereo');
 for i,n in enumerate(['Bản master','Pre-master','Stem đã xử lý','Instrumental','Vocal riêng','Bản phục hồi']):check(x+(i%2)*375,y+221+i//2*38,n,i==0 or (id=='73-export-stems' and i in (1,2)),i>=3)
 txt(x,y+357,'Thư mục: ~/Music/Audio Studio/Exports',13,'muted');button(x+w-125,y+335,125,'Thay đổi','secondary','folder');check(x,y+393,'Ghi nhớ thiết lập xuất nhanh');actions(x,w,b,[('Hủy','secondary',105),('Xuất đã chọn','primary',160)]);save(id)
x,y,w,b=dialog('File đã tồn tại','Chọn tên mới hoặc thay thế bản xuất cũ. File âm thanh nguồn không bị ghi đè.',800,400,'result');field(x,y,w,'Tên file mới','Summer Night - Final Master 02.wav',False);txt(x,y+84,'File hiện có: Summer Night - Final Master.wav',13,'muted');actions(x,w,b,[('Hủy','secondary',95),('Thay thế bản xuất','danger',180),('Lưu tên mới','primary',150)]);save('36-export-conflict')
x,y,w,b=dialog('Đang tải model','Không nạp model vào RAM trong quá trình tải. Có thể tạm dừng hoặc hủy.',760,400,'models');section(x,y+16,'BS-RoFormer-SW');txt(x,y+43,'427 / 667 MiB · 64% · 8 MiB/s (minh họa)',13,'muted');rect(x,y+61,w,9,'line',4);rect(x,y+61,w*.64,9,'ink',4);txt(x,y+99,'Tiếp theo: xác minh checksum → cài → kiểm thử inference',13,'muted');actions(x,w,b,[('Hủy tải','secondary',110),('Tạm dừng','primary',130)]);save('40-model-progress')
for id,title,body,kind,items in [ ('46-cancel-job','Dừng xử lý bài nhạc?','Lưu checkpoint hợp lệ; không thay thế kết quả trước đó.','processing',[('Dự án','Summer Night'),('Giai đoạn','Adaptive Mixing · 62%')]),('68-remove-track','Xóa track khỏi dự án?','File âm thanh gốc không bị xóa. Routing liên quan sẽ được cập nhật.','multi',[('Track','Backing Vocal'),('File nguồn','Giữ nguyên')])]:
 x,y,w,b=dialog(title,body,720,360,kind)
 for i,(n,v) in enumerate(items):txt(x,y+i*42,n,12,'muted');txt(x+170,y+i*42,v,13,'ink',500)
 actions(x,w,b,[('Tiếp tục' if kind=='processing' else 'Hủy','secondary',115),('Dừng xử lý' if kind=='processing' else 'Xóa track','danger',145)]);save(id)
x,y,w,b=dialog('Nghe thử stem','Ví dụ model 2 stem. Danh sách lấy từ nhãn thực tế của model đã chạy.',820,560,'result');pilltabs(x,y,['Vocal','Instrumental','Stereo gốc'],'Vocal');wave(x,y+58,w,115,6);button(x,y+188,120,'Phát / dừng','secondary','play');txt(x+142,y+210,'01:24 / 04:12',13,'muted');check(x,y+243,'Cân bằng loudness');para(x,y+290,'Chỉ số rò rỉ và sai lệch tái tổ hợp cần nghe xác nhận. Không tự động thay thế bản stereo nếu chất lượng chưa rõ.',w);actions(x,w,b,[('Giữ stereo gốc','secondary',145),('Thử model khác','secondary',155),('Chấp nhận stem','primary',155)]);save('71-stem-preview')
# Independent processing tasks, preset management, preview, lifecycle and model states.
def tablepage(id,title,subtitle,rows,primary,tab='Tổng quan',group='Trạng thái'):
 shell(tab);section(X,160,title);para(X,184,subtitle,WW);y=226
 for i,(label,detail,action) in enumerate(rows):
  yy=y+i*72;line(X,yy,RGT,yy);txt(X+8,yy+25,label,14,'ink',500);para(X+8,yy+47,detail,800,12);button(1240,yy+17,172,action,'secondary',h=34)
 line(X,y+len(rows)*72,RGT,y+len(rows)*72);footer(primary);save(id,title,group,subtitle)
tablepage('92-processing-modes','Chọn công việc','Một workspace, nhiều công việc độc lập; không chạy thêm hiệu ứng ngoài phạm vi đã chọn.',[('Mix & Master','Hòa trộn track rồi hoàn thiện master.','Chọn'),('Chỉ Mixing','Tạo pre-master, không giới hạn loudness cuối.','Chọn'),('Chỉ Mastering','Hoàn thiện bản stereo đã có.','Chọn'),('Chỉ phục hồi','Khử lỗi có thể xử lý, giữ nguyên bản chất nguồn.','Chọn'),('Chỉ tách nhạc','Xuất stem riêng, không tự remix hoặc mastering.','Chọn')],'Áp dụng công việc')
tablepage('93-presets','Cấu hình xử lý cá nhân','Lưu mục tiêu và chính sách xử lý, không dùng thông số tuyệt đối của bài khác làm mặc định.',[('Thông minh · mặc định','Tự phân tích, bảo toàn đặc trưng nguồn.','Dùng'),('Vocal tự nhiên','Ưu tiên rõ giọng, hạn chế saturation.','Dùng'),('Master nhẹ','Giữ độ động và stereo.','Dùng'),('Cấu hình hiện tại','Lưu chính sách và các thông số được phép tái sử dụng.','Lưu cấu hình')],'Xử lý tự động')
# Inline status examples rather than modal spam.
STATE_PAGES=[
('95-analyzing','Đang phân tích','Đọc phổ tần, loudness, vai trò track và tương tác.','Hủy phân tích','progress','Tổng quan'),
('96-analysis-failed','Không thể hoàn tất phân tích','Dữ liệu nguồn còn nguyên. Kiểm tra file hoặc tạo lại cache.','Phân tích lại','error','Tổng quan'),
('97-analysis-stale','Cần phân tích lại','Nguồn đã thay đổi; thông số và kết quả cũ không còn đại diện.','Phân tích lại','warn','Tổng quan'),
('98-preview-running','Đang tạo bản nghe thử','Chỉ render vùng chọn; không ghi đè bản master.','Hủy nghe thử','progress','Mixer'),
('99-preview-cancelled','Đã hủy bản nghe thử','Thông số được lưu, bản kết quả cũ không thay đổi.','Nghe thử lại','info','Mixer'),
('100-processing-partial','Hoàn thành một phần','Model tách nhạc không khả dụng; chỉ hoàn thành mastering stereo.','Nghe bản stereo','warn','Kết quả'),
('101-project-readonly','Dự án chỉ đọc','Chưa có quyền ghi vào thư mục. Có thể nghe và lưu bản sao.','Lưu bản sao','warn','Tổng quan'),
('102-save-failed','Chưa lưu được dự án','Thay đổi hiện tại chưa được ghi vào ổ đĩa.','Thử lưu lại','error','Tổng quan'),
('103-no-result','Chưa có kết quả','Chạy công việc đã chọn để tạo bản kết quả đầu tiên.','Xử lý tự động','info','Kết quả'),
('104-export-rendering','Đang xuất file','Render → mã hóa → kiểm tra file đã xuất.','Hủy xuất','progress','Kết quả'),
('105-export-cancelled','Đã hủy xuất file','Bản master đã lưu không thay đổi; file tạm được dọn.','Xuất lại','info','Kết quả'),
('106-import-partial','Đã nhập một phần','2 file hợp lệ đã nhập, 1 file không thể đọc.','Xem file lỗi','warn','Tổng quan'),
('107-job-paused','Đã tạm dừng xử lý','Checkpoint hợp lệ được lưu, có thể tiếp tục.','Tiếp tục','warn','Tổng quan'),
('108-model-fallback','Đang dùng phương án nhẹ','Model không khả dụng. Phạm vi xử lý được giảm; không giả báo thành công.','Xem phương án','warn','Tổng quan'),
('109-duplicate-source','File nguồn đã có trong dự án','Không tự thêm trùng track. Có thể thêm bản sao nếu cần.','Thêm bản sao','warn','Tổng quan')]
for id,title,body,action,kind,tab in STATE_PAGES:
 shell(tab);section(X,160,title);desc(X,185,'Trạng thái dự án · dữ liệu minh họa');notice(X,208,WW,title,body,'info' if kind=='progress' else kind)
 if tab=='Kết quả' and id=='103-no-result':
  icon(810,370,'audio',42);txt(840,445,'Chưa có bản render',19,'ink',600,'middle');txt(840,472,'Bản âm thanh nguồn vẫn có thể nghe trong Tổng quan.',13,'muted',400,'middle')
 else:
  g.tracks(X,327,WW,g.A,80);section(X,530,'Tiến trình và dữ liệu đã lưu');para(X,556,body,950);button(X,600,164,'Xem chi tiết');
  if kind=='progress':rect(X,652,WW,8,'line',4);rect(X,652,WW*.46,8,'ink',4);txt(X,685,'46% · minh họa',13,'muted')
 footer(action,progress='Đang xử lý · 46%' if kind=='progress' else None);save(id,title,'Trạng thái',body)
# Lifecycle table and queue with management affordances.
g.settings_page('Model AI');rect(X,202,WW,690,'bg');section(X,222,'Trạng thái vòng đời model');desc(X,245,'Mọi trạng thái dùng cùng Model Registry; nút hành động thay đổi theo trạng thái.');
for i,(n,st,act) in enumerate([('HTDemucs MLX','Sẵn sàng','Chi tiết'),('Mel-Band RoFormer','Đang tải · 64%','Tạm dừng'),('BS-RoFormer-SW','Tạm dừng','Tiếp tục'),('YAMNet Lite','Đang xác minh','Hủy'),('Basic Pitch','Đang giải nén','Hủy'),('CREPE Tiny','Có bản cập nhật','Cập nhật'),('DeepFilterNet','Lỗi tải','Thử lại'),('FxNorm-Automix','Không tương thích','Xem nguyên nhân'),('Runtime phụ thuộc','Thiếu dependency','Khắc phục'),('Checkpoint cũ','Đang gỡ','Đang gỡ…')]):
 yy=270+i*52;line(X,yy,RGT,yy);txt(X+9,yy+30,n,14,'ink',500);txt(840,yy+30,st,13,'amber' if i>4 else 'muted');button(1232,yy+9,180,act,'quiet' if i==9 else 'secondary',h=32)
line(X,790,RGT,790);txt(X,827,'Tải xuống chỉ sử dụng SSD; inference chỉ bắt đầu sau khi kiểm tra thành công.',12,'muted');save('110-model-lifecycle','Vòng đời model · mọi trạng thái','Cài đặt')
g.settings_page('Chẩn đoán');rect(X,202,WW,690,'bg');section(X,228,'Kiểm tra & thiết lập môi trường');desc(X,254,'Cài đặt tự động, không cần Terminal. Kiểm tra phiên bản trước khi tải.');
for i,(n,st,act) in enumerate([('macOS / ARM64','Đang kiểm tra phiên bản','Kiểm tra lại'),('Python runtime','Thiếu thành phần','Cài đặt'),('FFmpeg','Sẵn sàng','Chi tiết'),('DSP libraries','Cần xác minh','Kiểm tra'),('MLX / Core ML','Chưa xác minh tương thích','Kiểm tra'),('Model smoke test','Chưa chạy','Chạy kiểm tra')]):
 yy=288+i*67;line(X,yy,RGT,yy);txt(X+8,yy+27,n,14,'ink',500);txt(800,yy+27,st,13,'muted');button(1232,yy+14,180,act,h=34)
button(X,720,212,'Cài thành phần tương thích','primary','download');txt(X,782,'Không kích hoạt AI chưa qua kiểm thử; DSP vẫn có thể hoạt động nếu môi trường cơ bản hợp lệ.',12,'muted');save('111-runtime-setup','Thiết lập môi trường & dependency','Cài đặt')
x=g.shell('Hàng đợi xử lý','Một tác vụ nặng tại một thời điểm',project=False);section(X,120,'Hàng đợi');button(1020,97,178,'Tạm dừng tất cả');button(1210,97,202,'Thêm dự án','primary','plus');
for i,(n,st,act) in enumerate([('Summer Night','Đang xử lý · 62%','Hủy'),('Acoustic Session','Đang chờ · 12 track','Xóa tác vụ'),('New Song','Đang chờ · stereo','Xóa tác vụ'),('Vocal Demo','Hoàn tất','Mở kết quả'),('Live Take','Lỗi nguồn','Thử lại')]):
 yy=153+i*105;line(X,yy,RGT,yy);txt(X+12,yy+30,n,15,'ink',600);txt(X+12,yy+52,st,12,'muted');button(1100,yy+17,140,'↑  ↓  Đổi thứ tự','quiet' if i in (0,3,4) else 'secondary',h=32);button(1252,yy+17,160,act,h=32)
 if i==0:rect(X+12,yy+75,WW-24,6,'line',3);rect(X+12,yy+75,(WW-24)*.62,6,'ink',3)
notice(X,710,WW,'Bảo vệ tài nguyên','Tác vụ nặng chạy tuần tự; tự giảm tải theo bộ nhớ và nhiệt độ.','info');save('19-queue')
# Additional true dialogs, including settings reset and keyboard shortcuts.
for id,title,body,kind,fields,acts in [
 ('112-reset-settings','Khôi phục cài đặt?','Chỉ đặt lại cấu hình ứng dụng; không xóa dự án, model hoặc kết quả.','general',[('Phạm vi','Cài đặt ứng dụng'),('Dữ liệu âm thanh','Giữ nguyên')],[('Hủy','secondary',100),('Khôi phục','danger',140)]),
 ('113-app-update','Cập nhật ứng dụng','Kiểm tra tương thích và chữ ký trước khi cài đặt.','diagnostics',[('Phiên bản','Theo bản phát hành đã xác minh'),('Dự án','Lưu trước khi cập nhật')],[('Để sau','secondary',100),('Kiểm tra cập nhật','primary',175)]),
 ('114-permission','Cần quyền truy cập thư mục','Chọn lại thư mục bằng hộp thoại macOS để cấp quyền.','overview',[('Thư mục','~/Music/Audio Studio'),('Trạng thái','Chưa có quyền ghi')],[('Chỉ xem','secondary',100),('Chọn thư mục','primary',160)]),
 ('115-save-preset','Lưu cấu hình xử lý','Cấu hình lưu mục tiêu và chính sách, không ghi đè bản nhạc.','overview',[('Tên cấu hình','Vocal tự nhiên'),('Phạm vi','Mục tiêu và chính sách xử lý')],[('Hủy','secondary',100),('Lưu cấu hình','primary',155)])]:
 x,y,w,b=dialog(title,body,760,390,kind)
 for i,(n,v) in enumerate(fields):field(x,y+i*70,w,n,v,False)
 actions(x,w,b,acts);save(id,title,'Hộp thoại',body)
x,y,w,b=dialog('Phím tắt','Các phím tắt theo macOS; Space không chặn nhập văn bản.',760,550,'general')
for i,(n,v) in enumerate([('Dự án mới','⌘ N'),('Nhập âm thanh','⌘ O'),('Lưu','⌘ S'),('Hoàn tác / Làm lại','⌘ Z / ⇧ ⌘ Z'),('Phát / dừng','Space'),('Cài đặt','⌘ ,'),('Đóng hộp thoại','Esc')]):txt(x,y+i*47,n,14);txt(x+w,y+i*47,v,14,'muted',500,'end');line(x,y+i*47+13,x+w,y+i*47+13)
actions(x,w,b,[('Đóng','primary',100)]);save('116-shortcuts','Phím tắt','Hộp thoại')
# Component states with actual affordances (not an app simulation).
g.start();txt(48,55,'Trạng thái điều khiển & thông báo',26,'ink',600);desc(48,82,'Trạng thái có nhãn, focus rõ, màu không là tín hiệu duy nhất.');
for i,(n,k) in enumerate([('Mặc định','secondary'),('Hover','quiet'),('Đang chọn','primary'),('Vô hiệu hóa','quiet'),('Đang tải','quiet'),('Lỗi nhập','secondary')]):
 xx=48+i*225;txt(xx,127,n,13,'muted');button(xx,143,194,'Không khả dụng' if i==3 else 'Đang tải…' if i==4 else 'Thao tác',k); 
 if i==3:rect(xx,143,194,36,'#FFFFFF66',8)
 if i==5:rect(xx,143,194,36,'#FFFFFF00',8,'red')
section(48,230,'Focus, lựa chọn, khóa và lỗi');rect(48,255,300,42,'bg',7,'blue',2);txt(62,281,'Đang focus bằng bàn phím',13);rect(380,255,300,42,'bg',7,'red');txt(394,281,'Giá trị ngoài phạm vi',13,'red');txt(380,319,'Nhập giá trị từ −24 đến +24 dB.',12,'red');control(720,255,300,'Gain','−2 dB','slider');icon(1060,264,'lock',22);txt(1091,281,'Đã khóa thủ công',13);check(48,359,'Đã chọn',True);check(220,359,'Chưa chọn',False);check(400,359,'Không khả dụng',False,True);toggle(720,356,True);toggle(780,356,False)
section(48,430,'Tooltip, banner và toast');rect(48,458,430,75,'ink',8);txt(64,482,'True Peak',14,'bg',600);txt(64,507,'Đỉnh liên mẫu, khác với sample peak.',12,'bg');notice(520,458,870,'Kết quả đã lỗi thời','Thay đổi thông số cần render lại.','warn','Xử lý lại');notice(48,568,660,'Đã xuất bài nhạc','File được kiểm tra sau mã hóa.','ok','Mở thư mục');notice(732,568,660,'Thiếu quyền ghi','Chọn lại thư mục đích.','error','Khắc phục');notice(48,670,660,'Đang giảm tải','Ứng dụng tự giải phóng cache.','info');notice(732,670,660,'Tải model bị gián đoạn','Có thể tiếp tục khi mạng ổn định.','warn','Thử lại');save('117-control-states','Control states · Focus / Disabled / Invalid','Thành phần')
# Responsive artboards use real independent canvas dimensions (not SVG scaling).
def responsive(id,W,H,settings=False):
 g.start();g.S[0]=f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="Inter, Arial, sans-serif">';g.S[1]=f'<rect x="0" y="0" width="{W}" height="{H}" fill="#FFFFFF"/>';side=64 if W<=1100 else 220;xx=side+20;right=W-20;ww=right-xx
 rect(0,0,side,H,'side');line(side,0,side,H)
 for i,c in enumerate(['#FF6058','#FFBD2E','#28C840']):circle(13+i*15,19,4.5,c)
 for i,(ic,n) in enumerate([('panel','Audio Studio'),('plus','Dự án mới'),('search','Tìm kiếm'),('queue','Hàng đợi'),('folder','Summer Night')]):
  yy=55+i*43;icon(20,yy,21 if False else ic,21,'ink');
  if side>64:txt(52,yy+16,n,13,'ink',500)
 icon(20,H-42,'settings',21,'ink');
 if side>64:txt(52,H-25,'Cài đặt',13)
 txt(xx,32,'Cài đặt' if settings else 'Summer Night',17,'ink',600);txt(xx,53,'Lưu tự động' if settings else 'Đa track · 7 track · 48 kHz',12,'muted');line(side,65,W,65)
 tabs=['Chung','Model AI','Hiệu năng','Âm thanh','Lưu trữ','Chẩn đoán'] if settings else ['Tổng quan','Mixer','Mastering','Kết quả'];pos=xx
 for i,t in enumerate(tabs):txt(pos,91,t,13,'ink' if i==(1 if settings else 0) else 'muted',600 if i==(1 if settings else 0) else 400);pos+=width(t,13)+24
 line(side,106,W,106)
 if settings:
  txt(xx,139,'Thư viện model AI',18,'ink',600);button(right-190,120,190,'Tải bộ khuyến nghị','primary',h=34)
  for i,(n,d,st) in enumerate([('HTDemucs MLX','Tách 4 stem · 160 MiB · MLX','Chi tiết'),('Mel-Band RoFormer','Tách giọng hát · 64 MiB · MLX','Tải xuống'),('BS-RoFormer-SW','Tách nâng cao · 667 MiB · MLX','Tải xuống'),('YAMNet Lite','Phân loại · 4 MB · LiteRT','Chi tiết'),('Basic Pitch','Nhận diện nốt · Core ML','Tải xuống')]):
   yy=166+i*69;line(xx,yy,right,yy);txt(xx,yy+23,n,14,'ink',500);txt(xx,yy+43,d,12,'muted');button(right-125,yy+15,125,st,h=32)
  txt(xx,H-32,'Cuộn để xem các model còn lại · thông số minh họa',12,'muted')
 else:
  rect(xx,121,ww,48,'soft',7);txt(xx+12,151,'Mix & Master   ▾     Thông minh   ▾     Tự động   ▾',13,'ink');button(right-110,128,98,'Tùy chỉnh','secondary',h=32);txt(xx,196,'Nguồn âm thanh',15,'ink',600);rh=49
  for i,(n,d) in enumerate(g.B):
   yy=210+i*rh;line(xx,yy,right,yy);txt(xx+4,yy+20,n,13,'ink',500);txt(xx+4,yy+36,d,10,'muted');wave(xx+165,yy+6,ww-250,36,i+1);txt(right-44,yy+27,'M  S',11,'muted')
  if H>760:notice(xx,590,ww,'Phân tích thông minh','Giảm masking và cân bằng dynamics khi cần.','info')
  line(side,H-63,W,H-63);icon(xx,H-44,'play',20,'ink');txt(xx+31,H-28,'01:24 / 04:12',12,'muted');button(right-205,H-48,205,'Tự động Mix & Master','primary',h=36)
 save(id,f'{"Cài đặt" if settings else "Workspace"} · {W} × {H}','Responsive','Canvas thực, cột phụ thu gọn, chữ giữ kích thước.')
for i,(w,h,s) in enumerate([(1024,700,False),(1024,700,True),(1280,800,False),(1280,800,True),(1920,1080,False)]):responsive(f'{118+i}-responsive-{w}'+('-settings' if s else ''),w,h,s)
# Non-blocking notices for recoverable resource conditions and completion.
for id,title,body,action,kind in [
 ('47-memory-pressure','Bộ nhớ đang chịu áp lực','Đã giảm cache, tạm dừng AI nặng. Có thể tiếp tục DSP nếu phù hợp.','Dùng DSP','warn'),
 ('48-thermal','Đang bảo vệ nhiệt độ','Tác vụ nặng tạm dừng, tự tiếp tục khi điều kiện an toàn.','Dừng tác vụ','warn'),
 ('37-export-success','Đã xuất bài nhạc','WAV 24-bit · file đã qua kiểm tra mã hóa (minh họa).','Mở thư mục','ok'),
 ('72-job-done','Đã hoàn tất hàng đợi','3 / 3 tác vụ hoàn thành (minh họa). Kết quả lưu trong từng dự án.','Mở kết quả','ok')]:
 if id in ('47-memory-pressure','48-thermal'):
  shell();g.tracks(X,242,WW,g.A,78);section(X,204,'Tác vụ đang tạm dừng');notice(X,140,WW,title,body,kind);button(1240,155,158,action);section(X,470,'Tiến trình đã lưu');para(X,500,'Có thể tiếp tục từ checkpoint hợp lệ. Không thay đổi bit depth hoặc chất lượng file để tiết kiệm tài nguyên.',950);footer('Tiếp tục khi an toàn' if id=='48-thermal' else 'Tiếp tục', 'Hủy xử lý')
 else:
  results('temp');g.manifest.pop();(R/'svg/temp.svg').unlink();g.S.pop();notice(752,680,650,title,body,kind,action)
 save(id,title,'Thông báo',body)

# V4: explicit consent, task-aware export, and purpose-built supplemental views.
x,y,w,b=dialog('Cho phép chỉnh cao độ?','Chỉ cấp quyền chỉnh cao độ cho track và vùng được chọn. Timing nghệ thuật không được cấp quyền.',800,420)
control(x,y,w,'Track','Lead Vocal');control(x,y+55,w,'Vùng','Toàn track');check(x,y+122,'Giữ formant và vibrato');actions(x,w,b,[('Giữ nguyên','secondary',120),('Cho phép chỉnh cao độ','primary',210)]);save('60-pitch-permission')
x,y,w,b=dialog('Cho phép chỉnh nhịp biểu diễn?','Chỉ áp dụng cho vùng đã chọn; không cấp quyền chỉnh pitch.',800,420)
control(x,y,w,'Track','Lead Vocal');control(x,y+55,w,'Vùng','01:12–01:18');check(x,y+122,'Giữ đặc trưng giọng');actions(x,w,b,[('Giữ nguyên','secondary',120),('Cho phép chỉnh timing','primary',210)]);save('123-timing-permission','Quyền chỉnh timing','Hộp thoại')

def detailpage(id,title,subtitle,rows,primary,tab='Tổng quan',group='Chuyên sâu',secondary=None):
 if group=='Cài đặt':
  g.settings_page('Lưu trữ' if id=='132-backup-restore' else 'Model AI');rect(X,203,WW,691,'bg'); top=225
 elif id=='124-notification-center':
  g.shell(title='Thông báo',sub='Thông báo hệ thống và dự án',project=False);top=155
 else:
  shell(tab);top=155
 section(X,top,title);desc(X,top+26,subtitle);line(X,top+45,RGT,top+45)
 for i,(label,info,act) in enumerate(rows):
  yy=top+63+i*68;txt(X+8,yy+19,label,14,'ink',500);para(X+8,yy+40,info,840,12);line(X,yy+62,RGT,yy+62)
  if act:button(1190,yy+5,222,act,'secondary',h=35)
 if group=='Cài đặt' or id=='124-notification-center':
  line(X,825,RGT,825);button(1172,844,240,primary,'primary',h=38)
  if secondary:button(985,844,174,secondary,h=38)
 else:footer(primary,secondary)
 save(id,title,group,subtitle)

detailpage('124-notification-center','Thông báo','Tất cả · Chưa đọc · Lỗi / Cảnh báo · Dự án hiện tại',[('Model tải thất bại','Mel-Band RoFormer · Kiểm tra kết nối và checksum.','Thử lại'),('Bộ nhớ đang chịu áp lực','Tác vụ tạm dừng · Không thay đổi chất lượng đầu ra.','Xem tiến trình'),('Đã xuất âm thanh','Summer Night · WAV 24-bit · Đã xác minh.','Mở thư mục'),('Kết quả đã lỗi thời','Thông số thay đổi sau render.','Xử lý lại')],'Đánh dấu đã đọc',group='Trạng thái',secondary='Lọc thông báo')
detailpage('125-model-dependencies','Chi tiết model & dependency','Chỉ cho phép cài khi release đã được xác minh.',[('Checkpoint','Phiên bản và hash lấy từ manifest release.','Xem nguồn'),('Runtime','MLX / Python ARM64 · phiên bản theo model.','Kiểm tra'),('macOS','Điều kiện theo checkpoint, chưa xác minh trên máy này.','Kiểm tra'),('Giấy phép','Code, trọng số và dependency kiểm tra riêng.','Xem giấy phép'),('Kiểm thử','Chưa có số đo · chạy smoke test trên máy.','Chạy kiểm thử')],'Quay lại Model AI',group='Cài đặt')
detailpage('126-download-history','Lịch sử tải model','Theo dõi phiên bản, dung lượng, retry và tình trạng xác minh.',[('Mel-Band RoFormer','Đang tải · 64% (minh họa).','Tạm dừng'),('HTDemucs','Đã xác minh · Sẵn sàng (minh họa).','Chi tiết'),('BS-RoFormer','Lỗi kết nối · File .part có thể tiếp tục nếu hash khớp.','Thử lại')],'Quay lại Model AI',group='Cài đặt')
detailpage('127-effect-locks','Khóa từng thông số','Auto chỉ điều chỉnh các thông số không khóa.',[('compressor.threshold','−18 dBFS · Đã khóa.','Mở khóa'),('compressor.ratio','3:1 · Không khóa.','Khóa'),('compressor.attack','20 ms · Không khóa.','Khóa'),('compressor.dryWet','100% · Không khóa.','Khóa')],'Lưu thông số','Mixer',secondary='Hoàn tác')
x,y,w,b=dialog('Điểm automation','Chỉnh theo frame; kiểm tra bounds và nội suy trước khi lưu.',800,510)
for i,(n,v) in enumerate([('Tham số','Gain vocal'),('Thời điểm','01:12.000'),('Giá trị','+0,8 dB'),('Nội suy','Linear'),('Khóa điểm','Bật')]):control(x,y+i*52,w,n,v,'toggle' if i==4 else 'select' if i in (0,3) else 'input')
actions(x,w,b,[('Hủy','secondary',100),('Lưu điểm','primary',140)]);save('128-automation-point','Chỉnh điểm automation','Hộp thoại')
detailpage('129-routing-editor','Routing · bus / send / detector','Chọn nguồn và đích. Không cho tạo vòng lặp.',[('Lead Vocal → Vocal Bus','Audio · Post fader · 0 dB','Chỉnh kết nối'),('Vocal Bus → FX Bus','Send · Post fader · −18 dB','Chỉnh send'),('Kick → Bass','Detector · 60–150 Hz · Không cộng vào mix','Chỉnh detector'),('FX Bus → Mix Bus','Return · Wet only','Chỉnh return')],'Thêm kết nối','Mixer',secondary='Kiểm tra routing')
x,y,w,b=dialog('Thông số codec','Chỉ hiển thị tùy chọn hợp lệ của encoder đã kiểm tra.',800,460,'result')
for i,(n,v) in enumerate([('Định dạng','MP3'),('Bitrate','320 kbps · CBR'),('Sample rate','48 kHz'),('Kênh','Stereo')]):control(x,y+i*54,w,n,v)
check(x,y+225,'Giải mã và kiểm tra True Peak sau mã hóa');actions(x,w,b,[('Hủy','secondary',100),('Lưu cấu hình','primary',145)]);save('130-export-codec','Thông số codec','Hộp thoại')
x,y,w,b=dialog('Thiết bị phát không khả dụng','Chọn thiết bị khác. Kết quả xử lý không bị thay đổi.',740,365,'result');control(x,y,w,'Thiết bị','Mặc định hệ thống');actions(x,w,b,[('Đóng','secondary',100),('Thử phát lại','primary',150)]);save('131-device-error','Lỗi thiết bị âm thanh','Thông báo')
detailpage('132-backup-restore','Sao lưu & khôi phục dự án','Sao lưu metadata và recipe; không xóa file nguồn hay bản xuất.',[('Tự sao lưu','Hằng ngày khi có thay đổi · giữ 7 bản ngày + 4 bản tuần.','Cấu hình'),('Bản sao hôm nay','Đã kiểm tra hash (minh họa).','Khôi phục bản sao'),('Thư mục lưu','Thư mục local được cấp quyền.','Thay đổi')],'Sao lưu ngay',group='Cài đặt')
detailpage('133-presets','Cấu hình cá nhân','Preset chỉ lưu intent, policy và thông số được phép.',[('Vocal tự nhiên','Thông minh · Pitch và timing tắt.','Áp dụng'),('Pop cân bằng','Mix & Master · Balanced.','Đổi tên / Xóa'),('Master nhẹ','Chỉ Mastering · Natural.','Đổi tên / Xóa')],'Lưu cấu hình mới',secondary='Nhập cấu hình')
detailpage('134-processing-plan','Kế hoạch xử lý','Các action có bằng chứng, giới hạn, dependencies và dự phòng.',[('01 · Phân tích','Vai trò, LUFS, phổ, dynamics, masking.','Xem dữ liệu'),('02 · Gain & EQ','Vocal ưu tiên · gain +1 dB, cut 2 dB (ví dụ).','Xem thông số'),('03 · Masking','Giảm có điều kiện khi vocal hoạt động.','Xem nguyên nhân'),('04 · Mastering & QC','Limiter có giới hạn; A/B cùng loudness.','Xem tiêu chí')],'Xử lý theo kế hoạch',secondary='Nghe thử nhanh')
detailpage('135-qc-metric','Chi tiết chỉ số QC','Số đo minh họa; backend cung cấp giá trị và ngưỡng.',[('True Peak','−1,2 dBTP · Ceiling −1 dBTP · Đo sau resample/encode.','Xem đoạn'),('LUFS tích hợp','−14,0 LUFS · Mục tiêu −14 ±0,5 LU.','Xem phương pháp'),('Mono compatibility','Proxy · Không kết luận chất lượng nghệ thuật.','Nghe mono'),('Clipping mới','0 mẫu vượt ngưỡng · So với nguồn.','Xem bằng chứng')],'Quay lại kết quả','Kết quả')
x,y,w,b=dialog('Chỉnh công việc hàng đợi','Chỉ thay snapshot của tác vụ đang chờ; tác vụ đang chạy không đổi.',800,490)
for i,(n,v) in enumerate([('Dự án','Acoustic Session'),('Công việc','Mix & Master'),('Chế độ','Thông minh'),('Phong cách','Tự động'),('Xuất tự động','Tắt')]):control(x,y+i*52,w,n,v,'toggle' if i==4 else 'select')
actions(x,w,b,[('Hủy','secondary',100),('Lưu tác vụ','primary',140)]);save('136-batch-job','Chỉnh tác vụ hàng đợi','Hộp thoại')
detailpage('137-tooltip-focus','Tooltip & điều hướng bàn phím','Focus rõ · mô tả tiếng Việt · VoiceOver · phím Tab/Shift+Tab.',[('Threshold','Ngưỡng bắt đầu nén. Đơn vị dBFS.','−18 dBFS'),('Ratio','Tỷ lệ giảm độ động trên ngưỡng.','3:1'),('True Peak','Đỉnh liên mẫu ước lượng sau oversampling.','−1 dBTP'),('Khóa thông số','Giữ giá trị khi chạy tự động.','Đã khóa')],'Đóng hướng dẫn',group='Design System')
detailpage('138-localization','Ngôn ngữ & hiển thị','Ví dụ bản song ngữ. Không cắt chữ; cho phép xuống dòng.',[('Tiếng Việt','Tự động Mix & Master · Xem báo cáo chi tiết.','Tiếng Việt'),('English','Auto Mix & Master · View detailed report.','English'),('Định dạng số','−14,0 LUFS (vi) / −14.0 LUFS (en).','Theo ngôn ngữ')],'Áp dụng ngôn ngữ',group='Design System')
x,y,w,b=dialog('Xuất bản phục hồi','Công việc chỉ phục hồi: không tự mixing/mastering; giữ kênh nguồn.',800,460,'result');control(x,y,w,'Đầu ra','Bản phục hồi');control(x,y+54,w,'Định dạng','WAV 24-bit');control(x,y+108,w,'Sample rate','Theo nguồn');control(x,y+162,w,'Kênh','Theo nguồn');actions(x,w,b,[('Hủy','secondary',100),('Xuất bản phục hồi','primary',195)]);save('139-export-restored','Xuất bản phục hồi','Hộp thoại')
# Focused restoration detail panels; shared registry controls are the source of truth.
for id,title,kind,controls in [
 ('140-noise','Giảm nhiễu','restoration',[('Noise profile','Tự động / vùng chọn'),('Reduction','4 dB','slider'),('Smoothing','50%','slider'),('Strength','50%','slider'),('Nghe residual','Tắt','toggle')]),
 ('141-dehum','De-hum','eq',[('Tần số','50 Hz'),('Q','20','slider'),('Harmonics','3'),('Depth','12 dB','slider')]),
 ('142-declick','De-click / De-crackle','restoration',[('Kiểu','De-click'),('Sensitivity','50%','slider'),('Max duration','3 ms','slider'),('Amount','50%','slider')]),
 ('143-declip','De-clip','restoration',[('Detect only','Bật','toggle'),('Threshold','−0,1 dBFS','slider'),('Strength','50%','slider'),('Headroom','3 dB','slider')]),
 ('144-plosive-breath','De-plosive & Breath','restoration',[('Kiểu','De-plosive'),('Sensitivity','50%','slider'),('Range','4 dB','slider'),('Attack','5 ms','slider'),('Release','100 ms','slider'),('Vùng','Vùng đã chọn')]),
 ('145-dereverb','De-reverb / DC offset','restoration',[('Backend','Chưa xác minh'),('Strength','0%','slider'),('Decay','0,5 s','slider'),('DC cutoff','5 Hz','slider')])]:fx(id,title,kind,controls,'Phục hồi')

# Finalize manifest: retain unchanged designs and replace modified ones by ID.
new={m['id']:m for m in g.manifest}; final=sorted({**old,**new}.values(),key=lambda m:int(m['id'].split('-')[0]));(R/'manifest.json').write_text(json.dumps(final,ensure_ascii=False,indent=2));print('V3 artboards:',len(final),'modified/new:',len(new))
