from pathlib import Path
from html import escape
import math, json, random
ROOT=Path(__file__).parent
W,H=1440,900
C={'bg':'#FFFFFF','side':'#F6F6F6','soft':'#F7F7F7','hover':'#ECECEC','line':'#E4E4E4','ink':'#171717','muted':'#666666','faint':'#888888','green':'#28764B','greenbg':'#EBF5EE','amber':'#986319','amberbg':'#FFF5E4','red':'#B53838','redbg':'#FFF0F0','blue':'#365E83'}
S=[]; manifest=[]
def e(v): return escape(str(v),quote=True)
def a(s): S.append(s)
def rect(x,y,w,h,fill='bg',r=0,stroke=None,sw=1):
 a(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{C.get(fill,fill)}"'+(f' stroke="{C.get(stroke,stroke)}" stroke-width="{sw}"' if stroke else '')+'/>')
def line(x,y,X,Y,col='line',sw=1,dash=None): a(f'<line x1="{x}" y1="{y}" x2="{X}" y2="{Y}" stroke="{C.get(col,col)}" stroke-width="{sw}" stroke-linecap="round"'+(f' stroke-dasharray="{dash}"' if dash else '')+'/>')
def txt(x,y,s,size=14,col='ink',weight=400,anchor='start'):
 a(f'<text x="{x}" y="{y}" font-size="{size}" font-weight="{weight}" fill="{C.get(col,col)}" text-anchor="{anchor}">{e(s)}</text>')
def circle(x,y,r,fill='ink',stroke=None): a(f'<circle cx="{x}" cy="{y}" r="{r}" fill="{C.get(fill,fill)}"'+(f' stroke="{C.get(stroke,stroke)}"' if stroke else '')+'/>')
IC={'plus':'M12 5v14M5 12h14','search':'M15 15l5 5M17 10a7 7 0 1 1-14 0 7 7 0 0 1 14 0','queue':'M4 6h16M4 12h16M4 18h10','settings':'M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8M12 2v3M12 19v3M2 12h3M19 12h3M5 5l2 2M17 17l2 2M5 19l2-2M17 7l2-2','close':'M6 6l12 12M18 6L6 18','chev':'M9 6l6 6-6 6','down':'M6 9l6 6 6-6','check':'M5 12l4 4L19 6','download':'M12 3v12m-5-5 5 5 5-5M4 16v4h16v-4','upload':'M12 16V4m-5 5 5-5 5 5M4 16v4h16v-4','audio':'M3 10v4M7 6v12M12 3v18M17 7v10M21 10v4','play':'M8 5l12 7-12 7z','pause':'M9 5v14M15 5v14','undo':'M9 5l-5 5 5 5M4 10h10a5 5 0 0 1 0 10','redo':'M15 5l5 5-5 5M20 10H10a5 5 0 0 0 0 10','panel':'M3 4h18v16H3zM9 4v16','sliders':'M4 6h16M4 12h16M4 18h16M8 3v6M15 9v6M10 15v6','folder':'M3 6h7l2 3h9v11H3z','info':'M12 11v7M12 7h.01M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0','warning':'M12 3l10 18H2zM12 9v5M12 17h.01','more':'M5 12h.01M12 12h.01M19 12h.01','mic':'M9 5a3 3 0 0 1 6 0v7a3 3 0 0 1-6 0zM5 11v1a7 7 0 0 0 14 0v-1M12 19v3','lock':'M6 10h12v11H6zM8 10V7a4 4 0 0 1 8 0v3','refresh':'M20 8a8 8 0 1 0 0 8M20 3v5h-5','file':'M5 3h9l5 5v13H5zM14 3v6h5','headphones':'M3 14v-2a9 9 0 0 1 18 0v2M3 13h5v7H3zM16 13h5v7h-5z','trash':'M4 6h16M9 6V3h6v3M6 6l1 15h10l1-15','eye':'M2 12s4-7 10-7 10 7 10 7-4 7-10 7-10-7-10-7zM12 9a3 3 0 1 0 0 6 3 3 0 0 0 0-6','arrow':'M4 12h15m-6-6 6 6-6 6'}
def icon(x,y,name,size=18,col='muted'):
 p=IC.get(name,IC['info']); a(f'<g transform="translate({x} {y}) scale({size/24})" fill="none" stroke="{C.get(col,col)}" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="{p}"/></g>')
def button(x,y,w,label,kind='secondary',ico=None,h=36):
 fill='ink' if kind=='primary' else 'red' if kind=='danger' else 'soft' if kind=='quiet' else 'bg'; color='bg' if kind in ('primary','danger') else 'ink'; rect(x,y,w,h,fill,8,None if kind in ('primary','danger','quiet') else 'line');
 if ico: icon(x+12,y+(h-17)/2,ico,17,color); txt(x+36,y+h/2+5,label,13,color,500)
 else: txt(x+w/2,y+h/2+5,label,13,color,500,'middle')
def toggle(x,y,on=True): rect(x,y,36,20,'ink' if on else '#D6D6D6',10); circle(x+(26 if on else 10),y+10,7,'bg')
def field(x,y,w,label,value,dropdown=True):
 txt(x,y,label,12,'muted',500); rect(x,y+9,w,38,'bg',7,'line'); txt(x+12,y+33,value,13); 
 if dropdown: icon(x+w-25,y+19,'down',16)
def chip(x,y,s,kind='soft'):
 w=max(62,len(s)*7.1+22); rect(x,y,w,25,kind,6); txt(x+w/2,y+17,s,11,'green' if kind=='greenbg' else 'amber' if kind=='amberbg' else 'muted',500,'middle'); return w
def section(x,y,title,sub=None): txt(x,y,title,17,'ink',600); 
def desc(x,y,s): txt(x,y,s,13,'muted')
def wave(x,y,w,h,seed=0,col='#858585',sparse=False):
 rng=random.Random(seed); n=max(16,int(w/3)); mid=y+h/2
 for i in range(n):
  env=.25+.75*abs(math.sin(i*.047+seed)*math.cos(i*.019+seed)); env*=.22 if sparse and math.sin(i*.072+seed)<-.35 else 1
  v=max(2,h*(.12+.88*rng.random())*env); line(x+i*w/n,mid-v/2,x+i*w/n,mid+v/2,col,1.55)
def start():
 global S; S=['<svg xmlns="http://www.w3.org/2000/svg" width="1440" height="900" viewBox="0 0 1440 900" font-family="Inter, Arial, sans-serif">']; rect(0,0,W,H)
def save(id,title,group,description=''):
 S.append('</svg>'); p=ROOT/'svg'/f'{id}.svg'; p.write_text('\n'.join(S),encoding='utf-8'); manifest.append(dict(id=id,title=title,group=group,description=description,file=f'svg/{id}.svg'))
def shell(title='Summer Night',sub='Beat + Vocal · 2 track · 48 kHz',tab='Tổng quan',project=True,sidebar=True):
 start(); left=240 if sidebar else 0
 if sidebar:
  rect(0,0,240,H,'side'); line(240,0,240,H)
  for i,c in enumerate(['#FF6058','#FFBD2E','#28C840']): circle(20+i*18,23,6,c)
  icon(204,14,'panel',19); icon(18,61,'audio',25,'ink'); txt(53,80,'Audio Studio',18,'ink',600)
  for y,ic,l in [(120,'plus','Dự án mới'),(161,'search','Tìm kiếm dự án'),(202,'queue','Hàng đợi xử lý')]:
   if not project and title==l: rect(10,y-25,220,34,'hover',7)
   icon(21,y-16,ic,19); txt(51,y,l,14,'ink',600 if not project and title==l else 500)
  txt(20,260,'Hôm nay',12,'muted',500)
  for i,(name,status) in enumerate([('Summer Night',''),('Acoustic Session',''),('Bản master 03','')]):
   if i==0 and project: rect(10,273+i*37,220,34,'hover',7)
   txt(20,295+i*37,name,13,'ink');
   if i==0 and project: icon(201,283+i*37,'more',16)
  txt(20,419,'7 ngày trước',12,'muted',500); txt(20,454,'Vocal Demo 02',13); txt(20,491,'Instrumental Master',13)
  line(16,788,224,788); circle(24,814,4,'green'); txt(37,819,'Xử lý trên thiết bị',12,'muted');
  if title=='Cài đặt' and not project: rect(10,836,220,39,'hover',7)
  icon(20,846,'settings',20); txt(51,862,'Cài đặt',14,'ink',600 if title=='Cài đặt' and not project else 500); icon(205,847,'chev',16)
 txt(left+28,35,title,17,'ink',600); txt(left+28,56,sub,12,'muted');
 if project: icon(1390,22,'more',22)
 line(left,72,W,72)
 if project:
  x=left+28
  for t in ['Tổng quan','Mixer','Mastering','Kết quả']:
   tw={'Tổng quan':100,'Mixer':78,'Mastering':104,'Kết quả':89}[t]; txt(x,105,t,14,'ink' if tab==t else 'muted',600 if tab==t else 400)
   if tab==t: line(x,119,x+tw-20,119,'ink',2)
   x+=tw
  button(1266,82,146,'Thêm file','secondary','plus',30); line(left,121,W,121)
 return left+28

def transport(action='Tự động Mix & Master',secondary=None,progress=None):
 line(240,826,W,826); rect(241,827,1199,73,'bg'); circle(286,863,21,'soft'); icon(276,853,'play',20,'ink'); txt(319,867,'01:24 / 04:12',13,'muted'); line(440,862,850,862,'line',4); line(440,862,575,862,'ink',4); circle(575,862,5,'ink');
 if secondary: button(1002,844,157,secondary,'secondary')
 button(1172,844,240,action,'primary',None,38)
 if progress: rect(440,847,410,30,'bg'); txt(440,857,progress,12,'muted'); rect(440,866,410,4,'line',2); rect(440,866,240,4,'ink',2)
def tracks(x,y,w,items,rowh=57):
 txt(x,y-13,'Track / vai trò',12,'muted'); txt(x+w-108,y-13,'Gain · Pan',12,'muted')
 for i,(name,role) in enumerate(items):
  yy=y+i*rowh; line(x,yy,w+x,yy); icon(x+7,yy+17,'mic' if 'Vocal' in name or 'Giọng' in name else 'audio',19,'muted'); txt(x+36,yy+23,name,14,'ink',500); txt(x+36,yy+41,role,11,'muted'); wave(x+265,yy+9,w-463,rowh-18,i+1,sparse=i==0); txt(x+w-155,yy+24,'M   S',12,'muted'); txt(x+w-94,yy+24,'0.0 dB',12); txt(x+w-94,yy+40,'C',10,'muted'); icon(x+w-22,yy+16,'more',17)
 line(x,y+len(items)*rowh,w+x,y+len(items)*rowh)
def config(x,y,w):
 rect(x,y,w,68,'soft',9); 
 for i,(l,v) in enumerate([('Chế độ','Thông minh'),('Phong cách','Tự động'),('Âm lượng','Tự động')]):
  xx=x+16+i*240; txt(xx,y+21,l,12,'muted'); txt(xx,y+45,v,14,'ink',500); icon(xx+178,y+30,'down',16); line(xx+218,y+12,xx+218,y+56)
 button(x+w-154,y+16,138,'Tùy chỉnh','secondary','sliders')
def notice(x,y,w,title,body,kind='info',action=None):
 color={'info':'muted','warn':'amber','ok':'green','error':'red'}[kind]; bg={'info':'soft','warn':'amberbg','ok':'greenbg','error':'redbg'}[kind]; rect(x,y,w,67,bg,8); icon(x+14,y+14,'warning' if kind in ('warn','error') else 'check' if kind=='ok' else 'info',19,color); txt(x+43,y+25,title,13,'ink',600); txt(x+43,y+45,body,12,'muted');
 if action: button(x+w-138,y+16,122,action,'secondary',h=32)
def overview(items,kind='Beat + Vocal',processing=False,missing=False):
 x=shell(sub=f'{kind} · {len(items)} track · 48 kHz · Đã lưu'); w=1144; config(x,140,w); section(x,242,'Nguồn âm thanh'); button(x+w-142,218,142,'Mở timeline','secondary',h=30); tracks(x,273,w,items,52 if len(items)>4 else 66)
 yy=273+len(items)*(52 if len(items)>4 else 66)+32
 if yy<675:
  section(x,yy,'Phân tích thông minh'); txt(x+w,yy,'Xem báo cáo  ›',12,'muted',500,'end')
  if missing: notice(x,yy+16,w,'Cần model tách giọng hát','Có thể tiếp tục mastering stereo mà không tách.','warn','Tải model')
  else:
   for j,(t,b) in enumerate(([('Vocal đang bị nhạc nền lấn át','Tạo khoảng trống bằng EQ động khi giọng hát xuất hiện.'),('Độ động chưa ổn định','Cân bằng mức âm lượng mà không làm mất cảm xúc.')] if kind!='Bài nhạc hoàn chỉnh' else [('Bản stereo có thể cải thiện độ cân bằng','Ưu tiên mastering, không tách stem nếu chưa cần.')])):
    circle(x+5,yy+35+j*48,4,'amber'); txt(x+19,yy+39+j*48,t,14,'ink',500); txt(x+19,yy+58+j*48,b,12,'muted')
  if yy+155<810: txt(x,yy+150,'✓  Giữ nguyên chất giọng, cao độ, timing và cấu trúc bài nhạc.',12,'muted')
 transport('Hủy xử lý' if processing else 'Tự động Mix & Master',progress='Đang cân bằng các track · 62% (minh họa)' if processing else None)
# screens
x=shell('Dự án mới','',project=False); txt(840,235,'Bạn muốn hoàn thiện bài nhạc nào?',32,'ink',600,'middle'); txt(840,274,'Mixing và mastering tự động ngay trên máy Mac.',15,'muted',400,'middle'); rect(448,313,784,200,'soft',14,'line'); icon(821,340,'upload',38,'ink'); txt(840,406,'Kéo thả âm thanh vào đây',18,'ink',600,'middle'); txt(840,431,'WAV, FLAC, AIFF, MP3, M4A · Một hoặc nhiều file',13,'muted',400,'middle'); button(752,451,176,'Chọn file','primary','folder',40)
for i,(t,d) in enumerate([('Beat + Vocal','Hòa trộn giọng hát'),('Đa track','Mixing nhiều nhạc cụ'),('Bài nhạc hoàn chỉnh','Mastering & phục hồi')]):
 xx=448+i*264; rect(xx,537,256,78,'bg',9,'line'); txt(xx+15,565,t,15,'ink',600); txt(xx+15,589,d,12,'muted')
txt(840,661,'Tự nhận diện đầu vào · Không cần thiết lập trước',13,'muted',400,'middle'); save('01-home','Dự án mới','Luồng chính')
A=[('Lead Vocal','Giọng hát chính · Mono'),('Instrumental','Nhạc nền · Stereo')]; B=[('Lead Vocal','Giọng hát chính'),('Backing Vocal','Giọng bè'),('Kick','Trống'),('Snare','Trống'),('Bass','Bass'),('Guitar','Guitar'),('Piano','Keys')]; F=[('Summer Night.wav','Bản stereo · 48 kHz')]
overview(A); save('02-beat-vocal','Tổng quan · Beat + Vocal','Luồng chính')
overview(B,'Đa track'); save('03-multitrack','Tổng quan · Đa track','Luồng chính')
overview(F,'Bài nhạc hoàn chỉnh'); save('04-full-song','Tổng quan · Bản stereo','Luồng chính')
overview(F,'Bài nhạc hoàn chỉnh',missing=True); save('05-missing-model','Thiếu model tại chỗ','Luồng chính')
overview(A,processing=True); save('06-processing','Đang xử lý','Luồng chính')
# timeline
x=shell(sub='Đa track · 7 track · 48 kHz'); button(x,138,113,'Thu gọn','secondary','panel'); button(x+125,138,105,'Nhóm bus'); button(x+242,138,120,'Automation'); txt(1408,160,'−     100%     +',13,'muted',500,'end'); tx=480; tw=918
for i in range(9): xx=tx+i*tw/8; txt(xx,204,f'{i//2}:{(i%2)*30:02d}',11,'muted'); line(xx,215,xx,742,'line')
for i,(n,r) in enumerate(B):
 yy=215+i*73; rect(x,yy,198,67,'soft',6); txt(x+12,yy+23,n,14,'ink',500); txt(x+12,yy+43,r+'  ·  M  S',11,'muted'); rect(tx,yy+4,tw,60,'#F0F0F0',5); wave(tx+5,yy+8,tw-10,52,i+7,sparse=i<2); 
line(785,211,785,746,'ink',1.5); rect(780,209,10,7,'ink',2); transport(); save('07-timeline','Timeline mở rộng','Chuyên sâu')
# mixer
x=shell(tab='Mixer',sub='Đa track · 7 track · 48 kHz'); section(x,157,'Mixer'); txt(x,181,'Cân bằng track, bus và master. Chọn FX để mở thông số.',13,'muted'); button(1130,143,125,'Theo track','quiet'); button(1267,143,145,'Theo nhóm bus');
for i,n in enumerate(['Vocal','Backing','Drums','Bass','Guitar','Keys','FX Bus','Master']):
 xx=x+i*143; rect(xx,215,132,545,'soft',9,'line'); txt(xx+66,244,n,14,'ink',600,'middle'); button(xx+15,258,102,'FX tự động','secondary',h=30); circle(xx+66,324,18,'bg','line'); line(xx+66,324,xx+66+(i%3-1)*8,310,'ink',2); txt(xx+66,354,'Pan: C',11,'muted',400,'middle'); button(xx+15,370,45,'M',h=28); button(xx+72,370,45,'S',h=28); line(xx+52,426,xx+52,659,'#D4D4D4',5); rect(xx+36,470+i%4*17,32,18,'bg',4,'#A8A8A8'); rect(xx+91,425,10,234,'#E0E0E0',4); rect(xx+91,489+i%3*25,10,170-i%3*25,'#6C9C7B',4); txt(xx+66,692,f'{-i*1.2:.1f} dB',14,'ink',500,'middle'); icon(xx+56,715,'lock',17)
transport(); save('08-mixer','Mixer · Track và bus','Chuyên sâu')
# generic right inspector with effect controls
EFFECTS=[('09-track-inspector','Thông số track','Chọn một hiệu ứng để xem hoặc sửa thông số.',[('Phục hồi âm thanh','Tự động'),('Pitch & Timing','Tắt'),('EQ & EQ động','4 dải'),('De-esser','Tự động'),('Compressor','2.5:1'),('Saturation','Tắt'),('Reverb & Delay','Tự động'),('Stereo & Phase','Tự động'),('Automation','Bật')]),('10-eq','EQ & Dynamic EQ','Cân bằng tần số và kiểm soát cộng hưởng.',[('Dải 1 · High-pass','80 Hz'),('Dải 2 · Bell','320 Hz · −2 dB'),('Dải 3 · Bell','3.2 kHz · +1 dB'),('Dải 4 · High shelf','10 kHz · +1 dB'),('Q / độ rộng','1.2'),('Ngưỡng EQ động','−20 dB'),('Attack / Release','15 / 120 ms')]),('11-dynamics','Dynamics','Kiểm soát độ động của từng track.',[('Compressor','2.5:1'),('Threshold','−18 dB'),('Attack','20 ms'),('Release','100 ms'),('Knee / Makeup','Soft / Auto'),('De-esser','5.8 kHz'),('Gate / Expander','Tắt'),('Multiband / Parallel','Tùy chọn'),('Transient Shaper','Tự động')]),('12-restoration','Phục hồi âm thanh','Chỉ kích hoạt hiệu ứng khi phát hiện vấn đề.',[('Khử nhiễu','Tự động · 4 dB'),('De-hum','Tắt'),('De-click / De-crackle','Tự động'),('De-clip','Tắt'),('DC offset','Tự động'),('De-plosive','Tự động'),('Hơi thở','Nhẹ'),('De-reverb','Thử nghiệm · Tắt')]),('13-pitch-timing','Pitch & Timing','Không thay đổi biểu diễn nếu chưa được cho phép.',[('Chỉnh cao độ','Tắt'),('Key / Scale','Tự nhận diện'),('Cường độ chỉnh','25%'),('Giữ formant / vibrato','Bật'),('Đồng bộ offset','0 ms'),('Chỉnh timing nghệ thuật','Tắt'),('Căn vocal double','Tùy chọn')]),('14-space-stereo','Không gian & Stereo','Điều chỉnh chiều sâu, stereo và phase.',[('Reverb / FX Send','Plate · −18 dB'),('Pre-delay / Decay','25 ms / 1.2 s'),('Delay','1/8 · Tắt'),('Ducking','Tự động'),('Stereo width','100%'),('Mid/Side','Tự động'),('Phase / Polarity','Giữ nguyên'),('Saturation / Dry–Wet','Tắt')]),('15-routing-masking','Routing & Masking','Xử lý tương tác giữa các track và bus.',[('Bus đầu ra','Vocal Bus'),('Sidechain nguồn','Lead Vocal'),('Track bị masking','Instrumental'),('Dải ưu tiên','1–4 kHz'),('Mức giảm tối đa','3 dB'),('Attack / Release','20 / 150 ms'),('FX Send','Reverb Bus'),('Bù latency','Tự động')]),('16-automation','Automation','Điều chỉnh theo từng đoạn nhạc.',[('Tham số','Vocal Gain'),('Chế độ','Tự động'),('Intro','0 dB'),('Verse','+0.8 dB'),('Chorus','−0.5 dB'),('Độ mượt','250 ms'),('Giới hạn thay đổi','±2 dB'),('Khóa điểm thủ công','Bật')])]
def graph(x,y,w,h,kind='eq'):
 rect(x,y,w,h,'soft',8); 
 for j in range(5): line(x+12,y+15+j*(h-30)/4,x+w-12,y+15+j*(h-30)/4,'line')
 for j in range(7): line(x+12+j*(w-24)/6,y+12,x+12+j*(w-24)/6,y+h-12,'line')
 if kind=='eq':
  pts=[(0,.85),(.12,.5),(.23,.5),(.34,.63),(.47,.5),(.63,.35),(.8,.5),(1,.4)]; p=' '.join(f'{x+12+u*(w-24)},{y+v*h}' for u,v in pts); a(f'<polyline points="{p}" fill="none" stroke="#333" stroke-width="2.3" stroke-linejoin="round"/>');
  for u,v in pts[1:-1]: circle(x+12+u*(w-24),y+v*h,4,'bg','ink')
 else: wave(x+15,y+16,w-30,h-32,6)
for id,title,subtitle,rows in EFFECTS:
 x=shell(tab='Mixer'); section(x,158,'Track đang chọn'); tracks(x,195,700,A,60); graph(x,365,700,210,'eq' if id=='10-eq' else 'wave'); txt(x,601,'Nghe thử vùng đang chọn · So sánh trước / sau',13,'muted'); notice(x,634,700,'Thay đổi không phá hủy nguồn','Thông số thủ công được giữ khi chạy tự động.','info')
 xx=990; rect(xx,122,450,703,'bg'); line(xx,122,xx,826); txt(xx+22,155,title,19,'ink',600); icon(1400,140,'close',19); txt(xx+22,178,subtitle,11,'muted'); button(xx+22,194,119,'Tự động','quiet'); button(xx+151,194,119,'Thủ công'); button(xx+280,194,119,'Tắt');
 for j,(n,v) in enumerate(rows):
  yy=249+j*49; txt(xx+22,yy+15,n,13,'ink',500); txt(xx+405,yy+15,v,12,'muted',400,'end'); icon(xx+411,yy+1,'chev',15); line(xx+22,yy+30,1412,yy+30)
 button(xx+22,767,172,'Khôi phục mặc định'); button(xx+205,767,205,'Áp dụng & nghe thử','secondary'); transport(); save(id,title,'Chuyên sâu')
# mastering
x=shell(tab='Mastering'); section(x,156,'Hoàn thiện bản master'); desc(x,180,'Chọn mục tiêu hoặc để hệ thống tự cân bằng theo bài nhạc.'); config(x,200,1144); graph(x,300,670,260); txt(x,585,'Phổ tần · Bản mix trước mastering',12,'muted');
for i,(n,v) in enumerate([('EQ tổng thể','Tự động'),('Dynamics / Multiband','Tự động'),('Saturation','Tắt'),('Stereo / Mid-Side','Tự động'),('Limiter · True Peak','−1.0 dBTP'),('Loudness mục tiêu','Tự động')]):
 yy=305+i*48; txt(967,yy+20,n,14,'ink',500); txt(1390,yy+20,v,13,'muted',400,'end'); line(967,yy+36,1412,yy+36)
notice(x,634,1144,'Nhạc tham chiếu (không bắt buộc)','So sánh tonal balance, loudness và stereo với bài mẫu.','info','Chọn file'); transport('Mastering tự động'); save('17-mastering','Mastering · Điều khiển tổng thể','Chuyên sâu')
# results
x=shell(tab='Kết quả',sub='Beat + Vocal · Bản mix 01 · Đã lưu'); icon(x,144,'check',24,'green'); txt(x+35,163,'Đã hoàn thiện bài nhạc',23,'ink',600); desc(x,187,'Kiểm tra kỹ thuật đã đạt (dữ liệu minh họa). Nghe A/B trước khi xuất.'); button(1255,145,157,'Phiên bản 01','secondary','down');
rect(x,210,1144,236,'soft',10); 
for i,(n,col) in enumerate([('A — Bản gốc / baseline','#AAAAAA'),('B — Bản đã xử lý','#414141')]): txt(x+16,240+i*94,n,13,'ink',500); wave(x+16,252+i*94,1110,55,12+i,col)
txt(x+16,429,'A/B đã cân bằng loudness · Đồng bộ thời gian',12,'muted');
for i,(n,v) in enumerate([('Loudness','−14.0 LUFS'),('True Peak','−1.0 dBTP'),('Clipping mới','0 sample'),('Tương thích mono','Đạt')]):
 xx=x+i*286; txt(xx,482,n,13,'muted'); txt(xx,516,v,24,'ink',600); 
 if i<3: line(xx+265,474,xx+265,526)
line(x,550,1412,550); section(x,584,'Thay đổi đã thực hiện'); desc(x,611,'Cân bằng vocal · EQ động · Compressor · Giảm masking · Mastering'); button(1245,573,167,'Báo cáo chi tiết'); section(x,665,'Tinh chỉnh theo cảm nhận');
for i,n in enumerate(['Vocal rõ hơn','Bass mạnh hơn','Bớt chói','Giữ tự nhiên']): button(x+i*161,682,151,n)
transport('Xuất bài nhạc','Tinh chỉnh'); save('18-results','Kết quả · A/B và QC','Luồng chính')
# queue
x=shell('Hàng đợi xử lý','Xử lý tuần tự · Bảo vệ bộ nhớ',project=False); button(1235,95,177,'Thêm dự án','primary','plus'); section(x,115,'Đang xử lý'); rect(x,138,1144,112,'soft',9); txt(x+16,168,'Summer Night',16,'ink',600); desc(x+16,192,'Mixing thích ứng · 3/5 bước'); rect(x+16,213,860,6,'line',3); rect(x+16,213,533,6,'ink',3); txt(x+894,219,'62%',12,'muted'); button(1248,171,148,'Hủy tác vụ');
section(x,295,'Trong hàng đợi');
for i,(n,st) in enumerate([('Acoustic Session','Đang chờ · 12 track'),('New Song','Đang chờ · Bản stereo'),('Vocal Demo 02','Hoàn thành'),('Live Take','Lỗi · thiếu file nguồn')]):
 yy=317+i*70; icon(x+5,yy+18,'audio',22); txt(x+40,yy+25,n,15,'ink',500); desc(x+40,yy+47,st); button(1265,yy+15,147,'Thử lại' if i==3 else 'Chi tiết'); line(x,yy+69,1412,yy+69)
notice(x,640,1144,'Bảo vệ tài nguyên đang bật','Chỉ một tác vụ âm thanh nặng tại một thời điểm.','ok'); save('19-queue','Hàng đợi & xử lý hàng loạt','Luồng chính')
# settings pages
SETTINGS=[('20-settings-general','Chung',[('Ngôn ngữ','Tiếng Việt'),('Giao diện','Sáng'),('Chế độ xử lý mặc định','Thông minh'),('Giữ đặc trưng âm thanh','Bật'),('Tự lưu dự án','Bật'),('Hiển thị hướng dẫn','Bật'),('Khởi tạo dự án từ kéo thả','Bật')]),('21-settings-models','Model AI',[]),('22-settings-performance','Hiệu năng',[('Thiết bị','Apple M1 · 16 GB'),('Chế độ hiệu năng','Cân bằng'),('Ngân sách RAM mục tiêu','6 GB'),('Giới hạn mục tiêu tối đa','8 GB'),('Tăng tốc GPU Apple Silicon','Tự động'),('Giải phóng model sau khi dùng','Bật'),('Bảo vệ nhiệt độ và bộ nhớ','Luôn bật'),('Tác vụ nặng đồng thời','1')]),('23-settings-audio','Âm thanh & xuất file',[('Thiết bị phát','Mặc định hệ thống'),('Sample rate dự án','Theo nguồn / 48 kHz'),('Buffer phát lại','Tự động'),('Định dạng mặc định','WAV 24-bit'),('Loudness','Tự động'),('True Peak tối đa','−1 dBTP'),('Dither khi xuất PCM','Tự động'),('Kiểm tra file sau mã hóa','Bật')]),('24-settings-storage','Lưu trữ',[('Thư mục dự án','~/Music/Audio Studio/Projects'),('Thư mục model','~/Library/Application Support/Audio Studio'),('Thư mục xuất file','~/Music/Audio Studio/Exports'),('Cache tạm','Tự động'),('Giới hạn cache','20 GB'),('Dọn cache cũ','30 ngày'),('Sao lưu project','Bật')]),('25-settings-diagnostics','Chẩn đoán',[('Phiên bản ứng dụng','Thiết kế · V3.0'),('Runtime','ARM64 · Kiểm tra khi cài'),('MLX / Core ML','Kiểm tra tương thích'),('Giấy phép','Xem danh mục'),('Nhật ký xử lý','Mở log'),('Kiểm thử inference','Chạy kiểm tra'),('Báo cáo tài nguyên','Xuất báo cáo')])]
models=[('HTDemucs MLX','Tách 4 stem · 160 MiB','Sẵn sàng'),('Mel-Band RoFormer','Tách vocal / instrumental · 64 MiB','Tải xuống'),('BS-RoFormer-SW','Tách 6 stem · 667 MiB','Tải xuống'),('YAMNet Lite','Phân loại âm thanh · 4 MB','Sẵn sàng'),('Basic Pitch','Nhận diện nốt · Core ML','Tải xuống'),('CREPE Tiny','Cao độ vocal · tùy chọn','Tải xuống'),('DeepFilterNet','Khử nhiễu · thử nghiệm','Chi tiết'),('FxNorm-Automix','Mixing 4 stem · thử nghiệm','Kiểm tra')]
# Full workspace settings, shared with settings-related dialogs.
SET_DESCRIPTIONS={
 'Chung':'Cá nhân hóa giao diện và hành vi mặc định của ứng dụng.',
 'Model AI':'Tải và quản lý model chạy cục bộ. Không cần cài bằng Terminal.',
 'Hiệu năng':'Tự điều phối tài nguyên để giữ máy Mac hoạt động ổn định.',
 'Âm thanh & xuất file':'Thiết bị nghe, chất lượng project và cấu hình xuất mặc định.',
 'Lưu trữ':'Quản lý vị trí dữ liệu, dung lượng và bộ nhớ đệm.',
 'Chẩn đoán':'Kiểm tra môi trường, nhật ký, giấy phép và báo cáo kỹ thuật.'}
SET_HELP={
 'Ngôn ngữ':'Áp dụng cho toàn bộ giao diện và thông báo.', 'Giao diện':'Giao diện sáng theo thiết kế đã chọn.', 'Chế độ xử lý mặc định':'Áp dụng khi tạo project mới.', 'Giữ đặc trưng âm thanh':'Không tự ý đổi cao độ, nhịp hoặc cấu trúc.', 'Tự lưu dự án':'Lưu thông số và tiến trình hợp lệ.', 'Hiển thị hướng dẫn':'Hiện giải thích ngắn khi cần.', 'Khởi tạo dự án từ kéo thả':'Tự tạo project và phân loại file.',
 'Thiết bị':'Cấu hình mục tiêu; thông số thật lấy từ hệ thống.', 'Chế độ hiệu năng':'Tiết kiệm / Cân bằng / Hiệu năng.', 'Ngân sách RAM mục tiêu':'Giảm tải sớm khi bộ nhớ chịu áp lực.', 'Giới hạn mục tiêu tối đa':'Không phải giới hạn RAM cứng của macOS.', 'Tăng tốc GPU Apple Silicon':'Chỉ dùng backend tương thích.', 'Giải phóng model sau khi dùng':'Không giữ model nặng trong bộ nhớ.', 'Bảo vệ nhiệt độ và bộ nhớ':'Không thể tắt cơ chế bảo vệ bắt buộc.', 'Tác vụ nặng đồng thời':'Xử lý tuần tự trên M1 16 GB.',
 'Thiết bị phát':'Chọn đầu ra để nghe thử A/B.', 'Sample rate dự án':'Giữ chất lượng nguồn khi có thể.', 'Buffer phát lại':'Tự cân bằng độ trễ và độ ổn định.', 'Định dạng mặc định':'Áp dụng khi mở hộp thoại xuất file.', 'Loudness':'Tự chọn theo nội dung và mục tiêu.', 'True Peak tối đa':'Kiểm tra lại sau khi xuất.', 'Dither khi xuất PCM':'Chỉ khi lượng tử hóa phù hợp.', 'Kiểm tra file sau mã hóa':'Giải mã và kiểm tra tính toàn vẹn.',
 'Thư mục dự án':'Lưu project và lịch sử phiên bản.', 'Thư mục model':'Lưu trọng số đã kiểm tra.', 'Thư mục xuất file':'Vị trí mặc định cho bản master.', 'Cache tạm':'Dữ liệu có thể tái tạo.', 'Giới hạn cache':'Dọn tự động trong ngân sách đã chọn.', 'Dọn cache cũ':'Không xóa cache đang sử dụng.', 'Sao lưu project':'Giữ checkpoint hợp lệ.',
 'Phiên bản ứng dụng':'Thông tin bản dựng; đây là UI kit.', 'Runtime':'Kiểm tra môi trường xử lý native.', 'MLX / Core ML':'Kiểm tra backend và phiên bản macOS.', 'Giấy phép':'Xem giấy phép code và checkpoint.', 'Nhật ký xử lý':'Thông tin lỗi và tiến trình local.', 'Kiểm thử inference':'Chạy kiểm thử nhẹ trước khi kích hoạt model.', 'Báo cáo tài nguyên':'Lưu dữ liệu chẩn đoán để kiểm tra.'}
MODEL_META=[('4 nhóm stem','160 MiB','MLX','Sẵn sàng'),('Vocal / instrumental','64 MiB','MLX','Chưa cài'),('6 nhóm stem nâng cao','667 MiB','MLX','Chưa cài'),('Nhận diện âm thanh','4 MB','LiteRT','Sẵn sàng'),('Nhận diện nốt nhạc','Theo phiên bản','Core ML','Chưa cài'),('Cao độ vocal','Theo phiên bản','CPU / ML','Chưa cài'),('Khử nhiễu thử nghiệm','Theo phiên bản','Kiểm tra','Thử nghiệm'),('Mixing 4 stem thử nghiệm','Theo phiên bản','Kiểm tra','Chưa xác minh')]
def settings_page(name,rows=None,model_state=None):
 x=shell('Cài đặt','Thiết lập ứng dụng · Lưu tự động',project=False); right=1412; w=right-x
 # Same header and tab baseline as project workspace; no inner dialog, close button or nested sidebar.
 xx=x
 for n,ww in [('Chung',96),('Model AI',112),('Hiệu năng',115),('Âm thanh & xuất file',188),('Lưu trữ',100),('Chẩn đoán',120)]:
  txt(xx,105,n,14,'ink' if n==name else 'muted',600 if n==name else 400)
  if n==name: line(xx,119,xx+ww-24,119,'ink',2)
  xx+=ww
 line(240,121,W,121)
 txt(x,160,'Thư viện model AI' if name=='Model AI' else name,21,'ink',600); desc(x,184,SET_DESCRIPTIONS[name])
 if name=='Model AI':
  button(1154,143,258,'Tải bộ model khuyến nghị','primary','download',38)
  rect(x,202,w,42,'soft',7); icon(x+12,214,'search',17); txt(x+38,228,'Tìm model…',13,'muted'); txt(x+480,228,'Tất cả model',13,'ink'); icon(x+568,214,'down',16); txt(right-14,228,'8 model · trạng thái minh họa',12,'muted',400,'end')
  for xx,label in [(x+36,'Model / chức năng'),(x+492,'Dung lượng'),(x+660,'Backend'),(x+790,'Trạng thái'),(x+974,'Hành động')]: txt(xx,273,label,12,'muted',500)
  for i,((n,d,st),(role,size,backend,status)) in enumerate(zip(models,MODEL_META)):
   status=(model_state or {}).get(n,status); yy=286+i*61; line(x,yy,right,yy); icon(x+5,yy+20,'audio',21); txt(x+36,yy+23,n,15,'ink',500); txt(x+36,yy+43,role,12,'muted'); txt(x+492,yy+34,size,13,'ink'); txt(x+660,yy+34,backend,12,'muted');
   if status=='Sẵn sàng': icon(x+790,yy+19,'check',17,'green'); txt(x+813,yy+33,status,12,'green',500)
   else: txt(x+790,yy+33,status,12,'red' if status=='Lỗi xác minh' else 'amber' if status in ('Thử nghiệm','Chưa xác minh','Không tương thích','Có bản cập nhật') else 'muted')
   label={'Sẵn sàng':'Chi tiết','Thử nghiệm':'Chi tiết','Chưa xác minh':'Kiểm tra','Đang tải 64%':'Tạm dừng','Không tương thích':'Chi tiết','Lỗi xác minh':'Thử lại','Có bản cập nhật':'Cập nhật'}.get(status,'Tải xuống')
   button(x+962,yy+13,144,label,'secondary','download' if label=='Tải xuống' else None,34); icon(right-22,yy+22,'more',17)
  line(x,774,right,774); icon(x+2,791,'info',18); txt(x+28,805,'Chỉ tải vào RAM khi cần. Model chưa tương thích hoặc chưa xác minh không được kích hoạt.',12,'muted'); txt(x,849,'Tự giải phóng model sau xử lý',13,'ink',500); toggle(right-36,835,True)
 else:
  rows=rows if rows is not None else next(rr for _,nn,rr in SETTINGS if nn==name)
  # Full-width rows; labels and actual control affordances rather than static value-only text.
  for i,(n,v) in enumerate(rows):
   yy=209+i*66; txt(x,yy+18,n,15,'ink',500); txt(x,yy+39,SET_HELP.get(n,''),12,'muted'); line(x,yy+57,right,yy+57)
   if v=='Bật': toggle(right-36,yy+14,True)
   elif n in ('Thư mục dự án','Thư mục model','Thư mục xuất file'):
    txt(right-122,yy+27,v,12,'muted',400,'end'); button(right-107,yy+9,107,'Thay đổi','secondary','folder',34)
   elif n in ('Thiết bị','Giới hạn mục tiêu tối đa','Bảo vệ nhiệt độ và bộ nhớ','Tác vụ nặng đồng thời','Phiên bản ứng dụng','Runtime'):
    txt(right,yy+27,v,13,'muted',500,'end')
   elif name=='Chẩn đoán': button(right-205,yy+9,205,v,'secondary',h=34)
   elif n=='Ngân sách RAM mục tiêu':
    line(right-286,yy+27,right-72,yy+27,'line',4); line(right-286,yy+27,right-179,yy+27,'ink',4); circle(right-179,yy+27,7,'bg','ink'); txt(right,yy+31,v,13,'ink',500,'end')
   else:
    rect(right-272,yy+8,272,36,'bg',7,'line'); txt(right-259,yy+31,v,13,'ink'); icon(right-26,yy+18,'down',16)
  if name=='Lưu trữ': button(x,704,174,'Dọn cache','secondary','trash'); txt(x+190,726,'Không xóa file gốc, model hoặc kết quả.',12,'muted')
  if name=='Hiệu năng': notice(x,755,w,'Bảo vệ M1 luôn hoạt động','Ngân sách bộ nhớ là mục tiêu; hệ thống tự giảm tải theo memory pressure và nhiệt độ.','info')
  if name=='Chẩn đoán': txt(x,735,'Thông tin thiết bị và kết quả kiểm thử sẽ được lấy từ runtime thực tế.',12,'muted')
  line(x,825,right,825); icon(x,844,'check',17,'green'); txt(x+25,858,'Thiết lập được lưu tự động',12,'muted'); txt(right,858,'Áp dụng cho cấu hình ứng dụng',12,'muted',400,'end')
for id,name,rows in SETTINGS:
 settings_page(name,rows); save(id,'Cài đặt · '+name,'Cài đặt','Toàn Workspace · tab ngang · không khung lồng.')
# additional full workspaces
x=shell(tab='Kết quả'); section(x,160,'Báo cáo kiểm tra chất lượng'); desc(x,184,'Dữ liệu minh họa · chỉ số cảm nhận không thay thế nghe thử.');
for i,(n,v,st) in enumerate([('Loudness','−14.0 LUFS','Đạt mục tiêu'),('True Peak','−1.0 dBTP','Đạt giới hạn'),('Clipping mới','0 sample','Đạt'),('Tương thích mono','Không triệt tiêu đáng kể','Đạt'),('Độ rõ vocal','Masking giảm (ước lượng)','Nghe xác nhận'),('Độ động','Crest factor giữ trong giới hạn','Đạt'),('Artefact AI','Chưa phát hiện bằng chỉ số','Nghe xác nhận'),('Đồng bộ & thời lượng','Giữ nguyên','Đạt'),('File nguồn','Không thay đổi','Đạt')]):
 yy=218+i*54; txt(x,yy+18,n,14,'ink',500); txt(x+325,yy+18,v,13,'muted'); txt(1412,yy+18,st,12,'green' if st.startswith('Đạt') else 'muted',500,'end'); line(x,yy+36,1412,yy+36)
button(x,730,175,'Xuất báo cáo','secondary','download'); transport('Xuất bài nhạc','Về kết quả'); save('26-qc-report','Báo cáo QC chi tiết','Chuyên sâu')
x=shell(tab='Kết quả'); section(x,158,'Lịch sử phiên bản'); desc(x,182,'Mỗi lần xử lý tạo phiên bản mới. File nguồn luôn được giữ nguyên.');
for i,(n,d) in enumerate([('Bản master 03','Tinh chỉnh vocal · 14:52 · Đang chọn'),('Bản master 02','Thông minh · 14:42'),('Bản master 01','Tự động · 14:38'),('Baseline','Gain staging · 14:35'),('Nguồn','2 file gốc · 14:30')]):
 yy=220+i*83; rect(x,yy,1144,72,'soft' if i==0 else 'bg',8,'line'); icon(x+14,yy+22,'audio',22); txt(x+49,yy+27,n,15,'ink',600); desc(x+49,yy+49,d); button(1090,yy+18,145,'Nghe A/B'); button(1245,yy+18,150,'Đang chọn' if i==0 else 'Khôi phục','quiet' if i==0 else 'secondary')
transport('Xuất bài nhạc'); save('27-versions','Lịch sử phiên bản & hoàn tác','Chuyên sâu')
x=shell('Tìm kiếm dự án','',project=False); field(x,110,1144,'Tìm kiếm','vocal',False); section(x,204,'Kết quả tìm kiếm');
for i,n in enumerate(['Vocal Demo 02','Summer Night · Lead Vocal','Acoustic Vocal Session']):
 yy=226+i*70; icon(x+5,yy+20,'folder',22); txt(x+40,yy+29,n,15,'ink',500); txt(x+40,yy+48,'Dự án local · 2–12 track',12,'muted'); icon(1389,yy+22,'chev',19); line(x,yy+65,1412,yy+65)
save('28-search','Tìm kiếm dự án','Luồng chính')
# contextual natural language controls
x=shell(tab='Kết quả'); section(x,160,'Tinh chỉnh theo cảm nhận'); desc(x,185,'Mục tiêu chỉnh sửa áp dụng cho phiên bản hiện tại, không sửa file gốc.');
for i,(n,d) in enumerate([('Độ rõ giọng hát','Mềm hơn                         Rõ hơn'),('Âm trầm','Nhẹ hơn                         Mạnh hơn'),('Không gian','Gần hơn                         Rộng hơn'),('Lực & độ động','Mềm hơn                         Mạnh hơn')]):
 yy=221+i*83; txt(x,yy,n,14,'ink',500); line(x,yy+23,x+640,yy+23,'line',4); line(x,yy+23,x+320,yy+23,'ink',4); circle(x+320,yy+23,8,'bg','ink'); txt(x,yy+47,d,12,'muted'); txt(x+640,yy,'Cân bằng',12,'muted',400,'end')
rect(x,569,760,129,'bg',13,'line'); txt(x+16,596,'Mô tả điều bạn muốn thay đổi…',14,'muted'); txt(x+16,626,'Ví dụ: Vocal rõ hơn nhưng giữ chất giọng tự nhiên.',13,'muted'); button(x+600,650,144,'Áp dụng','primary','arrow');
for i,n in enumerate(['Giảm tiếng chói','Bass mạnh hơn','Giữ tự nhiên']): button(x+i*170,712,160,n,h=32)
rect(1060,209,352,490,'soft',10); section(1080,244,'Kế hoạch thay đổi'); desc(1080,273,'Hệ thống diễn giải yêu cầu:');
for i,n in enumerate(['Gain vocal: tăng nhẹ','Masking: giảm có kiểm soát','EQ: ưu tiên độ rõ','Pitch & timing: giữ nguyên']): icon(1080,297+i*36,'check',16,'green'); txt(1105,310+i*36,n,13)
txt(1080,485,'Chỉ render lại phần bị ảnh hưởng.',12,'muted'); button(1080,620,312,'Xem thông số nâng cao'); transport('Nghe thử thay đổi','Hoàn tác'); save('29-refine','Tinh chỉnh cảm nhận & ngôn ngữ','Chuyên sâu')
# reusable dialog backdrop and controls
DIALOGS=[
('30-import','Nhập âm thanh','Chọn một hoặc nhiều file. Hệ thống tự phân loại theo nội dung.','Thêm vào dự án','Hủy',[('Dạng đầu vào','Tự nhận diện'),('File 1','Lead Vocal.wav · Mono · 48 kHz'),('File 2','Instrumental.wav · Stereo · 48 kHz')],'info'),
('31-track-classify','Xác nhận vai trò track','Một số track chưa được nhận diện chắc chắn. Chọn vai trò để tiếp tục.','Xác nhận','Dùng trung tính',[('Track','Take_03.wav'),('Vai trò đề xuất','Giọng bè · độ tin cậy thấp'),('Vai trò chính xác','Giọng bè')],'warn'),
('32-timeline-offset','Đồng bộ vị trí track','Giữ khoảng lặng đầu file; chỉ chỉnh offset nếu có căn cứ.','Áp dụng','Giữ nguyên',[('Track','Lead Vocal.wav'),('Offset','0 ms'),('Nguồn thời gian','Theo timeline project')],'info'),
('33-advanced-processing','Cài đặt xử lý nâng cao','Các hiệu ứng chỉ chạy khi phù hợp. Pitch và timing tắt mặc định.','Lưu thiết lập','Đóng',[('Phục hồi / masking / automation','Tự động'),('Pitch & timing nghệ thuật','Tắt'),('Tách stem / stereo / dynamics','Tự động'),('Giữ thông số thủ công đã khóa','Bật')],'info'),
('34-reference','Nhạc tham chiếu','Tùy chọn một bài mẫu cùng thể loại. Không sao chép nội dung nhạc.','Dùng tham chiếu','Hủy',[('File tham chiếu','Chọn file…'),('Cường độ matching','50%'),('Giữ độ động nguồn','Bật')],'info'),
('35-export','Xuất bài nhạc','Chọn định dạng và nội dung xuất. File gốc không bị ghi đè.','Xuất file','Hủy',[('Tên file','Summer Night - Final Master'),('Định dạng','WAV · 24-bit'),('Sample rate','Theo project'),('Nội dung xuất','Final Master'),('Thư mục','~/Music/Audio Studio/Exports')],'info'),
('36-export-conflict','File đã tồn tại','Bạn có thể lưu thành tên mới hoặc thay thế file xuất cũ. File nguồn vẫn được bảo toàn.','Lưu tên mới','Hủy',[('Tên file mới','Summer Night - Final Master 02.wav'),('File đã có','Summer Night - Final Master.wav')],'warn'),
('37-export-success','Xuất file hoàn tất','Đã kiểm tra lại file sau mã hóa. Kết quả được lưu tại thư mục đã chọn.','Mở thư mục','Đóng',[('File','Summer Night - Final Master.wav'),('Định dạng','WAV 24-bit · 48 kHz'),('Kiểm tra','True Peak và tính toàn vẹn đạt')],'ok'),
('38-export-error','Không thể xuất file','Kiểm tra quyền ghi và dung lượng trống. Project và file nguồn vẫn an toàn.','Chọn thư mục khác','Đóng',[('Lỗi','Không thể ghi vào thư mục đích'),('Bản master','Đã lưu trong project')],'error'),
('39-model-download','Tải model AI','Model sẽ được xác minh tương thích và kiểm tra tính toàn vẹn sau khi tải.','Tải xuống','Hủy',[('Model','HTDemucs MLX'),('Dung lượng trọng số','160 MiB · minh họa'),('Thiết bị','Apple M1 · kiểm tra macOS'),('Giấy phép','Xem điều khoản trước khi cài')],'info'),
('40-model-progress','Đang tải model','Có thể tạm dừng tải. Không nạp model vào RAM trong quá trình tải.','Tạm dừng','Hủy tải',[('Model','BS-RoFormer-SW'),('Tiến trình','64% · dữ liệu minh họa'),('Giai đoạn','Tải trọng số → checksum → inference test')],'progress'),
('41-model-incompatible','Model chưa tương thích','Phiên bản macOS hoặc runtime hiện tại chưa đáp ứng yêu cầu model.','Dùng phương án nhẹ','Đóng',[('Model','BS-RoFormer-SW'),('Trạng thái','Chưa tương thích'),('Phương án thay thế','Model tương thích hoặc DSP')],'warn'),
('42-model-failed','Tải hoặc xác minh thất bại','Không kích hoạt model chưa kiểm tra checksum hoặc inference thành công.','Thử lại','Đóng',[('Model','HTDemucs MLX'),('Lỗi','Checksum không khớp'),('Dữ liệu tạm','Đã cách ly')],'error'),
('43-model-detail','Thông tin model','Chỉ cài đặt checkpoint và runtime đã kiểm tra tương thích.','Kiểm tra model','Đóng',[('Model','HTDemucs MLX'),('Backend','MLX / Metal'),('Phiên bản','Theo Model Registry'),('Nguồn & checksum','Xem metadata đã xác minh'),('Giấy phép','Mã nguồn và trọng số kiểm tra riêng')],'info'),
('44-model-update','Cập nhật model','Phiên bản cũ vẫn được giữ nếu bản mới không vượt kiểm tra inference.','Cập nhật','Để sau',[('Model','HTDemucs MLX'),('Phiên bản mới','Theo registry đã xác minh'),('Dự án cũ','Giữ phiên bản đã sử dụng')],'info'),
('45-model-remove','Gỡ cài đặt model?','Không xóa dự án hay file đã xuất. Có thể tải lại khi cần.','Gỡ model','Hủy',[('Model','BS-RoFormer-SW'),('Dung lượng giải phóng','Khoảng 667 MiB · minh họa')],'danger'),
('46-cancel-job','Dừng xử lý bài nhạc?','Tiến trình hợp lệ được lưu. Không ghi đè kết quả cũ.','Dừng xử lý','Tiếp tục',[('Dự án','Summer Night'),('Giai đoạn','Adaptive Mixing · 62%')],'danger'),
('47-memory-pressure','Bộ nhớ đang chịu áp lực','Hệ thống tự giải phóng cache và tạm dừng model nặng. Có thể tiếp tục bằng phương án nhẹ hơn.','Dùng DSP','Tạm dừng',[('Thiết bị','M1 · 16 GB'),('Tình trạng','Memory pressure cao'),('Chất lượng xuất','Không tự giảm bit depth')],'warn'),
('48-thermal','Máy đang nóng','Tạm dừng tác vụ nặng để bảo vệ hiệu năng hệ thống.','Tiếp tục khi ổn định','Dừng tác vụ',[('Thermal state','Serious'),('Hàng đợi','Tạm dừng tác vụ nặng')],'warn'),
('49-disk-space','Không đủ dung lượng trống','Cần thêm dung lượng cho cache và kết quả trung gian. Không tự xóa file nguồn.','Quản lý lưu trữ','Đóng',[('Dung lượng cần','Ước tính theo project'),('Giải pháp','Dọn cache hoặc đổi thư mục')],'warn'),
('50-qc-fail','Kết quả chưa đạt kiểm tra','Phát hiện True Peak vượt mục tiêu. Bản hợp lệ trước đó được bảo toàn.','Dùng bản hợp lệ','Xem chi tiết',[('True Peak','−0.3 dBTP · mục tiêu −1.0'),('Hành động','Giảm loudness hoặc điều chỉnh limiter'),('Phiên bản','Có thể hoàn tác')],'warn'),
('51-qc-no-improve','Không có cải thiện rõ ràng','Bản xử lý chưa cho thấy lợi ích đáng tin cậy. Ưu tiên giữ bản gốc hoặc bản mix nhẹ hơn.','Giữ bản gốc','Nghe A/B',[('Đánh giá','Chênh lệch nhỏ / chưa chắc chắn'),('Nguồn','Không bị thay đổi')],'info'),
('52-recovery','Khôi phục dự án','Tìm thấy checkpoint hợp lệ từ phiên làm việc trước.','Khôi phục','Mở bản đã lưu',[('Dự án','Summer Night'),('Checkpoint','14:42 · sau phân tích'),('File nguồn','Đã kiểm tra')],'info'),
('53-source-missing','Không tìm thấy file nguồn','Chọn lại vị trí file hoặc mở project ở chế độ chỉ xem.','Định vị file','Chỉ xem',[('File thiếu','Lead Vocal.wav'),('Vị trí cũ','~/Music/Recording/')],'error'),
('54-file-invalid','File không thể đọc','File bị lỗi hoặc định dạng không được hỗ trợ. Các file hợp lệ khác vẫn được giữ.','Chọn file khác','Đóng',[('File','Take_04.wav'),('Lỗi','Không giải mã được')],'error'),
('55-delete-project','Xóa dự án?','Chỉ xóa dữ liệu project đã chọn. File âm thanh gốc nằm ngoài project không bị xóa.','Xóa dự án','Hủy',[('Dự án','Summer Night'),('File gốc','Giữ nguyên')],'danger'),
('56-rename-project','Đổi tên dự án','Tên mới được cập nhật trong lịch sử và thư mục quản lý.','Lưu tên','Hủy',[('Tên dự án','Summer Night - Final')],'info'),
('57-clear-cache','Dọn bộ nhớ đệm','Chỉ xóa dữ liệu trung gian có thể tạo lại. Không xóa model, nguồn hoặc bản master.','Dọn cache','Hủy',[('Dung lượng','2.4 GB · minh họa'),('Dữ liệu đang dùng','Không xóa')],'danger'),
('58-natural-language','Xác nhận yêu cầu tinh chỉnh','Hệ thống chỉ thực hiện những mục tiêu đã nhận diện được.','Áp dụng & nghe thử','Hủy',[('Yêu cầu','Vocal rõ hơn nhưng vẫn tự nhiên'),('Kế hoạch','Gain nhẹ · EQ động · giảm masking'),('Pitch / timing','Giữ nguyên')],'info'),
('59-unsupported-intent','Chưa hiểu yêu cầu','Hãy mô tả độ rõ, bass, âm lượng, độ chói, stereo hoặc độ động.','Sửa yêu cầu','Đóng',[('Yêu cầu','Một yêu cầu ngoài phạm vi xử lý'),('Không thay đổi','Chưa áp dụng hiệu ứng nào')],'warn'),
('60-pitch-permission','Cho phép chỉnh cao độ và timing?','Thay đổi này có thể ảnh hưởng đến cách biểu diễn. Luôn tạo phiên bản có thể hoàn tác.','Cho phép & xem thử','Giữ nguyên',[('Pitch correction','Nhẹ · giữ vibrato / formant'),('Timing nghệ thuật','Tắt nếu chưa bật riêng')],'warn'),
('61-batch-add','Thêm vào hàng đợi','Các project được xử lý tuần tự theo cấu hình đã chọn.','Thêm hàng đợi','Hủy',[('Nguồn','3 project'),('Chế độ','Thông minh'),('Xuất tự động','Tắt · nghe kiểm tra trước')],'info'),
('62-loudness-limit','Không thể đạt loudness an toàn','Mục tiêu hiện tại cần limiting quá mạnh. Nên giảm mức âm lượng mục tiêu.','Dùng mức an toàn','Tự chỉnh',[('Mục tiêu','−8 LUFS'),('Đề xuất','−11 LUFS · minh họa'),('True Peak','Giữ −1 dBTP')],'warn'),
('63-license','Giấy phép model','Kiểm tra giấy phép mã nguồn và checkpoint riêng. Model chưa xác minh không được phân phối tự động.','Đã hiểu','Đóng',[('Model','FxNorm-Automix'),('Mã nguồn','MIT · cần xác minh bản cụ thể'),('Checkpoint / IR','Chưa xác minh đầy đủ')],'info'),
('64-first-run','Thiết lập lần đầu','Ứng dụng chạy local. Có thể bắt đầu bằng DSP và tải model khi cần.','Tải bộ khuyến nghị','Bắt đầu với DSP',[('Ngôn ngữ','Tiếng Việt'),('Thiết bị','Apple M1 · 16 GB'),('Model','Tự chọn theo macOS và giấy phép')],'info'),
('65-preview-failure','Không thể nghe thử','Kiểm tra thiết bị âm thanh. Kết quả xử lý vẫn được lưu.','Chọn thiết bị','Đóng',[('Thiết bị','Đầu ra mặc định'),('Tình trạng','Không khả dụng')],'error'),
('66-offline','Không có kết nối mạng','Mixing và mastering local vẫn hoạt động. Tải model cần mạng.','Tiếp tục offline','Đóng',[('Model thiếu','Có thể bỏ qua nếu DSP phù hợp')],'warn'),
('67-retry-job','Thử lại tác vụ','Chọn cấu hình nhẹ hơn hoặc tiếp tục từ checkpoint hợp lệ.','Thử lại','Hủy',[('Dự án','Summer Night'),('Chế độ','Thông minh · giảm tải'),('Checkpoint','Sau phân tích')],'info'),
('68-remove-track','Xóa track khỏi dự án?','Không xóa file âm thanh gốc. Các bus liên quan sẽ được cập nhật.','Xóa track','Hủy',[('Track','Backing Vocal.wav'),('File nguồn','Giữ nguyên')],'danger'),
('69-reset-effect','Khôi phục thông số hiệu ứng?','Các thay đổi thủ công của hiệu ứng này sẽ được bỏ. Có thể hoàn tác.','Khôi phục','Hủy',[('Hiệu ứng','Compressor'),('Chế độ','Tự động')],'warn'),
('70-undo-lock','Thông số đang được khóa','Tự động mixing không ghi đè các tham số đã khóa.','Giữ khóa','Mở khóa',[('Thông số','Lead Vocal · Gain'),('Giá trị','−2.4 dB')],'info'),
('71-stem-preview','Chất lượng stem cần kiểm tra','Nghe thử stem trước khi remix. Có thể giữ stereo gốc nếu có artefact.','Dùng stereo gốc','Thử model khác',[('Model','HTDemucs'),('Đánh giá','Rò rỉ / sai lệch tái tổ hợp cần xác nhận')],'warn'),
('72-job-done','Xử lý hàng đợi hoàn tất','Các bản kết quả đã được lưu trong từng project.','Mở kết quả','Đóng',[('Hoàn thành','3 / 3 project'),('Lỗi','0 · minh họa')],'ok'),
('73-export-stems','Xuất stem và bản trung gian','Chỉ hiển thị nội dung có dữ liệu thực tế trong project.','Xuất đã chọn','Hủy',[('Final Master','Đã chọn'),('Pre-master','Đã chọn'),('Processed Stems','Vocal / Drums / Bass / Other'),('Vocal / Instrumental','Nếu có dữ liệu')],'info')]
for id,title,body,primary,secondary,fields,kind in DIALOGS:
 
 if id in ('39-model-download','40-model-progress','41-model-incompatible','42-model-failed','43-model-detail','44-model-update','45-model-remove','63-license','64-first-run'):
  overrides={'39-model-download':{'HTDemucs MLX':'Chưa cài'},'40-model-progress':{'BS-RoFormer-SW':'Đang tải 64%'},'41-model-incompatible':{'BS-RoFormer-SW':'Không tương thích'},'42-model-failed':{'HTDemucs MLX':'Lỗi xác minh'},'44-model-update':{'HTDemucs MLX':'Có bản cập nhật'},'45-model-remove':{'BS-RoFormer-SW':'Sẵn sàng'},'64-first-run':{'HTDemucs MLX':'Chưa cài','YAMNet Lite':'Chưa cài'}}
  settings_page('Model AI',model_state=overrides.get(id))
 elif id=='57-clear-cache':
  settings_page('Lưu trữ')
 elif id in ('35-export','36-export-conflict','37-export-success','38-export-error','50-qc-fail','51-qc-no-improve','62-loudness-limit','73-export-stems'):
  shell(tab='Kết quả'); section(268,160,'Bản master · Kiểm tra & xuất file'); wave(268,210,1144,100,14); wave(268,360,1144,100,16); transport('Xuất bài nhạc','Tinh chỉnh')
 else:
  overview(A)
 rect(0,0,1440,900,'#00000033'); # opacity via 8 digit svg color not reliably supported; overlay separate
 # replace last with opacity
 S[-1]='<rect width="1440" height="900" fill="#111111" opacity="0.25"/>'
 dw=650; dh=218+len(fields)*59+(38 if kind=='progress' else 0); dx=(W-dw)/2; dy=(H-dh)/2
 rect(dx,dy,dw,dh,'bg',14,'#D8D8D8'); icon(dx+dw-46,dy+22,'close',22); ic='warning' if kind in ('warn','error','danger') else 'check' if kind=='ok' else 'info'; icon(dx+24,dy+26,ic,24,'red' if kind in ('error','danger') else 'amber' if kind=='warn' else 'green' if kind=='ok' else 'muted'); txt(dx+58,dy+45,title,21,'ink',600)
 # wrap descriptions based on 83 chars, avoid overlap
 import textwrap
 for i,l in enumerate(textwrap.wrap(body,85)): txt(dx+25,dy+78+i*19,l,13,'muted')
 fy=dy+125
 for i,(n,v) in enumerate(fields):
  yy=fy+i*59; txt(dx+25,yy+12,n,12,'muted',500); rect(dx+25,yy+19,dw-50,31,'soft',6); txt(dx+36,yy+40,v,13,'ink')
  if id in ('30-import','31-track-classify','32-timeline-offset','33-advanced-processing','34-reference','35-export','60-pitch-permission','61-batch-add','73-export-stems') and n not in ('File 1','File 2','Track','Tên file','Nguồn','Offset'):
   icon(dx+dw-48,yy+26,'folder' if n in ('Thư mục','File tham chiếu') else 'down',16)
 if kind=='progress': rect(dx+25,fy+len(fields)*59+4,dw-50,7,'line',3); rect(dx+25,fy+len(fields)*59+4,(dw-50)*.64,7,'ink',3)
 line(dx+25,dy+dh-65,dx+dw-25,dy+dh-65); button(dx+dw-25-185-12-175,dy+dh-50,175,secondary); button(dx+dw-210,dy+dh-50,185,primary,'danger' if kind=='danger' else 'primary'); save(id,title,'Hộp thoại',body)
# component sheets: actual notification cards, menus, empty and loading states, design tokens
start(); txt(48,58,'Thông báo & trạng thái hệ thống',26,'ink',600); desc(48,84,'Toast không chặn luồng · cảnh báo có hành động · lỗi cần quyết định dùng hộp thoại.');
notices=[('Đã lưu dự án','Các thay đổi đã được lưu tự động.','ok',None),('Đã tải model','HTDemucs đã qua kiểm tra inference.','ok','Chi tiết'),('Đã hoàn thành mixing','Kết quả đã được lưu thành phiên bản mới.','ok','Nghe thử'),('Đã thêm vào hàng đợi','Sẽ xử lý tuần tự.','info','Hàng đợi'),('Thiếu model','Có thể tải ngay hoặc tiếp tục bằng DSP.','warn','Tải model'),('Đang giảm tải RAM','Đã giải phóng cache không cần thiết.','warn','Chi tiết'),('Đã tạm dừng vì nhiệt độ','Tác vụ nặng sẽ chờ điều kiện an toàn.','warn','Chi tiết'),('Tải model bị gián đoạn','Kiểm tra mạng và thử lại.','error','Thử lại'),('Không đọc được file','File hợp lệ khác được giữ nguyên.','error','Chi tiết'),('QC cần nghe xác nhận','Chỉ số tự động chưa đủ kết luận.','warn','Nghe A/B'),('Đã hoàn tác','Khôi phục phiên bản trước đó.','info','Làm lại'),('Đã xuất file','WAV 24-bit · kiểm tra thành công.','ok','Mở thư mục')]
for i,(t,b,k,ac) in enumerate(notices): notice(48+(i%2)*684,120+(i//2)*112,660,t,b,k,ac)
save('74-notifications','Thông báo · Toast / Banner','Thành phần')
start(); txt(48,58,'Menu ngữ cảnh & popover',26,'ink',600); desc(48,84,'Các menu có chung chiều cao dòng, icon và trạng thái destructive.');
menus=[('Menu dự án',['Đổi tên','Nhân bản dự án','Mở thư mục','Xuất báo cáo','Xóa dự án']),('Menu track',['Đổi vai trò','Mở thông số track','Khóa thông số','Nhân bản track','Xóa track khỏi project']),('Menu model',['Thông tin & giấy phép','Kiểm tra inference','Cập nhật','Mở thư mục model','Gỡ cài đặt']),('Menu phiên bản',['Nghe A/B','Đổi tên phiên bản','Khôi phục phiên bản','Xuất bản này','Xóa phiên bản']),('Chọn chế độ',['Nhanh','Thông minh (mặc định)','Chuyên sâu']),('Chọn định dạng',['WAV 24-bit','WAV 32-bit Float','WAV 16-bit','FLAC','MP3 320 kbps','AAC / M4A'])]
for i,(t,ls) in enumerate(menus):
 x=48+(i%3)*454; y=123+(i//3)*350; txt(x,y,t,17,'ink',600); rect(x,y+18,410,42+len(ls)*38,'bg',10,'line');
 for j,l in enumerate(ls):
  yy=y+32+j*38; icon(x+14,yy+3,'trash' if l.startswith(('Xóa','Gỡ')) else 'chev',16,'red' if l.startswith(('Xóa','Gỡ')) else 'muted'); txt(x+41,yy+17,l,14,'red' if l.startswith(('Xóa','Gỡ')) else 'ink');
save('75-menus','Menu ngữ cảnh & Popover','Thành phần')
start(); txt(48,58,'Trạng thái trống, tải & lỗi',26,'ink',600); desc(48,84,'Mỗi trạng thái có lý do, bước tiếp theo và không tạo màn hình cụt.');
states=[('Chưa có dự án','Kéo thả file để bắt đầu.','Tạo dự án'),('Không có kết quả tìm kiếm','Thử từ khóa khác.','Xóa tìm kiếm'),('Hàng đợi trống','Thêm dự án để xử lý tuần tự.','Thêm dự án'),('Chưa có kết quả','Chạy Auto Mix & Master trước.','Xử lý tự động'),('Đang phân tích','Đọc đặc trưng âm thanh…','Hủy'),('Đang xác minh model','Kiểm tra checksum và inference…','Hủy'),('Model chưa cài','Tải khi cần hoặc dùng DSP.','Tải xuống'),('Không thể tải báo cáo','Thử đọc lại cache hợp lệ.','Thử lại'),('Đã tạm dừng','Có thể tiếp tục từ checkpoint.','Tiếp tục')]
for i,(t,b,ac) in enumerate(states):
 x=48+(i%3)*454;y=119+(i//3)*245;rect(x,y,416,214,'soft',10,'line');icon(x+195,y+24,'audio' if i<4 else 'info',26);txt(x+208,y+77,t,17,'ink',600,'middle');txt(x+208,y+104,b,12,'muted',400,'middle');button(x+125,y+132,166,ac,'secondary');
 if i in (4,5): rect(x+50,y+181,316,5,'line',2);rect(x+50,y+181,158,5,'ink',2)
save('76-states','Trạng thái trống / tải / lỗi','Thành phần')
start(); txt(48,58,'Design system · Light / Tiếng Việt',26,'ink',600); desc(48,84,'SF Pro trên macOS · Inter fallback trong SVG · grid 4/8 pt · nút 36–40 pt.');
for i,(n,v) in enumerate([('Nền','#FFFFFF'),('Sidebar','#F6F6F6'),('Hover','#ECECEC'),('Viền','#E4E4E4'),('Chữ chính','#171717'),('Chữ phụ','#666666'),('Thành công','#28764B'),('Cảnh báo','#986319'),('Lỗi','#B53838')]):
 xx=48+i*149;rect(xx,122,130,70,v,8,'line');txt(xx,213,n,12,'ink',500);txt(xx,232,v,11,'muted')
section(48,282,'Typography');txt(48,324,'Hoàn thiện bài nhạc',32,'ink',600);txt(48,360,'Thông số track',21,'ink',600);txt(48,388,'Độ rõ giọng hát và cân bằng nhạc nền',14,'ink');txt(48,414,'Thông tin phụ · 48 kHz · 24-bit',12,'muted');
section(735,282,'Nút & điều khiển');button(735,302,190,'Xử lý tự động','primary');button(937,302,160,'Tinh chỉnh');button(1109,302,135,'Xóa','danger');button(1256,302,135,'Đã cài','quiet');field(735,370,310,'Chế độ xử lý','Thông minh');toggle(1080,391,True);toggle(1130,391,False);chip(1190,388,'Sẵn sàng','greenbg');
section(48,477,'Điều hướng & biểu tượng');
for i,n in enumerate(['plus','search','queue','settings','close','check','download','audio','play','pause','undo','redo','panel','sliders','folder','warning','more','mic','lock','refresh','headphones','trash']):
 xx=48+(i%11)*120;yy=502+(i//11)*70;icon(xx+7,yy,n,25,'ink');txt(xx,yy+44,n,11,'muted')
section(48,685,'Quy tắc hiển thị');desc(48,714,'Sidebar 240 pt · co gọn khi cần · Inspector 450 pt theo ngữ cảnh · nội dung cuộn độc lập.');desc(48,742,'Một hành động chính mỗi trạng thái · focus rõ · keyboard / VoiceOver · màu không phải tín hiệu duy nhất.');desc(48,770,'Trạng thái loading có tiến trình hoặc nhãn · nút disable có lý do · destructive có xác nhận.');
save('77-design-system','Design System · Tokens & Controls','Thành phần')
# compact / responsive desktop state
shell(sidebar=False); rect(0,0,62,900,'side'); line(62,0,62,900); icon(20,20,'panel',22); icon(20,84,'plus',22); icon(20,132,'search',22); icon(20,180,'queue',22); icon(20,850,'settings',22); rect(62,0,1378,122,'bg');txt(86,35,'Summer Night',18,'ink',600);desc(86,58,'Đa track · 7 track · 48 kHz');line(62,72,1440,72);txt(86,104,'Tổng quan',14,'ink',600);txt(184,104,'Mixer',14,'muted');txt(260,104,'Mastering',14,'muted');txt(370,104,'Kết quả',14,'muted');line(62,121,1440,121);config(86,141,1326);section(86,242,'Nguồn âm thanh');tracks(86,273,1326,B,60);rect(62,826,1378,74,'bg');line(62,826,1440,826);icon(86,850,'play',23,'ink');txt(122,866,'01:24 / 04:12',13,'muted');line(260,861,1110,861,'line',4);button(1172,844,240,'Tự động Mix & Master','primary');save('78-compact-sidebar','Sidebar thu gọn · Tận dụng chiều ngang','Luồng chính')
# save manifest and gallery
(ROOT/'manifest.json').write_text(json.dumps(manifest,ensure_ascii=False,indent=2),encoding='utf-8')
print('generated',len(manifest))
