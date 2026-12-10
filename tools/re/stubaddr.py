import struct,sys
d=open(sys.argv[1],'rb').read(); want=sys.argv[2]
ncmds=struct.unpack_from('<I',d,16)[0]; off=32; sects=[]
for _ in range(ncmds):
    cmd,sz=struct.unpack_from('<2I',d,off)
    if cmd==0x19:
        ns=struct.unpack_from('<I',d,off+64)[0]; so=off+72
        for j in range(ns):
            sn=d[so:so+16].rstrip(b'\0').decode(); a,s,f=struct.unpack_from('<QQI',d,so+32)
            flags,r1,r2=struct.unpack_from('<III',d,so+64); sects.append((sn,a,s,r1,r2)); so+=80
    elif cmd==2: symoff,nsyms,stroff,strsize=struct.unpack_from('<4I',d,off+8)
    elif cmd==0xb: indoff,nind=struct.unpack_from('<II',d,off+56)
    off+=sz
for sn,a,s,r1,r2 in sects:
    if sn!='__stubs': continue
    for k in range(s//r2):
        idx=struct.unpack_from('<I',d,indoff+(r1+k)*4)[0]
        if idx&0xC0000000: continue
        strx=struct.unpack_from('<I',d,symoff+idx*16)[0]; e=d.index(b'\0',stroff+strx)
        if d[stroff+strx:e].decode()==want: print(hex(a+k*r2))
