import struct, sys
data=open(sys.argv[1],'rb').read(); target=int(sys.argv[2],16)
# __TEXT,__text assumed at fileoff == vmaddr-0x100000000
ta=0x100008000; 
import re as _r
ncmds=struct.unpack_from('<I',data,16)[0]; off=32
while ncmds:
    cmd,sz=struct.unpack_from('<2I',data,off)
    if cmd==0x19 and data[off+8:off+14]==b'__TEXT':
        ns=struct.unpack_from('<I',data,off+64)[0]; so=off+72
        for j in range(ns):
            if data[so:so+7]==b'__text\0':
                ta,ts,tf=struct.unpack_from('<QQI',data,so+32)
            so+=80
    off+=sz; ncmds-=1
n=ts//4; ws=struct.unpack_from('<%dI'%n,data,tf)
for k,w in enumerate(ws):
    pc=ta+k*4
    if (w&0x7C000000)==0x14000000:  # B or BL
        imm=w&0x3FFFFFF
        if imm&(1<<25): imm-=1<<26
        if pc+imm*4==target: print(('bl ' if w>>31 else 'b  ')+hex(pc))
    elif (w&0x9F000000)==0x90000000 and k+1<n:   # adrp+add (function pointer / closure)
        w2=ws[k+1]
        if (w2&0xFFC00000)==0x91000000:
            immlo=(w>>29)&3; immhi=(w>>5)&0x7FFFF; imm=(immhi<<2)|immlo
            if imm&(1<<20): imm-=1<<21
            if (pc&~0xFFF)+(imm<<12)+((w2>>10)&0xFFF)==target: print('adr '+hex(pc))
