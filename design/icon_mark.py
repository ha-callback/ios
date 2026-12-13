# Icon v2: MDI home with the MDI phone handset cut out; the two "talk" waves sit outside the roof.
# Prints a 24x24-unit group (paths only) for a given variant; all output in the 24-grid content box.
import re, sys, math
HANDSET="M6.62,10.79C8.06,13.62 10.38,15.94 13.21,17.38L15.41,15.18C15.69,14.9 16.08,14.82 16.43,14.93C17.55,15.3 18.75,15.5 20,15.5A1,1 0 0,1 21,16.5V20A1,1 0 0,1 20,21A17,17 0 0,1 3,4A1,1 0 0,1 4,3H7.5A1,1 0 0,1 8.5,4C8.5,5.25 8.7,6.45 9.07,7.57C9.18,7.92 9.1,8.31 8.82,8.59L6.62,10.79Z"
HOUSE="M12,3L22,12H19V20.5A0.5,0.5 0 0,1 18.5,21H5.5A0.5,0.5 0 0,1 5,20.5V12H2Z"
f=lambda v:('%.3f'%v).rstrip('0').rstrip('.')
def xform(path,s,dx,dy):
    toks=re.findall(r'[A-Za-z]|-?[\d.]+',path); out=[]; i=0; cmd=None
    X=lambda x:x*s+dx; Y=lambda y:y*s+dy
    def n(k):
        nonlocal i; r=[float(t) for t in toks[i:i+k]]; i+=k; return r
    while i<len(toks):
        if toks[i].isalpha(): cmd=toks[i]; i+=1; out.append(cmd)
        if cmd=='Z': continue
        if cmd in 'ML': x,y=n(2); out.append(f(X(x))+','+f(Y(y)))
        elif cmd=='H': out.append(f(X(n(1)[0])))
        elif cmd=='V': out.append(f(Y(n(1)[0])))
        elif cmd=='C': p=n(6); out.append(' '.join(f(X(p[k]))+','+f(Y(p[k+1])) for k in (0,2,4)))
        elif cmd=='A': rx,ry,r,la,sw,x,y=n(7); out.append(f'{f(rx*s)},{f(ry*s)} {f(r)} {int(la)},{int(sw)} {f(X(x))},{f(Y(y))}')
    return ''.join(out)
def build(fit=21.5, hs=1, ph=0.4, hy=14.4, r1=3.2, r2=5.6, w=1.5, t=0.55, house_w=None):
    # house in its own 24 grid, scaled by hs; handset centred in the body
    body=xform(HANDSET,ph,12-12*ph,hy-12*ph)
    # wave centre: point at fraction t along the right roof slope (apex 12,3 -> eave 22,12), house coords
    cx,cy=12+10*t,3+9*t
    if house_w:
        # centre the house itself (its box is 2..22 x 3..21, centre 12,12) at house_w units wide;
        # the waves stick out top-right without moving it
        s=house_w/20; dx=dy=12-12*s
    else:
        # fit the whole mark (house + outer wave) into a fit-unit box centred at 12,12
        x0,x1=2,max(22,cx+r2+w/2); y0,y1=min(3,cy-r2-w/2),21
        s=fit/max(x1-x0,y1-y0)
        dx=12-(x0+x1)/2*s; dy=12-(y0+y1)/2*s
    global LAST; LAST=(s,dx,dy)
    house=xform(HOUSE,s,dx,dy)+xform(body,s,dx,dy)
    Cx,Cy=cx*s+dx,cy*s+dy
    def arc(r):
        r*=s; return f'M{f(Cx)},{f(Cy-r)}A{f(r)},{f(r)} 0 0,1 {f(Cx+r)},{f(Cy)}'
    return house, arc(r1)+arc(r2), w*s
if __name__=='__main__':
    kw=dict(a.split('=') for a in sys.argv[1:]); kw={k:float(v) for k,v in kw.items()}
    h,wv,sw=build(**kw); print(h); print(wv); print(f(sw))
