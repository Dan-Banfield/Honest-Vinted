import struct, sys, os
def check(p):
    d=open(p,'rb').read(65536)
    if len(d)<32: return None
    magic=struct.unpack_from('<I',d,0)[0]
    if magic==0xcafebabe or magic==0xbebafeca: return 'fat'
    if magic!=0xfeedfacf: return None
    ncmds=struct.unpack_from('<I',d,16)[0]; off=32; res=[]
    for i in range(ncmds):
        cmd,sz=struct.unpack_from('<II',d,off)
        if cmd in (0x21,0x2C):
            cryptoff,cryptsize,cryptid=struct.unpack_from('<III',d,off+8); res.append(cryptid)
        off+=sz
    return res
for root,dirs,files in os.walk(sys.argv[1]):
    for f in files:
        p=os.path.join(root,f)
        r=check(p)
        if r is not None: print(r, os.path.relpath(p,sys.argv[1]))
