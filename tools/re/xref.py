import struct, sys
path=sys.argv[1]; selname=sys.argv[2].encode()
data=open(path,'rb').read()
ncmds=struct.unpack_from('<I',data,16)[0]; off=32; segs=[]; sects={}
for i in range(ncmds):
    cmd,sz=struct.unpack_from('<2I',data,off)
    if cmd==0x19:
        segname=data[off+8:off+24].rstrip(b'\0').decode()
        vmaddr,vmsize,fileoff,filesize=struct.unpack_from('<4Q',data,off+24)
        segs.append((segname,vmaddr,vmsize,fileoff))
        ns=struct.unpack_from('<I',data,off+64)[0]; so=off+72
        for j in range(ns):
            sn=data[so:so+16].rstrip(b'\0').decode(); sg=data[so+16:so+32].rstrip(b'\0').decode()
            addr,size,foff=struct.unpack_from('<QQI',data,so+32); sects[(sg,sn)]=(addr,size,foff); so+=80
    off+=sz
base=[s for s in segs if s[0]=='__TEXT'][0][1]
def v2f(v):
    for n,va,vs,fo in segs:
        if va<=v<va+vs: return v-va+fo
# find method name string address
ma,ms,mf=sects[('__TEXT','__objc_methname')]
blob=data[mf:mf+ms]; i=blob.find(b'\0'+selname+b'\0')
straddr=ma+i+1
# selrefs
sa,ss,sf=sects[('__DATA','__objc_selrefs')] if ('__DATA','__objc_selrefs') in sects else sects[('__DATA_CONST','__objc_selrefs')]
selref=None
for k in range(0,ss,8):
    raw=struct.unpack_from('<Q',data,sf+k)[0]
    if raw>>63==0 and (raw & 0xFFFFFFFFF)+base==straddr or raw==straddr: selref=sa+k; break
print('selref',hex(selref or 0))
def adrp_target(pc,w): 
    immlo=(w>>29)&3; immhi=(w>>5)&0x7FFFF; imm=(immhi<<2)|immlo
    if imm&(1<<20): imm-=1<<21
    return (pc&~0xFFF)+(imm<<12)
# stubs
st=sects.get(('__TEXT','__objc_stubs')); stub=None
if st:
    a,s,f=st
    for k in range(0,s,4):
        w=struct.unpack_from('<I',data,f+k)[0]
        if (w&0x9F000000)==0x90000000:
            w2=struct.unpack_from('<I',data,f+k+4)[0]
            if (w2&0xFFC00000)==0xF9400000:
                t=adrp_target(a+k,w)+((w2>>10)&0xFFF)*8
                if t==selref: stub=a+k; break
print('stub',hex(stub or 0))
# direct selref loads + BL to stub in __text
ta,ts,tf=sects[('__TEXT','__text')]
n=ts//4; ws=struct.unpack_from('<%dI'%n,data,tf)
hits=[]
for k,w in enumerate(ws):
    pc=ta+k*4
    if stub and (w&0xFC000000)==0x94000000:
        imm=w&0x3FFFFFF
        if imm&(1<<25): imm-=1<<26
        if pc+imm*4==stub: hits.append(pc)
    elif (w&0x9F000000)==0x90000000 and k+1<n:
        w2=ws[k+1]
        if (w2&0xFFC00000)==0xF9400000 and adrp_target(pc,w)+((w2>>10)&0xFFF)*8==selref: hits.append(pc)
for h in hits: print('call',hex(h))
