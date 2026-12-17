# SPDX-License-Identifier: GPL-2.0-or-later
# Henge X's own wallpapers: silky ribbons over a gradient. Usage: python3 wallpapers.py W H outdir [names]
import numpy as np, sys
from PIL import Image, ImageFilter

def hexc(h): h=h.lstrip('#'); return np.array([int(h[i:i+2],16) for i in (0,2,4)],np.float32)/255

PALETTES = {
 # name: (top of the background, its bottom, ribbons [(light edge, depth) ...] from back to front)
 "crepuscule": ("#070b22","#1b1446",[("#3b4fc4","#151a5c"),("#7a4fd8","#2a1b6e"),("#d9579a","#4a1d68"),("#ff9a5c","#8a2c5a"),("#ffd49a","#c0485e")]),
 "nacre":      ("#eef1f6","#c9d2e0",[("#ffffff","#d7dde8"),("#f7f3ee","#c4ccd9"),("#ffffff","#b9c3d3"),("#e9eef6","#9fadc4"),("#ffffff","#c8d0dc")]),
 "lagon":      ("#03141f","#06283a",[("#1d6f8f","#06314a"),("#26a6b8","#0a4a63"),("#5fd6c8","#0f6a7a"),("#b8f1e2","#1f8a8c"),("#e8fff8","#3aa6a0")]),
 "graphite":   ("#0c0d10","#1a1c22",[("#3a3f4a","#14161b"),("#555c6b","#1c1f26"),("#7a8496","#262a33"),("#a9b4c6","#323743"),("#d8e0ec","#454b58")]),
 "aurore":     ("#050d1a","#0e1530",[("#1f7a6a","#0a2c3a"),("#38c28f","#0d3f48"),("#7fe3a8","#16506a"),("#8b6cf0","#22306e"),("#e2b8ff","#4b3b8f")]),
}

def make(name, W, H, seed=7):
    top,bot,bands = PALETTES[name]
    y = np.linspace(0,1,H,dtype=np.float32)[:,None]; x = np.linspace(0,1,W,dtype=np.float32)[None,:]
    img = hexc(top)*(1-y[...,None]) + hexc(bot)*y[...,None]
    img = np.broadcast_to(img,(H,W,3)).copy()
    rng = np.random.default_rng(seed)
    n=len(bands)
    for i,(edge,deep) in enumerate(bands):
        # une courbe douce par ruban, de plus en plus basse et ample vers l'avant
        base = 0.22 + 0.135*i
        ph = rng.uniform(0,2*np.pi,3)
        curve = (base + 0.13*np.sin(2*np.pi*(0.45*x + 0.18*i) + ph[0])
                      + 0.05*np.sin(2*np.pi*(1.3*x) + ph[1])
                      + 0.025*np.sin(2*np.pi*(2.7*x) + ph[2])
                      - 0.16*(x-0.5))                      # a slight slope, as a rolling wave
        d = (y - curve)                                     # >0 sous l'arête
        soft = 0.004 + 0.002*i
        a = 1/(1+np.exp(-d/soft))                           # a sharp but antialiased edge
        t = np.clip(d/0.28,0,1)**0.8
        col = hexc(edge)*(1-t[...,None]) + hexc(deep)*t[...,None]
        sheen = np.exp(-((d-0.018)/0.018)**2)[...,None]*0.16  # reflet soyeux sous l'arête
        col = np.clip(col + sheen,0,1)
        # a soft shadow above the edge, on the ribbon behind
        shadow = np.exp(-np.clip(-d,0,None)/0.03)*(d<0)*0.18
        img = img*(1-shadow[...,None])
        img = img*(1-a[...,None]) + col*a[...,None]
    # a light vignette and a fine grain against gradient banding
    vy = (y-0.5)/0.7; vx=(x-0.5)/0.9
    vig = 1-0.18*np.clip(vx**2+vy**2,0,1)
    img = img*vig[...,None]
    img = np.clip(img + rng.normal(0,0.006,(H,W,1)).astype(np.float32),0,1)
    im = Image.fromarray((img*255+0.5).astype(np.uint8))
    return im.filter(ImageFilter.GaussianBlur(W/1920*0.8))

if __name__=="__main__":
    W,H,out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
    for n in (sys.argv[4:] or PALETTES):
        make(n,W,H).save(f"{out}/{n}.jpg", quality=90)
        print(n)
