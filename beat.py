import ctypes,glob,subprocess,numpy as np,librosa
class P(ctypes.Structure): _fields_=[('period',ctypes.c_double),('beat',ctypes.c_double),('sure',ctypes.c_float),('notes',ctypes.c_float*12)]
def lib(n):
    L=ctypes.CDLL('./'+n); f=L.SGSingHearPulse; f.restype=ctypes.c_bool; f.argtypes=[ctypes.c_void_p,ctypes.c_uint64,ctypes.c_double,ctypes.c_double,ctypes.POINTER(P)]
    def hear(x,near=0.):
        x=x.astype(np.float32).copy(); p=P(); return p if f(x.ctypes.data,len(x),44100.,near,ctypes.byref(p)) else None
    return hear
def load(p,s): return np.frombuffer(subprocess.run(['ffmpeg','-v','error','-i',p,'-map',f'0:{s}','-ac','1','-ar','44100','-f','f32le','-'],capture_output=True).stdout,np.float32).copy()
V={'three':lib('b.so'),'eight100':lib('b8.so'),'eight1000':lib('b8k.so'),'eight20':lib('b8l.so')}
def same(a,b): return min(abs(np.log2(a*m/b)) for m in (1,.5,2))<.02
S=[]
for q in sorted(glob.glob('mus/t*/*.mp4')):
    x=load(q,0); d=load(q,1); v=load(q,4)
    if len(x)<44100*6 or np.sqrt((d**2).mean())<.01: continue
    n=min(len(x),len(v)); ref=V['eight100'](d); S.append((x[:n],x[:n]-v[:n],d,librosa.beat.beat_track(y=d,sr=44100,units='time')[0],ref.period if ref else 0))
print(len(S),'songs')
for k,h in V.items():
    for name,i in (('mix',0),('instrumental',1),('drums',2)):
        t=[0]*4
        for s in S:
            x=s[i]; a=h(x[:44100*5]); b=h(x[-44100*5:]); w=h(x)
            if not a or not b: continue
            t[0]+=same(a.period,b.period); t[1]+=same(44100*60/a.period,float(np.atleast_1d(s[3])[0])); t[2]+=same(a.period,s[4]) if s[4] else 0
            # the beat of the first five seconds against the one heard over all of it
            r=((a.beat-w.beat)/w.period+.5)%1-.5; t[3]+=same(a.period,w.period) and abs(r)*w.period/44100<.03
        print(f'{k:10} {name:13} first five as last five {t[0]:3}, as librosa on drums {t[1]:3}, as the drums alone {t[2]:3}, beat within 30 ms of all seven {t[3]:3}')
