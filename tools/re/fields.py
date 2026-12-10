import struct, sys, re
path = sys.argv[1]; pat = re.compile(sys.argv[2])
data = open(path,'rb').read()
magic, cputype, sub, ftype, ncmds, sizeofcmds, flags, _ = struct.unpack_from('<8I', data, 0)
off = 32; segs=[]; sects={}
for i in range(ncmds):
    cmd, sz = struct.unpack_from('<2I', data, off)
    if cmd == 0x19:
        segname = data[off+8:off+24].rstrip(b'\0').decode()
        vmaddr, vmsize, fileoff, filesize = struct.unpack_from('<4Q', data, off+24)
        nsects = struct.unpack_from('<I', data, off+64)[0]
        segs.append((vmaddr, vmsize, fileoff, filesize))
        so = off+72
        for j in range(nsects):
            sn = data[so:so+16].rstrip(b'\0').decode()
            addr, size, foff = struct.unpack_from('<QQI', data, so+32)
            sects[sn]=(addr,size,foff)
            so += 80
    off += sz
def v2f(v):
    for va,vs,fo,fs in segs:
        if va <= v < va+vs: return v - va + fo
    return None
def rel(addr):
    f=v2f(addr); return addr + struct.unpack_from('<i', data, f)[0]
def cstr(addr):
    f=v2f(addr); e=data.index(b'\0', f); return data[f:e]
def ctx_name(addr):
    # context descriptor: flags u32, parent rel32, name rel32
    try: return cstr(rel(addr+8)).decode('latin1')
    except Exception: return '?'
def mangled(addr):
    f=v2f(addr); out=''; i=0
    while True:
        b=data[f+i]
        if b==0: break
        if 1<=b<=0x17:
            if b in (1,2):
                t=rel(addr+i+1)
                if b==2: t=struct.unpack_from('<Q',data,v2f(t))[0] & ((1<<44)-1)  # indirect
                out+='<'+ctx_name(t)+'>'
            else: out+='<sym%d>'%b
            i+=5; continue
        if 0x18<=b<=0x1f: out+='<sym%d>'%b; i+=9; continue
        out+=chr(b); i+=1
    return out
addr,size,foff = sects['__swift5_fieldmd']
p=addr; end=addr+size
while p < end:
    f=v2f(p)
    tn = struct.unpack_from('<i',data,f)[0]
    kind, rsz, nf = struct.unpack_from('<HHI', data, f+8)
    name = mangled(p+tn) if tn else ''
    if pat.search(name):
        print('==', name, 'kind', kind)
        for k in range(nf):
            r = p+16+k*rsz; rf=v2f(r)
            fl, mt, fnm = struct.unpack_from('<Iii', data, rf)
            fname = cstr(r+8+fnm).decode() if fnm else ''
            ftype = mangled(r+4+mt) if mt else ''
            print('   ', fname, ':', ftype)
    p += 16 + rsz*nf
