short={'Commit predecessor':'Commit parent','Discard closed states at refill':'Filter closed states','Best-candidate bypass':'Direct pop','Layer ±1':'Layer ±1','Planar stride':'Stride','X / Y / Z LUTs':'Axis LUTs','New: enqueue':'Enqueue','Match: skip':'Skip','Costs':'Cost','History':'Hist.','Index':'Idx','followGuide = false':'Guide cost off','Yes: retain':'Yes: keep best','No: check write-back':'No: check commit','Repeat: stubborn tiles':'Native fallback','overrides < 3':'tries < 3','m = previous':'m = prev.','m in [1,32]':'1 ≤ m ≤ 32','Queue':'Q','Tie heap':'Tie heap','No: expand':'Expand again','Target reached?':'At target?','Exact match?':'Equal?','More markers?':'Worse?','Successive plateaus':'On successive plateaus','False: scheduled':'Use scheduled pass','No: compare':'Compare','Yes: finalize':'Finalize','All nets':'Eligible nets','Marked nets':'Marked nets'}
from pathlib import Path
from math import hypot
from reportlab.graphics.shapes import Drawing, Rect, String, Circle, Polygon, PolyLine
from reportlab.graphics import renderPDF, renderSVG
from reportlab.lib.colors import HexColor as color
from reportlab.pdfbase.pdfmetrics import stringWidth
out=Path(__file__).resolve().parent/'figures'
W=1000
ink='#152e37'; sub='#46616b'; muted='#769099'; line='#c6d6d9'; navy='#225d7b'; blue='#eaf3f9'
teal='#106f60'; mint='#e6f4ed'; orange='#a54a24'; sand='#fff0de'; white='#ffffff'; lite='#f5f8f8'
def begin(h,title):
 global d,H
 H=h; d=Drawing(W,H); box(0,0,W,H,white,None,0)
 txt(22,39,title,28,ink,True); edge([(22,55),(978,55)],ink,1.4)
def box(x,y,w,h,fill=white,stroke=line,r=6,sw=1,dash=None):
 q=Rect(x,H-y-h,w,h,rx=r,ry=r,fillColor=color(fill) if fill else None,strokeColor=color(stroke) if stroke else None,strokeWidth=sw)
 if dash:q.strokeDashArray=dash
 d.add(q)
def txt(x,y,s,size=14,c=ink,b=False,a='start',font=None):
 f=font or ('Helvetica-Bold' if b else 'Helvetica')
 s=short.get(s,s)
 size=max(18,size)
 d.add(String(x,H-y,s,fontName=f,fontSize=size,fillColor=color(c),textAnchor=a))
def edge(pts,c=sub,sw=1.5,arr=False,dash=None):
 q=PolyLine([(x,H-y) for x,y in pts],fillColor=None,strokeColor=color(c),strokeWidth=sw,strokeLineJoin=1)
 if dash:q.strokeDashArray=dash
 d.add(q)
 if arr:
  (x,y),(u,v)=pts[-2:]; n=hypot(u-x,v-y); dx,dy=(u-x)/n,(v-y)/n
  coords=[(u,v),(u-7*dx+3.3*dy,v-7*dy-3.3*dx),(u-7*dx-3.3*dy,v-7*dy+3.3*dx)]
  d.add(Polygon([k for xx,yy in coords for k in (xx,H-yy)],fillColor=color(c),strokeColor=None))
def dot(x,y,r,fill,stroke=None):
 d.add(Circle(x,H-y,r,fillColor=color(fill),strokeColor=color(stroke) if stroke else None,strokeWidth=1))
def panel(x,y,w,h,title,num,fill=white):
 box(x,y,w,h,fill,line,7);txt(x+13,y+23,num,11,teal,True);txt(x+39,y+24,title,16,ink,True)
def chip(x,y,w,s,fill=blue,stroke=navy):
 box(x,y,w,23,fill,stroke,4,.85);txt(x+w/2,y+16,s,12,stroke,True,'middle')
def save(stem):
 renderPDF.drawToFile(d,str(out/(stem+'.pdf')));renderSVG.drawToFile(d,str(out/(stem+'.svg')))
W=1080
I='#122831'; B='#075678'; F='#cbeafb'; F2='#e2f3fb'; O='#cc591e'; OR='#ec793d'; P='#fbe4d8'; Y='#fff5d6'; YL='#f5b288'; G='#3d7346'; GF='#e2f1d5'; M='#657b85'; GRID='#d4e1e5'; BG='#ffffff'; DARK='#73591e'
def node(x,y,w,h,s,fill=F,st=B,fs=15,b=False,sw=1.3):
 box(x,y,w,h,fill,st,0,sw)
 if s:txt(x+w/2,y+h/2+fs*.34,s,fs,I,b,'middle')
def lab(x,y,s,size=14,co=I,b=False,a='middle'):txt(x,y,s,size,co,b,a)
def ar(pts,c=B,sw=1.55,dash=None):edge(pts,c,sw,True,dash)
def seg(pts,c=B,sw=1.4,dash=None):edge(pts,c,sw,False,dash)
def down(x,y,Y,c=B):ar([(x,y),(x,Y)],c)
def right(x,y,X,c=B):ar([(x,y),(X,y)],c)
def badge(x,y,s):box(x,y,14,14,GF,G,1,.9);lab(x+7,y+11,s,9,G,True)
def start(title,inputs,bar,output):
 global H,d
 H=450;d=Drawing(W,H);box(0,0,W,H,BG,None,0)
 lab(20,33,title,25,I,True,'start')
 for i,s in enumerate(inputs):
  x=20+i*157;node(x,59,145,28,s,BG,B,14)
  seg([(x+72.5,87),(x+72.5,97)])
 seg([(92.5,97),(406.5,97)]);down(250,97,109)
 node(20,110,459,35,bar,F,B,17,True)
 seg([(250,145),(250,153)]);seg([(130,153),(366,153)]);down(130,153,164);down(366,153,164)
 for x,co,t in [(20,B,'Course router'),(257,O,'Optimized router')]:
  box(x,166,222,162,BG,co,6,1.65,[6,4]);lab(x+111,189,t,16,co,True)
 for x in [131,368]:seg([(x,328),(x,342)])
 seg([(131,342),(368,342)]);down(250,342,358);node(20,360,459,35,output,F,B,16,True)
 # detail callout includes only the optimized branch
 for yy,end in [(167,57),(327,392)]:seg([(480,yy),(512,end)],B,1.5,[6,5])
 box(515,55,545,342,P,OR,0,2.5)
def joins():
 for yy in (137,219,301):down(566,yy+1,yy+8,DARK)
def row(n,name):
 y=64+n*82; box(524,y,527,73,Y,DARK,0,1.2);box(524,y,84,73,YL,DARK,0,1.35)
 if isinstance(name,str):name=[name]
 for i,t in enumerate(name):lab(566,y+40+(i-(len(name)-1)/2)*17,t,15,I,True)
 return y
def tagbar(x,y,w,s,ref):node(x,y,w,26,s,F2 if ref else P,B if ref else O,14,True)
def term(x,y,c):box(x-2.6,y-2.6,5.2,5.2,BG,c,0,1)
def wire(pts,c,sw=2.3,dash=None,pins=True):
 seg(pts,c,sw,dash)
 if pins:
  for x,y in [pts[0],pts[-1]]:term(x,y,c)
def circ(x,y,s,fill=F,stroke=B,r=11):
 dot(x,y,r,fill,stroke);lab(x,y+4,s,12,stroke,True)
def xmark(x,y):seg([(x-4,y-4),(x+4,y+4)],O,1.5);seg([(x+4,y-4),(x-4,y+4)],O,1.5)
def diamond(x,y,w,h,s):
 pts=[(x,y-h/2),(x+w/2,y),(x,y+h/2),(x-w/2,y)]
 d.add(Polygon([a for xx,yy in pts for a in (xx,H-yy)],fillColor=color(BG),strokeColor=color(DARK),strokeWidth=1.2))
 lab(x,y+4,s,13,I,True)
def strip(x,y,sizes,cols,labs):
 for w,c,s in zip(sizes,cols,labs):node(x,y,w,24,s,c,B,12,True,.8);x+=w
def goal(x,y,w,s):node(x,y,w,25,s,GF,G,13,True)
# 1
start('A* expansion and frontier management',['Track grid','Edge costs','Target box'],'TritonRoute maze search','Minimum-priority state')
for x,ref,rec in [(32,True,'General state'),(269,False,'Compact state')]:
 tagbar(x,201,198,rec,ref)
 if ref:
  node(x+12,237,174,20,'64 B',F2,B,13);lab(x+99,284,'Priority heap',13)
  for a,b in [((x+99,294),(x+67,311)),((x+99,294),(x+131,311))]:seg([a,b])
  for a,b in [(99,294),(67,311),(131,311)]:dot(x+a,b,4.5,F,B)
 else:
  node(x+12,237,87,20,'32 B',P,O,13);lab(x+99,284,'Exact memo + buckets',13)
  for j in range(6):box(x+43+j*19,296,16,12,P if j in (1,4) else BG,O,0,.8)
y=row(0,'Expand')
for xx in [633,650,667]:
 for yy in [y+22,y+37,y+52]:dot(xx,yy,1.7,GRID)
for px,py in [(633,y+37),(667,y+37),(650,y+20),(650,y+54)]:ar([(650,y+37),(px,py)],B,1.3)
dot(650,y+37,3.7,F,B);lab(717,y+33,'Planar stride',13);lab(717,y+51,'Layer ±1',13)
right(766,y+37,791);node(795,y+10,108,22,'Edge view',F2,B,13);node(795,y+41,108,22,'X / Y / Z LUTs',F2,B,12)
seg([(906,y+21),(918,y+21),(918,y+52),(906,y+52)]);right(918,y+37,933)
node(935,y+22,105,29,'f = g + h',BG,DARK,15,True)
y=row(1,'Encode')
strip(622,y+25,[53,52,66],[F2,F,F2],['Index','Costs','History']);right(797,y+37,819)
node(821,y+20,135,35,'Commit predecessor',BG,DARK,13);right(958,y+37,974);lab(1004,y+41,'Child',14,I,True)
y=row(2,'Memo')
node(621,y+22,87,28,'Hash slot',F2,B,13);right(710,y+36,733);diamond(788,y+36,107,46,'Exact match?')
seg([(843,y+36),(856,y+36)]);ar([(856,y+36),(856,y+19),(889,y+19)],O);ar([(856,y+36),(856,y+54),(889,y+54)],B)
lab(943,y+24,'Match: skip',13,O,True);lab(949,y+59,'New: enqueue',13,B,True)
y=row(3,'Order')
for i,t in enumerate(['Buckets','Bitmap','Tie heap']):
 node(622+i*100,y+21,81,27,t,F2,B,13)
 if i<2:right(705+i*100,y+35,720+i*100)
right(905,y+35,925);goal(927,y+22,112,'Pop best')
lab(741,y+16,'Discard closed states at refill',11,M);ar([(615,y+35),(615,y+62),(983,y+62),(983,y+48)],B,1.1,[3,2]);box(746,y+56,145,15,Y,None,0);lab(818,y+67,'Best-candidate bypass',11,M)
diamond(248,423,139,32,'Target reached?');down(250,395,406)
right(319,423,364,G);lab(344,415,'Yes',11,G);lab(416,428,'Trace back',14,G,True)
ar([(177,423),(8,423),(8,128),(19,128)],B,1.2);lab(112,417,'No: expand',12,B)
joins();save('01-astar-expansion')
# 2
start('Violation-driven rerouting',['Global guides','Track grid','DRC markers'],'Early repair window','Local write-back')
def smallnets(x,y,chosen):
 for i,l in enumerate('ABC'):
  yy=y+i*23; c=B if i==0 else (O if i==1 else M)
  lab(x+6,yy+4,l,12,c,True);wire([(x+23,yy),(x+50,yy),(x+50,yy-5),(x+94,yy-5),(x+94,yy)],c,1.6)
  if i in chosen:right(x+100,yy,x+124,O if i==1 else B)
  else:seg([(x+100,yy),(x+112,yy)],M,1.1);seg([(x+112,yy-4),(x+112,yy+4)],M,1.1)
 box(x+126,y-10,51,64,F2,B,0,1);lab(x+151,y+25,'Queue',12,B,True)
for x,ref in [(32,True),(269,False)]:
 tagbar(x,201,198,'All nets' if ref else 'Marked nets',ref);smallnets(x+8,247,[0,1,2] if ref else [0,1])
def geometry(x,y,alternate=False):
 box(x+1,y+18,202,22,F,'#81a6b5',0,.8,[3,2])
 a=[(x+4,y+8),(x+44,y+8),(x+44,y+23),(x+144,y+23),(x+144,y+8),(x+199,y+8)]
 b=[(x+4,y+35),(x+68,y+35),(x+68,y+27),(x+135,y+27),(x+135,y+35),(x+199,y+35)]
 alt=[(x+4,y+35),(x+54,y+35),(x+54,y+51),(x+148,y+51),(x+148,y+35),(x+199,y+35)]
 wire(a,B,2)
 if alternate:wire(b,M,1.1,[3,3],False)
 wire(alt if alternate else b,O,2)
 if not alternate:box(x+83,y+19,32,12,None,O,0,1.3,[3,2])
y=row(0,'Detect');geometry(622,y+12)
right(833,y+37,857);node(861,y+20,177,33,'Spacing marker',BG,DARK,15,True)
y=row(1,'Select')
node(623,y+24,77,27,'Marker',F2,B,13)
seg([(701,y+37),(716,y+37)]);ar([(716,y+37),(716,y+18),(735,y+18)]);ar([(716,y+37),(716,y+56),(735,y+56)])
circ(751,y+18,'A');circ(751,y+55,'B',P,O)
seg([(763,y+18),(788,y+18),(788,y+55),(763,y+55)]);right(788,y+37,810)
node(812,y+20,91,33,'Rip-up',P,O,15,True);circ(934,y+37,'C',BG,M);lab(991,y+42,'Retain',14,M)
y=row(2,'Reroute');geometry(622,y+8,True)
lab(926,y+29,'followGuide = false',14,B,True);lab(925,y+51,'Marker cost 32',14)
y=row(3,'Verify')
node(622,y+24,73,27,'FlexGC',F2,B,13,True);right(697,y+37,713);diamond(783,y+37,137,49,'More markers?')
seg([(852,y+37),(869,y+37)]);ar([(869,y+37),(869,y+19),(893,y+19)],O);ar([(869,y+37),(869,y+56),(893,y+56)],B)
lab(960,y+24,'Yes: retain',13,O,True);lab(967,y+60,'No: check write-back',12,B,True)
down(249,395,408,G);goal(151,410,196,'Next window')
joins();save('02-selective-rerouting')
# 3
start('Per-net retry control',['Clip windows','DRC markers','Pass policy'],'TritonRoute schedule','Run pass: count markers (m)')
def retry(x,ref):
 tagbar(x,201,198,'Uniform cap' if ref else 'Staged cap',ref)
 for i,(n,t) in enumerate(zip([3,3,3] if ref else [1,3,8],['Initial','R1','R2'])):
  yy=242+i*28;lab(x+2,yy+5,t,13,I,False,'start');lab(x+76,yy+5,str(n),14,I,True)
  for k in range(n):box(x+95+k*12,yy-6,9,12,F if ref else YL,B if ref else O,0,.7)
retry(32,True);retry(269,False)
y=row(0,'Dispatch')
for j,(s,w) in enumerate([('Initial','5 / 0'),('Repair 1','5 / -2'),('Repair 2','7 / -5')]):
 xx=621+j*95;node(xx,y+11,84,23,s,F2,B,12,True);lab(xx+42,y+55,w,14)
lab(973,y+28,'Window',14,DARK,True);lab(973,y+52,'/ offset',14,DARK)
y=row(1,'Observe')
node(621,y+24,95,27,'step_dr',F2,B,14,True);right(718,y+37,740)
diamond(792,y+37,99,45,'m = 0?')
ar([(844,y+37),(856,y+37),(856,y+18),(888,y+18)],G);ar([(856,y+37),(856,y+56),(888,y+56)])
lab(955,y+23,'Yes: finalize',14,G,True);lab(958,y+61,'No: compare',13,B,True)
y=row(2,'Decide')
for x,w,s in [(620,101,'m in [1,32]'),(733,127,'m = previous'),(874,162,'overrides < 3')]:
 node(x,y+23,w,29,s,BG,DARK,14,True)
lab(727,y+42,'&',12);lab(867,y+42,'&',12)
y=row(3,'Adapt')
for j,(w,s) in enumerate([(89,'Cost 64'),(89,'Cost 16'),(164,'Repeat: stubborn tiles')]):
 x=[620,732,844][j];node(x,y+11,w,26,s,P,O,13,True)
 if j<2:right(x+w+2,y+24,x+110,O)
lab(829,y+60,'Successive plateaus',13,DARK)
down(249,395,408);goal(70,410,358,'Exit: verify connectivity + zero violations')
# Both control paths feed the next scheduled pass; only the override changes its arguments.
ar([(1040,267),(1069,267),(1069,409),(501,409),(501,378),(481,378)],B,1.25)
box(745,399,176,20,BG,None,0);lab(833,413,'False: scheduled',13,B,True)
ar([(1010,335),(1023,335),(1023,408)],O,1.4)
lab(1009,381,'Next',11,O,True)
joins();save('03-retry-controller')
