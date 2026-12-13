import sys, math, re
sys.path.insert(0, sys.argv[1]); import icon_mark as d
# House centred at 66% of the tile width (like the Home Assistant icon); the
# waves sit close to the roof and stick out top-right without moving it.
H, W, SW = d.build(w=1.7, t=0.62, r1=2.7, r2=4.8, ph=0.46, hy=14.6, house_w=24.3)
sw = float(SW)
# extent of the mark around (12,12): house vertices + outer wave
hs,hdx,hdy=d.LAST
pts=[(x*hs+hdx,y*hs+hdy) for x,y in [(12,3),(22,12),(19,12),(19,21),(5,21),(5,12),(2,12)]]
m=re.findall(r'M([\d.]+),([\d.]+)A([\d.]+)', W)
cx=float(m[0][0]); cy=float(m[0][1])+float(m[0][2]); r=max(float(a[2]) for a in m)+sw/2
for k in range(0,91,5):
    a=math.radians(k); pts.append((cx+r*math.cos(a), cy-r*math.sin(a)))
xs=[p[0] for p in pts]; ys=[p[1] for p in pts]
R=max(math.hypot(x-12,y-12) for x,y in pts)
x0,x1,y0,y1=min(xs),max(xs),min(ys),max(ys)
print('bbox',x0,x1,y0,y1,'R',R, file=sys.stderr)
mark=lambda col,tf: f'<g transform="{tf}"><path fill="{col}" fill-rule="evenodd" d="{H}"/><path fill="none" stroke="{col}" stroke-width="{SW}" d="{W}"/></g>'
def svg(name, body, vb="0 0 1024 1024", size=1024):
    open(name,'w').write(f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="{vb}">\n  {body}\n</svg>\n')
# iOS: full bleed, 24-grid mapped to 672 px as before
svg('app.svg', '<rect width="1024" height="1024" fill="#03A9F4"/>\n  '+mark('#FFFFFF','translate(176,176) scale(28)'))
# Circle-cropped platforms (Android adaptive, visionOS): the house stays centred and the
# waves may reach just inside the circle's safe edge, so the house is about as big as on iOS.
# Android: whole mark within radius 32dp (safe zone 33dp). visionOS: within 430 px of 512.
ks=32/R; at=54-12*ks
print('android scale',ks, file=sys.stderr)
vs=430/R; vt=512-12*vs
svg('vision-front.svg', mark('#FFFFFF',f'translate({vt:.3f},{vt:.3f}) scale({vs:.4f})'))
# Home Assistant: transparent, trimmed square around the mark
side=max(x1-x0,y1-y0); mx=(x0+x1)/2-side/2; my=(y0+y1)/2-side/2
svg('ha.svg', mark('#03A9F4',''), vb=f"{mx:.3f} {my:.3f} {side:.3f} {side:.3f}", size=512)
# Android foreground vector
open('ic_launcher_foreground.xml','w').write(f'''<?xml version="1.0" encoding="utf-8"?>
<!-- Launcher foreground: MDI home with the MDI phone handset cut out and the
     two phone-in-talk waves outside the roof (the house is calling).
     The whole mark sits inside the 66dp safe zone of the 108dp adaptive icon.
     Source artwork: ios/design/app-icon.svg -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp" android:height="108dp"
    android:viewportWidth="108" android:viewportHeight="108">
    <group android:translateX="{at:.3f}" android:translateY="{at:.3f}"
        android:scaleX="{ks:.4f}" android:scaleY="{ks:.4f}">
        <path android:fillColor="#FFFFFF" android:fillType="evenOdd"
            android:pathData="{H}" />
        <path android:strokeColor="#FFFFFF" android:strokeWidth="{SW}"
            android:pathData="{W}" />
    </group>
</vector>
''')

# Icon Composer document for iOS and macOS (Liquid Glass, dark, tinted, clear):
# gradient background, then the waves and the house as separate glass layers.
import os, json
out = 'AppIcon.icon'
f = lambda v: ('%.3f' % v).rstrip('0').rstrip('.')
# waves as filled quarter rings (Icon Composer layers are fills)
rings=[]
for cx,top,r in re.findall(r'M([\d.]+),([\d.]+)A([\d.]+)', W):
    cx,r=float(cx),float(r); cy=float(top)+r; R=r+sw/2; q=r-sw/2
    rings.append(f'M{f(cx)},{f(cy-R)}A{f(R)},{f(R)} 0 0,1 {f(cx+R)},{f(cy)}H{f(cx+q)}A{f(q)},{f(q)} 0 0,0 {f(cx)},{f(cy-q)}Z')
def layer(name, d_, rule=''):
    open(f'{out}/Assets/{name}.svg','w').write(
      f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
      f'  <path transform="translate(176,176) scale(28)" fill="#FFFFFF"{rule} d="{d_}"/>\n</svg>\n')
os.makedirs(f'{out}/Assets', exist_ok=True)
layer('house', H, ' fill-rule="evenodd"'); layer('waves', ''.join(rings))
def group(name):
    return {"layers":[{"image-name":f"{name}.svg","name":name,"glass":True}],
            "shadow":{"kind":"neutral","opacity":0.5},
            "translucency":{"enabled":True,"value":0.4}}
json.dump({
  "fill":{"automatic-gradient":"extended-srgb:0.01176,0.66275,0.95686,1.00000"},   # #03A9F4
  "groups":[group('waves'), group('house')],     # first group is frontmost
  "supported-platforms":{"circles":["watchOS"],"squares":"shared"}
}, open(f'{out}/icon.json','w'), indent=2)
