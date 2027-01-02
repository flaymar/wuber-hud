import cv2,numpy as np
from PIL import Image,ImageDraw,ImageFont
U='/mnt/user-data/uploads/';K=3840/2576
F='/usr/share/fonts/opentype/inter/Inter-Bold.otf'
def shot(f,b,out,hide=(),names=(),blur=()):
    """b and every box: in the 2576-wide view of the screenshot. hide: painted out; names: (box,text,size,colour); blur: softened"""
    im=Image.open(U+f+'-image.png').convert('RGB');a=np.array(im)
    for (x0,y0,x1,y1) in list(hide)+[n[0] for n in names]:
        x0,y0,x1,y1=[round(v*K) for v in(x0,y0,x1,y1)]
        for y in range(y0,y1):   # carry the background across from both sides
            r0=a[y,x1:x1+3].mean(0);l=r0 if out=='traffic.png' else a[y,x0-3:x0].mean(0);r=a[y,x1:x1+3].mean(0);t=np.linspace(0,1,x1-x0)[:,None];a[y,x0:x1]=l*(1-t)+r*t
    for (x0,y0,x1,y1) in blur:
        x0,y0,x1,y1=[round(v*K) for v in(x0,y0,x1,y1)];a[y0:y1,x0:x1]=cv2.GaussianBlur(a[y0:y1,x0:x1],(0,0),9)
    im=Image.fromarray(a);d=ImageDraw.Draw(im)
    for (x0,y0,x1,y1),t,s,c in names: d.text((x0*K,(y0+y1)/2*K),t,font=ImageFont.truetype(F,round(s*K)),fill=c,anchor='lm')
    im=im.crop([round(v*K) for v in b]);im.save(out);print(out,im.size)
W=(255,255,255)
shot('89131134',(690,124,1695,880),'coins.png',names=[((1143,552,1345,587),'Happy Rider',28.5,W)],blur=[(769,714,832,751),(880,810,935,826)])
shot('89131134',(1121,240,1644,590),'s3.png',names=[((1143,552,1345,587),'Happy Rider',28.5,W)])
shot('ea74908f',(1108,190,1630,620),'s2.png',names=[((1130,245,1168,260),'Rider 1',14.5,W),((1482,245,1540,260),'Rider 2',14.5,W),((1130,582,1342,616),'Rider 2',28.5,W)])
shot('5b0ef908',(1108,190,1630,620),'s1.png',names=[((1130,582,1297,616),'Rider 1',28.5,W)])
shot('0d2b96b3',(611,500,851,845),'dash.png')
shot('709dc477',(727,606,1069,646),'btn.png')
shot('0d2b96b3',(870,497,1245,832),'map.png')
shot('0d2b96b3',(870,832,1245,993),'busy.png',blur=[(885,864,932,977)])
shot('115169fb',(870,497,1245,985),'traffic.png',hide=[(972,726,1018,775)])
shot('5b0ef908',(683,76,1675,961),'focus.png',names=[((1130,582,1297,616),'Rider 1',28.5,W)],blur=[(757,660,800,780)])
shot('709dc477',(904,907,1454,959),'mana.png')
shot('89131134',(740,237,1082,645),'dash.png')
shot('5b0ef908',(727,606,1069,646),'btn.png')
shot('709dc477',(200,62,1830,975),'scene.png',blur=[(756,660,832,781)])
