import struct,sys
d=open(sys.argv[1],'rb').read(); targets=[int(x,16) for x in sys.argv[2:]]
ncmds=struct.unpack_from('<I',d,16)[0]; off=32; sects=[]; symoff=stroff=indoff=None
for _ in range(ncmds):
    cmd,sz=struct.unpack_from('<2I',d,off)
    if cmd==0x19:
        ns=struct.unpack_from('<I',d,off+64)[0]; so=off+72
        for j in range(ns):
            sn=d[so:so+16].rstrip(b'\0').decode(); a,s,f=struct.unpack_from('<QQI',d,so+32)
            flags,r1,r2=struct.unpack_from('<III',d,so+64)
            sects.append((sn,a,s,f,flags,r1,r2)); so+=80
    elif cmd==2: symoff,nsyms,stroff,strsize=struct.unpack_from('<4I',d,off+8)
    elif cmd==0xb: indoff,nind=struct.unpack_from('<II',d,off+56)
    off+=sz
def name(idx):
    if idx & 0xC0000000: return '?'
    strx=struct.unpack_from('<I',d,symoff+idx*16)[0]
    e=d.index(b'\0',stroff+strx); return d[stroff+strx:e].decode()
for t in targets:
    for sn,a,s,f,flags,r1,r2 in sects:
        if sn=='__stubs' and a<=t<a+s:
            k=(t-a)//r2; idx=struct.unpack_from('<I',d,indoff+(r1+k)*4)[0]; print(hex(t),'stub',name(idx))
