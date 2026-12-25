import ctypes,glob,subprocess,numpy as np,librosa
class P(ctypes.Structure): _fields_=[('period',ctypes.c_double),('beat',ctypes.c_double),('sure',ctypes.c_float),('notes',ctypes.c_float*12)]
L=ctypes.CDLL('./b.so'); f=L.SGSingHearPulse; f.restype=ctypes.c_bool; f.argtypes=[ctypes.c_void_p,ctypes.c_uint64,ctypes.c_double,ctypes.c_double,ctypes.POINTER(P)]
def load(p,s): return np.frombuffer(subprocess.run(['ffmpeg','-v','error','-i',p,'-map',f'0:{s}','-ac','1','-ar','44100','-f','f32le','-'],capture_output=True).stdout,np.float32).copy()
def hear(x):
    p=P(); return p if f(x.ctypes.data,len(x),44100.,0.,ctypes.byref(p)) else None
ok=same=half=n=0; cons=0; ph=[]
for q in sorted(glob.glob('mus/test/*.mp4')):
    x=load(q,0); d=load(q,1)
    if len(x)<44100*6 or np.sqrt((d**2).mean())<.01: continue
    a=hear(x[:44100*5].copy()); 
    if not a: continue
    n+=1; bpm=44100*60/a.period
    t,b=librosa.beat.beat_track(y=d,sr=44100,units='time'); t=float(np.atleast_1d(t)[0])
    # the drums' own strongest hits against the beats heard in the mix
    on=librosa.onset.onset_detect(y=d,sr=44100,units='time'); 
    per=a.period/44100; r=((on-a.beat/44100)/(per/2)+.5)%1-.5
    e=np.median(np.abs(r))*per/2*1e3 if len(on) else -1
    k=min((abs(np.log2(bpm*m/t)),m) for m in (1,.5,2)) if t>0 else (9,0); good=k[0]<.03
    ok+=good; ph.append(e); c=hear(x[44100*2:].copy()); s=c and min(abs(np.log2(bpm*m*c.period/44100/60)) for m in (1,.5,2))<.015; cons+=bool(s)
    print(f'{bpm:6.1f} librosa {t:6.1f} {"ok" if good else "--"} hits off the eighths {e:4.0f} ms, sure {a.sure:.2f}, second half {"same" if s else "other"}')
print(n,'songs, tempo as librosa',ok,', same later on',cons,', median hit off',np.median(ph),'ms')
