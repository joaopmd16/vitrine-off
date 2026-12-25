import sys,os,re,glob,json,subprocess,time,urllib.request,traceback
sys.path.insert(0,'msst')
import numpy as np, torch, yaml
from ml_collections import ConfigDict
torch.set_num_threads(os.cpu_count())
API='https://api.github.com/repos/ZFTurbo/Music-Source-Separation-Training/releases/tags/'
def assets(tag):
    r=urllib.request.Request(API+tag,headers={'Authorization':'Bearer '+os.environ['GH']})
    return {a['name']:a['browser_download_url'] for a in json.load(urllib.request.urlopen(r))['assets']}
def get(u):
    f=u.split('/')[-1]
    if not os.path.exists(f): urllib.request.urlretrieve(u,f)
    return f
def release(tag,pattern=''):
    a=assets(tag); print(tag,list(a),flush=True)
    pick=lambda ends:[u for n,u in a.items() if n.endswith(ends) and re.search(pattern,n)] or [u for n,u in a.items() if n.endswith(ends)]
    return get(pick(('.yaml',))[0]),get(pick(('.ckpt','.th','.pt','.chpt'))[0])
def load(kind,cfg,ck):
    if 'SW' in ck:
        import hashlib; h=hashlib.sha256(open(ck,'rb').read()).hexdigest(); print('sha256',h,flush=True)
        assert h=='24e7d35ee9c64415673d3fd33e06a67cac2c103c5df6267ba1576459c775916e'
    c=ConfigDict(yaml.load(open(cfg),Loader=yaml.FullLoader))
    if kind=='scnet':
        from models.scnet import SCNet; m=SCNet(**c.model)
    elif kind=='mel':
        from models.bs_roformer import MelBandRoformer; m=MelBandRoformer(**dict(c.model))
    else:
        from models.bs_roformer import BSRoformer; m=BSRoformer(**dict(c.model))
    s=torch.load(ck,map_location='cpu',weights_only='SW' in ck)
    for k in('best_state','state','state_dict'):
        if isinstance(s,dict) and k in s: s=s[k]
    m.load_state_dict(s); m.eval(); t=c.training
    return m,(['vocals'] if t.get('target_instrument') else list(t.instruments)),bool(c.get('inference',{}).get('normalize',False))
W,H=88200,77175
def run(M,x):   # 2 s windows every 1.75 s, crossfaded: what the app does
    m,ins,norm=M; n=x.shape[1]; out={k:np.zeros_like(x) for k in ins}; prev=0; s=0
    while True:
        w=np.zeros((2,W),np.float32); L=min(W,n-s); w[:,:L]=x[:,s:s+L]
        sd=float(w.mean(0).std())+1e-8 if norm else 1.
        with torch.inference_mode(): y=m(torch.from_numpy(w/np.float32(sd))[None]).numpy()[0]*sd
        if y.ndim==2: y=y[None]
        a=np.ones(L,np.float32)
        if s: k=min(prev-s,L); a[:k]=np.arange(k)/(prev-s)
        for i,k in enumerate(ins): out[k][:,s:s+L]=out[k][:,s:s+L]*(1-a)+y[i][:,:L]*a
        prev=s+W; s+=H
        if prev>=n: return out
def sdr(r,e): return 10*np.log10((r**2).sum()/(((r-e)**2).sum()+1e-12)+1e-12)
def leak(r,o,e):   # how loud the rest of the song (o) still is in the part found, dB against itself
    A=np.stack([r.ravel(),o.ravel()],1).astype(np.float64); c=np.linalg.solve(A.T@A+1e-9*np.eye(2),A.T@e.ravel().astype(np.float64))
    return 20*np.log10(abs(c[1])+1e-6)
def hf(repo):
    f=[x['path'] for x in json.load(urllib.request.urlopen('https://huggingface.co/api/models/'+repo+'/tree/main?recursive=1'))]; print(repo,f,flush=True)
    b='https://huggingface.co/'+repo+'/resolve/main/'
    return get(b+[x for x in f if x.endswith(('.yaml','.yml'))][0]),get(b+[x for x in f if x.endswith('.ckpt')][0])
spec={
 'kim':('mel',lambda:('msst/configs/KimberleyJensen/config_vocals_mel_band_roformer_kj.yaml',get('https://huggingface.co/KimberleyJSN/melbandroformer/resolve/main/MelBandRoformer.ckpt'))),
 'sw':('bs',lambda:hf('enerjazzer/BS-ROFO-SW-Fixed')),
}
models={}
for k,(kind,where) in spec.items():
    try:
        cfg,ck=where(); models[k]=load(kind,cfg,ck); p=sum(q.numel() for q in models[k][0].parameters())/1e6
        t=time.time(); run(models[k],np.random.randn(2,W).astype(np.float32)*.1); print('==',k,cfg,models[k][1:],f'{p:.1f}M params, {time.time()-t:.2f} s a window here',flush=True)
    except Exception: print('FAILED',k); traceback.print_exc()
if 'sw' not in models: sys.exit('the model did not load')
P=['vocals','drums','bass','other']; res={}
files=sorted(f for f in glob.glob('mus/**/*.mp4',recursive=True) if '/test/' in f)
for n,f in enumerate(files):
    S=[np.frombuffer(subprocess.run(['ffmpeg','-v','error','-i',f,'-map',f'0:{i}','-ac','2','-ar','44100','-f','f32le','-'],capture_output=True).stdout,np.float32).reshape(-1,2).T for i in (4,1,2,3)]
    L=min(s.shape[1] for s in S); S=[s[:,:L] for s in S]; x=sum(S); ref=dict(zip(P,S))
    def put(name,o):
        o={k:v for k,v in o.items() if k in P}
        if 'drums' in o: o['other']=x-o['vocals']-o['drums']-o['bass']
        for k in o:
            if (ref[k]**2).mean()>1e-7: res.setdefault((name,k),[]).append((sdr(ref[k],o[k]),leak(ref[k],x-ref[k],o[k])))
    kim=run(models['kim'],x) if 'kim' in models else None
    if kim: put('kim',kim)
    for k in models:
        if k=='kim': continue
        put(k,run(models[k],x))
        if kim: o=run(models[k],x-kim['vocals']); o['vocals']=kim['vocals']; put('kim>'+k,o)
    if n in (0,9,24) or n==len(files)-1:
        print(n+1,'tracks, median: SDR (higher is better) / leak (lower is better)',P)
        for name in dict.fromkeys(a for a,_ in res): print(f'{name:12}',*['%6.2f /%6.1f' % tuple(np.median(res[(name,p)],0)) if (name,p) in res else '      -      ' for p in P],flush=True)
