import sys
from PIL import Image, ImageDraw
a,b,n,out=sys.argv[1],sys.argv[2],int(sys.argv[3]),sys.argv[4]
step=float(sys.argv[5]) if len(sys.argv)>5 else 0.5
c=Image.new('RGB',(n*130+60,2*140+30),(40,40,40)); d=ImageDraw.Draw(c)
d.text((2,60),"tamaemu",fill=(255,255,255)); d.text((2,200),"Verilog",fill=(255,255,255))
for i in range(n):
    for r,p in enumerate([a,b]):
        try: c.paste(Image.open(f'{p}_{i:03d}.ppm').convert('RGB'),(60+i*130,20+r*140))
        except Exception: pass
    d.text((60+i*130,4),f"{(i+1)*step:.1f}s",fill=(255,255,0))
c.save(out)
