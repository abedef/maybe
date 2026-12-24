import os,sys,time,signal
p=int(sys.argv[1]);t=time.time();os.kill(p,getattr(signal,sys.argv[2]))
while time.time()-t<15:
    r=os.popen("ps -o stat= -p %d"%p).read().strip()
    if not r or r[0]=='Z': break
    time.sleep(.005)
print("%s: gone after %.3fs"%(sys.argv[2],time.time()-t))
